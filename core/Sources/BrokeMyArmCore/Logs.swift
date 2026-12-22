import Foundation
import LogWriting

/// The output of one run. `LogReader` reads it in pieces.
public struct LogFile: Identifiable, Hashable, Sendable {
    /// The beginning of the log. A long one has parts beside it, see `LogFormat`.
    public let url: URL
    public let created: Date
    public var id: URL { url }

    public init(url: URL, created: Date) {
        self.url = url
        self.created = created
    }

    /// The program that wrote it, with only plain letters left in its name. Nil for
    /// the log of setting up Windows.
    public var programName: String? {
        // "2026-12-21 23.55.03.641 game.exe.log", or with a number before the program.
        let parts = url.deletingPathExtension().lastPathComponent.split(separator: " ").dropFirst(2)
        return parts.last.map(String.init)
    }

    public func belongs(to program: String) -> Bool { programName == Self.safe(program) }

    static func safe(_ program: String) -> String {
        String(program.map { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) ? $0 : "_" }.prefix(60))
    }

    /// Whether a program can still add to it. Parts of Windows keep a log open for a
    /// few seconds after the last program has ended.
    public var isBeingWritten: Bool {
        let file = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard file >= 0 else { return false }
        defer { close(file) }
        // Shared, so that two that ask at once don't take each other for the writer.
        return flock(file, LOCK_SH | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }

    /// What it takes on the disk.
    public var size: Int64 { parts().reduce(0) { $0 + $1.size } }

    struct Part: Hashable {
        let url: URL
        /// The position of its first byte in the whole log.
        let start: Int64
        let size: Int64
        var end: Int64 { start + size }
    }

    /// The files that are left of it, in order.
    func parts() -> [Part] {
        let name = url.lastPathComponent, folder = url.deletingLastPathComponent()
        let others = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).compactMap { file in
            LogFormat.position(ofPart: file, log: name).map { (file, $0) }
        }
        return ([(name, 0)] + others.sorted { $0.1 < $1.1 }).compactMap { file, start in
            var info = stat()
            let url = folder.appending(path: file)
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            return Part(url: url, start: start, size: info.st_size)
        }
    }

    /// What was printed, without the times and programs that the log adds. Follows
    /// the log as it grows, until `isFinished` returns true and everything has been
    /// read. Skips the first `offset` bytes.
    public func follow(from offset: Int = 0, until isFinished: @escaping @Sendable () async -> Bool) -> AsyncStream<Data> {
        AsyncStream { continuation in
            let task = Task.detached {
                defer { continuation.finish() }
                let bytes = LogBytes(self)
                var position = Int64(offset), stripper = PrefixStripper()
                while !Task.isCancelled {
                    // Ask first, so that output written just before the end isn't missed.
                    let last = await isFinished()
                    // The last lines may still be on their way through a pipe.
                    if last { try? await Task.sleep(for: .milliseconds(150)) }
                    bytes.refresh()
                    while !Task.isCancelled, let (start, data) = bytes.read(from: position, count: 1 << 16) {
                        position = start + Int64(data.count)
                        let text = stripper.strip(data)
                        if !text.isEmpty { continuation.yield(text) }
                    }
                    if last {
                        if !stripper.rest.isEmpty { continuation.yield(stripper.rest) }
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The log as text, without the times and programs that it adds. Leaves out the
    /// middle of a long one: a program's end is at the end, but what it missed when it
    /// started is at the beginning.
    public func text(limit: Int = 2 << 20) -> String {
        let bytes = LogBytes(self)
        func text(from start: Int64, to end: Int64) -> String {
            var stripper = PrefixStripper(), result = Data(), position = start
            while position < end, let (found, data) = bytes.read(from: position, count: Int(min(1 << 18, end - position))), found < end {
                result += stripper.strip(data)
                position = found + Int64(data.count)
            }
            return String(decoding: result + stripper.rest, as: UTF8.self)
        }
        let stored = bytes.parts.reduce(0) { $0 + $1.size }
        guard stored > limit else { return text(from: 0, to: bytes.end) }
        let beginning = Int64(limit / 4), start = bytes.end - (Int64(limit) - beginning)
        // Start with a whole line, or the prefix of a cut one would stay in.
        let lineStart = bytes.read(from: start, count: 1 << 17).flatMap { found, data in
            data.firstIndex(of: 0x0a).map { found + Int64($0 - data.startIndex) + 1 }
        } ?? start
        return text(from: 0, to: min(beginning, start)) + "\n" + text(from: lineStart, to: bytes.end)
    }
}

/// Takes the time and program off each line of a log that comes in pieces.
struct PrefixStripper {
    /// The start of a line that may still turn out to be a prefix.
    private(set) var rest = Data()
    private var isAtLineStart = true

    mutating func strip(_ new: Data) -> Data {
        let data = rest + new
        var result = Data(capacity: data.count)
        rest = Data()
        data.withUnsafeBytes { bytes in
            var index = 0
            while index < bytes.count {
                let newline = memchr(bytes.baseAddress! + index, 0x0a, bytes.count - index).map { UnsafeRawPointer($0) - bytes.baseAddress! }
                let line = UnsafeRawBufferPointer(rebasing: bytes[index..<(newline.map { $0 + 1 } ?? bytes.count)])
                index += line.count
                if isAtLineStart {
                    if newline == nil && line.count < LogFormat.longestPrefix {
                        rest = Data(line)
                        return
                    }
                    result += line.dropFirst(LogFormat.prefix(of: line)?.length ?? 0)
                } else {
                    result += line
                }
                isAtLineStart = newline != nil
            }
        }
        return result
    }
}

/// Reads bytes of a log by their position, whichever part they're in.
final class LogBytes {
    let log: LogFile
    private(set) var parts: [LogFile.Part] = []
    private var open: (url: URL, file: FileHandle)?

    init(_ log: LogFile) {
        self.log = log
        refresh()
    }

    func refresh() { parts = log.parts() }

    var end: Int64 { parts.last?.end ?? 0 }

    /// Up to `count` bytes at a position, or at the next one that's still there.
    /// Nil at the end.
    func read(from position: Int64, count: Int) -> (start: Int64, data: Data)? {
        for part in parts where part.end > position {
            let start = max(position, part.start)
            // Its part may have been removed since we looked.
            guard let file = file(part.url), (try? file.seek(toOffset: UInt64(start - part.start))) != nil,
                let data = try? file.read(upToCount: Int(min(Int64(count), part.end - start))), !data.isEmpty
            else { continue }
            return (start, data)
        }
        return nil
    }

    private func file(_ url: URL) -> FileHandle? {
        if let open, open.url == url { return open.file }
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        open = (url, file)
        return file
    }
}

struct LogStore: Sendable {
    let directory: URL
    private let kept = 20
    /// What the logs of a bottle may take together before a new one starts, which can
    /// add `LogOutput.Limits().total` to it.
    var budget: Int64 = 100 << 20

    init(_ paths: BottlePaths) { directory = paths.logs }

    /// Newest first.
    func all() -> [LogFile] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        // Names start with the time, so they sort by age.
        return names.filter { $0.hasSuffix(".log") }.sorted(by: >).map { name in
            let url = directory.appending(path: name)
            let created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
            return LogFile(url: url, created: created ?? .distantPast)
        }
    }

    func create(for program: String, header: String) throws -> LogFile {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        makeRoom()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss.SSS"
        let now = Date.now
        let safe = LogFile.safe(program)
        // Two programs can start in the same millisecond.
        var number = 1
        while true {
            let url = directory.appending(path: "\(formatter.string(from: now)) \(number > 1 ? "\(number) " : "")\(safe).log")
            do {
                try Data(header.utf8).write(to: url, options: .withoutOverwriting)
                return LogFile(url: url, created: now)
            } catch CocoaError.fileWriteFileExists where number < 100 {
                number += 1
            } catch {
                throw CoreError.fileProblem(action: "write", path: url.path, reason: error.localizedDescription)
            }
        }
    }

    /// Deletes the oldest logs, but none that a program still writes to.
    private func makeRoom() {
        var total: Int64 = 0
        for (index, log) in all().enumerated() {
            let size = log.size
            if (index >= kept - 1 || total + size > budget) && !log.isBeingWritten {
                // The beginning goes last: without it, nothing would find the rest.
                for part in log.parts().reversed() { unlink(part.url.path) }
            } else {
                total += size
            }
        }
    }

    /// The end of a log, for error messages.
    static func tail(_ url: URL, lines: Int = 15) -> String {
        LogFile(url: url, created: .now).text(limit: 16_384).split(whereSeparator: \.isNewline).suffix(lines).joined(separator: "\n")
    }
}
