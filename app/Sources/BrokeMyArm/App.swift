import AppKit
import BrokeMyArmCore
import BrokeMyArmUI
import SwiftUI

@main
struct BrokeMyArmApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("BrokeMyArm", id: "main") {
            MainView(model: delegate.model)
                .onOpenURL { if $0.isFileURL { delegate.model.startAdding($0) } }
        }
        .defaultSize(width: 980, height: 680)
        .commands { AppCommands(model: delegate.model) }

        WindowGroup("Logs", id: "logs", for: LogTarget.self) { $target in
            if let target { LogView(log: LogModel(target: target, workspace: delegate.model.workspace)) }
        }
        .defaultSize(width: 760, height: 520)
        .commandsRemoved()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel(workspace: .standard())

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            await model.reloadEngines()
            await model.refresh()
            model.adoptRunningGames()
            model.start()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) { Task { await model.reloadEngines() } }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Games carry on without the app. Only a game that is still being added is lost.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.additions.contains(where: { $0.error == nil }) else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "A game or bottle is still being made"
        alert.informativeText = "If you quit now, you have to start it again."
        alert.addButton(withTitle: "Keep Adding")
        alert.addButton(withTitle: "Quit Anyway")
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        Task {
            await model.cancelAdditions()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
