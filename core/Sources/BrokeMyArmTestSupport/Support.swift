import Foundation
import Synchronization
import BrokeMyArmCore

/// A temporary directory that is deleted with the value.
public final class TemporaryDirectory: Sendable {
    public let url: URL
    public init() {
        let path = FileManager.default.temporaryDirectory.path + "/bma-tests-" + UUID().uuidString
        try! FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        url = URL(filePath: String(cString: realpath(path, nil)!), directoryHint: .isDirectory)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    public func path(_ name: String) -> URL { url.appending(path: name) }

    @discardableResult
    public func file(_ name: String, _ data: Data = Data(), executable: Bool = false) throws -> URL {
        let file = path(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
        if executable { chmod(file.path, 0o755) }
        return file
    }
}

/// Builds small but valid PE files.
public struct PEBuilder {
    public var is64 = false
    public var machine: UInt16?
    public var characteristics: UInt16 = 0x0102
    public var imports: [String] = []
    public var delayedImports: [String] = []
    /// Store delayed imports as absolute addresses, like Visual C++ 6.
    public var absoluteDelayedAddresses = false
    /// The flags of a .NET header, or nil for a native program.
    public var dotNetFlags: UInt32?
    /// A PNG picture of 256 by 256 pixels.
    public var icon: Data?
    public var productName: String?

    public init(is64: Bool = false, machine: UInt16? = nil, characteristics: UInt16 = 0x0102, imports: [String] = [], delayedImports: [String] = [],
                absoluteDelayedAddresses: Bool = false, dotNetFlags: UInt32? = nil, icon: Data? = nil, productName: String? = nil) {
        self.is64 = is64
        self.machine = machine
        self.characteristics = characteristics
        self.imports = imports
        self.delayedImports = delayedImports
        self.absoluteDelayedAddresses = absoluteDelayedAddresses
        self.dotNetFlags = dotNetFlags
        self.icon = icon
        self.productName = productName
    }

    public static let sectionAddress = 0x1000, sectionOffset = 0x400, peOffset = 0x80
    public static let imageBase = 0x400000

    public func build() -> Data {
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

        var resources: [(type: UInt32, data: [UInt8])] = []
        if let icon {
            resources.append((3, [UInt8](icon)))
            let group: [[UInt8]] = [[0, 0, 1, 0, 1, 0, 0, 0, 0, 0, 1, 0, 32, 0], Self.le(UInt32(icon.count)), [1, 0]]
            resources.append((14, group.flatMap { $0 }))
        }
        if let productName { resources.append((16, Self.versionInfo(["ProductName": productName]))) }
        if !resources.isEmpty {
            while section.count % 4 != 0 { section.append(0) }
            directories[4] = rva(section.count)
            section += Self.resourceTree(resources, address: rva(section.count))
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

    /// One resource of each type, each with the ID 1 and one language.
    private static func resourceTree(_ resources: [(type: UInt32, data: [UInt8])], address: UInt32) -> [UInt8] {
        func folder(_ entries: [(UInt32, UInt32)]) -> [UInt8] {
            [UInt8](repeating: 0, count: 14) + le(UInt16(entries.count)) + entries.flatMap { le($0.0) + le($0.1) }
        }
        let root = 16 + 8 * resources.count
        // Per resource: a folder of names, a folder of languages, and where the data is.
        let each = 24 + 24 + 16
        var tree = folder(resources.enumerated().map { ($1.type, UInt32(root + $0 * each) | 1 << 31) }), data: [UInt8] = []
        for (index, resource) in resources.enumerated() {
            let at = root + index * each
            tree += folder([(1, UInt32(at + 24) | 1 << 31)]) + folder([(1033, UInt32(at + 48))])
            tree += le(address + UInt32(root + each * resources.count + data.count)) + le(UInt32(resource.data.count)) + le(UInt32(0)) + le(UInt32(0))
            data += resource.data
            while data.count % 4 != 0 { data.append(0) }
        }
        return tree + data
    }

    private static func versionInfo(_ strings: [String: String]) -> [UInt8] {
        func block(_ key: String, value: [UInt8], valueLength: Int, isText: Bool, children: [[UInt8]] = []) -> [UInt8] {
            func padded(_ bytes: [UInt8]) -> [UInt8] { bytes + [UInt8](repeating: 0, count: (4 - bytes.count % 4) % 4) }
            var body = padded([0, 0] + le(UInt16(valueLength)) + le(UInt16(isText ? 1 : 0)) + key.utf16.flatMap { le($0) } + [0, 0]) + value
            for child in children { body = padded(body) + child }
            body.replaceSubrange(0..<2, with: le(UInt16(body.count)))
            return body
        }
        let entries = strings.map { key, value in
            block(key, value: value.utf16.flatMap { le($0) } + [0, 0], valueLength: value.utf16.count + 1, isText: true)
        }
        let table = block("040904b0", value: [], valueLength: 0, isText: true, children: entries)
        return block("VS_VERSION_INFO", value: [UInt8](repeating: 0, count: 52), valueLength: 52, isText: false,
                     children: [block("StringFileInfo", value: [], valueLength: 0, isText: true, children: [table])])
    }

    public static func le(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
    public static func le(_ value: UInt16) -> [UInt8] { (0..<2).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
}

public final class FakeProcess: LaunchedProcess {
    /// Not a possible process ID, so the code under test can't signal anything real.
    public static let nobody: Int32 = 99_999_999
    public let processIdentifier: Int32
    private let state = Mutex<(status: ExitStatus?, waiters: [CheckedContinuation<ExitStatus, Never>])>((nil, []))
    public let signals = Mutex<[Int32]>([])

    public init(status: ExitStatus? = nil, processIdentifier: Int32 = FakeProcess.nobody) {
        self.processIdentifier = processIdentifier
        state.withLock { $0.status = status }
    }

    public func end(_ status: ExitStatus) {
        let waiters = state.withLock { state in
            if state.status == nil { state.status = status }
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume(returning: status) }
    }
    public func waitForExit() async -> ExitStatus {
        await withCheckedContinuation { continuation in
            let status = state.withLock { state in
                if state.status == nil { state.waiters.append(continuation) }
                return state.status
            }
            if let status { continuation.resume(returning: status) }
        }
    }
    public func send(signal: Int32) {
        signals.withLock { $0.append(signal) }
        end(.killed(signal: signal))
    }
}

/// Behaves like Wine as far as the core can tell, without starting anything.
public final class FakeWine: ProcessLauncher, WineServerLocator, BottleProcessTable {
    public struct State {
        public var specs: [ProcessSpec] = []
        public var programs: [FakeProcess] = []
        public var servers: Set<String> = []
        public var setupStatus = ExitStatus.exited(0)
        public var setupHangs = false
        /// Whether setup leaves a service behind, which keeps the server.
        public var setupLeavesService = false
        /// What `BottleStore.processes` finds, by the path of the prefix. Tests fill it
        /// in, because starting a program here doesn't make a process.
        public var processes: [String: [BottleProcess]] = [:]
        public var signals: [(pid: Int32, signal: Int32)] = []
        /// Programs that only end when they are killed.
        public var stubborn: Set<Int32> = []
        /// The process that the next programs claim to be. Give them a real one that the
        /// test made when it matters whether they still run.
        public var processIdentifier = FakeProcess.nobody
        /// What `regedit` was given.
        public var registryFiles: [String] = []
    }
    public let state = Mutex(State())

    public func isServerRunning(prefix: URL) -> Bool { state.withLock { $0.servers.contains(prefix.path) } }

    public func processes(in bottles: [BottlePaths]) -> [BottlePaths: [BottleProcess]] {
        let all = state.withLock { $0.processes }
        return Dictionary(uniqueKeysWithValues: bottles.compactMap { paths in all[paths.prefix.path].map { (paths, $0) } })
    }

    public func send(signal: Int32, to process: BottleProcess) {
        state.withLock { state in
            state.signals.append((process.pid, signal))
            if signal != SIGKILL && state.stubborn.contains(process.pid) { return }
            state.processes = state.processes.mapValues { $0.filter { $0 != process } }
        }
    }

    public func launch(_ spec: ProcessSpec) throws -> any LaunchedProcess {
        let prefix = spec.environment["WINEPREFIX"]!
        state.withLock { $0.specs.append(spec) }
        if spec.executable.lastPathComponent == "wineserver" {
            if spec.arguments == ["-k"] {
                state.withLock { state in
                    state.servers.remove(prefix)
                    state.processes[prefix] = nil
                }
            }
            return spec.arguments == ["-w"] && isServerRunning(prefix: URL(filePath: prefix)) ? FakeProcess() : FakeProcess(status: .exited(0))
        }
        if spec.arguments.contains("wineboot") {
            let (status, hangs) = state.withLock { ($0.setupStatus, $0.setupHangs) }
            if hangs { return FakeProcess() }
            // An update finds the prefix in place.
            if status == .exited(0) && !FileManager.default.fileExists(atPath: prefix + "/system.reg") { try makePrefix(prefix, home: spec.environment["HOME"]!) }
            state.withLock { if $0.setupLeavesService { $0.servers.insert(prefix) } }
            return FakeProcess(status: status)
        }
        if spec.arguments.contains("regedit") {
            let text = (try? Data(contentsOf: URL(filePath: spec.environment["TMPDIR"]! + "/" + (spec.arguments.last?.split(separator: "\\").last ?? "")))).flatMap { String(data: $0, encoding: .utf16) }
            state.withLock { $0.registryFiles.append(text ?? "") }
            return FakeProcess(status: .exited(0))
        }
        return state.withLock { state in
            let process = FakeProcess(processIdentifier: state.processIdentifier)
            state.servers.insert(prefix)
            state.programs.append(process)
            return process
        }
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

/// A workspace in a temporary directory, with fake engines.
public struct TestWorkspace: Sendable {
    public let directory = TemporaryDirectory()
    public let wine = FakeWine()
    public let workspace: Workspace

    public var bottles: BottleStore { workspace.bottles }
    public var runner: ProgramRunner { workspace.runner }

    /// - Parameters:
    ///   - recipe: The `game.json` of one game.
    ///   - launcher: The `launcher.json` of one launcher.
    ///   - app: The app that updates replace. With `updates` and no app, a pretend one is made.
    public init(engines: [String] = ["engine-1"], recipe: String? = nil, launcher: String? = nil, app: URL? = nil, updates: (any UpdateSource)? = nil) throws {
        if let launcher { try directory.file("recipes/a-launcher/launcher.json", Data(launcher.utf8)) }
        if let recipe { try directory.file("recipes/a-game/game.json", Data(recipe.utf8)) }
        for engine in engines { try Self.addEngine(engine, in: directory) }
        try directory.file("sandboxed-wine", executable: true)
        try directory.file("fetch-prebuilt-engine.sh", Data(PretendInstaller.script.utf8), executable: true)
        var app = app
        if app == nil, updates != nil { app = try Self.addApp(version: "0.4", in: directory) }
        workspace = Workspace(
            enginesDirectory: directory.path("engines"), bottlesDirectory: directory.path("bottles"),
            sandboxTool: directory.path("sandboxed-wine"), recipesDirectory: directory.path("recipes"),
            engineTool: directory.path("fetch-prebuilt-engine.sh"),
            runtime: WineRuntime(processes: wine, servers: wine, table: wine), app: app, updates: updates)
    }

    /// A folder that passes for BrokeMyArm, for an update to replace.
    public static func addApp(version: String, in directory: TemporaryDirectory) throws -> URL {
        let information = ["CFBundleIdentifier": InstalledApp.bundleID, "CFBundleShortVersionString": version]
        let data = try PropertyListSerialization.data(fromPropertyList: information, format: .xml, options: 0)
        try directory.file("Apps/BrokeMyArm.app/Contents/Info.plist", data)
        return directory.path("Apps/BrokeMyArm.app")
    }

    /// Leaves behind what the last step of an update writes down, for the app to show.
    public func endUpdate(_ outcome: UpdateOutcome) throws {
        try directory.file("update/outcome.json", JSONEncoder().encode(outcome))
    }

    public static func addEngine(_ name: String, dxmt: Bool = true, windows: Bool = true, manifest: String? = nil, in directory: TemporaryDirectory) throws {
        try directory.file("engines/\(name)/bin/wine", executable: true)
        try directory.file("engines/\(name)/bin/wineserver", executable: true)
        for arch in ["i386", "x86_64"] {
            for dll in ["ntdll.dll", "wined3d.dll"] { try directory.file("engines/\(name)/lib/wine/\(arch)-windows/\(dll)") }
        }
        try directory.file("engines/\(name)/lib/wine/x86_64-unix/winemac.so", Data((windows ? "\0\u{1}_macdrv_functions\0" : "\0").utf8))
        if dxmt { try directory.file("engines/\(name)/lib/wine/x86_64-unix/winemetal.so") }
        if let manifest { try directory.file("engines/\(name)/engine.json", Data(manifest.utf8)) }
    }

    public func program(_ name: String = "games/game.exe", _ builder: PEBuilder = PEBuilder(imports: ["d3d11.dll"])) throws -> String {
        try directory.file(name, builder.build()).path
    }
}

/// Processor time that goes up by itself, without looking at the Mac.
public final class FakeMeter: SystemMeter {
    private let started = Date.now
    /// Cores that the whole Mac uses, and the programs' share of them by process ID.
    public let busy: Double, programs: [Int32: Double]
    public let isHot = false
    public let refreshRate: Double? = 120

    public init(busy: Double = 1.5, programs: [Int32: Double] = [:]) {
        self.busy = busy
        self.programs = programs
    }

    public func sample() -> ProcessorSample {
        let elapsed = Date.now.timeIntervalSince(started)
        return ProcessorSample(
            taken: .now, processes: programs.mapValues { .init(path: "/engine/bin/wine", seconds: $0 * elapsed) }, busySeconds: busy * elapsed)
    }

    /// Lines of Metal's overlay, one for each of the next `count` tenths of a second,
    /// written into a log as they come. Each has two frames of 50 ms.
    public static func write(_ count: Int, frames log: URL, process: Int32) async throws {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        for number in 1...count {
            let file = try FileHandle(forWritingTo: log)
            try file.seekToEnd()
            try file.write(contentsOf: Data("\(format.string(from: .now)) wine[\(process):1] metal-HUD: \(number * 2),1.0,1.0,50.00,4.00,50.00,6.00\n".utf8))
            try file.close()
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
