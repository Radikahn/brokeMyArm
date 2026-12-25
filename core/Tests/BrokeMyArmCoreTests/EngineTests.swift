import BrokeMyArmTestSupport
@testable import BrokeMyArmCore
import Foundation
import Synchronization
import Testing

struct EngineInstallTests {
    private static let own = "local-wine-12.0-rc3-dxmt-0.81"
    private static let old = "prebuilt-wine-8.16-3shain-dxmt-0.81", new = "prebuilt-wine-11.23-dxmt-0.81"
    let test: TestWorkspace
    var installer: EngineInstaller { test.workspace.engineInstaller }

    init() throws { test = try TestWorkspace(engines: []) }

    private func installedNames() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: test.directory.path("engines").path)) ?? []).sorted()
    }

    @Test func listsTheRecommendedOneFirst() async throws {
        let list = try await installer.available()
        #expect(list.map(\.id) == [Self.own, Self.old, Self.new] && list.map(\.isRecommended) == [true, false, false])
        #expect(list.map(\.displayName) == ["Wine 12.0-rc3 with DXMT 0.81", "Wine 8.16 with DXMT 0.81", "Wine 11.23 with DXMT 0.81"])
        #expect(list[0].downloadSize == 212_012_832 && list[0].purpose.contains("for launchers"))
    }

    @Test func theRealScriptListsThem() async throws {
        let script = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../tools/fetch-prebuilt-engine.sh").standardizedFileURL
        let list = try await EngineInstaller(engines: test.workspace.engines, tool: script).available()
        #expect(list.count == 3 && list[0].id.hasPrefix("local-wine-") && list.dropFirst().map(\.id) == [Engine.provenID, Engine.testID])
        #expect(list.allSatisfy { $0.downloadSize > 200_000_000 && $0.neededSpace >= $0.installedSize + $0.downloadSize && !$0.purpose.isEmpty })
    }

    /// What tells a person which engine to use for what.
    @Test func whatAnEngineIsGoodFor() throws {
        func purpose(_ features: [String]?) -> String { Engine.purpose(id: "own", manifest: EngineManifest(manifestVersion: 1, features: features)) ?? "" }
        #expect(purpose(["browser-arguments"]).contains("for launchers"))
        for features in [nil, [], ["resizable-desktop"]] { #expect(purpose(features).contains("can't show launchers")) }
        for id in [Engine.provenID, Engine.testID] { #expect(Engine.purpose(id: id, manifest: nil)?.contains("can't show launchers") == true) }
        // Our own one that can be downloaded, and has no manifest yet.
        #expect(Engine.purpose(id: Self.own + "-0a1b2c3d", manifest: nil)?.contains("for launchers") == true)
        #expect(Engine.purpose(id: "other", manifest: nil) == nil)
    }

    @Test func installsOurOwn() async throws {
        let engine = try await installer.install("wine-12.0-rc3")
        #expect(engine.id == Self.own && installedNames() == [Self.own])
        // What the list says about it is what it says itself.
        let listed = try #require(try await installer.available().first)
        #expect(engine.displayName == listed.displayName && engine.purpose == listed.purpose && engine.caution(for: .bits32) == nil)
    }

    @Test func installsWithProgress() async throws {
        let steps = Mutex<[EngineProgress]>([])
        let engine = try await installer.install("wine-8.16-3shain") { step in steps.withLock { $0.append(step) } }
        #expect(engine.id == Self.old && engine.methods.contains(.dxmt) && installedNames() == [Self.old])
        let seen = steps.withLock { $0 }
        #expect(seen == [.preparing, .downloading(CopyProgress(copied: 100_000_000, total: 300_000_000)),
                         .downloading(CopyProgress(copied: 300_000_000, total: 300_000_000)), .unpacking])
        // Again, by its other name, and even without room for it.
        try test.setInstallerMode("huge")
        #expect(try await installer.install(Self.old).id == Self.old)
    }

    @Test(arguments: ["offline", "checksum", "crash"]) func saysWhatWentWrong(mode: String) async throws {
        try test.setInstallerMode(mode)
        let expected = ["offline": "internet connection", "checksum": "thrown away", "crash": "something odd"][mode]!
        await #expect { try await installer.install(Self.old) } throws: {
            guard case CoreError.engineInstallFailed("Wine 8.16 with DXMT 0.81", let reason) = $0 else { return false }
            return reason.contains(expected)
        }
        #expect(installedNames().isEmpty)
    }

    @Test func checksTheFreeSpaceFirst() async throws {
        try test.setInstallerMode("huge")
        let steps = Mutex<[EngineProgress]>([])
        await #expect { try await installer.install(Self.old) { step in steps.withLock { $0.append(step) } } } throws: {
            guard case CoreError.notEnoughSpace(9_000_000_000_000_000, _) = $0 else { return false }
            return true
        }
        #expect(steps.withLock { $0 } == [.preparing])
    }

    @Test func reportsADiskThatFillsUp() async throws {
        try test.setInstallerMode("space")
        await #expect { try await installer.install(Self.old) } throws: { if case CoreError.notEnoughSpace = $0 { true } else { false } }
    }

    @Test func cancellingWaitsForTheCleanUp() async throws {
        try test.setInstallerMode("slow")
        let (started, continuation) = AsyncStream<Void>.makeStream()
        let installer = installer
        let task = Task { try await installer.install(Self.old) { if case .downloading = $0 { continuation.yield() } } }
        for await _ in started { break }
        #expect(installedNames() == [".pretend-work"])
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(installedNames().isEmpty)
    }

    @Test func refusesOthers() async throws {
        await #expect(throws: CoreError.engineNotReadyMade(name: "wine-1", available: ["wine-12.0-rc3", "wine-8.16-3shain", "wine-11.23"])) { try await installer.install("wine-1") }
        await #expect(throws: CoreError.engineToolMissing) { try await EngineInstaller(engines: test.workspace.engines, tool: nil).available() }
    }
}

struct EngineRemovalTests {
    let test: TestWorkspace

    init() throws { test = try TestWorkspace(engines: ["engine-1", "engine-2"]) }

    private var names: [String] { (try? FileManager.default.contentsOfDirectory(atPath: test.directory.path("engines").path).sorted()) ?? [] }

    @Test func removesOnlyThatEngine() async throws {
        try test.directory.file("outside/file")
        try FileManager.default.createSymbolicLink(at: test.directory.path("engines/engine-1/link"), withDestinationURL: test.directory.path("outside"))
        try test.directory.file("engines/.deleting-old/file")
        #expect(try await test.workspace.engines.size(of: "engine-1") > 0)
        try await test.bottles.removeEngine("engine-1")
        #expect(names == ["engine-2"] && FileManager.default.fileExists(atPath: test.directory.path("outside/file").path))
    }

    @Test func refusesWhileABottleUsesIt() async throws {
        _ = try await test.bottles.create(name: "Games", engine: "engine-1")
        let byHand = try await test.bottles.create(name: "Default", engine: "engine-1")
        _ = try await test.bottles.updateSettings(byHand.id) { $0.engine = nil }
        // The default is the highest name.
        #expect(try test.bottles.bottlesByEngine() == ["engine-1": ["Games"], "engine-2": ["Default"]])
        await #expect(throws: CoreError.engineInUse(engine: "engine-1", bottles: ["Games"])) { try await test.bottles.removeEngine("engine-1") }
        await #expect(throws: CoreError.engineInUse(engine: "engine-2", bottles: ["Default"])) { try await test.bottles.removeEngine("engine-2") }
        #expect(names == ["engine-1", "engine-2"])
    }

    @Test func aDamagedBottleCountsToo() async throws {
        let bottle = try await test.bottles.create(name: "Broken", engine: "engine-1")
        let text = try String(contentsOf: bottle.paths.settings, encoding: .utf8)
        try Data((text + "}").utf8).write(to: bottle.paths.settings)
        await #expect(throws: CoreError.engineInUse(engine: "engine-1", bottles: ["\(bottle.id) (damaged)"])) { try await test.bottles.removeEngine("engine-1") }
        try await test.bottles.removeEngine("engine-2")
    }

    @Test func refusesWhileABottleIsBeingMade() async throws {
        test.wine.state.withLock { $0.setupHangs = true }
        let bottles = test.bottles
        let making = Task { try await bottles.create(name: "New", engine: "engine-1") }
        while test.wine.state.withLock({ $0.specs.isEmpty }) { try await Task.sleep(for: .milliseconds(10)) }
        await #expect(throws: CoreError.bottleBusy) { try await bottles.removeEngine("engine-1") }
        making.cancel()
        _ = try? await making.value
        try await bottles.removeEngine("engine-1")
    }

    @Test func refusesWhileAProgramRunsFromIt() async throws {
        // Any program of ours that waits: this one reads until its input ends. macOS
        // doesn't run copies of its own programs.
        let program = test.directory.path("engines/engine-1/bin/waits"), input = Pipe()
        try FileManager.default.copyItem(at: #require(LogWriterTool.url), to: program)
        let process = Process()
        process.executableURL = program
        process.arguments = [test.directory.path("log").path]
        process.standardInput = input
        try process.run()
        defer { try? input.fileHandleForWriting.close() }
        await #expect(throws: CoreError.engineRunning(engine: "engine-1")) { try await test.bottles.removeEngine("engine-1") }
    }

    @Test(arguments: ["..", "../outside", "", ".", ".hidden", "engine-1/", "engine-1/../engine-2"]) func takesOnlyNamesOfEngines(name: String) async throws {
        await #expect(throws: CoreError.engineNotFound(name: name, available: ["engine-2", "engine-1"])) { try await test.bottles.removeEngine(name) }
        #expect(names == ["engine-1", "engine-2"])
    }

    @Test func refusesALink() async throws {
        let real = test.directory.path("real-engine")
        try FileManager.default.moveItem(at: test.directory.path("engines/engine-1"), to: real)
        try FileManager.default.createSymbolicLink(at: test.directory.path("engines/engine-1"), withDestinationURL: real)
        await #expect { try await test.bottles.removeEngine("engine-1") } throws: { if case CoreError.bottleUnsafe = $0 { true } else { false } }
        #expect(FileManager.default.fileExists(atPath: real.appending(path: "bin/wine").path))
    }
}
