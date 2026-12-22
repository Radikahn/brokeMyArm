import BrokeMyArmCore
import Foundation

extension Tool {
    static let adding = [addGame, installGame, finishInstallation, runInstaller, removeGame]

    private static let addGame = Tool(
        "add_game", title: "Add an installed game", .changes,
        """
        Copies a game that is already installed, given as its folder or .exe, into a bottle and lists it in the library. The original isn't changed. \
        With copy_to the copy goes to a folder such as one on an external disk, and with in_place nothing is copied. The person is asked first. For a setup program use install_game. Copying can take minutes.
        """,
        parameters: [
            .text("path", "The game's folder or .exe on the Mac, as a full path.").required,
            .text("name", "What to call it. Defaults to the name in its program."),
            .text("program", "Which program to play, relative to the folder. Defaults to the most likely one."),
            .text("bottle", "An existing bottle to add it to. Defaults to a new one."),
            .text("engine", "For a new bottle: an engine id from list_library. Defaults to the best one."),
            .flag("sandbox", "For a new bottle, true by default. false lets it reach the internet and all of the person's files. Try internet first."),
            .internet,
            .text("copy_to", "A folder on the Mac to copy the game to, instead of into the bottle. It becomes a drive of the bottle. Full path."),
            .flag("in_place", "true to play the game from the folder it's in, without a copy."),
        ]
    ) { call in
        let path = try call.macPath("path"), name = call.text("name"), program = call.text("program"), engine = call.text("engine")
        let bottle = try call.text("bottle").map { try call.workspace.bottles.bottle(named: $0) }
        if bottle != nil && (engine != nil || call.flag("sandbox") != nil || call.flag("internet") != nil) { throw ToolError("An existing bottle keeps its engine and sandbox. Leave out engine, sandbox and internet.") }
        if let bottle, bottle.settings.launcher != nil { throw ToolError("\"\(PlainText.clean(bottle.name, limit: 100))\" belongs to a game launcher. Leave out bottle, so that the game gets one of its own.") }
        let level = try call.sandboxLevel() ?? .on
        if let name { try Game.validateName(name) }
        let scan = try await GameScan.scan(path)
        let wanted = program?.replacing("\\", with: "/")
        let chosen = wanted.map { text in scan.candidates.first { $0.relativePath.caseInsensitiveCompare(text) == .orderedSame } } ?? scan.best
        guard let chosen else {
            throw ToolError("There is no program \(PlainText.clean(program ?? "", limit: 200)) there. There are: \(scan.candidates.map { PlainText.clean($0.relativePath, limit: 200) }.joined(separator: ", ")).")
        }
        if program == nil && scan.isInstaller {
            throw ToolError("\(PlainText.clean(chosen.relativePath, limit: 200)) looks like an installer. Use install_game with it, or name the program to play with \"program\".")
        }
        var new = NewGame(scan, program: chosen)
        if let name { new.name = name }
        new.bottle = bottle?.id
        new.sandbox = level
        new.engine = engine ?? call.workspace.engines.recommended(for: chosen.program)?.id
        // The folder that programs get, if the game doesn't go into the bottle.
        var shared: (folder: URL, drive: BottleFolder?, notes: [FolderNote])?
        let inPlace = call.flag("in_place") == true
        if inPlace && call.text("copy_to") != nil { throw ToolError("Use copy_to or in_place, not both.") }
        if inPlace && new.program.isEmpty { throw ToolError("This program is in a folder with other files, so it can't be played where it is. Use copy_to.") }
        if inPlace || call.text("copy_to") != nil {
            shared = try call.shared(inPlace ? new.source : call.macPath("copy_to"), with: bottle)
            new.destination = inPlace ? .inPlace : .copy(to: shared!.folder)
        }
        let asked = try AskedFile(chosen.program.url)
        return try await call.job("Add \(new.name)") { [new, shared] job in
            // The scan followed links, so this is the folder that counts.
            let source = PlainText.visible(new.source.path), name = PlainText.visible(chosen.relativePath)
            var message = inPlace ? "BrokeMyArm will add \(name) in \(source) to your library and play it where it is."
                : "BrokeMyArm will copy \(source)\(shared.map { " to \(PlainText.visible($0.folder.path))" } ?? "") and add \(name) to your library, so that it can be played."
            if let shared { message += Tool.access(shared.folder, shared.drive, shared.notes) }
            let reaches = bottle?.settings.sandboxLevel ?? level
            if reaches != .on { message += " " + reaches.warning + call.caution(reaches, engine: bottle?.settings.engine ?? new.engine) }
            let title = "Add \"\(new.name)\" to the library?"
            if let bottle { try await call.ask(job, about: bottle, title, message: message) } else { try await job.ask(title, message: message) }
            try asked.requireSame()
            if let shared { try Tool.requireSame(shared.folder) }
            let ref = try await call.workspace.bottles.addGame(new) { job.report($0) }
            let added = try call.workspace.bottles.bottle(ref.bottle)
            return ["game": .string(ref.game.uuidString), "name": .name(new.name), "bottle": .string(ref.bottle.description),
                    "bottle_name": .name(added.name), "sandbox": .bool(added.settings.sandbox), "internet": .bool(added.settings.sandboxLevel.hasInternet)]
        }
    }

    private static let installGame = Tool(
        "install_game", title: "Run a game's installer", .changes,
        """
        Runs a setup program (.exe or .msi) in a new bottle. The person is asked first, and then has to click through the installer's windows. \
        The job ends when the installer does. Then finish_installation lists a program as the game.
        """,
        parameters: [
            .text("installer", "The setup .exe or .msi on the Mac, as a full path.").required,
            .text("name", "What to call the game. Defaults to a name from the installer."),
            .text("engine", "An engine id from list_library. Defaults to the best one."),
            .flag("sandbox", "true by default, with no internet. false lets the installer and the game reach the internet and all of the person's files. Try internet first."),
            .internet,
            .text("folder", "A folder on the Mac, such as one on an external disk, that the new bottle sees as drive D:, to install into. Full path."),
        ]
    ) { call in
        let asked = try AskedFile(call.macPath("installer")), file = asked.url, level = try call.sandboxLevel() ?? .on
        let name = call.text("name") ?? NewInstallation.suggestedName(for: file), engine = call.text("engine")
        try Game.validateName(name)
        let shared = try call.text("folder").map { _ in try call.shared(call.macPath("folder"), with: nil) }
        return try await call.job("Install \(name)") { job in
            var message = "BrokeMyArm will run \(PlainText.visible(file.path)) as an installer in a new bottle."
            if level != .on { message += " " + level.warning + call.caution(level, engine: engine) }
            if let shared { message += Tool.access(shared.folder, nil, shared.notes) }
            try await job.ask("Run the installer for \"\(name)\"?", message: message)
            try asked.requireSame()
            if let shared { try Tool.requireSame(shared.folder) }
            let new = NewInstallation(name: name, installer: file, engine: engine, sandbox: level, folder: shared?.folder)
            let running = try await call.workspace.runner.install(new) { job.report($0) }
            await call.server.started.note(running.bottle, call.workspace.bottles)
            return try await call.follow(installer: running, job)
        }
    }

    private static let finishInstallation = Tool(
        "finish_installation", title: "List an installed program as a game", .changes,
        """
        After an installer has ended, adds one of the programs it left to the library. get_bottle shows them in installed_programs.
        """,
        parameters: [
            .bottle,
            .text("program", "The path from installed_programs. Defaults to the most likely game."),
            .text("name", "What to call the game. Defaults to the name of the program."),
        ]
    ) { call in
        let bottle = try call.bottle(), wanted = call.text("program"), name = call.text("name")
        if let name { try Game.validateName(name) }
        guard bottle.settings.installation != nil else { throw ToolError("Nothing is being installed in \"\(bottle.name)\".") }
        if call.workspace.bottles.activity(bottle.id).isRunning { throw ToolError("The installer of \"\(bottle.name)\" still runs. Wait until it ends, or stop_bottle.") }
        let found = try await call.workspace.bottles.installedPrograms(in: bottle.id)
        let chosen = wanted.map { text in found.first { $0.path.caseInsensitiveCompare(text) == .orderedSame } } ?? found.first
        guard let chosen else {
            throw ToolError(found.isEmpty
                ? "The installer left no programs. Run it again with run_installer, with internet if it needed that, or delete_bottle."
                : "There is no such program. There are: \(found.map { PlainText.clean($0.path, limit: 200) }.joined(separator: ", ")).")
        }
        let ref = try await call.workspace.bottles.finishInstallation(bottle.id, with: chosen, name: name)
        return ["game": .string(ref.game.uuidString), "name": .name(name ?? chosen.name), "bottle": .string(ref.bottle.description)]
    }

    private static let runInstaller = Tool(
        "run_installer", title: "Run an installer again", .changes,
        """
        Runs a bottle's installer once more, for example after it failed. If it needed the internet, set internet. without_sandbox is for \
        what still fails then. Both count for the whole bottle and last, and with either the person is asked each time.
        """,
        parameters: [.bottle, .internet, .flag("without_sandbox", "true to turn the sandbox off. Programs then reach all of the person's files.")]
    ) { call in
        let bottle = try call.bottle()
        guard bottle.settings.installation != nil else { throw ToolError("Nothing is being installed in \"\(bottle.name)\".") }
        if call.workspace.bottles.activity(bottle.id).isRunning { throw ToolError("\"\(bottle.name)\" is running. stop_bottle ends it first.") }
        let now = bottle.settings.sandboxLevel
        let level = max(now, call.flag("without_sandbox") == true ? .off : call.flag("internet") == true ? .withInternet : .on)
        return try await call.job("Run the installer in \(bottle.name)") { job in
            if level != .on {
                let path = bottle.settings.installation?.installer ?? ""
                let asked = try AskedFile(bottle.macURL(windowsPath: path) ?? URL(filePath: path))
                try await call.ask(job, about: bottle, level == .off ? "Run the installer again without a sandbox?" : "Run the installer again with internet?", message:
                    level.warning + (level > now ? " This lasts." : "") + call.caution(level, engine: bottle.settings.engine)
                    + "\n\nBrokeMyArm will run:\n\(PlainText.visible(path))" + ToolCall.startsWith(bottle))
                try asked.requireSame()
                if level > now { _ = try await call.workspace.bottles.setSandbox(bottle.id, level) }
            }
            let running = try await call.server.started.start(in: bottle.id, call.workspace.bottles) { try await call.workspace.runner.launchInstaller(in: bottle.id) }
            return try await call.follow(installer: running, job)
        }
    }

    private static let removeGame = Tool(
        "remove_game", title: "Remove a game", .destroys,
        """
        Takes a game out of the library. If nothing else is in its bottle, the bottle is deleted with the copy of the game and its saved games. \
        Otherwise the files stay. delete_files also deletes the game's folder, which works only for one that BrokeMyArm made. The person is asked first.
        """,
        parameters: Parameter.game + [.flag("delete_files", "true to also delete the game's folder, on a drive or in a shared bottle.")]
    ) { call in
        let found = try call.game(), bottle = found.bottle
        let files = try call.workspace.bottles.files(of: found.game.id, in: bottle.id), isAlone = files.hasOwnBottle
        if isAlone && call.workspace.bottles.activity(bottle.id).isRunning { throw ToolError("\"\(found.game.name)\" is running. stop_bottle ends it first.") }
        var folder: URL?
        if call.flag("delete_files") == true {
            if call.workspace.bottles.activity(bottle.id).isRunning { throw ToolError("\"\(bottle.name)\" is running. stop_bottle ends it first.") }
            guard files.canDelete, let owned = files.folder else {
                throw ToolError("BrokeMyArm didn't make a folder for \"\(found.game.name)\", or it isn't there right now, so it won't delete its files. Leave out delete_files.")
            }
            folder = owned
        }
        return try await call.job("Remove \(found.game.name)") { [folder] job in
            var message = isAlone ? await call.deletionMessage(bottle) : "There is more in its bottle, so this takes the game off the list."
            if let folder { message += "\n\nThis folder is deleted with everything in it:\n\(PlainText.visible(folder.path))" }
            else if !isAlone { message += " Its files stay." }
            try await call.ask(job, about: bottle, isAlone ? "Delete \"\(found.game.name)\" and its saved games?" : "Remove \"\(found.game.name)\" from the library?", message: message)
            try await call.workspace.bottles.removeGame(found.game.id, in: bottle.id, deletingFiles: folder != nil, deletingBottle: isAlone)
            return ["removed": .name(found.game.name), "files_deleted": .bool(isAlone || folder != nil)]
        }
    }
}

extension Tool {
    /// What the person is told when programs get at a folder.
    static func access(_ folder: URL, _ drive: BottleFolder?, _ notes: [FolderNote]) -> String {
        if let drive { return " It's on drive \(drive.letter): (\(PlainText.visible(drive.path))), which the bottle already has." }
        let warnings = notes.filter { $0 != .holdsFiles }.map { " " + PlainText.clean($0.message, limit: 400) }.joined()
        return "\n\nPrograms in the bottle will be able to read, change and delete everything in this folder:\n\(PlainText.visible(folder.path))" + warnings
    }
}

extension ToolCall {
    /// Checks a folder before the person is asked about it.
    func shared(_ url: URL, with bottle: Bottle?) throws -> (folder: URL, drive: BottleFolder?, notes: [FolderNote]) {
        let path = try BottleStore.realFolderPath(url)
        let drive = bottle?.settings.folders.first { path == $0.path || path.hasPrefix($0.path + "/") }
        let notes = drive == nil ? try workspace.bottles.folderNotes(URL(filePath: path), for: bottle?.id) : []
        return (URL(filePath: path, directoryHint: .isDirectory), drive, notes)
    }

    /// A path on the Mac from the model.
    func macPath(_ parameter: String) throws -> URL {
        var path = try required(parameter)
        if path == "~" || path.hasPrefix("~/") { path = FileManager.default.homeDirectoryForCurrentUser.path + path.dropFirst() }
        guard path.hasPrefix("/") else { throw ToolError("\"\(parameter)\" has to be a full path on the Mac, such as /Users/me/Games/MyGame.") }
        return URL(filePath: path)
    }

    /// Waits for an installer and what it started, then says what it left.
    func follow(installer running: RunningProgram, _ job: Job) async throws -> JSON {
        let id = running.bottle
        job.report("The installer is running. The person follows its steps in its window",
                   advice: "Ask the person to click through the installer, then wait_for_job. read_log shows its messages.")
        _ = await running.waitUntilEnded()
        // It may have handed over to another program.
        while workspace.bottles.activity(id).isRunning { try await Task.sleep(for: .milliseconds(500)) }
        let bottle = try workspace.bottles.bottle(id)
        let found = try await workspace.bottles.installedPrograms(in: id)
        return .fields([
            "bottle": .string(id.description), "name": .name(bottle.name),
            "installed_programs": .array(found.prefix(20).map(JSON.installed)),
            "next": found.isEmpty ? "Nothing was installed. read_log may show why. run_installer tries again, delete_bottle gives up."
                : "finish_installation with this bottle and a program's path.",
        ])
    }
}

extension JSON {
    static func installed(_ program: InstalledProgram) -> JSON {
        ["name": .name(program.name), "path": .name(program.path)]
    }
}
