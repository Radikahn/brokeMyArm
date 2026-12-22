import Foundation

/// The launcher that a bottle belongs to, in the bottle's settings.
public struct BottleLauncher: Codable, Hashable, Sendable {
    /// `LauncherRecipe.id`.
    public var recipe: String
    /// `LauncherRecipe.setupVersion` of what has been set up in the bottle. When the
    /// recipe changes, it's set up again before the next start.
    var setUp: String?

    public init(recipe: String) { self.recipe = recipe }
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
    public func play(_ game: LauncherGame.ID, withLauncherIn id: Bottle.ID) async throws -> RunningProgram {
        try await startLauncher(in: id) { try $0.arguments(toPlay: game) }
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

    private func startLauncher(in id: Bottle.ID, _ arguments: (LauncherRecipe) throws -> [String]) async throws -> RunningProgram {
        let bottle = try store.bottle(id)
        guard let recipe = try launcher(in: id) else { throw CoreError.invalidSetting(reason: "\"\(bottle.name)\" has no game launcher") }
        guard let program = store.launcherProgram(recipe, in: id) else { throw CoreError.fileNotFound(path: recipe.programs[0]) }
        let list = try arguments(recipe)
        try await setUpLauncher(in: id)
        if bottle.settings.installation != nil { _ = try await store.updateSettings(id) { $0.installation = nil } }
        // The games it starts inherit its graphics method. DXMT suits all of them:
        // DirectX 9 and older go through Wine while it's on.
        let engine = try store.engines.engine(bottle.settings.engine)
        let method: MethodChoice? = bottle.settings.graphicsMethod == .automatic && engine.methods.contains(.dxmt) ? .method(.dxmt) : nil
        return try await launch(LaunchRequest(program: program, arguments: list, method: method, forceMethod: true), in: id)
    }

    /// Gives a bottle what its launcher's recipe asks for, unless it has that already.
    func setUpLauncher(in id: Bottle.ID) async throws {
        guard let recipe = try launcher(in: id) else { return }
        let (handle, lock) = try await store.lock(id)
        defer { lock.release() }
        let bottle = try store.bottle(id), version = recipe.setupVersion
        guard bottle.settings.launcher?.setUp != version else { return }
        try bottle.paths.checkFolders()
        if let registry = recipe.registryFile {
            let name = "BrokeMyArm launcher.reg", folder = try handle.open("data").open("tmp")
            try folder.replaceFile(name, with: registry)
            defer { try? folder.removeFile(name) }
            if bottle.settings.sandbox && sandboxTool == nil { throw CoreError.sandboxToolMissing }
            try await WindowsSetup(engine: store.engines.engine(bottle.settings.engine), paths: bottle.paths, runtime: store.runtime,
                                   sandboxTool: bottle.settings.sandbox ? sandboxTool : nil)
                .importRegistry(bottle.paths.temporary.appending(path: name))
        }
        try store.save(id) {
            $0.launcher?.setUp = version
            $0.environment.merge(recipe.environment) { $1 }
            $0.dllOverrides.merge(recipe.dllOverrides) { $1 }
        }
    }
}
