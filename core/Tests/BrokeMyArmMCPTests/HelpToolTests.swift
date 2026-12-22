import BrokeMyArmCore
import BrokeMyArmTestSupport
import Testing
@testable import BrokeMyArmMCP

struct HelpToolTests {
    @Test func oneTopicOrAll() async throws {
        let test = try await TestServer()
        #expect(try await test.call("get_help")["topics"]?.items?.count == HelpTopic.all.count)
        let one = try #require(await test.call("get_help", ["topic": "mods"])["topics"]?.items)
        #expect(one.count == 1 && one[0]["title"] == "Mods" && one[0]["text"]?.text?.contains("DLL") == true)
        #expect(try await test.error("get_help", ["topic": "cheats"]).contains("saved-games"))
    }
}
