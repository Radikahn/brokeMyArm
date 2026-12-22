import AppKit
import AppSamples
import BrokeMyArmCore

/// Moving a game, and what takes space.
let storageChecks = [
    Check(name: "move-a-game", prepare: { samples in samples.model.selection = .game(try await samples.addAll()[0]) }) { app in
        let disk = try app.main { try app.samples.test.directory.file("Disk/Library/.here").deletingLastPathComponent() }
        try app.press("Move…")
        try app.see("Saved games and settings stay in the bottle")
        try app.checkLabels("the sheet that moves a game")
        try app.press("Choose Folder…")
        try app.answerPanel(disk, saying: "Choose a folder for games")
        try app.see("The old folder is deleted")
        try app.checkLabels("the sheet with a plan")
        try app.press("Move")
        try app.expect("the game in its new place") {
            app.model.moving == nil && app.model.moves.isEmpty && app.model.games.contains { $0.name == "Harbour Racer" && $0.game.program.hasPrefix("D:") }
        }
        try app.expect("its files there") { FileManager.default.fileExists(atPath: disk.appending(path: "Harbour Racer/HarbourRacer.exe").path) }
    },
    Check(name: "storage", prepare: { samples in _ = try await samples.addAll() }) { app in
        try app.sidebar("Storage")
        try app.see("free of")
        try app.see("Harbour Racer")
        try app.checkLabels("the storage page")
        try app.choose("Move…", from: "Actions for Harbour Racer, Game")
        try app.see("Saved games and settings stay in the bottle")
        try app.press("Cancel")
        try app.expect("no sheet") { app.model.moving == nil }
    },
]

/// Keeping how a bottle is, and going back.
let snapshotChecks = [
    Check(name: "snapshots", prepare: { samples in samples.model.selection = .game(try await samples.addAll()[0]) }) { app in
        try app.choose("Snapshots…", from: "More")
        try app.see("There are none yet")
        try app.press("Take Snapshot")
        try app.expect("a snapshot") { app.model.snapshotSheet?.snapshots.count == 1 && app.model.snapshotSheet?.isBusy == false }
        try app.checkLabels("the snapshots sheet")
        try app.press("Go back to Snapshot")
        try app.press("Go Back")
        try app.see("It's back")
        try app.expect("how it was to be kept") { app.model.snapshotSheet?.snapshots.count == 2 }
        try app.press("Delete Before going back")
        try app.press("Delete Snapshot")
        try app.expect("one left") { app.model.snapshotSheet?.snapshots.count == 1 }
        try app.press("Done")
        try app.expect("no sheet") { app.model.snapshotSheet == nil }
    },
]
