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
    /// For a new bottle. Without the sandbox, everything in it can reach the
    /// person's files and the internet, so let them decide.
    public var isSandboxed = true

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

    public func estimate(_ new: NewGame) -> CopyEstimate { CopyEstimate(from: new.source, size: new.size, to: directory) }

    /// Copies a game into a bottle and lists it there. The original isn't changed.
    ///
    /// Cancelling the task or a failure leaves nothing behind.
    @concurrent
    public func addGame(_ new: NewGame, progress: @Sendable (BottleProgress) -> Void = { _ in }) async throws -> GameRef {
        try Game.validateName(new.name)
        // Reads the header, so a file that has disappeared or changed is noticed early.
        _ = try WindowsProgram(url: new.program.isEmpty ? new.source : new.source.appending(path: new.program))
        let estimate = estimate(new)
        guard estimate.fits else { throw CoreError.notEnoughSpace(needed: estimate.needed, available: estimate.available) }

        let folderName = ProgramNames.folderName(for: new.name)
        if let id = new.bottle { return try await add(new, folderName: folderName, to: id, progress: progress) }

        let game = Self.game(new, folderName: folderName)
        let engine = try engines.engine(new.engine)
        var settings = BottleSettings(name: try freeBottleName(for: new.name), engine: engine.id, games: [game])
        settings.sandbox = new.isSandboxed
        let bottle = try await create(settings, engine: engine, progress: progress) { paths in
            // Nothing but Wine's own setup has run in here yet, so there are no links to fear.
            let games = paths.driveC.appending(path: Self.gamesFolder)
            try FileManager.default.createDirectory(at: games, withIntermediateDirectories: false)
            try copy(new, into: games.path, folderName: folderName, isClone: estimate.isClone, progress: progress)
        }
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
        let game = Self.game(new, folderName: name)
        do {
            try copy(new, into: games.path, folderName: name, isClone: false, progress: progress)
            progress(.finishing)
            try save(id) { $0.games.append(game) }
        } catch {
            try? games.removeTree(name)
            throw error
        }
        return GameRef(bottle: id, game: game.id)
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
