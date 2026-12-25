import Foundation
import Observation

/// Runs Windows programs in bottles.
public struct ProgramRunner: Sendable {
    public let store: BottleStore
    /// tools/sandbox/sandboxed-wine, or nil when it wasn't found.
    public let sandboxTool: URL?
    public let recipes: RecipeStore
    let personalHome: URL

    private var runtime: WineRuntime { store.runtime }
    private var sessions: SessionTracker { SessionTracker(servers: store.runtime.servers) }

    public init(store: BottleStore, sandboxTool: URL?, recipes: RecipeStore = RecipeStore(directory: nil),
                personalHome: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.store = store
        self.sandboxTool = sandboxTool
        self.recipes = recipes
        self.personalHome = personalHome
    }

    /// Works out what `launch` would do, without starting anything.
    public func plan(_ request: LaunchRequest, in id: Bottle.ID) throws -> LaunchPlan {
        let bottle = try store.bottle(id)
        try bottle.paths.checkFolders()
        return try LaunchPlan(request: withBrowserSwitches(request, in: bottle), bottle: bottle, engine: store.engines.engine(bottle.settings.engine),
                              sandboxTool: sandboxTool, personalHome: personalHome, folderRules: store.folderRules,
                              helperProblem: bottle.settings.ports?.helper.flatMap(store.problem))
    }

    /// Starts a program and returns once it's running. The program carries on if
    /// this process ends.
    @concurrent
    public func launch(_ request: LaunchRequest, in id: Bottle.ID) async throws -> RunningProgram {
        try await launch(request, of: nil, in: id)
    }

    /// - Parameter game: The game that the request is for, so that it isn't started twice.
    @concurrent
    private func launch(_ request: LaunchRequest, of game: Game?, in id: Bottle.ID) async throws -> RunningProgram {
        let (_, lock) = try await store.lock(id)
        defer { lock.release() }
        let bottle = try store.bottle(id)
        // Only now: of two starts at the same moment, the second one has to see the first.
        if let game, wouldStartTwice(game, in: bottle) { throw CoreError.gameRunning(name: game.name) }
        try await checkCompatible(plan(request, in: id), with: bottle)
        // Plan again now that no program of another mode can be changing the bottle.
        let plan = try plan(request, in: id)
        try store.checkSharing(bottle.settings.folders.map(\.path), sandbox: plan.sandbox, except: id)
        try store.checkOrigin([plan.program.url, plan.process.workingDirectory], sandbox: plan.sandbox, except: id)
        try bottle.paths.writeDrives(bottle.settings.folders, isRunning: sessions.activity(bottle.paths).isRunning)
        if !sessions.activity(bottle.paths).isRunning { try store.linkInstalledGames(id) }
        // Before the program starts, so that no crash or failure can skip it.
        if plan.sandbox < bottle.settings.sandboxLevel { try store.save(id) { $0.sandboxLevel = plan.sandbox } }

        let header = Self.logHeader(plan, bottle: bottle)
        let log = try LogStore(bottle.paths).create(for: plan.program.name, header: header)
        var process = plan.process
        process.log = log.url
        // macOS names a running program by its real path.
        process.display = .init(engine: plan.engine.directory.resolvingSymlinksInPath(),
                                except: bottle.settings.launcher.flatMap { recipes.launcher($0.recipe)?.ownPrograms } ?? [])

        // Record the session first, so that a crash here can't leave a program
        // running that nobody knows the mode of.
        var session: BottleSession
        if case .running(let current?) = sessions.activity(bottle.paths) {
            session = current
            session.program = plan.program.name
        } else {
            session = BottleSession(engine: plan.engine.directory.path, sandbox: plan.sandbox, folders: plan.sandboxFolders, started: .now,
                                    program: plan.program.name, processes: [])
        }
        try sessions.save(session, bottle.paths)
        let launched = try WineSupport.launch(process, engine: plan.engine, runtime: runtime)
        session.processes.append(StartedProgram(path: plan.program.url.path, process: ProcessIdentity(pid: launched.processIdentifier)))
        do {
            try sessions.save(session, bottle.paths)
        } catch {
            launched.send(signal: SIGKILL)
            throw error
        }
        return await RunningProgram(bottle: id, plan: plan, log: log, headerLength: header.utf8.count, process: launched)
    }

    /// Starts a game with its own settings, unless it already runs. If it has a recipe
    /// and no settings file yet, it gets one with the recommended settings.
    @concurrent
    public func launch(game gameID: Game.ID, in id: Bottle.ID, logDetail: LogDetail? = nil, recordsSpeed: Bool = false) async throws -> RunningProgram {
        let game = try store.game(gameID, in: id)
        // Other programs in the bottle don't matter, only the game writes this file.
        if let recipe = recipes.recipe(for: game), !isRunning(game, in: id, activity: store.activity(id)) {
            let (_, lock) = try await store.lock(id)
            defer { lock.release() }
            // The game works without them, so a problem here shouldn't keep it from starting.
            try? store.writeRecommendedSettings(recipe, in: id)
        }
        var request = LaunchRequest(game)
        request.logDetail = logDetail
        request.recordsSpeed = recordsSpeed
        let running = try await launch(request, of: game, in: id)
        _ = try? await store.updateGame(gameID, in: id) { $0.lastPlayed = .now }
        return running
    }

    /// Only for games that need no launcher. A launcher decides itself what a second start
    /// of its game does, and it often stays open when the game has ended.
    private func wouldStartTwice(_ game: Game, in bottle: Bottle) -> Bool {
        guard bottle.settings.launcher == nil else { return false }
        return !store.running([game], in: bottle, activity: sessions.activity(bottle.paths), processes: nil, countsHandOver: false).isEmpty
    }

    /// Whether this game runs, as opposed to something else in its bottle. See
    /// `BottleStore.runningGames`, which answers for all games of a bottle at once.
    public func isRunning(_ game: Game, in id: Bottle.ID, activity: BottleActivity, processes: [BottleProcess]? = nil) -> Bool {
        guard activity.isRunning, let bottle = try? store.bottle(id) else { return false }
        // It may not have been added yet.
        let games = bottle.settings.games.filter { $0.id != game.id } + [game]
        return store.running(games, in: bottle, activity: activity, processes: processes).contains(game.id)
    }

    /// Moves a bottle to another engine. Wine's own files belong to one version, so
    /// they are replaced; games, saved games and settings stay.
    ///
    /// Works on a copy and swaps it in at the end, so a failure changes nothing.
    @concurrent
    public func changeEngine(_ id: Bottle.ID, to engineID: String, progress: @Sendable (BottleProgress) -> Void = { _ in }) async throws -> Bottle {
        progress(.preparing)
        let engine = try store.engines.engine(engineID)
        let (handle, lock) = try await store.lock(id)
        defer { lock.release() }
        let bottle = try store.bottle(id)
        if bottle.settings.engine == engine.id { return bottle }
        // Wine's server stays for a few seconds after the last program ends.
        _ = try await sessions.waitUntilStopped(bottle.paths, timeout: .seconds(6))
        try store.requireStopped(id, name: bottle.name, action: "change the engine of")
        try bottle.paths.checkFolders()

        let scratch = BottlePaths(directory: bottle.paths.directory.appending(path: Self.engineChange, directoryHint: .isDirectory))
        if handle.info(Self.engineChange) != nil { try handle.removeTree(Self.engineChange) }
        try handle.makeDirectory(Self.engineChange)
        do {
            let scratchHandle = try handle.open(Self.engineChange)
            try scratchHandle.makeDirectory("logs")
            try BottleStore.copyData(bottle.paths.data, to: scratch.data)
            try Task.checkCancellation()
            progress(.changingEngine)
            // Programs in the bottle may have changed its Windows files, which this
            // runs. So it needs the sandbox whenever they did.
            if bottle.settings.sandbox && sandboxTool == nil { throw CoreError.sandboxToolMissing }
            try await WindowsSetup(engine: engine, paths: scratch, runtime: runtime, sandboxTool: bottle.settings.sandbox ? sandboxTool : nil,
                                   usesFastSync: bottle.settings.usesFastSync).run(.update)
            progress(.finishing)
            // From here on it can't be cancelled: the swap is a single step.
            guard renameatx_np(handle.fd, "data", scratchHandle.fd, "data", UInt32(RENAME_SWAP)) == 0 else {
                throw CoreError.fileProblem(action: "replace", path: bottle.paths.data.path, reason: posixReason())
            }
            do {
                let changed = try store.save(id) { $0.engine = engine.id }
                try? handle.removeTree(Self.engineChange)
                return changed
            } catch {
                _ = renameatx_np(handle.fd, "data", scratchHandle.fd, "data", UInt32(RENAME_SWAP))
                throw error
            }
        } catch {
            try? handle.removeTree(Self.engineChange)
            throw error
        }
    }

    private static let engineChange = ".engine-change"

    /// Force quits everything in the bottle. Unsaved progress is lost.
    /// - Returns: False if nothing was running.
    @concurrent
    @discardableResult
    public func stop(_ id: Bottle.ID) async throws -> Bool {
        let paths = store.paths(id)
        guard case .running(let session) = store.activity(id) else { return false }
        let settings = try? store.bottle(id).settings
        let engine = try session.flatMap { Engine(directory: URL(filePath: $0.engine, directoryHint: .isDirectory)) }
            ?? store.engines.engine(settings?.engine)
        // The programs we started go first. One that hasn't reached its server yet
        // would survive it, and one that loses its server claims to have succeeded.
        for process in (session?.processes ?? []).compactMap(\.process) where process.isAlive { kill(process.pid, SIGKILL) }
        await WineSupport.killServer(engine: engine, paths: paths, runtime: runtime)
        guard try await sessions.waitUntilStopped(paths, timeout: .seconds(10)) else {
            throw CoreError.bottleWouldNotStop(name: settings?.name ?? id.description)
        }
        return true
    }

    /// Newest first.
    public func logs(_ id: Bottle.ID) -> [LogFile] { LogStore(store.paths(id)).all() }

    /// Wine's server opens files on behalf of its programs. If a sandboxed program
    /// shared a server with a normal one, it could reach files through it. The server also
    /// makes the connections, so one without internet could use it through another.
    private func checkCompatible(_ plan: LaunchPlan, with bottle: Bottle) async throws {
        func conflict() -> CoreError? {
            guard case .running(let session) = sessions.activity(bottle.paths) else { return nil }
            guard let session else { return .bottleModeConflict(name: bottle.name, running: nil) }
            if session.sandbox != plan.sandbox { return .bottleModeConflict(name: bottle.name, running: session.sandbox) }
            if session.engine != plan.engine.directory.path {
                return .bottleEngineConflict(name: bottle.name, runningEngine: URL(filePath: session.engine).lastPathComponent)
            }
            if let folder = session.firstOutOfReach(plan.neededFolders) {
                return .folderOutOfReach(path: folder, bottle: bottle.name, isDrive: bottle.settings.folders.contains { FolderRules.contains($0.path, folder) })
            }
            return nil
        }
        // The server stays for a few seconds after the last program ends.
        if conflict() != nil { _ = try await sessions.waitUntilStopped(bottle.paths, timeout: .seconds(6)) }
        if let error = conflict() { throw error }
        // A record left from an earlier session no longer applies.
        if !sessions.activity(bottle.paths).isRunning { sessions.clear(bottle.paths) }
    }

    private static func logHeader(_ plan: LaunchPlan, bottle: Bottle) -> String {
        let environment = plan.process.environment
        var lines = [
            "Program: \(plan.program.url.path) (\(plan.program.bitness))",
            "Bottle: \(bottle.name)",
            "Engine: \(plan.engine.id)",
            "Graphics: \(plan.method.name). \(plan.methodReason)",
            "Sandbox: \(plan.sandbox == .withInternet ? "on, with internet" : plan.isSandboxed ? "on" : "off")",
            "Log detail: \(plan.logDetail.rawValue)",
            "WINEDLLOVERRIDES: \(environment["WINEDLLOVERRIDES"] ?? "")",
            "WINEDEBUG: \(environment["WINEDEBUG"] ?? "")",
        ]
        for key in bottle.settings.environment.keys.sorted() { lines.append("\(key): \(environment[key] ?? "")") }
        if let ports = bottle.settings.ports { lines.append("Ports on this Mac: UDP \(ports.text)") }
        if let helper = plan.process.helper { lines.append("Beside it: \(ArgumentText.join(helper.command))") }
        lines += plan.notes.map { "Note: \($0)" }
        return lines.map { "# \($0)\n" }.joined() + "\n"
    }
}

/// A program that was started. SwiftUI views update when `state` changes.
@MainActor @Observable
public final class RunningProgram: Identifiable {
    public enum State: Hashable, Sendable {
        case running
        case ended(ExitStatus)
    }

    public nonisolated let id = UUID()
    public nonisolated let bottle: Bottle.ID
    public nonisolated let plan: LaunchPlan
    public nonisolated let log: LogFile
    public private(set) var state = State.running

    private nonisolated let process: any LaunchedProcess
    private nonisolated let headerLength: Int

    init(bottle: Bottle.ID, plan: LaunchPlan, log: LogFile, headerLength: Int, process: any LaunchedProcess) {
        self.bottle = bottle
        self.plan = plan
        self.log = log
        self.headerLength = headerLength
        self.process = process
        Task { [weak self] in
            let status = await process.waitForExit()
            self?.state = .ended(status)
        }
    }

    /// Waits for this program. Others that it started may still be running, as
    /// with a launcher that starts a game. `BottleStore.activity` covers those.
    public nonisolated func waitUntilEnded() async -> ExitStatus { await process.waitForExit() }

    /// What the program and Wine print, as it happens, until the program ends.
    public nonisolated func output() -> AsyncStream<Data> {
        let ended = Task { [process] in _ = await process.waitForExit() }
        let flag = EndFlag()
        Task { await ended.value; await flag.set() }
        return log.follow(from: headerLength) { await flag.isSet }
    }

    /// Ends this program only, by force if it doesn't react within five seconds.
    @concurrent
    public nonisolated func terminate() async {
        process.send(signal: SIGTERM)
        let force = Task { [process] in
            try await Task.sleep(for: .seconds(5))
            process.send(signal: SIGKILL)
        }
        _ = await process.waitForExit()
        force.cancel()
    }
}

private actor EndFlag {
    private(set) var isSet = false
    func set() { isSet = true }
}
