import BrokeMyArmCore
import SwiftUI

/// The menu bar.
public struct AppCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    public init(model: AppModel) { self.model = model }

    public var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Add Game…") { AddGamePanel.show(for: model) }.keyboardShortcut("o").disabled(model.newGame != nil)
            Button("Install a Launcher…") { model.startInstallingLauncher() }.disabled(model.launcherInstall != nil || model.workspace.recipes.launchers.isEmpty)
        }
        CommandMenu("Game") {
            let entry = model.selectedGame
            let state = entry.map(model.state)
            Button("Play") { if let entry { Task { await model.play(entry.id) } } }.keyboardShortcut("r").disabled(state != .stopped)
            Button("Stop…") { if let entry { StopAlert.ask(entry, model: model) } }.keyboardShortcut(".").disabled(state != .running && state != .bottleBusy)
            Divider()
            Button("Show in Finder") { Finder.showFiles(of: entry) }.keyboardShortcut("o", modifiers: [.command, .shift]).disabled(entry == nil)
            Button("Show Logs") { if let entry { model.openLogs(LogTarget(entry), openWindow) } }.keyboardShortcut("l").disabled(entry == nil)
            Button("All Logs") { model.openLogs(nil, openWindow) }.keyboardShortcut("l", modifiers: [.command, .shift])
            Button("Run Another Program…") { if let entry { RunProgramPanel.show(for: entry, model: model) } }.disabled(entry == nil)
            Divider()
            Button("All Games") { model.selection = .library }.keyboardShortcut("0")
            Button("Bottles") { model.selection = .bottles }.keyboardShortcut("1")
        }
    }
}

/// The question that the Stop button asks, for the menu.
@MainActor
enum StopAlert {
    static func ask(_ entry: GameEntry, model: AppModel) {
        let alert = NSAlert()
        alert.messageText = "Stop \(entry.name)?"
        alert.informativeText = "This force quits everything in the game's bottle. Progress you haven't saved is lost."
        alert.addButton(withTitle: "Stop").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { Task { await model.stop(entry.bottle.id) } }
    }
}
