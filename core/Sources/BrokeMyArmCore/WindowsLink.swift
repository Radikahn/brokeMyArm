import Darwin

/// Follows the links that Windows programs make. Wine keeps one as an empty folder or
/// file called `NAME?`, with the target in an attribute, so macOS doesn't follow it.
/// The EA app has one: its folder leads to the folder of the newest version.
enum WindowsLink {
    /// The same file without such links on the way. Returns the path as it is if there are
    /// none, and if they lead in circles or to a drive that isn't there.
    ///
    /// - Parameter root: Where a drive is on the Mac, by its capital letter.
    static func follow(_ windowsPath: String, root: (String) -> String?) -> String {
        guard var (drive, rest) = split(windowsPath) else { return windowsPath }
        var done: [String] = [], links = 0
        rest.reverse()
        while let part = rest.popLast() {
            guard part != "..", let root = root(drive) else { return windowsPath }
            let here = ([root] + done + [part]).joined(separator: "/")
            guard !exists(here), let target = target(at: here + "?") else {
                done.append(part)
                continue
            }
            links += 1
            guard links <= 16 else { return windowsPath }
            var path = target.hasPrefix("\\") ? [] : done
            if let (other, parts) = split(target) { (drive, path) = (other, parts) } else { path += pieces(target) }
            // Windows goes up without looking at the disk, and never above the drive.
            path = path.reduce(into: []) { path, part in if part == ".." { _ = path.popLast() } else { path.append(part) } }
            rest += path.reversed()
            done = []
        }
        return links == 0 ? windowsPath : drive + ":\\" + done.joined(separator: "\\")
    }

    private static func split(_ path: String) -> (drive: String, parts: [String])? {
        guard let match = path.wholeMatch(of: /([A-Za-z]):[\\\/](.*)/) else { return nil }
        return (match.1.uppercased(), pieces(match.2))
    }

    private static func pieces(_ path: some StringProtocol) -> [String] {
        String(path).split { $0 == "\\" || $0 == "/" }.map(String.init).filter { $0 != "." }
    }

    private static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    private static func target(at path: String) -> String? {
        var data = [UInt8](repeating: 0, count: 16 * 1024)
        let size = getxattr(path, attribute, &data, data.count, 0, XATTR_NOFOLLOW)
        return size > 0 ? target(in: Array(data[..<size])) : nil
    }

    /// Wine's name for the attribute. What's in it is Windows' `REPARSE_DATA_BUFFER`.
    static let attribute = "user.WINEREPARSE"

    /// Such as `C:\Folder`, or `..\Folder` from where the link is. Nil if it's something else.
    static func target(in data: [UInt8]) -> String? {
        func number(_ offset: Int, _ size: Int) -> Int { (0..<size).reduce(0) { $0 | Int(data[offset + $1]) << (8 * $1) } }
        guard data.count >= 20 else { return nil }
        let names: Int
        switch number(0, 4) {
        case 0xA000_000C: names = 20 // A symbolic link, which has 4 bytes of flags first.
        case 0xA000_0003: names = 16 // A junction.
        default: return nil
        }
        let start = names + number(8, 2), end = start + number(10, 2)
        guard end <= data.count, (end - start).isMultiple(of: 2) else { return nil }
        let text = String(decoding: stride(from: start, to: end, by: 2).map { UInt16(number($0, 2)) }, as: UTF16.self)
        guard !text.unicodeScalars.contains(where: { $0.value < 32 }) else { return nil }
        guard text.hasPrefix(#"\??\"#) else { return text.isEmpty ? nil : text }
        let absolute = String(text.dropFirst(4))
        return split(absolute) == nil ? nil : absolute
    }
}
