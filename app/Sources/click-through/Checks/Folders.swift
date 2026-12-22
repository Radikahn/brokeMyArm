import AppKit
import AppSamples
import BrokeMyArmCore

/// Games in folders of the person's choice, and a bottle's drives.
let folderChecks = [
    Check(name: "add-to-a-folder") { app in
        let disk = try app.main { try app.samples.test.directory.file("Disk/Games/.here").deletingLastPathComponent() }
        try app.drop(try app.main { try app.samples.racer() })
        try app.choose("Copy to a folder you choose", from: "Files")
        try app.press("Choose…")
        try app.answerPanel(disk, saying: "Choose a folder for games")
        try app.checkLabels("the sheet with a folder chosen")
        try app.press("Add Game")
        try app.title("Harbour Racer")
        try app.expect("the copy in the folder") { FileManager.default.fileExists(atPath: disk.appending(path: "Harbour Racer/HarbourRacer.exe").path) }
        try app.press("Advanced")
        try app.see("Drives")
        try app.checkLabels("the page of a game on a drive")
        // Its drive can't go while the game is on it, and its folder can go with it.
        try app.choose("Remove…", from: "More")
        try app.see("BrokeMyArm made that folder")
        try app.press("Delete Game, Saved Games and Its Folder")
        try app.expect("the game and its folder to be gone") { app.model.games.isEmpty && !FileManager.default.fileExists(atPath: disk.appending(path: "Harbour Racer").path) }
    },
    Check(name: "play-in-place") { app in
        let game = try app.main { try app.samples.racer() }
        try app.drop(game)
        try app.choose("Play where they are", from: "Files")
        try app.see("Found in")
        try app.press("Add Game")
        try app.title("Harbour Racer")
        try app.expect("a game on a drive") { app.model.games.first?.game.program.hasPrefix("D:") == true }
        try app.choose("Remove…", from: "More")
        try app.see("They stay there")
        try app.press("Delete Game and Saved Games")
        try app.expect("the game to be gone, not its files") { app.model.games.isEmpty && FileManager.default.fileExists(atPath: game.appending(path: "HarbourRacer.exe").path) }
    },
    Check(name: "drives", prepare: { samples in samples.model.selection = .game(try await samples.addAll()[1]) }) { app in
        let folder = try app.main { try app.samples.test.directory.file("Disk/Library/.here").deletingLastPathComponent() }
        try app.press("Advanced")
        try app.press("Add Folder…")
        try app.answerPanel(folder, saying: "Choose a folder that programs")
        try app.expect("a drive") { app.model.bottles.contains { !$0.settings.folders.isEmpty } }
        try app.see("D:")
        try app.checkLabels("the drives of a game")
        try app.choose("Remove Drive", from: "Change")
        try app.expect("no drive") { app.model.bottles.allSatisfy { $0.settings.folders.isEmpty } }
        try app.expect("the folder to stay") { FileManager.default.fileExists(atPath: folder.path) }
    },
    Check(name: "remove-from-a-shared-bottle", prepare: { samples in
        let first = try await samples.addAll()[0]
        var new = NewGame(try await GameScan.scan(try samples.racer()))
        new.name = "Second Racer"
        new.bottle = first.bottle
        let second = try await samples.test.bottles.addGame(new)
        await samples.model.refresh()
        samples.model.selection = .game(second)
    }) { app in
        let bottle = try app.main { app.model.games.first { $0.name == "Second Racer" }!.bottle }
        let files = bottle.macURL(windowsPath: try app.main { app.model.games.first { $0.name == "Second Racer" }!.game.folder! })!
        try app.choose("Remove…", from: "More")
        try app.see("There is more in its bottle")
        try app.press("Remove and Delete Its Folder")
        try app.expect("the game and its files to be gone") { !app.model.games.contains { $0.name == "Second Racer" } && !FileManager.default.fileExists(atPath: files.path) }
        try app.expect("the bottle to stay") { app.model.bottles.contains { $0.id == bottle.id } }
    },
]
