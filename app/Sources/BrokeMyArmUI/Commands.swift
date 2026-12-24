import BrokeMyArmCore
import SwiftUI

/// The menu bar.
public struct AppCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    public init(model: AppModel) { self.model = model }

    public var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") {
                inMainWindow { model.checkForUpdates() }
                openWindow(id: "update")
            }
        }
        CommandGroup(replacing: .newItem) {
            Button("Add Game…") { inMainWindow { AddGamePanel.show(for: model) } }.keyboardShortcut("o").disabled(model.newGame != nil)
            Button("Install a Launcher…") { inMainWindow { model.startInstallingLauncher() } }.disabled(model.launcherInstall != nil || model.workspace.recipes.launchers.isEmpty)
        }
        CommandGroup(after: .textEditing) {
            Button("Find…", action: find).keyboardShortcut("f")
        }
        CommandGroup(before: .toolbar) {
            Button("All Games") { inMainWindow { model.selection = .library } }.keyboardShortcut("0")
            Button("Bottles") { inMainWindow { model.selection = .bottles } }.keyboardShortcut("1")
            Button("Storage") { inMainWindow { model.selection = .storage } }.keyboardShortcut("2")
            SortPicker()
        }
        SidebarCommands()
        // macOS doesn't list it, and it can be closed while another window stays.
        CommandGroup(before: .windowList) {
            Button("BrokeMyArm") { openWindow(id: "main") }
        }
        CommandGroup(replacing: .help) {
            Button("BrokeMyArm Help") { openWindow(id: "help") }.keyboardShortcut("?")
        }
        CommandMenu("Game") {
            if let launcher = model.selectedLauncher { items(launcher) } else { items(model.selectedGame) }
            Divider()
            Button("All Logs") { model.openLogs(nil, openWindow) }.keyboardShortcut("l", modifiers: [.command, .shift])
        }
    }

    /// In the log window, a line. In the Help window, a topic. Everywhere else, a game.
    private func find() {
        let window = NSApp.keyWindow?.identifier?.rawValue ?? ""
        if window.hasPrefix("logs") {
            model.logWindow.wantsSearch = true
        } else if window.hasPrefix("help") {
            model.wantsHelpSearch = true
        } else if model.gameCount > 0 {
            inMainWindow {
                model.selection = .library
                model.wantsSearch = true
            }
        }
    }

    /// For what only shows there. It may be closed, or behind the logs or the help.
    private func inMainWindow(_ action: () -> Void) {
        openWindow(id: "main")
        action()
    }

    @ViewBuilder private func items(_ entry: GameEntry?) -> some View {
        let state = entry.map(model.state)
        Button("Play") { if let entry { Task { await model.play(entry.id) } } }.keyboardShortcut("r").disabled(state != .stopped)
        Button(state == .bottleBusy ? "Stop…" : "Quit…") { if let entry { StopAlert.ask(entry, model: model) } }.keyboardShortcut(".").disabled(state != .running && state != .bottleBusy)
        Divider()
        Button("Run Another Program…") { if let entry { RunProgramPanel.show(for: entry, model: model) } }.disabled(entry == nil)
        Button("Show in Finder") { Finder.showFiles(of: entry) }.keyboardShortcut("o", modifiers: [.command, .shift]).disabled(entry == nil)
        Button("Show Logs") { if let entry { model.openLogs(LogTarget(entry), openWindow) } }.keyboardShortcut("l").disabled(entry == nil)
    }

    @ViewBuilder private func items(_ launcher: LauncherStatus) -> some View {
        let state = model.state(of: launcher), name = launcher.recipe.name
        Button("Open \(name)") { Task { await model.openLauncher(launcher.id) } }
            .keyboardShortcut("r").disabled(![.stopped, .running, .bottleBusy].contains(state) || model.engineChanges[launcher.id] != nil)
        // Without a way to ask it, its page explains what to do instead.
        Button("Quit \(name)…") {
            StopAlert.ask("Quit \(name)?", launcher.whatElseEnds ?? "Its window closes, and so does everything it does in the background.", button: "Quit") { await model.quitLauncher(launcher.id) }
        }
        .keyboardShortcut(".").disabled(state != .running || launcher.recipe.quitArguments == nil)
        Divider()
        Button("Show Logs") { model.openLogs(LogTarget(launcher.bottle), openWindow) }.keyboardShortcut("l")
    }
}

/// The question that the Quit button of a game asks, for menus.
@MainActor
enum StopAlert {
    static func ask(_ entry: GameEntry, model: AppModel) {
        let state = model.state(of: entry)
        ask(StopQuestion.title(entry, state), StopQuestion.message, button: StopQuestion.button(state)) { await model.stop(entry.bottle.id) }
    }

    static func ask(_ title: String, _ message: String, button: String, _ action: @escaping @MainActor () async -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button).hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { Task { await action() } }
    }
}
