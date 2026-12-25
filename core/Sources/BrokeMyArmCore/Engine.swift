import Foundation

/// The optional `engine.json` at the root of an engine we built. Unknown keys and
/// method names are ignored, so engines can add information freely.
public struct EngineManifest: Codable, Hashable, Sendable {
    public static let supportedVersion = 1
    public static let fileName = "engine.json"

    public var manifestVersion: Int
    /// When the engine was built, in ISO 8601.
    public var built: String?
    public var components: [String: String]?
    public var hostArchitecture: String?
    public var windowsArchitectures: [String]?
    public var graphicsMethods: [String]?
    /// Problems that this build fixes and that can't be told from its files.
    public var fixes: [String]?
    /// What this build can do that other Wine builds can't, such as `browser-arguments`.
    public var features: [String]?
}

/// A directory with `bin/wine` in it: the software that runs Windows programs.
public struct Engine: Identifiable, Hashable, Sendable {
    /// The directory's name, which is also how bottles refer to the engine.
    public let id: String
    public let directory: URL
    public let manifest: EngineManifest?
    /// When it was built, or if the manifest doesn't say, when its folder was created.
    public let built: Date
    /// Something the person should know, such as a manifest that couldn't be read.
    public let warning: String?
    public let bitness: Set<Bitness>
    /// Methods that work, at least for some programs. See `limitations`.
    public let methods: Set<GraphicsMethod.ID>
    public let limitations: [Limitation]

    /// A method that is included but doesn't work properly for some programs.
    public struct Limitation: Hashable, Sendable {
        public let method: GraphicsMethod.ID
        public let bitness: Set<Bitness>
        public let reason: String
    }

    /// The fix for the fault described in docs/feasibility.md, "32-bit programs can crash at random".
    static let modeSwitchFix = "wow64-mode-switch"
    /// The fix for a Wine desktop that loses what the program in it prints.
    static let desktopOutputFix = "desktop-output"
    /// What the names of our own builds start with. `engine/build.sh` gives them.
    static let ownPrefix = "local-"
    /// The best of the ready-made engines that others built.
    static let provenID = "prebuilt-wine-8.16-3shain-dxmt-0.81"
    /// The other one, which most of our own tests use.
    static let testID = "prebuilt-wine-11.23-dxmt-0.81"

    /// Something that works but not reliably, so another engine is better if there is one.
    public func caution(for bitness: Bitness) -> String? {
        guard bitness == .bits32, manifest?.fixes?.contains(Self.modeSwitchFix) != true else { return nil }
        return "On this engine, 32-bit programs can crash or hang at random. Starting them again often works."
    }

    /// Whether the log misses what a game prints when it has a window size.
    public var losesOutputInDesktop: Bool { manifest?.fixes?.contains(Self.desktopOutputFix) != true }

    /// What to call the engine, such as "Wine 12.0-rc3 with DXMT 0.81".
    public var displayName: String { Self.displayName(id: id, manifest: manifest) }

    static func displayName(id: String, manifest: EngineManifest?) -> String {
        guard let wine = version(of: "wine", id, manifest) else { return id }
        return "Wine \(wine)" + (version(of: "dxmt", id, manifest).map { " with DXMT \($0)" } ?? "")
    }

    /// One sentence or two on what the engine is good for. Nil when we don't know it.
    public var purpose: String? { Self.purpose(id: id, manifest: manifest) }

    static func purpose(id: String, manifest: EngineManifest?) -> String? {
        if let manifest {
            return "BrokeMyArm's own build. " + (showsLaunchers(manifest) ? "For games and for launchers." : "For games. It can't show launchers, which need a newer build.")
        }
        return switch id {
        // One to download, which are all new enough to show launchers.
        case _ where id.hasPrefix(ownPrefix): "BrokeMyArm's own build. For games and for launchers."
        case provenID: "An older one, for games that use DirectX 10 and 11. It can't run 32-bit games for DirectX 9 or older, and it can't show launchers."
        case testID: "For older games: it also runs 32-bit ones for DirectX 9 or older, but they can crash at random. It can't show DirectX 10 and 11 games in a window, and it can't show launchers."
        default: nil
        }
    }

    /// From the manifest, or from a name such as `prebuilt-wine-8.16-3shain-dxmt-0.81` or
    /// `local-wine-12.0-rc3-dxmt-0.81-d68da9d7`.
    private static func version(of component: String, _ id: String, _ manifest: EngineManifest?) -> String? {
        if let listed = manifest?.components?[component] { return listed }
        let parts = id.split(separator: "-")
        guard let index = parts.firstIndex(of: Substring(component)), index + 1 < parts.count, parts[index + 1].first?.isNumber == true else { return nil }
        let candidate = parts.dropFirst(index + 2).first.flatMap { $0.wholeMatch(of: /rc[0-9]+/) != nil ? "-\($0)" : nil }
        return parts[index + 1] + (candidate ?? "")
    }

    /// - Parameter bitness: Nil to ask whether the method is limited for every program.
    public func limitation(of method: GraphicsMethod.ID, for bitness: Bitness? = nil) -> Limitation? {
        limitations.first { $0.method == method && $0.bitness.isSuperset(of: bitness.map { [$0] } ?? self.bitness) }
    }

    public var wine: URL { directory.appending(path: "bin/wine") }
    public var wineServer: URL { directory.appending(path: "bin/wineserver") }

    /// Whether the engine contains the exact versions of Mono and Gecko that its
    /// Wine wants. If not, Wine stops and asks to download them, in a window that
    /// has to be answered, so those DLLs must be turned off.
    var bundlesMono: Bool { bundles("mono", wantedBy: "mscoree.dll") }
    var bundlesGecko: Bool { bundles("gecko", wantedBy: "mshtml.dll") }

    private func bundles(_ addOn: String, wantedBy dll: String) -> Bool {
        let libraries = ["i386-windows", "x86_64-windows"]
            .map { directory.appending(path: "lib/wine/\($0)/\(dll)") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        // Each DLL names the folder it looks for, such as wine-gecko-2.47.4-x86_64.
        return !libraries.isEmpty && libraries.allSatisfy { library in
            guard let data = try? Data(contentsOf: library, options: .mappedIfSafe),
                let name = Self.firstName(startingWith: "wine-\(addOn)-", in: data)
            else { return false }
            return FileManager.default.fileExists(atPath: directory.appending(path: "share/wine/\(addOn)/\(name)").path)
        }
    }

    /// Finds a name in the UTF-16 text of a Windows DLL.
    private static func firstName(startingWith prefix: String, in data: Data) -> String? {
        guard let start = data.range(of: Data(prefix.utf8.flatMap { [$0, 0] })) else { return nil }
        var name = prefix
        var index = start.upperBound
        while index + 1 < data.endIndex, data[index + 1] == 0, name.count < 100 {
            let character = Character(UnicodeScalar(data[index]))
            guard character.isASCII, character.isLetter || character.isNumber || "._-".contains(character) else { break }
            name.append(character)
            index += 2
        }
        return name.count > prefix.count ? name : nil
    }

    /// Nil when the directory isn't an engine.
    public init?(directory: URL) {
        let files = FileManager.default
        guard files.isExecutableFile(atPath: directory.appending(path: "bin/wine").path) else { return nil }
        func has(_ path: String) -> Bool { files.fileExists(atPath: directory.appending(path: "lib/wine/" + path).path) }

        var manifest: EngineManifest?
        var warning: String?
        let manifestURL = directory.appending(path: EngineManifest.fileName)
        if files.fileExists(atPath: manifestURL.path) {
            do {
                let read = try JSONDecoder().decode(EngineManifest.self, from: Data(contentsOf: manifestURL))
                if read.manifestVersion > EngineManifest.supportedVersion {
                    warning = "Its \(EngineManifest.fileName) is from a newer version of BrokeMyArm, so some details may be missing."
                } else {
                    manifest = read
                }
            } catch {
                warning = "Its \(EngineManifest.fileName) can't be read, so some details may be missing."
            }
        }

        if let architectures = manifest?.windowsArchitectures {
            bitness = Set(architectures.compactMap {
                switch $0 {
                case "i386": .bits32
                case "x86_64": .bits64
                default: nil
                }
            })
        } else {
            bitness = Set([has("i386-windows/ntdll.dll") ? .bits32 : nil, has("x86_64-windows/ntdll.dll") ? .bits64 : nil].compactMap { $0 })
        }
        if let listed = manifest?.graphicsMethods {
            methods = Set(listed.compactMap(GraphicsMethod.ID.init(rawValue:)))
            limitations = []
        } else {
            var found: Set<GraphicsMethod.ID> = []
            var limits: [Limitation] = []
            if has("x86_64-unix/winemetal.so") {
                // DXMT reaches the Mac window through this table, which only a
                // patched Wine exports. Without it DXMT can only draw off screen.
                let driver = try? Data(contentsOf: directory.appending(path: "lib/wine/x86_64-unix/winemac.so"), options: .mappedIfSafe)
                if driver?.range(of: Data("macdrv_functions".utf8)) != nil {
                    found.insert(.dxmt)
                } else {
                    limits.append(Limitation(method: .dxmt, bitness: Set(Bitness.allCases), reason:
                        "This engine includes DXMT, but its Wine doesn't let DXMT show a picture in a window. Another engine is needed."))
                }
            }
            if has("x86_64-windows/wined3d.dll") || has("i386-windows/wined3d.dll") { found.insert(.wine) }
            methods = found
            if directory.lastPathComponent == Self.provenID {
                // Nothing in its files shows this. See docs/feasibility.md.
                limits.append(Limitation(method: .wine, bitness: [.bits32], reason:
                    "On this engine, 32-bit programs that use DirectX 9 or older crash when they start. Another engine is needed."))
            }
            limitations = limits
        }
        let created = try? directory.resolvingSymlinksInPath().resourceValues(forKeys: [.creationDateKey]).creationDate
        built = manifest?.built.flatMap(Self.date) ?? created ?? .distantPast
        id = directory.lastPathComponent
        self.directory = directory
        self.manifest = manifest
        self.warning = warning
    }

    private static func date(_ text: String) -> Date? {
        (try? Date(text, strategy: .iso8601)) ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }
}

/// Finds installed engines.
public struct EngineStore: Sendable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    /// Installed engines, best default first: engines we built, which have a
    /// manifest, starting with the latest build. Then ready-made ones, starting with
    /// the highest name in Finder order, which is the newest Wine. A folder ending in
    /// ".part" is an engine that is still being built or copied.
    public func all() -> [Engine] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { !$0.hasPrefix(".") && !$0.hasSuffix(".part") }
            .compactMap { Engine(directory: directory.appending(path: $0, directoryHint: .isDirectory)) }
            .sorted {
                switch ($0.manifest != nil, $1.manifest != nil) {
                case (true, false): true
                case (false, true): false
                case (true, true) where $0.built != $1.built: $0.built > $1.built
                default: $0.id.localizedStandardCompare($1.id) == .orderedDescending
                }
            }
    }

    /// The best engine for a program. Among the ones with a method that suits it:
    /// first one without a caution, then the one that has been played on most, then
    /// the first in `all()`. Nil when no engine can run the program at all.
    public func recommended(for program: WindowsProgram) -> Engine? { Self.recommended(for: program, among: all()) }

    /// - Parameter engines: In the order of `all()`, when they have been read already.
    public static func recommended(for program: WindowsProgram, among engines: [Engine]) -> Engine? {
        let capable = engines.filter { $0.bitness.contains(program.bitness) }
        let suitable = capable.filter { MethodAdvice(program: program, engine: $0).recommended != nil }
        return suitable.first { $0.caution(for: program.bitness) == nil } ?? suitable.first { $0.id == Engine.provenID } ?? suitable.first ?? capable.first
    }

    /// - Parameter id: Nil for the default engine.
    public func engine(_ id: String?) throws -> Engine {
        let engines = all()
        guard let id else {
            guard let first = engines.first else { throw CoreError.noEngines(directory: directory.path) }
            return first
        }
        guard let match = engines.first(where: { $0.id == id }) else {
            throw CoreError.engineNotFound(name: id, available: engines.map(\.id))
        }
        return match
    }
}
