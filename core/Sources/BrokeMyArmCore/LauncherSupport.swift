import Foundation

extension Engine {
    /// Without this, a launcher's pages stay black, because the engine can't give its
    /// built-in browser the switches it needs. See docs/launchers.md.
    public var showsLaunchers: Bool { manifest.map(Self.showsLaunchers) ?? false }

    static func showsLaunchers(_ manifest: EngineManifest) -> Bool { manifest.features?.contains("browser-arguments") == true }

    /// Whether a window can show what another process draws into it, as browsers do.
    public var showsOtherProcesses: Bool { manifest?.features?.contains("cross-process-windows") == true }

    /// The window that a game with a window size runs in can have any size and go
    /// to full screen, and the picture is scaled with it.
    public var showsDesktopsAtAnySize: Bool { manifest?.features?.contains("resizable-desktop") == true }

    public static let windowCaution = "This engine's game window has a fixed size and can't go to full screen. Use a newer engine."

    public static let launcherCaution = "This engine can't show the pages of a game launcher, so its window will probably stay black. Use a newer engine."
}

/// Where the app suggests that a launcher keeps its games, such as `~/Games/Steam`.
/// A folder of its own, because a bottle without a sandbox can't share one with a
/// sandboxed bottle.
public func suggestedGamesFolder(for recipe: LauncherRecipe, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
    home.appending(path: "Games").appending(path: recipe.name.replacing("/", with: "-"), directoryHint: .isDirectory)
}

/// Everything about the launcher in a bottle, as the app, `bma` and assistants show it.
public struct LauncherStatus: Sendable, Hashable, Identifiable {
    public let bottle: Bottle
    public let recipe: LauncherRecipe
    /// The launcher's program as a Windows path. Nil until it's installed.
    public let program: String?
    public let library: LauncherLibrary
    /// Why the list of games couldn't be read.
    public let libraryProblem: String?
    /// Whether the launcher itself runs, not only something else in its bottle.
    public let isRunning: Bool
    /// The games whose programs run.
    public let runningGames: Set<LauncherGame.ID>

    public var id: Bottle.ID { bottle.id }
    /// What the app calls it: the launcher's own name, until the person gives its bottle
    /// another. That's how they tell two of a kind apart.
    public var name: String { bottle.name }
    public var isInstalled: Bool { program != nil }
    public var downloads: [LauncherGame] { library.games.filter { $0.download != nil } }

    /// What ends along with the launcher, in words, or nil if nothing does.
    public var whatElseEnds: String? {
        var parts: [String] = []
        let games = library.games.filter { runningGames.contains($0.id) }.map(\.name)
        if !games.isEmpty { parts.append("\(games.formatted(.list(type: .and))) may end too, without saving.") }
        let waiting = downloads.filter { $0.download?.isPaused == false }.map(\.name)
        if !waiting.isEmpty { parts.append("Downloading \(waiting.formatted(.list(type: .and))) stops until you open \(name) again.") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

extension BottleStore {
    /// The games among a launcher's that have a program running. It goes by the files
    /// that run, so it also finds a game that was started in the launcher's own window.
    public func runningGames(_ games: [LauncherGame], in id: Bottle.ID, processes: [BottleProcess]) -> Set<LauncherGame.ID> {
        let paths = paths(id)
        let folders = games.compactMap { game in paths.fileIdentity(windowsPath: game.folder).map { (game.id, $0) } }
        guard !folders.isEmpty else { return [] }
        var around: Set<FileIdentity> = []
        for process in processes where !process.isPartOfWindows {
            var path = process.program
            while let end = path.lastIndex(of: "\\") {
                path = String(path[..<end])
                if let folder = paths.fileIdentity(windowsPath: path) { around.insert(folder) }
            }
        }
        return Set(folders.filter { around.contains($0.1) }.map(\.0))
    }

    /// The programs that run from a launcher game's folder.
    public func processes(of game: LauncherGame, in id: Bottle.ID) -> [BottleProcess] {
        processes(in: id).filter { !runningGames([game], in: id, processes: [$0]).isEmpty }
    }

    /// Reads a launcher's files and looks at what runs. Starts nothing, but it reads
    /// disks, so don't call it on the main thread.
    @concurrent
    public func launcherStatus(of bottle: Bottle, recipe: LauncherRecipe, processes: [BottleProcess]? = nil) async -> LauncherStatus {
        let program = launcherProgram(recipe, in: bottle.id)
        var library = LauncherLibrary(), problem: String?
        if program != nil {
            do {
                library = try await launcherLibrary(recipe, in: bottle.id)
            } catch {
                problem = (error as? CoreError)?.description ?? error.localizedDescription
            }
        }
        let running = activity(bottle.id).isRunning ? processes ?? self.processes(in: bottle.id) : []
        let paths = paths(bottle.id)
        let own = Set(recipe.programs.compactMap { paths.fileIdentity(windowsPath: $0) })
        let isRunning = running.contains { paths.fileIdentity(windowsPath: $0.program).map(own.contains) == true }
        return LauncherStatus(bottle: bottle, recipe: recipe, program: program, library: library, libraryProblem: problem,
                              isRunning: isRunning, runningGames: runningGames(library.games, in: bottle.id, processes: running))
    }

    /// The same for every bottle that has a launcher.
    @concurrent
    public func launcherStatuses(_ recipes: RecipeStore, of bottles: [Bottle], processes: [Bottle.ID: [BottleProcess]] = [:]) async -> [LauncherStatus] {
        var result: [LauncherStatus] = []
        for bottle in bottles {
            guard let id = bottle.settings.launcher?.recipe, let recipe = recipes.launcher(id) else { continue }
            result.append(await launcherStatus(of: bottle, recipe: recipe, processes: processes[bottle.id]))
        }
        return result
    }
}

extension ProgramRunner {
    /// Ends a launcher's game and leaves the launcher and its downloads running.
    /// Unsaved progress is lost.
    /// - Returns: False if nothing of the game was running.
    @concurrent
    @discardableResult
    public func quitGame(_ game: LauncherGame, in id: Bottle.ID) async throws -> Bool {
        let processes = store.processes(of: game, in: id)
        for process in processes { try await quit(process, in: id) }
        return !processes.isEmpty
    }
}
