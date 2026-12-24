import AppKit
import BrokeMyArmCore
import Observation

/// A game as the library shows it.
public struct GameEntry: Identifiable, Hashable, Sendable {
    public let bottle: Bottle
    public var game: Game

    public var id: GameRef { GameRef(bottle: bottle.id, game: game.id) }
    public var name: String { game.name }
    public var programURL: URL? { bottle.macURL(windowsPath: game.program) }
    /// The game's folder as a Windows path. A game added by hand may only name its program.
    public var folderPath: String { game.folder ?? game.program.split(separator: "\\").dropLast().joined(separator: "\\") }
    public var folderURL: URL? { bottle.macURL(windowsPath: folderPath) }
    public var isSandboxed: Bool { bottle.settings.sandbox }
}

public enum GameState: Hashable, Sendable {
    case stopped, starting, running, stopping
    /// Something else runs in the game's bottle.
    case bottleBusy

    var isActive: Bool { self != .stopped }
}

public enum SidebarItem: Hashable, Sendable {
    case library
    case bottles
    case storage
    case game(GameRef)
    case addition(UUID)
    case installation(Bottle.ID)
    case launcher(Bottle.ID)
}

/// A message for an alert, when there is no better place to show what went wrong.
public struct Notice: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let title: String
    public let message: String
}

/// Everything the main window shows. All changes go through here.
@MainActor @Observable
public final class AppModel {
    public let workspace: Workspace
    public let icons = IconStore()
    public let engineList = EnginesModel()
    public let appUpdates = UpdatesModel()
    public private(set) var games: [GameEntry] = []
    /// Bottles where an installer runs, or ran without anyone picking the game yet.
    public private(set) var installations: [Bottle] = []
    /// What the installers left there, once they have ended.
    public private(set) var installed: [Bottle.ID: [InstalledProgram]] = [:]
    public private(set) var installerReports: [Bottle.ID: RunReport] = [:]
    /// Every bottle that works, including empty ones.
    public private(set) var bottles: [Bottle] = []
    public private(set) var damaged: [DamagedBottle] = []
    public private(set) var engines: [Engine] = []
    public private(set) var additions: [Addition] = []
    public private(set) var reports: [GameRef: RunReport] = [:]
    public private(set) var details: [GameRef: GameDetails] = [:]
    /// False until the disk has been read once, so that the library doesn't flash "empty".
    public private(set) var hasLoaded = false
    public var selection: SidebarItem? = .library
    public var newGame: NewGameModel?
    public var moving: MoveModel?
    public var snapshotSheet: SnapshotsModel?
    /// The games that are on their way to another place.
    public internal(set) var moves: [GameRef: MoveModel] = [:]
    public let storage = StorageModel()
    public var launcherInstall: LauncherInstallModel?
    /// Each bottle that has a game launcher, with its games.
    public internal(set) var launchers: [LauncherStatus] = []
    /// Whether reading them takes long, such as while macOS asks the person about a disk.
    var isWaitingForLaunchers = false
    /// Reads what launchers have. Tests replace it.
    @ObservationIgnored lazy var launcherReader: @Sendable ([Bottle], [Bottle.ID: [BottleProcess]]) async -> [LauncherStatus] = { [workspace] bottles, processes in
        await workspace.bottles.launcherStatuses(workspace.recipes, of: bottles, processes: processes)
    }
    /// How long everything else waits for that.
    @ObservationIgnored var launcherPatience = Duration.seconds(2)
    var startingGames: Set<LauncherGameKey> = []
    var quittingGames: Set<LauncherGameKey> = []
    var openingLaunchers: Set<Bottle.ID> = []
    var quittingLaunchers: Set<Bottle.ID> = []
    /// Opens a web page in the browser. Tests replace it.
    @ObservationIgnored public var openWebPage: (URL) -> Void = { NSWorkspace.shared.open($0) }
    public var notice: Notice?
    /// Questions from assistants that wait for this person, oldest first.
    public internal(set) var questions: [Approval] = []
    public internal(set) var assistantSettings = AssistantSettings()
    /// How fast games ran, and which are to be measured. See `AppModel+Speed`.
    var speeds: [SpeedKey: SpeedStatus] = [:]
    /// What measures the Mac while a game is recorded. Tests replace it.
    @ObservationIgnored var meter: any SystemMeter = MacMeter()
    /// How long after a game's first picture nothing counts. Tests can't wait that long.
    @ObservationIgnored var speedSkip = SpeedRecorder.Options().skip

    let monitor: ActivityMonitor
    /// What the log window shows. See `openLogs`.
    @ObservationIgnored public private(set) lazy var logWindow = LogModel(workspace: workspace)
    private var starting: Set<GameRef> = []
    private var stopping: Set<Bottle.ID> = []
    /// Games whose end is still to be explained, including ones that an earlier
    /// session of the app started.
    @ObservationIgnored private var watched: Set<GameRef> = []
    @ObservationIgnored private var wasStopped: Set<Bottle.ID> = []
    @ObservationIgnored private var cancelled: Set<Bottle.ID> = []
    @ObservationIgnored private var lastSave: Task<Void, Never>?
    /// Saves that aren't on the disk yet.
    @ObservationIgnored private var unsaved = 0
    @ObservationIgnored private var updates: Task<Void, Never>?
    /// How often to look whether a launcher started something. Tests can't wait that long.
    @ObservationIgnored var launcherCheck = Duration.seconds(1)

    public init(workspace: Workspace) {
        self.workspace = workspace
        monitor = ActivityMonitor(store: workspace.bottles)
    }

    // MARK: Keeping up with the disk

    /// Call once when the app starts.
    public func launch() async {
        await reloadEngines()
        await reload()
        // A new version that gets this far works. See `UpdateHelper`. This comes before anything
        // outside the app's own folders: macOS may ask the person whether we may open another
        // disk, and with nobody there the old version would come back.
        workspace.updater.reportStart()
        await refresh()
        adoptRunningGames()
        start()
    }

    /// Reads everything now, then keeps looking for changes, such as ones made by `bma`.
    public func start() {
        guard updates == nil else { return }
        watchDisks()
        startLookingForUpdates()
        updates = Task { [weak self] in
            await self?.reloadEngines()
            while !Task.isCancelled {
                await self?.refresh()
                if self == nil { return }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    public func reloadEngines() async {
        let store = workspace.engines
        engines = await Task.detached { store.all() }.value
    }

    public func refresh() async {
        await reload()
        await monitor.refresh()
        await readLaunchers()
        await loadAssistants()
        noticeEndings()
        await noticeUpdates()
    }

    private func reload() async {
        let store = workspace.bottles
        // A save that is under way knows better than the disk. It reloads when it's done.
        guard unsaved == 0 else { return }
        let pending = lastSave
        let result = await Task.detached { Result { try store.list() } }.value
        guard pending == lastSave else { return }
        hasLoaded = true
        guard case .success(let listing) = result else {
            if case .failure(let error) = result, games.isEmpty, notice == nil { show(error, title: "The library can't be read") }
            return
        }
        let found = listing.bottles.flatMap { bottle in bottle.settings.games.map { GameEntry(bottle: bottle, game: $0) } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        // Assigning an equal value would still redraw every view.
        if found != games { games = found }
        if listing.bottles != bottles { bottles = listing.bottles }
        // A launcher's bottle has its own page, also while it installs.
        let installing = listing.bottles.filter { $0.settings.installation != nil && $0.settings.launcher == nil }
        if installing != installations { installations = installing }
        if listing.damaged.map(\.id) != damaged.map(\.id) { damaged = listing.damaged }
        if case .game(let ref) = selection, entry(ref) == nil { selection = .library }
        if case .installation(let id) = selection, installation(id) == nil { selection = .library }
    }

    // MARK: Games

    public func entry(_ ref: GameRef) -> GameEntry? { games.first { $0.id == ref } }

    public func state(of entry: GameEntry) -> GameState {
        if starting.contains(entry.id) { return .starting }
        guard monitor.activity(entry.bottle.id).isRunning else { return .stopped }
        if stopping.contains(entry.bottle.id) { return .stopping }
        return monitor.games[entry.bottle.id]?.contains(entry.game.id) == true ? .running : .bottleBusy
    }

    /// With the ones of launchers.
    var gameCount: Int { games.count + launchers.map(\.library.games.count).reduce(0, +) }

    /// Puts the cursor in the library's search field, once.
    var wantsSearch = false
    /// The same for the Help window.
    var wantsHelpSearch = false
    /// The tab that the Settings window shows.
    var settingsTab = SettingsView.Page.assistants

    public var selectedGame: GameEntry? {
        if case .game(let ref) = selection { entry(ref) } else { nil }
    }

    /// The launcher whose page shows.
    public var selectedLauncher: LauncherStatus? {
        if case .launcher(let id) = selection { launcher(id) } else { nil }
    }

    public func engine(for bottle: Bottle) -> Engine? {
        if let id = bottle.settings.engine { engines.first { $0.id == id } } else { engines.first }
    }

    /// Reads the game's program and looks for others next to it.
    public func loadDetails(_ ref: GameRef) async {
        guard let entry = entry(ref) else { return }
        var loaded = await GameDetails.load(entry)
        if let recipe = recipe(for: entry) {
            let store = workspace.bottles
            do {
                loaded.settings = try await Task.detached { try store.gameSettings(recipe, in: ref.bottle) }.value
            } catch {
                loaded.settingsProblem = (error as? CoreError)?.description ?? error.localizedDescription
            }
        }
        if details[ref] != loaded { details[ref] = loaded }
    }

    public func advice(for entry: GameEntry) -> MethodAdvice? {
        guard let program = details[entry.id]?.program else { return nil }
        return MethodAdvice(program: program, engine: engine(for: entry.bottle))
    }

    /// What we know about this game's own settings, if anything.
    public func recipe(for entry: GameEntry) -> GameRecipe? { workspace.recipes.recipe(for: entry.game) }

    /// Changes a setting in the game's own settings file, while the game is stopped.
    public func setGameSetting(_ setting: GameRecipe.Setting, to value: String, for ref: GameRef) {
        guard let entry = entry(ref), let recipe = recipe(for: entry) else { return }
        details[ref]?.settings?.values[setting.id] = value
        save { try await $0.setGameSetting(setting, of: recipe, to: value, in: ref.bottle) }
        let mine = lastSave
        Task {
            await mine?.value
            if lastSave == mine { await loadDetails(ref) }
        }
    }

    public func update(_ ref: GameRef, _ change: @escaping @Sendable (inout Game) -> Void) {
        // Show the change at once. The disk follows, and wins if it disagrees.
        if let index = games.firstIndex(where: { $0.id == ref }) { change(&games[index].game) }
        save { try await $0.updateGame(ref.game, in: ref.bottle, change) }
    }

    public func updateBottle(_ id: Bottle.ID, _ change: @escaping @Sendable (inout BottleSettings) -> Void) {
        save { _ = try await $0.updateSettings(id, change) }
    }

    /// Ask the person before giving a bottle more than it has.
    public func setSandbox(_ id: Bottle.ID, _ level: SandboxLevel) {
        save { _ = try await $0.setSandbox(id, level) }
    }

    /// One save after the other, in the order they were made.
    private func save(_ work: @escaping @Sendable (BottleStore) async throws -> Void) {
        let store = workspace.bottles, previous = lastSave
        unsaved += 1
        lastSave = Task {
            defer { unsaved -= 1 }
            await previous?.value
            do {
                try await work(store)
            } catch {
                show(error, title: "The change couldn't be saved")
            }
        }
        let mine = lastSave
        Task {
            await mine?.value
            if lastSave == mine { await reload() }
        }
    }

    /// Waits until every change is on the disk and shown.
    public func finishSaving() async {
        while let current = lastSave {
            await current.value
            if current == lastSave { break }
        }
        await reload()
    }

    // MARK: Playing

    public func play(_ ref: GameRef) async {
        guard let entry = entry(ref), !starting.contains(ref), !isMoving(in: ref.bottle) else { return }
        reports[ref] = nil
        starting.insert(ref)
        defer { starting.remove(ref) }
        await finishSaving()
        wasStopped.remove(ref.bottle)
        do {
            let running = try await start(.game(ref.game), in: ref.bottle) { try await workspace.runner.launch(game: ref.game, in: ref.bottle) }
            await refresh()
            follow(running, ref, name: entry.name)
        } catch CoreError.gameRunning {
            // `bma` or an assistant was faster. The game is there, which is what the person wants.
            watched.insert(ref)
            await refresh()
        } catch {
            reports[ref] = RunReport(name: entry.name, error: error, context: await context(of: ref))
        }
    }

    /// Ends everything in the game's bottle. Ask the person first.
    public func stop(_ id: Bottle.ID) async {
        stopping.insert(id)
        wasStopped.insert(id)
        defer { stopping.remove(id) }
        do {
            try await workspace.runner.stop(id)
        } catch {
            show(error, title: "It couldn't be stopped")
        }
        await refresh()
    }

    /// Runs another program in a game's bottle, such as a settings or mod tool.
    public func run(_ program: URL, with ref: GameRef) async {
        guard let entry = entry(ref) else { return }
        await finishSaving()
        do {
            let running = try await workspace.runner.launch(LaunchRequest(program: program.path), in: ref.bottle)
            await refresh()
            let started = Date.now, name = program.lastPathComponent
            Task {
                let status = await running.waitUntilEnded()
                let report = await Self.report(name: name, status: status, started: started, log: running.log, wasStopped: wasStopped.contains(ref.bottle))
                // Many tools close at once when they're done, so only mention real trouble.
                if report.isProblem && report.outcome != .endedEarly { notice = Notice(title: report.title, message: report.message) }
            }
        } catch {
            show(error, title: "\(program.lastPathComponent) couldn't be started for \(entry.name)")
        }
    }

    public func dismissReport(_ ref: GameRef) { reports[ref] = nil }

    /// Does what a report suggests.
    public func follow(_ suggestion: RunReport.Suggestion, for ref: GameRef) async {
        switch suggestion {
        case .playAgain: await play(ref)
        case .useMethod(let id):
            update(ref) { $0.graphicsMethod = .method(id) }
            await play(ref)
        case .useEngine(let id):
            if await changeEngine(ref.bottle, to: id) { await play(ref) }
        case .readLog: break
        }
    }

    private func follow(_ running: RunningProgram, _ ref: GameRef, name: String) {
        let started = Date.now
        watched.remove(ref)
        Task {
            let status = await running.waitUntilEnded()
            if status == .exited(0) && Date.now.timeIntervalSince(started) < 15 {
                // A launcher may have started the real game. Wine's server stays for a
                // few seconds either way.
                for _ in 0..<10 where workspace.bottles.activity(ref.bottle).isRunning { try? await Task.sleep(for: launcherCheck) }
                if workspace.bottles.activity(ref.bottle).isRunning {
                    watched.insert(ref)
                    return
                }
            }
            await explain(ref, name: name, status: status, started: started, log: running.log)
        }
    }

    /// Explains the end of games that this session of the app didn't start itself.
    private func noticeEndings() {
        for entry in games {
            let state = state(of: entry)
            if watched.contains(entry.id), state == .stopped {
                watched.remove(entry.id)
                guard let log = workspace.runner.logs(entry.bottle.id).first(where: { $0.belongs(to: entry.game.programName) }) else { continue }
                Task { await explain(entry.id, name: entry.name, status: nil, started: log.created, log: log) }
            }
        }
    }

    /// Call once at launch: games that are running already get their end explained too.
    public func adoptRunningGames() {
        for entry in games where state(of: entry) == .running { watched.insert(entry.id) }
    }

    private func explain(_ ref: GameRef, name: String, status: ExitStatus?, started: Date, log: LogFile) async {
        let report = await Self.report(name: name, status: status, started: started, log: log, wasStopped: wasStopped.contains(ref.bottle), context: await context(of: ref))
        reports[ref] = report.isProblem ? report : nil
        await refresh()
    }

    /// What a game runs with, to suggest something else.
    private func context(of ref: GameRef) async -> RunReport.Context {
        guard let entry = entry(ref) else { return .init() }
        let program = try? await Self.program(of: entry), engine = engine(for: entry.bottle)
        let method: GraphicsMethod.ID? = if case .method(let id) = entry.game.graphicsMethod { id } else { MethodAdvice(program: program ?? nil, engine: engine).recommended?.id }
        return .init(program: program ?? nil, engine: engine, method: method, engines: engines)
    }

    @concurrent
    private nonisolated static func report(name: String, status: ExitStatus?, started: Date, log: LogFile, wasStopped: Bool,
                                           context: RunReport.Context = .init()) async -> RunReport {
        let duration = Date.now.timeIntervalSince(started)
        // The last lines may still be on their way through a pipe.
        try? await Task.sleep(for: .milliseconds(200))
        return RunReport(name: name, status: status, duration: duration, log: log.text(), wasStopped: wasStopped, context: context)
    }

    @concurrent
    private nonisolated static func program(of entry: GameEntry) async throws -> WindowsProgram? { try entry.programURL.map(WindowsProgram.init(url:)) }

    // MARK: Engines

    /// What a change of engine is doing right now, by bottle.
    public private(set) var engineChanges: [Bottle.ID: BottleProgress] = [:]

    @discardableResult
    public func changeEngine(_ id: Bottle.ID, to engine: String) async -> Bool {
        guard engineChanges[id] == nil else { return false }
        await finishSaving()
        engineChanges[id] = .preparing
        defer { engineChanges[id] = nil }
        do {
            _ = try await workspace.runner.changeEngine(id, to: engine) { step in
                Task { @MainActor in if self.engineChanges[id] != nil { self.engineChanges[id] = step } }
            }
            await refresh()
            return true
        } catch {
            show(error, title: "The engine couldn't be changed")
            return false
        }
    }

    // MARK: Adding and removing

    public func startAdding(_ url: URL) {
        if let recipe = workspace.recipes.launcher(installedBy: url), ["exe", "msi"].contains(url.pathExtension.lowercased()) {
            return startInstallingLauncher(recipe, installer: url)
        }
        newGame = NewGameModel(url: url, workspace: workspace, engines: engines, bottles: joinableBottles)
        newGame?.scan()
    }

    /// Bottles that a game could join, by name.
    public var joinableBottles: [Bottle] { bottles.filter { $0.settings.installation == nil && $0.settings.launcher == nil } }

    public func add(_ new: NewGame, icon: NSImage?) { add(Addition(work: .copy(new), icon: icon)) }
    public func install(_ new: NewInstallation, icon: NSImage?) { add(Addition(work: .install(new), icon: icon)) }

    func add(_ addition: Addition) {
        additions.append(addition)
        selection = .addition(addition.id)
        run(addition)
    }

    public func retry(_ addition: Addition) { run(addition) }

    public func cancel(_ addition: Addition) {
        addition.task?.cancel()
        if addition.error != nil { forget(addition) }
    }

    private func forget(_ addition: Addition) {
        additions.removeAll { $0.id == addition.id }
        if selection == .addition(addition.id) { selection = .library }
    }

    private func run(_ addition: Addition) {
        addition.error = nil
        addition.isShortOfSpace = false
        addition.progress = .preparing
        let store = workspace.bottles, runner = workspace.runner
        addition.task = Task {
            do {
                let result: SidebarItem
                switch addition.work {
                case .copy(let new):
                    result = .game(try await store.addGame(new) { step in Task { @MainActor in addition.progress = step } })
                case .install(let new):
                    let running = try await runner.install(new) { step in Task { @MainActor in addition.progress = step } }
                    followInstaller(running)
                    result = new.launcher == nil ? .installation(running.bottle) : .launcher(running.bottle)
                case .bottle(let new):
                    _ = try await store.create(name: new.name, engine: new.engine, sandbox: new.sandbox) { step in Task { @MainActor in addition.progress = step } }
                    result = .bottles
                case .duplicate(let id, let name):
                    _ = try await store.duplicate(id, as: name) { step in Task { @MainActor in addition.progress = step } }
                    result = .bottles
                }
                await refresh()
                let wasSelected = selection == .addition(addition.id)
                forget(addition)
                if wasSelected { selection = result }
            } catch is CancellationError {
                forget(addition)
            } catch {
                addition.error = (error as? CoreError)?.description ?? error.localizedDescription
                if case .notEnoughSpace = error as? CoreError { addition.isShortOfSpace = true }
            }
        }
    }

    // MARK: Installing

    public func installation(_ id: Bottle.ID) -> Bottle? { installations.first { $0.id == id } }
    public func isInstalling(_ id: Bottle.ID) -> Bool { isBottleRunning(id) }
    public func isBottleRunning(_ id: Bottle.ID) -> Bool { monitor.activity(id).isRunning }

    private func followInstaller(_ running: RunningProgram) {
        let started = Date.now, id = running.bottle
        installerReports[id] = nil
        installed[id] = nil
        wasStopped.remove(id)
        Task {
            let status = await running.waitUntilEnded()
            let context = RunReport.Context(program: running.plan.program, engine: running.plan.engine, method: running.plan.method.id, engines: engines)
            let report = await Self.report(name: "The installer", status: status, started: started, log: running.log, wasStopped: wasStopped.contains(id), context: context)
            // One that ends quickly may have handed over to another program.
            if report.isProblem && report.outcome != .endedEarly { installerReports[id] = report }
        }
    }

    /// Looks for what the installer left, after it has ended.
    public func findInstalled(_ id: Bottle.ID) async {
        guard installation(id) != nil, !isInstalling(id) else { return }
        do {
            installed[id] = try await workspace.bottles.installedPrograms(in: id)
        } catch is CancellationError {
        } catch {
            // Cancelling stops the installer first and deletes its bottle right after,
            // so the search may find the bottle half gone.
            guard !cancelled.contains(id), (try? workspace.bottles.bottle(id)) != nil else { return }
            installed[id] = []
            show(error, title: "The bottle can't be searched")
        }
    }

    /// Runs a bottle's installer once more. More access lasts, for everything
    /// in the bottle, so ask the person first.
    public func repeatInstaller(_ id: Bottle.ID, sandbox: SandboxLevel? = nil) async {
        do {
            if let sandbox { _ = try await workspace.bottles.setSandbox(id, sandbox) }
            followInstaller(try await workspace.runner.launchInstaller(in: id))
        } catch {
            show(error, title: "The installer couldn't be started")
        }
        await refresh()
    }

    /// Puts an installed program in the library.
    public func finishInstallation(_ id: Bottle.ID, with program: InstalledProgram, name: String) async {
        do {
            let ref = try await workspace.bottles.finishInstallation(id, with: program, name: name.trimmingCharacters(in: .whitespacesAndNewlines))
            await refresh()
            installed[id] = nil
            installerReports[id] = nil
            selection = .game(ref)
        } catch {
            show(error, title: "The game couldn't be added")
        }
    }

    /// Stops the installer and deletes its bottle. Ask the person first.
    public func cancelInstallation(_ id: Bottle.ID) async {
        cancelled.insert(id)
        defer { cancelled.remove(id) }
        do {
            if isInstalling(id) { await stop(id) }
            try await workspace.bottles.delete(id)
            installed[id] = nil
            installerReports[id] = nil
        } catch {
            show(error, title: "The bottle couldn't be deleted")
        }
        await refresh()
    }

    /// Cancels additions and waits until what they left is cleaned up, before the app quits.
    public func cancelAdditions() async {
        for addition in additions { addition.task?.cancel() }
        for addition in additions { await addition.task?.value }
    }

    /// Takes the game off the list. Ask the person before deleting anything along with it.
    /// - Parameter deletingBottle: Only works for `GameFiles.hasOwnBottle`.
    public func remove(_ ref: GameRef, deletingFiles: Bool = false, deletingBottle: Bool = false) async {
        guard let entry = entry(ref), !refusesWhileMoving(ref.bottle) else { return }
        await finishSaving()
        do {
            try await workspace.bottles.removeGame(ref.game, in: ref.bottle, deletingFiles: deletingFiles, deletingBottle: deletingBottle)
            reports[ref] = nil
        } catch {
            show(error, title: "\(entry.name) couldn't be removed")
        }
        await refresh()
    }

    public func show(_ error: any Error, title: String) {
        notice = Notice(title: title, message: (error as? CoreError)?.description ?? error.localizedDescription)
    }
}

/// A game that is being copied into a bottle, or a bottle that is being made for an installer.
@MainActor @Observable
public final class Addition: Identifiable {
    public enum Work: Sendable {
        case copy(NewGame)
        case install(NewInstallation)
        case bottle(NewBottle)
        case duplicate(Bottle.ID, name: String)
    }

    public nonisolated let id = UUID()
    public nonisolated let work: Work
    public let icon: NSImage?
    public internal(set) var progress = BottleProgress.preparing
    public internal(set) var error: String?
    public internal(set) var isShortOfSpace = false
    @ObservationIgnored var task: Task<Void, Never>?

    public nonisolated var name: String {
        switch work {
        case .copy(let new): new.name
        case .install(let new): new.name
        case .bottle(let new): new.name
        case .duplicate(_, let name): name
        }
    }

    init(work: Work, icon: NSImage?) {
        self.work = work
        self.icon = icon
    }
}

/// What can be told from a game's files.
public struct GameDetails: Hashable, Sendable {
    public let program: WindowsProgram?
    /// Why the program can't be read.
    public let problem: String?
    /// Other programs in the game's folder that someone may want to run.
    public let others: [URL]
    /// The rest of the programs in the folder that could be the game, for changing which one Play starts.
    public let choices: [String]
    /// What the game's own settings file says, if we have a recipe for the game.
    public internal(set) var settings: GameSettingValues?
    /// Why that file can't be read.
    public internal(set) var settingsProblem: String?

    @concurrent
    static func load(_ entry: GameEntry) async -> GameDetails {
        guard let url = entry.programURL else { return GameDetails(program: nil, problem: nil, others: [], choices: []) }
        do {
            let program = try WindowsProgram(url: url)
            let found = entry.folderURL == nil ? [] : ((try? await GameScan.scan(entry.folderURL!))?.candidates ?? [])
            let useful = found.filter { $0.role != .support && $0.program.url.path != url.path }
            return GameDetails(program: program, problem: nil, others: useful.prefix(10).map(\.program.url),
                               choices: useful.filter { $0.role != .installer }.map { entry.folderPath + "\\" + $0.relativePath.replacing("/", with: "\\") })
        } catch {
            return GameDetails(program: nil, problem: (error as? CoreError)?.description ?? error.localizedDescription, others: [], choices: [])
        }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
