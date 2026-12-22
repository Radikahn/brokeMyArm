import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport

struct InstallationTests {
    let test: TestWorkspace
    var store: BottleStore { test.bottles }
    /// The person's home folder, so that "Downloads" can be tested.
    var runner: ProgramRunner { ProgramRunner(store: store, sandboxTool: test.runner.sandboxTool, personalHome: test.directory.path("home")) }

    init() throws {
        test = try TestWorkspace()
        try FileManager.default.createDirectory(at: test.directory.path("home/Downloads"), withIntermediateDirectories: true)
    }

    private func installer(_ path: String = "disc/Tiny Orbit/setup.exe") throws -> URL { try test.directory.file(path, PEBuilder(imports: ["user32.dll"]).build()) }
    private var bottles: [Bottle] { get throws { try store.list().bottles } }

    /// Puts a program where an installer would.
    private func put(_ path: String, _ data: Data = PEBuilder(imports: ["d3d11.dll"]).build(), in id: Bottle.ID) throws {
        let file = store.paths(id).driveC.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }

    // MARK: Running

    @Test func runsInASandboxedBottleOfItsOwn() async throws {
        let running = try await runner.install(NewInstallation(name: "Tiny Orbit", installer: installer()))
        #expect(running.plan.isSandboxed && running.plan.desktop == nil)
        let arguments = running.plan.process.arguments
        #expect(arguments.last == test.directory.path("disc/Tiny Orbit/setup.exe").path)
        // It needs its other files, which it can read but not change.
        #expect(arguments[arguments.firstIndex(of: "--read")! + 1] == test.directory.path("disc/Tiny Orbit").path)
        let bottle = try #require(try bottles.first)
        #expect(bottle.name == "Tiny Orbit" && bottle.settings.sandbox && bottle.settings.games.isEmpty && bottle.settings.installation != nil)
        try await runner.stop(bottle.id)
        _ = try await runner.launchInstaller(in: bottle.id)
        try await runner.stop(bottle.id)
    }

    @Test func fromDownloads() async throws {
        let setup = try installer("home/Downloads/setup_orbit.exe")
        try test.directory.file("home/Downloads/setup_orbit-1.bin", Data(count: 100))
        try test.directory.file("home/Downloads/setup_orbit-notes.txt")
        try test.directory.file("home/Downloads/tax.pdf")
        let running = try await runner.install(NewInstallation(name: "Orbit", installer: setup))
        #expect(!running.plan.process.arguments.contains("--read"), "It mustn't see the rest of Downloads")
        let folder = store.paths(running.bottle).driveC.appending(path: ProgramRunner.installerFolder)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["setup_orbit.exe", "setup_orbit-1.bin"])
        try await runner.stop(running.bottle)

        try put("Program Files/Orbit/orbit.exe", in: running.bottle)
        let found = try await store.installedPrograms(in: running.bottle)
        #expect(found.map(\.path) == [#"C:\Program Files\Orbit\orbit.exe"#])
        _ = try await store.finishInstallation(running.bottle, with: found[0])
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(FileManager.default.fileExists(atPath: setup.path))
    }

    @Test func withoutTheSandbox() async throws {
        let setup = try installer("home/Downloads/steam_setup.exe")
        let running = try await runner.install(NewInstallation(name: "Launcher", installer: setup, isSandboxed: false))
        let bottle = try store.bottle(running.bottle), process = running.plan.process
        #expect(!running.plan.isSandboxed && !bottle.settings.sandbox)
        // It can read Downloads anyway, so it isn't copied.
        #expect(process.arguments == [setup.path] && process.executable.lastPathComponent != "sandboxed-wine")
        #expect(!FileManager.default.fileExists(atPath: bottle.paths.driveC.appending(path: ProgramRunner.installerFolder).path))
        // Wine links Documents and so on to folders in here.
        #expect(process.environment["HOME"] == bottle.paths.home.path)
        try await runner.stop(bottle.id)

        try put("Program Files/Launcher/launcher.exe", in: bottle.id)
        let ref = try await store.finishInstallation(bottle.id, with: try #require(try await store.installedPrograms(in: bottle.id).first))
        #expect(try await !runner.launch(game: ref.game, in: bottle.id).plan.isSandboxed)
        try await runner.stop(bottle.id)
    }

    @Test func aPackage() async throws {
        let package = try test.directory.file("disc/Orbit.msi", Data("not a program".utf8))
        // Fake Wine doesn't bring this one.
        let bottle = try await store.create(name: "Any")
        try put("windows/system32/msiexec.exe", in: bottle.id)
        _ = try await store.updateSettings(bottle.id) { $0.installation = Installation(installer: package.path, started: .now) }
        let running = try await runner.launchInstaller(in: bottle.id)
        #expect(running.plan.process.arguments.suffix(2) == ["/i", "Z:" + package.path.replacing("/", with: "\\")])
        #expect(running.plan.process.workingDirectory.lastPathComponent == "disc")
        try await runner.stop(bottle.id)
    }

    @Test func aFailureLeavesNoBottle() async throws {
        await #expect(throws: CoreError.self) { try await runner.install(NewInstallation(name: "A", installer: test.directory.path("gone.exe"))) }
        let text = try test.directory.file("disc/readme.exe", Data("hello".utf8))
        await #expect(throws: CoreError.self) { try await runner.install(NewInstallation(name: "A", installer: text)) }
        let blocked = ProgramRunner(store: store, sandboxTool: nil)
        let setup = try installer()
        await #expect(throws: CoreError.sandboxToolMissing) { try await blocked.install(NewInstallation(name: "A", installer: setup)) }
        #expect(try bottles.isEmpty)
    }

    // MARK: Finding what was installed

    @Test func theGameComesFirst() async throws {
        let id = try await runner.install(NewInstallation(name: "Orbit", installer: installer())).bottle
        let users = "users/me/AppData/Roaming/Microsoft/Windows/Start Menu/Programs/"
        try put("Program Files (x86)/Tiny Orbit/bin/o2.exe", in: id)
        try put("Program Files (x86)/Tiny Orbit/bigger tool.exe", PEBuilder(is64: true, imports: ["d3d11.dll"]).build() + Data(count: 3_000_000), in: id)
        try put("Program Files (x86)/Tiny Orbit/unins000.exe", in: id)
        // Installers keep the dates that files had when the game was made.
        let old = store.paths(id).driveC.appending(path: "Program Files (x86)/Tiny Orbit/bin/o2.exe")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_350_000_000)], ofItemAtPath: old.path)
        try put("Program Files (x86)/Tiny Orbit/redist/vcredist.exe", in: id)
        try put("windows/system32/new.exe", in: id)
        try put(users + "Tiny Orbit™.lnk", Self.shortcut(to: #"C:\Program Files (x86)\TINY Orbit\bin\o2.exe"#, arguments: #"-w "a b""#), in: id)
        try put(users + "Uninstall Tiny Orbit.lnk", Self.shortcut(to: #"C:\Program Files (x86)\Tiny Orbit\unins000.exe"#), in: id)
        try put(users + "Manual.lnk", Self.shortcut(to: #"C:\Program Files (x86)\Tiny Orbit\manual.pdf"#), in: id)
        try put(users + "Broken.lnk", Data([0x4C, 0, 0, 0, 1]), in: id)
        // A link that leads out of the bottle.
        _ = try installer("elsewhere/secret.exe")
        try FileManager.default.createSymbolicLink(at: store.paths(id).driveC.appending(path: "out"), withDestinationURL: test.directory.path("elsewhere"))

        let found = try await store.installedPrograms(in: id)
        #expect(found.prefix(2).map(\.program.name) == ["o2.exe", "bigger tool.exe"] && Set(found.dropFirst(2).map(\.program.name)) == ["vcredist.exe", "unins000.exe"])
        let game = try #require(found.first)
        #expect(game.name == "Tiny Orbit" && game.arguments == ["-w", "a b"] && game.hasShortcut && game.role == .game)
        #expect(!found.contains { $0.path.contains("secret") || $0.path.contains("new.exe") })
        #expect(found.filter { $0.role == .support }.count == 2)

        try await runner.stop(id)
        let ref = try await store.finishInstallation(id, with: game)
        let listed = try store.game(ref.game, in: id)
        #expect(listed.name == "Tiny Orbit" && listed.folder == #"C:\Program Files (x86)\Tiny Orbit"# && listed.program.hasSuffix(#"\bin\o2.exe"#) && listed.arguments == ["-w", "a b"])
        #expect(try store.bottle(id).settings.installation == nil)
        #expect(try await store.installedPrograms(in: id).isEmpty)
        _ = try await runner.launch(game: ref.game, in: id)
        try await runner.stop(id)
    }

    /// Wine's own programs, such as its Internet Explorer, were there before.
    @Test func onlyWhatIsNew() async throws {
        let bottle = try await store.create(name: "Any")
        try put("Program Files/Internet Explorer/iexplore.exe", in: bottle.id)
        _ = try await store.updateSettings(bottle.id) { $0.installation = Installation(installer: "/x/setup.exe", started: .now + 60) }
        #expect(try await store.installedPrograms(in: bottle.id).isEmpty)
    }

    @Test(arguments: [("setup.exe", "disc", "disc"), ("setup_tiny_orbit_1.2.3.exe", "x", "Tiny Orbit"), ("Tiny Orbit Installer.exe", "x", "Tiny Orbit"), ("setup.exe", "Downloads", "New Game"), ("Orbit-Setup.msi", "x", "Orbit-Setup")])
    func names(file: String, folder: String, name: String) throws {
        #expect(NewInstallation.suggestedName(for: try installer("names/\(folder)/\(file)")) == name)
    }

    // MARK: Shortcuts

    static func shortcut(to path: String, arguments: String? = nil, wide: Bool = false) -> Data {
        var flags: UInt32 = 0x3 | 0x80, link = PEBuilder.le(UInt32(0x4C)) + [UInt8](repeating: 0, count: 16)
        if arguments != nil { flags |= 0x20 }
        link += PEBuilder.le(flags) + [UInt8](repeating: 0, count: 0x4C - 24)
        link += PEBuilder.le(UInt16(4)) + [0, 0, 0, 0]
        let text: [UInt8] = Array(path.utf8) + [0], unicode: [UInt8] = path.utf16.flatMap { (unit: UInt16) in PEBuilder.le(unit) } + [0, 0], header: UInt32 = wide ? 0x24 : 0x1C
        var info = PEBuilder.le(header) + PEBuilder.le(UInt32(1)) + PEBuilder.le(UInt32(0)) + PEBuilder.le(header) + PEBuilder.le(UInt32(0)) + PEBuilder.le(UInt32(0))
        if wide { info += PEBuilder.le(header + 1) + PEBuilder.le(UInt32(0)) + [0] + unicode } else { info += text }
        link += PEBuilder.le(UInt32(info.count + 4)) + info
        if let arguments { link += PEBuilder.le(UInt16(arguments.utf16.count)) + arguments.utf16.flatMap { (unit: UInt16) in PEBuilder.le(unit) } }
        return Data(link)
    }

    @Test func shortcutFormats() throws {
        #expect(Shortcut(Self.shortcut(to: #"C:\a b\c.exe"#))?.target == #"C:\a b\c.exe"#)
        #expect(Shortcut(Self.shortcut(to: #"C:\Ō\c.exe"#, wide: true))?.target == #"C:\Ō\c.exe"#)
        #expect(Shortcut(Self.shortcut(to: #"\\server\c.exe"#)) == nil)
        // Whatever an installer leaves there, it mustn't crash the app.
        let whole = Self.shortcut(to: #"C:\a\c.exe"#, arguments: "-x")
        for length in 0..<whole.count { _ = Shortcut(whole.prefix(length)) }
        for position in 0..<whole.count {
            var damaged = whole
            damaged[position] = 0xFF
            _ = Shortcut(damaged)
        }
    }
}
