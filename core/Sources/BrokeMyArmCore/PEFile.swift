import Foundation

/// Whether a program is 32-bit or 64-bit.
public enum Bitness: Int, Codable, Sendable, Hashable, CaseIterable, Comparable, CustomStringConvertible {
    case bits32 = 32
    case bits64 = 64

    public var description: String { "\(rawValue)-bit" }
    public static func < (a: Bitness, b: Bitness) -> Bool { a.rawValue < b.rawValue }
}

/// The parts of a Windows executable's header that decide how to run it.
///
/// The file is untrusted. Every offset is checked before it is read, every table
/// has a size limit, and nothing is mapped into memory.
public struct PEFile: Sendable, Hashable {
    /// The kind of process Windows would start for this file.
    public let bitness: Bitness
    /// DLLs in the import table, lowercased, in file order.
    public let imports: [String]
    /// DLLs that are loaded on first use, lowercased, in file order.
    public let delayedImports: [String]
    /// Why the DLL lists are incomplete, or nil when they were read to the end.
    /// Packed and copy-protected programs often have tables that can't be read.
    public let importProblem: String?
    /// True for .NET programs, which load nearly everything at run time.
    public let isDotNet: Bool
    /// Where the parts of the file are, for reading more of it later.
    let layout: PELayout
    /// The address of the resources: icons, version information and so on.
    let resourceAddress: Int?

    public init(contentsOf url: URL) throws {
        let source = try FileSource(url)
        defer { source.close() }
        self = try PEParser(source: source, name: url.lastPathComponent).parse()
    }

    public init(data: Data, name: String = "The file") throws {
        self = try PEParser(source: DataSource(bytes: [UInt8](data)), name: name).parse()
    }

    fileprivate init(bitness: Bitness, imports: [String], delayedImports: [String], importProblem: String?, isDotNet: Bool,
                     layout: PELayout, resourceAddress: Int?) {
        self.bitness = bitness
        self.imports = imports
        self.delayedImports = delayedImports
        self.importProblem = importProblem
        self.isDotNet = isDotNet
        self.layout = layout
        self.resourceAddress = resourceAddress
    }
}

/// Turns an address in the loaded program into a position in its file.
struct PELayout: Sendable, Hashable {
    struct Section: Sendable, Hashable {
        let address: Int, virtualSize: Int, rawOffset: Int, rawSize: Int
    }

    let sections: [Section]
    let headersSize: Int

    func offset(_ rva: Int) -> Int? {
        guard rva >= 0 else { return nil }
        for section in sections where rva >= section.address {
            let delta = rva - section.address
            // Bytes past rawSize exist only in memory, as zeros.
            if delta < section.rawSize && delta < max(section.virtualSize, section.rawSize) {
                return section.rawOffset + delta
            }
        }
        return rva < headersSize ? rva : nil
    }
}

// MARK: - Reading bytes

protocol ByteSource {
    var count: Int { get }
    /// Returns exactly `length` bytes, or nil if any of them are outside the file.
    func bytes(at offset: Int, _ length: Int) -> [UInt8]?
}

extension ByteSource {
    func holds(_ offset: Int, _ length: Int) -> Bool {
        offset >= 0 && length >= 0 && offset <= count && length <= count - offset
    }
}

struct DataSource: ByteSource {
    let bytes: [UInt8]
    var count: Int { bytes.count }
    func bytes(at offset: Int, _ length: Int) -> [UInt8]? {
        holds(offset, length) ? Array(bytes[offset..<offset + length]) : nil
    }
}

struct FileSource: ByteSource {
    let fd: Int32
    let count: Int

    init(_ url: URL) throws {
        // O_NONBLOCK so that a named pipe can't hang us before the type check.
        fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT || errno == ENOTDIR { throw CoreError.fileNotFound(path: url.path) }
            throw CoreError.fileProblem(action: "open", path: url.path, reason: posixReason())
        }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            Darwin.close(fd)
            throw CoreError.notAWindowsProgram(file: url.lastPathComponent, reason: "it isn't a regular file")
        }
        count = Int(info.st_size)
    }

    func close() { Darwin.close(fd) }

    func bytes(at offset: Int, _ length: Int) -> [UInt8]? {
        guard holds(offset, length) else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        var done = 0
        while done < length {
            let got = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + done, length - done, off_t(offset + done)) }
            if got < 0 && errno == EINTR { continue }
            // Zero means the file shrank since we opened it.
            guard got > 0 else { return nil }
            done += got
        }
        return buffer
    }
}

// MARK: - Parsing

/// Field positions are from Microsoft's "PE Format" documentation.
private struct PEParser<Source: ByteSource> {
    let source: Source
    let name: String

    private let maxSections = 512
    private let maxImports = 1024
    private let maxDLLName = 256

    private struct ImportFailure: Error { let reason: String }

    func parse() throws -> PEFile {
        guard let magic = source.bytes(at: 0, 2) else {
            throw CoreError.notAWindowsProgram(file: name, reason: source.count == 0 ? "it's empty" : "it's too small")
        }
        guard magic == Array("MZ".utf8) else {
            throw CoreError.notAWindowsProgram(file: name, reason: "it doesn't start like one")
        }
        let pe = Int(try u32(0x3c, "its header is cut off"))
        guard let signature = source.bytes(at: pe, 4) else {
            // Old DOS programs put other data here, so this can't be told apart from a cut-off file.
            throw CoreError.damagedProgram(file: name, reason: "its Windows header is missing")
        }
        if signature.starts(with: Array("NE".utf8)) {
            throw CoreError.unsupportedProgram(file: name, reason: "it's a 16-bit program from the Windows 3 era")
        }
        guard signature == [0x50, 0x45, 0, 0] else {
            throw CoreError.unsupportedProgram(file: name, reason: "it's a DOS program, or its Windows header is damaged")
        }

        let coff = pe + 4
        let machine = try u16(coff, "its header is cut off")
        let sectionCount = Int(try u16(coff + 2, "its header is cut off"))
        let optionalSize = Int(try u16(coff + 16, "its header is cut off"))
        let characteristics = try u16(coff + 18, "its header is cut off")
        if characteristics & 0x2000 != 0 {
            throw CoreError.notAWindowsProgram(file: name, reason: "it's a DLL, a part of a program that can't run by itself")
        }

        var bitness: Bitness
        switch machine {
        case 0x014c: bitness = .bits32
        case 0x8664: bitness = .bits64
        case 0xaa64, 0x01c4: throw CoreError.unsupportedProgram(file: name, reason: "it's made for ARM versions of Windows, and only Intel (x86) programs are supported")
        default: throw CoreError.unsupportedProgram(file: name, reason: "it's made for a processor that isn't supported")
        }

        let optional = coff + 20
        let is64 = bitness == .bits64
        let directories = optional + (is64 ? 112 : 96)
        guard optionalSize >= directories - optional, source.holds(optional, optionalSize) else {
            throw damaged("its header is cut off")
        }
        guard try u16(optional, "its header is cut off") == (is64 ? 0x20b : 0x10b) else {
            throw damaged("its header contradicts itself")
        }
        let imageBase = is64 ? 0 : Int(try u32(optional + 28, "its header is cut off"))
        let sectionAlignment = Int(try u32(optional + 32, "its header is cut off"))
        let headersSize = Int(try u32(optional + 60, "its header is cut off"))
        let directoryCount = min(Int(try u32(directories - 4, "its header is cut off")), 16, (optionalSize - (directories - optional)) / 8)
        guard sectionCount <= maxSections else { throw damaged("it claims to have \(sectionCount) sections") }

        let table = optional + optionalSize
        var sections: [PELayout.Section] = []
        for index in 0..<sectionCount {
            let at = table + index * 40
            guard source.holds(at, 40) else { throw damaged("its section table is cut off") }
            let raw = Int(try u32(at + 20, "its section table is cut off"))
            sections.append(PELayout.Section(
                address: Int(try u32(at + 12, "its section table is cut off")),
                virtualSize: Int(try u32(at + 8, "its section table is cut off")),
                // Windows rounds this down to a disk sector for normally aligned files.
                rawOffset: sectionAlignment >= 0x1000 ? raw & ~0x1ff : raw,
                rawSize: Int(try u32(at + 16, "its section table is cut off"))
            ))
        }

        func directory(_ index: Int) throws -> Int? {
            guard index < directoryCount else { return nil }
            let rva = Int(try u32(directories + index * 8, "its header is cut off"))
            return rva == 0 ? nil : rva
        }

        let layout = PELayout(sections: sections, headersSize: headersSize)
        let offset = layout.offset

        func dllName(_ rva: Int) throws -> String {
            guard let start = offset(rva), start < source.count,
                let bytes = source.bytes(at: start, min(maxDLLName, source.count - start)),
                let end = bytes.firstIndex(of: 0), end > 0
            else { throw ImportFailure(reason: "a DLL name is outside the file") }
            let text = bytes[..<end]
            // These names get printed, so don't let through control characters.
            guard text.allSatisfy({ $0 >= 0x20 && $0 < 0x7f }) else { throw ImportFailure(reason: "a DLL name isn't text") }
            return String(decoding: text, as: UTF8.self).lowercased()
        }

        /// Reads a table of fixed-size records that ends with an empty one.
        func dlls(directoryIndex: Int, recordSize: Int, nameRVA: (Int) throws -> Int) -> ([String], String?) {
            var found: [String] = []
            do {
                guard let start = try directory(directoryIndex) else { return ([], nil) }
                for index in 0..<maxImports {
                    guard let at = offset(start + index * recordSize), source.holds(at, recordSize) else {
                        throw ImportFailure(reason: "the list of DLLs is outside the file")
                    }
                    let rva = try nameRVA(at)
                    if rva == 0 { return (found, nil) }
                    let dll = try dllName(rva)
                    if !found.contains(dll) { found.append(dll) }
                }
                throw ImportFailure(reason: "the list of DLLs doesn't end")
            } catch {
                return (found, (error as? ImportFailure)?.reason ?? "the list of DLLs is damaged")
            }
        }

        let (imports, importProblem) = dlls(directoryIndex: 1, recordSize: 20) { at in
            Int(try u32(at + 12, ""))
        }
        let (delayed, delayedProblem) = dlls(directoryIndex: 13, recordSize: 32) { at in
            let value = Int(try u32(at + 4, ""))
            // Visual C++ 6 stored absolute addresses here and left the first bit clear.
            let isRelative = try u32(at, "") & 1 == 1
            if value == 0 || isRelative || is64 { return value }
            guard value > imageBase else { throw ImportFailure(reason: "a DLL name is outside the file") }
            return value - imageBase
        }

        var isDotNet = false
        if let clr = try directory(14) {
            isDotNet = true
            // .NET programs built for "any CPU" have a 32-bit header but run as 64-bit.
            if !is64, let at = offset(clr), let flags = try? u32(at + 16, "") , flags & 0x3 == 0x1 {
                bitness = .bits64
            }
        }

        return PEFile(bitness: bitness, imports: imports, delayedImports: delayed,
                      importProblem: importProblem ?? delayedProblem, isDotNet: isDotNet,
                      layout: layout, resourceAddress: try directory(2))
    }

    private func damaged(_ reason: String) -> CoreError { .damagedProgram(file: name, reason: reason) }

    private func u16(_ offset: Int, _ problem: String) throws -> UInt16 {
        guard let b = source.bytes(at: offset, 2) else { throw damaged(problem) }
        return UInt16(b[0]) | UInt16(b[1]) << 8
    }

    private func u32(_ offset: Int, _ problem: String) throws -> UInt32 {
        guard let b = source.bytes(at: offset, 4) else { throw damaged(problem) }
        return UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
    }
}

func posixReason(_ code: Int32 = errno) -> String {
    String(cString: strerror(code)).lowercased()
}
