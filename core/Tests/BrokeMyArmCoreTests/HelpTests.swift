import Testing
@testable import BrokeMyArmCore

struct HelpTests {
    @Test func topicsAreShortAndDifferent() {
        #expect(Set(HelpTopic.all.map(\.id)).count == HelpTopic.all.count)
        for topic in HelpTopic.all {
            #expect((100...700).contains(topic.text.count), "\(topic.id) has \(topic.text.count) characters")
            #expect(topic.text.components(separatedBy: "**").count % 2 == 1, "\(topic.id) has an open bold part")
        }
        let access = HelpTopic.all.first { $0.id == "access" }
        #expect(SandboxLevel.allCases.allSatisfy { access?.text.contains($0.reach) == true })
    }

    @Test(arguments: [
        ("", "add-game"), ("  Mods ", "mods"), ("STEAM", "install-launcher"), ("full screen", "window"), ("fps", "slow"), ("lag", "slow"), ("flicker", "graphics"), ("crash", "game-does-not-start"),
        ("internet", "access"), ("backup", "saved-games"), ("move disk", "storage"), ("mcp", "assistants"), ("logs", "logs"),
    ])
    func search(text: String, first: String) {
        #expect(HelpTopic.search(text).first?.id == first)
    }

    @Test func everyWordCounts() {
        #expect(HelpTopic.search("").count == HelpTopic.all.count)
        #expect(HelpTopic.search("mods xyzzy").isEmpty)
    }
}
