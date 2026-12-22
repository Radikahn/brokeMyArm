import Foundation
import os

/// Reads the text files in which Wine keeps a bottle's registry, `system.reg` and
/// `user.reg`. Wine writes them about half a minute after a change and when it ends.
/// Programs choose what's in them, so anything that isn't as Wine writes it is skipped.
struct WineRegistry {
    struct Key: Hashable {
        /// The last part of its path.
        let name: String
        /// The values that are text, by their name in lowercase.
        let texts: [String: String]
    }

    let data: Data
    static let fileLimit = 1 << 26, keyLimit = 5000

    /// What has been read, by the file and the paths in it. The app asks for every
    /// launcher's games once a second, and the file is several MB.
    private static let cache = OSAllocatedUnfairLock(initialState: [String: (stamp: [Int], keys: [Key])]())

    /// The keys directly in `paths` of a registry file. Nil if there is no file. It's
    /// read again only when its size, date or identity changed.
    static func keys(in paths: [String], file name: String, of folder: DirectoryHandle) throws -> [Key]? {
        guard let info = folder.info(name) else { return nil }
        let id = ([folder.child(name)] + paths).joined(separator: "\n")
        // Looked at before the file is read, so that a change during it is seen next time.
        let stamp = [Int(info.st_dev), Int(info.st_ino), Int(info.st_mode), Int(info.st_size), info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
        if let known = cache.withLock({ $0[id] }), known.stamp == stamp { return known.keys }
        guard let data = try folder.read(name, limit: fileLimit) else { return nil }
        let keys = paths.flatMap(WineRegistry(data: data).keys)
        cache.withLock { $0[id] = (stamp, keys) }
        return keys
    }

    /// The keys directly in `path`, such as `Software\Name`. Case doesn't matter.
    func keys(in path: String) -> [Key] {
        // Two backslashes separate the parts of a path in the file.
        let start = Array(("[" + path.split(separator: "\\").joined(separator: #"\\"#) + #"\\"#).lowercased().utf8)
        var result: [Key] = []
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var position = 0, name: String?, texts: [String: String] = [:]
            func finish() {
                if let name { result.append(Key(name: name, texts: texts)) }
                name = nil
                texts = [:]
            }
            while position < bytes.count, result.count < Self.keyLimit {
                let rest = bytes.count - position
                let end = memchr(bytes.baseAddress! + position, 10, rest).map { bytes.baseAddress!.distance(to: $0) } ?? bytes.count
                let line = UnsafeRawBufferPointer(rebasing: bytes[position..<end])
                position = end + 1
                if line.first == UInt8(ascii: "[") {
                    finish()
                    guard line.count > start.count, zip(line, start).allSatisfy({ Self.lowercase($0) == $1 }) else { continue }
                    var index = start.count
                    // A backslash in the name means that it's a key inside a key.
                    if let last = Self.text(line, &index, until: UInt8(ascii: "]")), !last.isEmpty, !last.contains("\\") { name = last }
                } else if name != nil, line.first == UInt8(ascii: "\""), texts.count < 200 {
                    var index = 1
                    guard let key = Self.text(line, &index, until: UInt8(ascii: "\"")), index < line.count, line[index] == UInt8(ascii: "=") else { continue }
                    index += 1
                    // Text with variables such as %PATH% is marked.
                    if line[index...].starts(with: Self.expandable) { index += Self.expandable.count }
                    guard index < line.count, line[index] == UInt8(ascii: "\"") else { continue }
                    index += 1
                    if let value = Self.text(line, &index, until: UInt8(ascii: "\"")) { texts[key.lowercased()] = value }
                }
            }
            finish()
        }
        return result
    }

    private static let expandable = Array("str(2):".utf8)

    private static func lowercase(_ byte: UInt8) -> UInt8 { (65...90).contains(byte) ? byte + 32 : byte }

    /// Undoes what `dump_strW` in Wine's `server/unicode.c` does. Nil if the end is missing.
    private static func text(_ line: UnsafeRawBufferPointer, _ index: inout Int, until end: UInt8) -> String? {
        var units: [UInt16] = []
        func number(_ base: Int, _ digits: Int) -> UInt16 {
            var value = 0, count = 0
            while count < digits, index < line.count, let digit = Character(UnicodeScalar(line[index])).hexDigitValue, digit < base {
                value = value * base + digit
                index += 1
                count += 1
            }
            return UInt16(truncatingIfNeeded: value)
        }
        while index < line.count {
            let byte = line[index]
            index += 1
            if byte == end { return String(decoding: units, as: UTF16.self) }
            guard byte == UInt8(ascii: "\\") else { units.append(UInt16(byte)); continue }
            guard index < line.count else { return nil }
            let escaped = line[index]
            switch escaped {
            case UInt8(ascii: "x"): index += 1; units.append(number(16, 4))
            case UInt8(ascii: "0")...UInt8(ascii: "7"): units.append(number(8, 3))
            default:
                index += 1
                let control: [UInt8: UInt16] = [97: 7, 98: 8, 116: 9, 110: 10, 118: 11, 102: 12, 114: 13, 101: 27]
                units.append(control[escaped] ?? UInt16(escaped))
            }
        }
        return nil
    }
}
