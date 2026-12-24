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
                .opensMainWindow(for: model)
        }
        .defaultSize(width: 940, height: 560)
        .commandsRemoved()

        Window("Software Update", id: "update") {
            UpdateView(model: model)
                .modifier(ClosesWithNothingToShow(model: model))
                .opensMainWindow(for: model)
        }
        .windowResizability(.contentSize)
        // Without what it was about, a window that macOS brings back would be empty.
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Window("BrokeMyArm Help", id: "help") {
            HelpView(model: model)
                .opensMainWindow(for: model)
        }
        .defaultSize(width: 720, height: 460)
        .commandsRemoved()

        Settings { SettingsView(model: model).opensMainWindow(for: model) }
    }
}

/// The update window goes away once there's nothing left to say, and closing it is a no
/// to what it offered.
private struct ClosesWithNothingToShow: ViewModifier {
    let model: AppModel
    @Environment(\.dismissWindow) private var dismissWindow

    func body(content: Content) -> some View {
        content
            .onChange(of: model.appUpdates.screen == nil) { _, isClosed in if isClosed { dismissWindow(id: "update") } }
            .onDisappear { model.closeUpdate() }
    }
}

/// Questions and notices are shown on the main window. Without one, nobody would see
/// them, and an assistant would wait for an answer in vain.
private struct MainWindowOpener: ViewModifier {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        // The update window opens the main one too, so that closing it doesn't end the app.
        content.onChange(of: model.questions.first != nil || model.notice != nil, initial: true) { _, isNeeded in
            guard isNeeded, !NSApp.isHidden else { return }
            let hasMain = NSApp.windows.contains { ($0.isVisible || $0.isMiniaturized) && $0.identifier?.rawValue.hasPrefix("main") == true }
            if !hasMain { openWindow(id: "main") }
        }
    }
}

private extension View {
    func opensMainWindow(for model: AppModel) -> some View { modifier(MainWindowOpener(model: model)) }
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
            // A new version that gets this far works. See `UpdateHelper`.
            model.workspace.updater.reportStart()
            model.adoptRunningGames()
            model.start()
        }
    }

    public func applicationDidBecomeActive(_ notification: Notification) { Task { await model.reloadEngines() } }
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Games carry on without the app. Only a game that is still being added or moved would be stopped.
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let isAdding = model.additions.contains { $0.error == nil }, isMoving = !model.moves.isEmpty
        // An update wants to replace the app, and gives up when it stays open. Nobody has to
        // be asked for that.
        if model.workspace.updater.isInstalling, isAdding || isMoving || model.engineList.task != nil { return .terminateCancel }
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
