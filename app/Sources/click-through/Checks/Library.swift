import AppKit
import AppSamples
import BrokeMyArmCore

/// Adding games, installers, the menu bar and quitting.
let libraryChecks = [
    Check(name: "add-with-panel") { app in
        try app.see("Add your first game")
        try app.checkLabels("the empty library")
        try app.menuIsDisabled("Game", "Play")
        try app.menuIsDisabled("Game", "Show Logs")
        try app.press("Add Game…")
        try app.answerPanel(nil, saying: "installed game")
        try app.key("o")
        try app.answerPanel(try app.main { try app.samples.racer() }, saying: "installed game")
        try app.see("Program to play")
        try app.checkLabels("the sheet for adding a game")
        try app.menuIsDisabled("File", "Add Game…")
        try app.key("\u{1b}", [])
        try app.expect("the sheet to close") { app.model.newGame == nil }
        try app.expect("nothing added") { app.model.games.isEmpty }
    },
    Check(name: "add-by-dropping") { app in
        try app.drop(try app.main { try app.samples.racer() })
        try app.type("My Racer", into: "Name")
        try app.choose("Wine built-in (OpenGL)", from: "Graphics method")
        try app.choose("Sandbox with internet", from: "Access")
        try app.see("none of your other files")
        try app.choose("No sandbox", from: "Access")
        try app.see("read, change and delete all your files")
        try app.key("\r", [])
        try app.title("My Racer")
        try app.expect("the game as it was set up") {
            app.model.games.first?.name == "My Racer" && app.model.games.first?.game.graphicsMethod == .method(.wine) && app.model.games.first?.isSandboxed == false
        }
    },
    Check(name: "add-from-the-dock") { app in
        let game = try app.main { try app.samples.racer() }
        try app.main { NSApp.delegate?.application?(NSApp, open: [game]) }
        try app.see("Program to play")
        try app.press("Add Game")
        try app.title("Harbour Racer")
    },
    Check(name: "not-a-game") { app in
        try app.drop(try app.main { try app.samples.test.directory.file("Photos/cat.txt").deletingLastPathComponent() })
        try app.see("This can't be added")
        try app.checkLabels("the sheet for something else")
        try app.press("Close")
        try app.expect("the sheet to close") { app.model.newGame == nil }
    },
    Check(name: "install") { app in
        try app.drop(try app.main { try app.samples.installer() })
        try app.see("This is an installer")
        try app.checkLabels("the sheet for an installer")
        try app.press("Install")
        try app.see("The installer is running")
        try app.checkLabels("the page of a running installer")
        try app.prepare { try await app.samples.endInstaller() }
        try app.see("Is this the game?")
        try app.checkLabels("the choice after an installer")
        try app.type("Marble", into: "Name")
        try app.press("Add Game")
        try app.title("Marble")
        try app.expect("the game in the library") { app.model.games.map(\.name) == ["Marble"] && app.model.installations.isEmpty }
    },
    Check(name: "install-nothing") { app in
        try app.drop(try app.main { try app.samples.installer() })
        try app.press("Install")
        try app.see("The installer is running")
        try app.prepare { try await app.samples.endInstaller(leavesGame: false) }
        try app.see("No game was installed")
        try app.checkLabels("the page of an installer that left nothing")
        try app.press("Run With More Access…")
        try app.see("Only do this if you trust it")
        try app.press("Turn Off the Sandbox")
        try app.see("The installer is running")
        try app.expect("no sandbox") { app.model.installations.first?.settings.sandbox == false }
        try app.press("Cancel…")
        try app.press("Delete")
        try app.expect("the bottle to be gone") { app.model.bottles.isEmpty && app.model.installations.isEmpty }
        try app.see("Add your first game")
    },
    Check(name: "no-engine", hasEngines: false) { app in
        try app.see("Install an engine")
        try app.checkLabels("the library without an engine")
        // Built in Terminal meanwhile: it's found when the person comes back.
        try app.main {
            try app.samples.addEngineFiles()
            NSApp.delegate?.applicationDidBecomeActive?(Notification(name: NSApplication.didBecomeActiveNotification))
        }
        try app.see("Add your first game")
    },
    Check(name: "games-without-engine", prepare: { samples in
        _ = try await samples.addAll()
        for engine in [Samples.oldEngine, Samples.newEngine] { try FileManager.default.removeItem(at: samples.test.directory.path("engines/\(engine)")) }
        await samples.model.reloadEngines()
    }) { app in
        try app.see("No engine is installed")
        try app.checkLabels("the library with games and no engine")
        try app.press("Install Engine")
        try app.seeNo("No engine is installed")
        try app.expect("an engine") { app.model.engines.count == 1 }
    },
    Check(name: "find-and-sort", prepare: { _ = try await $0.addAll() }) { app in
        let names: @MainActor @Sendable () -> [String] = { Driver.elements.compactMap(\.name).filter { $0.hasPrefix("Play ") } }
        try app.menu("View", "Sort By", "Last Played")
        try app.expect("the game played last first") { names().first == "Play Night Signal" && names().count == 4 }
        try app.menu("View", "Sort By", "Name")
        try app.expect("the games by name") { names().first == "Play Harbour Racer" }
        try app.key("f")
        try app.expect("the cursor in the search field") { NSApp.windows.contains { ($0.firstResponder as? NSTextView)?.isFieldEditor == true } }
        try app.type("orbit", into: "Search games")
        try app.expect("one game") { names() == ["Play Tiny Orbit"] }
        try app.checkLabels("the library while searching")
        try app.type("chess", into: "Search games")
        try app.see("No Results")
        try app.type("", into: "Search games")
        try app.expect("every game") { names().count == 4 }
        try app.key("1")
        try app.key("f")
        try app.title("All Games")
        try app.expect("the cursor in the search field again") { NSApp.windows.contains { ($0.firstResponder as? NSTextView)?.isFieldEditor == true } }
    },
    Check(name: "library", prepare: { _ = try await $0.addAll() }) { app in
        try app.see("4 games")
        try app.checkLabels("the library")
        try app.press("Night Signal")
        try app.title("Night Signal")
        try app.key("0")
        try app.title("All Games")
        try app.sidebar("Tiny Orbit")
        try app.title("Tiny Orbit")
        try app.menu("View", "Bottles")
        try app.title("Bottles")
        try app.menu("View", "All Games")
        try app.title("All Games")
        try app.rightClick("Tiny Orbit", choose: "Show in Finder")
        try app.expectInFinder("orbit.exe")
        try app.rightClick("Tiny Orbit", choose: "Show Settings")
        try app.title("Tiny Orbit")
    },
    Check(name: "quit-while-adding") { app in
        try app.main { app.samples.test.wine.state.withLock { $0.setupHangs = true } }
        try app.drop(try app.main { try app.samples.racer() })
        try app.press("Add Game")
        try app.see("Setting up Windows")
        try app.checkLabels("the page of a game that is being added")
        try app.key("q")
        try app.see("still being made")
        try app.checkLabels("the question before quitting")
        try app.press("Keep Adding")
        try app.expect("the app to go on") { app.model.additions.count == 1 }
        try app.press("Cancel")
        try app.see("Add your first game")
        try app.drop(try app.main { try app.samples.installer() })
        try app.press("Install")
        try app.see("Setting up Windows")
        try app.key("q")
        Check.quits.withLock { $0 = true }
        try app.press("Quit Anyway")
        try app.expect("the app to quit") { false }
    },
]
