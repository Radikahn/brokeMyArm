import AppKit
import SwiftUI

/// Every window and menu of the app. In the library, so that `click-through` can use them.
public struct AppScenes: Scene {
    let model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some Scene {
        Window("BrokeMyArm", id: "main") {
            MainView(model: model)
        }
        .defaultSize(width: 980, height: 680)
        .commands { AppCommands(model: model) }

        WindowGroup("Logs", id: "logs", for: LogTarget.self) { $target in
            if let target { LogView(log: LogModel(target: target, workspace: model.workspace)) }
        }
        .defaultSize(width: 760, height: 520)
        .commandsRemoved()

        Settings { SettingsView(model: model) }
    }
}

/// Starting and quitting. A subclass says which library it works with.
@MainActor
open class AppDelegate: NSObject, NSApplicationDelegate {
    public let model: AppModel

    public override required init() {
        model = Self.makeModel()
        super.init()
    }

    /// The library it works with. A subclass has to say.
    open class func makeModel() -> AppModel { fatalError("a subclass makes the model") }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            await model.reloadEngines()
            await model.refresh()
            model.adoptRunningGames()
            model.start()
        }
    }

    public func applicationDidBecomeActive(_ notification: Notification) { Task { await model.reloadEngines() } }
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Games carry on without the app. Only a game that is still being added is lost.
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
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
