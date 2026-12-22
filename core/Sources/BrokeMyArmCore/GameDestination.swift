import Foundation

/// Where a game's files go when it's added.
public enum GameDestination: Hashable, Sendable {
    /// Copied into the bottle.
    case bottle
    /// Copied into a folder on the Mac, which becomes a drive of the bottle.
    case copy(to: URL)
    /// Played from its own folder, which becomes a drive of the bottle. Nothing is copied.
    case inPlace
}

/// What removing a game could do with its files.
public struct GameFiles: Hashable, Sendable {
    /// Its folder on the Mac. Nil if the game doesn't say, or its drive isn't there.
    public let folder: URL?
    /// True only for a folder that BrokeMyArm made and that nothing else uses.
    public let canDelete: Bool
    /// Whether the bottle is only there for this game, so that it can go with it. False
    /// if it has a launcher, another program, or the files of a game that isn't listed.
    public let hasOwnBottle: Bool
}

extension BottleStore {
    /// The bottle's drive that holds a folder, or a new one for it.
    /// - Parameter preferring: A letter to use if it's free.
    /// - Returns: The folders with the drive in them, and the drive.
    func drive(for path: String, in settings: BottleSettings, except id: Bottle.ID?, preferring letter: String? = nil) throws -> (folders: [BottleFolder], drive: BottleFolder) {
        if let drive = settings.folders.first(where: { FolderRules.contains($0.path, path) }) { return (settings.folders, drive) }
        try folderRules.check(path)
        if let other = settings.folders.first(where: { FolderRules.overlap($0.path, path) }) {
            throw CoreError.folderNotAllowed(path: path, reason: "it overlaps with \(other.path), which is drive \(other.letter): of \"\(settings.name)\"")
        }
        try checkSharing([path], sandbox: settings.sandboxLevel, except: id)
        let taken = Set(settings.folders.map(\.letter))
        guard let letter = ([letter].compactMap { $0 } + BottleFolder.letters).first(where: { !taken.contains($0) }) else {
            throw CoreError.invalidSetting(reason: "every drive letter of \"\(settings.name)\" is taken")
        }
        let drive = BottleFolder(letter: letter, path: path, isAutomatic: true)
        return (settings.folders + [drive], drive)
    }

    /// Where a game's folder is, and whether removing the game may delete it.
    public func files(of id: Game.ID, in bottleID: Bottle.ID) throws -> GameFiles {
        let bottle = try bottle(bottleID), game = try game(id, in: bottleID)
        let folder = game.folder.flatMap { bottle.macURL(windowsPath: $0) }
        return GameFiles(folder: folder, canDelete: try ownedFolder(game, bottle) != nil, hasOwnBottle: isAlone(game, bottle))
    }

    private func isAlone(_ game: Game, _ bottle: Bottle) -> Bool {
        let settings = bottle.settings
        guard settings.games.map(\.id) == [game.id], settings.launcher == nil, settings.installation == nil else { return false }
        func others(in folder: String, except usual: Set<String> = []) -> Bool {
            let path = bottle.paths.driveC.path + "/" + folder
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return access(path, F_OK) == 0 }
            return names.contains { name in
                // A link is what a move leaves in place of an installed game.
                !name.hasPrefix(".") && !usual.contains(name.lowercased()) && Self.kind(path + "/" + name) != S_IFLNK
                    && bottle.macURL(windowsPath: game.program).map { FolderRules.contains(path + "/" + name, $0.path) } != true
            }
        }
        if others(in: Self.gamesFolder) { return false }
        // What an installer put next to its own game belongs to that game.
        let isInstalled = game.program.lowercased().hasPrefix("c:\\program files")
        let windows: Set = ["common files", "internet explorer", "windows media player", "windows nt"]
        return isInstalled || !["Program Files", "Program Files (x86)"].contains { others(in: $0, except: windows) }
    }

    /// The folder we made for a game, if it's still that folder and only this game uses it.
    /// - Parameter others: Games of this bottle that go with it.
    func ownedFolder(_ game: Game, _ bottle: Bottle, movingWith others: Set<Game.ID> = []) throws -> (parent: DirectoryHandle, name: String)? {
        guard let made = game.madeFolder, let windows = game.folder, let url = bottle.macURL(windowsPath: windows) else { return nil }
        let drive = windows.prefix(1).uppercased()
        let root = drive == "C" ? bottle.paths.driveC : bottle.settings.folders.first { $0.letter == drive }?.url
        guard let root, FolderRules.contains(root.path, url.path) else { return nil }
        var parts = url.path.dropFirst(root.path.count).split(separator: "/").map(String.init)
        guard let name = parts.popLast() else { return nil }
        // Step by step, so that no link leads anywhere else.
        guard var parent = try? DirectoryHandle.open(root.path) else { return nil }
        for part in parts {
            guard let next = try? parent.open(part) else { return nil }
            parent = next
        }
        // Another folder with the same name, for example after the drive was moved, isn't ours.
        guard let info = parent.info(name), info.st_mode & S_IFMT == S_IFDIR, UInt64(info.st_ino) == made else { return nil }
        return try isUsed(url.path, except: bottle.id, games: others.union([game.id])) ? nil : (parent, name)
    }

    /// Takes a game off the list, and deletes its folder if asked to. Only a folder
    /// that BrokeMyArm made is ever deleted.
    /// - Parameter deletingBottle: Also delete the bottle. Throws, and deletes nothing, if
    ///   it isn't the game's own any more. See `GameFiles.hasOwnBottle`.
    @concurrent
    public func removeGame(_ id: Game.ID, in bottleID: Bottle.ID, deletingFiles: Bool, deletingBottle: Bool = false) async throws {
        let (_, lock) = try await lock(bottleID)
        defer { lock.release() }
        let bottle = try bottle(bottleID), game = try game(id, in: bottleID)
        if deletingBottle {
            guard isAlone(game, bottle) else {
                throw CoreError.invalidSetting(reason: "there is more than \"\(game.name)\" in the bottle \"\(bottle.name)\" now, so nothing was deleted")
            }
            if !deletingFiles { try requireStopped(bottleID, name: bottle.name, action: "delete") }
        }
        if deletingFiles {
            _ = try await sessions.waitUntilStopped(bottle.paths, timeout: .seconds(6))
            try requireStopped(bottleID, name: bottle.name, action: "delete files of")
            // "Not one that BrokeMyArm made" would be the wrong thing to say about a disk that isn't there.
            if let letter = game.folder?.prefix(1).uppercased(), let drive = bottle.settings.folders.first(where: { $0.letter == letter }) {
                let state = drive.state
                if !state.isUsable { throw CoreError.folderUnavailable(letter: letter, path: drive.path, reason: state.problem!) }
            }
            guard let folder = try ownedFolder(game, bottle) else {
                throw CoreError.invalidSetting(reason: "the files of \"\(game.name)\" aren't in a folder that BrokeMyArm made, so it won't delete them")
            }
            try folder.parent.removeTree(folder.name)
            unlinkInstalledGame(game, in: bottle)
        }
        if deletingBottle { return try deleteLocked(bottleID) }
        try save(bottleID) { $0.games.removeAll { $0.id == id } }
    }
}
