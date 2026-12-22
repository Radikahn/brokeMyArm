import Foundation

public struct CopyProgress: Hashable, Sendable {
    public var copied: Int64
    public var total: Int64
    public var fraction: Double { total > 0 ? min(1, Double(copied) / Double(total)) : 1 }
}

/// What copying a game into a bottle will take.
public struct CopyEstimate: Hashable, Sendable {
    /// A clone shares its contents with the original until either changes, so it's
    /// instant and takes no space.
    public let isClone: Bool
    public let size: Int64
    public let available: Int64

    /// Windows itself, and some room for saved games.
    static let reserve: Int64 = 1_500_000_000
    /// Room for saved games on a disk that only gets the game. Windows is elsewhere.
    static let savesReserve: Int64 = 100_000_000
    private(set) var reserve = Self.reserve
    public var needed: Int64 { (isClone ? 0 : size) + reserve }
    public var fits: Bool { available >= needed }

    init(isClone: Bool, size: Int64, available: Int64) {
        self.isClone = isClone
        self.size = size
        self.available = available
    }

    /// For a copy to another disk than the bottles'.
    func onAnotherDisk() -> CopyEstimate {
        var copy = self
        copy.reserve = Self.savesReserve
        return copy
    }

    /// - Parameter directory: Where the copy goes. It doesn't have to exist yet.
    public init(from source: URL, size: Int64, to directory: URL) {
        var existing = directory.standardizedFileURL
        while !FileManager.default.fileExists(atPath: existing.path) && existing.pathComponents.count > 1 { existing.deleteLastPathComponent() }
        let keys: Set<URLResourceKey> = [.volumeSupportsFileCloningKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        let values = try? existing.resourceValues(forKeys: keys)
        var from = stat(), to = stat()
        let isSameDisk = stat(source.path, &from) == 0 && stat(existing.path, &to) == 0 && from.st_dev == to.st_dev
        // The first number counts what macOS would clear for us, but is 0 on some disks.
        let important = values?.volumeAvailableCapacityForImportantUsage ?? 0
        self.init(isClone: isSameDisk && values?.volumeSupportsFileCloning == true, size: size,
                  available: max(important, Int64(values?.volumeAvailableCapacity ?? 0)))
    }
}

enum FileCopy {
    /// Copies a file or folder, as a clone if the disk can do that. Links are copied
    /// as links. The task's cancellation stops it, leaving a part behind.
    static func copy(_ source: String, to destination: String, total: Int64, clones: Bool = true, progress: (CopyProgress) -> Void) throws {
        // `copyfile` would put the copy inside a folder that's already there.
        var info = stat()
        guard lstat(destination, &info) != 0 else { throw CoreError.fileProblem(action: "copy", path: source, reason: posixReason(EEXIST)) }
        if clones {
            if clonefile(source, destination, UInt32(CLONE_NOFOLLOW | CLONE_NOOWNERCOPY)) == 0 { return }
            guard errno == ENOTSUP || errno == EXDEV else {
                throw CoreError.fileProblem(action: "copy", path: source, reason: posixReason())
            }
        }
        try withoutActuallyEscaping(progress) { progress in
            let tracker = Tracker(total: total, report: progress)
            tracker.skipsHiddenParts = [source, (destination as NSString).deletingLastPathComponent].contains(where: keepsPartsInHiddenFiles)
            guard let state = copyfile_state_alloc() else { throw CoreError.fileProblem(action: "copy", path: source, reason: posixReason()) }
            defer { copyfile_state_free(state) }
            let callback: copyfile_callback_t = { what, stage, state, path, _, context in
                let tracker = Unmanaged<Tracker>.fromOpaque(context!).takeUnretainedValue()
                return tracker.step(what: what, stage: stage, state: state, path: path)
            }
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(tracker).toOpaque())
            // Access lists stay behind: one that forbids deleting would lock the bottle.
            let flags = copyfile_flags_t(COPYFILE_DATA | COPYFILE_STAT | COPYFILE_XATTR | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW | COPYFILE_EXCL)
            let result = copyfile(source, destination, state, flags)
            let code = errno
            try Task.checkCancellation()
            guard result == 0 else {
                throw CoreError.fileProblem(action: "copy", path: tracker.failedPath ?? source, reason: posixReason(tracker.failure ?? code))
            }
        }
    }

    private final class Tracker {
        let total: Int64
        let report: (CopyProgress) -> Void
        var finished: Int64 = 0
        var last = ContinuousClock.now - .seconds(1)
        var failedPath: String?
        var skipsHiddenParts = false
        var failure: Int32?

        init(total: Int64, report: @escaping (CopyProgress) -> Void) {
            self.total = total
            self.report = report
        }

        func step(what: Int32, stage: Int32, state: copyfile_state_t?, path: UnsafePointer<CChar>?) -> Int32 {
            if Task.isCancelled { return COPYFILE_QUIT }
            if stage == COPYFILE_ERR {
                failure = errno
                failedPath = path.map { String(cString: $0) }
                return COPYFILE_QUIT
            }
            if skipsHiddenParts, what == COPYFILE_RECURSE_FILE, stage == COPYFILE_START, let path, FileCopy.isHiddenPart(String(cString: path)) { return COPYFILE_SKIP }
            var current: off_t = 0
            if what == COPYFILE_COPY_DATA, let state { copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &current) }
            if what == COPYFILE_RECURSE_FILE && stage == COPYFILE_FINISH, let path {
                var info = stat()
                if lstat(path, &info) == 0 { finished += info.st_size }
            }
            let now = ContinuousClock.now
            if now - last > .milliseconds(100) {
                last = now
                report(CopyProgress(copied: min(total, finished + current), total: total))
            }
            return COPYFILE_CONTINUE
        }
    }

    /// exFAT and FAT have no place for what macOS notes about a file, such as `play.exe`, so
    /// it goes into `._play.exe`. macOS copies the notes with the file. Copying the hidden
    /// file too would leave it behind on other disks, and fail on the way back.
    private static func keepsPartsInHiddenFiles(_ path: String) -> Bool {
        var disk = statfs()
        guard statfs(path, &disk) == 0 else { return false }
        return ["exfat", "msdos"].contains(withUnsafeBytes(of: disk.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
    }

    static func isHiddenPart(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return name.hasPrefix("._") && access((path as NSString).deletingLastPathComponent + "/" + name.dropFirst(2), F_OK) == 0
    }

    /// Lets the owner change and delete everything in a copy. Files from a DVD, or
    /// ones locked in Finder, would otherwise keep a game from saving its settings.
    static func makeWritable(_ path: String) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        if info.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND) != 0 { lchflags(path, info.st_flags & ~UInt32(UF_IMMUTABLE | UF_APPEND)) }
        let isFolder = info.st_mode & S_IFMT == S_IFDIR
        guard isFolder || info.st_mode & S_IFMT == S_IFREG else { return }
        let wanted = info.st_mode | (isFolder ? 0o700 : 0o600)
        if wanted != info.st_mode { chmod(path, wanted & 0o7777) }
        guard isFolder, let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return }
        for name in names { makeWritable(path + "/" + name) }
    }
}
