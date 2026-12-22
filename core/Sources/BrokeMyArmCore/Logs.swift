import Foundation

/// The output of one run.
public struct LogFile: Identifiable, Hashable, Sendable {
    public let url: URL
    public let created: Date
    public var id: URL { url }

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

    /// Follows the file as it grows, until `isFinished` returns true and everything
    /// has been read. Skips the first `offset` bytes.
    public func follow(from offset: Int = 0, until isFinished: @escaping @Sendable () async -> Bool) -> AsyncStream<Data> {
        let url = url
        return AsyncStream { continuation in
            let task = Task.detached {
                defer { continuation.finish() }
                guard let file = try? FileHandle(forReadingFrom: url), (try? file.seek(toOffset: UInt64(offset))) != nil else { return }
                while !Task.isCancelled {
                    // Ask first, so that output written just before the end isn't missed.
                    let last = await isFinished()
                    // The last lines may still be on their way through a pipe.
                    if last { try? await Task.sleep(for: .milliseconds(100)) }
                    while let chunk = try? file.read(upToCount: 1 << 16), !chunk.isEmpty { continuation.yield(chunk) }
                    if last { return }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

struct LogStore: Sendable {
    let directory: URL
    private let kept = 20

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
        for old in all().dropFirst(kept - 1) { unlink(old.url.path) }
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

    /// The end of a log, for error messages.
    static func tail(_ url: URL, lines: Int = 15) -> String {
        guard let data = try? Data(contentsOf: url) else { return "" }
        return String(decoding: data.suffix(16_384), as: UTF8.self).split(whereSeparator: \.isNewline).suffix(lines).joined(separator: "\n")
    }
}
