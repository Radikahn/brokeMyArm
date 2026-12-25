import Darwin

/// Writes a log to disk: the beginning, and then the latest parts.
public struct LogOutput: ~Copyable {
    public struct Limits: Sendable {
        /// How much of the beginning stays.
        public var beginning = 4 << 20
        public var part = 4 << 20
        public var parts = 3
        public init(beginning: Int = 4 << 20, part: Int = 4 << 20, parts: Int = 3) {
            self.beginning = beginning
            self.part = part
            self.parts = parts
        }
        /// The most that one log takes, give or take a few lines.
        public var total: Int { beginning + part * parts }
    }

    private let folder: Int32
    private let name: String
    private let limits: Limits
    /// The beginning. It stays open because the lock on it says that we're writing.
    private let first: Int32
    private var current: Int32
    private var currentSize: Int
    private var position: Int64
    private var parts: [Int64]

    /// Continues a log, or starts one. Nil if it can't be written.
    ///
    /// Keeps the folder open, so that the log can move with its bottle.
    public init?(path: String, limits: Limits = Limits()) {
        name = path.lastIndex(of: "/").map { String(path[path.index(after: $0)...]) } ?? path
        self.limits = limits
        folder = open(Self.folder(of: path), O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        first = folder < 0 ? -1 : openat(folder, name, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
        current = first
        currentSize = first < 0 ? 0 : Self.size(first)
        position = Int64(currentSize)
        parts = []
        guard first >= 0 else {
            if folder >= 0 { close(folder) }
            return nil
        }
        flock(first, LOCK_EX | LOCK_NB)
        parts = Self.existingParts(folder, name)
        if let last = parts.last {
            let part = openat(folder, LogFormat.partName(log: name, position: last), O_WRONLY | O_APPEND | O_NOFOLLOW | O_CLOEXEC)
            if part >= 0 {
                current = part
                currentSize = Self.size(part)
                position = last + Int64(currentSize)
            }
        }
    }

    static func folder(of path: String) -> String {
        path.lastIndex(of: "/").map { path[..<$0].isEmpty ? "/" : String(path[..<$0]) } ?? "."
    }

    deinit {
        if current != first { close(current) }
        close(first)
        close(folder)
    }

    /// Whether a new part is long due. It only waits for the end of a line, and a program
    /// that never ends one would fill the disk.
    var waitsTooLong: Bool { currentSize >= 2 * (current == first ? limits.beginning : limits.part) }

    /// Adds whole or unfinished lines. Returns false if the disk didn't take all of it.
    public mutating func write(_ data: [UInt8], startsLine: Bool) -> Bool {
        if data.isEmpty { return true }
        if startsLine && currentSize >= (current == first ? limits.beginning : limits.part) { startPart() }
        return data.withUnsafeBytes { bytes in
            var written = 0
            while written < bytes.count {
                let count = Darwin.write(current, bytes.baseAddress! + written, bytes.count - written)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }
                written += count
                currentSize += count
                position += Int64(count)
            }
            return true
        }
    }

    private mutating func startPart() {
        let file = openat(folder, LogFormat.partName(log: name, position: position), O_WRONLY | O_CREAT | O_EXCL | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
        // Otherwise the current one gets longer than it should, which is better than nothing.
        guard file >= 0 else { return }
        if current != first { close(current) }
        current = file
        currentSize = 0
        parts.append(position)
        while parts.count > limits.parts { unlinkat(folder, LogFormat.partName(log: name, position: parts.removeFirst()), 0) }
    }

    private static func size(_ file: Int32) -> Int {
        var info = stat()
        return fstat(file, &info) == 0 ? Int(info.st_size) : 0
    }

    private static func existingParts(_ folder: Int32, _ name: String) -> [Int64] {
        let copy = dup(folder)
        guard copy >= 0, let directory = fdopendir(copy) else { return [] }
        defer { closedir(directory) }
        var found: [Int64] = []
        while let entry = readdir(directory) {
            let entryName = withUnsafeBytes(of: &entry.pointee.d_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if let position = LogFormat.position(ofPart: entryName, log: name) { found.append(position) }
        }
        return found.sorted()
    }
}
