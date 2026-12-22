import BrokeMyArmCore

extension Tool {
    static let help = [getHelp]

    private static let getHelp = Tool(
        "get_help", title: "Read the app's help", .reads,
        """
        What the help of BrokeMyArm tells the person: what they can do in the app, and where. Use it to explain a step that they \
        want to do themselves, in the words that they see. Names in bold are what the app calls something.
        """,
        parameters: [.text("topic", "One topic. Without it, you get all of them, about a page.", choices: HelpTopic.all.map(\.id))]
    ) { call in
        let topics = call.text("topic").map { id in HelpTopic.all.filter { $0.id == id } } ?? HelpTopic.all
        return ["topics": .array(topics.map { ["topic": .string($0.id), "title": .string($0.title), "text": .string($0.text)] })]
    }
}
