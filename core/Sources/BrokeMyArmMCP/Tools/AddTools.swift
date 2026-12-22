import BrokeMyArmCore
import Foundation

extension Tool {
    static let adding = [addGame, installGame, finishInstallation, runInstaller, removeGame]

    private static let addGame = Tool(
        "add_game", title: "Add an installed game", .changes,
        """
        Copies a game that is already installed, given as its folder or .exe, into a bottle and lists it in the library. The original isn't changed. \
        The person is asked first. For a setup program use install_game. Copying can take minutes.
        """,
        parameters: [
            .text("path", "The game's folder or .exe on the Mac, as a full path.").required,
            .text("name", "What to call it. Defaults to the name in its program."),
            .text("program", "Which program to play, relative to the folder. Defaults to the most likely one."),
            .text("bottle", "An existing bottle to add it to. Defaults to a new one."),
            .text("engine", "For a new bottle: an engine id from list_library. Defaults to the best one."),
            .flag("sandbox", "For a new bottle, true by default. false lets it reach the internet and the person's files, for launchers and online games."),
        ]
    ) { call in
        let path = try call.macPath("path"), name = call.text("name"), program = call.text("program"), engine = call.text("engine")
        let bottle = try call.text("bottle").map { try call.workspace.bottles.bottle(named: $0) }
        if bottle != nil && (engine != nil || call.flag("sandbox") != nil) { throw ToolError("An existing bottle keeps its engine and sandbox. Leave out engine and sandbox.") }
        let isSandboxed = call.flag("sandbox") ?? true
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
        new.isSandboxed = isSandboxed
        new.engine = engine ?? call.workspace.engines.recommended(for: chosen.program)?.id
        return try await call.job("Add \(new.name)") { [new] job in
            var message = "BrokeMyArm will copy \(path.path) and add \(chosen.relativePath) to your library, so that it can be played."
            if bottle == nil && !isSandboxed { message += " It gets no sandbox, so it can read, change and delete your files, and use the internet." }
            if let bottle, !bottle.settings.sandbox { message += " The bottle \"\(bottle.name)\" has no sandbox, so it can read, change and delete your files." }
            try await job.ask("Add \"\(new.name)\" to the library?", message: message)
            let ref = try await call.workspace.bottles.addGame(new) { job.report($0) }
            let added = try call.workspace.bottles.bottle(ref.bottle)
            return ["game": .string(ref.game.uuidString), "name": .name(new.name), "bottle": .string(ref.bottle.description),
                    "bottle_name": .name(added.name), "sandbox": .bool(added.settings.sandbox)]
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
            .flag("sandbox", "true by default, with no internet. false for installers that download something, and launchers."),
        ]
    ) { call in
        let file = try call.macPath("installer"), isSandboxed = call.flag("sandbox") ?? true
        let name = call.text("name") ?? NewInstallation.suggestedName(for: file), engine = call.text("engine")
        try Game.validateName(name)
        guard FileManager.default.fileExists(atPath: file.path) else { throw CoreError.fileNotFound(path: file.path) }
        return try await call.job("Install \(name)") { job in
            var message = "BrokeMyArm will run \(file.path) as an installer in a new bottle."
            if !isSandboxed { message += " Without a sandbox it can read, change and delete your files, and use the internet." }
            try await job.ask("Run the installer for \"\(name)\"?", message: message)
            let new = NewInstallation(name: name, installer: file, engine: engine, isSandboxed: isSandboxed)
            let running = try await call.workspace.runner.install(new) { job.report($0) }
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
                ? "The installer left no programs. Run it again with run_installer, without the sandbox if it needed the internet, or delete_bottle."
                : "There is no such program. There are: \(found.map { PlainText.clean($0.path, limit: 200) }.joined(separator: ", ")).")
        }
        let ref = try await call.workspace.bottles.finishInstallation(bottle.id, with: chosen, name: name)
        return ["game": .string(ref.game.uuidString), "name": .name(name ?? chosen.name), "bottle": .string(ref.bottle.description)]
    }

    private static let runInstaller = Tool(
        "run_installer", title: "Run an installer again", .changes,
        """
        Runs a bottle's installer once more, for example after it failed. without_sandbox turns the sandbox off for the whole bottle, \
        which lasts and needs a yes from the person.
        """,
        parameters: [.bottle, .flag("without_sandbox", "true if the installer needs the internet.")]
    ) { call in
        let bottle = try call.bottle()
        guard bottle.settings.installation != nil else { throw ToolError("Nothing is being installed in \"\(bottle.name)\".") }
        if call.workspace.bottles.activity(bottle.id).isRunning { throw ToolError("\"\(bottle.name)\" is running. stop_bottle ends it first.") }
        let leaves = call.flag("without_sandbox") == true && bottle.settings.sandbox
        return try await call.job("Run the installer in \(bottle.name)") { job in
            if leaves {
                try await job.ask("Run the installer again without a sandbox?", message: """
                    Everything in "\(bottle.name)" will be able to read, change and delete your files, and use the internet, also later.
                    """)
                _ = try await call.workspace.bottles.setSandboxed(bottle.id, false)
            }
            return try await call.follow(installer: try await call.workspace.runner.launchInstaller(in: bottle.id), job)
        }
    }

    private static let removeGame = Tool(
        "remove_game", title: "Remove a game", .destroys,
        """
        Takes a game out of the library. If it's the only game in its bottle, the bottle is deleted with the copy of the game and its saved games. \
        Otherwise the files stay. The person is asked first.
        """,
        parameters: Parameter.game
    ) { call in
        let found = try call.game(), bottle = found.bottle
        let isAlone = bottle.settings.games.count == 1
        if isAlone && call.workspace.bottles.activity(bottle.id).isRunning { throw ToolError("\"\(found.game.name)\" is running. stop_bottle ends it first.") }
        return try await call.job("Remove \(found.game.name)") { job in
            try await job.ask(isAlone ? "Delete \"\(found.game.name)\" and its saved games?" : "Remove \"\(found.game.name)\" from the library?",
                              message: isAlone ? call.deletionMessage(bottle) : "Other games use the same bottle, so this only takes the game off the list. Its files stay.")
            if isAlone {
                try await call.workspace.bottles.delete(bottle.id)
            } else {
                try await call.workspace.bottles.forgetGame(found.game.id, in: bottle.id)
            }
            return ["removed": .name(found.game.name), "files_deleted": .bool(isAlone)]
        }
    }
}

extension ToolCall {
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
