import Foundation

/// What we know about one game: which of its own settings matter here, and where it
/// keeps them. Read from `recipes/*/game.json`, so a new game needs no new code.
public struct GameRecipe: Decodable, Hashable, Sendable {
    public struct Setting: Decodable, Hashable, Sendable, Identifiable {
        public struct Value: Decodable, Hashable, Sendable {
            /// As it's written in the file.
            public let value: String
            public let label: String
        }

        public let section: String
        public let key: String
        public let label: String
        /// One sentence for someone who doesn't know what it does.
        public let explanation: String
        /// "Off" and "On", in this order, make a switch.
        public let values: [Value]
        public let recommended: String?

        public var id: String { "\(section)/\(key)" }
        public var isSwitch: Bool { values.map(\.label) == ["Off", "On"] }
        public func label(of value: String) -> String { values.first { $0.value == value }?.label ?? value }
    }

    /// The file names of the game's program, in any case.
    public let programs: [String]
    /// A text file with `[Section]` and `key=value` lines, relative to the Windows
    /// user's folder, with slashes.
    public let settingsFile: String
    public let settings: [Setting]

    private let version: Int

    init(data: Data) throws {
        self = try JSONDecoder().decode(GameRecipe.self, from: data)
        func fail(_ reason: String) -> CoreError { .invalidSetting(reason: "the recipe isn't right: \(reason)") }
        guard version == 1 else { throw fail("version \(version) isn't known") }
        guard !programs.isEmpty else { throw fail("it names no program") }
        guard settingsPath.count > 1, !settingsPath.contains(where: { ["", ".", ".."].contains($0) }), !settingsFile.contains("\\") else {
            throw fail("\"\(settingsFile)\" isn't a file in a folder of the Windows user")
        }
        guard Set(settings.map(\.id)).count == settings.count else { throw fail("a setting is listed twice") }
        for setting in settings {
            let texts = [setting.section, setting.key] + setting.values.map(\.value)
            guard texts.allSatisfy({ $0.utf8.allSatisfy { (0x20..<0x7f).contains($0) } }), !setting.section.isEmpty, !setting.key.isEmpty,
                  !setting.key.contains("="), !setting.key.hasPrefix("["), !setting.section.contains("]") else {
                throw fail("\(setting.id) can't be written to the file")
            }
            guard setting.values.count > 1 else { throw fail("\(setting.id) has nothing to choose from") }
            guard setting.recommended.map({ value in setting.values.contains { $0.value == value } }) ?? true else { throw fail("the recommended value of \(setting.id) isn't one of its values") }
        }
    }

    var settingsPath: [String] { settingsFile.split(separator: "/", omittingEmptySubsequences: false).map(String.init) }

    /// Finds a setting by its key or `Section/Key`, ignoring case.
    public func setting(named name: String) -> Setting? {
        settings.first { $0.id.caseInsensitiveCompare(name) == .orderedSame || $0.key.caseInsensitiveCompare(name) == .orderedSame }
    }
}

public struct RecipeStore: Sendable {
    public let recipes: [GameRecipe]
    public let launchers: [LauncherRecipe]

    /// - Parameter directory: Has one folder per game. A file that can't be read is left out.
    public init(directory: URL?) {
        let folders = directory.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
        func read<Recipe>(_ name: String, _ make: (Data) throws -> Recipe) -> [Recipe] {
            folders.sorted { $0.path < $1.path }.compactMap { folder in
                (try? Data(contentsOf: folder.appending(path: name))).flatMap { try? make($0) }
            }
        }
        recipes = read("game.json", GameRecipe.init(data:))
        launchers = read("launcher.json", LauncherRecipe.init(data:))
    }

    public func recipe(for game: Game) -> GameRecipe? {
        recipes.first { $0.programs.contains { $0.caseInsensitiveCompare(game.programName) == .orderedSame } }
    }
}

/// What a game's settings file says.
public struct GameSettingValues: Hashable, Sendable {
    /// False until the game has been played, or something has been set.
    public let fileExists: Bool
    /// By `GameRecipe.Setting.id`. Without the ones that aren't in the file.
    public var values: [String: String]

    /// The value that counts. A game without a file gets the recommended one when it starts.
    public func value(of setting: GameRecipe.Setting) -> String? { values[setting.id] ?? (fileExists ? nil : setting.recommended) }
}

extension BottleStore {
    /// Reads a game's own settings. The file belongs to the game, so it can hold anything.
    public func gameSettings(_ recipe: GameRecipe, in id: Bottle.ID) throws -> GameSettingValues {
        guard let (folder, name) = try settingsFolder(recipe, in: id, creating: false), let data = try folder.read(name, limit: Self.settingsLimit) else {
            return GameSettingValues(fileExists: false, values: [:])
        }
        let file = try IniFile(data, path: folder.child(name))
        let found = recipe.settings.compactMap { setting in file[setting.section, setting.key].map { (setting.id, $0) } }
        return GameSettingValues(fileExists: true, values: Dictionary(uniqueKeysWithValues: found))
    }

    /// Changes one of a game's own settings and nothing else in its file. The game
    /// has to be stopped, because it writes the file when it ends.
    @concurrent
    public func setGameSetting(_ setting: GameRecipe.Setting, of recipe: GameRecipe, to value: String, in id: Bottle.ID) async throws {
        guard setting.values.contains(where: { $0.value == value }) else {
            throw CoreError.invalidSetting(reason: "\(setting.label) can't be \"\(value)\"")
        }
        let (_, lock) = try await lock(id)
        defer { lock.release() }
        // Wine's server stays for a few seconds after the game ends.
        _ = try await sessions.waitUntilStopped(paths(id), timeout: .seconds(6))
        try requireStopped(id, name: bottle(id).name, action: "change a game's settings in")
        guard let (folder, name) = try settingsFolder(recipe, in: id, creating: true) else { return }
        var file = try IniFile(folder.read(name, limit: Self.settingsLimit) ?? Data(), path: folder.child(name))
        file[setting.section, setting.key] = value
        try folder.replaceFile(name, with: file.data)
    }

    /// Gives a game that has no settings yet the recommended ones. An existing file
    /// is never changed. The caller holds the bottle's lock.
    func writeRecommendedSettings(_ recipe: GameRecipe, in id: Bottle.ID) throws {
        let recommended = recipe.settings.filter { $0.recommended != nil }
        guard !recommended.isEmpty, let (folder, name) = try settingsFolder(recipe, in: id, creating: true), folder.info(name) == nil else { return }
        var file = try IniFile(Data(), path: folder.child(name))
        for setting in recommended { file[setting.section, setting.key] = setting.recommended }
        try folder.replaceFile(name, with: file.data)
    }

    private static let settingsLimit = 1 << 20

    /// The folder with the settings file. Programs in the bottle could have put links
    /// there, so none is followed. Nil if it doesn't exist.
    private func settingsFolder(_ recipe: GameRecipe, in id: Bottle.ID, creating: Bool) throws -> (DirectoryHandle, String)? {
        let users = try DirectoryHandle.open(paths(id).directory.path).open("data").open("prefix").open("drive_c").open("users")
        let me = NSUserName(), folders = recipe.settingsPath.dropLast(), name = recipe.settingsPath.last!
        // Wine names the folder after the Mac user. A bottle from another Mac has another name.
        let names = try users.names().filter { $0 != "Public" && users.info($0).map { $0.st_mode & S_IFMT == S_IFDIR } == true }.sorted { ($0 == me ? 0 : 1, $0) < ($1 == me ? 0 : 1, $1) }
        for user in names {
            if let folder = try Self.walk(folders, from: users.open(user), creating: false), folder.info(name) != nil { return (folder, name) }
        }
        guard creating, let user = names.first else { return nil }
        return try Self.walk(folders, from: users.open(user), creating: true).map { ($0, name) }
    }

    private static func walk(_ names: some Sequence<String>, from start: DirectoryHandle, creating: Bool) throws -> DirectoryHandle? {
        var folder = start
        for name in names {
            if folder.info(name) == nil {
                guard creating else { return nil }
                try folder.makeDirectory(name)
            }
            folder = try folder.open(name)
        }
        return folder
    }
}

/// Changes values in an INI file and keeps every other byte, whatever its encoding.
struct IniFile {
    var data: Data { Data(lines.joined()) }
    private var lines: [[UInt8]]

    init(_ data: Data, path: String) throws {
        guard !data.contains(0) else { throw CoreError.fileProblem(action: "read", path: path, reason: "it isn't a plain text file") }
        lines = Self.split([UInt8](data))
    }

    subscript(section: String, key: String) -> String? {
        get { find(section, key).line.map { String(decoding: Self.parts(lines[$0])!.value, as: UTF8.self) } }
        set {
            guard let newValue else { return }
            let value = [UInt8](newValue.utf8), found = find(section, key)
            if let index = found.line {
                let old = Self.parts(lines[index])!
                lines[index] = Array(old.before) + value + Array(old.after)
                return
            }
            let ending: [UInt8] = lines.isEmpty || lines[0].suffix(2) == [13, 10] ? [13, 10] : [10]
            let line = [UInt8](key.utf8) + [61] + value + ending
            let place = found.end ?? lines.count
            // The last line may lack its ending.
            if place > 0, lines[place - 1].last != 10 { lines[place - 1] += ending }
            lines.insert(contentsOf: found.end == nil ? [[UInt8]("[\(section)]".utf8) + ending, line] : [line], at: place)
        }
    }

    /// The line with the key, and the place after the last line with text in its section.
    private func find(_ section: String, _ key: String) -> (line: Int?, end: Int?) {
        var isInside = false, end: Int?
        for (index, line) in lines.enumerated() {
            let text = Self.trim(line[...])
            if text.first == 91, let close = text.firstIndex(of: 93) {
                // Windows only looks at the first section with a name.
                if end != nil { return (nil, end) }
                isInside = Self.same(Self.trim(text[(text.startIndex + 1)..<close]), section)
                if isInside { end = index + 1 }
            } else if isInside, !text.isEmpty {
                end = index + 1
                if let parts = Self.parts(line), Self.same(Self.trim(parts.key), key) { return (index, end) }
            }
        }
        return (nil, end)
    }

    /// Splits `key = value` so that the value can be replaced. Nil for a comment or anything else.
    private static func parts(_ line: [UInt8]) -> (key: ArraySlice<UInt8>, before: ArraySlice<UInt8>, value: ArraySlice<UInt8>, after: ArraySlice<UInt8>)? {
        guard trim(line[...]).first != 59, let equals = line.firstIndex(of: 61) else { return nil }
        let value = trim(line[(equals + 1)...])
        return (line[..<equals], line[..<value.startIndex], value, line[value.endIndex...])
    }

    private static func trim(_ text: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        let blank: Set<UInt8> = [9, 10, 13, 32]
        guard let first = text.firstIndex(where: { !blank.contains($0) }), let last = text.lastIndex(where: { !blank.contains($0) }) else {
            // Before the line's ending, so that a value can be put there.
            let end = text.firstIndex { $0 == 10 || $0 == 13 } ?? text.endIndex
            return text[end..<end]
        }
        return text[first...last]
    }

    private static func same(_ text: ArraySlice<UInt8>, _ name: String) -> Bool {
        String(decoding: text, as: UTF8.self).caseInsensitiveCompare(name) == .orderedSame
    }

    /// Lines with their endings.
    private static func split(_ bytes: [UInt8]) -> [[UInt8]] {
        var lines: [[UInt8]] = [], start = 0
        for (index, byte) in bytes.enumerated() where byte == 10 {
            lines.append(Array(bytes[start...index]))
            start = index + 1
        }
        if start < bytes.count { lines.append(Array(bytes[start...])) }
        return lines
    }
}
