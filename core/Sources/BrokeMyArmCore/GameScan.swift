import Foundation

/// What was found in a folder that someone wants to add: its programs, the most
/// likely game first. Nothing is run or changed.
public struct GameScan: Sendable {
    public enum Role: Hashable, Sendable {
        case game
        /// Belongs to the game but isn't it: a launcher, a settings tool, a server.
        case tool
        /// Installs a game that isn't installed yet.
        case installer
        /// Uninstallers, crash reporters, redistributables and other helpers.
        case support
    }

    public struct Candidate: Identifiable, Hashable, Sendable {
        public let program: WindowsProgram
        /// Where the program is in `folder`, with slashes.
        public let relativePath: String
        public let role: Role
        public let resources: ProgramResources
        let score: Double

        public var id: String { relativePath }
    }

    /// The folder that holds the whole game.
    public let folder: URL
    /// Set when only this file belongs to the game, because its folder is one that
    /// holds a person's other files, such as Downloads.
    public let onlyFile: URL?
    /// Best first. Never empty.
    public let candidates: [Candidate]
    public let size: Int64
    public let fileCount: Int
    public let suggestedName: String

    public var best: Candidate { candidates[0] }
    /// True when there's nothing to play here yet, only something to install.
    public var isInstaller: Bool { best.role == .installer }
    /// What gets copied into the bottle.
    public var source: URL { onlyFile ?? folder }

    private static let maxDepth = 8
    private static let maxPrograms = 500

    /// - Parameter url: A game's folder, or one of its programs.
    @concurrent
    public static func scan(_ url: URL, personalHome: URL = FileManager.default.homeDirectoryForCurrentUser) async throws -> GameScan {
        guard let real = realpath(url.path, nil) else {
            if errno == ENOENT || errno == ENOTDIR { throw CoreError.fileNotFound(path: url.path) }
            throw CoreError.fileProblem(action: "open", path: url.path, reason: posixReason())
        }
        defer { free(real) }
        let item = URL(filePath: String(cString: real))
        var isDirectory: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: item.path, isDirectory: &isDirectory)
        let personal = PersonalFolders(home: personalHome)
        if isDirectory.boolValue {
            guard !personal.isTooBroad(item) else { throw CoreError.folderTooBroad(path: item.path) }
            return try scan(folder: item, chosen: nil)
        }
        // Read it first, so that a wrong file gets the message about what's wrong with it.
        _ = try WindowsProgram(url: item)
        let folder = gameFolder(of: item, personal: personal)
        guard !personal.isTooBroad(folder) else {
            let size = (try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let candidate = try candidate(item, relativePath: item.lastPathComponent, folderName: "")
            return GameScan(folder: folder, onlyFile: item, candidates: [candidate], size: Int64(size), fileCount: 1,
                            suggestedName: name(for: candidate, folder: nil))
        }
        return try scan(folder: folder, chosen: item)
    }

    private static func scan(folder: URL, chosen: URL?) throws -> GameScan {
        var programs: [URL] = [], size: Int64 = 0, count = 0
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        var failure: (URL, any Error)?
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys), errorHandler: { url, error in
            failure = (url, error)
            return false
        }) else { throw CoreError.fileProblem(action: "open", path: folder.path, reason: "it can't be read") }
        while let file = files.nextObject() as? URL {
            if count % 256 == 0 { try Task.checkCancellation() }
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            count += 1
            size += Int64(values.fileSize ?? 0)
            if file.pathExtension.lowercased() == "exe" && files.level <= maxDepth && programs.count < maxPrograms { programs.append(file) }
        }
        if let (url, error) = failure {
            throw CoreError.fileProblem(action: "open", path: url.path, reason: (error as NSError).localizedFailureReason ?? error.localizedDescription)
        }
        if let chosen, !programs.contains(where: { $0.path == chosen.path }) { programs.append(chosen) }
        let prefix = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
        var candidates: [Candidate] = programs.compactMap { file in
            guard file.path.hasPrefix(prefix) else { return nil }
            // Files that aren't programs we can run, such as DOS ones, just aren't offered.
            return try? candidate(file, relativePath: String(file.path.dropFirst(prefix.count)), folderName: folder.lastPathComponent)
        }
        candidates.sort { ($0.score, $1.relativePath) > ($1.score, $0.relativePath) }
        if let chosen, let index = candidates.firstIndex(where: { prefix + $0.relativePath == chosen.path }) {
            candidates.insert(candidates.remove(at: index), at: 0)
        }
        guard let best = candidates.first else { throw CoreError.noPrograms(folder: folder.path) }
        return GameScan(folder: folder, onlyFile: nil, candidates: candidates, size: size, fileCount: count, suggestedName: name(for: best, folder: folder))
    }

    static func candidate(_ file: URL, relativePath: String, folderName: String) throws -> Candidate {
        let program = try WindowsProgram(url: file)
        let resources = ProgramResources(of: program)
        let role = ProgramNames.role(relativePath: relativePath)
        let megabytes = Double((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) / 1_000_000
        var score = switch role {
        case .game: 0.0
        case .tool: -50.0
        case .installer: -150.0
        case .support: -200.0
        }
        if program.graphics != nil { score += 40 }
        let base = (file.lastPathComponent as NSString).deletingPathExtension
        if ProgramNames.resemble(base, folderName) || resources.productName.map({ ProgramNames.resemble($0, folderName) }) == true { score += 25 }
        // Unreal Engine puts a small starter next to the real game.
        if base.lowercased().hasSuffix("-shipping") { score += 20 }
        score += min(15, max(0, log2(max(megabytes, 0.01) + 1) * 3))
        score -= 6 * Double(relativePath.split(separator: "/").count - 1)
        // Of two versions of a game, the 64-bit one has more methods to choose from.
        if program.bitness == .bits64 { score += 5 }
        if program.header.isDotNet { score -= 5 }
        return Candidate(program: program, relativePath: relativePath, role: role, resources: resources, score: score)
    }

    /// Games often keep their program in a folder such as `Binaries/Win64`.
    static func gameFolder(of program: URL, personal: PersonalFolders) -> URL {
        var folder = program.deletingLastPathComponent()
        while ProgramNames.binaryFolders.contains(folder.lastPathComponent.lowercased()) {
            let parent = folder.deletingLastPathComponent()
            if personal.isTooBroad(parent) { break }
            folder = parent
        }
        return folder
    }

    static func name(for candidate: Candidate, folder: URL?) -> String {
        let base = (candidate.program.name as NSString).deletingPathExtension
        let options = [candidate.resources.productName, folder?.lastPathComponent, base]
        return options.compactMap { $0.map(ProgramNames.tidy) }.first { !ProgramNames.isGeneric($0) } ?? ProgramNames.tidy(base)
    }
}

/// What the names of files say about them.
enum ProgramNames {
    static let binaryFolders: Set<String> = ["bin", "bin32", "bin64", "binaries", "win32", "win64", "wingdk", "x64", "x86", "system", "system32", "release", "retail"]
    private static let supportFolders = ["redist", "installer", "directx", "dotnet", "prerequisite", "support", "easyanticheat", "battleye", "physx"]
    private static let supportNames = ["unins", "crash", "bugreport", "errorreport", "reporter", "redist", "dxsetup", "dxwebsetup", "directx", "dotnet", "oalinst",
                                       "physx", "touchup", "cleanup", "activation", "subprocess", "webhelper", "cefprocess", "helper", "update", "register", "regfix", "anticheat", "battleye"]
    private static let toolNames = ["launcher", "config", "settings", "options", "server", "editor", "benchmark", "tool", "modmanager"]
    private static let genericNames: Set<String> = ["game", "games", "app", "application", "bin", "binaries", "files", "program", "launcher", "setup", "install",
                                                    "bootstrap packaged game", "unreal engine", "unity", "unity player", "new folder", "untitled folder"]

    static func role(relativePath: String) -> GameScan.Role {
        let parts = relativePath.lowercased().split(separator: "/").map(String.init)
        guard let file = parts.last else { return .support }
        let base = (file as NSString).deletingPathExtension
        if parts.dropLast().contains(where: { folder in supportFolders.contains { folder.contains($0) } }) { return .support }
        if supportNames.contains(where: base.contains) { return .support }
        if ["setup", "install", "installer"].contains(where: { base.hasPrefix($0) || base.hasSuffix($0) }) || base == "autorun" { return .installer }
        return toolNames.contains(where: base.contains) ? .tool : .game
    }

    /// Whether a program's name and a folder's are about the same thing, as with
    /// `witcher3.exe` in `The Witcher 3`, or initials as with `sh2pc.exe` in `Silent Hill 2`.
    static func resemble(_ name: String, _ folder: String) -> Bool {
        let words = self.words(folder), squashed = words.joined(), short = self.words(name).joined()
        guard short.count >= 2, !squashed.isEmpty else { return false }
        if squashed.contains(short) || (squashed.count >= 3 && short.contains(squashed)) { return true }
        let initials = words.map { Int($0) != nil ? $0 : String($0.prefix(1)) }.joined()
        return initials.count >= 3 && short.hasPrefix(initials)
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func tidy(_ name: String) -> String {
        var result = name.replacing(/[™®©]|\((?:TM|R|C)\)/, with: "").replacing("_", with: " ")
        result = String(result.map { character in character.unicodeScalars.contains { $0.properties.generalCategory == .control } ? " " : character })
        return String(result.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(80)).trimmingCharacters(in: .whitespaces)
    }

    static func isGeneric(_ name: String) -> Bool { name.count < 2 || name.contains("\u{FFFD}") || genericNames.contains(name.lowercased()) }

    /// A folder name that Windows accepts and that old games can handle, which is
    /// why it sticks to ASCII.
    static func folderName(for name: String) -> String {
        let latin = tidy(name).applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? name
        let kept = latin.filter { $0.isASCII && ($0.isLetter || $0.isNumber || " -_.()&+'".contains($0)) }
        let result = kept.split(separator: " ").joined(separator: " ").prefix(60).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        let reserved = result.uppercased().wholeMatch(of: /(CON|PRN|AUX|NUL|COM\d|LPT\d)(\..*)?/) != nil
        return result.isEmpty || reserved ? "Game" : result
    }
}

/// Folders that hold a person's other files, which is too much to copy into a
/// bottle or to show to a sandboxed program.
struct PersonalFolders {
    private let home: [String]

    init(home: URL) {
        let real = realpath(home.path, nil)
        defer { free(real) }
        self.home = URL(filePath: real.map { String(cString: $0) } ?? home.path).pathComponents
    }

    /// For showing a folder to a sandboxed program.
    func holdsPersonalFiles(_ folder: URL) -> Bool {
        let parts = folder.pathComponents
        let personal = ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public"]
        return home.starts(with: parts) || personal.contains { parts == home + [$0] }
    }

    /// For treating a folder as one game.
    func isTooBroad(_ folder: URL) -> Bool {
        let parts = folder.pathComponents
        return holdsPersonalFiles(folder) || ["Applications", "Library", "System", "Users", "private", "tmp", "Volumes"].contains { parts == ["/", $0] }
            || (parts.count == 3 && parts[1] == "Volumes")
    }

    /// For a helper, which can read its whole folder and send it away.
    func isTooBroadForHelper(_ folder: URL) -> Bool {
        // What is directly in the Library are the folders that all apps share.
        isTooBroad(folder) || folder.pathComponents == ["/", "private", "tmp"] || folder.deletingLastPathComponent().pathComponents == home + ["Library"]
    }
}
