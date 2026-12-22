import ArgumentParser
import BrokeMyArmCore
import Foundation

struct LauncherCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "launcher", abstract: "Install and use a game launcher such as Steam or the EA app.",
        discussion: """
            Download the launcher's installer from its official page yourself (bma launcher list shows it). A launcher runs without the sandbox, so
            it and its games can use the internet, and read, change and delete your files. With --internet it runs in the sandbox with internet, which
            no real launcher has been tried in yet.

              bma launcher install steam ~/Downloads/SteamSetup.exe --games-folder ~/Games/Steam
              bma launcher games "Steam"
              bma launcher play "Steam" "Tiny Orbit"
              bma launcher window "Steam" "Tiny Orbit" 1280x720 --full-screen
              bma launcher quit "Steam" --game "Tiny Orbit"

            If its window stays black, have its built-in browser draw the other way, quit the launcher and open it again:

              bma launcher browser "Steam" separate-process
            """,
        subcommands: [List.self, Install.self, Open.self, Games.self, Play.self, Quit.self, Window.self, Browser.self])

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the launchers we know, and the ones that are installed.")

        func run() async throws {
            printTable([["ID", "LAUNCHER", "OFFICIAL PAGE"]] + workspace.recipes.launchers.map { [$0.id, $0.name, $0.page.absoluteString] })
            let installed = await workspace.bottles.launcherStatuses(workspace.recipes, of: try workspace.bottles.list().bottles)
            guard !installed.isEmpty else { return }
            print("")
            printTable([["BOTTLE", "LAUNCHER", "STATE", "GAMES"]] + installed.map {
                [$0.bottle.name, $0.recipe.name, !$0.isInstalled ? "not installed" : $0.isRunning ? "running" : "stopped", "\($0.library.games.count)"]
            })
        }
    }

    struct Install: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Run a launcher's installer in a bottle of its own.")
        @Argument(help: "The launcher's ID, from bma launcher list.") var launcher: String
        @Argument(help: "The installer that you downloaded.") var installer: String
        @Option(help: "A folder for its games, which becomes drive D:. It's created if it isn't there.") var gamesFolder: String?
        @Option(help: "The engine to use. Defaults to the best one.") var engine: String?
        @Flag(help: "Use the sandbox with internet, so that the launcher and its games can't reach your other files. No real launcher has been tried in it yet.") var internet = false

        func run() async throws {
            let level: SandboxLevel = internet ? .withInternet : .off
            guard let recipe = workspace.recipes.launcher(launcher) else {
                throw ValidationError("There is no launcher \"\(launcher)\". There are: \(workspace.recipes.launchers.map(\.id).joined(separator: ", "))")
            }
            let chosen = try workspace.engines.engine(engine ?? workspace.engines.all().first(where: \.showsLaunchers)?.id)
            if !chosen.showsLaunchers { printError("Note: \(Engine.launcherCaution)") }
            var names: Set<String> = []
            for bottle in try workspace.bottles.list().bottles { names.insert(bottle.name.lowercased()) }
            var name = recipe.name, number = 2
            while names.contains(name.lowercased()) { (name, number) = ("\(recipe.name) \(number)", number + 1) }
            printError("\(recipe.name) and its games: \(level.name). \(level.reach)")
            if internet && !chosen.checksCertificatesInSandbox { printError("Note: \(Engine.certificateCaution)") }
            let new = NewInstallation(name: name, installer: URL(filePath: installer), engine: chosen.id, sandbox: level,
                                      launcher: recipe, folder: gamesFolder.map { URL(filePath: $0) })
            let running = try await workspace.runner.install(new) { printError($0.message) }
            print("The installer runs in the bottle \"\(name)\". Follow its windows. Then: bma launcher games \"\(name)\"")
            _ = await running.waitUntilEnded()
        }
    }

    struct Open: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Open a launcher, or bring up its window.")
        @Argument(help: "The bottle's name.") var bottle: String

        func run() async throws {
            let bottle = try workspace.bottles.bottle(named: bottle)
            _ = try await workspace.runner.openLauncher(in: bottle.id)
        }
    }

    struct Games: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List a launcher's games and what it's doing.")
        @Argument(help: "The bottle's name.") var bottle: String

        func run() async throws {
            let status = try await launcherStatus(bottle)
            print("\(status.recipe.name): \(status.isRunning ? "running" : "not running")")
            if let problem = status.libraryProblem { printError("The list of games can't be read: \(problem)") }
            for folder in status.library.missingFolders { printError("Games in \(folder.path) aren't listed, but they aren't gone: \(folder.problem)") }
            if status.library.games.isEmpty { return print("No games yet.") }
            printTable([["ID", "GAME", "STATE", "FOLDER"]] + status.library.games.map { game in
                let state = status.runningGames.contains(game.id) ? "running"
                    : game.download.map { "\($0.isPaused ? "paused" : "downloading") \(Int($0.fraction * 100))%" } ?? (game.isInstalled ? "ready" : "not installed")
                return [game.id, game.name, state, game.folder]
            })
        }
    }

    struct Play: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Have a launcher start one of its games.")
        @Argument(help: "The bottle's name.") var bottle: String
        @Argument(help: "The game's name or ID.") var game: String

        func run() async throws {
            let status = try await launcherStatus(bottle)
            _ = try await workspace.runner.play(try find(game, in: status).id, withLauncherIn: status.id)
        }
    }

    struct Window: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show or change the window a launcher's game runs in.",
            discussion: """
                With a size, the game runs in one Mac window that you can drag to any size, and its picture is scaled. With "launcher",
                which is how a game starts out, it opens its windows however it and the launcher like. It counts from the game's next start.
                """)
        @Argument(help: "The bottle's name.") var bottle: String
        @Argument(help: "The game's name or ID.") var game: String
        @Argument(help: "The size the game sees, such as 1280x720, or \"launcher\".") var size: String?
        @Flag(inversion: .prefixedNo, help: "Start in full screen, or in a window.") var fullScreen: Bool?

        func validate() throws {
            if let size, size != "launcher", DesktopSize(size)?.isValid != true { throw ValidationError("\"\(size)\" isn't a size such as 1280x720, or \"launcher\".") }
        }

        func run() async throws {
            let status = try await launcherStatus(bottle)
            let found = try find(game, in: status)
            var window = status.bottle.settings.launcher?.gameWindows?[found.id]
            if size != nil || fullScreen != nil {
                if size == "launcher" && fullScreen == true { throw ValidationError("Full screen needs a window size.") }
                if fullScreen != nil && size == nil && window == nil { throw ValidationError("Full screen needs a window size, such as 1280x720.") }
                if size != "launcher" {
                    var new = window ?? GameWindow()
                    if let size, let wanted = DesktopSize(size) { new.size = wanted }
                    if let fullScreen { new.startsInFullScreen = fullScreen }
                    window = new
                } else {
                    window = nil
                }
                try await workspace.runner.setGameWindow(window, for: found.id, in: status.id)
            }
            guard let window else { return print("Window: as the launcher wants") }
            print("Window: \(window.size), starts \(window.startsInFullScreen ? "in full screen" : "as a window")")
            if let engine = try? workspace.engines.engine(status.bottle.settings.engine), !engine.showsDesktopsAtAnySize {
                printError("Note: \(Engine.windowCaution)")
            }
        }
    }

    struct Browser: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show or change how a launcher's built-in browser draws its pages.",
            discussion: """
                one-process: with switches that keep the drawing in the browser's own process. This is the default.
                separate-process: without them, as on Windows. Needs an engine that lists cross-process-windows.
                Try the other one if the launcher's window stays black, is empty or flickers.
                """)
        @Argument(help: "The bottle's name.") var bottle: String
        @Argument(help: "one-process or separate-process.") var way: LauncherBrowser?

        func run() async throws {
            let status = try await launcherStatus(bottle)
            guard let way else { return print(status.bottle.settings.launcher?.browser.rawValue ?? "") }
            try await workspace.bottles.setLauncherBrowser(way, in: status.id)
            print("\(status.recipe.name)'s browser: \(way.rawValue)." + (status.isRunning ? " Quit \(status.recipe.name) and open it again to see it." : ""))
        }
    }

    struct Quit: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Ask a launcher to end, or force quit one of its games with --game, which leaves the launcher running.")
        @Argument(help: "The bottle's name.") var bottle: String
        @Option(help: "Only this game.") var game: String?

        func run() async throws {
            let status = try await launcherStatus(bottle)
            if let game {
                let found = try find(game, in: status)
                print(try await workspace.runner.quitGame(found, in: status.id) ? "\(found.name) has ended." : "\(found.name) wasn't running.")
            } else {
                if let more = status.whatElseEnds { printError(more) }
                if try await !workspace.runner.quitLauncher(in: status.id) {
                    throw ValidationError("\(status.recipe.name) can't be asked to quit. Use its menu, or bma stop \"\(bottle)\".")
                }
            }
        }
    }
}

extension LauncherBrowser: ExpressibleByArgument {}

private func launcherStatus(_ name: String) async throws -> LauncherStatus {
    let bottle = try workspace.bottles.bottle(named: name)
    guard let id = bottle.settings.launcher?.recipe, let recipe = workspace.recipes.launcher(id) else {
        throw ValidationError("\"\(bottle.name)\" has no game launcher. See: bma launcher list")
    }
    return await workspace.bottles.launcherStatus(of: bottle, recipe: recipe)
}

private func find(_ wanted: String, in status: LauncherStatus) throws -> LauncherGame {
    let matches = status.library.games.filter { $0.id == wanted || $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
    guard let game = matches.first, matches.count == 1 else {
        throw ValidationError(matches.isEmpty ? "There is no game \"\(wanted)\". See: bma launcher games \"\(status.bottle.name)\"" : "Several games are called that. Use the ID: \(matches.map(\.id).joined(separator: ", "))")
    }
    return game
}
