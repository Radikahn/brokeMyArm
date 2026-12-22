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
    /// True only for a folder that BrokeMyArm made and that no other game uses.
    public let canDelete: Bool
}

extension BottleStore {
    /// The bottle's drive that holds a folder, or a new one for it.
    /// - Returns: The folders with the drive in them, and the drive.
    func drive(for path: String, in settings: BottleSettings, except id: Bottle.ID?) throws -> (folders: [BottleFolder], drive: BottleFolder) {
        if let drive = settings.folders.first(where: { FolderRules.contains($0.path, path) }) { return (settings.folders, drive) }
        try folderRules.check(path)
        if let other = settings.folders.first(where: { FolderRules.overlap($0.path, path) }) {
            throw CoreError.folderNotAllowed(path: path, reason: "it overlaps with \(other.path), which is drive \(other.letter): of \"\(settings.name)\"")
        }
        try checkSharing([path], isSandboxed: settings.sandbox, except: id)
        let taken = Set(settings.folders.map(\.letter))
        guard let letter = BottleFolder.letters.first(where: { !taken.contains($0) }) else {
            throw CoreError.invalidSetting(reason: "every drive letter of \"\(settings.name)\" is taken")
        }
        let drive = BottleFolder(letter: letter, path: path)
        return (settings.folders + [drive], drive)
    }

    /// Where a game's folder is, and whether removing the game may delete it.
    public func files(of id: Game.ID, in bottleID: Bottle.ID) throws -> GameFiles {
        let bottle = try bottle(bottleID), game = try game(id, in: bottleID)
        let folder = game.folder.flatMap { bottle.macURL(windowsPath: $0) }
        return GameFiles(folder: folder, canDelete: try ownedFolder(game, bottle) != nil)
    }

    /// The folder we made for a game, if it's still that folder and only this game uses it.
    private func ownedFolder(_ game: Game, _ bottle: Bottle) throws -> (parent: DirectoryHandle, name: String)? {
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
        let target = url.path
        for other in try list().bottles {
            for game2 in other.settings.games where other.id != bottle.id || game2.id != game.id {
                guard let theirs = other.macURL(windowsPath: game2.program)?.path else { continue }
                if FolderRules.contains(target, theirs) { return nil }
            }
        }
        return (parent, name)
    }

    /// Takes a game off the list, and deletes its folder if asked to. Only a folder
    /// that BrokeMyArm made is ever deleted.
    @concurrent
    public func removeGame(_ id: Game.ID, in bottleID: Bottle.ID, deletingFiles: Bool) async throws {
        let (_, lock) = try await lock(bottleID)
        defer { lock.release() }
        let bottle = try bottle(bottleID), game = try game(id, in: bottleID)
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
        }
        try save(bottleID) { $0.games.removeAll { $0.id == id } }
    }
}
