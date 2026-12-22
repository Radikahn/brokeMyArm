import Foundation

/// What we know about one game launcher, such as Steam: where people get it, what
/// it needs, how to start a game with it, and where it lists its games. Read from
/// `recipes/*/launcher.json`, so a new launcher needs no new code.
public struct LauncherRecipe: Decodable, Hashable, Sendable, Identifiable {
    public struct Installer: Decodable, Hashable, Sendable {
        /// What the file is called when it comes from the official page.
        public let fileNames: [String]
        public let arguments: [String]

        /// Browsers rename a second download to "Setup (1).exe".
        public func matches(_ file: URL) -> Bool {
            let name = (file.lastPathComponent as NSString).deletingPathExtension.replacing(/\ ?\(\d+\)$/, with: "")
            return fileNames.contains { ($0 as NSString).deletingPathExtension.caseInsensitiveCompare(name) == .orderedSame }
        }
    }

    /// Where a launcher keeps the list of its games.
    public struct Library: Decodable, Hashable, Sendable {
        public enum Format: String, Decodable, Sendable {
            /// `folder` is Steam's own. Its `steamapps/libraryfolders.vdf` lists the
            /// folders with games, and each has one `appmanifest_ID.acf` per game.
            case steam
            /// `folder` has one folder per game, with `__Installer/installerdata.xml`.
            case ea
        }
        public struct Setting: Decodable, Hashable, Sendable {
            /// Relative to the Windows user's folder, with slashes. The file's name
            /// may contain one `*`.
            public let file: String
            /// In a line with `key=value`.
            public let key: String
        }

        public let format: Format
        public let folder: String
        /// Where the launcher writes down a folder that someone chose instead.
        public let folderSetting: Setting?
        /// IDs of entries that aren't games.
        public let hidden: [String]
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
    /// For every start.
    public let arguments: [String]
    /// Starts a game, with `{id}` for the game's ID. The launcher starts first if it has to.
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

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case version, id, name, page, installer, programs, arguments, playArguments, quitArguments, library
        case browserArguments, dllOverrides, environment, registry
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
        arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? []
        playArguments = try c.decode([String].self, forKey: .playArguments)
        quitArguments = try c.decodeIfPresent([String].self, forKey: .quitArguments)
        library = try c.decode(Library.self, forKey: .library)
        browserArguments = try c.decodeIfPresent([String: String].self, forKey: .browserArguments) ?? [:]
        dllOverrides = try c.decodeIfPresent([String: DLLOverride].self, forKey: .dllOverrides) ?? [:]
        environment = try c.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]
        registry = try c.decodeIfPresent([RegistryValue].self, forKey: .registry) ?? []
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
        for path in programs + [library.folder] where path.wholeMatch(of: /C:\\[^\/]+/) == nil || path.contains("..") {
            throw fail("\"\(path)\" isn't a path on the C drive")
        }
        guard playArguments.contains(where: { $0.contains("{id}") }) else { throw fail("playArguments has no {id}") }
        if let file = library.folderSetting?.file, file.split(separator: "/").contains("..") || file.dropLast(file.split(separator: "/").last?.count ?? 0).contains("*") {
            throw fail("\"\(file)\" isn't a file in the Windows user's folder")
        }
        for (program, switches) in browserArguments where program.contains(where: { "\\/".contains($0) }) || switches.contains(where: \.isNewline) {
            throw fail("browserArguments needs file names, and one line for each")
        }
        for value in registry {
            guard value.key.wholeMatch(of: /HKEY_(CURRENT_USER|LOCAL_MACHINE)(\\[^\\\[\]]+)+/) != nil else { throw fail("\"\(value.key)\" isn't a registry key") }
        }
        let texts = registry.flatMap { value in
            guard case .text(let text) = value.data else { return [value.key, value.name] }
            return [value.key, value.name, text]
        }
        guard !texts.contains(where: { $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }) else { throw fail("a registry value has a character that isn't allowed") }
        // The same rules as for a bottle's own settings.
        try BottleSettings(name: name, environment: environment, dllOverrides: dllOverrides).validate()
    }

    /// What to pass to the launcher so that it starts a game.
    func arguments(toPlay game: String) throws -> [String] {
        // It comes from a file that any program in the bottle can write.
        guard game.wholeMatch(of: /[A-Za-z0-9._:,-]{1,300}/) != nil else { throw CoreError.invalidSetting(reason: "\"\(game.prefix(100))\" can't be a game's ID") }
        return arguments + playArguments.map { $0.replacing("{id}", with: game) }
    }

    /// The recipe's registry values as a file for Wine's `regedit`.
    func registryFile(_ browser: LauncherBrowser = .oneProcess) -> Data? {
        var values = registry.map { ($0, isRemoved: false) }
        for (program, switches) in browserArguments.sorted(by: { $0.key < $1.key }) {
            let value = RegistryValue(key: #"HKEY_CURRENT_USER\Software\Wine\AppDefaults\"# + program, name: "BrowserArguments", data: .text(switches))
            values.append((value, isRemoved: browser == .separateProcess))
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
    private enum CodingKeys: String, CodingKey { case format, folder, folderSetting, hidden }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(Format.self, forKey: .format)
        folder = try c.decode(String.self, forKey: .folder)
        folderSetting = try c.decodeIfPresent(Setting.self, forKey: .folderSetting)
        hidden = try c.decodeIfPresent([String].self, forKey: .hidden) ?? []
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
