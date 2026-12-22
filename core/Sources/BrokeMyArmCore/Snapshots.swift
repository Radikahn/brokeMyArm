import Foundation

/// How a bottle was at one time: its Windows, saved games, settings and the games that are
/// inside it. Games in folders outside the bottle aren't part of it.
public struct Snapshot: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let date: Date
    /// Nil if it wasn't given one.
    public let name: String?
    /// The engine that the bottle had. Nil means the default engine.
    public let engine: String?
    /// The names of the games that the bottle had.
    public let games: [String]

    public var title: String { name ?? "Snapshot" }
}

/// What going back to a snapshot did.
public struct SnapshotReturn: Sendable, Hashable {
    /// How the bottle was before.
    public let kept: Snapshot
    /// What didn't go back, or changed besides the files. Whole sentences.
    public let notes: [String]
}

extension BottleStore {
    /// Newest first. One that can't be read isn't listed.
    public func snapshots(of id: Bottle.ID) throws -> [Snapshot] {
        let folder = try bottle(id).paths.snapshots
        guard let handle = try? DirectoryHandle.open(folder.path) else { return [] }
        return try handle.names().compactMap { UUID(uuidString: $0) }.compactMap { snapshot($0, in: handle) }
            .sorted { ($0.date, $0.id.uuidString) > ($1.date, $1.id.uuidString) }
    }

    /// Keeps the bottle as it is now. The disk has to be able to clone files, so that this
    /// is instant and takes no space until something in the bottle changes.
    @concurrent
    public func takeSnapshot(of id: Bottle.ID, name: String? = nil) async throws -> Snapshot {
        let name = try Self.snapshotName(name)
        let (handle, lock) = try await lock(id)
        defer { lock.release() }
        let bottle = try await readyForSnapshots(id, action: "take a snapshot of")
        return try keep(bottle, handle, name: name)
    }

    /// What going back would leave as it is, or change besides the files. Changes nothing.
    public func notesForGoingBack(to snapshot: Snapshot.ID, in id: Bottle.ID) throws -> [String] {
        let bottle = try bottle(id)
        return restored(try settings(of: snapshot, in: bottle), over: bottle).notes
    }

    /// Puts the bottle back to how it was, and keeps how it is now as a snapshot of its own.
    ///
    /// The files and the settings change together: after a crash or with a full disk, the
    /// bottle is either as before or as in the snapshot. See `finishGoingBack`.
    ///
    /// Its folders stay as they are now, and it never gets back more access than it has.
    /// - Parameter reached: Called after each step. Tests throw here to interrupt.
    @concurrent
    public func goBack(to snapshot: Snapshot.ID, in id: Bottle.ID) async throws -> SnapshotReturn {
        try await goBack(to: snapshot, in: id, reached: { _ in })
    }

    enum SnapshotStep: CaseIterable, Sendable { case kept, prepared, swapped, saved }

    func goBack(to snapshot: Snapshot.ID, in id: Bottle.ID, reached: @Sendable (SnapshotStep) throws -> Void) async throws -> SnapshotReturn {
        let (handle, lock) = try await lock(id)
        defer { lock.release() }
        let bottle = try await readyForSnapshots(id, action: "go back to a snapshot of")
        var (settings, notes) = restored(try settings(of: snapshot, in: bottle), over: bottle)
        try settings.validate()
        let kept = try keep(bottle, handle, name: "Before going back")
        try reached(.kept)

        do {
            try handle.makeDirectory(Self.goingBack)
            let scratch = try handle.open(Self.goingBack)
            // A copy, so that the snapshot can be gone back to again.
            try Self.clone(bottle.paths.snapshots.appending(path: "\(snapshot.uuidString)/data").path, to: scratch.path + "/data")
            guard let number = scratch.info("data")?.st_ino else { throw CoreError.snapshotProblem(reason: "it has no files") }
            // The copy's folders have new numbers. Those that we made on drive C: are still ours.
            for index in settings.games.indices where settings.games[index].madeFolder != nil {
                guard let folder = settings.games[index].folder, folder.uppercased().hasPrefix("C:\\") else { continue }
                settings.games[index].made(scratch.path + "/data/prefix/drive_c/" + folder.dropFirst(3).replacing("\\", with: "/"))
            }
            try scratch.replaceFile(BottleSettings.fileName, with: settings.encoded())
            // From here on, `finishGoingBack` knows from the number whether the swap happened.
            try scratch.replaceFile(Self.swapMark, with: Data(String(number).utf8))
            try Self.flush(scratch.path)
            try reached(.prepared)
            guard renameatx_np(handle.fd, "data", scratch.fd, "data", UInt32(RENAME_SWAP)) == 0 else {
                throw CoreError.fileProblem(action: "replace", path: bottle.paths.data.path, reason: posixReason())
            }
            try reached(.swapped)
            do {
                try handle.replaceFile(BottleSettings.fileName, with: settings.encoded())
            } catch {
                _ = renameatx_np(handle.fd, "data", scratch.fd, "data", UInt32(RENAME_SWAP))
                throw error
            }
            try reached(.saved)
        } catch let error as SnapshotInterruption {
            // A test stands in for a crash: nothing is put right.
            throw error
        } catch {
            try? finishGoingBack(handle)
            throw error
        }
        // It's done, so nothing from here on may say that it failed.
        try? finishGoingBack(handle)
        return SnapshotReturn(kept: kept, notes: notes)
    }

    @concurrent
    public func deleteSnapshot(_ snapshot: Snapshot.ID, in id: Bottle.ID) async throws {
        let (handle, lock) = try await lock(id, isDeleting: true)
        defer { lock.release() }
        guard let folder = try? handle.open(Self.snapshotsFolder), folder.info(snapshot.uuidString) != nil else { throw CoreError.snapshotNotFound }
        // Renaming first, so that a half deleted one never looks whole.
        let doomed = Self.deletedSnapshot + snapshot.uuidString
        try folder.rename(snapshot.uuidString, to: doomed)
        try Self.remove(doomed, in: folder)
    }

    // MARK: Going back that was interrupted

    /// Whoever takes a bottle's lock calls this, so that nothing ever uses the files of one
    /// time with the settings of another. The caller holds the lock.
    func finishGoingBack(_ handle: DirectoryHandle) throws {
        guard handle.info(Self.goingBack) != nil else { return }
        let scratch = try handle.open(Self.goingBack)
        if let mark = try scratch.read(Self.swapMark, limit: 32), let number = UInt64(String(decoding: mark, as: UTF8.self)),
           handle.info("data")?.st_ino == number {
            // The files were swapped, so their settings have to follow.
            guard let settings = try scratch.read(BottleSettings.fileName, limit: 10_000_000) else {
                throw CoreError.snapshotProblem(reason: "going back was interrupted, and the settings that belong to the files are missing")
            }
            try handle.replaceFile(BottleSettings.fileName, with: settings)
            try Self.flush(handle.path)
        }
        // Without the mark, what's left can never change the settings again.
        if scratch.info(Self.swapMark) != nil { try scratch.removeFile(Self.swapMark) }
        try? Self.remove(Self.goingBack, in: handle)
    }

    // MARK: Parts

    private static let snapshotsFolder = "snapshots", goingBack = ".going-back", swapMark = "swap"
    private static let newSnapshot = ".new-", deletedSnapshot = ".deleted-", about = "snapshot.json"

    private struct About: Codable {
        var date: Date
        var name: String?
    }

    private static func snapshotName(_ name: String?) throws -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        if name.count > 100 { throw CoreError.snapshotProblem(reason: "the name is longer than 100 characters") }
        if name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            throw CoreError.snapshotProblem(reason: "the name has characters that can't be shown")
        }
        return name
    }

    private func readyForSnapshots(_ id: Bottle.ID, action: String) async throws -> Bottle {
        // Wine's server stays for a few seconds after the last program ends.
        _ = try await sessions.waitUntilStopped(paths(id), timeout: .seconds(6))
        let bottle = try bottle(id)
        try requireStopped(id, name: bottle.name, action: action)
        try bottle.paths.checkFolders()
        if bottle.settings.installation != nil { throw CoreError.snapshotProblem(reason: "\"\(bottle.name)\" has an installation that isn't finished. Finish or cancel it first") }
        return bottle
    }

    /// The caller holds the bottle's lock.
    private func keep(_ bottle: Bottle, _ handle: DirectoryHandle, name: String?) throws -> Snapshot {
        if handle.info(Self.snapshotsFolder) == nil { try handle.makeDirectory(Self.snapshotsFolder) }
        let folder = try handle.open(Self.snapshotsFolder)
        // What a command that was killed left.
        for left in try folder.names() where left.hasPrefix(Self.newSnapshot) || left.hasPrefix(Self.deletedSnapshot) { try? Self.remove(left, in: folder) }
        let id = UUID(), scratch = Self.newSnapshot + id.uuidString
        do {
            try folder.makeDirectory(scratch)
            let new = try folder.open(scratch)
            try Self.clone(bottle.paths.data.path, to: new.path + "/data")
            var settings = bottle.settings
            settings.leftovers = []
            try new.replaceFile(BottleSettings.fileName, with: settings.encoded())
            try new.replaceFile(Self.about, with: JSONEncoder().encode(About(date: .now, name: name)))
            try Self.flush(new.path)
            try folder.rename(scratch, to: id.uuidString)
        } catch {
            try? Self.remove(scratch, in: folder)
            throw error
        }
        guard let snapshot = snapshot(id, in: folder) else { throw CoreError.snapshotProblem(reason: "it can't be read back") }
        return snapshot
    }

    private func snapshot(_ id: UUID, in folder: DirectoryHandle) -> Snapshot? {
        guard let handle = try? folder.open(id.uuidString), handle.info("data") != nil,
              let data = try? handle.read(Self.about, limit: 100_000), let about = try? JSONDecoder().decode(About.self, from: data),
              let bytes = try? handle.read(BottleSettings.fileName, limit: 10_000_000),
              let settings = try? BottleSettings.read(bytes, path: handle.child(BottleSettings.fileName)) else { return nil }
        return Snapshot(id: id, date: about.date, name: about.name, engine: settings.engine, games: settings.games.map(\.name))
    }

    private func settings(of snapshot: Snapshot.ID, in bottle: Bottle) throws -> BottleSettings {
        guard let folder = try? DirectoryHandle.open(bottle.paths.snapshots.path), self.snapshot(snapshot, in: folder) != nil,
              let bytes = try folder.open(snapshot.uuidString).read(BottleSettings.fileName, limit: 10_000_000) else { throw CoreError.snapshotNotFound }
        return try BottleSettings.read(bytes, path: folder.child(snapshot.uuidString))
    }

    /// The settings that the bottle gets when it goes back, and what to say about it.
    private func restored(_ old: BottleSettings, over bottle: Bottle) -> (settings: BottleSettings, notes: [String]) {
        let now = bottle.settings
        var result = now, notes: [String] = []
        result.graphicsMethod = old.graphicsMethod
        result.environment = old.environment
        result.dllOverrides = old.dllOverrides
        result.wineDebug = old.wineDebug
        result.logDetail = old.logDetail
        if now.launcher != nil, let launcher = old.launcher { result.launcher = launcher }

        if old.engine != now.engine {
            if let id = old.engine, (try? engines.engine(id)) == nil {
                notes.append("The engine that it had then, \(id), isn't installed any more, so it keeps the one it has now.")
            } else {
                result.engine = old.engine
                let name = (try? engines.engine(old.engine))?.displayName ?? "the default engine"
                notes.append("It goes back to the engine \(name).")
            }
        }
        // Never more than now: programs may have changed those files before the person allowed less.
        result.sandboxLevel = min(old.sandboxLevel, now.sandboxLevel)
        if result.sandboxLevel != now.sandboxLevel { notes.append("Programs in it get less access again, as they had then.") }
        if old.sandboxLevel > now.sandboxLevel { notes.append("Programs in it don't get back the access that they had then.") }

        func isInside(_ game: Game) -> Bool { game.program.uppercased().hasPrefix("C:") }
        /// Whether a game outside the bottle is still where it was.
        func isThere(_ game: Game) -> Bool {
            let letter = game.program.prefix(1).uppercased()
            guard old.folders.first(where: { $0.letter == letter })?.path == now.folders.first(where: { $0.letter == letter })?.path,
                  let file = bottle.macURL(windowsPath: game.program) else { return false }
            return FileManager.default.fileExists(atPath: file.path)
        }
        var games: [Game] = [], outside: [String] = []
        for game in old.games {
            let current = now.games.first { $0.id == game.id }
            if isInside(game) {
                games.append(game)
                if let current, !isInside(current) {
                    notes.append("\(current.name) was moved out of the bottle since. It plays from inside the bottle again, and the folder that it was moved to stays.")
                }
            } else if !isThere(game), let current, !isInside(current) {
                games.append(current)
                outside.append(current.name)
            } else {
                games.append(game)
                outside.append(game.name)
                if !isThere(game) { notes.append("\(game.name) was outside the bottle then, and isn't in that place now, so it won't start until its files are back there.") }
            }
        }
        for game in now.games where !old.games.contains(where: { $0.id == game.id }) {
            if isInside(game) {
                notes.append("\(game.name) was added since. It's only in the snapshot of how things are now.")
            } else {
                games.append(game)
                outside.append(game.name)
            }
        }
        result.games = games
        if !outside.isEmpty { notes.append("Not in the bottle, so their files stay as they are now: \(outside.joined(separator: ", ")).") }
        if old.launcher != nil && !now.folders.isEmpty { notes.append("Games that the launcher keeps on a drive stay as they are now.") }
        return (result, notes)
    }

    private static func clone(_ source: String, to destination: String) throws {
        guard clonefile(source, destination, UInt32(CLONE_NOFOLLOW)) != 0 else { return }
        if errno == ENOTSUP || errno == EXDEV { throw CoreError.snapshotProblem(reason: "snapshots need a disk that can clone files, such as one formatted as APFS") }
        throw CoreError.fileProblem(action: "copy", path: source, reason: posixReason())
    }

    private static func remove(_ name: String, in folder: DirectoryHandle) throws {
        FileCopy.makeWritable(folder.child(name))
        try folder.removeTree(name)
    }
}

/// What tests throw to stop going back where a crash could.
struct SnapshotInterruption: Error {}
