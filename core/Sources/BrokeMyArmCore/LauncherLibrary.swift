import Foundation

/// A game that a launcher has installed or is downloading, as its own files say.
/// It isn't saved anywhere of ours: the launcher's list is the only one.
public struct LauncherGame: Identifiable, Hashable, Sendable {
    /// What the launcher calls it, such as `1262560`.
    public let id: String
    public let name: String
    /// A Windows path. It may not exist until something is downloaded.
    public let folder: String
    /// False while it's downloading for the first time.
    public let isInstalled: Bool
    /// Set while the launcher downloads or updates it, if the launcher says so.
    public let download: Download?
    /// In bytes, if the launcher says so.
    public let size: Int64?
    /// Nil if it hasn't been played, or the launcher doesn't say.
    public var lastPlayed: Date?

    public struct Download: Hashable, Sendable {
        public let done: Int64
        public let total: Int64
        public let isPaused: Bool
        public var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
    }
}

/// What a launcher's files say about its games.
public struct LauncherLibrary: Hashable, Sendable {
    /// By name.
    public var games: [LauncherGame] = []
    /// The folders that hold games, as Windows paths.
    public var folders: [String] = []
    /// Folders we can't read, such as those on a disk that isn't connected. Their
    /// games aren't in the list, but they aren't gone.
    public var missingFolders: [MissingFolder] = []

    public struct MissingFolder: Hashable, Sendable {
        /// A Windows path, also in `folders`.
        public let path: String
        /// What's wrong and what to do. Without a period at the end.
        public let problem: String
    }
}

/// Reads a launcher's list of games. Programs in the bottle can change every file
/// here, so nothing is taken for granted and no link inside a drive is followed.
struct LauncherLibraryReader {
    let library: LauncherRecipe.Library
    /// Where each drive is on the Mac, by its capital letter.
    private var drives: [String: URL]
    /// Why a drive can't be used, by its capital letter.
    private var problems: [String: String] = [:]
    /// Has the registry's files.
    private let prefix: URL

    /// Looks at each folder's disk, so don't call it on the main thread.
    init(library: LauncherRecipe.Library, driveC: URL, folders: [BottleFolder] = []) {
        self.library = library
        prefix = driveC.deletingLastPathComponent()
        drives = ["C": driveC]
        for folder in folders {
            let state = folder.state
            if state.isUsable { drives[folder.letter] = folder.url } else { problems[folder.letter] = state.problem }
        }
    }

    func read() throws -> LauncherLibrary {
        var result = switch library.format {
        case .steam: try steam()
        case .ea: try ea()
        case .epic: try epic()
        case .registry: try registry()
        }
        var seen: Set<String> = []
        result.games = result.games.filter { !library.hidden.contains($0.id) && seen.insert($0.id).inserted }
            .sorted { ($0.name.localizedLowercase, $0.id) < ($1.name.localizedLowercase, $1.id) }
        return result
    }

    // MARK: Steam

    private func steam() throws -> LauncherLibrary {
        var result = LauncherLibrary()
        guard let main = library.folder else { return result }
        var folders = [main], known: Set = [Self.comparable(main)]
        if let own = try open(main + #"\steamapps"#), let data = try own.read("libraryfolders.vdf", limit: Self.fileLimit),
           let list = KeyValues(data)?["libraryfolders"] {
            for (key, value) in list.entries where Int(key) != nil {
                // Older versions had the path itself in place of the group.
                let path = value["path"]?.text ?? value.text
                guard folders.count < Self.folderLimit else { break }
                if let path, Self.isPath(path), known.insert(Self.comparable(path)).inserted { folders.append(path) }
            }
        }
        for path in folders {
            result.folders.append(path)
            guard let folder = try? open(path + #"\steamapps"#) else {
                result.missingFolders.append(missing(path))
                continue
            }
            for name in try folder.names().sorted() where name.wholeMatch(of: /appmanifest_\d+\.acf/) != nil {
                guard let data = try? folder.read(name, limit: Self.fileLimit), let app = KeyValues(data)?["AppState"],
                      let game = Self.steamGame(app, folder: path) else { continue }
                result.games.append(game)
            }
        }
        return result
    }

    private static func steamGame(_ app: KeyValues, folder: String) -> LauncherGame? {
        guard let id = app["appid"]?.text, id.wholeMatch(of: /\d{1,20}/) != nil,
              let directory = app["installdir"]?.text, isPlainName(directory) else { return nil }
        func number(_ key: String) -> Int64 { max(0, app[key]?.text.flatMap { Int64($0) } ?? 0) }
        let flags = number("StateFlags")
        let isInstalled = flags & 4 != 0, isPaused = flags & 512 != 0
        // "Update required" doesn't count: Steam may not have started yet.
        let isBusy = flags & (256 | 1024 | 1 << 17 | 1 << 18 | 1 << 19 | 1 << 20 | 1 << 21) != 0
        let done = number("BytesDownloaded"), total = number("BytesToDownload")
        let download = isPaused || isBusy || (!isInstalled && total > 0) ? LauncherGame.Download(done: min(done, total), total: total, isPaused: isPaused) : nil
        let size = number("SizeOnDisk")
        return LauncherGame(id: id, name: cleanName(app["name"]?.text) ?? directory, folder: folder + #"\steamapps\common\"# + directory,
                            isInstalled: isInstalled, download: download, size: size > 0 ? size : nil,
                            lastPlayed: number("LastPlayed") > 0 ? Date(timeIntervalSince1970: TimeInterval(number("LastPlayed"))) : nil)
    }

    // MARK: EA app

    private func ea() throws -> LauncherLibrary {
        var result = LauncherLibrary()
        guard let main = library.folder else { return result }
        var folders = [main]
        if let chosen = try chosenFolder(), Self.comparable(chosen) != Self.comparable(main) { folders.append(chosen) }
        for path in folders {
            guard let folder = try? open(path) else {
                // The launcher makes its default folder with the first game.
                if path != main { result.missingFolders.append(missing(path)); result.folders.append(path) }
                continue
            }
            result.folders.append(path)
            for name in try folder.names().sorted().prefix(Self.folderLimit) where folder.info(name).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true {
                if let game = try? folder.open(name), let details = Self.eaGame(game) {
                    // How long the EA app takes to write this file isn't known, so a game
                    // that is still downloading may already be listed.
                    result.games.append(LauncherGame(id: details.id, name: details.name ?? name, folder: path + "\\" + name, isInstalled: true, download: nil, size: nil))
                }
            }
        }
        // The EA app also finds games elsewhere, such as in a folder that was chosen before.
        var known = Set(result.folders.map(Self.comparable)), listed = Set(result.games.map { Self.comparable($0.folder) })
        for key in try registryKeys() {
            guard let path = library.registry.flatMap({ key.texts[$0.folder.lowercased()] }), listed.insert(Self.comparable(path)).inserted else { continue }
            let folder = try? open(path), details = folder.flatMap(Self.eaGame)
            // Other programs are in this part of the registry too.
            if folder != nil && details == nil { continue }
            add(details?.id ?? "0", details?.name, in: path, size: nil, to: &result, &known) { _ in true }
        }
        return result
    }

    /// What a folder's own file says, if it's a game of the EA app.
    private static func eaGame(_ folder: DirectoryHandle) -> (id: String, name: String?)? {
        guard let data = try? folder.open("__Installer").read("installerdata.xml", limit: fileLimit), let details = InstallerData(data), !details.ids.isEmpty else { return nil }
        return (details.ids.joined(separator: ","), cleanName(details.name))
    }

    /// The folder that someone chose for games in the launcher's settings.
    private func chosenFolder() throws -> String? {
        guard let setting = library.folderSetting, let users = try open(#"C:\users"#) else { return nil }
        let parts = setting.file.split(separator: "/").map(String.init)
        for user in try users.names().sorted() where user != "Public" {
            guard var folder = try? users.open(user) else { continue }
            var isMissing = false
            for part in parts.dropLast() {
                guard let next = try? folder.open(part) else { isMissing = true; break }
                folder = next
            }
            guard !isMissing, let pattern = parts.last?.split(separator: "*", maxSplits: 1, omittingEmptySubsequences: false).map(String.init) else { continue }
            for name in try folder.names().sorted() where pattern.count == 1 ? name == pattern[0] : name.hasPrefix(pattern[0]) && name.hasSuffix(pattern[1]) {
                guard let data = try? folder.read(name, limit: Self.fileLimit) else { continue }
                for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                    let sides = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                    if sides.count == 2, sides[0] == setting.key, Self.isPath(sides[1]) {
                        return Self.trimmed(sides[1])
                    }
                }
            }
        }
        return nil
    }

    // MARK: Epic's launcher

    private func epic() throws -> LauncherLibrary {
        var result = LauncherLibrary()
        guard let main = library.folder, let folder = try open(main) else { return result }
        var known: Set<String> = []
        for name in try folder.names().filter({ $0.lowercased().hasSuffix(".item") }).sorted().prefix(Self.folderLimit) {
            // Epic's launcher sometimes leaves an empty file.
            guard let data = try? folder.read(name, limit: Self.fileLimit), let item = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let app = item["AppName"] as? String, let path = item["InstallLocation"] as? String else { continue }
            // Extras and Unreal Engine's plug-ins have files of their own.
            if let whole = item["MainGameAppName"] as? String, !whole.isEmpty, whole != app { continue }
            let kinds = item["AppCategories"] as? [String] ?? []
            if kinds.contains("addons") && !kinds.contains("addons/launchable") || kinds.contains("plugins") || kinds.contains("plugins/engine") { continue }
            let catalog = ["CatalogNamespace", "CatalogItemId"].compactMap { item[$0] as? String }.filter { !$0.isEmpty }
            add((catalog.count == 2 ? catalog + [app] : [app]).joined(separator: ":"), item["DisplayName"] as? String, in: path,
                size: (item["InstallSize"] as? NSNumber)?.int64Value, to: &result, &known) { _ in item["bIsIncompleteInstall"] as? Bool != true }
        }
        return result
    }

    // MARK: The registry

    /// The keys that `library.registry` names, one for each game.
    private func registryKeys() throws -> [WineRegistry.Key] {
        guard let match = library.registry?.key.wholeMatch(of: /HKEY_(CURRENT_USER|LOCAL_MACHINE)\\(.+)/) else { return [] }
        let isShared = match.1 == "LOCAL_MACHINE"
        var paths = [String(match.2)]
        // Where Wine puts what 32-bit programs write there, and most launchers are.
        if isShared, let rest = paths[0].wholeMatch(of: /(?i)software\\(.+)/)?.1 { paths.append(#"Software\Wow6432Node\"# + rest) }
        return try WineRegistry.keys(in: paths, file: isShared ? "system.reg" : "user.reg", of: DirectoryHandle.open(prefix.path)) ?? []
    }

    private func registry() throws -> LauncherLibrary {
        var result = LauncherLibrary()
        guard let games = library.registry else { return result }
        var known: Set<String> = []
        for key in try registryKeys() {
            guard let path = key.texts[games.folder.lowercased()] else { continue }
            if let part = games.partOf, key.texts[part.lowercased()]?.isEmpty == false { continue }
            var id = key.name
            if let place = games.id {
                guard let text = key.texts[place.value.lowercased()], let start = text.range(of: place.after)?.upperBound else { continue }
                id = String(text[start...].prefix { !$0.isWhitespace && $0 != "\"" })
            }
            add(id, games.name.flatMap { key.texts[$0.lowercased()] }, in: path, size: nil, to: &result, &known) { folder in
                guard let state = games.state, let data = try? folder.read(state.file, limit: Self.fileLimit) else { return true }
                return data.first == state.installed
            }
        }
        return result
    }

    // MARK: Helpers

    /// Adds a game that may be anywhere. One whose folder is gone was removed, unless
    /// it's on a disk that isn't connected.
    /// - Parameter known: The folders in `result`, so that finding one takes no time.
    private func add(_ id: String, _ name: String?, in path: String, size: Int64?, to result: inout LauncherLibrary, _ known: inout Set<String>, isInstalled: (DirectoryHandle) -> Bool) {
        guard LauncherRecipe.isID(id), result.games.count < Self.folderLimit, result.folders.count < Self.folderLimit, Self.isPath(path), !path.contains("\"") else { return }
        let path = Self.trimmed(path)
        guard path.utf8.count > 3, let last = path.split(separator: "\\").last.map(String.init), Self.isPlainName(last) else { return }
        var parent = String(path.dropLast(last.count + 1))
        if parent.count == 2 { parent += "\\" }
        if let folder = try? open(path) {
            if known.insert(Self.comparable(parent)).inserted { result.folders.append(parent) }
            result.games.append(LauncherGame(id: id, name: Self.cleanName(name) ?? last, folder: path, isInstalled: isInstalled(folder), download: nil,
                                             size: size.flatMap { $0 > 0 ? $0 : nil }))
        } else if drives[path.prefix(1).uppercased()] == nil, known.insert(Self.comparable(parent)).inserted {
            result.folders.append(parent)
            result.missingFolders.append(missing(parent))
        }
    }

    private static let fileLimit = 4 << 20, folderLimit = 1000

    private func missing(_ path: String) -> LauncherLibrary.MissingFolder {
        let drive = path.prefix(1).uppercased()
        let problem = problems[drive] ?? (drives[drive] == nil ? "drive \(drive): isn't one of this bottle's folders" : "the folder isn't there")
        return .init(path: path, problem: problem)
    }

    /// Opens a folder by its Windows path. Nil if it doesn't exist or its drive isn't known.
    func open(_ path: String) throws -> DirectoryHandle? {
        guard let match = path.wholeMatch(of: /([A-Za-z]):[\\\/](.*)/), let root = drives[match.1.uppercased()] else { return nil }
        let parts = match.2.split(whereSeparator: { "\\/".contains($0) }).map(String.init)
        guard parts.allSatisfy(Self.isPlainName), var folder = try? DirectoryHandle.open(root.path) else { return nil }
        for part in parts {
            guard folder.info(part) != nil else { return nil }
            folder = try folder.open(part)
        }
        return folder
    }

    /// Whether it's the name of one file or folder, and nothing more.
    private static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count < 256
            && !name.unicodeScalars.contains { "\\/:".unicodeScalars.contains($0) || $0.properties.generalCategory == .control }
    }

    private static func cleanName(_ name: String?) -> String? {
        let name = PlainText.clean(name ?? "", limit: 100).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// Whether it can be a folder on a drive. Paths are also shown and printed, even
    /// when there's nothing there.
    private static func isPath(_ path: String) -> Bool {
        path.utf8.count < 1000 && path.wholeMatch(of: /[A-Za-z]:[\\\/].*/) != nil
            && !path.unicodeScalars.contains { [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }
    }

    /// With backslashes, and none at the end.
    private static func trimmed(_ path: String) -> String {
        let path = path.replacing("/", with: "\\")
        return String(path.prefix(path.count - path.reversed().prefix { $0 == "\\" }.count))
    }

    /// The same for two paths of one folder.
    private static func comparable(_ path: String) -> String { trimmed(path).lowercased() }
}

/// Valve's text format: `"key" "value"` pairs, and groups in curly braces.
struct KeyValues: Hashable {
    enum Value: Hashable {
        case text(String)
        case group([Entry])
    }
    struct Entry: Hashable {
        let key: String
        let value: KeyValues
    }
    let value: Value

    var text: String? { if case .text(let text) = value { text } else { nil } }
    var entries: [(key: String, value: KeyValues)] { if case .group(let entries) = value { entries.map { ($0.key, $0.value) } } else { [] } }
    /// Keys ignore case, as in Steam.
    subscript(key: String) -> KeyValues? { entries.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value }

    private init(_ value: Value) { self.value = value }

    /// Nil for anything that isn't complete, such as a file that is being written.
    init?(_ data: Data) {
        let bytes = [UInt8](data)
        var position = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        // The groups that are open, each with the key it will get.
        var stack: [(key: String, entries: [Entry])] = [("", [])]
        var key: String?
        while position < bytes.count {
            let byte = bytes[position]
            switch byte {
            case 9, 10, 13, 32:
                position += 1
            case UInt8(ascii: "/") where position + 1 < bytes.count && bytes[position + 1] == UInt8(ascii: "/"):
                while position < bytes.count, bytes[position] != 10 { position += 1 }
            case UInt8(ascii: "{"):
                guard let name = key, stack.count < 32 else { return nil }
                stack.append((name, []))
                key = nil
                position += 1
            case UInt8(ascii: "}"):
                guard key == nil, stack.count > 1, let group = stack.popLast() else { return nil }
                stack[stack.count - 1].entries.append(Entry(key: group.key, value: KeyValues(.group(group.entries))))
                position += 1
            default:
                var text: [UInt8] = []
                if byte == UInt8(ascii: "\"") {
                    position += 1
                    while true {
                        guard position < bytes.count else { return nil }
                        if bytes[position] == UInt8(ascii: "\"") { break }
                        if bytes[position] == UInt8(ascii: "\\"), position + 1 < bytes.count {
                            position += 1
                            switch bytes[position] {
                            case UInt8(ascii: "n"): text.append(10)
                            case UInt8(ascii: "t"): text.append(9)
                            default: text.append(bytes[position])
                            }
                        } else {
                            text.append(bytes[position])
                        }
                        position += 1
                    }
                    position += 1
                } else {
                    while position < bytes.count, !" \t\r\n\"{}".utf8.contains(bytes[position]) {
                        text.append(bytes[position])
                        position += 1
                    }
                }
                let word = String(decoding: text, as: UTF8.self)
                if let name = key {
                    stack[stack.count - 1].entries.append(Entry(key: name, value: KeyValues(.text(word))))
                    key = nil
                } else {
                    key = word
                }
            }
        }
        guard stack.count == 1, key == nil else { return nil }
        value = .group(stack[0].entries)
    }
}

/// The part of `__Installer/installerdata.xml` that says which game a folder holds.
private final class InstallerData: NSObject, XMLParserDelegate {
    private(set) var ids: [String] = []
    private var titles: [(language: String, text: String)] = []
    private var element = "", language = "", text = ""

    /// English if there is one, because that's what the file usually has.
    var name: String? { (titles.first { $0.language.hasPrefix("en") } ?? titles.first)?.text }

    init?(_ data: Data) {
        super.init()
        let parser = XMLParser(data: data)
        // Never fetch anything that the file mentions.
        parser.shouldResolveExternalEntities = false
        parser.delegate = self
        guard parser.parse() else { return nil }
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        element = name
        text = ""
        // `<gameTitle locale>` in new files, `<localeInfo locale><title>` in old ones.
        if let locale = attributes["locale"] { language = locale }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { if text.count < 1000 { text += string } }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard name == element else { return }
        element = ""
        let found = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !found.isEmpty else { return }
        switch name {
        case "contentID": if ids.count < 5, found.wholeMatch(of: /[A-Za-z0-9._:-]{1,50}/) != nil { ids.append(found) }
        case "gameTitle", "title": if titles.count < 100 { titles.append((language, found)) }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        // A small file can grow without end this way, and real ones have none.
        parser.abortParsing()
    }
}
