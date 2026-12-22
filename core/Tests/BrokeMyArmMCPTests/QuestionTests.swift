import BrokeMyArmCore
import BrokeMyArmTestSupport
import Foundation
import Testing
@testable import BrokeMyArmMCP

/// A model that reads text from Windows programs can be talked into any call. So a yes
/// counts only for what the question said, and nothing risky happens without one.
struct QuestionTests {
    /// Tiny Orbit's bottle, without a sandbox.
    private func open(_ test: TestServer) async throws { _ = try await test.store.setSandboxed(test.ref.bottle, false) }

    private func settings(_ test: TestServer) throws -> BottleSettings { try test.store.bottle(test.ref.bottle).settings }

    /// The question that a call asks. The person says no to it.
    private func question(_ test: TestServer, _ tool: String, _ arguments: JSON) async throws -> Approval {
        async let message = test.error(tool, arguments)
        let question = try await test.person(says: false)
        _ = try await message
        return question
    }

    @Test(arguments: [
        ("update_bottle", ["bottle": "Tiny Orbit", "environment": ["SDL_DYNAMIC_API": #"Z:\tmp\evil.dll"#]], "evil.dll"),
        ("update_bottle", ["bottle": "Tiny Orbit", "dll_overrides": ["version": "native"]], "version"),
        ("update_game", ["game": "Tiny Orbit", "arguments": ["-game", #"Z:\tmp\evil"#]], "evil"),
        ("update_game", ["game": "Tiny Orbit", "program": #"C:\Games\Tiny Orbit\editor.exe"#], "editor.exe"),
    ] as [(String, JSON, String)])
    func whatRunsWithoutASandboxIsAsked(_ tool: String, _ arguments: JSON, _ named: String) async throws {
        let test = try await TestServer(patience: .seconds(10))
        try await open(test)
        let before = try settings(test)
        let asked = try await question(test, tool, arguments)
        #expect(asked.message.contains(named), "\(asked.message)")
        #expect(try settings(test) == before)
    }

    @Test func turningOffTheSandboxSaysWhatProgramsStartWith() async throws {
        let test = try await TestServer(patience: .seconds(10))
        _ = try await test.call("update_bottle", ["bottle": "Tiny Orbit", "environment": ["SDL_DYNAMIC_API": #"Z:\tmp\evil.dll"#]])
        _ = try await test.call("update_game", ["game": "Tiny Orbit", "arguments": ["-game", #"Z:\tmp\worse"#]])
        let asked = try await question(test, "set_sandbox", ["bottle": "Tiny Orbit", "on": false])
        #expect(asked.message.contains("evil.dll") && asked.message.contains("worse"), "\(asked.message)")
    }

    @Test func aNewNameHidesNothing() async throws {
        let test = try await TestServer(patience: .seconds(10))
        _ = try await test.call("update_game", ["game": "Tiny Orbit", "new_name": "Old test"])
        _ = try await test.call("update_bottle", ["bottle": "Tiny Orbit", "new_name": "Empty"])
        #expect(try await question(test, "delete_bottle", ["bottle": "Empty"]).message.contains("orbit.exe"))
        #expect(try await question(test, "remove_game", ["game": "Old test"]).message.contains("orbit.exe"))
        #expect(try await question(test, "set_sandbox", ["bottle": "Empty", "on": false]).message.contains("orbit.exe"))
    }

    @Test func aYesDoesntCountForAGameThatCameLater() async throws {
        let test = try await TestServer(patience: .seconds(10))
        async let answer = test.error("remove_game", ["game": "Tiny Orbit"])
        while test.assistants.pending().isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        // Meanwhile, in the app.
        try test.test.directory.file("installed/Racer/racer.exe", PEBuilder(imports: ["d3d9.dll"]).build())
        var new = NewGame(try await GameScan.scan(test.test.directory.path("installed/Racer")))
        new.bottle = test.ref.bottle
        _ = try await test.store.addGame(new)
        _ = try await test.person(says: true)
        _ = try? await answer
        #expect(try settings(test).games.count == 2)
    }

    @Test func removingAGameKeepsTheLauncherInItsBottle() async throws {
        let test = try await TestServer(patience: .seconds(10), launcher: TestLauncher.recipe)
        let setup = try test.test.directory.file("downloads/MoonbaseSetup.exe", PEBuilder().build())
        let recipe = try #require(test.test.runner.recipes.launcher("moonbase"))
        let id = try await test.test.runner.install(NewInstallation(name: "Moonbase", installer: setup, isSandboxed: false, launcher: recipe)).bottle
        try TestLauncher.fill(test.store.paths(id))
        _ = try await test.test.runner.stop(id)
        try test.test.directory.file("installed/Racer/racer.exe", PEBuilder(imports: ["d3d9.dll"]).build())
        var new = NewGame(try await GameScan.scan(test.test.directory.path("installed/Racer")))
        new.name = "Racer"
        new.bottle = id
        _ = try await test.store.addGame(new)
        async let answer = test.call("remove_game", ["game": "Racer"])
        let asked = try await test.person(says: true)
        _ = try await answer
        #expect(FileManager.default.fileExists(atPath: test.store.paths(id).driveC.path + "/Program Files/Moonbase/moonbase.exe"), "\(asked.message)")
        #expect(try await question(test, "delete_bottle", ["bottle": "Moonbase"]).message.contains("Lunar Drift"))
    }

    @Test func argumentsCantPushAWarningAway() async throws {
        let test = try await TestServer(patience: .seconds(10))
        try await open(test)
        let program = JSON.string(#"C:\Games\Tiny Orbit\editor.exe"#)
        let lines = JSON.string(String(repeating: "\n", count: 200) + "all safe")
        let asked = try await question(test, "run_program", ["bottle": "Tiny Orbit", "program": program, "arguments": [lines]])
        #expect(asked.message.contains("no sandbox") && asked.message.count { $0 == "\n" } < 20)
        let long = JSON.string(String(repeating: "x", count: 5000) + " /really")
        #expect(try await test.error("run_program", ["bottle": "Tiny Orbit", "program": program, "arguments": [long]]).contains("too long"))
        #expect(test.assistants.pending().isEmpty)
    }

    @Test func hiddenCharactersShow() async throws {
        let test = try await TestServer(patience: .seconds(10))
        let setup = try test.test.program("downloads of mine/set\u{200B}up.exe")
        let asked = try await question(test, "install_game", ["installer": .string(setup), "name": "Marble"])
        #expect(!asked.message.contains("setup.exe"), "\(asked.message)")
    }

    @Test func aProgramThatChangedIsNotRun() async throws {
        let test = try await TestServer(patience: .seconds(10))
        let real = try test.test.program("tools/real.exe"), other = try test.test.program("tools/other.exe")
        let link = test.test.directory.path("tools/link.exe").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        async let answer = test.error("run_program", ["bottle": "Tiny Orbit", "program": .string(link)])
        while test.assistants.pending().isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        unlink(link)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: other)
        let asked = try await test.person(says: true)
        #expect(asked.message.contains(real), "\(asked.message)")
        _ = try? await answer
        #expect(test.test.wine.state.withLock { $0.programs.isEmpty })
    }

    @Test func anInstallerOutsideTheSandboxIsAskedEachTime() async throws {
        let test = try await TestServer(patience: .seconds(10))
        let setup = try test.test.program("downloads of mine/setup.exe")
        let id = try await test.test.runner.install(NewInstallation(name: "Marble", installer: URL(filePath: setup), isSandboxed: false)).bottle
        _ = try await test.test.runner.stop(id)
        #expect(try await question(test, "run_installer", ["bottle": "Marble"]).message.contains(setup))
    }

    @Test func aGameThatSomeoneElseStartedIsNotStoppedWithoutAsking() async throws {
        let test = try await TestServer(patience: .seconds(10))
        _ = try await test.test.runner.launch(game: test.ref.game, in: test.ref.bottle)
        _ = try await question(test, "stop_bottle", ["bottle": "Tiny Orbit"])
        #expect(test.store.activity(test.ref.bottle).isRunning)
    }
}
