import BrokeMyArmCore
@testable import BrokeMyArmUI
import Foundation
import Testing

@MainActor
struct AssistantTests {
    /// Asks as `bma mcp` does, and waits until the app has seen the question.
    private func ask(_ app: TestApp, limit: Duration = .seconds(10)) async throws -> Task<AssistantStore.Answer, any Error> {
        let store = app.test.workspace.assistants
        let asking = Task { try await store.ask("Delete the bottle \"A\"?", message: "Everything in it goes.", client: "Claude Code", limit: limit) }
        while app.model.questions.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
            await app.model.refresh()
        }
        return asking
    }

    @Test func thePersonAnswers() async throws {
        let app = try await TestApp()
        for isAllowed in [true, false] {
            let asking = try await ask(app)
            let question = try #require(app.model.questions.first)
            #expect(question.title == "Delete the bottle \"A\"?" && question.client == "Claude Code")
            app.model.answer(question, isAllowed: isAllowed)
            #expect(app.model.questions.isEmpty)
            #expect(try await asking.value == (isAllowed ? .allowed : .denied))
        }
    }

    @Test func aQuestionThatIsGoneCloses() async throws {
        let app = try await TestApp()
        let asking = try await ask(app)
        asking.cancel()
        _ = await asking.result
        await app.model.refresh()
        #expect(app.model.questions.isEmpty)
    }

    @Test func settings() async throws {
        let app = try await TestApp()
        #expect(app.model.assistantSettings == AssistantSettings())
        app.model.setAssistants(AssistantSettings(isOn: false, asksFirst: false))
        #expect(app.test.workspace.assistants.settings() == AssistantSettings(isOn: false, asksFirst: false))
    }

    @Test func links() async throws {
        let app = try await TestApp()
        let ref = try await app.game()
        #expect(await app.model.show(.game(ref)) == nil)
        #expect(app.model.selection == .game(ref))
        #expect(await app.model.show(.library) == nil && app.model.selection == .library)
        #expect(await app.model.show(.logs(ref.bottle))?.bottle == ref.bottle)
        #expect(await app.model.show(.game(GameRef(bottle: ref.bottle, game: UUID()))) == nil && app.model.selection == .library)
    }

    /// People paste these into other programs' files.
    @Test func whatToTellAnAssistant() throws {
        let path = "/Applications/My \"Games\"/It's here/bma"
        for client in [AssistantClient.claudeDesktop, .cursor, .vsCode] {
            let object = try #require(try JSONSerialization.jsonObject(with: Data(client.text(path: path).utf8)) as? [String: Any])
            let servers = try #require(object[client == .vsCode ? "servers" : "mcpServers"] as? [String: Any])
            #expect((servers["brokemyarm"] as? [String: Any])?["command"] as? String == path)
        }
        #expect(AssistantClient.claudeCode.text(path: path) == #"claude mcp add --scope user brokemyarm -- '/Applications/My "Games"/It'\''s here/bma' mcp"#)
    }
}
