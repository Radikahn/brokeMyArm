import Foundation
import Synchronization
@testable import BrokeMyArmCore

/// A temporary directory that is deleted with the value.
final class TemporaryDirectory {
    let url: URL
    init() {
        let path = FileManager.default.temporaryDirectory.path + "/bma-tests-" + UUID().uuidString
        try! FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        url = URL(filePath: String(cString: realpath(path, nil)!), directoryHint: .isDirectory)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    func path(_ name: String) -> URL { url.appending(path: name) }

    @discardableResult
    func file(_ name: String, _ data: Data = Data(), executable: Bool = false) throws -> URL {
        let file = path(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
        if executable { chmod(file.path, 0o755) }
        return file
    }
}

/// Builds small but valid PE files.
struct PEBuilder {
    var is64 = false
    var machine: UInt16?
    var characteristics: UInt16 = 0x0102
    var imports: [String] = []
    var delayedImports: [String] = []
    /// Store delayed imports as absolute addresses, like Visual C++ 6.
    var absoluteDelayedAddresses = false
    /// The flags of a .NET header, or nil for a native program.
    var dotNetFlags: UInt32?

    static let sectionAddress = 0x1000, sectionOffset = 0x400, peOffset = 0x80
    static let imageBase = 0x400000

    func build() -> Data {
        var section: [UInt8] = []
        func rva(_ offset: Int) -> UInt32 { UInt32(Self.sectionAddress + offset) }
        func table(_ names: [String], recordSize: Int, _ record: (UInt32) -> [UInt32]) -> UInt32 {
            var nameRVAs: [UInt32] = []
            for name in names {
                nameRVAs.append(rva(section.count))
                section += Array(name.utf8) + [0]
            }
            let start = rva(section.count)
            for name in nameRVAs { section += record(name).flatMap(Self.le) }
            section += [UInt8](repeating: 0, count: recordSize)
            return start
        }
        var directories = [UInt32](repeating: 0, count: 32)
        if !imports.isEmpty {
            directories[2] = table(imports, recordSize: 20) { [0, 0, 0, $0, 1] }
        }
        if !delayedImports.isEmpty {
            let base: UInt32 = absoluteDelayedAddresses ? UInt32(Self.imageBase) : 0
            directories[26] = table(delayedImports, recordSize: 32) { [base == 0 ? 1 : 0, $0 + base, 0, 0, 0, 0, 0, 0] }
        }
        if let dotNetFlags {
            directories[28] = rva(section.count)
            section += ([72, 0, 0, 0, dotNetFlags] as [UInt32]).flatMap(Self.le)
        }

        var file = [UInt8](repeating: 0, count: Self.sectionOffset)
        func put(_ bytes: [UInt8], _ at: Int) { file.replaceSubrange(at..<at + bytes.count, with: bytes) }
        put(Array("MZ".utf8), 0)
        put(Self.le(UInt32(Self.peOffset)), 0x3c)
        put(Array("PE".utf8) + [0, 0], Self.peOffset)
        let coff = Self.peOffset + 4, optional = coff + 20
        let fixed = is64 ? 112 : 96
        put(Self.le(machine ?? (is64 ? 0x8664 : 0x14c)), coff)
        put(Self.le(UInt16(1)), coff + 2)
        put(Self.le(UInt16(fixed + 128)), coff + 16)
        put(Self.le(characteristics), coff + 18)
        put(Self.le(UInt16(is64 ? 0x20b : 0x10b)), optional)
        if !is64 { put(Self.le(UInt32(Self.imageBase)), optional + 28) }
        put(Self.le(UInt32(0x1000)), optional + 32)
        put(Self.le(UInt32(0x200)), optional + 36)
        put(Self.le(UInt32(Self.sectionOffset)), optional + 60)
        put(Self.le(UInt32(16)), optional + fixed - 4)
        put(directories.flatMap(Self.le), optional + fixed)
        let header = optional + fixed + 128
        put(Array(".rdata".utf8), header)
        put(Self.le(UInt32(section.count)), header + 8)
        put(Self.le(UInt32(Self.sectionAddress)), header + 12)
        put(Self.le(UInt32(section.count)), header + 16)
        put(Self.le(UInt32(Self.sectionOffset)), header + 20)
        return Data(file + section)
    }

    static func le(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
    static func le(_ value: UInt16) -> [UInt8] { (0..<2).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
}

final class FakeProcess: LaunchedProcess {
    // Not a possible process ID, so the code under test can't signal anything real.
    let processIdentifier: Int32 = 99_999_999
    private let state = Mutex<(status: ExitStatus?, waiters: [CheckedContinuation<ExitStatus, Never>])>((nil, []))
    let signals = Mutex<[Int32]>([])

    init(status: ExitStatus? = nil) { state.withLock { $0.status = status } }

    func end(_ status: ExitStatus) {
        let waiters = state.withLock { state in
            if state.status == nil { state.status = status }
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume(returning: status) }
    }
    func waitForExit() async -> ExitStatus {
        await withCheckedContinuation { continuation in
            let status = state.withLock { state in
                if state.status == nil { state.waiters.append(continuation) }
                return state.status
            }
            if let status { continuation.resume(returning: status) }
        }
    }
    func send(signal: Int32) {
        signals.withLock { $0.append(signal) }
        end(.killed(signal: signal))
    }
}

/// Behaves like Wine as far as the core can tell, without starting anything.
final class FakeWine: ProcessLauncher, WineServerLocator {
    struct State {
        var specs: [ProcessSpec] = []
        var programs: [FakeProcess] = []
        var servers: Set<String> = []
        var setupStatus = ExitStatus.exited(0)
        var setupHangs = false
    }
    let state = Mutex(State())

    func isServerRunning(prefix: URL) -> Bool { state.withLock { $0.servers.contains(prefix.path) } }

    func launch(_ spec: ProcessSpec) throws -> any LaunchedProcess {
        let prefix = spec.environment["WINEPREFIX"]!
        state.withLock { $0.specs.append(spec) }
        if spec.executable.lastPathComponent == "wineserver" {
            if spec.arguments == ["-k"] { state.withLock { _ = $0.servers.remove(prefix) } }
            return FakeProcess(status: .exited(0))
        }
        if spec.arguments.first == "wineboot" {
            let (status, hangs) = state.withLock { ($0.setupStatus, $0.setupHangs) }
            if hangs { return FakeProcess() }
            if status == .exited(0) { try makePrefix(prefix, home: spec.environment["HOME"]!) }
            return FakeProcess(status: status)
        }
        let process = FakeProcess()
        state.withLock { state in
            state.servers.insert(prefix)
            state.programs.append(process)
        }
        return process
    }

    private func makePrefix(_ prefix: String, home: String) throws {
        let files = FileManager.default
        try files.createDirectory(atPath: prefix + "/drive_c/windows", withIntermediateDirectories: true)
        try files.createDirectory(atPath: prefix + "/drive_c/users/me/AppData", withIntermediateDirectories: true)
        try files.createDirectory(atPath: prefix + "/dosdevices", withIntermediateDirectories: true)
        try files.createSymbolicLink(atPath: prefix + "/dosdevices/c:", withDestinationPath: "../drive_c")
        for name in ["Documents", "Desktop"] {
            try files.createSymbolicLink(atPath: prefix + "/drive_c/users/me/" + name, withDestinationPath: home)
        }
        try Data("registry".utf8).write(to: URL(filePath: prefix + "/system.reg"))
    }
}

/// A workspace in a temporary directory, with one fake engine.
struct TestWorkspace {
    let directory = TemporaryDirectory()
    let wine = FakeWine()
    let workspace: Workspace

    var bottles: BottleStore { workspace.bottles }
    var runner: ProgramRunner { workspace.runner }

    init() throws {
        try Self.addEngine("engine-1", in: directory)
        try directory.file("sandboxed-wine", executable: true)
        workspace = Workspace(
            enginesDirectory: directory.path("engines"), bottlesDirectory: directory.path("bottles"),
            sandboxTool: directory.path("sandboxed-wine"), runtime: WineRuntime(processes: wine, servers: wine))
    }

    static func addEngine(_ name: String, dxmt: Bool = true, windows: Bool = true, manifest: String? = nil, in directory: TemporaryDirectory) throws {
        try directory.file("engines/\(name)/bin/wine", executable: true)
        try directory.file("engines/\(name)/bin/wineserver", executable: true)
        for arch in ["i386", "x86_64"] {
            for dll in ["ntdll.dll", "wined3d.dll"] { try directory.file("engines/\(name)/lib/wine/\(arch)-windows/\(dll)") }
        }
        try directory.file("engines/\(name)/lib/wine/x86_64-unix/winemac.so", Data((windows ? "\0\u{1}_macdrv_functions\0" : "\0").utf8))
        if dxmt { try directory.file("engines/\(name)/lib/wine/x86_64-unix/winemetal.so") }
        if let manifest { try directory.file("engines/\(name)/engine.json", Data(manifest.utf8)) }
    }

    func program(_ name: String = "games/game.exe", _ builder: PEBuilder = PEBuilder(imports: ["d3d11.dll"])) throws -> String {
        try directory.file(name, builder.build()).path
    }
}
