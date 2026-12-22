import Foundation

extension BottleStore {
    /// How much room a bottle's files take on the disk. Works for damaged bottles too.
    ///
    /// Links aren't followed. A copy that the disk shares with another file, such as
    /// a game in a duplicated bottle, counts in full for each, so deleting a bottle
    /// can free less than this.
    @concurrent
    public func size(of id: Bottle.ID) async throws -> Int64 {
        try Self.size(of: DirectoryHandle.open(directory.path).open(id.description))
    }

    private static func size(of folder: DirectoryHandle) throws -> Int64 {
        var total: Int64 = 0
        for name in try folder.names() {
            try Task.checkCancellation()
            // Programs may be changing things, so what's gone counts as nothing.
            guard let info = folder.info(name) else { continue }
            total += Int64(info.st_blocks) * 512
            if info.st_mode & S_IFMT == S_IFDIR, let inside = try? folder.open(name) { total += (try? size(of: inside)) ?? 0 }
        }
        return total
    }
}
