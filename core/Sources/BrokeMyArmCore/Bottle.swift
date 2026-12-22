import Foundation

/// An isolated Windows environment.
public struct Bottle: Identifiable, Hashable, Sendable {
    /// Also the name of the bottle's directory. It's always a UUID, so it can't
    /// be used to reach any other path, and renaming a bottle moves no files.
    public struct ID: Hashable, Sendable, Codable, CustomStringConvertible {
        public let uuid: UUID
        public init(_ uuid: UUID = UUID()) { self.uuid = uuid }
        /// Accepts only the exact form used for directory names.
        public init?(_ text: String) {
            guard let uuid = UUID(uuidString: text), uuid.uuidString == text else { return nil }
            self.uuid = uuid
        }
        public var description: String { uuid.uuidString }
    }

    public let id: ID
    public let paths: BottlePaths
    public let settings: BottleSettings

    public var name: String { settings.name }
}

/// Where a bottle keeps its parts.
///
/// Programs may write to `data`. The settings, logs and session record sit beside
/// it, out of a sandboxed program's reach, because they decide what runs next.
public struct BottlePaths: Hashable, Sendable {
    public let directory: URL

    public var settings: URL { directory.appending(path: BottleSettings.fileName) }
    public var logs: URL { directory.appending(path: "logs", directoryHint: .isDirectory) }
    var session: URL { directory.appending(path: "session.json") }
    /// Beside `data`, out of a sandboxed program's reach.
    var snapshots: URL { directory.appending(path: "snapshots", directoryHint: .isDirectory) }

    /// The run directory that tools/sandbox/sandboxed-wine works with.
    public var data: URL { directory.appending(path: "data", directoryHint: .isDirectory) }
    public var prefix: URL { data.appending(path: "prefix", directoryHint: .isDirectory) }
    public var driveC: URL { prefix.appending(path: "drive_c", directoryHint: .isDirectory) }
    /// Stands in for the Mac home folder while programs run.
    public var home: URL { data.appending(path: "home", directoryHint: .isDirectory) }
    public var temporary: URL { data.appending(path: "tmp", directoryHint: .isDirectory) }

    /// Throws if a program has replaced one of the folders with a link, which
    /// would send Wine to someone else's files.
    func checkFolders() throws {
        let data = try DirectoryHandle.open(directory.path).open("data")
        for name in ["prefix", "home", "tmp"] { _ = try data.open(name) }
        _ = try data.open("prefix").open("drive_c")
    }
}

/// A bottle whose settings can't be used. It can still be deleted by its ID.
public struct DamagedBottle: Identifiable, Sendable {
    public let id: Bottle.ID
    public let paths: BottlePaths
    public let error: CoreError
}
