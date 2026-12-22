import CryptoKit
import Foundation

/// Where a game goes when it's moved.
public enum MoveTarget: Hashable, Sendable {
    /// Into its bottle.
    case bottle
    /// Into a folder on the Mac, which becomes a drive of the bottle. The game gets a
    /// folder of its own in it.
    case folder(URL)
}

/// What moving a game would do. Making a plan changes nothing.
public struct MovePlan: Sendable, Hashable {
    enum Way: Sendable { case clone, rename, copy }

    public let game: Game
    /// The folder that moves. For an installed game this can be more than `Game.folder`.
    public let from: URL
    /// The folder that the game's folder goes into.
    public let to: URL
    /// The new folder's name, unless something else takes it first.
    public let name: String
    /// How the bottle sees `to`. Nil inside the bottle.
    public let drive: BottleFolder?
    public let isNewDrive: Bool
    /// The size of its files.
    public let size: Int64
    public let estimate: CopyEstimate
    /// Whether the old folder is deleted once the new one has been checked.
    public let deletesOriginal: Bool
    /// Other games of the bottle that are in the same folder and move along.
    public let alsoMoves: [String]
    /// Things worth telling the person about the new place.
    public let notes: [FolderNote]

    let way: Way
    /// The folder that moves as a Windows path, or only `D:` for a whole drive.
    let windows: String
    /// Where the game's installer wrote down that it is.
    let installedFolder: String?
    /// The bottle's folders afterwards.
    let folders: [BottleFolder]
    let contents: FolderContents

    /// On the same disk nothing is copied, so it takes a moment and no space.
    public var isInstant: Bool { way != .copy }
}

/// What a move did.
public struct MoveResult: Sendable, Hashable {
    /// Where the game is now.
    public let folder: URL
    /// The old folder, if it's still there.
    public let old: Old?

    public struct Old: Sendable, Hashable {
        public let folder: URL
        public let reason: Reason

        public enum Reason: Sendable, Hashable {
            /// BrokeMyArm didn't make it, or something else uses it.
            case notOurs
            /// Something in it changed after it was copied.
            case changed
            /// It couldn't be deleted now, and will be as soon as that's possible.
            case later
        }

        public var message: String {
            switch reason {
            case .notOurs: "The old copy is still in \(folder.path), because BrokeMyArm didn't make that folder or something else uses it. Delete it yourself if you don't need it."
            case .changed: "The old copy is still in \(folder.path), because something in it changed after it was copied. Look at what's new there before you delete it."
            case .later: "The old copy in \(folder.path) couldn't be deleted yet. BrokeMyArm tries again the next time you use this bottle."
            }
        }
    }
}

/// A folder that a move hasn't finished with. It's in the bottle's settings, so that it's
/// known after a crash, and so that one write decides where the game is and what's left to do.
struct Leftover: Codable, Hashable, Sendable {
    /// The folder it's in.
    var parent: String
    /// A name that only this move uses.
    var temporary: String
    /// Its other name: the one it gets when it's complete, or had before it was deleted.
    var name: String?
    /// Its file number, without which nothing called `name` is deleted.
    var number: UInt64?
    /// What was in it when it was compared with its copy. If that's no longer so, it stays.
    var contents: String?
    /// Set if the folder itself was moved. Then it goes back here instead of away.
    var original: String?

    func validate() throws {
        for path in [parent, original].compactMap({ $0 }) where !path.hasPrefix("/") { throw CoreError.invalidSetting(reason: "\"\(path)\" isn't a full path") }
        for name in [temporary, name].compactMap({ $0 }) where name.isEmpty || name.contains("/") || name == "." || name == ".." {
            throw CoreError.invalidSetting(reason: "\"\(name)\" isn't the name of a folder")
        }
        guard temporary.hasPrefix(".bma-") else { throw CoreError.invalidSetting(reason: "\"\(temporary)\" isn't a temporary name") }
    }
}

/// The points between which a move can be interrupted.
enum MoveStep: CaseIterable, Sendable { case recorded, copied, checked, named, claimed, saved, deleted }

extension BottleStore {
    /// Works out what moving a game would do, or throws the reason why it can't be moved.
    /// Reads the whole folder's list of files, which can take a while on a slow disk.
    @concurrent
    public func planMove(_ ref: GameRef, to target: MoveTarget) async throws -> MovePlan {
        try makePlan(game(ref.game, in: ref.bottle), in: bottle(ref.bottle), to: target)
    }

    /// Moves a game to another place. Its saved games and settings stay in the bottle,
    /// unless the game keeps them in its own folder.
    ///
    /// The old folder is only touched after the new one is complete, has been compared
    /// with it, and is in the bottle's settings. If anything interrupts this, the game
    /// stays where it was, and what's half done is removed by whatever uses the bottle
    /// next. See `finishMoves`.
    @concurrent
    public func moveGame(_ ref: GameRef, to target: MoveTarget, progress: @Sendable (BottleProgress) -> Void = { _ in }) async throws -> MoveResult {
        progress(.preparing)
        let (_, lock) = try await lock(ref.bottle)
        defer { lock.release() }
        do {
            return try await moveLocked(ref, to: target, progress: progress)
        } catch {
            settleMoves(ref.bottle)
            throw error
        }
    }

    /// Cleans up after moves that were interrupted, or whose old disk wasn't connected.
    /// Only looks at a disk if there's something to do there.
    @concurrent
    public func finishMoves() async {
        for bottle in (try? list().bottles) ?? [] where !bottle.settings.leftovers.isEmpty {
            // Whoever has the lock is moving a game right now, or does this too.
            guard let handle = try? existingRoot()?.open(bottle.id.description), let lock = handle.tryLock() else { continue }
            settleMoves(bottle.id)
            lock.release()
        }
    }

    // MARK: Planning

    private func makePlan(_ game: Game, in bottle: Bottle, to target: MoveTarget, way chosen: MovePlan.Way? = nil) throws -> MovePlan {
        func refuse(_ reason: String) -> CoreError { .gameNotMovable(name: game.name, reason: reason) }
        let settings = bottle.settings
        if settings.launcher != nil { throw refuse("its bottle belongs to a game launcher, which has to move its games itself") }
        if settings.installation != nil { throw refuse("something is being installed in its bottle. Finish that first") }

        let letter = game.program.prefix(1).uppercased(), oldDrive = settings.folders.first { $0.letter == letter }
        if letter != "C" {
            guard let oldDrive else { throw CoreError.driveNotFound(letter: letter) }
            let state = oldDrive.state
            if let problem = state.problem, !state.isUsable { throw CoreError.folderUnavailable(letter: letter, path: oldDrive.path, reason: problem) }
        }
        let windows = try wholeFolder(of: game, in: bottle)
        guard let expected = windows.count == 2 ? oldDrive?.url : bottle.macURL(windowsPath: windows) else { throw refuse("its folder isn't known") }
        let from = try FolderRules.realFolder(expected), root = try FolderRules.realFolder(oldDrive?.url ?? bottle.paths.driveC)
        // A program could have put a link there, and what it leads to isn't the game.
        guard Self.isSame(from, expected.path), FolderRules.contains(root, from) else { throw refuse("\(expected.path) is a link to somewhere else") }

        let moving = settings.games.filter { Self.isInside($0.program, windows) }
        let staying = settings.games.filter { !moving.contains($0) }
        let installed = game.installedFolder != nil || (letter == "C" && game.madeFolder == nil) ? game.installedFolder.flatMap { Self.isInside($0, windows) ? nil : $0 } ?? windows : nil
        var name = URL(filePath: from).lastPathComponent

        // Where it goes, and the drives after that.
        var folders = settings.folders, drive: BottleFolder?
        // If we made the old drive for games and the last one leaves, nothing needs it.
        let texts = staying.map(\.program) + staying.flatMap(\.arguments)
        if let oldDrive, oldDrive.isAutomatic, !texts.contains(where: { $0.localizedCaseInsensitiveContains(oldDrive.letter + ":\\") }) { folders.removeAll { $0 == oldDrive } }
        let to: String
        switch target {
        case .bottle:
            if letter == "C" { throw refuse("it's in its bottle already") }
            var parent = "C:\\" + Self.gamesFolder
            if let installed {
                guard installed.uppercased().hasPrefix("C:") else { throw refuse(Self.installedElsewhere(installed)) }
                let parts = installed.split(separator: "\\").map(String.init)
                (parent, name) = (parts.dropLast().joined(separator: "\\"), parts.last!)
            }
            to = parent.split(separator: "\\").dropFirst().reduce(bottle.paths.driveC.path) { $0 + "/" + $1 }
            if installed != nil, let there = Self.kind(to + "/" + name), there != S_IFLNK {
                throw refuse("its installer put it in \(installed!), and there is something else now")
            }
        case .folder(let folder):
            to = try FolderRules.realFolder(folder)
            if Self.isSame(to + "/" + name, from) || Self.isSame(to, from) { throw refuse("it's in that folder already") }
            if FolderRules.contains(from, to) { throw refuse("that folder is inside the game's own folder") }
            var after = settings
            after.folders = folders
            let change = try self.drive(for: to, in: after, except: bottle.id, preferring: oldDrive?.letter)
            (folders, drive) = (change.folders, change.drive)
            if access(to, W_OK) != 0 { throw refuse("that folder can't be written to") }
            // The registry has its place. On C: a link can stand in for it, on a drive nothing can.
            if let installed, !installed.uppercased().hasPrefix("C:"),
               !Self.isSame(change.drive.windowsPath(of: to + "/" + name), installed) || Self.kind(to + "/" + name) != nil {
                throw refuse(Self.installedElsewhere(installed))
            }
        }

        // Two programs that both change the files, or swap a folder for a link while we copy.
        for other in try list().bottles where other.id != bottle.id && other.settings.folders.contains(where: { FolderRules.overlap($0.path, from) || FolderRules.overlap($0.path, to) }) {
            if activity(other.id).isRunning { throw refuse("programs are running in \"\(other.name)\", which uses the same folder. Stop that bottle first") }
        }

        let contents = try FolderContents(from)
        // The parent may not be there yet, for example when a bottle has no Games folder.
        var existing = to
        while Self.kind(existing) == nil, existing.count > 1 { existing = URL(filePath: existing).deletingLastPathComponent().path }
        var disk = statfs(), a = stat(), b = stat()
        guard statfs(existing, &disk) == 0, stat(from, &a) == 0, stat(existing, &b) == 0 else { throw CoreError.fileProblem(action: "open", path: existing, reason: posixReason()) }
        if withUnsafeBytes(of: disk.f_fstypename, { $0.starts(with: Data("msdos".utf8)) }), let big = contents.entries.first(where: { $0.size >= 1 << 32 }) {
            throw refuse("that disk can't hold files of 4 GB or more, and \(big.path) is one")
        }
        let deletes = try canDelete(URL(filePath: from), windows: windows, of: moving, in: bottle)
        // Small files take a whole block each, and those are big on exFAT disks.
        let copied = CopyEstimate(from: URL(filePath: from), size: contents.size(blocks: Int64(disk.f_bsize)), to: URL(filePath: existing)).onAnotherDisk()
        // Only our own folder can move away itself. A clone is better: until it's in the settings, the game is where it was.
        let way = chosen ?? (copied.isClone ? .clone : a.st_dev == b.st_dev && deletes ? .rename : .copy)
        let estimate = way == .copy ? CopyEstimate(isClone: false, size: copied.size, available: copied.available).onAnotherDisk()
            : CopyEstimate(isClone: true, size: contents.size, available: copied.available).onAnotherDisk()
        return MovePlan(game: game, from: URL(filePath: from, directoryHint: .isDirectory), to: URL(filePath: to, directoryHint: .isDirectory), name: name,
                        drive: drive, isNewDrive: drive.map { !settings.folders.contains($0) } ?? false, size: contents.size, estimate: estimate,
                        deletesOriginal: deletes, alsoMoves: moving.filter { $0.id != game.id }.map(\.name),
                        notes: drive == nil ? [] : FolderRules.notes(to).filter { $0 != .holdsFiles }, way: way, windows: windows,
                        installedFolder: installed, folders: folders, contents: contents)
    }

    private static func installedElsewhere(_ folder: String) -> String {
        "its installer wrote down that it's in \(folder), and that has to stay true. Choose a folder that no drive of the bottle leads to yet, install the game again in the new place, "
            + "or move its folder in Finder and point drive \(folder.prefix(1)): at the new one"
    }

    /// The folder that has to move, as a Windows path. An installed game's own folder is a
    /// guess from where its program is, and the game may need what's next to that: with
    /// `C:\Program Files\Game\Engine\Binaries\game.exe` it's `C:\Program Files\Game`.
    func wholeFolder(of game: Game, in bottle: Bottle) throws -> String {
        let letter = String(game.program.prefix(1)).uppercased()
        guard let folder = game.folder else {
            // It's played where it is, or was installed at the top of a drive.
            guard letter != "C", !bottle.settings.games.contains(where: { $0.id != game.id && $0.program.uppercased().hasPrefix(letter + ":") }) else {
                throw CoreError.gameNotMovable(name: game.name, reason: "it has no folder of its own")
            }
            return letter + ":"
        }
        let parts = folder.split(separator: "\\").map(String.init), top = parts.count > 1 ? parts[1].lowercased() : ""
        if letter == "C" && (top == "windows" || parts.count < 2) { throw CoreError.gameNotMovable(name: game.name, reason: "it's a part of Windows") }
        guard game.madeFolder == nil, letter == "C" || game.installedFolder != nil, top != "users", !(letter == "C" && top == Self.gamesFolder.lowercased()) else { return folder }
        // From the top down to the first folder that is about this game.
        var count = letter == "C" && ["program files", "program files (x86)"].contains(top) ? 3 : 2
        while count < parts.count {
            let path = parts.prefix(count).joined(separator: "\\")
            let isShared = bottle.settings.games.contains { $0.id != game.id && Self.isInside($0.program, path) && !Self.isInside($0.program, parts.prefix(count + 1).joined(separator: "\\")) }
            let inside = bottle.macURL(windowsPath: path).flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } ?? []
            if !isShared && inside.filter({ !$0.hasPrefix(".") }).count > 1 && !Self.isForEveryone(parts[count - 1]) { break }
            count += 1
        }
        return parts.prefix(max(count, 2)).joined(separator: "\\")
    }

    /// Whether a folder of this name holds things of many programs, so that it's never the folder of one game.
    private static func isForEveryone(_ name: String) -> Bool {
        name.lowercased().hasSuffix("games") || name.lowercased() == "common files"
    }

    /// Whether the old folder may go once there's a new one. See `GameFiles.canDelete`.
    ///
    /// In the bottle's own C: drive no person made a folder, but `canDelete` doesn't know
    /// those of installers, of old versions of BrokeMyArm and of a changed engine. There
    /// the folder of a game can go too, if nothing else uses it.
    private func canDelete(_ folder: URL, windows: String, of games: [Game], in bottle: Bottle) throws -> Bool {
        let ids = Set(games.map(\.id)), parts = windows.lowercased().split(separator: "\\").map(String.init)
        if parts[0] == "c:" {
            let isShared = [Self.gamesFolder.lowercased(), "program files", "program files (x86)"].contains(parts[1])
            guard !["windows", "users", "programdata"].contains(parts[1]), parts.count > (isShared ? 2 : 1) else { return false }
            return try !isUsed(folder.path, except: bottle.id, games: ids)
        }
        return try games.contains { game in
            try game.folder.map { Self.isSame($0, windows) } == true && ownedFolder(game, bottle, movingWith: ids) != nil
        }
    }

    // MARK: Moving

    /// The caller holds the bottle's lock. After an error, or a crash, `settleMoves` puts things right.
    /// - Parameters:
    ///   - way: Nil for the best one. Tests choose.
    ///   - reached: Called after each step. Tests throw here to interrupt the move.
    func moveLocked(_ ref: GameRef, to target: MoveTarget, way: MovePlan.Way? = nil, progress: @Sendable (BottleProgress) -> Void = { _ in },
                    reached: (MoveStep) throws -> Void = { _ in }) async throws -> MoveResult {
        let id = ref.bottle
        _ = try await sessions.waitUntilStopped(paths(id), timeout: .seconds(6))
        let bottle = try bottle(id)
        try requireStopped(id, name: bottle.name, action: "move a game of")
        try bottle.paths.checkFolders()
        let plan = try makePlan(game(ref.game, in: id), in: bottle, to: target, way: way)
        guard plan.way != .copy || plan.estimate.fits else { throw CoreError.notEnoughSpace(needed: plan.estimate.needed, available: plan.estimate.available) }

        let source = try TrustedFolder(plan.from.deletingLastPathComponent().path)
        let parent = target == .bottle ? try folderInBottle(plan.to, bottle) : try TrustedFolder(plan.to.path)
        var new = Leftover(parent: parent.path, temporary: ".bma-\(UUID().uuidString)")
        if plan.way == .rename {
            new.original = plan.from.path
        } else {
            // Before anything is copied, so that nobody has to wonder what it is.
            try saveDurably(id) { $0.leftovers.append(new) }
            try reached(.recorded)
            progress(.copying(plan.way == .clone ? nil : CopyProgress(copied: 0, total: plan.size)))
            let copy = parent.path + "/" + new.temporary
            try FileCopy.copy(plan.from.path, to: copy, total: plan.size, clones: plan.way == .clone) { progress(.copying($0)) }
            try reached(.copied)
            try Self.flush(copy)
            try plan.contents.check(copy: copy, bytes: plan.way == .copy) { progress(.checking($0)) }
            // Someone may have added a mod in the meantime.
            guard try FolderContents(plan.from.path) == plan.contents else {
                throw CoreError.gameNotMovable(name: plan.game.name, reason: "its files changed while they were copied. Nothing was moved. Try again when nothing else uses them")
            }
            try reached(.checked)
        }
        try Task.checkCancellation()
        progress(.finishing)

        // A name for it that nothing has yet.
        if plan.installedFolder != nil, target == .bottle, parent.handle.linkTarget(plan.name) != nil { try parent.handle.removeFile(plan.name) }
        let moved = plan.way == .rename ? (folder: source.handle, name: plan.from.lastPathComponent) : (folder: parent.handle, name: new.temporary)
        var name = plan.name, number = 2
        while true {
            if parent.handle.info(name) == nil {
                let old = new
                new.name = name
                new.number = moved.folder.info(moved.name).map { UInt64($0.st_ino) }
                try saveDurably(id) { settings in
                    settings.leftovers.removeAll { $0 == old }
                    settings.leftovers.append(new)
                }
                try reached(.named)
                // Fails if the name was taken since, in one step.
                if mkdirat(parent.handle.fd, name, 0o700) == 0 { break }
                guard errno == EEXIST else { throw CoreError.fileProblem(action: "create", path: parent.path + "/" + name, reason: posixReason()) }
            }
            guard plan.installedFolder == nil || plan.drive == nil else { throw CoreError.gameNotMovable(name: plan.game.name, reason: "there is something else in its new place now") }
            name = "\(plan.name) \(number)"
            number += 1
        }
        // Replaces our own empty folder, on every kind of disk.
        guard renameat(moved.folder.fd, moved.name, parent.handle.fd, name) == 0 else { throw CoreError.fileProblem(action: "rename", path: parent.path + "/" + name, reason: posixReason()) }
        try Self.flush(parent.path)
        try reached(.claimed)

        // The step that counts. Before it the game is in the old place, and after it in the new one.
        let folder = parent.path + "/" + name
        let windows = plan.drive?.windowsPath(of: folder) ?? bottle.windowsPath(URL(filePath: folder))
        let old = Leftover(parent: source.path, temporary: ".bma-\(UUID().uuidString)", name: plan.from.lastPathComponent, number: Self.fileNumber(plan.from.path),
                           contents: plan.contents.fingerprint)
        let deletesOld = plan.way != .rename && plan.deletesOriginal
        try saveDurably(id) { settings in
            for index in settings.games.indices where Self.isInside(settings.games[index].program, plan.windows) {
                settings.games[index].program = Self.moved(settings.games[index].program, from: plan.windows, to: windows)
                settings.games[index].arguments = settings.games[index].arguments.map { Self.moved($0, from: plan.windows, to: windows) }
                settings.games[index].folder = windows
                settings.games[index].made(folder)
                settings.games[index].installedFolder = plan.installedFolder
            }
            settings.environment = settings.environment.mapValues { Self.moved($0, from: plan.windows, to: windows) }
            settings.folders = plan.folders
            settings.leftovers.removeAll { $0 == new }
            if deletesOld { settings.leftovers.append(old) }
        }
        try reached(.saved)

        // From here on nothing can go wrong for the game, so nothing throws.
        let kept = settleMoves(id)
        try reached(.deleted)
        let reason: MoveResult.Old.Reason? = plan.way == .rename ? nil : !deletesOld ? .notOurs : kept.contains(old) ? .changed
            : (try? self.bottle(id).settings.leftovers.contains(old)) == true ? .later : nil
        return MoveResult(folder: URL(filePath: folder, directoryHint: .isDirectory), old: reason.map { .init(folder: plan.from, reason: $0) })
    }

    /// Opens a folder on the bottle's C: drive one step at a time, so that no link leads out.
    private func folderInBottle(_ folder: URL, _ bottle: Bottle) throws -> TrustedFolder {
        var handle = try DirectoryHandle.open(bottle.paths.directory.path).open("data").open("prefix").open("drive_c")
        for part in folder.path.dropFirst(bottle.paths.driveC.path.count).split(separator: "/").map(String.init) {
            if handle.info(part) == nil { try handle.makeDirectory(part) }
            handle = try handle.open(part)
        }
        return try TrustedFolder(handle)
    }

    /// Makes sure that a change of the settings is on the disk before what depends on it.
    private func saveDurably(_ id: Bottle.ID, _ change: (inout BottleSettings) -> Void) throws {
        let bottle = try save(id, change)
        for path in [bottle.paths.settings.path, bottle.paths.directory.path] {
            let file = Darwin.open(path, O_RDONLY | O_CLOEXEC)
            guard file >= 0 else { throw CoreError.fileProblem(action: "write", path: path, reason: posixReason()) }
            defer { close(file) }
            guard fcntl(file, F_FULLFSYNC) == 0 || fsync(file) == 0 else { throw CoreError.fileProblem(action: "write", path: path, reason: posixReason()) }
        }
    }

    /// Writes everything on a folder's disk that's still in memory, there and in the disk's own.
    private static func flush(_ path: String) throws {
        let folder = Darwin.open(path, O_RDONLY | O_CLOEXEC)
        guard folder >= 0 else { throw CoreError.fileProblem(action: "open", path: path, reason: posixReason()) }
        defer { close(folder) }
        if fsync_volume_np(folder, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT) == 0 || fcntl(folder, F_FULLFSYNC) == 0 { return }
        // Network disks can't do that.
        guard errno != EIO && errno != ENXIO && errno != ENOSPC else { throw CoreError.fileProblem(action: "write", path: path, reason: posixReason()) }
    }

    // MARK: Cleaning up

    /// Finishes what moves left behind. The caller holds the bottle's lock. What can't be
    /// done now, for example because a disk isn't connected, stays on the list.
    /// - Returns: Folders that stay for good, because something in them changed.
    @discardableResult
    func settleMoves(_ id: Bottle.ID) -> [Leftover] {
        guard let bottle = try? bottle(id) else { return [] }
        var kept: [Leftover] = []
        for leftover in bottle.settings.leftovers {
            let outcome = settle(leftover)
            if outcome == .later { continue }
            if outcome == .kept { kept.append(leftover) }
            _ = try? save(id) { $0.leftovers.removeAll { $0 == leftover } }
        }
        if !activity(id).isRunning { try? linkInstalledGames(id) }
        return kept
    }

    private enum Outcome { case done, kept, later }

    private func settle(_ leftover: Leftover) -> Outcome {
        guard let folder = try? TrustedFolder(leftover.parent) else { return .later }
        let parent = folder.handle
        do {
            if let original = leftover.original {
                guard let name = leftover.name else { return .done }
                let path = URL(filePath: original)
                guard let home = try? TrustedFolder(path.deletingLastPathComponent().path) else { return .later }
                // Only the folder that was on its way goes back, not one that has its name by now.
                if home.handle.info(path.lastPathComponent) == nil, let number = leftover.number, parent.info(name).map({ UInt64($0.st_ino) }) == number {
                    return renameat(parent.fd, name, home.handle.fd, path.lastPathComponent) == 0 ? .done : .later
                }
                // Only removes it if it's empty.
                unlinkat(parent.fd, name, AT_REMOVEDIR)
                return .done
            }
            if parent.info(leftover.temporary) == nil, let name = leftover.name, let info = parent.info(name),
               let number = leftover.number, info.st_mode & S_IFMT == S_IFDIR, UInt64(info.st_ino) == number {
                guard try !isUsed(folder.path + "/" + name) else { return .kept }
                if let contents = leftover.contents, try FolderContents(folder.path + "/" + name).fingerprint != contents { return .kept }
                // First, so that a half deleted game never looks like a whole one.
                guard renameat(parent.fd, name, parent.fd, leftover.temporary) == 0 else { return .later }
            }
            if parent.info(leftover.temporary) != nil {
                FileCopy.makeWritable(folder.path + "/" + leftover.temporary)
                try parent.removeTree(leftover.temporary)
                if let name = leftover.name { unlinkat(parent.fd, name, AT_REMOVEDIR) }
            }
            return .done
        } catch {
            return .later
        }
    }

    /// Whether a bottle has a drive or a game in this folder.
    /// - Parameter games: These don't count, in this bottle.
    func isUsed(_ folder: String, except bottle: Bottle.ID? = nil, games: Set<Game.ID> = []) throws -> Bool {
        try list().bottles.contains { other in
            other.settings.folders.contains { FolderRules.contains(folder.lowercased(), $0.path.lowercased()) }
                || other.settings.games.contains { game in
                    if other.id == bottle && games.contains(game.id) { return false }
                    // Paths in Windows ignore case.
                    return other.macURL(windowsPath: game.program).map { FolderRules.contains(folder.lowercased(), $0.path.lowercased()) } == true
                }
        }
    }

    /// An installer writes the game's place into the registry, where the game, its updates
    /// and its other programs look it up. After a move to a folder on the Mac, a link
    /// keeps that place true. Programs can change it, so it's checked before each start.
    func linkInstalledGames(_ id: Bottle.ID) throws {
        let bottle = try bottle(id)
        for game in bottle.settings.games {
            guard let place = game.installedFolder, place.uppercased().hasPrefix("C:"), let folder = game.folder, !folder.uppercased().hasPrefix("C:"),
                  let target = bottle.macURL(windowsPath: folder)?.path, let link = bottle.macURL(windowsPath: place) else { continue }
            let parent = try folderInBottle(link.deletingLastPathComponent(), bottle).handle, name = link.lastPathComponent
            if let info = parent.info(name) {
                // Something real is not ours to replace.
                guard info.st_mode & S_IFMT == S_IFLNK, parent.linkTarget(name) != target else { continue }
                try parent.removeFile(name)
            }
            try parent.makeLink(name, to: target)
        }
    }

    /// Removes the link of a game that was deleted.
    func unlinkInstalledGame(_ game: Game, in bottle: Bottle) {
        guard let place = game.installedFolder, let link = bottle.macURL(windowsPath: place), place.uppercased().hasPrefix("C:"),
              let parent = try? folderInBottle(link.deletingLastPathComponent(), bottle).handle, parent.linkTarget(link.lastPathComponent) != nil else { return }
        try? parent.removeFile(link.lastPathComponent)
    }

    // MARK: Paths

    static func kind(_ path: String) -> mode_t? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_mode & S_IFMT : nil
    }

    private static func isSame(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }

    /// Whether a Windows path is a folder or something in it.
    static func isInside(_ path: String, _ folder: String) -> Bool {
        let path = path.lowercased(), folder = folder.lowercased()
        return path == folder || path.hasPrefix(folder + "\\")
    }

    /// Replaces a folder wherever a text, such as an argument, has its path.
    static func moved(_ text: String, from old: String, to new: String) -> String {
        var result = "", rest = text[...]
        while let found = rest.range(of: old, options: .caseInsensitive) {
            let before = found.lowerBound == text.startIndex ? nil : text[text.index(before: found.lowerBound)]
            let after = found.upperBound == text.endIndex ? nil : text[found.upperBound]
            let isPath = before?.isLetter != true && before?.isNumber != true && (after.map { "\\/\";".contains($0) } ?? true)
            result += rest[..<found.lowerBound] + (isPath ? new : String(rest[found]))
            rest = rest[found.upperBound...]
        }
        return result + rest
    }
}

/// An open folder whose path has no links in it, now that we have it.
private struct TrustedFolder {
    let handle: DirectoryHandle
    var path: String { handle.path }

    init(_ path: String) throws { try self.init(DirectoryHandle.open(path)) }

    init(_ handle: DirectoryHandle) throws {
        guard FolderRules.path(of: handle.fd) == handle.path else { throw CoreError.bottleUnsafe(path: handle.path, reason: "it leads somewhere else") }
        self.handle = handle
    }
}

/// What's in a folder, to compare a copy with it.
struct FolderContents: Hashable, Sendable {
    struct Entry: Hashable, Sendable {
        /// Relative to the folder, with slashes.
        let path: String
        let kind: mode_t
        let size: Int64
        let seconds: Int
        let nanoseconds: Int
        let link: String?
    }

    let folder: String
    private(set) var entries: [Entry] = []

    var size: Int64 { entries.reduce(0) { $0 + $1.size } }
    func size(blocks: Int64) -> Int64 { entries.reduce(0) { $0 + ($1.size + blocks - 1) / max(blocks, 1) * max(blocks, 1) } }

    /// Changes with any name, size or date in the folder.
    var fingerprint: String {
        var hash = SHA256()
        for entry in entries { hash.update(data: Data("\(entry.path)\0\(entry.kind) \(entry.size) \(entry.seconds) \(entry.nanoseconds) \(entry.link ?? "")\0".utf8)) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    init(_ folder: String) throws {
        self.folder = folder
        let root = try DirectoryHandle.open(folder)
        try add(root, prefix: "", device: root.info().st_dev)
    }

    private mutating func add(_ folder: DirectoryHandle, prefix: String, device: dev_t) throws {
        let names = try folder.names(), all = Set(names)
        for name in names.sorted() {
            try Task.checkCancellation()
            // Finder's notes, and what macOS keeps in such files on exFAT and FAT.
            if name == ".DS_Store" || (name.hasPrefix("._") && all.contains(String(name.dropFirst(2)))) { continue }
            guard let info = folder.info(name) else { throw CoreError.fileProblem(action: "read", path: folder.child(name), reason: posixReason()) }
            guard info.st_dev == device else { throw CoreError.bottleUnsafe(path: folder.child(name), reason: "another disk is mounted there") }
            let kind = info.st_mode & S_IFMT, isFile = kind == S_IFREG
            // A folder's date changes when Finder writes its notes.
            entries.append(Entry(path: prefix + name, kind: kind, size: isFile ? Int64(info.st_size) : 0, seconds: isFile ? info.st_mtimespec.tv_sec : 0,
                                 nanoseconds: isFile ? info.st_mtimespec.tv_nsec : 0, link: kind == S_IFLNK ? folder.linkTarget(name) : nil))
            if kind == S_IFDIR { try add(folder.open(name), prefix: prefix + name + "/", device: device) }
        }
    }

    /// Throws unless everything in this folder is in the copy too.
    /// - Parameter bytes: Also read all files from both disks. Not needed for a clone.
    func check(copy: String, bytes: Bool, progress: (CopyProgress) -> Void) throws {
        let total = size
        var done: Int64 = 0, last = ContinuousClock.now - .seconds(1)
        for entry in entries {
            try Task.checkCancellation()
            let path = copy + "/" + entry.path
            func fail(_ reason: String) -> CoreError { .fileProblem(action: "check the copy of", path: folder + "/" + entry.path, reason: reason) }
            var info = stat()
            guard lstat(path, &info) == 0 else { throw fail(posixReason()) }
            guard info.st_mode & S_IFMT == entry.kind else { throw fail("it's not the same kind of file") }
            if let link = entry.link {
                guard (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == link else { throw fail("it leads somewhere else") }
            }
            guard entry.kind == S_IFREG else { continue }
            guard Int64(info.st_size) == entry.size else { throw fail("it has another size") }
            guard bytes else { continue }
            try Self.compare(folder + "/" + entry.path, path, size: entry.size, fail) { count in
                done += count
                guard ContinuousClock.now - last > .milliseconds(100) else { return }
                last = .now
                progress(CopyProgress(copied: done, total: total))
            }
        }
    }

    private static func compare(_ a: String, _ b: String, size: Int64, _ fail: (String) -> CoreError, progress: (Int64) -> Void) throws {
        let files = [a, b].map { Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) }
        defer { for file in files where file >= 0 { close(file) } }
        guard files.allSatisfy({ $0 >= 0 }) else { throw fail(posixReason()) }
        for file in files { _ = fcntl(file, F_NOCACHE, 1) }
        // Otherwise this may read back what's still in memory, not what the disk has.
        if size > 0, let memory = mmap(nil, Int(size), PROT_READ, MAP_SHARED, files[1], 0), memory != MAP_FAILED {
            msync(memory, Int(size), MS_INVALIDATE)
            munmap(memory, Int(size))
        }
        let length = 4 << 20
        let buffers = [0, 1].map { _ in UnsafeMutableRawPointer.allocate(byteCount: length, alignment: 16384) }
        defer { buffers.forEach { $0.deallocate() } }
        var position: Int64 = 0
        while position < size {
            try Task.checkCancellation()
            let wanted = Int(min(Int64(length), size - position))
            for (file, buffer) in zip(files, buffers) {
                var filled = 0
                while filled < wanted {
                    let count = pread(file, buffer + filled, wanted - filled, position + Int64(filled))
                    guard count > 0 else {
                        if count < 0 && errno == EINTR { continue }
                        throw fail(count == 0 ? "it ended early" : posixReason())
                    }
                    filled += count
                }
            }
            guard memcmp(buffers[0], buffers[1], wanted) == 0 else { throw fail("the copy isn't the same. The disk may be damaged") }
            position += Int64(wanted)
            progress(Int64(wanted))
        }
    }
}
