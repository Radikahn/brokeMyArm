import BrokeMyArmCore
import Foundation
import Testing
@testable import BrokeMyArmMCP

struct ApprovalTests {
    private func isSandboxed(_ test: TestServer) throws -> Bool { try test.store.bottle(test.ref.bottle).settings.sandbox }

    @Test func yes() async throws {
        let test = try await TestServer()
        _ = await test.server.respond(to: ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["clientInfo": ["name": "cli", "title": "Some\u{202E} Client"]]])
        async let answer = test.call("set_sandbox", ["bottle": "Tiny Orbit", "on": false])
        let question = try await test.person(says: true)
        #expect(question.client == "Some Client" && question.title.contains("\"Tiny Orbit\"") && question.message.contains("delete your files"))
        #expect(try await answer["result"]?["sandbox"] == false)
        #expect(try !isSandboxed(test))
        #expect(test.opened.pages.withLock { $0 } == [.approvals])
        #expect(test.assistants.pending().isEmpty)
    }

    @Test func no() async throws {
        let test = try await TestServer()
        async let message = test.error("set_sandbox", ["bottle": "Tiny Orbit", "on": false])
        _ = try await test.person(says: false)
        #expect(try await message.contains("said no"))
        #expect(try isSandboxed(test))
    }

    @Test func noAnswerMeansNo() async throws {
        let test = try await TestServer(patience: .milliseconds(100), approvalLimit: .seconds(3))
        let waiting = try await test.call("set_sandbox", ["bottle": "Tiny Orbit", "on": false])
        #expect(waiting["state"] == "working" && waiting["now"]?.text?.contains("Waiting for a person") == true)
        #expect(test.assistants.pending().count == 1)
        // Asking again joins the question that is already open.
        #expect(try await test.call("set_sandbox", ["bottle": "Tiny Orbit", "on": false])["job"] == waiting["job"])
        #expect(try await test.error("wait_for_job", ["job": waiting["job"]!, "seconds": 30]).contains("Nobody answered"))
        #expect(try isSandboxed(test))
        #expect(test.assistants.pending().isEmpty)
    }

    @Test func cancellingTakesTheQuestionBack() async throws {
        let test = try await TestServer(patience: .milliseconds(100))
        let waiting = try await test.call("set_sandbox", ["bottle": "Tiny Orbit", "on": false])
        try await test.call("cancel_job", test.job(waiting))
        #expect(test.assistants.pending().isEmpty)
        #expect(try isSandboxed(test))
    }

    @Test func aPersonCanTurnTheAskingOff() async throws {
        let test = try await TestServer()
        try test.assistants.save(AssistantSettings(asksFirst: false))
        #expect(try await test.call("set_sandbox", ["bottle": "Tiny Orbit", "on": false])["result"]?["sandbox"] == false)
        #expect(test.opened.pages.withLock { $0.isEmpty })
    }

    @Test func turningTheSandboxOnNeedsNoQuestion() async throws {
        let test = try await TestServer()
        _ = try await test.store.setSandbox(test.ref.bottle, .off)
        try await test.call("set_sandbox", ["bottle": "Tiny Orbit", "on": true])
        #expect(try isSandboxed(test))
    }

    @Test func assistantsCanBeTurnedOff() async throws {
        let test = try await TestServer()
        try test.assistants.save(AssistantSettings(isOn: false))
        #expect(try await test.error("list_library").contains("turned off"))
        // A damaged file could have said so, too.
        try Data("{".utf8).write(to: test.assistants.directory.appending(path: "settings.json"))
        #expect(test.assistants.settings() == AssistantSettings(isOn: false, asksFirst: true))
    }

    @Test func settingsFromAnOlderVersion() async throws {
        let test = try await TestServer()
        try test.assistants.save(AssistantSettings())
        try Data(#"{"asksFirst": false}"#.utf8).write(to: test.assistants.directory.appending(path: "settings.json"))
        #expect(test.assistants.settings() == AssistantSettings(isOn: true, asksFirst: false))
    }

    @Test func onlyTheQuestionThatWasAskedCanBeAnswered() async throws {
        let test = try await TestServer()
        async let message = test.error("set_sandbox", ["bottle": "Tiny Orbit", "on": false])
        var question: Approval?
        while question == nil {
            try await Task.sleep(for: .milliseconds(20))
            question = test.assistants.pending().first
        }
        // Someone showed the person a harmless question under the same ID.
        var fields = try JSON(parsing: JSONEncoder().encode(question!)).members!
        fields["title"] = "Is it nice weather?"
        let changed = try JSONDecoder().decode(Approval.self, from: JSON.object(fields).data)
        try test.assistants.answer(changed, isAllowed: true)
        #expect(try await message.contains("said no"))
        #expect(try isSandboxed(test))
    }

    @Test func links() throws {
        let ref = GameRef(bottle: Bottle.ID(), game: UUID())
        for page in [AppPage.library, .approvals, .game(ref), .logs(ref.bottle)] { #expect(AppPage(url: page.url) == page) }
        for text in ["https://library", "brokemyarm://delete", "brokemyarm://game/x/y", "brokemyarm://library/more"] { #expect(AppPage(url: URL(string: text)!) == nil) }
    }

    /// Tests set BMA_BOTTLES, and they must never open a window.
    @Test func theAppStaysClosedForAnotherLibrary() async throws {
        await #expect(throws: CoreError.self) { try await AppOpener.standard(environment: ["BMA_BOTTLES": "/tmp/x"]).open(.library) }
    }
}
