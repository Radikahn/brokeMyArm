import AppKit
import AppSamples
import BrokeMyArmCore

private let crashLine = "wine: Unhandled page fault on read access to 00002EC5 at address 7BC01135 (thread 0024), starting debugger..."

/// Playing, stopping, reports and logs.
let playingChecks = [
    Check(name: "play-and-stop", prepare: { _ = try await $0.addAll() }) { app in
        // From its card.
        try app.press("Play Tiny Orbit")
        try app.press("Quit Tiny Orbit")
        try app.see("It's safer to quit from the game's own menu")
        try app.press("Cancel")
        try app.press("Quit Tiny Orbit")
        try app.press("Quit Game")
        try app.press("Play Tiny Orbit")
        try app.press("Quit Tiny Orbit")
        try app.press("Quit Game")
        // From the menu bar, whose question is a real alert.
        try app.sidebar("Night Signal")
        try app.key("r")
        try app.see("Running")
        try app.checkLabels("the page of a running game")
        try app.isDisabled("Access")
        try app.menuIsDisabled("Game", "Play")
        try app.key(".")
        try app.see("This force quits everything")
        try app.checkLabels("the question before quitting")
        try app.press("Cancel")
        try app.see("Running")
        try app.key(".")
        try app.press("Quit Game")
        try app.see("Play Night Signal")
        try app.menuIsDisabled("Game", "Quit…")
    },
    Check(name: "crash", prepare: { samples in
        let games = try await samples.addAll()
        try await samples.addFixedEngine()
        try await samples.crash(games[0], crashLine)
        samples.model.selection = .game(games[0])
    }) { app in
        try app.checkLabels("the page of a game that crashed")
        try app.press("Show Log")
        try app.title("Logs of Harbour Racer")
        try app.see(crashLine)
        try app.press("Change Engine")
        try app.press("Quit Harbour Racer")
        try app.press("Quit Game")
        try app.expect("the engine without the fault") { app.model.games.first { $0.name == "Harbour Racer" }?.bottle.settings.engine == "local-wine-12.1-fixed" }
    },
    Check(name: "dismiss-report", prepare: { samples in
        let games = try await samples.addAll()
        try await samples.crash(games[0], crashLine)
        samples.model.selection = .game(games[0])
    }) { app in
        try app.press("Dismiss")
        try app.expect("no report") { app.model.reports.isEmpty }
    },
    Check(name: "logs", prepare: { samples in
        let games = try await samples.addAll()
        try await samples.crash(games[1], "the first line")
        samples.model.selection = .game(games[1])
    }) { app in
        try app.key("l")
        try app.title("Logs of Night Signal")
        try app.see("the first line")
        try app.checkLabels("the log window")
        try app.press("Copy")
        try app.expect("the log to be copied") { Stage.pasteboard.string(forType: .string)?.contains("the first line") == true }
        try app.main { try require(NSApp.windows.first { $0.title.hasPrefix("Logs") }, "log window").close() }
        try app.choose("Show Logs", from: "More")
        try app.title("Logs of Night Signal")
        try app.see("the first line")
        try app.choose("Errors", from: "Lines to show")
        try app.see("No lines to show")
        try app.choose("All lines", from: "Lines to show")
        try app.see("the first line")
        let saved = FileManager.default.temporaryDirectory.appending(path: "bma-saved-log-\(getpid()).txt")
        defer { try? FileManager.default.removeItem(at: saved) }
        try app.press("Save…")
        try app.answerPanel(saved, saying: "Save the log")
        try app.expect("the saved log") { (try? String(contentsOf: saved, encoding: .utf8))?.contains("the first line") == true }
        // Everything, from the menu bar.
        try app.menu("Game", "All Logs")
        try app.see("Running now")
        try app.checkLabels("the window with all logs")
    },
    Check(name: "other-programs", prepare: { samples in samples.model.selection = .game(try await samples.addAll()[1]) }) { app in
        try app.press("Show in Finder")
        try app.expectInFinder("NightSignal.exe")
        try app.key("o", [.command, .shift])
        try app.expectInFinder("NightSignal.exe")
        try app.choose("Run Another Program", "Settings.exe", from: "More")
        try app.see("Another program is running in this bottle")
        try app.press("Stop what runs in the bottle of Night Signal")
        try app.press("Stop")
        try app.menu("Game", "Run Another Program…")
        try app.answerPanel(nil, saying: "in the bottle of Night Signal")
        try app.choose("Run Another Program", "Choose…", from: "More")
        try app.answerPanel(nil, saying: "in the bottle of Night Signal")
    },
]

/// The value, or a failure that says that there is none.
func require<T>(_ value: T?, _ what: String) throws -> T {
    guard let value else { throw Failure(description: "there is no \(what)") }
    return value
}
