import Foundation

/// A folder on the Mac that programs in a bottle see as a drive, such as `D:`.
///
/// The bottle's settings decide which folders there are. Nothing in the bottle does:
/// programs can change its links and registry, so those are put right before each start.
public struct BottleFolder: Codable, Hashable, Sendable, Identifiable {
    /// One capital letter from D to Y. Windows itself is on C:, Wine's Z: is the whole
    /// Mac, and A: and B: are for floppy disks.
    public var letter: String
    /// The folder on the Mac, without links in it.
    public var path: String
    /// Made along with a game, not by a person. It goes when its last game moves away.
    public internal(set) var isAutomatic = false

    public init(letter: String, path: String) {
        self.letter = letter
        self.path = path
    }

    init(letter: String, path: String, isAutomatic: Bool) {
        self.init(letter: letter, path: path)
        self.isAutomatic = isAutomatic
    }

    private enum CodingKeys: String, CodingKey { case letter, path, isAutomatic }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        letter = try c.decode(String.self, forKey: .letter)
        path = try c.decode(String.self, forKey: .path)
        isAutomatic = try c.decodeIfPresent(Bool.self, forKey: .isAutomatic) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(letter, forKey: .letter)
        try c.encode(path, forKey: .path)
        if isAutomatic { try c.encode(true, forKey: .isAutomatic) }
    }

    public static let letters = "DEFGHIJKLMNOPQRSTUVWXY".map(String.init)

    public var id: String { letter }
    /// How a path in this folder looks on its drive.
    func windowsPath(of path: String) -> String { windowsPath + path.dropFirst(self.path.count).drop { $0 == "/" }.replacing("/", with: "\\") }
    public var url: URL { URL(filePath: path, directoryHint: .isDirectory) }
    /// Such as `D:\`.
    public var windowsPath: String { letter + ":\\" }

    /// Looks at the disk, which can take a while on a slow one. macOS may also ask the
    /// person first whether we may read it, so don't do this on the main thread.
    public var state: BottleFolderState {
        let folder = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else {
            if errno == EPERM || errno == EACCES { return .notAllowed }
            let parts = url.pathComponents
            if parts.count > 2, parts[1] == "Volumes", access("/Volumes/" + parts[2], F_OK) != 0 { return .diskNotConnected(name: parts[2]) }
            return .missing
        }
        defer { close(folder) }
        let real = FolderRules.path(of: folder)
        // The person chose one place. A link would send programs to another.
        guard real == path else { return .leadsElsewhere(real ?? "somewhere else") }
        return access(path, W_OK) == 0 ? .ready : .readOnly
    }

    /// What programs can use, or nil if the folder isn't there.
    public var freeSpace: Int64? {
        guard state.isUsable else { return nil }
        return CopyEstimate(from: url, size: 0, to: url).available
    }

    func contains(_ item: URL) -> Bool { FolderRules.contains(path, item.path) }

    func validate() throws {
        guard Self.letters.contains(letter) else {
            throw CoreError.invalidSetting(reason: "\"\(letter)\" can't be a folder's drive. Use one capital letter from D to Y")
        }
        guard FolderRules.isFullPath(path) else { throw CoreError.invalidSetting(reason: "\"\(path)\" isn't the full path of a folder") }
    }
}

public enum BottleFolderState: Hashable, Sendable {
    case ready
    /// Games in it can be played, but not installed or updated.
    case readOnly
    case diskNotConnected(name: String)
    case missing
    /// Something put a link in its place.
    case leadsElsewhere(String)
    /// macOS or the folder's permissions keep us out.
    case notAllowed

    public var isUsable: Bool { self == .ready || self == .readOnly }

    /// What's wrong and what to do, or nil if all is well. Without a period at the end.
    public var problem: String? {
        switch self {
        case .ready: nil
        case .readOnly: "it can't be written to, so games in it can be played but not installed or updated"
        case .diskNotConnected(let name): "the disk \"\(name)\" isn't connected"
        case .missing: "the folder isn't there. It was moved, renamed or deleted, or its disk isn't connected"
        case .leadsElsewhere(let path): "it now leads to \(path). If that's right, choose that folder instead"
        case .notAllowed: "macOS doesn't let BrokeMyArm open it. Allow it in System Settings, under Privacy & Security, Files & Folders"
        }
    }
}

/// Something to know about a folder before using it. None of these is an error.
public enum FolderNote: Hashable, Sendable {
    case holdsFiles
    /// Bottles that use the same folder, one around it or one in it.
    case shared(bottles: [String])
    case readOnly(isWindowsDisk: Bool)
    case networkDisk
    /// exFAT and FAT disks.
    case hiddenFiles(format: String)
    case noBigFiles

    public var message: String {
        switch self {
        case .holdsFiles: "There are files in this folder already. Programs in the bottle can change and delete all of them."
        case .shared(let bottles): "Also used by \(bottles.map { "\"\($0)\"" }.joined(separator: ", ")). Don't run a launcher that manages this folder in two bottles at once."
        case .readOnly(isWindowsDisk: true): "This disk has the Windows format NTFS, which macOS can only read. Games on it can be played, but not installed or updated."
        case .readOnly(isWindowsDisk: false): "This folder can't be written to. Games in it can be played, but not installed or updated."
        case .networkDisk: "This is a network disk. Launchers usually refuse to install games on one, and games start slowly from it."
        case .hiddenFiles(let format): "This disk has the format \(format). macOS adds hidden files to those, with names that start with \"._\", and a few games stumble over them. APFS works best."
        case .noBigFiles: "This disk can't hold files of 4 GB or more, which many games have."
        }
    }
}

/// Which folders can be a drive. Programs may change everything in one, so it can't
/// hold a person's other files, or anything that decides what runs next.
struct FolderRules {
    let home: URL
    let bottles: URL
    /// Engines, and the folders they are really in.
    let engines: [URL]
    /// Where the programs are that run beside bottles. See `PortHelper`.
    var helpers: [String] = []

    /// The one path that macOS itself uses for an open folder. Unlike `realpath`, this
    /// also sees through `/System/Volumes/Data`, a second way to write most paths.
    static func path(of folder: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        return fcntl(folder, F_GETPATH, &buffer) == 0 ? String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self) : nil
    }

    /// Whether a text can be a path as macOS writes it.
    static func isFullPath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.count > 1 && !path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().contains { ["", ".", ".."].contains($0) }
            && !path.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    static func realFolder(_ url: URL) throws -> String {
        let folder = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else {
            switch errno {
            case ENOENT: throw CoreError.folderNotAllowed(path: url.path, reason: "there is no such folder")
            case ENOTDIR: throw CoreError.folderNotAllowed(path: url.path, reason: "it isn't a folder")
            case EPERM, EACCES: throw CoreError.folderNotAllowed(path: url.path, reason: BottleFolderState.notAllowed.problem!)
            default: throw CoreError.fileProblem(action: "open", path: url.path, reason: posixReason())
            }
        }
        defer { close(folder) }
        guard let path = path(of: folder) else { throw CoreError.fileProblem(action: "open", path: url.path, reason: posixReason()) }
        return path
    }

    static func contains(_ folder: String, _ item: String) -> Bool {
        item == folder || item.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    static func overlap(_ a: String, _ b: String) -> Bool { contains(a, b) || contains(b, a) }

    /// - Parameter path: From `realFolder`.
    func check(_ path: String) throws {
        func refuse(_ reason: String) -> CoreError { .folderNotAllowed(path: path, reason: reason) }
        func real(_ url: URL) -> String { (try? Self.realFolder(url)) ?? url.path }
        let parts = path.split(separator: "/").map(String.init), home = real(home)
        let first = parts.first ?? ""

        var disk = statfs()
        let isDisk = statfs(path, &disk) == 0 && withUnsafeBytes(of: disk.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } == path
        if parts.isEmpty || isDisk || (first == "Volumes" && parts.count < 3) {
            throw refuse("it's a whole disk. Make a folder for games on it, and choose that")
        }
        if Self.contains(path, home) { throw refuse("your home folder is in it. Make a folder for games, and choose that") }
        if PersonalFolders(home: URL(filePath: home)).holdsPersonalFiles(URL(filePath: path)) || (first == "Users" && parts.count < 3) {
            throw refuse("it holds your other files. Make a folder for games in it, and choose that")
        }

        // Before the rules for the Library, because both are in there.
        let bottles = real(bottles)
        if Self.contains(path, bottles) { throw refuse("BrokeMyArm keeps its bottles in it") }
        if Self.contains(bottles, path) { throw refuse("it's in a bottle. Programs in that bottle can use it already, and it would be deleted with the bottle") }
        if engines.contains(where: { Self.overlap(real($0), path) }) { throw refuse("BrokeMyArm keeps its engines there") }
        if Self.contains(path, real(Bundle.main.bundleURL)) { throw refuse("BrokeMyArm itself is in it") }
        if let helper = helpers.first(where: { Self.overlap($0, path) }) { throw refuse("a program that runs beside a game is in \(helper), and Windows programs could change it") }

        let isOurs = Self.contains(home + "/Library/Caches/brokemyarm", path)
        let isTemporary = first == "private" && ((parts.count > 2 && parts[1] == "tmp") || (parts.count > 3 && parts[1...2] == ["var", "folders"]))
        let belongsToMac = !["Users", "Volumes"].contains(first) && !isTemporary && (first == "private" || Self.systemFolders.contains(first))
        let inHome = Self.contains(home, path) ? path.dropFirst(home.count + 1) : ""
        if belongsToMac || (!isOurs && Self.contains(home + "/Library", path)) || inHome.hasPrefix(".") || parts.contains(where: { $0.lowercased().hasSuffix(".app") }) {
            throw refuse("it belongs to macOS or to an app. Make a folder for games somewhere else, and choose that")
        }
    }

    private static let systemFolders: Set<String> = ["Applications", "Library", "System", "bin", "cores", "dev", "etc", "opt", "sbin", "usr"]

    /// What there is to know about a folder, apart from who else uses it.
    static func notes(_ path: String) -> [FolderNote] {
        var result: [FolderNote] = []
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        if names.contains(where: { !$0.hasPrefix(".") }) { result.append(.holdsFiles) }
        var disk = statfs()
        guard statfs(path, &disk) == 0 else { return result }
        let format = withUnsafeBytes(of: disk.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        if access(path, W_OK) != 0 { result.append(.readOnly(isWindowsDisk: format.hasPrefix("ntfs"))) }
        if disk.f_flags & UInt32(MNT_LOCAL) == 0 { result.append(.networkDisk) }
        if format == "exfat" || format == "msdos" { result.append(.hiddenFiles(format: format == "exfat" ? "exFAT" : "FAT")) }
        if format == "msdos" { result.append(.noBigFiles) }
        return result
    }
}

extension BottleStore {
    var folderRules: FolderRules {
        FolderRules(home: FileManager.default.homeDirectoryForCurrentUser, bottles: directory, engines: [engines.directory] + engines.all().map(\.directory),
                    helpers: ((try? list())?.bottles ?? []).compactMap { $0.settings.ports?.helper?.folder })
    }

    /// The path that macOS itself uses for a folder, without links in it. Throws if
    /// there's no folder to open.
    public static func realFolderPath(_ folder: URL) throws -> String { try FolderRules.realFolder(folder) }

    /// Things worth telling the person about a folder before they use it for a bottle.
    /// Throws if it can't be a drive at all.
    /// - Parameter id: Nil for a bottle that doesn't exist yet.
    public func folderNotes(_ folder: URL, for id: Bottle.ID? = nil) throws -> [FolderNote] {
        let path = try FolderRules.realFolder(folder)
        try folderRules.check(path)
        let others = try list().bottles.filter { bottle in bottle.id != id && bottle.settings.folders.contains { FolderRules.overlap($0.path, path) } }
        return FolderRules.notes(path) + (others.isEmpty ? [] : [.shared(bottles: others.map(\.name))])
    }

    /// Shows a folder to the programs in a bottle as a drive that they may change.
    /// Nothing in the folder is touched. The bottle has to be stopped, because Wine
    /// looks for drives when it starts.
    ///
    /// - Parameter letter: From D to Y. Nil for the first one that's free.
    /// - Returns: The folder, or the one that was there if the bottle has it already.
    @concurrent
    @discardableResult
    public func addFolder(_ folder: URL, to id: Bottle.ID, letter: String? = nil) async throws -> BottleFolder {
        let path = try FolderRules.realFolder(folder), letter = letter?.uppercased()
        if let same = try bottle(id).settings.folders.first(where: { $0.path == path }), letter == nil || letter == same.letter {
            // Now it's the person's, so it stays when its games go.
            if same.isAutomatic { _ = try await updateSettings(id) { settings in settings.folders = settings.folders.map { BottleFolder(letter: $0.letter, path: $0.path, isAutomatic: $0.isAutomatic && $0 != same) } } }
            return BottleFolder(letter: same.letter, path: same.path)
        }
        return try await changeFolders(id) { bottle in
            try check(path, for: bottle, replacing: nil)
            let taken = Set(bottle.settings.folders.map(\.letter))
            guard let free = letter ?? BottleFolder.letters.first(where: { !taken.contains($0) }) else {
                throw CoreError.invalidSetting(reason: "every drive letter of \"\(bottle.name)\" is taken")
            }
            if taken.contains(free) { throw CoreError.invalidSetting(reason: "\"\(bottle.name)\" already has a drive \(free):") }
            let new = BottleFolder(letter: free, path: path)
            return (bottle.settings.folders + [new], new)
        }
    }

    /// Points a drive at another folder, for example after someone moved it. Programs
    /// and games keep finding their files under the same letter.
    @concurrent
    @discardableResult
    public func changeFolder(_ letter: String, of id: Bottle.ID, to folder: URL) async throws -> BottleFolder {
        let path = try FolderRules.realFolder(folder)
        return try await changeFolders(id) { bottle in
            let old = try bottle.folder(letter), new = BottleFolder(letter: old.letter, path: path)
            try check(path, for: bottle, replacing: old)
            return (bottle.settings.folders.map { $0 == old ? new : $0 }, new)
        }
    }

    /// Takes a drive out of a bottle. The folder and everything in it stay on the Mac.
    @concurrent
    public func removeFolder(_ letter: String, from id: Bottle.ID) async throws {
        _ = try await changeFolders(id) { bottle in
            let folder = try bottle.folder(letter)
            let games = bottle.settings.games.filter { $0.program.uppercased().hasPrefix(folder.windowsPath) }
            guard games.isEmpty else { throw CoreError.folderInUse(letter: folder.letter, games: games.map(\.name)) }
            return (bottle.settings.folders.filter { $0 != folder }, folder)
        }
    }

    private func changeFolders(_ id: Bottle.ID, _ change: (Bottle) throws -> (folders: [BottleFolder], result: BottleFolder)) async throws -> BottleFolder {
        let (_, lock) = try await lock(id)
        defer { lock.release() }
        // Say what's wrong with the folder before asking anyone to stop a game.
        _ = try change(bottle(id))
        // Wine's server stays for a few seconds after the last program ends.
        _ = try await sessions.waitUntilStopped(paths(id), timeout: .seconds(6))
        let bottle = try bottle(id)
        try requireStopped(id, name: bottle.name, action: "change the folders of")
        let (folders, result) = try change(bottle)
        try save(id) { $0.folders = folders }
        return result
    }

    private func check(_ path: String, for bottle: Bottle, replacing old: BottleFolder?) throws {
        try folderRules.check(path)
        // One in another would let a sandboxed program swap the inner one for a link.
        if let other = bottle.settings.folders.first(where: { $0 != old && FolderRules.overlap($0.path, path) }) {
            throw CoreError.folderNotAllowed(path: path, reason: other.path == path ? "it's already drive \(other.letter): of \"\(bottle.name)\""
                : "it overlaps with \(other.path), which is drive \(other.letter): of \"\(bottle.name)\"")
        }
        try checkSharing([path], sandbox: bottle.settings.sandboxLevel, except: bottle.id)
    }

    /// A sandboxed program could change a game in a shared folder, and a bottle without
    /// the sandbox would then run it with access to everything. One with internet could
    /// send away what a bottle without it keeps there.
    func checkSharing(_ paths: [String], sandbox: SandboxLevel, except id: Bottle.ID?) throws {
        guard !paths.isEmpty else { return }
        for other in try list().bottles where other.id != id && other.settings.sandboxLevel != sandbox {
            for folder in other.settings.folders {
                guard let path = paths.first(where: { FolderRules.overlap($0, folder.path) }) else { continue }
                throw CoreError.folderSharedAcrossSandbox(path: path, bottle: other.name, sandbox: other.settings.sandboxLevel)
            }
        }
    }
}

extension BottleStore {
    /// Nothing that a sandboxed program could have made or changed may run with access to
    /// more than it had: not from its bottle, and not from a folder that it may write to.
    func checkOrigin(_ files: [URL], sandbox: SandboxLevel, except id: Bottle.ID) throws {
        for other in try list().bottles where other.id != id && other.settings.sandboxLevel < sandbox {
            for folder in [other.paths.directory.path] + other.settings.folders.map(\.path) {
                guard let file = files.first(where: { FolderRules.contains(folder, $0.path) }) else { continue }
                throw CoreError.folderSharedAcrossSandbox(path: file.path, bottle: other.name, sandbox: other.settings.sandboxLevel)
            }
        }
    }
}

extension Bottle {
    func folder(_ letter: String) throws -> BottleFolder {
        let letter = letter.uppercased().replacing(":", with: "").replacing("\\", with: "")
        guard let folder = settings.folders.first(where: { $0.letter == letter }) else { throw CoreError.driveNotFound(letter: letter) }
        return folder
    }

    /// Where a Windows path is on the Mac, on `C:` or in one of the bottle's folders.
    /// Nil for other drives. The file doesn't have to exist, and a program may have put
    /// a link on the way to it.
    public func macURL(windowsPath: String) -> URL? { paths.macURL(windowsPath: windowsPath, folders: settings.folders) }

    /// How programs in the bottle see a file: on `C:`, then in one of the bottle's
    /// folders, and otherwise on `Z:`, which is the whole Mac.
    public func windowsPath(_ url: URL) -> String { paths.windowsPath(url, folders: settings.folders) }
}

extension BottlePaths {
    func windowsPath(_ url: URL, folders: [BottleFolder] = []) -> String {
        func path(_ drive: String, in root: String) -> String? {
            guard FolderRules.contains(root, url.path) else { return nil }
            return drive + ":\\" + url.path.dropFirst(root.count).drop { $0 == "/" }.replacing("/", with: "\\")
        }
        return path("C", in: driveC.path) ?? folders.lazy.compactMap { path($0.letter, in: $0.path) }.first
            ?? "Z:" + url.path.replacing("/", with: "\\")
    }

    /// Where a drive is on the Mac, by its capital letter.
    func root(_ letter: String, folders: [BottleFolder]) -> String? {
        letter == "C" ? driveC.path : folders.first { $0.letter == letter }?.path
    }

    func macURL(windowsPath: String, folders: [BottleFolder] = []) -> URL? {
        let windowsPath = WindowsLink.follow(windowsPath) { root($0, folders: folders) }
        guard let match = windowsPath.wholeMatch(of: /([A-Za-z]):(?:[\\\/](.*))?/) else { return nil }
        let letter = match.1.uppercased()
        guard let root = letter == "C" ? driveC : folders.first(where: { $0.letter == letter })?.url else { return nil }
        let parts = (match.2 ?? "").split(whereSeparator: { $0 == "\\" || $0 == "/" })
        guard !parts.contains("..") else { return nil }
        return parts.reduce(root) { $0.appending(path: String($1)) }
    }

    /// Makes Wine's drives match the settings. The caller holds the bottle's lock.
    ///
    /// Wine finds a drive as a link in `dosdevices`, and its type in the registry.
    /// Programs can change both, and so does Wine: it gives each removable disk that it
    /// sees a free letter and calls it removable, which would stick to the letter.
    ///
    /// A folder that isn't there keeps its link. Without one, Wine could give the
    /// letter to another disk, and a launcher would take that for its own.
    ///
    /// - Parameter isRunning: Wine has its own copy of the registry then, and other
    ///   drives may be in use, so only the links of the folders are checked.
    func writeDrives(_ folders: [BottleFolder], isRunning: Bool) throws {
        let prefix = try DirectoryHandle.open(directory.path).open("data").open("prefix")
        if prefix.info("dosdevices") == nil { try prefix.makeDirectory("dosdevices") }
        let devices = try prefix.open("dosdevices")
        var missing = Dictionary(uniqueKeysWithValues: folders.map { ($0.letter.lowercased() + ":", $0.path) })
        for name in try devices.names() {
            // Such as "d:" for a folder and "d::" for the disk itself.
            guard name.wholeMatch(of: /[abd-yABD-Y]::?/) != nil else { continue }
            let wanted = missing[name]
            if let wanted, devices.linkTarget(name) == wanted {
                missing[name] = nil
            } else if wanted != nil || !isRunning {
                if devices.info(name).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true { try devices.removeTree(name) } else { try devices.removeFile(name) }
            }
        }
        for (name, path) in missing { try devices.makeLink(name, to: path) }

        let registry = "system.reg"
        guard !folders.isEmpty, !isRunning, let data = try prefix.read(registry, limit: 1 << 28) else { return }
        if let changed = Self.removeDriveTypes(folders.map(\.letter), from: data) { try prefix.replaceFile(registry, with: changed) }
    }

    /// Without a type, Wine takes a drive for a fixed disk, which is what launchers
    /// want. Nil if there's nothing to change.
    static func removeDriveTypes(_ letters: [String], from registry: Data) -> Data? {
        // Names in the registry ignore case.
        let names = letters.flatMap { [$0, $0.lowercased()] }.map { Data("\"\($0):\"=".utf8) }
        let title = Data(#"[Software\\Wine\\Drives]"#.utf8), newline = UInt8(ascii: "\n")
        var result = Data(), rest = registry[...], isChanged = false
        while let found = rest.range(of: title) {
            let end = rest.range(of: Data("\n[".utf8), in: found.upperBound..<rest.endIndex)?.lowerBound ?? rest.endIndex
            let lines = rest[found.upperBound..<end].split(separator: newline, omittingEmptySubsequences: false)
            let kept = lines.filter { line in !names.contains { line.starts(with: $0) } }
            if kept.count < lines.count { isChanged = true }
            result += rest[..<found.upperBound] + Data(kept.joined(separator: [newline]))
            rest = rest[end...]
        }
        return isChanged ? result + rest : nil
    }
}
