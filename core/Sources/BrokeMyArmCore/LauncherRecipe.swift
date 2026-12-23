import Foundation

/// What we know about one game launcher, such as Steam: where people get it, what
/// it needs, how to start a game with it, and where it lists its games. Read from
/// `recipes/*/launcher.json`, so a new launcher needs no new code.
public struct LauncherRecipe: Decodable, Hashable, Sendable, Identifiable {
    public struct Installer: Decodable, Hashable, Sendable {
        /// What the file is called when it comes from the official page. One `*` stands
        /// for a part that changes, such as a version.
        public let fileNames: [String]
        public let arguments: [String]

        /// Browsers rename a second download to "Setup (1).exe".
        public func matches(_ file: URL) -> Bool {
            let name = (file.lastPathComponent as NSString).deletingPathExtension.replacing(/\ ?\(\d+\)$/, with: "")
            return fileNames.contains { LauncherRecipe.matches(name.lowercased(), pattern: ($0 as NSString).deletingPathExtension.lowercased()) }
        }
    }

    /// Where a launcher keeps the list of its games.
    public struct Library: Decodable, Hashable, Sendable {
        public enum Format: String, Decodable, Sendable {
            /// `folder` is Steam's own. Its `steamapps/libraryfolders.vdf` lists the
            /// folders with games, and each has one `appmanifest_ID.acf` per game.
            case steam
            /// `folder` has one folder per game, with `__Installer/installerdata.xml`.
            /// `registry` may say where there are more.
            case ea
            /// `folder` has one JSON file per game, `*.item`, as in Epic's launcher.
            case epic
            /// The bottle's registry has one key per game. `registry` says where.
            case registry
        }
        public struct Setting: Decodable, Hashable, Sendable {
            /// Relative to the Windows user's folder, with slashes. The file's name
            /// may contain one `*`.
            public let file: String
            /// In a line with `key=value`.
            public let key: String
        }

        /// Where the games are in the registry, and which values say what.
        public struct Registry: Decodable, Hashable, Sendable {
            /// Has one key per game. In `HKEY_LOCAL_MACHINE\Software`, the part for
            /// 32-bit programs is searched as well.
            public let key: String
            /// The value with the game's folder. Without one, a key isn't a game.
            public let folder: String
            /// The value with its name. The name of its folder if there is none.
            public let name: String?
            /// Where the game's ID is. If nil, it's the name of the key.
            public let id: ID?
            /// A value that only an extra has, such as the game that it belongs to.
            public let partOf: String?
            /// A file in the game's folder that tells whether it's all there.
            public let state: State?

            /// The ID is the word that follows `after` in this value.
            public struct ID: Decodable, Hashable, Sendable {
                public let value: String
                public let after: String
            }
            /// Once the game is installed, `file` starts with the byte `installed`.
            /// A game without the file counts as installed.
            public struct State: Decodable, Hashable, Sendable {
                public let file: String
                public let installed: UInt8
            }
        }

        public let format: Format
        /// Nil only for the format `registry`.
        public let folder: String?
        /// Nil for the formats `steam` and `epic`.
        public let registry: Registry?
        /// Where the launcher writes down a folder that someone chose instead.
        public let folderSetting: Setting?
        /// IDs of entries that aren't games.
        public let hidden: [String]
        /// What `{id}` has to be for a game, where that isn't the ID in the list. An ID
        /// may have a language at its end, such as `_enus`, that isn't in here.
        public let ids: [String: String]

        init(format: Format, folder: String? = nil, registry: Registry? = nil, folderSetting: Setting? = nil, hidden: [String] = [], ids: [String: String] = [:]) {
            self.format = format
            self.folder = folder
            self.registry = registry
            self.folderSetting = folderSetting
            self.hidden = hidden
            self.ids = ids
        }
    }

    public struct RegistryValue: Decodable, Hashable, Sendable {
        /// Such as `HKEY_CURRENT_USER\Software\Name`.
        public let key: String
        public let name: String
        public let data: Data

        public enum Data: Hashable, Sendable {
            case text(String)
            case number(UInt32)
        }
    }

    /// Saved in the settings of a bottle that has this launcher. Also the folder's name.
    public let id: String
    public let name: String
    /// The official page where a person downloads the installer. We never do that for them.
    public let page: URL
    public let installer: Installer
    /// Where the launcher's program is once it's installed. The first one that exists counts.
    public let programs: [String]
    /// The file names of everything that belongs to the launcher itself, such as its
    /// browser. While a game is in front, the engine runs these on the small cores.
    public let ownPrograms: [String]
    /// For every start.
    public let arguments: [String]
    /// Starts a game, with `{id}` for the game's ID, `{urlID}` for the same with `%3A` and
    /// so on, and `{folder}` for its folder. The launcher starts first if it has to.
    public let playArguments: [String]
    /// Asks a running launcher to end. Nil if there is no known way.
    public let quitArguments: [String]?
    public let library: Library
    /// Switches for a launcher's built-in browser, by the file name of its program.
    /// The engine adds them, because launchers don't let us. See docs/launchers.md.
    public let browserArguments: [String: String]
    public let dllOverrides: [String: DLLOverride]
    public let environment: [String: String]
    public let registry: [RegistryValue]
    /// Whether someone has installed the real one in the sandbox with internet, signed in
    /// and played a game with it.
    public let worksInSandbox: Bool
    /// For the choice of what a launcher can reach. Nil if it's known to work in the sandbox.
    public var sandboxNote: String? { worksInSandbox ? nil : "Nobody has tried \(name) in the sandbox yet." }
    /// Where the launcher itself moves an installed game to another folder, in one sentence.
    private let moveHelp: String?
    /// Its list of games is its own, so we don't move them.
    public var howToMoveGames: String { "\(name) moves its games itself. " + (moveHelp ?? "Look for this in its settings, or in the settings of the game there.") }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case version, id, name, page, installer, programs, ownPrograms, arguments, playArguments, quitArguments, library
        case browserArguments, dllOverrides, environment, registry, moveHelp, worksInSandbox
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decode(Int.self, forKey: .version) == 1 else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: c, debugDescription: "this version isn't known")
        }
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        page = try c.decode(URL.self, forKey: .page)
        installer = try c.decode(Installer.self, forKey: .installer)
        programs = try c.decode([String].self, forKey: .programs)
        ownPrograms = try c.decodeIfPresent([String].self, forKey: .ownPrograms) ?? []
        arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? []
        playArguments = try c.decode([String].self, forKey: .playArguments)
        quitArguments = try c.decodeIfPresent([String].self, forKey: .quitArguments)
        library = try c.decode(Library.self, forKey: .library)
        browserArguments = try c.decodeIfPresent([String: String].self, forKey: .browserArguments) ?? [:]
        dllOverrides = try c.decodeIfPresent([String: DLLOverride].self, forKey: .dllOverrides) ?? [:]
        environment = try c.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]
        registry = try c.decodeIfPresent([RegistryValue].self, forKey: .registry) ?? []
        moveHelp = try c.decodeIfPresent(String.self, forKey: .moveHelp)
        worksInSandbox = try c.decodeIfPresent(Bool.self, forKey: .worksInSandbox) ?? false
    }

    init(data: Data) throws {
        func fail(_ reason: String) -> CoreError { .invalidSetting(reason: "the launcher's recipe isn't right: \(reason)") }
        do {
            let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            if let unknown = fields.keys.filter({ CodingKeys(rawValue: $0) == nil }).min() { throw fail("there is no \"\(unknown)\"") }
            self = try JSONDecoder().decode(LauncherRecipe.self, from: data)
        } catch let error as DecodingError {
            throw fail("\(error)")
        }
        guard id.wholeMatch(of: /[a-z0-9]+(-[a-z0-9]+)*/) != nil else { throw fail("\"\(id)\" can't be its ID") }
        try Game.validateName(name)
        guard page.scheme == "https", page.host()?.isEmpty == false else { throw fail("its page has to start with https://") }
        guard !installer.fileNames.isEmpty else { throw fail("it names no installer") }
        guard !programs.isEmpty else { throw fail("it names no program") }
        guard library.format == .registry ? library.registry != nil : library.folder != nil && (library.registry == nil || library.format == .ea) else {
            throw fail("the format \(library.format.rawValue) needs \(library.format == .registry ? "\"registry\"" : library.format == .ea ? "a folder" : "a folder, and no \"registry\"")")
        }
        if let games = library.registry {
            guard Self.isRegistryKey(games.key) else { throw fail("\"\(games.key)\" isn't a registry key") }
            if let file = games.state?.file, file.contains(where: { "\\/:".contains($0) }) || ["", ".", ".."].contains(file) { throw fail("\"\(file)\" isn't a file name") }
        }
        for path in programs + [library.folder].compactMap(\.self) where path.wholeMatch(of: /C:\\[^\/]+/) == nil || path.contains("..") {
            throw fail("\"\(path)\" isn't a path on the C drive")
        }
        guard playArguments.contains(where: { $0.contains("{id}") || $0.contains("{urlID}") }) else { throw fail("playArguments has no {id}") }
        if let file = library.folderSetting?.file, file.split(separator: "/").contains("..") || file.dropLast(file.split(separator: "/").last?.count ?? 0).contains("*") {
            throw fail("\"\(file)\" isn't a file in the Windows user's folder")
        }
        for (program, switches) in browserArguments where program.contains(where: { "\\/".contains($0) }) || switches.contains(where: \.isNewline) {
            throw fail("browserArguments needs file names, and one line for each")
        }
        for program in ownPrograms where program.isEmpty || program.contains(where: { "\\/[]".contains($0) || $0.isNewline }) {
            throw fail("ownPrograms needs file names, not \"\(program)\"")
        }
        for value in registry {
            guard Self.isRegistryKey(value.key) else { throw fail("\"\(value.key)\" isn't a registry key") }
        }
        let texts = registry.flatMap { value in
            guard case .text(let text) = value.data else { return [value.key, value.name] }
            return [value.key, value.name, text]
        }
        guard !texts.contains(where: { $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }) else { throw fail("a registry value has a character that isn't allowed") }
        // The same rules as for a bottle's own settings.
        try BottleSettings(name: name, environment: environment, dllOverrides: dllOverrides).validate()
    }

    private static func isRegistryKey(_ key: String) -> Bool { key.wholeMatch(of: /HKEY_(CURRENT_USER|LOCAL_MACHINE)(\\[^\\\[\]]+)+/) != nil }

    /// Whether `*` in a pattern can stand for the rest of the name.
    static func matches(_ name: String, pattern: String) -> Bool {
        let parts = pattern.split(separator: "*", maxSplits: 1, omittingEmptySubsequences: false)
        return parts.count == 1 ? name == pattern : name.count >= pattern.count - 1 && name.hasPrefix(parts[0]) && name.hasSuffix(parts[1])
    }

    /// Whether it can be passed on. It comes from files that any program in the bottle can write.
    static func isID(_ game: String) -> Bool { game.wholeMatch(of: /[A-Za-z0-9._:,-]{1,300}/) != nil }

    /// Whether starting a game takes its folder too.
    var playsWithFolder: Bool { playArguments.contains { $0.contains("{folder}") } }

    /// What to pass to the launcher so that it starts a game.
    func arguments(toPlay game: String, in folder: String = "") throws -> [String] {
        guard Self.isID(game) else { throw CoreError.invalidSetting(reason: "\"\(game.prefix(100))\" can't be a game's ID") }
        let id = library.ids[game] ?? library.ids[game.replacing(/_(de|en|es|fr|it|ja|ko|pl|pt|ru|zh)[a-z]{2}$/, with: "")] ?? game, plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return arguments + playArguments.map {
            // The folder comes last, because it can have any text in it.
            $0.replacing("{id}", with: id).replacing("{urlID}", with: id.addingPercentEncoding(withAllowedCharacters: plain) ?? id).replacing("{folder}", with: folder)
        }
    }

    /// What a browser gets on its command line, by the file name of its program. Empty
    /// means that it must get none.
    func switches(_ browser: LauncherBrowser) -> [String: String] {
        guard browser == .separateProcess else { return browserArguments }
        // The others are about how it draws. Chromium's own sandbox is something else: a
        // 32-bit Chromium can't start its pages with it in Wine (see tests/chromium-test.sh).
        return browserArguments.mapValues { ArgumentText.split($0).contains("--no-sandbox") ? "--no-sandbox" : "" }
    }

    /// The recipe's registry values as a file for Wine's `regedit`.
    func registryFile(_ browser: LauncherBrowser = .oneProcess) -> Data? {
        var values = registry.map { ($0, isRemoved: false) }
        for (program, switches) in switches(browser).sorted(by: { $0.key < $1.key }) {
            let value = RegistryValue(key: #"HKEY_CURRENT_USER\Software\Wine\AppDefaults\"# + program, name: "BrowserArguments", data: .text(switches))
            values.append((value, isRemoved: switches.isEmpty))
        }
        for program in ownPrograms.sorted() {
            let value = RegistryValue(key: #"HKEY_CURRENT_USER\Software\Wine\AppDefaults\"# + program, name: "StepsBack", data: .text("y"))
            values.append((value, isRemoved: false))
        }
        guard !values.isEmpty else { return nil }
        func quoted(_ text: String) -> String { "\"" + text.replacing("\\", with: #"\\"#).replacing("\"", with: #"\""#) + "\"" }
        let lines = values.map { value, isRemoved in
            // A dash removes the value.
            let data = switch value.data {
            case _ where isRemoved: "-"
            case .text(let text): quoted(text)
            case .number(let number): "dword:" + String(format: "%08x", number)
            }
            return "[\(value.key)]\r\n\(quoted(value.name))=\(data)\r\n\r\n"
        }
        // Version 5 files are UTF-16.
        return Data([0xFF, 0xFE]) + ("Windows Registry Editor Version 5.00\r\n\r\n" + lines.joined()).data(using: .utf16LittleEndian)!
    }

    /// Changes whenever something that has to be set up in a bottle changes.
    func setupVersion(_ browser: LauncherBrowser = .oneProcess) -> String {
        var text = registryFile(browser).flatMap { String(data: $0, encoding: .utf16) } ?? ""
        text += environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)\n" }.joined()
        text += WineSupport.overrideString(dllOverrides)
        // FNV-1a. Nothing here needs to be safe from someone who tries.
        return String(text.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }, radix: 16)
    }
}

extension LauncherRecipe.Installer {
    private enum CodingKeys: String, CodingKey { case fileNames, arguments }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fileNames = try c.decode([String].self, forKey: .fileNames)
        arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? []
    }
}

extension LauncherRecipe.Library {
    private enum CodingKeys: String, CodingKey { case format, folder, registry, folderSetting, hidden, ids }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(Format.self, forKey: .format)
        folder = try c.decodeIfPresent(String.self, forKey: .folder)
        registry = try c.decodeIfPresent(Registry.self, forKey: .registry)
        folderSetting = try c.decodeIfPresent(Setting.self, forKey: .folderSetting)
        hidden = try c.decodeIfPresent([String].self, forKey: .hidden) ?? []
        ids = try c.decodeIfPresent([String: String].self, forKey: .ids) ?? [:]
    }
}

extension LauncherRecipe.RegistryValue {
    private enum CodingKeys: String, CodingKey { case key, name, text, number }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        name = try c.decode(String.self, forKey: .name)
        if let text = try c.decodeIfPresent(String.self, forKey: .text) {
            data = .text(text)
        } else {
            data = .number(try c.decode(UInt32.self, forKey: .number))
        }
    }
}
