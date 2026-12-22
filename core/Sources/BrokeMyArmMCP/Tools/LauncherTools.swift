import BrokeMyArmCore
import Foundation

extension Tool {
    static let launchers = [installLauncher, openLauncher, quitLauncher, setLauncherGameWindow]

    private static let installLauncher = Tool(
        "install_launcher", title: "Install a game launcher", .changes,
        """
        Installs a game launcher such as Steam or the EA app, from an installer that the person downloaded from the official page. list_library gives the launchers we know \
        with those pages; never download the installer yourself. It runs without a sandbox unless you set internet, so the person is asked first and then clicks through its windows. \
        After that they sign in and install a game in the launcher, and list_library shows it.
        """,
        parameters: [
            .text("launcher", "The launcher's id from launchers_available in list_library.").required,
            .text("installer", "The downloaded setup file on the Mac, as a full path.").required,
            .text("games_folder", "A folder on the Mac for its games, which becomes drive D: of its bottle. Without it, games go inside the bottle."),
            .text("engine", "An engine id from list_library. Defaults to the best one."),
            .flag("internet", "true for the sandbox with internet, which keeps the launcher and its games away from the person's other files. No real launcher has been tried in it yet, so it may not work."),
        ]
    ) { call in
        let level: SandboxLevel = call.flag("internet") == true ? .withInternet : .off
        let id = try call.required("launcher"), asked = try AskedFile(call.macPath("installer")), file = asked.url, engine = call.text("engine")
        guard let recipe = call.workspace.recipes.launcher(id) else {
            throw ToolError("There is no launcher \"\(PlainText.clean(id, limit: 100))\". There are: \(call.workspace.recipes.launchers.map(\.id).joined(separator: ", ")).")
        }
        let folder = try call.text("games_folder").map { _ in try call.macPath("games_folder") }
        // A folder that isn't there yet is made, and there is nothing in it to warn about.
        let shared = try folder.flatMap { FileManager.default.fileExists(atPath: $0.path) ? try call.shared($0, with: nil) : nil }
        return try await call.job("Install \(recipe.name)") { job in
            let engines = call.workspace.engines.all()
            let chosen = try call.workspace.engines.engine(engine ?? engines.first(where: \.showsLaunchers)?.id)
            let names = try call.workspace.bottles.list().bottles.map { $0.name.lowercased() }
            var name = recipe.name, number = 2
            while names.contains(name.lowercased()) { (name, number) = ("\(recipe.name) \(number)", number + 1) }
            var message = "BrokeMyArm will run \(PlainText.visible(file.path)) to install \(recipe.name). \(recipe.name) and every game it installs " + (level == .off ? "run without a sandbox: they can use the internet, and read, change and delete your files."
                : "run in the sandbox with internet. They can't reach your other files, but can send away what is in their bottle and its folders, and what you copy. No real launcher has been tried this way yet.") + call.caution(level, engine: chosen.id)
            if let shared { message += Tool.access(shared.folder, nil, shared.notes) } else if let folder { message += " It gets a new folder for its games: \(PlainText.visible(folder.path))" }
            if !chosen.showsLaunchers { message += " \(Engine.launcherCaution)" }
            try await job.ask("Install \(recipe.name)?", message: message)
            try asked.requireSame()
            if let shared { try Tool.requireSame(shared.folder) }
            let new = NewInstallation(name: name, installer: file, engine: chosen.id, sandbox: level, launcher: recipe, folder: shared?.folder ?? folder)
            let running = try await call.workspace.runner.install(new) { job.report($0) }
            let bottle = running.bottle
            await call.server.started.note(bottle, call.workspace.bottles)
            job.report("The installer is running. The person follows its steps in its window", advice: "Ask the person to click through the installer, then wait_for_job.")
            _ = await running.waitUntilEnded()
            // Many installers hand over to another program, and the launcher itself keeps running.
            while call.workspace.bottles.launcherProgram(recipe, in: bottle) == nil && call.workspace.bottles.activity(bottle).isRunning {
                try await Task.sleep(for: .milliseconds(500))
            }
            let isInstalled = call.workspace.bottles.launcherProgram(recipe, in: bottle) != nil
            return .fields([
                "bottle": .string(bottle.description), "name": .name(name), "installed": .bool(isInstalled),
                "next": isInstalled ? "Ask the person to sign in and install a game. open_launcher shows the launcher again, and list_library shows its games."
                    : "Nothing was installed. read_log may show why. run_installer tries again, delete_bottle gives up.",
            ])
        }
    }

    private static let openLauncher = Tool(
        "open_launcher", title: "Open a game launcher", .changes,
        "Starts the launcher in a bottle, or brings up its window if it runs. It opens a window on the person's screen.",
        parameters: [.bottle]
    ) { call in
        let bottle = try call.bottle()
        _ = try await call.server.started.start(in: bottle.id, call.workspace.bottles) { try await call.workspace.runner.openLauncher(in: bottle.id) }
        return ["bottle": .name(bottle.name), "state": "opening"]
    }

    private static let setLauncherGameWindow = Tool(
        "set_launcher_game_window", title: "Change the window a launcher's game runs in", .changes,
        """
        With a window size, a game that a launcher starts runs in one Mac window, which the person can drag to any size; the picture is scaled. \
        It counts from the game's next start. list_library shows each game's window. For games outside a launcher, use update_game.
        """,
        parameters: Parameter.game + [
            .text("window", "The size of the screen the game sees, such as 1280x720, or \"launcher\" to let the game open its own windows."),
            .flag("full_screen", "Start that window in full screen."),
        ]
    ) { call in
        guard let (status, game) = try await call.launcherGame() else {
            throw ToolError("No launcher has a game by that name. list_library shows them; for other games, use update_game.")
        }
        let text = call.text("window"), size = text.flatMap(DesktopSize.init), fullScreen = call.flag("full_screen")
        if let text, text != "launcher", size?.isValid != true { throw ToolError("\"window\" has to be a size such as 1280x720, or \"launcher\".") }
        guard text != nil || fullScreen != nil else { throw ToolError("Nothing to change. Pass window, full_screen or both.") }
        var window = status.bottle.settings.launcher?.gameWindows?[game.id]
        if text == "launcher" {
            if fullScreen == true { throw ToolError("\"full_screen\" needs a window size.") }
            window = nil
        } else {
            guard var new = window ?? size.map({ GameWindow(size: $0) }) else { throw ToolError("\"full_screen\" needs a window size. Pass \"window\" too, such as 1280x720.") }
            if let size { new.size = size }
            if let fullScreen { new.startsInFullScreen = fullScreen }
            window = new
        }
        try await call.workspace.runner.setGameWindow(window, for: game.id, in: status.id)
        let engine = try? call.workspace.engines.engine(status.bottle.settings.engine)
        return .fields([
            "game": .name(game.name), "bottle": .name(status.bottle.name),
            "window": .string(window?.size.description ?? "launcher"), "full_screen": .bool(window?.startsInFullScreen ?? false),
            "note": window != nil && engine?.showsDesktopsAtAnySize == false ? .string(Engine.windowCaution) : nil,
        ])
    }

    private static let quitLauncher = Tool(
        "quit_launcher", title: "Quit a launcher or its game", .destroys,
        """
        With "game", force quits that game and leaves the launcher and its downloads running; unsaved progress is lost, so the person is asked first unless you started it. \
        Without it, asks the launcher to end as its own menu does, which also stops its downloads and may end its games. get_bottle says what runs. \
        Some launchers can't be asked: stop_bottle forces them.
        """,
        parameters: [.bottle, .text("game", "The name or id of one of the launcher's games, from list_library.")]
    ) { call in
        let bottle = try call.bottle()
        if let wanted = call.text("game") {
            let status = try await call.launcherStatus(bottle)
            let game = try status.game(wanted)
            @Sendable func quit() async throws -> JSON {
                let ran = try await call.workspace.runner.quitGame(game, in: bottle.id)
                return ["bottle": .name(bottle.name), "game": .name(game.name), "was_running": .bool(ran)]
            }
            if try await call.launcherGamesAreOurs(bottle, only: game) { return try await quit() }
            return try await call.job("Quit \(game.name)") { job in
                try await call.ask(job, about: bottle, "Quit \(game.name)?", message: "It isn't asked to save first, so progress that isn't saved is lost.")
                return try await quit()
            }
        }
        let status = try await call.launcherStatus(bottle)
        @Sendable func quit() async throws -> JSON {
            let asked = try await call.workspace.runner.quitLauncher(in: bottle.id)
            return .fields([
                "bottle": .name(bottle.name), "asked_to_quit": .bool(asked),
                "note": asked ? status.whatElseEnds.map(JSON.name) : "This launcher can't be asked to quit. Use its own menu, or stop_bottle.",
            ])
        }
        if try await call.launcherGamesAreOurs(bottle) { return try await quit() }
        return try await call.job("Quit \(status.recipe.name)") { job in
            try await call.ask(job, about: bottle, "Quit \(status.recipe.name)?", message: PlainText.visible(status.whatElseEnds ?? "Its games may end too, without saving."))
            return try await quit()
        }
    }
}

extension LauncherStatus {
    /// A game by its ID or name.
    func game(_ wanted: String) throws -> LauncherGame {
        let matches = library.games.filter { $0.id == wanted || $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
        guard let game = matches.first else {
            throw ToolError("\(recipe.name) has no game \"\(PlainText.clean(wanted, limit: 100))\". It has: \(library.games.prefix(50).map { PlainText.clean($0.name, limit: 100) }.joined(separator: ", ")).")
        }
        guard matches.count == 1 else { throw ToolError("Several games match. Use one of these ids: \(matches.map(\.id).joined(separator: ", ")).") }
        return game
    }
}

extension ToolCall {
    func launcherStatus(_ bottle: Bottle) async throws -> LauncherStatus {
        guard let id = bottle.settings.launcher?.recipe, let recipe = workspace.recipes.launcher(id) else {
            throw ToolError("\"\(bottle.name)\" has no game launcher.")
        }
        return await workspace.bottles.launcherStatus(of: bottle, recipe: recipe)
    }

    /// The launcher game that "game" and "bottle" name, or nil if there is none.
    func launcherGame() async throws -> (status: LauncherStatus, game: LauncherGame)? {
        let wanted = try required("game")
        let bottles = try text("bottle").map { [try workspace.bottles.bottle(named: $0)] } ?? workspace.bottles.list().bottles
        var found: [(LauncherStatus, LauncherGame)] = []
        for status in await workspace.bottles.launcherStatuses(workspace.recipes, of: bottles) {
            found += status.library.games.filter { $0.id == wanted || $0.name.caseInsensitiveCompare(wanted) == .orderedSame }.map { (status, $0) }
        }
        if found.count > 1 { throw ToolError("Several games match. Add \"bottle\" with one of: \(found.map { "\($0.0.bottle.name) (\($0.0.id))" }.joined(separator: ", ")).") }
        return found.first.map { (status: $0.0, game: $0.1) }
    }

    /// Has a launcher start its game and waits a little for the game to show up.
    func play(_ game: LauncherGame, of status: LauncherStatus, watching patience: Duration) async throws -> JSON {
        _ = try await server.started.start(in: status.id, workspace.bottles) { try await workspace.runner.play(game.id, withLauncherIn: status.id) }
        let deadline = ContinuousClock.now + patience
        var running = false
        repeat {
            try await Task.sleep(for: .milliseconds(500))
            running = await workspace.bottles.launcherStatus(of: status.bottle, recipe: status.recipe).runningGames.contains(game.id)
        } while !running && ContinuousClock.now < deadline
        if running { await server.started.note(workspace.bottles.processes(of: game, in: status.id)) }
        return .fields([
            "game": .name(game.name), "bottle": .name(status.bottle.name), "state": running ? "working" : "starting",
            "note": running ? nil : "\(status.recipe.name) was asked to start it. It may update first or ask for a sign-in; list_library shows when it runs.",
        ])
    }
}

extension JSON {
    static func launcher(_ status: LauncherStatus) -> JSON {
        .fields([
            "name": .string(status.recipe.name), "id": .string(status.recipe.id), "installed": .bool(status.isInstalled),
            "state": status.isRunning ? "running" : "stopped", "browser": (status.bottle.settings.launcher?.browser.rawValue).map(JSON.string), "also_ends_when_quit": status.whatElseEnds.map(JSON.name),
            "games": .array(status.library.games.map { game in
                .fields([
                    "id": .string(game.id), "name": .name(game.name), "installed": .bool(game.isInstalled),
                    "state": status.runningGames.contains(game.id) ? "running" : "stopped",
                    "last_played": game.lastPlayed.map(JSON.date),
                    "window": status.bottle.settings.launcher?.gameWindows?[game.id].map { .string($0.size.description + ($0.startsInFullScreen ? ", full screen" : "")) },
                    "download": game.download.map { .fields(["percent": .int(Int($0.fraction * 100)), "paused": .bool($0.isPaused)]) },
                ])
            }),
            "unreadable_game_folders": status.library.missingFolders.isEmpty ? nil
                : .array(status.library.missingFolders.prefix(50).map { ["folder": .name($0.path), "problem": .name($0.problem)] }),
            "problem": status.libraryProblem.map(JSON.name),
        ])
    }
}
