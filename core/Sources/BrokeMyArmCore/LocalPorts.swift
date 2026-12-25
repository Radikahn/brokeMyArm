import Foundation

/// UDP ports of this Mac that programs in a bottle reach although their sandbox closes
/// them, and a Mac program that waits there while something runs in the bottle.
///
/// This is for mods with which people play together. The game itself stays without
/// internet: it only talks to the helper, and that sends on what it's meant to.
public struct LocalPorts: Codable, Hashable, Sendable {
    public var udp: [Int]
    public var helper: PortHelper?

    /// Lower ones are for macOS's own services, and one of those can be a way out: a Mac
    /// that shares its internet connection looks up any name for whoever asks at port 53.
    public static let range = 1024...65535

    public init(udp: [Int], helper: PortHelper? = nil) {
        self.udp = Set(udp).sorted()
        self.helper = helper
    }

    /// Such as `27510, 27511`.
    public var text: String { udp.map(String.init).joined(separator: ", ") }

    /// What both scripts in `tools/sandbox` need for the ports.
    var toolArguments: [String] { udp.flatMap { ["--udp-port", String($0)] } }

    func validate() throws {
        guard !udp.isEmpty else { throw CoreError.invalidSetting(reason: "there has to be at least one port") }
        if let wrong = udp.first(where: { !Self.range.contains($0) }) {
            throw CoreError.invalidSetting(reason: "\(wrong) can't be such a port. Use one from \(Self.range.lowerBound) to \(Self.range.upperBound)")
        }
        try helper?.validate()
    }
}

/// A Mac program that runs beside the programs in a bottle: it starts before the first one
/// and ends with the last. It's in a sandbox of its own, `tools/sandbox/sandboxed-helper`,
/// which says what it can do.
public struct PortHelper: Codable, Hashable, Sendable {
    /// Its path, without links in it.
    public var program: String
    public var arguments: [String]

    public init(program: String, arguments: [String] = []) {
        self.program = program
        self.arguments = arguments
    }

    public var name: String { URL(filePath: program).lastPathComponent }
    /// It can read everything in here.
    public var folder: String { URL(filePath: program).deletingLastPathComponent().path }

    func validate() throws {
        guard FolderRules.isFullPath(program) else { throw CoreError.invalidSetting(reason: "\"\(program)\" isn't the full path of a program") }
        if arguments.contains(where: { $0.contains("\0") }) { throw CoreError.invalidSetting(reason: "the arguments of \(name) contain a character that isn't allowed") }
    }
}

extension BottleStore {
    /// Opens ports of this Mac to the programs in a bottle, and closes those that were open
    /// before. Nil closes them all.
    ///
    /// A helper can send to any address, so ask the person first. The bottle has to be
    /// stopped, because Wine's server makes the connections and keeps the rules that it
    /// started with.
    @concurrent
    @discardableResult
    public func setPorts(_ id: Bottle.ID, _ ports: LocalPorts?) async throws -> Bottle {
        var ports = ports
        // The sandbox and our checks compare real paths.
        if let helper = ports?.helper { ports?.helper?.program = try LaunchPlan.realPath(helper.program).path }
        try ports?.validate()
        let (_, lock) = try await lock(id)
        defer { lock.release() }
        if let helper = ports?.helper, let problem = problem(with: helper) { throw CoreError.helperNotAllowed(path: helper.program, reason: problem) }
        let bottle = try bottle(id)
        if bottle.settings.ports == ports { return bottle }
        // The server stays for a few seconds after the last program ends.
        _ = try await sessions.waitUntilStopped(paths(id), timeout: .seconds(6))
        try requireStopped(id, name: bottle.name, action: "change the ports of")
        return try save(id) { $0.ports = ports }
    }

    /// Why a program can't be a helper, or nil if it can. Without a period at the end.
    ///
    /// What matters most is that no Windows program may write to its folder. It could put
    /// another program there, and so get out of its own sandbox into the helper's.
    public func problem(with helper: PortHelper) -> String? {
        let file = open(helper.program, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return errno == ENOENT || errno == ENOTDIR ? "there is no such file" : errno == ELOOP ? "it's a link" : posixReason() }
        defer { close(file) }
        var start: UInt32 = 0
        guard pread(file, &start, 4, 0) == 4, [MH_MAGIC_64, FAT_CIGAM, FAT_CIGAM_64].contains(start), access(helper.program, X_OK) == 0 else {
            return "it isn't a program for the Mac. A script doesn't work"
        }
        if let real = FolderRules.path(of: file), real != helper.program { return "it's really \(real)" }

        let folder = helper.folder
        if PersonalFolders(home: folderRules.home).isTooBroadForHelper(URL(filePath: folder)) {
            return "it can read everything in its folder, and other things are in \(folder) too. Put it in a folder of its own"
        }
        do {
            let places = [try FolderRules.realFolder(directory)] + (try list().bottles.flatMap { $0.settings.folders.map(\.path) })
            guard let place = places.first(where: { FolderRules.overlap($0, folder) }) else { return nil }
            return "Windows programs can change what is in \(place). Put it somewhere else"
        } catch {
            return "\(error)"
        }
    }
}
