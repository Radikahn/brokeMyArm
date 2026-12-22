import Foundation

/// The optional `engine.json` at the root of an engine we built. Unknown keys and
/// method names are ignored, so engines can add information freely.
public struct EngineManifest: Codable, Hashable, Sendable {
    public static let supportedVersion = 1
    public static let fileName = "engine.json"

    public var manifestVersion: Int
    public var components: [String: String]?
    public var hostArchitecture: String?
    public var windowsArchitectures: [String]?
    public var graphicsMethods: [String]?
}

/// A directory with `bin/wine` in it: the software that runs Windows programs.
public struct Engine: Identifiable, Hashable, Sendable {
    /// The directory's name, which is also how bottles refer to the engine.
    public let id: String
    public let directory: URL
    public let manifest: EngineManifest?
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

    /// - Parameter bitness: Nil to ask whether the method is limited for every program.
    public func limitation(of method: GraphicsMethod.ID, for bitness: Bitness? = nil) -> Limitation? {
        limitations.first { $0.method == method && $0.bitness.isSuperset(of: bitness.map { [$0] } ?? self.bitness) }
    }

    public var wine: URL { directory.appending(path: "bin/wine") }
    public var wineServer: URL { directory.appending(path: "bin/wineserver") }

    /// Wine offers to download these on first use, in a window nobody asked for,
    /// unless the engine already contains them.
    var bundlesMono: Bool { FileManager.default.fileExists(atPath: directory.appending(path: "share/wine/mono").path) }
    var bundlesGecko: Bool { FileManager.default.fileExists(atPath: directory.appending(path: "share/wine/gecko").path) }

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
            if directory.lastPathComponent == "prebuilt-wine-8.16-3shain-dxmt-0.81" {
                // Nothing in its files shows this. See docs/feasibility.md.
                limits.append(Limitation(method: .wine, bitness: [.bits32], reason:
                    "On this engine, 32-bit programs that use DirectX 9 or older crash when they start. Another engine is needed."))
            }
            limitations = limits
        }
        id = directory.lastPathComponent
        self.directory = directory
        self.manifest = manifest
        self.warning = warning
    }
}

/// Finds installed engines.
public struct EngineStore: Sendable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    /// Installed engines, best default first: engines we built, which have a
    /// manifest, and then the highest name in Finder order, which is the newest Wine.
    public func all() -> [Engine] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }
            .compactMap { Engine(directory: directory.appending(path: $0, directoryHint: .isDirectory)) }
            .sorted {
                ($0.manifest != nil) != ($1.manifest != nil)
                    ? $0.manifest != nil
                    : $0.id.localizedStandardCompare($1.id) == .orderedDescending
            }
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
