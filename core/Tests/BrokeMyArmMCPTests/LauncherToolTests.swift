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

    @Test func installingAsksFirst() async throws {
        let test = try await server()
        let setup = try test.test.directory.file("downloads/MoonbaseSetup.exe", PEBuilder().build())
        let folder = test.test.directory.path("games")
        async let answer = test.call("install_launcher", ["launcher": "moonbase", "installer": .string(setup.path), "games_folder": .string(folder.path)])
        let question = try await test.person(says: true)
        #expect(question.message.contains("in the sandbox with internet") && question.message.contains("Nobody has tried Moonbase"), "\(question.message)")
        _ = try await answer
        try await test.started()
        let bottle = try test.store.bottle(named: "Moonbase")
        #expect(bottle.settings.sandboxLevel == .withInternet && bottle.settings.launcher?.recipe == "moonbase" && bottle.settings.folders.map(\.letter) == ["D"])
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

    @Test func aGameCanHaveAWindowOfItsOwn() async throws {
        let test = try await server()
        let id = try await install(test)
        let common = test.store.paths(id).driveC.appending(path: "Program Files/Moonbase/steamapps/common")
        // Both games have a game.exe, and one has a program of its own too.
        try PEBuilder().build().write(to: common.appending(path: "Lunar Drift/lunar.exe"))
        runs(test, id, [TestLauncher.process(1)])
        func files() -> [String] { test.test.wine.state.withLock { $0.registryFiles.filter { $0.contains("Desktops") || $0.contains(#""Desktop"=-"#) } } }

        let answer = try await test.call("set_launcher_game_window", ["game": "Lunar Drift", "window": "1024x768", "full_screen": true])
        #expect(answer["window"] == "1024x768" && answer["full_screen"] == true)
        let written = try #require(files().last)
        #expect(written.contains(#"AppDefaults\lunar.exe\Explorer]"#) && written.contains(#""Desktop"="Lunar-Drift""#))
        #expect(written.contains(#""PresentedFullScreen"="y""#) && written.contains(#""Lunar-Drift"="1024x768""#))
        // The other game didn't ask, so the name they share is left alone, as is the launcher.
        #expect(!written.contains("game.exe") && !written.contains("moonbase.exe"))
        let games = try await test.call("get_bottle", ["bottle": "Moonbase"])["launcher"]?["games"]?.items
        #expect(games?.compactMap { $0["window"]?.text } == ["1024x768, full screen"])

        _ = try await test.call("set_launcher_game_window", ["game": "Lunar Drift", "window": "launcher"])
        #expect(try #require(files().last).contains(#""Desktop"=-"#))
        #expect(try test.store.bottle(named: "Moonbase").settings.launcher?.gameWindows == nil)
    }

    /// What Wine's registry says after all files that were added to it: each program's desktop.
    private func desktops(_ test: TestServer) -> [String: String] {
        var result: [String: String] = [:], program: String?
        for line in test.test.wine.state.withLock({ $0.registryFiles }).joined(separator: "\r\n").components(separatedBy: "\r\n") {
            // Names in the registry ignore case.
            if line.hasPrefix("[") { program = line.wholeMatch(of: /.*AppDefaults\\(.+)\\Explorer\]/).map { String($0.1).lowercased() } }
            guard let program, let value = line.wholeMatch(of: /"Desktop"=(.+)/)?.1 else { continue }
            result[program] = value == "-" ? nil : String(value)
        }
        return result
    }

    @Test func windowsAreForTheProgramsThatGamesReallyHave() async throws {
        let test = try await server()
        let id = try await install(test)
        let folder = test.store.paths(id).driveC.appending(path: "Program Files/Moonbase/steamapps/common/Lunar Drift")
        try FileManager.default.createDirectory(at: folder.appending(path: "bin/x64"), withIntermediateDirectories: true)
        try PEBuilder().build().write(to: folder.appending(path: "bin/x64/deep.exe"))
        try PEBuilder().build().write(to: folder.appending(path: "lunar.exe"))
        runs(test, id, [TestLauncher.process(1)])
        try await test.test.runner.setGameWindow(GameWindow(), for: "12", in: id)
        #expect(Set(desktops(test).keys) == ["lunar.exe", "deep.exe"])
        // An update can change the case of a name.
        try FileManager.default.moveItem(at: folder.appending(path: "lunar.exe"), to: folder.appending(path: "Lunar.exe"))
        try await test.test.runner.setGameWindow(GameWindow(startsInFullScreen: true), for: "12", in: id)
        #expect(desktops(test)["lunar.exe"] != nil)
    }

    /// Wine's server makes the connections, and stays for the launcher that starts next.
    @Test func settingUpWindowsDoesNotTakeTheInternetAway() async throws {
        let test = try await server()
        let id = try await install(test)
        _ = try await test.store.setSandbox(id, .withInternet)
        try await test.test.runner.setGameWindow(GameWindow(), for: "12", in: id)
        try PEBuilder().build().write(to: test.store.paths(id).driveC.appending(path: "Program Files/Moonbase/steamapps/common/Lunar Drift/lunar.exe"))
        _ = try await test.test.runner.openLauncher(in: id)
        let imports = test.test.wine.state.withLock { $0.specs.filter { $0.arguments.contains("regedit") && $0.arguments.contains("--engine") } }
        #expect(!imports.isEmpty && imports.allSatisfy { $0.arguments.contains("--internet") })
    }

    @Test func aBrokenListOfGamesDoesNotKeepTheLauncherClosed() async throws {
        let test = try await server()
        let id = try await install(test)
        _ = try await test.call("set_launcher_game_window", ["game": "Lunar Drift", "window": "1024x768"])
        let list = test.store.paths(id).driveC.appending(path: "Program Files/Moonbase/steamapps/libraryfolders.vdf")
        try FileManager.default.createSymbolicLink(at: list, withDestinationURL: test.test.directory.path("elsewhere"))
        let recipe = try #require(try test.test.runner.launcher(in: id))
        await #expect(throws: (any Error).self) { try await test.store.launcherLibrary(recipe, in: id) }
        _ = try await test.test.runner.openLauncher(in: id)
        try await test.started()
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
        let id = try await test.test.runner.install(NewInstallation(name: "Comet", installer: setup, sandbox: .off, launcher: recipe)).bottle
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
