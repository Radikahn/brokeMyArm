import Foundation
import LogWriting

/// How much a line matters.
public enum LogSeverity: Int, Comparable, CaseIterable, Sendable, Codable {
    /// Only useful to someone who looks into a problem in detail.
    case detail
    /// What programs print, and things that Wine doesn't support yet.
    case info
    case warning
    case error

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// One line of a log. What it says comes from the Windows program, so don't trust it.
public struct LogLine: Identifiable, Hashable, Sendable {
    /// Where it starts in the log. It stays the same while the log grows.
    public let position: Int64
    /// Nil in the description at the top, and in logs from older versions.
    public let time: Date?
    /// The file name of the program that wrote it, such as `game.exe`. Nil when it
    /// isn't known: what a program prints itself doesn't say where it's from.
    public let program: String?
    public let severity: LogSeverity
    /// Without control characters and ones that change the direction of text.
    public let text: String
    /// Stands for a part of the log that was removed to keep it small.
    public var isGap = false

    public var id: Int64 { position }
}

public struct LogFilter: Hashable, Sendable {
    /// Nil for all lines.
    public var severity: LogSeverity?
    /// The file name of a program, in any case.
    public var program: String?
    /// Text that the line contains, in any case.
    public var text: String

    public init(severity: LogSeverity? = nil, program: String? = nil, text: String = "") {
        self.severity = severity
        self.program = program
        self.text = text
    }

    public var isEmpty: Bool { severity == nil && program == nil && text.isEmpty }
}

public struct LogPage: Sendable {
    /// From old to new. May be empty although there is more: see `isAtStart` and `isAtEnd`.
    public var lines: [LogLine] = []
    /// The part of the log that was looked at. To go on, read `.earlier` from
    /// `start`, or `.later` from `end`.
    public var start: Int64
    public var end: Int64
    public var isAtStart = false
    /// Nothing more for now. A log that is being written can grow.
    public var isAtEnd = false
}

/// Reads a log in pieces, from any position in either direction. Never holds more
/// than a few megabytes, however long the log is. Use it off the main thread.
public struct LogReader: Sendable {
    public enum Direction: Sendable { case earlier, later }

    public let log: LogFile
    /// How much one call looks through, so that a search with few results returns often.
    var scanLimit = 4 << 20
    private static let block = 1 << 16
    /// Older logs can have lines of any length. Longer ones are cut.
    private static let longestLine = 1 << 20

    public init(_ log: LogFile) { self.log = log }

    /// - Parameters:
    ///   - position: Usually from an earlier page. Nil for the beginning, or for the
    ///     end when reading `.earlier`. If it's in the middle of a line, reading starts
    ///     with the next whole one in that direction.
    ///   - limit: How many lines to return at most.
    public func read(_ direction: Direction, from position: Int64? = nil, limit: Int = 500, matching filter: LogFilter = LogFilter()) -> LogPage {
        // Ask first: a line without an end is finished if nobody writes any more.
        let isBeingWritten = log.isBeingWritten
        let bytes = LogBytes(log)
        let matcher = Matcher(filter)
        return direction == .later
            ? later(bytes, max(0, position ?? 0), max(1, limit), matcher, isBeingWritten)
            : earlier(bytes, min(bytes.end, max(0, position ?? bytes.end)), max(1, limit), matcher, isBeingWritten)
    }

    private func later(_ bytes: LogBytes, _ from: Int64, _ limit: Int, _ matcher: Matcher, _ isBeingWritten: Bool) -> LogPage {
        var page = LogPage(start: from, end: from), position = from, scanned = 0
        page.isAtStart = from == 0
        // Whether the position is in the middle of a line.
        if from > 0, let (start, data) = bytes.read(from: from - 1, count: 1), start == from - 1, data.first != 0x0a {
            position = endOfLine(bytes, from) ?? bytes.end
            page.start = position
        }
        page.end = position
        while page.lines.count < limit && scanned < scanLimit {
            guard case (let start, var data)? = bytes.read(from: position, count: Self.block) else {
                page.isAtEnd = true
                return page
            }
            if start > position {
                page.lines.append(gap(from: position, to: start))
                position = start
                page.end = position
                continue
            }
            // Get to the end of at least one line, unless its part ends first.
            while !data.contains(0x0a), data.count < Self.longestLine, let more = bytes.read(from: start + Int64(data.count), count: Self.block),
                more.start == start + Int64(data.count) { data += more.data }
            let isLast = start + Int64(data.count) >= bytes.end
            var used = 0
            data.withUnsafeBytes { all in
                while used < all.count && page.lines.count < limit {
                    let rest = UnsafeRawBufferPointer(rebasing: all[used...])
                    let newline = memchr(rest.baseAddress!, 0x0a, rest.count).map { UnsafeRawPointer($0) - rest.baseAddress! }
                    // The rest of the line is in the next block, or not written yet.
                    if newline == nil && !(used == 0 && all.count >= Self.longestLine) && !(isLast && !isBeingWritten) { break }
                    let line = UnsafeRawBufferPointer(rebasing: rest[..<(newline ?? rest.count)])
                    if let found = matcher.line(line, at: start + Int64(used)) { page.lines.append(found) }
                    used += line.count + (newline == nil ? 0 : 1)
                }
            }
            scanned += used
            position = start + Int64(used)
            page.end = position
            if used == 0 {
                page.isAtEnd = true
                return page
            }
        }
        page.isAtEnd = page.end >= bytes.end
        return page
    }

    private func earlier(_ bytes: LogBytes, _ from: Int64, _ limit: Int, _ matcher: Matcher, _ isBeingWritten: Bool) -> LogPage {
        var page = LogPage(start: from, end: from), scanned = 0
        var found: [LogLine] = []
        var position = from, isFirst = true
        page.isAtEnd = from >= bytes.end
        parts: for part in bytes.parts.reversed() where part.start < position {
            if part.end < position && !isFirst {
                found.append(gap(from: part.end, to: position))
                position = part.end
                page.start = position
            }
            position = min(position, part.end)
            var block = Self.block
            while position > part.start {
                if found.count >= limit || scanned >= scanLimit { break parts }
                let start = max(part.start, position - Int64(block))
                guard let (_, data) = bytes.read(from: start, count: Int(position - start)).flatMap({ $0.start == start ? $0 : nil }) else { break parts }
                // `position` is the end of a line, except perhaps at the very first.
                var end = data.count
                if isFirst, data.last != 0x0a, position < bytes.end || isBeingWritten {
                    guard let newline = data.lastIndex(of: 0x0a) else {
                        if start == part.start || block >= Self.longestLine {
                            position = start
                            page.start = start
                            page.end = start
                        }
                        block *= 2
                        continue
                    }
                    end = newline + 1
                    page.end = start + Int64(end)
                    position = page.end
                }
                var firstLine = 0
                if start > part.start {
                    // The block probably starts in the middle of a line.
                    guard let newline = data[..<max(0, end - 1)].firstIndex(of: 0x0a) else {
                        if block < Self.longestLine {
                            block *= 2
                            continue
                        }
                        firstLine = 0
                        isFirst = false
                        append(data, firstLine, end, start, &found, &position, limit, matcher)
                        page.start = position
                        continue
                    }
                    firstLine = newline + 1
                }
                isFirst = false
                scanned += end - firstLine
                append(data, firstLine, end, start, &found, &position, limit, matcher)
                page.start = position
                block = Self.block
            }
        }
        page.isAtStart = page.start <= 0
        page.lines = found.reversed()
        return page
    }

    /// Goes backward through the lines in `data[first..<end]` and moves `position` to
    /// the start of the last one it looked at.
    private func append(_ data: Data, _ first: Int, _ end: Int, _ start: Int64, _ found: inout [LogLine], _ position: inout Int64, _ limit: Int, _ matcher: Matcher) {
        data.withUnsafeBytes { all in
            var end = end
            while end > first && found.count < limit {
                let textEnd = all[end - 1] == 0x0a ? end - 1 : end
                var lineStart = textEnd
                while lineStart > first && all[lineStart - 1] != 0x0a { lineStart -= 1 }
                if let line = matcher.line(UnsafeRawBufferPointer(rebasing: all[lineStart..<textEnd]), at: start + Int64(lineStart)) { found.append(line) }
                end = lineStart
            }
            position = start + Int64(end)
        }
    }

    private func endOfLine(_ bytes: LogBytes, _ from: Int64) -> Int64? {
        var position = from
        while let (start, data) = bytes.read(from: position, count: Self.block) {
            // The next part starts with a new line.
            if start > position { return start }
            if let newline = data.firstIndex(of: 0x0a) { return start + Int64(newline - data.startIndex) + 1 }
            position = start + Int64(data.count)
        }
        return nil
    }

    private func gap(from start: Int64, to end: Int64) -> LogLine {
        LogLine(position: start, time: nil, program: nil, severity: .info,
                text: "(\((end - start).formatted(.byteCount(style: .file))) were removed here to keep the log small)", isGap: true)
    }
}

extension LogReader {
    /// Whether a line is an error that Wine prints at every start here, and that never matters.
    public static func isUsual(_ line: String) -> Bool {
        var line = line
        return line.withUTF8 { $0.isEmpty ? false : Matcher.isUsual(UnsafeRawBufferPointer($0)) }
    }
}

/// Takes lines apart, and drops the ones that a filter doesn't want as early as possible.
private struct Matcher {
    private let filter: LogFilter
    /// Lowercase, if plain comparing of bytes is enough.
    private let needle: [UInt8]?
    private let program: [UInt8]?

    init(_ filter: LogFilter) {
        self.filter = filter
        needle = filter.text.utf8.allSatisfy { $0 < 0x80 } ? filter.text.utf8.map(Self.lowercase) : nil
        program = filter.program.map { Array($0.lowercased().utf8) }
    }

    func line(_ all: UnsafeRawBufferPointer, at position: Int64) -> LogLine? {
        let prefix = LogFormat.prefix(of: all)
        let text = UnsafeRawBufferPointer(rebasing: all[(prefix?.length ?? 0)...])
        let severity = Self.severity(text)
        if let wanted = filter.severity, severity < wanted { return nil }
        let name = prefix.flatMap { $0.program.isEmpty ? nil : String(decoding: all[$0.program], as: UTF8.self) }
        if let program { guard let name, Array(name.lowercased().utf8) == program else { return nil } }
        if let needle, !needle.isEmpty, !Self.contains(text, needle) { return nil }
        let string = Self.string(text)
        if needle == nil && !string.localizedCaseInsensitiveContains(filter.text) { return nil }
        return LogLine(position: position, time: prefix == nil ? nil : Self.time(all), program: name, severity: severity, text: string)
    }

    private static func lowercase(_ byte: UInt8) -> UInt8 { (0x41...0x5a).contains(byte) ? byte + 0x20 : byte }

    private static func contains(_ text: UnsafeRawBufferPointer, _ needle: [UInt8]) -> Bool {
        guard text.count >= needle.count else { return false }
        let first = needle[0]
        return needle.withUnsafeBufferPointer { needle in
            for start in 0...(text.count - needle.count) where lowercase(text[start]) == first {
                var length = 1
                while length < needle.count && lowercase(text[start + length]) == needle[length] { length += 1 }
                if length == needle.count { return true }
            }
            return false
        }
    }

    /// Errors that Wine prints at every start here, and that never matter: we turn off
    /// its menu builder, it has no driver for Bluetooth, and it names the renderer that we
    /// chose for its own Direct3D, even if DXMT draws the game.
    static func isUsual(_ text: UnsafeRawBufferPointer) -> Bool {
        func contains(_ part: StaticString) -> Bool { memmem(text.baseAddress!, text.count, part.utf8Start, part.utf8CodeUnitCount) != nil }
        return contains("winemenubuilder.exe -a -r") || contains("Services\\\\winebth\"")
            || contains("winediag:wined3d_dll_init Using the ")
    }

    static func severity(_ text: UnsafeRawBufferPointer) -> LogSeverity {
        if let header = LogFormat.wineHeader(of: text) {
            if LogFormat.equal(text, header.kind, "err") { return isUsual(text) ? .info : .error }
            if LogFormat.equal(text, header.kind, "warn") { return .warning }
            return LogFormat.equal(text, header.kind, "trace") ? .detail : .info
        }
        func starts(_ start: StaticString) -> Bool {
            text.count >= start.utf8CodeUnitCount && memcmp(text.baseAddress!, start.utf8Start, start.utf8CodeUnitCount) == 0
        }
        // Wine's own words for a crash, DXMT, and MoltenVK.
        if starts("wine: ") || starts("err: ") || starts("[mvk-error]") { return .error }
        if starts("warn: ") || starts("[mvk-warn]") { return .warning }
        if starts("debug: ") || starts("trace: ") || starts("[mvk-debug]") { return .detail }
        return .info
    }

    private static func string(_ text: UnsafeRawBufferPointer) -> String {
        if !text.contains(where: { $0 < 0x20 || $0 >= 0x7f }) { return String(decoding: text, as: UTF8.self) }
        // Tabs become spaces. Other control characters, and ones that change the
        // direction of text, could fake or hide something.
        let scalars = String(decoding: text, as: UTF8.self).unicodeScalars
        return String(String.UnicodeScalarView(scalars.compactMap { scalar in
            if scalar == "\t" { return " " }
            let isHidden = scalar.properties.generalCategory == .control || ("\u{202A}"..."\u{202E}").contains(scalar) || ("\u{2066}"..."\u{2069}").contains(scalar)
            return isHidden ? nil : scalar
        }))
    }

    /// From `2026-12-22 03:06:07.123`, which `LogFormat.prefix` has checked.
    private static func time(_ line: UnsafeRawBufferPointer) -> Date? {
        func number(_ start: Int, _ count: Int) -> Int32 { (start..<start + count).reduce(0) { $0 * 10 + Int32(line[$1] - 0x30) } }
        var parts = tm()
        parts.tm_year = number(0, 4) - 1900
        parts.tm_mon = number(5, 2) - 1
        parts.tm_mday = number(8, 2)
        parts.tm_hour = number(11, 2)
        parts.tm_min = number(14, 2)
        parts.tm_sec = number(17, 2)
        parts.tm_isdst = -1
        let seconds = mktime(&parts)
        return seconds == -1 ? nil : Date(timeIntervalSince1970: Double(seconds) + Double(number(20, 3)) / 1000)
    }
}
