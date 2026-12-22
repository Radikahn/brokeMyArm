import Foundation

/// An open directory. Everything here works relative to it and never follows a
/// symlink, so a program that swaps a folder for a link can't redirect us.
final class DirectoryHandle: @unchecked Sendable { // `fd` never changes after init.
    let fd: Int32
    let path: String

    private init(fd: Int32, path: String) {
        self.fd = fd
        self.path = path
    }

    deinit { close(fd) }

    /// Opens a trusted starting point. Links in `path` itself are followed.
    static func open(_ path: String) throws -> DirectoryHandle {
        let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw CoreError.fileProblem(action: "open", path: path, reason: posixReason()) }
        return DirectoryHandle(fd: fd, path: path)
    }

    func child(_ name: String) -> String { path + "/" + name }

    /// Opens a real directory inside this one. Throws for a symlink.
    func open(_ name: String) throws -> DirectoryHandle {
        precondition(!name.contains("/") && name != ".." && !name.isEmpty)
        let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard child >= 0 else {
            if errno == ELOOP || (errno == ENOTDIR && info(name) != nil) {
                throw CoreError.bottleUnsafe(path: self.child(name), reason: "it's a link or a file where a folder should be")
            }
            throw CoreError.fileProblem(action: "open", path: self.child(name), reason: posixReason())
        }
        return DirectoryHandle(fd: child, path: self.child(name))
    }

    /// Details of an entry, or of the link itself if it's a symlink. Nil if absent.
    func info(_ name: String) -> stat? {
        var result = stat()
        return fstatat(fd, name, &result, AT_SYMLINK_NOFOLLOW) == 0 ? result : nil
    }

    func info() throws -> stat {
        var result = stat()
        guard fstat(fd, &result) == 0 else { throw problem("read", nil) }
        return result
    }

    func names() throws -> [String] {
        // A fresh descriptor, because reading a directory moves a shared position.
        let copy = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard copy >= 0 else { throw problem("read", nil) }
        guard let stream = fdopendir(copy) else {
            close(copy)
            throw problem("read", nil)
        }
        defer { closedir(stream) }
        var result: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != "." && name != ".." { result.append(name) }
        }
        return result
    }

    func makeDirectory(_ name: String) throws {
        guard mkdirat(fd, name, 0o700) == 0 else { throw problem("create", name) }
    }

    func removeFile(_ name: String) throws {
        guard unlinkat(fd, name, 0) == 0 || errno == ENOENT else { throw problem("delete", name) }
    }

    func rename(_ from: String, to: String) throws {
        // RENAME_EXCL: fail rather than replace something.
        guard renameatx_np(fd, from, fd, to, UInt32(RENAME_EXCL)) == 0 else { throw problem("rename", from) }
    }

    /// Reads a real file in this directory. Nil if there is none. Throws for a link,
    /// anything else that isn't a file, and files over the limit.
    func read(_ name: String, limit: Int) throws -> Data? {
        // Without O_NONBLOCK, a pipe that nobody writes to would block forever.
        let file = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else {
            if errno == ENOENT { return nil }
            if errno == ELOOP { throw CoreError.bottleUnsafe(path: child(name), reason: "it's a link where a file should be") }
            throw problem("read", name)
        }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw CoreError.fileProblem(action: "read", path: child(name), reason: "it isn't a file") }
        // It can grow after we looked at its size, so go by what was read.
        guard let data = try? handle.read(upToCount: limit + 1) ?? Data() else { throw problem("read", name) }
        guard data.count <= limit else { throw CoreError.fileProblem(action: "read", path: child(name), reason: "it's too big") }
        return data
    }

    /// Writes a file in one step, so that a crash leaves the old one. If a link has
    /// the name, the link is replaced, not what it points to.
    func replaceFile(_ name: String, with data: Data) throws {
        let mode = info(name).flatMap { $0.st_mode & S_IFMT == S_IFREG ? $0.st_mode & 0o777 : nil } ?? 0o600
        let temporary = ".bma-" + UUID().uuidString
        let file = openat(fd, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw problem("write", name) }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            fchmod(file, mode)
            guard renameat(fd, temporary, fd, name) == 0 else { throw problem("write", name) }
        } catch {
            unlinkat(fd, temporary, 0)
            throw error as? CoreError ?? CoreError.fileProblem(action: "write", path: child(name), reason: error.localizedDescription)
        }
    }

    func linkTarget(_ name: String) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX))
        let length = buffer.withUnsafeMutableBytes { readlinkat(fd, name, $0.baseAddress!.assumingMemoryBound(to: CChar.self), $0.count) }
        return length < 0 ? nil : String(decoding: buffer[..<length], as: UTF8.self)
    }

    func makeLink(_ name: String, to target: String) throws {
        guard symlinkat(target, fd, name) == 0 else { throw problem("create", name) }
    }

    /// Deletes a directory and its contents. Links are removed, not followed, and
    /// other disks mounted inside it are left alone.
    func removeTree(_ name: String) throws {
        try removeTree(name, device: info().st_dev)
    }

    private func removeTree(_ name: String, device: dev_t) throws {
        do {
            let directory = try open(name)
            guard try directory.info().st_dev == device else {
                throw CoreError.bottleUnsafe(path: directory.path, reason: "another disk is mounted there")
            }
            for entry in try directory.names() {
                guard let info = directory.info(entry) else { continue }
                if info.st_mode & S_IFMT == S_IFDIR {
                    try directory.removeTree(entry, device: device)
                } else {
                    try directory.removeFile(entry)
                }
            }
        }
        guard unlinkat(fd, name, AT_REMOVEDIR) == 0 else { throw problem("delete", name) }
    }

    /// Calls `body` with every symlink in this directory and the ones below it.
    func forEachLink(_ body: (DirectoryHandle, String, _ target: String) throws -> Void) throws {
        for entry in try names() {
            guard let info = info(entry) else { continue }
            switch info.st_mode & S_IFMT {
            case S_IFLNK: if let target = linkTarget(entry) { try body(self, entry, target) }
            case S_IFDIR: try open(entry).forEachLink(body)
            default: break
            }
        }
    }

    private func problem(_ action: String, _ name: String?) -> CoreError {
        let reason = posixReason()
        return .fileProblem(action: action, path: name.map(child) ?? path, reason: reason)
    }

    // MARK: Locking

    /// Takes a lock that other processes respect. It's released when the returned
    /// value goes away, or if this process dies.
    func lock(timeout: Duration = .seconds(10)) async throws -> Lock {
        // A separate open, because the lock belongs to the descriptor.
        let copy = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard copy >= 0 else { throw problem("open", nil) }
        let lock = Lock(fd: copy)
        let deadline = ContinuousClock.now + timeout
        while flock(copy, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else { throw problem("lock", nil) }
            guard ContinuousClock.now < deadline else { throw CoreError.bottleBusy }
            try await Task.sleep(for: .milliseconds(50))
        }
        return lock
    }

    /// Takes the lock if nobody has it.
    func tryLock() -> Lock? {
        let copy = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard copy >= 0 else { return nil }
        let lock = Lock(fd: copy)
        return flock(copy, LOCK_EX | LOCK_NB) == 0 ? lock : nil
    }

    final class Lock: @unchecked Sendable { // `fd` never changes after init.
        private let fd: Int32
        fileprivate init(fd: Int32) { self.fd = fd }
        func release() { flock(fd, LOCK_UN) }
        deinit { close(fd) }
    }
}
