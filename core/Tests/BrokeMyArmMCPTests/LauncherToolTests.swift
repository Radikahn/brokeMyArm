import BrokeMyArmCore
import BrokeMyArmTestSupport
import Foundation
import Testing
@testable import BrokeMyArmMCP

struct LauncherToolTests {
    private func server() async throws -> TestServer { try await TestServer(launcher: TestLauncher.recipe) }

    /// A bottle with the launcher installed in it, not running.
    private func install(_ test: TestServer) async throws -> Bottle.ID {
        let setup = try test.test.directory.file("downloads/MoonbaseSetup.exe", PEBuilder().build())
        let recipe = try #require(test.test.runner.recipes.launcher("moonbase"))
        let id = try await test.test.runner.install(NewInstallation(name: "Moonbase", installer: setup, sandbox: .off, launcher: recipe)).bottle
        try TestLauncher.fill(test.store.paths(id))
        _ = try await test.test.runner.stop(id)
        return id
    }

    private func runs(_ test: TestServer, _ id: Bottle.ID, _ processes: [BottleProcess]) {
        let prefix = test.store.paths(id).prefix.path
        test.test.wine.state.withLock { $0.processes[prefix] = processes; $0.servers.insert(prefix) }
    }

    @Test func installingAsksFirstAndMakesNoSandbox() async throws {
        let test = try await server()
        let setup = try test.test.directory.file("downloads/MoonbaseSetup.exe", PEBuilder().build())
        let folder = test.test.directory.path("games")
        async let answer = test.call("install_launcher", ["launcher": "moonbase", "installer": .string(setup.path), "games_folder": .string(folder.path)])
        let question = try await test.person(says: true)
        #expect(question.message.contains("without a sandbox"))
        _ = try await answer
        for _ in 0..<200 where test.test.wine.state.withLock({ $0.programs.count < 2 }) { try await Task.sleep(for: .milliseconds(20)) }
        let bottle = try test.store.bottle(named: "Moonbase")
        #expect(!bottle.settings.sandbox && bottle.settings.launcher?.recipe == "moonbase" && bottle.settings.folders.map(\.letter) == ["D"])
        test.test.wine.state.withLock { $0.programs.last }?.end(.exited(0))
    }

    @Test func gamesAreListedAndQuittingOneLeavesTheLauncher() async throws {
        let test = try await server()
        let id = try await install(test)
        runs(test, id, [TestLauncher.process(1), TestLauncher.process(2, game: "Lunar Drift")])
        let bottle = try await test.call("get_bottle", ["bottle": "Moonbase"])
        #expect(bottle["launcher"]?["state"] == "running")
        #expect(bottle["launcher"]?["games"]?.items?.map { $0["state"]?.text } == ["stopped", "running"])
        let listed = try await test.call("list_library")
        #expect(listed["launchers_available"]?.items?.first?["id"] == "moonbase")

        async let quit = test.call("quit_launcher", ["bottle": "Moonbase", "game": "Lunar Drift"])
        _ = try await test.person(says: true)
        #expect(try await quit["result"]?["was_running"] == true)
        #expect(test.test.wine.state.withLock { $0.signals.map(\.pid) } == [2])
    }

    @Test func playingGoesThroughTheLauncher() async throws {
        let test = try await server()
        _ = try await install(test)
        _ = try await test.call("play_game", ["game": "Comet Chess", "watch_seconds": 0])
        #expect(test.test.wine.state.withLock { $0.specs.last?.arguments.suffix(2) } == ["-play", "15"])
        await #expect(try test.error("play_game", ["game": "Nothing"]).contains("Nothing"))
    }

    @Test func aBlackWindowCanBeTriedTheOtherWay() async throws {
        let test = try await server()
        _ = try await install(test)
        #expect(try await test.call("get_bottle", ["bottle": "Moonbase"])["launcher"]?["browser"] == "one-process")
        await #expect(try test.error("update_bottle", ["bottle": "Moonbase", "launcher_browser": "separate-process"]).contains("cross-process-windows"))

        for engine in ["engine-1", "engine-2"] { try test.test.directory.file("engines/\(engine)/engine.json", Data(#"{"manifestVersion": 1, "features": ["cross-process-windows"]}"#.utf8)) }
        let changed = try await test.call("update_bottle", ["bottle": "Moonbase", "launcher_browser": "separate-process"])
        #expect(changed["result"]?["launcher_browser"] == "separate-process")
        #expect(try test.store.bottle(named: "Moonbase").settings.launcher?.browser == .separateProcess)
    }

    @Test func aLauncherThatListsItsGamesInTheRegistry() async throws {
        let test = try await TestServer(launcher: TestRegistryLauncher.recipe)
        let setup = try test.test.directory.file("downloads/CometSetup.exe", PEBuilder().build())
        let recipe = try #require(test.test.runner.recipes.launcher("comet"))
        let id = try await test.test.runner.install(NewInstallation(name: "Comet", installer: setup, isSandboxed: false, launcher: recipe)).bottle
        try TestRegistryLauncher.fill(test.store.paths(id))
        _ = try await test.test.runner.stop(id)

        let launcher = try await test.call("get_bottle", ["bottle": "Comet"])["launcher"]
        #expect(launcher?["games"]?.items?.map { $0["name"]?.text } == ["Far Comet", "Slow Comet"])
        #expect(launcher?["games"]?.items?.map { $0["installed"] } == [true, false])

        _ = try await test.call("play_game", ["game": "Far Comet", "watch_seconds": 0])
        #expect(test.test.wine.state.withLock { $0.specs.last?.arguments.suffix(3) } == ["-run", "1", #"/path=C:\Comet Games\Far Comet"#])

        runs(test, id, [BottleProcess(pid: 1, started: Date(timeIntervalSince1970: 1), program: #"C:\Program Files\Comet\comet.exe"#)])
        let quit = try await test.call("quit_launcher", ["bottle": "Comet"])
        #expect(quit["asked_to_quit"] ?? quit["result"]?["asked_to_quit"] == false)
    }
}
