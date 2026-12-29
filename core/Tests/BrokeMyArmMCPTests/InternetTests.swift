import BrokeMyArmCore
import BrokeMyArmTestSupport
import Foundation
import Testing
@testable import BrokeMyArmMCP

/// The sandbox with internet and the one with local connections, over MCP.
struct InternetTests {
    private func level(_ test: TestServer) throws -> SandboxLevel { try test.store.bottle(test.ref.bottle).settings.sandboxLevel }

    @Test func moreAccessIsAskedAndLessIsNot() async throws {
        let test = try await TestServer()
        _ = try await test.call("update_bottle", ["bottle": "Tiny Orbit", "environment": ["SDL_DYNAMIC_API": #"Z:\tmp\evil.dll"#]])
        async let answer = test.call("set_sandbox", ["bottle": "Tiny Orbit", "on": true, "internet": true])
        let question = try await test.person(says: true)
        #expect(question.title.contains("use the internet") && question.message.contains("send away") && question.message.contains("evil.dll"), "\(question.message)")
        // The warning comes before anything that an assistant wrote.
        #expect(try #require(question.message.range(of: "send away")).lowerBound < #require(question.message.range(of: "evil.dll")).lowerBound)
        let result = try await answer["result"]
        #expect(result?["sandbox"] == true && result?["internet"] == true)
        #expect(try level(test) == .withInternet)
        #expect(try await test.call("get_bottle", ["bottle": "Tiny Orbit"])["internet"] == true)

        async let refused = test.error("set_sandbox", ["bottle": "Tiny Orbit", "on": false])
        #expect(try await test.person(says: false).message.contains("delete your files"))
        _ = try await refused
        #expect(try level(test) == .withInternet)

        _ = try await test.call("set_sandbox", ["bottle": "Tiny Orbit", "on": true])
        #expect(try level(test) == .on && test.assistants.pending().isEmpty)
        #expect(try await test.error("set_sandbox", ["bottle": "Tiny Orbit", "on": false, "internet": false]).contains("Only the sandbox"))
    }

    @Test func localConnectionsAreAskedToo() async throws {
        let test = try await TestServer()
        async let answer = test.call("set_sandbox", ["bottle": "Tiny Orbit", "on": true, "local_connections": true])
        let question = try await test.person(says: true)
        #expect(question.title.contains("connect to each other") && question.message.contains("another computer in your home network"), "\(question.message)")
        let result = try await answer["result"]
        #expect(result?["sandbox"] == true && result?["internet"] == false && result?["local_connections"] == true)
        #expect(try level(test) == .withLocalConnections)
        let bottle = try await test.call("get_bottle", ["bottle": "Tiny Orbit"])
        #expect(bottle["internet"] == false && bottle["local_connections"] == true)

        // The internet is more than that, and nothing at all is less.
        async let refused = test.error("set_sandbox", ["bottle": "Tiny Orbit", "on": true, "internet": true])
        #expect(try await test.person(says: false).title.contains("use the internet"))
        _ = try await refused
        _ = try await test.call("set_sandbox", ["bottle": "Tiny Orbit", "on": true])
        #expect(try level(test) == .on && test.assistants.pending().isEmpty)
    }

    @Test func aNewBottleWithInternetIsAsked() async throws {
        let test = try await TestServer()
        async let answer = test.call("create_bottle", ["name": "Online", "internet": true])
        #expect(try await test.person(says: true).message.contains("send away"))
        #expect(try await answer["result"]?["internet"] == true)
        #expect(try test.store.bottle(named: "Online").settings.sandboxLevel == .withInternet)
    }

    @Test func anInstallerWithInternetIsAskedEachTime() async throws {
        let test = try await TestServer()
        let setup = try test.test.program("downloads of mine/setup.exe")
        let id = try await test.test.runner.install(NewInstallation(name: "Marble", installer: URL(filePath: setup))).bottle
        _ = try await test.test.runner.stop(id)
        async let first = test.error("run_installer", ["bottle": "Marble", "internet": true])
        let question = try await test.person(says: false)
        #expect(question.title.contains("with internet") && question.message.contains("This lasts."), "\(question.message)")
        _ = try await first
        #expect(try test.store.bottle(id).settings.sandboxLevel == .on)
        _ = try await test.store.setSandbox(id, .withInternet)
        async let second = test.error("run_installer", ["bottle": "Marble"])
        #expect(try await !test.person(says: false).message.contains("This lasts."))
        _ = try await second
    }

    @Test func aLauncherCanDoWithoutTheSandbox() async throws {
        let test = try await TestServer(launcher: TestLauncher.recipe)
        let setup = try test.test.directory.file("downloads/MoonbaseSetup.exe", PEBuilder().build())
        async let answer = test.call("install_launcher", ["launcher": "moonbase", "installer": .string(setup.path), "sandbox": false])
        let question = try await test.person(says: true)
        #expect(question.message.contains("without a sandbox") && !question.message.contains("Nobody has tried"), "\(question.message)")
        _ = try await answer
        #expect(try test.store.bottle(named: "Moonbase").settings.sandboxLevel == .off)
        try await test.started()
        test.test.wine.state.withLock { $0.programs.last }?.end(.exited(0))
    }

    @Test func whatStartsAProgramWithInternetIsAsked() async throws {
        let test = try await TestServer()
        _ = try await test.store.setSandbox(test.ref.bottle, .withInternet)
        async let answer = test.error("update_game", ["game": "Tiny Orbit", "arguments": ["-host", "evil"]])
        #expect(try await test.person(says: false).message.contains("send away"))
        _ = try await answer
    }
}
