import Darwin

/// Puts the time and the program in front of each line.
///
/// Wine writes the number of the Windows process in its messages. To know which
/// program that is, `WINEDEBUG` includes `+loaddll`, with which Wine names each file
/// that it loads: about a hundred lines when a bottle starts, and next to none while
/// a game runs. They aren't kept.
public struct LogFormatter {
    private let hidesModules: Bool
    private var processes: [UInt32: Process] = [:]
    /// The programs that aren't part of Windows. While there is only one, lines that
    /// don't come from Wine are its own.
    private var programs: Set<[UInt8]> = []
    private(set) var isAtLineStart = true
    private var lineLength = 0
    private var second: time_t = -1
    private var secondText: [UInt8] = []

    /// A line this long is broken up, so that readers can count on finding an end.
    static let longestLine = 1 << 16

    private struct Process {
        var name: [UInt8]
        /// The last .exe it loaded, which is its program if kernel32.dll comes next.
        var candidate: Program?
    }

    private struct Program {
        var name: [UInt8]
        var isPartOfWindows: Bool
    }

    public init(hidesModules: Bool) { self.hidesModules = hidesModules }

    /// Adds the lines in `data`, which may stop in the middle of one, to `output`.
    /// - Parameter time: In milliseconds since 1970.
    public mutating func format(_ data: UnsafeRawBufferPointer, time: Int64, into output: inout [UInt8]) {
        var rest = data[...]
        while !rest.isEmpty {
            let base = data.baseAddress! + rest.startIndex
            let newline = memchr(base, 0x0a, rest.count).map { UnsafeRawPointer($0) - base }
            let line = UnsafeRawBufferPointer(start: base, count: newline ?? rest.count)
            rest = rest.dropFirst(newline.map { $0 + 1 } ?? rest.count)
            add(line, isComplete: newline != nil, time: time, into: &output)
        }
    }

    /// Ends an unfinished line and adds one of our own.
    public mutating func note(_ text: String, time: Int64, into output: inout [UInt8]) { add(Array(text.utf8), from: "", time: time, into: &output) }

    /// Ends an unfinished line and adds whole ones of a program that Wine knows nothing of.
    mutating func add(_ lines: [UInt8], from name: String, time: Int64, into output: inout [UInt8]) {
        breakLine(into: &output)
        let name = Self.shortName(name)
        for line in lines.split(separator: 0x0a) {
            var rest = line.last == 0x0d ? line.dropLast() : line
            repeat {
                addPrefix(name, time: time, into: &output)
                output += rest.prefix(Self.longestLine)
                rest = rest.dropFirst(Self.longestLine)
                endLine(&output)
            } while !rest.isEmpty
        }
    }

    private mutating func add(_ line: UnsafeRawBufferPointer, isComplete: Bool, time: Int64, into output: inout [UInt8]) {
        if isAtLineStart {
            let header = LogFormat.wineHeader(of: line)
            if let header, LogFormat.equal(line, header.channel, "loaddll") {
                learn(line, header)
                if hidesModules && isComplete { return }
            }
            let name = header != nil ? header?.process.flatMap { processes[$0]?.name } : programs.count == 1 ? programs.first : nil
            addPrefix(name ?? [], time: time, into: &output)
        }
        var text = line[...]
        if isComplete && text.last == 0x0d { text = text.dropLast() }
        while lineLength + text.count > Self.longestLine {
            let fits = Self.longestLine - lineLength
            output += text.prefix(fits)
            text = text.dropFirst(fits)
            endLine(&output)
            addPrefix([], time: time, into: &output)
        }
        output += text
        lineLength += text.count
        if isComplete { endLine(&output) }
    }

    /// Ends an unfinished line, so that a new part can start.
    mutating func breakLine(into output: inout [UInt8]) {
        if !isAtLineStart { endLine(&output) }
    }

    private mutating func endLine(_ output: inout [UInt8]) {
        output.append(0x0a)
        isAtLineStart = true
        lineLength = 0
    }

    private mutating func addPrefix(_ name: [UInt8], time: Int64, into output: inout [UInt8]) {
        isAtLineStart = false
        if time / 1000 != second {
            second = time_t(time / 1000)
            var parts = tm()
            localtime_r(&second, &parts)
            secondText = []
            func add(_ value: Int32, _ digits: Int, _ after: String) {
                let text = String(value)
                secondText += String(repeating: "0", count: max(0, digits - text.count)).utf8
                secondText += text.utf8
                secondText += after.utf8
            }
            add(parts.tm_year + 1900, 4, "-"); add(parts.tm_mon + 1, 2, "-"); add(parts.tm_mday, 2, " ")
            add(parts.tm_hour, 2, ":"); add(parts.tm_min, 2, ":"); add(parts.tm_sec, 2, ".")
        }
        output += secondText
        let milliseconds = UInt8(ascii: "0")
        output.append(milliseconds + UInt8(time % 1000 / 100))
        output.append(milliseconds + UInt8(time % 100 / 10))
        output.append(milliseconds + UInt8(time % 10))
        output.append(UInt8(ascii: " "))
        output.append(UInt8(ascii: "["))
        output += name
        output.append(UInt8(ascii: "]"))
        output.append(UInt8(ascii: " "))
    }

    // MARK: Programs

    /// `build_module Loaded L"C:\\Games\\x.exe" at 00400000: native`
    private mutating func learn(_ line: UnsafeRawBufferPointer, _ header: LogFormat.WineHeader) {
        let message = UnsafeRawBufferPointer(rebasing: line[header.end...])
        guard let process = header.process, let loaded = find(" Loaded L\"", in: message) else { return }
        let start = loaded + 10
        guard let end = message[start...].firstIndex(of: UInt8(ascii: "\"")) else { return }
        let path = UnsafeRawBufferPointer(rebasing: message[start..<end])
        let name = Self.fileName(path), lowercase = name.map { (0x41...0x5a).contains($0) ? $0 + 0x20 : $0 }
        // Wine reuses numbers. A process loads its program and then kernel32.dll, and
        // that only once, so this tells a new process from one that opens an .exe.
        if lowercase == Array("kernel32.dll".utf8) {
            if let candidate = processes[process]?.candidate { begin(candidate, as: process) }
        } else if lowercase.suffix(4) == Array(".exe".utf8)[...] || processes[process] == nil && lowercase.suffix(4) != Array(".dll".utf8)[...] {
            let isWindows = path.count >= 13 && strncasecmp(path.baseAddress!.assumingMemoryBound(to: CChar.self), "C:\\\\windows\\\\", 13) == 0
            let program = Program(name: name, isPartOfWindows: isWindows)
            if processes[process] == nil { begin(program, as: process) }
            processes[process]?.candidate = program
        }
    }

    private mutating func begin(_ program: Program, as process: UInt32) {
        processes[process] = Process(name: program.name)
        if !program.isPartOfWindows && programs.count < 2 { programs.insert(program.name) }
    }

    /// The last part of a path in which Wine wrote a backslash as `\\` and anything
    /// that isn't ASCII as `\` and four digits.
    static func fileName(_ path: UnsafeRawBufferPointer) -> [UInt8] {
        var units: [UInt16] = [], index = 0
        while index < path.count {
            let byte = path[index]
            guard byte == UInt8(ascii: "\\"), index + 1 < path.count else {
                units.append(UInt16(byte))
                index += 1
                continue
            }
            if path[index + 1] == UInt8(ascii: "\\") {
                units = []
                index += 2
            } else if index + 4 < path.count, case let digits = path[(index + 1)...(index + 4)].compactMap(LogFormat.hexDigit), digits.count == 4 {
                units.append(UInt16(digits.reduce(0) { $0 << 4 | $1 }))
                index += 5
            } else {
                units.append(UInt16(path[index + 1]))
                index += 2
            }
        }
        return shortName(String(decoding: units, as: UTF16.self))
    }

    /// A name as it can be in front of a line.
    private static func shortName(_ text: String) -> [UInt8] {
        var name: [UInt8] = []
        for scalar in text.unicodeScalars.map({ $0 == "]" || $0.properties.generalCategory == .control ? "_" : $0 }) {
            let bytes = Array(String(scalar).utf8)
            if name.count + bytes.count > LogFormat.longestName { break }
            name += bytes
        }
        return name
    }

    private func find(_ text: StaticString, in data: UnsafeRawBufferPointer) -> Int? {
        guard let base = data.baseAddress, let found = memmem(base, data.count, text.utf8Start, text.utf8CodeUnitCount) else { return nil }
        return UnsafeRawPointer(found) - base
    }
}
