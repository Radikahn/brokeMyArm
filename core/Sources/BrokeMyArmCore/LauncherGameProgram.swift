import Foundation

extension LauncherStatus {
    /// The programs that a game's icon may come from, the likeliest first. Launchers
    /// don't say which program they start, so this guesses it from the files, the way
    /// adding a game does. Empty when nothing looks like the game.
    ///
    /// Throws when the folder can't be read, such as when its disk is gone. It reads
    /// a disk that may be slow, so don't wait for it on the main thread.
    public func likelyPrograms(of game: LauncherGame) throws -> [WindowsProgram] {
        let reader = LauncherLibraryReader(library: recipe.library, driveC: bottle.paths.driveC, folders: bottle.settings.folders)
        guard let folder = try reader.open(game.folder) else { throw CoreError.fileNotFound(path: game.folder) }
        let folderName = game.folder.split(separator: "\\").last.map(String.init) ?? game.name
        let found = ProgramSearch.programs(in: folder)
            .compactMap { try? GameScan.candidate(URL(filePath: folder.child($0)), relativePath: $0, folderName: folderName) }
        // A tool only counts if there is no game: its icon is still the game's own.
        let games = found.filter { $0.role == .game }, usable = games.isEmpty ? found.filter { $0.role == .tool } : games
        func isNamedAlike(_ candidate: GameScan.Candidate) -> Bool {
            let names = [(candidate.program.name as NSString).deletingPathExtension, candidate.resources.productName].compactMap { $0 }
            return names.contains { ProgramNames.resemble($0, folderName) || ProgramNames.resemble($0, game.name) }
        }
        let sorted = usable.map { (program: $0.program, isNamedAlike: isNamedAlike($0), score: $0.score, path: $0.relativePath) }
            .sorted { ($0.score + ($0.isNamedAlike ? 25 : 0), $1.path) > ($1.score + ($1.isNamedAlike ? 25 : 0), $0.path) }
        // The first one is what Play would start. The others are only good for an
        // icon if their name says that they belong to the game too.
        return sorted.enumerated().filter { $0.offset == 0 || $0.element.isNamedAlike }.map(\.element.program)
    }
}

/// Looks for programs near the top of a folder. A game can have 100,000 files and be on
/// a slow disk, and its program is never deep down. Follows no links.
enum ProgramSearch {
    /// `Game/Project/Binaries/Win64` is as deep as games go.
    private static let maxDepth = 4, maxFolders = 1000, maxPrograms = 100

    /// Paths inside the folder, with slashes, the ones near the top first.
    static func programs(in root: DirectoryHandle) -> [String] {
        var level: [[String]] = [[]], result: [String] = [], visited = 0
        for depth in 0...maxDepth {
            var next: [[String]] = []
            for parts in level {
                visited += 1
                guard visited <= maxFolders else { return result }
                guard let folder = try? parts.reduce(root, { try $0.open($1) }), let names = try? folder.names() else { continue }
                for name in names.sorted() {
                    let path = (parts + [name]).joined(separator: "/")
                    if name.lowercased().hasSuffix(".exe") {
                        guard folder.info(name).map({ $0.st_mode & S_IFMT == S_IFREG }) == true else { continue }
                        result.append(path)
                        if result.count == maxPrograms { return result }
                    // With a dot it's nearly always a file, and there can be very many to ask about.
                    } else if depth < maxDepth, !name.contains("."), ProgramNames.role(relativePath: path + "/x.exe") != .support,
                              folder.info(name).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true {
                        next.append(parts + [name])
                    }
                }
            }
            level = next
        }
        return result
    }
}
