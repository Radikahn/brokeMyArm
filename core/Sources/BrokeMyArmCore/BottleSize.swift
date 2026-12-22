import Foundation

extension BottleStore {
    /// How much room a bottle's files take on the disk. Works for damaged bottles too.
    ///
    /// Links aren't followed. A copy that the disk shares with another file, such as
    /// a game in a duplicated bottle, counts in full for each, so deleting a bottle
    /// can free less than this.
    @concurrent
    public func size(of id: Bottle.ID) async throws -> Int64 {
        let bottle = try DirectoryHandle.open(directory.path).open(id.description)
        // Snapshots share their files with the bottle, and would count them again.
        let snapshots = FileIdentity(path: bottle.child("snapshots"))
        return try bottle.sizeOfContents(except: snapshots.map { [$0] } ?? [])
    }
}

extension DirectoryHandle {
    /// The room that everything in here takes on the disk. Links aren't followed.
    /// - Parameter others: Folders that count on their own.
    func sizeOfContents(except others: Set<FileIdentity> = []) throws -> Int64 {
        var total: Int64 = 0
        for name in try names() {
            try Task.checkCancellation()
            // Programs may be changing things, so what's gone counts as nothing.
            guard let info = info(name) else { continue }
            if !others.isEmpty, info.st_mode & S_IFMT == S_IFDIR, others.contains(FileIdentity(info)) { continue }
            total += Int64(info.st_blocks) * 512
            if info.st_mode & S_IFMT == S_IFDIR, let inside = try? open(name) { total += (try? inside.sizeOfContents(except: others)) ?? 0 }
        }
        return total
    }
}
