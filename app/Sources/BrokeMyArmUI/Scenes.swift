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

        Window("Logs", id: "logs") {
            LogView(log: model.logWindow)
        }
        .defaultSize(width: 940, height: 560)
        .commandsRemoved()

        Window("BrokeMyArm Help", id: "help") {
            HelpView(model: model)
        }
        .defaultSize(width: 720, height: 460)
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

    open func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            await model.reloadEngines()
            await model.refresh()
            model.adoptRunningGames()
            model.start()
        }
    }

    public func applicationDidBecomeActive(_ notification: Notification) { Task { await model.reloadEngines() } }
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Games carry on without the app. Only a game that is still being added or moved would be stopped.
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let isAdding = model.additions.contains { $0.error == nil }, isMoving = !model.moves.isEmpty
        guard isAdding || isMoving else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = isMoving ? "A game is still being moved" : "A game or bottle is still being made"
        alert.informativeText = !isMoving ? "If you quit now, you have to start it again."
            : "If you quit now, the move stops and the game stays where it was." + (isAdding ? " What's being added has to be started again." : "")
        alert.addButton(withTitle: isMoving ? "Keep Moving" : "Keep Adding")
        alert.addButton(withTitle: "Quit Anyway")
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        Task {
            await model.cancelMoves()
            await model.cancelAdditions()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
