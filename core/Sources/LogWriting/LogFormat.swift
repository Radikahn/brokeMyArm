import Darwin

/// How logs look on disk.
///
/// A log is one file until it reaches a limit. That file keeps the beginning for
/// good. What follows goes in parts beside it, and only the latest ones are kept:
///
///     2026-12-22 03.06.07.123 game.exe.log                  the beginning
///     2026-12-22 03.06.07.123 game.exe.log.000004194311     a part, named after the position it starts at
///
/// Positions count the bytes of the whole log, including parts that are gone, so
/// they stay valid while a log grows. Every part starts with a new line.
///
/// Each line starts with when it was written and by which program, if that's known:
///
///     2026-12-22 03:06:07.123 [game.exe] 0020:0024:err:module:...
///     2026-12-22 03:06:07.125 [] Hello
///
/// Lines without that are the description at the top, or from an older version.
public enum LogFormat {
    public static func partName(log: String, position: Int64) -> String {
        let digits = String(position)
        return log + "." + String(repeating: "0", count: max(0, 12 - digits.count)) + digits
    }

    /// The position in the name of a part of this log. Nil for other files.
    public static func position(ofPart name: String, log: String) -> Int64? {
        guard name.hasPrefix(log + ".") else { return nil }
        let digits = name.dropFirst(log.count + 1)
        guard digits.count >= 12, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int64(digits)
    }

    /// The length of `2026-12-22 03:06:07.123`.
    static let timeLength = 23
    static let longestName = 60
    /// The longest a prefix can be, including the space at its end.
    public static let longestPrefix = timeLength + 3 + longestName + 1

    /// The parts of the prefix that a line starts with.
    public struct Prefix {
        /// The bytes of the program's name.
        public let program: Range<Int>
        /// Where the text starts.
        public let length: Int
    }

    public static func prefix(of line: UnsafeRawBufferPointer) -> Prefix? {
        guard line.count >= timeLength + 4, line[timeLength] == UInt8(ascii: " "), line[timeLength + 1] == UInt8(ascii: "[") else { return nil }
        for (index, wanted) in "0000-00-00 00:00:00.000".utf8.enumerated() {
            let isRight = wanted == UInt8(ascii: "0") ? (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(line[index]) : line[index] == wanted
            if !isRight { return nil }
        }
        let start = timeLength + 2
        for index in start..<min(line.count - 1, start + longestName + 1) where line[index] == UInt8(ascii: "]") {
            return line[index + 1] == UInt8(ascii: " ") ? Prefix(program: start..<index, length: index + 2) : nil
        }
        return nil
    }

    /// `0020:0024:err:module:...`, or without the process if Wine wasn't asked for it.
    public struct WineHeader {
        public var process: UInt32?
        /// The bytes of `err`, `warn`, `fixme` or `trace`.
        public var kind: Range<Int>
        /// The bytes of the part of Wine that it's from.
        public var channel: Range<Int>
        public var end: Int
    }

    public static func wineHeader(of line: UnsafeRawBufferPointer) -> WineHeader? {
        var fields: [Range<Int>] = [], start = 0
        fields.reserveCapacity(4)
        for index in 0..<min(line.count, 80) {
            let byte = line[index]
            if byte == UInt8(ascii: ":") {
                fields.append(start..<index)
                start = index + 1
                let hasProcess = fields.count > 1 && isNumber(line, fields[1])
                if fields.count == (hasProcess ? 4 : 3) {
                    guard isNumber(line, fields[0]) else { return nil }
                    let kind = fields[hasProcess ? 2 : 1]
                    guard ["err", "warn", "fixme", "trace"].contains(where: { equal(line, kind, $0) }) else { return nil }
                    return WineHeader(process: hasProcess ? number(line, fields[0]) : nil, kind: kind, channel: fields[hasProcess ? 3 : 2], end: start)
                }
            } else if byte <= UInt8(ascii: " ") {
                return nil
            }
        }
        return nil
    }

    public static func equal(_ line: UnsafeRawBufferPointer, _ range: Range<Int>, _ text: StaticString) -> Bool {
        range.count == text.utf8CodeUnitCount && memcmp(line.baseAddress! + range.lowerBound, text.utf8Start, range.count) == 0
    }

    private static func isNumber(_ line: UnsafeRawBufferPointer, _ range: Range<Int>) -> Bool {
        (4...8).contains(range.count) && range.allSatisfy { hexDigit(line[$0]) != nil }
    }

    private static func number(_ line: UnsafeRawBufferPointer, _ range: Range<Int>) -> UInt32 {
        range.reduce(0) { $0 << 4 | (hexDigit(line[$1]) ?? 0) }
    }

    static func hexDigit(_ byte: UInt8) -> UInt32? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): UInt32(byte - UInt8(ascii: "0"))
        case UInt8(ascii: "a")...UInt8(ascii: "f"): UInt32(byte - UInt8(ascii: "a") + 10)
        case UInt8(ascii: "A")...UInt8(ascii: "F"): UInt32(byte - UInt8(ascii: "A") + 10)
        default: nil
        }
    }
}
