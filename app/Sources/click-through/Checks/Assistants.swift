import AppSamples
import BrokeMyArmCore
import Synchronization

/// The Settings window and an assistant's question.
let assistantChecks = [
    Check(name: "settings") { app in
        try app.key(",")
        // The window remembers its tab.
        try app.press("Assistants")
        try app.see("Let assistants use BrokeMyArm")
        try app.checkLabels("the Settings window")
        try app.press("Ask me before anything risky")
        try app.see("without asking")
        try app.press("Ask me before anything risky")
        try app.seeNo("without asking")
        try app.press("Let assistants use BrokeMyArm")
        try app.expect("assistants off") { !app.model.assistantSettings.isOn }
    },
    Check(name: "question") { app in
        let store = try app.main { app.samples.test.workspace.assistants }
        let answer = Mutex<[AssistantStore.Answer]>([])
        func ask(_ title: String) {
            Task.detached {
                let given = (try? await store.ask(title, message: "Everything in this bottle will be able to read your files.", client: "Claude Code")) ?? .noAnswer
                answer.withLock { $0.append(given) }
            }
        }
        ask("Turn off the sandbox?")
        try app.see("Turn off the sandbox?")
        try app.checkLabels("an assistant's question")
        try app.press("Don't Allow")
        try app.expect("a no") { answer.withLock { $0 } == [.denied] }
        ask("Delete the game?")
        try app.see("Delete the game?")
        try app.press("Allow")
        try app.expect("a yes") { answer.withLock { $0 } == [.denied, .allowed] }
    },
]
