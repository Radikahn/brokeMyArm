import Foundation

public enum BottleProgress: Hashable, Sendable {
    case preparing
    /// Wine is filling in the Windows folders. This is the slow part.
    case installingWindows
    case copying
    case finishing

    public var message: String {
        switch self {
        case .preparing: "Preparing"
        case .installingWindows: "Setting up Windows"
        case .copying: "Copying"
        case .finishing: "Finishing"
        }
    }
}

/// Creates, finds, changes and deletes bottles.
///
/// Safe to use from several tasks and processes at once: changes take a lock.
public struct BottleStore: Sendable {
    public let directory: URL
    public let engines: EngineStore
    let runtime: WineRuntime

    private var sessions: SessionTracker { SessionTracker(servers: runtime.servers) }
    private static let creating = ".creating-"
    private static let deleting = ".deleting-"

    public init(directory: URL, engines: EngineStore, runtime: WineRuntime = WineRuntime()) {
        self.directory = directory
        self.engines = engines
        self.runtime = runtime
    }

    // MARK: Finding

    public struct Listing: Sendable {
        /// Sorted by name.
        public var bottles: [Bottle] = []
        public var damaged: [DamagedBottle] = []
    }

    public func list() throws -> Listing {
        guard let root = try existingRoot() else { return Listing() }
        var result = Listing()
        for name in try root.names() {
            guard let id = Bottle.ID(name), let info = root.info(name), info.st_mode & S_IFMT == S_IFDIR else { continue }
            do {
                result.bottles.append(try bottle(id))
            } catch let error as CoreError {
                result.damaged.append(DamagedBottle(id: id, paths: paths(id), error: error))
            }
        }
        result.bottles.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        result.damaged.sort { $0.id.description < $1.id.description }
        return result
    }

    public func bottle(_ id: Bottle.ID) throws -> Bottle {
        let paths = paths(id)
        guard let root = try existingRoot(), root.info(id.description) != nil else { throw CoreError.bottleNotFound(name: id.description) }
        _ = try root.open(id.description)
        guard let size = try? FileManager.default.attributesOfItem(atPath: paths.settings.path)[.size] as? Int else {
            throw CoreError.settingsDamaged(path: paths.settings.path, reason: "it's missing")
        }
        guard size < 1 << 20, let data = try? Data(contentsOf: paths.settings) else {
            throw CoreError.settingsDamaged(path: paths.settings.path, reason: "it can't be read")
        }
        return Bottle(id: id, paths: paths, settings: try BottleSettings.read(data, path: paths.settings.path))
    }

    /// Finds a bottle by its name, ignoring case, or by its ID.
    public func bottle(named name: String) throws -> Bottle {
        let listing = try list()
        if let match = listing.bottles.first(where: { Self.same($0.name, name) }) { return match }
        if let id = Bottle.ID(name) { return try bottle(id) }
        throw CoreError.bottleNotFound(name: name, damaged: listing.damaged.map(\.paths.settings.path))
    }

    public func paths(_ id: Bottle.ID) -> BottlePaths {
        // Real paths, because the sandbox and our link checks compare them.
        let root = (try? existingRoot())??.path ?? directory.path
        return BottlePaths(directory: URL(filePath: root, directoryHint: .isDirectory).appending(path: id.description, directoryHint: .isDirectory))
    }

    public func activity(_ id: Bottle.ID) -> BottleActivity { sessions.activity(paths(id)) }

    // MARK: Changing

    /// Creates a bottle and sets up Windows in it. Takes 10 seconds or more.
    /// Cancelling the task stops the work and removes what was created.
    @concurrent
    public func create(name: String, engine engineID: String? = nil, method: MethodChoice = .automatic,
                       progress: @Sendable (BottleProgress) -> Void = { _ in }) async throws -> Bottle {
        try BottleSettings.validateName(name)
        let engine = try engines.engine(engineID)
        progress(.preparing)
        return try await build(name: name, settings: BottleSettings(name: name, engine: engine.id, graphicsMethod: method)) { scratch in
            let data = try scratch.handle.open("data")
            for folder in ["prefix", "home", "tmp"] { try data.makeDirectory(folder) }
            progress(.installingWindows)
            try await installWindows(engine: engine, paths: scratch.paths)
            progress(.finishing)
            // Even with a private HOME, Wine makes links. Real folders can't be
            // pointed anywhere else later.
            try data.open("prefix").open("drive_c").open("users").forEachLink { folder, link, _ in
                try folder.removeFile(link)
                try folder.makeDirectory(link)
            }
        }
    }

    @concurrent
    public func rename(_ id: Bottle.ID, to name: String) async throws -> Bottle {
        try BottleSettings.validateName(name)
        let root = try root()
        let rootLock = try await root.lock()
        defer { rootLock.release() }
        try checkNameIsFree(name, except: id)
        return try await update(id) { $0.name = name }
    }

    /// Changes settings other than the name. Rereads the file first, so changes
    /// made by hand are kept, and a damaged file is reported instead of replaced.
    @concurrent
    public func updateSettings(_ id: Bottle.ID, _ change: @Sendable (inout BottleSettings) -> Void) async throws -> Bottle {
        try await update(id) { settings in
            let name = settings.name
            change(&settings)
            settings.name = name
        }
    }

    /// Turns the sandbox on or off for everything that runs in the bottle from now on.
    ///
    /// Turning it off trusts whatever ran there before, so ask the person first.
    /// It's the only way to run a normal program in a bottle that has used the sandbox.
    @concurrent
    public func setSandboxed(_ id: Bottle.ID, _ isSandboxed: Bool) async throws -> Bottle {
        let (_, lock) = try await lock(id)
        defer { lock.release() }
        if !isSandboxed {
            // Wine's server stays for a few seconds after the last program ends.
            _ = try await sessions.waitUntilStopped(paths(id), timeout: .seconds(6))
            try requireStopped(id, name: bottle(id).name, action: "turn off the sandbox for")
        }
        return try save(id) { $0.sandbox = isSandboxed }
    }

    /// Copies a bottle. On APFS the copy is instant and takes no space until
    /// something in it changes.
    @concurrent
    public func duplicate(_ id: Bottle.ID, as name: String, progress: @Sendable (BottleProgress) -> Void = { _ in }) async throws -> Bottle {
        try BottleSettings.validateName(name)
        progress(.preparing)
        let (_, lock) = try await lock(id)
        defer { lock.release() }
        let original = try bottle(id)
        try requireStopped(id, name: original.name, action: "duplicate")
        try original.paths.checkFolders()
        var settings = original.settings
        settings.name = name
        settings.created = .now
        return try await build(name: name, settings: settings) { scratch in
            progress(.copying)
            try scratch.handle.removeTree("data")
            let source = original.paths.data.path, destination = scratch.paths.data.path
            if clonefile(source, destination, UInt32(CLONE_NOFOLLOW)) != 0 {
                guard errno == ENOTSUP || errno == EXDEV else {
                    throw CoreError.fileProblem(action: "copy", path: source, reason: posixReason())
                }
                let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW | COPYFILE_EXCL)
                guard copyfile(source, destination, nil, flags) == 0 else {
                    throw CoreError.fileProblem(action: "copy", path: source, reason: posixReason())
                }
            }
            progress(.finishing)
            // Links into the original would make the two bottles share files.
            let old = original.paths.directory.path, new = scratch.finalPaths.directory.path
            try scratch.handle.open("data").open("prefix").open("drive_c").forEachLink { folder, link, target in
                guard target == old || target.hasPrefix(old + "/") else { return }
                try folder.removeFile(link)
                try folder.makeLink(link, to: new + target.dropFirst(old.count))
            }
        }
    }

    /// Deletes a bottle and everything in it. Works for damaged bottles too.
    ///
    /// It can't reach outside the bottles directory: an ID is always a UUID, the
    /// bottle has to be a real folder, and links inside are removed, not followed.
    @concurrent
    public func delete(_ id: Bottle.ID) async throws {
        let root = try root()
        let (_, lock) = try await lock(id)
        defer { lock.release() }
        try requireStopped(id, name: (try? bottle(id))?.name ?? id.description, action: "delete")
        // Renaming first means a half-finished delete never looks like a bottle.
        let doomed = Self.deleting + id.description
        try root.rename(id.description, to: doomed)
        try root.removeTree(doomed)
    }

    // MARK: Shared parts

    /// Locks an existing bottle, checking that it's a real folder that is still
    /// in place once the lock is ours.
    func lock(_ id: Bottle.ID) async throws -> (DirectoryHandle, DirectoryHandle.Lock) {
        guard let root = try existingRoot(), root.info(id.description) != nil else { throw CoreError.bottleNotFound(name: id.description) }
        let handle = try root.open(id.description)
        let lock = try await handle.lock()
        guard let now = root.info(id.description), now.st_ino == (try handle.info()).st_ino else {
            throw CoreError.bottleNotFound(name: id.description)
        }
        return (handle, lock)
    }

    private static func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: .caseInsensitive) == .orderedSame }

    private func existingRoot() throws -> DirectoryHandle? {
        guard let real = realpath(directory.path, nil) else {
            if errno == ENOENT { return nil }
            throw CoreError.fileProblem(action: "open", path: directory.path, reason: posixReason())
        }
        defer { free(real) }
        return try DirectoryHandle.open(String(cString: real))
    }

    private func root() throws -> DirectoryHandle {
        if let root = try existingRoot() { return root }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw CoreError.fileProblem(action: "create", path: directory.path, reason: error.localizedDescription)
        }
        guard let root = try existingRoot() else {
            throw CoreError.fileProblem(action: "open", path: directory.path, reason: "it disappeared")
        }
        return root
    }

    private func checkNameIsFree(_ name: String, except id: Bottle.ID? = nil) throws {
        if try list().bottles.contains(where: { $0.id != id && Self.same($0.name, name) }) { throw CoreError.bottleNameTaken(name: name) }
    }

    private func requireStopped(_ id: Bottle.ID, name: String, action: String) throws {
        if activity(id).isRunning { throw CoreError.bottleRunning(name: name, action: action) }
    }

    private func update(_ id: Bottle.ID, _ change: (inout BottleSettings) -> Void) async throws -> Bottle {
        let (_, lock) = try await lock(id)
        defer { lock.release() }
        return try save(id, change)
    }

    /// Rereads the settings, changes them and writes them. The caller holds the bottle's lock.
    @discardableResult
    func save(_ id: Bottle.ID, _ change: (inout BottleSettings) -> Void) throws -> Bottle {
        let current = try bottle(id)
        var settings = current.settings
        change(&settings)
        try settings.validate()
        try write(settings, to: current.paths)
        return Bottle(id: id, paths: current.paths, settings: settings)
    }

    private func write(_ settings: BottleSettings, to paths: BottlePaths) throws {
        do {
            try settings.encoded().write(to: paths.settings, options: .atomic)
        } catch {
            throw CoreError.fileProblem(action: "write", path: paths.settings.path, reason: error.localizedDescription)
        }
    }

    private struct Scratch {
        let handle: DirectoryHandle
        let paths: BottlePaths
        let finalPaths: BottlePaths
    }

    /// Fills a hidden folder and turns it into a bottle only once it's complete.
    private func build(name: String, settings: BottleSettings, _ fill: (Scratch) async throws -> Void) async throws -> Bottle {
        let root = try root()
        try checkNameIsFree(name)
        let id = Bottle.ID()
        let scratchName = Self.creating + id.description
        // Under the root's lock, a hidden folder that isn't locked has lost its owner.
        let setupLock = try await root.lock()
        let leftovers = abandonedFolders(root)
        do {
            try root.makeDirectory(scratchName)
            let handle = try root.open(scratchName)
            let lock = try await handle.lock()
            defer { lock.release() }
            setupLock.release()
            await remove(leftovers, from: root)
            for folder in ["data", "logs"] { try handle.makeDirectory(folder) }
            let scratch = Scratch(handle: handle, paths: BottlePaths(directory: URL(filePath: handle.path, directoryHint: .isDirectory)), finalPaths: paths(id))
            try await fill(scratch)
            try Task.checkCancellation()
            try write(settings, to: scratch.paths)

            let rootLock = try await root.lock()
            defer { rootLock.release() }
            try checkNameIsFree(name)
            try root.rename(scratchName, to: id.description)
        } catch {
            try? root.removeTree(scratchName)
            throw error
        }
        return try bottle(id)
    }

    private struct Leftover {
        let name: String
        let handle: DirectoryHandle
        let lock: DirectoryHandle.Lock
    }

    /// What killed commands left behind, locked so that nobody else removes it too.
    private func abandonedFolders(_ root: DirectoryHandle) -> [Leftover] {
        ((try? root.names()) ?? []).compactMap { name in
            guard name.hasPrefix(Self.creating) || name.hasPrefix(Self.deleting),
                let handle = try? root.open(name), let lock = handle.tryLock()
            else { return nil }
            return Leftover(name: name, handle: handle, lock: lock)
        }
    }

    private func remove(_ leftovers: [Leftover], from root: DirectoryHandle) async {
        for leftover in leftovers {
            defer { leftover.lock.release() }
            let paths = BottlePaths(directory: URL(filePath: leftover.handle.path, directoryHint: .isDirectory))
            // Wine outlives a killed command. Don't follow a link to another prefix here.
            if (try? leftover.handle.open("data").open("prefix")) != nil, sessions.activity(paths).isRunning {
                // Any engine will do, because the server is found by the prefix alone.
                guard let engine = engines.all().first else { continue }
                await WineSupport.killServer(engine: engine, paths: paths, runtime: runtime)
                guard (try? await sessions.waitUntilStopped(paths, timeout: .seconds(5))) == true else { continue }
            }
            try? root.removeTree(leftover.name)
        }
    }

    private func installWindows(engine: Engine, paths: BottlePaths) async throws {
        let log = paths.logs.appending(path: "0000 setup.log")
        var environment = WineSupport.environment(paths: paths)
        var overrides = WineSupport.overrides(engine: engine)
        // The window that asks to install Mono or Gecko lives here. It would hold up
        // setup until someone answers, so make sure that it can't open.
        overrides["appwiz.cpl"] = .disabled
        environment["WINEDLLOVERRIDES"] = WineSupport.overrideString(overrides)
        // Also log each program that setup starts, which shows where it got stuck.
        environment["WINEDEBUG"] = BottleSettings.defaultWineDebug + ",+process"
        func run(_ tool: URL, _ arguments: [String], timeout: Duration) async throws -> ExitStatus {
            let spec = ProcessSpec(executable: tool, arguments: arguments, environment: environment, workingDirectory: paths.data, log: log)
            return try await WineSupport.wait(for: WineSupport.launch(spec, engine: engine, runtime: runtime), timeout: timeout)
        }
        do {
            let status = try await run(engine.wine, ["wineboot", "--init"], timeout: .seconds(300))
            guard status == .exited(0) else {
                throw CoreError.bottleSetupFailed(reason: "Windows setup ended with an error", logTail: LogStore.tail(log))
            }
            // The server outlives wineboot by a few seconds and saves the registry
            // as it ends. It also mustn't be around when a sandboxed program starts.
            _ = try await run(engine.wineServer, ["-w"], timeout: .seconds(60))
            guard try await sessions.waitUntilStopped(paths, timeout: .seconds(10)) else {
                throw CoreError.bottleSetupFailed(reason: "Windows setup didn't finish", logTail: LogStore.tail(log))
            }
            guard FileManager.default.fileExists(atPath: paths.prefix.appending(path: "system.reg").path) else {
                throw CoreError.bottleSetupFailed(reason: "Windows setup didn't create the registry", logTail: LogStore.tail(log))
            }
        } catch {
            await WineSupport.killServer(engine: engine, paths: paths, runtime: runtime)
            _ = try? await sessions.waitUntilStopped(paths, timeout: .seconds(5))
            if error is WineSupport.TimedOut {
                throw CoreError.bottleSetupFailed(reason: "Windows setup took too long", logTail: LogStore.tail(log))
            }
            throw error
        }
    }
}
