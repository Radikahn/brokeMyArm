import Foundation

/// Points to a game in a bottle.
public struct GameRef: Hashable, Sendable, Codable {
    public let bottle: Bottle.ID
    public let game: Game.ID
    public init(bottle: Bottle.ID, game: Game.ID) {
        self.bottle = bottle
        self.game = game
    }
}

/// A game to copy into a bottle.
public struct NewGame: Sendable {
    public var name: String
    /// The folder that holds the whole game, or a single program.
    public var source: URL
    /// Where the program is in that folder, with slashes. Empty for a single program.
    public var program: String
    /// From `GameScan`, for the progress and the space check.
    public var size: Int64
    public var method = MethodChoice.automatic
    public var desktop: DesktopSize? = .standard
    public var arguments: [String] = []
    /// For a new bottle. Nil for the default engine.
    public var engine: String?
    /// Nil makes a new bottle.
    public var bottle: Bottle.ID?
    /// For a new bottle. See `SandboxLevel.reach` for what each means, and let the
    /// person decide about more than the default.
    public var sandbox = SandboxLevel.on
    /// Where the files go. `.inPlace` needs the game's whole folder, not one program.
    public var destination = GameDestination.bottle

    public init(name: String, source: URL, program: String, size: Int64) {
        self.name = name
        self.source = source
        self.program = program
        self.size = size
    }

    public init(_ scan: GameScan, program: GameScan.Candidate? = nil) {
        self.init(name: scan.suggestedName, source: scan.source,
                  program: scan.onlyFile == nil ? (program ?? scan.best).relativePath : "", size: scan.size)
    }
}

extension BottleStore {
    static let gamesFolder = "Games"

    public func game(_ id: Game.ID, in bottleID: Bottle.ID) throws -> Game {
        let bottle = try bottle(bottleID)
        guard let game = bottle.settings.games.first(where: { $0.id == id }) else { throw CoreError.gameNotFound(bottle: bottle.name) }
        return game
    }

    @concurrent
    @discardableResult
    public func updateGame(_ id: Game.ID, in bottleID: Bottle.ID, _ change: @Sendable (inout Game) -> Void) async throws -> Game {
        let (_, lock) = try await lock(bottleID)
        defer { lock.release() }
        // Check first, because the change below can't throw.
        _ = try game(id, in: bottleID)
        let bottle = try save(bottleID) { settings in
            for index in settings.games.indices where settings.games[index].id == id { change(&settings.games[index]) }
        }
        return bottle.settings.games.first { $0.id == id }!
    }

    /// Takes a game off the list. Its files stay in the bottle.
    @concurrent
    public func forgetGame(_ id: Game.ID, in bottleID: Bottle.ID) async throws {
        _ = try await updateSettings(bottleID) { $0.games.removeAll { $0.id == id } }
    }

    public func estimate(_ new: NewGame) -> CopyEstimate {
        switch new.destination {
        case .bottle: CopyEstimate(from: new.source, size: new.size, to: directory)
        case .copy(let folder): estimate(new, copiedTo: folder)
        // Nothing is copied, but the bottle needs room.
        case .inPlace: CopyEstimate(isClone: true, size: new.size, available: CopyEstimate(from: directory, size: 0, to: directory).available)
        }
    }

    private func estimate(_ new: NewGame, copiedTo folder: URL) -> CopyEstimate {
        let copy = CopyEstimate(from: new.source, size: new.size, to: folder)
        var existing = directory.standardizedFileURL
        while !FileManager.default.fileExists(atPath: existing.path) && existing.pathComponents.count > 1 { existing.deleteLastPathComponent() }
        var target = stat(), bottles = stat()
        guard stat(folder.path, &target) == 0, stat(existing.path, &bottles) == 0, target.st_dev != bottles.st_dev else { return copy }
        // Windows still needs room where the bottles are. Say so if that's what's missing.
        let room = CopyEstimate(isClone: true, size: new.size, available: CopyEstimate(from: directory, size: 0, to: directory).available)
        return room.fits ? copy.onAnotherDisk() : room
    }

    /// Copies a game into a bottle and lists it there. The original isn't changed.
    ///
    /// Cancelling the task or a failure leaves nothing behind.
    @concurrent
    public func addGame(_ new: NewGame, progress: @Sendable (BottleProgress) -> Void = { _ in }) async throws -> GameRef {
        try Game.validateName(new.name)
        // The launcher looks after what's in its bottle, and removing one goes with the other.
        if let id = new.bottle, case let bottle = try bottle(id), bottle.settings.launcher != nil {
            throw CoreError.invalidSetting(reason: "\"\(bottle.name)\" belongs to a game launcher. Add the game to another bottle")
        }
        // Reads the header, so a file that has disappeared or changed is noticed early.
        _ = try WindowsProgram(url: new.program.isEmpty ? new.source : new.source.appending(path: new.program))
        let estimate = estimate(new)
        guard estimate.fits else { throw CoreError.notEnoughSpace(needed: estimate.needed, available: estimate.available) }

        let folderName = ProgramNames.folderName(for: new.name)
        if new.destination != .bottle { return try await addOnDrive(new, folderName: folderName, isClone: estimate.isClone, progress: progress) }
        if let id = new.bottle { return try await add(new, folderName: folderName, to: id, progress: progress) }

        var game = Self.game(new, folderName: folderName)
        let engine = try engines.engine(new.engine)
        var settings = BottleSettings(name: try freeBottleName(for: new.name), engine: engine.id, games: [game])
        settings.sandboxLevel = new.sandbox
        var made: UInt64?
        let bottle = try await create(settings, engine: engine, progress: progress) { paths in
            // Nothing but Wine's own setup has run in here yet, so there are no links to fear.
            let games = paths.driveC.appending(path: Self.gamesFolder)
            try FileManager.default.createDirectory(at: games, withIntermediateDirectories: false)
            try copy(new, into: games.path, folderName: folderName, isClone: estimate.isClone, progress: progress)
            game.madeFolder = Self.fileNumber(games.path + "/" + folderName)
            made = game.madeFolder
        }
        // The bottle was saved before the folder's number was known.
        if let made { try await updateGame(game.id, in: bottle.id) { $0.madeFolder = made } }
        return GameRef(bottle: bottle.id, game: game.id)
    }

    private func add(_ new: NewGame, folderName: String, to id: Bottle.ID, progress: @Sendable (BottleProgress) -> Void) async throws -> GameRef {
        progress(.preparing)
        let (handle, lock) = try await lock(id)
        defer { lock.release() }
        // A running program could swap a folder for a link while we copy.
        _ = try await sessions.waitUntilStopped(paths(id), timeout: .seconds(6))
        try requireStopped(id, name: bottle(id).name, action: "add a game to")
        let driveC = try handle.open("data").open("prefix").open("drive_c")
        if driveC.info(Self.gamesFolder) == nil { try driveC.makeDirectory(Self.gamesFolder) }
        let games = try driveC.open(Self.gamesFolder)
        var name = folderName, number = 2
        while games.info(name) != nil {
            name = "\(folderName) \(number)"
            number += 1
        }
        var game = Self.game(new, folderName: name)
        do {
            try copy(new, into: games.path, folderName: name, isClone: false, progress: progress)
            game.madeFolder = Self.fileNumber(games.path + "/" + name)
            progress(.finishing)
            try save(id) { $0.games.append(game) }
        } catch {
            try? games.removeTree(name)
            throw error
        }
        return GameRef(bottle: id, game: game.id)
    }

    static func fileNumber(_ path: String) -> UInt64? {
        var info = stat()
        return lstat(path, &info) == 0 ? UInt64(info.st_ino) : nil
    }

    /// Adds a game that lives on one of the bottle's drives, making the drive if needed.
    private func addOnDrive(_ new: NewGame, folderName: String, isClone: Bool, progress: @Sendable (BottleProgress) -> Void) async throws -> GameRef {
        progress(.preparing)
        let inPlace = new.destination == .inPlace
        if inPlace && new.program.isEmpty {
            throw CoreError.invalidSetting(reason: "this program is in a folder with other files, so it can't be played where it is. Copy it to a folder of its own")
        }
        let target: URL
        if case .copy(let folder) = new.destination { target = folder } else { target = new.source }
        let path = try FolderRules.realFolder(target)

        var lock: DirectoryHandle.Lock?
        defer { lock?.release() }
        var settings: BottleSettings
        if let id = new.bottle {
            lock = try await self.lock(id).1
            _ = try await sessions.waitUntilStopped(paths(id), timeout: .seconds(6))
            let existing = try bottle(id)
            try requireStopped(id, name: existing.name, action: "add a game to")
            settings = existing.settings
        } else {
            settings = BottleSettings(name: try freeBottleName(for: new.name), engine: try engines.engine(new.engine).id)
            settings.sandboxLevel = new.sandbox
        }
        let (folders, drive) = try drive(for: path, in: settings, except: new.bottle)

        // Copy first, so that a failure leaves no bottle behind.
        var made: URL?
        var name = folderName
        do {
            if !inPlace {
                // Under a name of our own first. Only what this call created is ever deleted,
                // even when two games of the same name are added at once.
                let parent = try DirectoryHandle.open(path), temporary = ".bma-\(UUID().uuidString)"
                made = URL(filePath: path).appending(path: temporary)
                try copy(new, into: path, folderName: temporary, isClone: isClone, progress: progress)
                name = try parent.claim(temporary, as: folderName)
                made = URL(filePath: path).appending(path: name)
            }
            let folderURL = made ?? URL(filePath: path)
            let windows = drive.windowsPath(of: folderURL.path)
            let program = new.program.isEmpty ? new.source.lastPathComponent : new.program.replacing("/", with: "\\")
            var game = Game(name: new.name, program: windows + (windows.hasSuffix("\\") ? "" : "\\") + program,
                            folder: windows.hasSuffix("\\") ? nil : windows, arguments: new.arguments, graphicsMethod: new.method, desktop: new.desktop)
            if made != nil { game.madeFolder = Self.fileNumber(folderURL.path) }
            progress(.finishing)
            settings.folders = folders
            let ref: GameRef
            if let id = new.bottle {
                try save(id) {
                    $0.folders = folders
                    $0.games.append(game)
                }
                ref = GameRef(bottle: id, game: game.id)
            } else {
                settings.games = [game]
                let bottle = try await create(settings, engine: try engines.engine(new.engine), progress: progress)
                ref = GameRef(bottle: bottle.id, game: game.id)
            }
            return ref
        } catch {
            // Only what we copied.
            if let made, let parent = try? DirectoryHandle.open(path) { try? parent.removeTree(made.lastPathComponent) }
            throw error
        }
    }

    private static func game(_ new: NewGame, folderName: String) -> Game {
        let folder = "C:\\\(gamesFolder)\\\(folderName)"
        let program = new.program.isEmpty ? new.source.lastPathComponent : new.program.replacing("/", with: "\\")
        return Game(name: new.name, program: folder + "\\" + program, folder: folder, arguments: new.arguments, graphicsMethod: new.method, desktop: new.desktop)
    }

    private func copy(_ new: NewGame, into parent: String, folderName: String, isClone: Bool, progress: @Sendable (BottleProgress) -> Void) throws {
        try Task.checkCancellation()
        progress(.copying(isClone ? nil : CopyProgress(copied: 0, total: new.size)))
        let folder = parent + "/" + folderName
        // Also after a failure, so that what was copied can be deleted.
        defer { FileCopy.makeWritable(folder) }
        var destination = folder
        if new.program.isEmpty {
            guard mkdir(folder, 0o700) == 0 else { throw CoreError.fileProblem(action: "create", path: folder, reason: posixReason()) }
            destination += "/" + new.source.lastPathComponent
        }
        try FileCopy.copy(new.source.path, to: destination, total: new.size) { progress(.copying($0)) }
    }

    /// A bottle name that isn't taken, made from the game's.
    func freeBottleName(for name: String) throws -> String {
        var base = String(name.trimmingCharacters(in: .whitespacesAndNewlines).drop { $0 == "-" || $0 == " " }.prefix(90)).trimmingCharacters(in: .whitespaces)
        if (try? BottleSettings.validateName(base)) == nil { base = "Game" }
        var candidate = base, number = 2
        while true {
            do {
                try checkNameIsFree(candidate)
                return candidate
            } catch CoreError.bottleNameTaken {
                candidate = "\(base) \(number)"
                number += 1
            }
        }
    }
}

extension DirectoryHandle {
    /// Renames a folder to a name, or to "name 2" and so on if that's taken.
    /// - Returns: The name it got.
    func claim(_ folder: String, as wanted: String) throws -> String {
        var name = wanted, number = 2
        // Making a folder fails if the name is taken, in one step. Renaming then replaces
        // our empty one, on every kind of disk.
        while mkdirat(fd, name, 0o700) != 0 {
            guard errno == EEXIST else { throw CoreError.fileProblem(action: "create", path: name, reason: posixReason()) }
            name = "\(wanted) \(number)"
            number += 1
        }
        guard renameat(fd, folder, fd, name) == 0 else {
            let reason = posixReason()
            unlinkat(fd, name, AT_REMOVEDIR)
            throw CoreError.fileProblem(action: "rename", path: name, reason: reason)
        }
        return name
    }
}
