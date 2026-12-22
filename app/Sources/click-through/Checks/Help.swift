import AppKit
import AppSamples
import BrokeMyArmCore

/// The Help window, and getting the main window back.
let helpChecks = [
    Check(name: "help", prepare: { samples in _ = try await samples.addAll() }) { app in
        // A made event for ⌘? isn't recognised, not even by a menu of AppKit's own. So check that it's the usual shortcut.
        try app.expect("⌘? for the help") {
            let item = Driver.find(["BrokeMyArm Help"], in: NSApp.mainMenu?.items.last?.submenu)
            return item?.keyEquivalent == "?" && item?.keyEquivalentModifierMask == .command
        }
        try app.menu("Help", "BrokeMyArm Help")
        try app.title("BrokeMyArm Help")
        try app.see("leaves the original alone")
        try app.checkLabels("the Help window")
        try app.sidebar("Mods")
        try app.see("Keep a copy of every file that you replace.")
        try app.type("full screen", into: "Search help")
        try app.see("Choose the Window size")
        try app.type("sdfghj", into: "Search help")
        try app.see("No Results")
        try app.type("", into: "Search help")
        try app.sidebar("Storage and moving games")
        try app.press("Show Storage")
        try app.expect("the Storage page") { app.model.selection == .storage }
        try app.sidebar("Let Claude do it")
        try app.press("Open Settings")
        try app.see("Let assistants use BrokeMyArm")
        try closeSettings(app)
        try app.sidebar("Window and full screen")
        try app.press("Show Engines")
        try app.see("Installed")
        try closeSettings(app)
        try app.sidebar("Logs")
        try app.press("Show All Logs")
        try app.see("Running now")
    },
    Check(name: "help-without-the-main-window") { app in
        func close() throws {
            try app.main { try require(mainWindow, "main window").close() }
            try app.expect("no main window") { mainWindow == nil }
        }
        try app.menu("Help", "BrokeMyArm Help")
        try app.title("BrokeMyArm Help")
        try close()
        try app.menu("Window", "BrokeMyArm")
        try app.expect("the main window") { mainWindow != nil }
        try close()
        try app.menu("View", "Storage")
        try app.expect("the main window with the Storage page") { mainWindow != nil && app.model.selection == .storage }
        try close()
        try app.press("Add Game…")
        try app.expect("the main window") { mainWindow != nil }
        try app.answerPanel(nil, saying: "Choose the folder of an installed game")
        try app.sidebar("Launchers and other disks")
        try app.press("Install a Launcher…")
        try app.see("Download the installer")
        try app.isDisabled("Install a Launcher…")
    },
    Check(name: "question-without-the-main-window") { app in
        try app.menu("Help", "BrokeMyArm Help")
        try app.title("BrokeMyArm Help")
        try app.main { try require(mainWindow, "main window").close() }
        try app.expect("no main window") { mainWindow == nil }
        let store = try app.main { app.samples.test.workspace.assistants }
        Task.detached { try? await store.ask("Delete the game?", message: "It can't be undone.", client: "Claude Code") }
        try app.see("Delete the game?")
        try app.press("Don't Allow")
    },
]

@MainActor private var mainWindow: NSWindow? { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.hasPrefix("main") == true } }

private func closeSettings(_ app: Driver) throws {
    try app.main { try require(NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }, "Settings window").close() }
}
