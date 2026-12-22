import Foundation

extension EngineStore {
    private static let deleting = ".deleting-"

    /// How much room an engine takes on the disk. Reads thousands of files.
    @concurrent
    public func size(of id: String) async throws -> Int64 {
        try DirectoryHandle.open(engine(id).directory.path).sizeOfContents()
    }

    /// Deletes an engine's folder. The caller has checked that nothing needs it.
    ///
    /// It can't reach outside the engines folder: the name is one that's listed in it,
    /// a link is refused, and links inside are removed, not followed.
    fileprivate func hide(_ id: String) throws -> Doomed {
        let root = try DirectoryHandle.open(directory.path)
        let folder = try root.open(engine(id).id)
        guard let lock = folder.tryLock() else { throw CoreError.bottleBusy }
        // Renaming first means a half-finished delete never looks like an engine.
        let name = Self.deleting + UUID().uuidString
        try root.rename(id, to: name)
        return Doomed(root: root, name: name, lock: lock)
    }

    fileprivate struct Doomed {
        let root: DirectoryHandle
        let name: String
        let lock: DirectoryHandle.Lock

        func delete() throws {
            defer { lock.release() }
            try root.removeTree(name)
        }
    }

    /// Deletes what a killed command left of an engine that it was deleting.
    func removeLeftovers() {
        guard let root = try? DirectoryHandle.open(directory.path) else { return }
        for name in (try? root.names()) ?? [] where name.hasPrefix(Self.deleting) {
            // Someone who has the lock is still deleting it.
            guard let folder = try? root.open(name), let lock = folder.tryLock() else { continue }
            try? Doomed(root: root, name: name, lock: lock).delete()
        }
    }
}

extension BottleStore {
    /// The names of the bottles that use each engine, by the engine's ID. A bottle
    /// whose settings can't be read counts for every engine that they mention.
    public func bottlesByEngine() throws -> [String: [String]] {
        let listing = try list(), installed = engines.all()
        var result: [String: [String]] = [:]
        for bottle in listing.bottles {
            if let id = bottle.settings.engine ?? installed.first?.id { result[id, default: []].append(bottle.name) }
        }
        for bottle in listing.damaged {
            guard let settings = try? Data(contentsOf: bottle.paths.settings, options: .mappedIfSafe) else { continue }
            for engine in installed where settings.range(of: Data("\"\(engine.id)\"".utf8)) != nil {
                result[engine.id, default: []].append("\(bottle.id) (damaged)")
            }
        }
        return result
    }

    /// Deletes an engine. Refused while a bottle uses it, or a program that something
    /// else started with it.
    @concurrent
    public func removeEngine(_ id: String) async throws {
        let engine = try engines.engine(id)
        engines.removeLeftovers()
        let root = try existingRoot()
        // Nobody can start to make a bottle while we have this.
        let lock = try await root?.lock()
        defer { lock?.release() }
        for name in try root?.names() ?? [] {
            guard let folder = try? root?.open(name) else { continue }
            if name.hasPrefix(Self.creating) {
                // We can't tell which engine a bottle that is being made uses.
                guard folder.tryLock() != nil else { throw CoreError.bottleBusy }
            } else if Bottle.ID(name) != nil {
                // It may be moving to this engine right now.
                try await folder.lock().release()
            }
        }
        if let bottles = try bottlesByEngine()[engine.id] { throw CoreError.engineInUse(engine: engine.displayName, bottles: bottles) }
        // Wine's server stays for a few seconds after the last program ends.
        let deadline = ContinuousClock.now + .seconds(6)
        while SystemProcessTable.isRunning(from: engine.directory) {
            guard ContinuousClock.now < deadline else { throw CoreError.engineRunning(engine: engine.displayName) }
            try await Task.sleep(for: .milliseconds(200))
        }
        let doomed = try engines.hide(engine.id)
        lock?.release()
        try doomed.delete()
    }
}
