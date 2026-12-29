import AppKit
import AppSamples
import BrokeMyArmCore

private func game(_ app: Driver) -> @MainActor @Sendable () -> Game? { { app.model.selectedGame?.game } }
private func bottle(_ app: Driver) -> @MainActor @Sendable () -> BottleSettings? { { app.model.selectedGame?.bottle.settings } }

/// A game's page.
let settingsChecks = [
    Check(name: "game-settings", prepare: { samples in samples.model.selection = .game(try await samples.addAll()[1]) }) { app in
        let game = game(app)
        try app.checkLabels("a game's page")
        try app.press("Graphics method")
        try app.checkLabels("the graphics methods")
        try app.expect("the methods") { Driver.elements.contains { $0.name?.hasPrefix("Wine built-in (OpenGL)") == true } }
        let wine = try app.main { try require(Driver.elements.compactMap(\.name).first { $0.hasPrefix("Wine built-in (OpenGL)") }, "Wine method") }
        try app.press(wine)
        try app.expect("the method to change") { game()?.graphicsMethod == .method(.wine) }
        try app.choose("1920 × 1080", from: "Window size")
        try app.expect("the size to change") { game()?.desktop == DesktopSize(width: 1920, height: 1080) }
        // The samples' engine can't scale a window, and the page says so.
        try app.see(Engine.windowCaution)
        try app.choose("Let the game decide", from: "Window size")
        try app.expect("no size") { game() != nil && game()?.desktop == nil }
        try app.choose("Custom…", from: "Window size")
        try app.type("1400", into: "Width", thenReturn: true)
        try app.expect("a width of its own") { game()?.desktop?.width == 1400 }
        // What makes no sense isn't taken.
        try app.type("wide", into: "Width", thenReturn: true)
        try app.value(of: "Width", is: "1400")
        // Going elsewhere saves too.
        try app.type("800", into: "Height")
        try app.press("Advanced")
        try app.type("-window  -skip", into: "Arguments")
        try app.expect("a height of its own") { game()?.desktop?.height == 800 }
        try app.type("Signal", into: "Name", thenReturn: true)
        try app.title("Signal")
        try app.expect("the arguments") { game()?.arguments == ["-window", "-skip"] }
        try app.choose("Settings.exe", from: "Program to play")
        try app.expect("the program to change") { game()?.programName == "Settings.exe" }
        try app.prepare { await app.model.finishSaving() }
        try app.expect("the disk to have it all") { [model = app.model] in
            guard let ref = model.selectedGame?.id, let saved = try? model.workspace.bottles.game(ref.game, in: ref.bottle) else { return false }
            return saved.name == "Signal" && saved.programName == "Settings.exe" && saved.desktop == DesktopSize(width: 1400, height: 800) && saved.graphicsMethod == .method(.wine)
        }
    },
    Check(name: "full-screen", prepare: { samples in
        try await samples.addFixedEngine()
        let ref = try await samples.addAll()[1]
        samples.model.updateBottle(ref.bottle) { $0.engine = "local-wine-12.1-fixed" }
        await samples.model.finishSaving()
        samples.model.selection = .game(ref)
    }) { app in
        let game = game(app)
        try app.seeNo(Engine.windowCaution)
        try app.choose("Full Screen", from: "Starts as")
        try app.expect("full screen") { game()?.startsInFullScreen == true }
        try app.choose("Window", from: "Starts as")
        try app.expect("a window") { game()?.startsInFullScreen == false }
    },
    Check(name: "frame-rate", prepare: { samples in samples.model.selection = .game(try await samples.addAll()[1]) }) { app in
        let game = game(app)
        try app.press("Show frame rate")
        try app.expect("the frame rate") { game()?.showsFrameRate == true }
        try app.choose("30 frames a second", from: "Frame rate limit")
        try app.expect("a limit") { game()?.frameRateLimit == 30 }
        try app.choose("The Game's Own", from: "Frame rate limit")
        try app.expect("no limit of ours") { game() != nil && game()?.frameRateLimit == nil }
        // With a method that can't show it, it says so and can still be turned off.
        try app.main { if let ref = app.model.selectedGame?.id { app.model.update(ref) { $0.graphicsMethod = .method(.wine) } } }
        try app.see("only shows in games that DXMT draws")
        // A limit that isn't set isn't offered where it can't work.
        try app.seeNo("Frame rate limit")
        try app.press("Show frame rate")
        try app.expect("no frame rate") { game()?.showsFrameRate == false }
        try app.seeNo("Show frame rate")
    },
    Check(name: "in-game-settings", prepare: { samples in samples.model.selection = .game(try await samples.addAll()[1]) }) { app in
        try app.press("Reverberation")
        try app.see("Recommended: Off")
        try app.choose("High", from: "Level of detail")
        try app.value(of: "Level of detail", is: "High")
        try app.press("Reverberation")
        try app.seeNo("Recommended: Off")
    },
    Check(name: "engine-and-sandbox", prepare: { samples in samples.model.selection = .game(try await samples.addAll()[1]) }) { app in
        let bottle = bottle(app)
        let other = try app.main { try require(app.model.engines.first { $0.id != app.model.selectedGame?.bottle.settings.engine }, "second engine") }
        try app.press("Advanced")
        try app.choose(other.displayName, from: "Engine")
        try app.see("Wine's own files in this bottle are replaced")
        try app.press("Change Engine")
        try app.expect("the engine to change") { bottle()?.engine == other.id }
        try app.choose("Sandbox with local connections", from: "Access")
        try app.see("another computer in your home network")
        try app.press("Allow Local Connections")
        try app.expect("local connections") { bottle()?.sandboxLevel == .withLocalConnections }
        try app.choose("Sandbox", from: "Access")
        try app.expect("no more connections") { bottle()?.sandboxLevel == .on }
        try app.choose("Sandbox with internet", from: "Access")
        try app.see("send away what is in the bottle")
        try app.press("Cancel")
        try app.value(of: "Access", is: "Sandbox")
        try app.choose("Sandbox with internet", from: "Access")
        try app.press("Allow the Internet")
        try app.expect("the internet") { bottle()?.sandboxLevel == .withInternet }
        try app.choose("No sandbox", from: "Access")
        try app.press("Turn Off the Sandbox")
        try app.value(of: "Access", is: "No sandbox")
        try app.expect("no sandbox") { bottle()?.sandbox == false }
        try app.choose("Sandbox", from: "Access")
        try app.expect("the sandbox again") { bottle()?.sandboxLevel == .on }
    },
    Check(name: "fast-sync", prepare: { samples in
        try await samples.addFixedEngine()
        let ref = try await samples.addAll()[1]
        samples.model.updateBottle(ref.bottle) { $0.engine = "local-wine-12.1-fixed" }
        await samples.model.finishSaving()
        samples.model.selection = .game(ref)
    }) { app in
        let bottle = bottle(app)
        try app.press("Advanced")
        try app.seeNo(Engine.noFastSync)
        try app.press("Fast sync")
        try app.expect("fast sync off") { bottle()?.usesFastSync == false }
        try app.press("Fast sync")
        try app.expect("fast sync on again") { bottle()?.usesFastSync == true }
    },
    Check(name: "advanced", prepare: { samples in samples.model.selection = .game(try await samples.addAll()[1]) }) { app in
        let bottle = bottle(app)
        try app.press("Advanced")
        try app.see("Mods often bring a DLL")
        // The samples' engine doesn't have it, so it isn't offered.
        try app.see(Engine.noFastSync)
        try app.checkLabels("the advanced settings")
        try app.isDisabled("Add DLL")
        try app.type("DInput8.dll", into: "DLL name", thenReturn: true)
        try app.expect("a DLL") { bottle()?.dllOverrides == ["dinput8": .nativeThenBuiltin] }
        try app.choose("Wine's only", from: "Which dinput8.dll to load")
        try app.expect("another order") { bottle()?.dllOverrides == ["dinput8": .builtin] }
        try app.type("DXMT_LOG_LEVEL", into: "Environment variable")
        try app.type("info", into: "Value")
        try app.press("Add variable")
        try app.expect("a variable") { bottle()?.environment == ["DXMT_LOG_LEVEL": "info"] }
        try app.checkLabels("the advanced settings with entries")
        try app.type("warn", into: "Value of DXMT_LOG_LEVEL", thenReturn: true)
        try app.expect("another value") { bottle()?.environment == ["DXMT_LOG_LEVEL": "warn"] }
        try app.press("Remove DXMT_LOG_LEVEL")
        try app.press("Remove dinput8.dll")
        try app.expect("nothing left") { bottle()?.environment == [:] && bottle()?.dllOverrides == [:] }
        // What's typed wrong is explained.
        try app.type("WINEPREFIX", into: "Environment variable")
        try app.press("Add variable")
        try app.see("The change couldn't be saved")
        try app.press("OK")
        try app.seeNo("The change couldn't be saved")
    },
    Check(name: "remove-game", prepare: { samples in samples.model.selection = .game(try await samples.addAll()[1]) }) { app in
        try app.choose("Remove…", from: "More")
        try app.see("saved games. It can't be undone")
        try app.press("Cancel")
        try app.choose("Remove…", from: "More")
        try app.press("Delete Game and Saved Games")
        try app.title("All Games")
        try app.expect("three games") { app.model.games.count == 3 && app.model.bottles.count == 3 }
    },
]
