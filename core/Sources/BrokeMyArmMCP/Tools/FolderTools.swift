import BrokeMyArmCore
import Foundation

extension Tool {
    static let folders = [addFolder, moveFolder, removeFolder]

    private static let addFolder = Tool(
        "add_folder", title: "Give a bottle a folder", .changes,
        """
        Shows a folder on the Mac, such as one on an external disk, to the programs in a bottle as a drive. A launcher can then keep its games there. \
        The programs may read, change and delete everything in it, so the person has to say yes in the app. Nothing may be running in the bottle. \
        get_bottle lists the drives a bottle has.
        """,
        parameters: [.bottle, .folder, .text("letter", "The drive letter, from D to Y. Leave it out for the first free one.")]
    ) { call in
        let bottle = try call.bottle(), folder = try call.folder(), letter = call.text("letter")?.uppercased()
        if let drive = bottle.settings.folders.first(where: { $0.path == folder.path }), letter == nil || letter == drive.letter {
            return ["bottle": .name(bottle.name), "drive": .string(drive.windowsPath), "note": "The bottle had this folder already."]
        }
        let notes = try call.workspace.bottles.folderNotes(folder, for: bottle.id)
        return try await call.job("Give \(bottle.name) a folder") { job in
            try await call.ask(job, about: bottle, "Let programs in \"\(bottle.name)\" use a folder?", message: Tool.question(bottle, folder, notes))
            try Tool.requireSame(folder)
            let drive = try await call.workspace.bottles.addFolder(folder, to: bottle.id, letter: letter)
            return ["bottle": .name(bottle.name), "drive": .string(drive.windowsPath), "folder": .name(drive.path)]
        }
    }

    private static let moveFolder = Tool(
        "move_folder", title: "Point a drive at another folder", .changes,
        """
        For when the person moved or renamed a drive's folder, or it's now on another disk. Points the drive at the folder's new place, so games keep \
        finding their files. It moves no files. The person has to say yes in the app, and nothing may be running in the bottle.
        """,
        parameters: [.bottle, .text("letter", "The drive letter, such as D.").required, .folder]
    ) { call in
        let bottle = try call.bottle(), folder = try call.folder(), letter = try call.driveLetter(of: bottle)
        if bottle.settings.folders.contains(where: { $0.letter == letter && $0.path == folder.path }) {
            return ["bottle": .name(bottle.name), "drive": .string("\(letter):\\"), "note": "It was there already."]
        }
        let notes = try call.workspace.bottles.folderNotes(folder, for: bottle.id)
        return try await call.job("Point drive \(letter): of \(bottle.name) at another folder") { job in
            try await call.ask(job, about: bottle, "Change drive \(letter): of \"\(bottle.name)\"?", message: Tool.question(bottle, folder, notes))
            try Tool.requireSame(folder)
            let drive = try await call.workspace.bottles.changeFolder(letter, of: bottle.id, to: folder)
            return ["bottle": .name(bottle.name), "drive": .string(drive.windowsPath), "folder": .name(drive.path)]
        }
    }

    private static let removeFolder = Tool(
        "remove_folder", title: "Take a folder away from a bottle", .changes,
        """
        Removes a drive from a bottle, so that its programs can't reach that folder any more. The folder and its files stay on the Mac. \
        It's refused while a game in the library is on that drive. Nothing may be running in the bottle.
        """,
        parameters: [.bottle, .text("letter", "The drive letter, such as D.").required]
    ) { call in
        let bottle = try call.bottle(), letter = try call.driveLetter(of: bottle)
        try await call.workspace.bottles.removeFolder(letter, from: bottle.id)
        return ["bottle": .name(bottle.name), "removed": .string("\(letter):\\")]
    }

    private static func question(_ bottle: Bottle, _ folder: URL, _ notes: [FolderNote]) -> String {
        let warnings = notes.filter { $0 != .holdsFiles }.map { " " + PlainText.clean($0.message, limit: 400) }.joined()
        return "Programs in this bottle will be able to read, change and delete everything in this folder"
            + (bottle.settings.sandboxLevel == .withInternet ? ", and to send it away, because they can use the internet" : "") + ":\n\n"
            + PlainText.visible(folder.path) + (warnings.isEmpty ? "" : "\n\n" + warnings.dropFirst())
    }

    /// The answer was about one folder, so it mustn't count for another that took its place.
    static func requireSame(_ folder: URL) throws {
        guard try BottleStore.realFolderPath(folder) == folder.path else {
            throw ToolError("The folder changed while the person was asked. Nothing was changed. Look at it and try again.")
        }
    }
}

extension Parameter {
    fileprivate static let folder = Parameter.text("folder", "The full path of the folder on the Mac, such as /Volumes/Games/Library. It has to exist.").required
}

extension ToolCall {
    /// The folder that was passed, as macOS names it, so that the person is asked about
    /// the place that programs will really get.
    fileprivate func folder() throws -> URL {
        let path = (try required("folder") as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { throw ToolError("\"folder\" has to be a full path, such as /Volumes/Games/Library.") }
        return URL(filePath: try BottleStore.realFolderPath(URL(filePath: path)), directoryHint: .isDirectory)
    }

    fileprivate func driveLetter(of bottle: Bottle) throws -> String {
        let letter = try required("letter").uppercased().replacing(":", with: "").replacing("\\", with: "")
        guard bottle.settings.folders.contains(where: { $0.letter == letter }) else {
            let known = bottle.settings.folders.map { "\($0.letter):" }.joined(separator: ", ")
            throw ToolError("\(bottle.name) has no such drive. " + (known.isEmpty ? "It has no folders." : "It has: \(known)."))
        }
        return letter
    }
}
