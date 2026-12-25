import BrokeMyArmTestSupport
@testable import BrokeMyArmCore
import Foundation
import Testing
@testable import BrokeMyArmMCP

/// Stands in for macOS, which opens the new version. It says at once that it started.
private struct OpensAtOnce: AppControl {
    let updater: Updater
    func processes(of app: URL) -> [Int32] { [] }
    func quit(_ process: Int32) {}
    func open(_ app: URL, inFront: Bool) async throws {
        try updater.write(LifeSign(process: try #require(ProcessIdentity(pid: getpid())), commit: InstalledApp(url: app)?.commit), to: updater.lifeSignFile)
    }
}

struct UpdateToolTests {
    let releases: PretendReleases
    let server: TestServer
    let app: URL
    private let folder = TemporaryDirectory()

    init() async throws {
        releases = try PretendReleases()
        app = try releases.install(in: folder.path("Applications"))
        server = try await TestServer(app: app) { workspace in
            workspace.updater.startHelper = { updater in
                var helper = UpdateHelper(updater, control: OpensAtOnce(updater: updater))
                helper.trial = .milliseconds(50)
                let ready = helper
                Task { await ready.run() }
            }
        }
    }

    private var installed: String? { InstalledApp(url: app)?.version }

    @Test func saysWhatIsNewAndChangesNothing() async throws {
        var answer = try await server.call("update_app")["result"]
        #expect(answer?["installed"] == "0.4" && answer?["up_to_date"] == true && answer?["note"] == nil)
        try releases.publish("0.5", news: ["Games can fly."])
        answer = try await server.call("update_app")["result"]
        #expect(answer?["available"]?["version"] == "0.5" && answer?["available"]?["brings"] == ["Games can fly."])
        #expect(installed == "0.4" && server.assistants.pending().isEmpty)
        #expect(try await server.call("list_library")["note"] == nil)
    }

    @Test func installsAfterAYes() async throws {
        try releases.publish("0.5", news: ["Games can fly."])
        async let answer = server.call("update_app", ["install": true])
        let question = try await server.person(says: true)
        #expect(question.title == "Update BrokeMyArm to 0.5?" && question.message.contains("quits and opens again") && question.message.contains("• Games can fly."))
        let result = try await answer["result"]
        #expect(result?["installed"] == "0.5" && result?["result"] == .string("BrokeMyArm 0.5 is installed. " + UpdateOutcome.asksAgain))
        #expect(result?["note"]?.text?.contains("still the version from before") == true && installed == "0.5")
        // Every look at the library says it, until the server starts again.
        #expect(try await server.call("list_library")["note"]?.text?.contains("restart the assistant's program") == true)
    }

    @Test func noMeansNo() async throws {
        try releases.publish("0.5")
        async let answer = server.error("update_app", ["install": true])
        _ = try await server.person(says: false)
        #expect(try await answer.contains("said no") && installed == "0.4")
    }

    @Test func nothingNewAsksNothing() async throws {
        let answer = try await server.call("update_app", ["install": true])["result"]
        #expect(answer?["up_to_date"] == true && server.assistants.pending().isEmpty)
    }

    @Test func waitsForAGame() async throws {
        try releases.publish("0.5")
        let bottle = try server.store.bottle(server.ref.bottle)
        server.test.wine.state.withLock { _ = $0.servers.insert(bottle.paths.prefix.path) }
        let look = try await server.call("update_app")["result"]
        #expect(look?["waits_for"] == ["Tiny Orbit"])
        let error = try await server.error("update_app", ["install": true])
        #expect(error.contains("Tiny Orbit") && error.contains("stop_bottle") && server.assistants.pending().isEmpty && installed == "0.4")
    }

    @Test func aProgramThatIsNotTheApp() async throws {
        let server = try await TestServer()
        #expect(try await server.error("update_app").contains("can't update itself"))
        #expect(try await server.call("list_library")["note"] == nil)
    }
}
