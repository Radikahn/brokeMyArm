import Foundation

/// The launcher that a bottle belongs to, in the bottle's settings.
public struct BottleLauncher: Codable, Hashable, Sendable {
    /// `LauncherRecipe.id`.
    public var recipe: String
    /// `LauncherRecipe.setupVersion` of what has been set up in the bottle. When the
    /// recipe changes, it's set up again before the next start.
    var setUp: String?
    /// How its built-in browser draws. Nil means that nobody chose.
    var browserChoice: LauncherBrowser?
    public var browser: LauncherBrowser { browserChoice ?? .oneProcess }

    /// The games that get a window of their own. See `ProgramRunner.setGameWindow`.
    public internal(set) var gameWindows: [LauncherGame.ID: GameWindow]?
    /// The programs that are set up for that in the registry, and a hash of it.
    var windowPrograms: [String]?
    var windowsSetUp: String?

    private enum CodingKeys: String, CodingKey {
        case recipe, setUp, browserChoice = "browser", gameWindows, windowPrograms, windowsSetUp
    }

    public init(recipe: String) { self.recipe = recipe }
}

/// How a launcher's built-in browser draws its pages. Both ways are meant to keep them
/// from staying black, and only trying the launcher tells which one works better.
public enum LauncherBrowser: String, Codable, CaseIterable, Sendable {
    /// With the recipe's switches, which keep the drawing in the browser's own process.
    case oneProcess = "one-process"
    /// Without those switches: the browser draws from a process of its own, as on Windows.
    /// Needs an engine that can show that.
    case separateProcess = "separate-process"
}

extension RecipeStore {
    public func launcher(_ id: String) -> LauncherRecipe? { launchers.first { $0.id == id } }

    /// The launcher that a downloaded file installs, going by the file's name.
    public func launcher(installedBy file: URL) -> LauncherRecipe? { launchers.first { $0.installer.matches(file) } }
}

extension BottleStore {
    /// The launcher's program as a Windows path. Nil until it's installed.
    public func launcherProgram(_ recipe: LauncherRecipe, in id: Bottle.ID) -> String? {
        guard let bottle = try? bottle(id) else { return nil }
        return recipe.programs.first { (try? LaunchPlan.locate($0, paths: bottle.paths, folders: bottle.settings.folders)) != nil }
    }

    /// The games in a launcher, from its own files. Reading them starts nothing.
    @concurrent
    public func launcherLibrary(_ recipe: LauncherRecipe, in id: Bottle.ID) async throws -> LauncherLibrary {
        let bottle = try bottle(id)
        try bottle.paths.checkFolders()
        return try LauncherLibraryReader(library: recipe.library, driveC: bottle.paths.driveC, folders: bottle.settings.folders).read()
    }
}

extension BottleStore {
    /// Chooses how the launcher's built-in browser draws. It counts from the next time
    /// the launcher is opened after it has ended.
    @concurrent
    @discardableResult
    public func setLauncherBrowser(_ browser: LauncherBrowser, in id: Bottle.ID) async throws -> Bottle {
        let bottle = try bottle(id)
        guard bottle.settings.launcher != nil else { throw CoreError.invalidSetting(reason: "\"\(bottle.name)\" has no game launcher") }
        if browser == .separateProcess, try !engines.engine(bottle.settings.engine).showsOtherProcesses {
            throw CoreError.invalidSetting(reason: "this bottle's engine can't show what a browser draws from a separate process. Change to an engine whose engine.json lists cross-process-windows")
        }
        return try await updateSettings(id) { $0.launcher?.browserChoice = browser }
    }
}

extension ProgramRunner {
    /// The recipe of the launcher in a bottle. Nil if it has none.
    public func launcher(in id: Bottle.ID) throws -> LauncherRecipe? {
        guard let launcher = try store.bottle(id).settings.launcher else { return nil }
        guard let recipe = recipes.launcher(launcher.recipe) else {
            throw CoreError.invalidSetting(reason: "there is no recipe for the launcher \"\(launcher.recipe)\"")
        }
        return recipe
    }

    /// Opens a launcher. One that already runs shows its window.
    @concurrent
    public func openLauncher(in id: Bottle.ID) async throws -> RunningProgram {
        try await startLauncher(in: id) { $0.arguments }
    }

    /// Has a launcher start one of its games, and starts the launcher first if it
    /// has to. The program that this returns is the launcher's: it ends at once when
    /// it only passes the game on to the launcher that runs.
    @concurrent
    public func play(_ game: LauncherGame.ID, withLauncherIn id: Bottle.ID, recordsSpeed: Bool = false) async throws -> RunningProgram {
        var folder = ""
        if let recipe = try launcher(in: id), recipe.playsWithFolder {
            guard let found = try await store.launcherLibrary(recipe, in: id).games.first(where: { $0.id == game }) else {
                throw CoreError.invalidSetting(reason: "\(recipe.name) has no game \"\(game.prefix(100))\"")
            }
            folder = found.folder
        }
        return try await startLauncher(in: id, recordsSpeed: recordsSpeed) { try $0.arguments(toPlay: game, in: folder) }
    }

    /// Asks a launcher to end, the way its own menu does. It may take a while.
    /// - Returns: False if there is no known way to ask this launcher.
    @concurrent
    public func quitLauncher(in id: Bottle.ID) async throws -> Bool {
        guard try launcher(in: id)?.quitArguments != nil else { return false }
        // Asking one that doesn't run would start it.
        guard store.activity(id).isRunning else { return true }
        _ = try await startLauncher(in: id) { $0.quitArguments ?? [] }
        return true
    }

    private func startLauncher(in id: Bottle.ID, recordsSpeed: Bool = false, _ arguments: (LauncherRecipe) throws -> [String]) async throws -> RunningProgram {
        let bottle = try store.bottle(id)
        guard let recipe = try launcher(in: id) else { throw CoreError.invalidSetting(reason: "\"\(bottle.name)\" has no game launcher") }
        guard let program = store.launcherProgram(recipe, in: id) else { throw CoreError.fileNotFound(path: recipe.programs[0]) }
        let list = try arguments(recipe)
        try await setUpLauncher(in: id)
        // A list of games that can't be read mustn't keep the launcher from opening. It may repair the list itself.
        try? await setUpGameWindows(in: id)
        if bottle.settings.installation != nil { _ = try await store.updateSettings(id) { $0.installation = nil } }
        // The games it starts inherit its graphics method. DXMT suits all of them:
        // DirectX 9 and older go through Wine while it's on.
        let engine = try store.engines.engine(bottle.settings.engine)
        let method: MethodChoice? = bottle.settings.graphicsMethod == .automatic && engine.methods.contains(.dxmt) ? .method(.dxmt) : nil
        return try await launch(LaunchRequest(program: program, arguments: list, method: method, forceMethod: true, recordsSpeed: recordsSpeed), in: id)
    }

    private func browser(in bottle: Bottle) throws -> LauncherBrowser {
        // After a change to an engine that can't do it, the switches are still the best there is.
        let isSeparate = try bottle.settings.launcher?.browser == .separateProcess && store.engines.engine(bottle.settings.engine).showsOtherProcesses
        return isSeparate ? .separateProcess : .oneProcess
    }

    /// Wine adds the recipe's switches only to a browser that a Windows program starts.
    /// Some launchers are the browser themselves, so add them to those we start.
    func withBrowserSwitches(_ request: LaunchRequest, in bottle: Bottle) throws -> LaunchRequest {
        let name = request.program.split { "\\/".contains($0) }.last.map(String.init) ?? ""
        guard let recipe = try launcher(in: bottle.id),
              let switches = try recipe.switches(browser(in: bottle)).first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame })?.value else { return request }
        func option(_ argument: String) -> Substring { argument.prefix { $0 != "=" } }
        let given = Set(request.arguments.map(option))
        var request = request
        request.arguments += ArgumentText.split(switches).filter { !given.contains(option($0)) }
        return request
    }

    /// Gives a bottle what its launcher's recipe asks for, unless it has that already.
    func setUpLauncher(in id: Bottle.ID) async throws {
        guard let recipe = try launcher(in: id) else { return }
        let (handle, lock) = try await store.lock(id)
        defer { lock.release() }
        let bottle = try store.bottle(id)
        let browser = try browser(in: bottle), version = recipe.setupVersion(browser)
        guard bottle.settings.launcher?.setUp != version else { return }
        try bottle.paths.checkFolders()
        if let registry = recipe.registryFile(browser) {
            let name = "BrokeMyArm launcher.reg", folder = try handle.open("data").open("tmp")
            try folder.replaceFile(name, with: registry)
            defer { try? folder.removeFile(name) }
            if bottle.settings.sandbox && sandboxTool == nil { throw CoreError.sandboxToolMissing }
            try await WindowsSetup(engine: store.engines.engine(bottle.settings.engine), paths: bottle.paths, runtime: store.runtime,
                                   sandboxTool: bottle.settings.sandbox ? sandboxTool : nil, sandbox: bottle.settings.sandboxLevel, ports: bottle.settings.ports,
                                   usesFastSync: bottle.settings.usesFastSync)
                .importRegistry(bottle.paths.temporary.appending(path: name))
        }
        try store.save(id) {
            $0.launcher?.setUp = version
            $0.environment.merge(recipe.environment) { $1 }
            $0.dllOverrides.merge(recipe.dllOverrides) { $1 }
        }
    }
}
