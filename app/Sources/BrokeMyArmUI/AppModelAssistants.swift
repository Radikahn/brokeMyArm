import AppKit
import BrokeMyArmCore

extension AppModel {
    /// Reads what `bma mcp` is asking, and the settings for assistants.
    func loadAssistants() async {
        let store = workspace.assistants
        let (pending, settings) = await Task.detached { (store.pending(), store.settings()) }.value
        if pending.contains(where: { question in !questions.contains { $0.id == question.id } }) {
            // The person may be looking at another app.
            NSApp?.requestUserAttention(.criticalRequest)
        }
        if pending != questions { questions = pending }
        if settings != assistantSettings { assistantSettings = settings }
    }

    /// The person's answer. Nothing else may call this.
    public func answer(_ question: Approval, isAllowed: Bool) {
        do {
            try workspace.assistants.answer(question, isAllowed: isAllowed)
            questions.removeAll { $0.id == question.id }
        } catch {
            show(error, title: "The answer couldn't be saved")
        }
    }

    public func setAssistants(_ settings: AssistantSettings) {
        do {
            try workspace.assistants.save(settings)
            assistantSettings = settings
        } catch {
            show(error, title: "The setting couldn't be saved")
        }
    }

    /// Goes to a page that a `brokemyarm://` link names. It only ever shows something.
    /// - Returns: The logs to open a window for, if that's what the page is.
    @discardableResult
    public func show(_ page: AppPage) async -> LogTarget? {
        await refresh()
        NSApp?.activate()
        switch page {
        case .library: selection = .library
        case .storage: selection = .storage
        case .approvals: break
        case .game(let ref): if entry(ref) != nil { selection = .game(ref) }
        case .logs(let id): return bottles.first { $0.id == id }.map { LogTarget($0) }
        }
        return nil
    }
}
