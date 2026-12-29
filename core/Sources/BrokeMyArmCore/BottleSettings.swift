import Foundation

/// What's in a bottle's `bottle.json`. People may edit the file by hand.
public struct BottleSettings: Codable, Hashable, Sendable {
    public static let currentVersion = 1
    public static let fileName = "bottle.json"

    /// The file format, not the bottle.
    public private(set) var version = currentVersion
    public var name: String
    public var created: Date
    /// The engine's directory name. Nil means the default engine.
    public var engine: String?
    public var graphicsMethod: MethodChoice
    /// Every program in this bottle runs in the sandbox. The first sandboxed run
    /// turns this on, because that program could have changed the bottle's Windows
    /// files, which a normal run would load. See `BottleStore.setSandbox`.
    public private(set) var sandbox = false
    /// Programs in the sandbox may use the internet, or only connect to each other on this
    /// Mac. Nil unless they may, and next to `sandbox`, so that an app that doesn't know
    /// these never gives a program more.
    private var sandboxInternet: Bool?
    private var sandboxLocalConnections: Bool?
    public internal(set) var sandboxLevel: SandboxLevel {
        get { SandboxLevel(isSandboxed: sandbox, hasInternet: sandboxInternet, hasLocalConnections: sandboxLocalConnections) }
        set {
            sandbox = newValue.isSandboxed
            sandboxInternet = newValue == .withInternet ? true : nil
            sandboxLocalConnections = newValue == .withLocalConnections ? true : nil
        }
    }
    /// Extra environment variables for programs.
    public var environment: [String: String]
    /// Overrides by DLL name without `.dll`. These win over the graphics method's.
    public var dllOverrides: [String: DLLOverride]
    /// Which messages Wine logs, in the format of its WINEDEBUG variable.
    public var wineDebug: String
    public var logDetail = LogDetail.normal
    /// See `usesFastSync` in FastSync.swift.
    var fastSync: Bool?
    /// What people play in this bottle, in the order they were added.
    public var games: [Game]
    /// Folders on the Mac that programs here see as drives. See `BottleStore.addFolder`.
    public internal(set) var folders: [BottleFolder] = []
    /// What programs here reach on this Mac itself. See `BottleStore.setPorts`.
    public internal(set) var ports: LocalPorts?
    /// What moves of games have not cleaned up yet. See `BottleStore.moveGame`.
    var leftovers: [Leftover] = []
    /// Set while a game is being installed in this bottle.
    public internal(set) var installation: Installation?
    /// Set if this bottle belongs to a game launcher.
    public internal(set) var launcher: BottleLauncher?

    public init(name: String, created: Date = .now, engine: String? = nil, graphicsMethod: MethodChoice = .automatic,
                environment: [String: String] = [:], dllOverrides: [String: DLLOverride] = [:], wineDebug: String = defaultWineDebug,
                games: [Game] = []) {
        self.name = name
        self.created = created
        self.engine = engine
        self.graphicsMethod = graphicsMethod
        self.environment = environment
        self.dllOverrides = dllOverrides
        self.wineDebug = wineDebug
        self.games = games
    }

    /// Errors and warnings that matter, without the long list of unfinished features.
    public static let defaultWineDebug = "fixme-all"

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case version, name, created, engine, graphicsMethod, sandbox, sandboxInternet, sandboxLocalConnections, environment, dllOverrides, wineDebug, logDetail, fastSync, games, folders, ports, leftovers, installation, launcher
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        name = try c.decode(String.self, forKey: .name)
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? .distantPast
        engine = try c.decodeIfPresent(String.self, forKey: .engine)
        graphicsMethod = try c.decodeIfPresent(MethodChoice.self, forKey: .graphicsMethod) ?? .automatic
        sandbox = try c.decodeIfPresent(Bool.self, forKey: .sandbox) ?? false
        sandboxInternet = try c.decodeIfPresent(Bool.self, forKey: .sandboxInternet)
        sandboxLocalConnections = try c.decodeIfPresent(Bool.self, forKey: .sandboxLocalConnections)
        environment = try c.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]
        dllOverrides = try c.decodeIfPresent([String: DLLOverride].self, forKey: .dllOverrides) ?? [:]
        wineDebug = try c.decodeIfPresent(String.self, forKey: .wineDebug) ?? Self.defaultWineDebug
        logDetail = try c.decodeIfPresent(LogDetail.self, forKey: .logDetail) ?? .normal
        fastSync = try c.decodeIfPresent(Bool.self, forKey: .fastSync)
        games = try c.decodeIfPresent([Game].self, forKey: .games) ?? []
        folders = try c.decodeIfPresent([BottleFolder].self, forKey: .folders) ?? []
        ports = try c.decodeIfPresent(LocalPorts.self, forKey: .ports)
        leftovers = try c.decodeIfPresent([Leftover].self, forKey: .leftovers) ?? []
        installation = try c.decodeIfPresent(Installation.self, forKey: .installation)
        launcher = try c.decodeIfPresent(BottleLauncher.self, forKey: .launcher)
    }

    // MARK: Checking

    /// Variables the launcher sets itself. A different value would break the
    /// bottle's isolation or be ignored without a word.
    static let reservedVariables: Set<String> = ["WINEPREFIX", "WINEDLLOVERRIDES", "WINEDEBUG", "WINESERVER", "WINELOADER", "WINEDLLPATH", "HOME", "TMPDIR", "USER", "LOGNAME", "PATH"]

    public static func validateName(_ name: String) throws {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw CoreError.invalidBottleName(reason: "it's empty") }
        if name != name.trimmingCharacters(in: .whitespacesAndNewlines) { throw CoreError.invalidBottleName(reason: "it starts or ends with a space") }
        if name.count > 100 { throw CoreError.invalidBottleName(reason: "it's longer than 100 characters") }
        if UUID(uuidString: name) != nil { throw CoreError.invalidBottleName(reason: "it looks like a bottle's ID") }
        if name.hasPrefix("-") { throw CoreError.invalidBottleName(reason: "it starts with a dash, which looks like a command option") }
        if name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            throw CoreError.invalidBottleName(reason: "it contains characters that can't be shown")
        }
    }

    public func validate() throws {
        try Self.validateName(name)
        for (key, value) in environment {
            guard key.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil else {
                throw CoreError.invalidSetting(reason: "\"\(key)\" can't be the name of an environment variable")
            }
            if Self.reservedVariables.contains(key) {
                throw CoreError.invalidSetting(reason: "the environment variable \(key) is set by BrokeMyArm and can't be changed here"
                    + (key == "WINEDLLOVERRIDES" ? "; use dllOverrides" : key == "WINEDEBUG" ? "; use wineDebug" : ""))
            }
            if value.contains("\0") { throw CoreError.invalidSetting(reason: "the environment variable \(key) contains a character that isn't allowed") }
        }
        for name in dllOverrides.keys where name.wholeMatch(of: /[A-Za-z0-9_.+*-]+/) == nil || name.lowercased().hasSuffix(".dll") {
            throw CoreError.invalidSetting(reason: "\"\(name)\" in dllOverrides should be a DLL's name without .dll, such as d3d11")
        }
        if wineDebug.contains(where: { $0.isNewline || $0 == "\0" }) { throw CoreError.invalidSetting(reason: "wineDebug has to be a single line") }
        for game in games { try game.validate() }
        if let path = installation?.installer, path.isEmpty || path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            throw CoreError.invalidSetting(reason: "the installer's path can't be used")
        }
        for folder in folders { try folder.validate() }
        try ports?.validate()
        for leftover in leftovers { try leftover.validate() }
        if Set(folders.map(\.letter)).count != folders.count { throw CoreError.invalidSetting(reason: "two folders have the same letter") }
        if Set(games.map(\.id)).count != games.count { throw CoreError.invalidSetting(reason: "two games have the same id") }
    }

    // MARK: Reading and writing

    /// Reads settings strictly. An unknown key is an error, because it's either a
    /// typing mistake or something that saving would throw away.
    static func read(_ data: Data, path: String) throws -> BottleSettings {
        func damaged(_ reason: String) -> CoreError { .settingsDamaged(path: path, reason: reason) }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            let detail = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String
            throw damaged("it isn't valid JSON" + (detail.map { ". \($0.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).replacing(". around ", with: " around "))" } ?? ""))
        }
        guard let fields = object as? [String: Any] else { throw damaged("it should be a JSON object, in curly braces") }
        guard let version = fields["version"] as? Int, version >= 1 else { throw damaged("\"version\" is missing or isn't a number") }
        guard version <= currentVersion else { throw CoreError.settingsTooNew(path: path, version: version, supported: currentVersion) }
        let known = Set(CodingKeys.allCases.map(\.rawValue))
        if let unknown = fields.keys.filter({ !known.contains($0) }).sorted().first {
            throw damaged("there is no setting called \"\(unknown)\"")
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let settings = try decoder.decode(BottleSettings.self, from: data)
            try settings.validate()
            return settings
        } catch let error as DecodingError {
            throw damaged(Self.describe(error))
        } catch CoreError.invalidSetting(let reason) {
            throw damaged(reason)
        } catch CoreError.invalidBottleName(let reason) {
            throw damaged("the name can't be used because \(reason)")
        }
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self) + Data("\n".utf8)
    }

    private static func describe(_ error: DecodingError) -> String {
        func place(_ path: [any CodingKey]) -> String { "\"" + path.map(\.stringValue).joined(separator: ".") + "\"" }
        switch error {
        case .keyNotFound(let key, _): return "\"\(key.stringValue)\" is missing"
        case .typeMismatch(_, let context), .valueNotFound(_, let context): return "\(place(context.codingPath)) has the wrong kind of value"
        case .dataCorrupted(let context):
            if context.codingPath.first?.stringValue == "dllOverrides" {
                return "\(place(context.codingPath)) should be one of: \(DLLOverride.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", "))"
            }
            return "\(place(context.codingPath)): \(context.debugDescription.trimmingCharacters(in: CharacterSet(charactersIn: ".")))"
        @unknown default: return "it can't be read"
        }
    }
}
