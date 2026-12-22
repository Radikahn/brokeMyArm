import Foundation

/// The icon and names inside a Windows program.
///
/// The file is untrusted, so everything here is limited in size and depth. Damaged
/// resources count as missing: they are only for show.
public struct ProgramResources: Sendable, Hashable {
    /// The program's icon in all its sizes, as the contents of an `.ico` file.
    public let icon: Data?
    /// What the maker calls the product, such as "Need for Speed™ Most Wanted".
    public let productName: String?
    public let fileDescription: String?

    static let none = ProgramResources(icon: nil, productName: nil, fileDescription: nil)

    private init(icon: Data?, productName: String?, fileDescription: String?) {
        self.icon = icon
        self.productName = productName
        self.fileDescription = fileDescription
    }

    public init(of program: WindowsProgram) {
        guard let source = try? FileSource(program.url) else { self = .none; return }
        defer { source.close() }
        self.init(source: source, header: program.header)
    }

    init(source: any ByteSource, header: PEFile) {
        guard let address = header.resourceAddress, let base = header.layout.offset(address) else { self = .none; return }
        let reader = ResourceReader(source: source, layout: header.layout, base: base)
        let names = reader.first(type: 16).map(VersionStrings.init(block:))
        self.init(icon: reader.icon(), productName: names?["ProductName"], fileDescription: names?["FileDescription"])
    }
}

/// Reads the resource tree, which has three levels: type, name and language.
private struct ResourceReader {
    let source: any ByteSource
    let layout: PELayout
    let base: Int

    private static let maxEntries = 4096
    private static let maxResource = 4 << 20

    private struct Entry { let id: Int?, position: Int, isFolder: Bool }

    private func number(_ offset: Int, _ size: Int) -> Int? {
        source.bytes(at: offset, size).map { $0.reversed().reduce(0) { $0 << 8 | Int($1) } }
    }

    private func entries(_ position: Int) -> [Entry] {
        let at = base + position
        guard let named = number(at + 12, 2), let numbered = number(at + 14, 2) else { return [] }
        return (0..<min(named + numbered, Self.maxEntries)).compactMap { index in
            guard let name = number(at + 16 + index * 8, 4), let target = number(at + 20 + index * 8, 4) else { return nil }
            return Entry(id: name >> 31 == 1 ? nil : name, position: target & 0x7fff_ffff, isFolder: target >> 31 == 1)
        }
    }

    private func data(_ entry: Entry) -> Data? {
        guard !entry.isFolder, let address = number(base + entry.position, 4), let size = number(base + entry.position + 4, 4),
            size <= Self.maxResource, let offset = layout.offset(address), let bytes = source.bytes(at: offset, size)
        else { return nil }
        return Data(bytes)
    }

    private func resources(type: Int) -> [Entry] {
        guard let folder = entries(0).first(where: { $0.id == type }), folder.isFolder else { return [] }
        return entries(folder.position)
    }

    /// The first language of a resource.
    private func contents(_ entry: Entry) -> Data? {
        entry.isFolder ? entries(entry.position).first.flatMap(data) : data(entry)
    }

    func first(type: Int) -> Data? { resources(type: type).first.flatMap(contents) }

    /// Windows shows a program's first icon group. Its images are separate
    /// resources, which an `.ico` file holds one after the other.
    func icon() -> Data? {
        guard let group = first(type: 14).map([UInt8].init), group.count >= 6 else { return nil }
        let images = resources(type: 3)
        var found: [(header: ArraySlice<UInt8>, image: Data)] = []
        for index in 0..<min(Int(group[4]) | Int(group[5]) << 8, 64) {
            let at = 6 + index * 14
            guard at + 14 <= group.count else { break }
            let id = Int(group[at + 12]) | Int(group[at + 13]) << 8
            guard let entry = images.first(where: { $0.id == id }), let image = contents(entry), !image.isEmpty else { continue }
            found.append((group[at..<at + 8], image))
        }
        guard !found.isEmpty else { return nil }
        func little(_ value: Int, _ size: Int) -> [UInt8] { (0..<size).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
        var file = Data([0, 0, 1, 0] + little(found.count, 2))
        var offset = 6 + found.count * 16
        for (header, image) in found {
            file += header + little(image.count, 4) + little(offset, 4)
            offset += image.count
        }
        for (_, image) in found { file += image }
        return file
    }
}

/// The names in a program's version information, a tree of blocks that each have a
/// length, a key and either a value or more blocks.
private struct VersionStrings {
    private var values: [String: String] = [:]

    subscript(key: String) -> String? { values[key] }

    init(block: Data) { read([UInt8](block), 0, block.count, depth: 0) }

    private mutating func read(_ bytes: [UInt8], _ start: Int, _ end: Int, depth: Int) {
        func u16(_ at: Int) -> Int { at + 1 < end ? Int(bytes[at]) | Int(bytes[at + 1]) << 8 : 0 }
        func text(_ at: Int) -> (String, next: Int) {
            var units: [UInt16] = [], position = at
            while position + 1 < end, units.count < 512 {
                let unit = UInt16(u16(position))
                position += 2
                if unit == 0 { break }
                units.append(unit)
            }
            return (String(decoding: units, as: UTF16.self), position)
        }
        var at = start
        while at + 6 < end {
            let length = u16(at), valueLength = u16(at + 2), isText = u16(at + 4) == 1
            guard length > 6, at + length <= end else { return }
            let (key, next) = text(at + 6)
            let value = (next + 3) & ~3
            if depth == 3 {
                let found = valueLength > 0 && value < at + length ? text(value).0.trimmingCharacters(in: .whitespacesAndNewlines) : ""
                if !found.isEmpty && values[key] == nil { values[key] = found }
            } else if key != "VarFileInfo" {
                let children = (value + (isText ? valueLength * 2 : valueLength) + 3) & ~3
                if children < at + length { read(bytes, children, at + length, depth: depth + 1) }
            }
            at = (at + length + 3) & ~3
        }
    }
}
