import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport
@testable import LogWriting

struct LogTests {
    let directory = TemporaryDirectory()
    private static let time: Int64 = 1_766_400_000_123

    private func format(_ pieces: [String], hidesModules: Bool = true) -> [String] {
        var formatter = LogFormatter(hidesModules: hidesModules), output: [UInt8] = []
        for piece in pieces { Data(piece.utf8).withUnsafeBytes { formatter.format($0, time: Self.time, into: &output) } }
        return String(decoding: output, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map { String($0.dropFirst(24)) }
    }

    private func loaded(_ process: String, _ path: String) -> String {
        "\(process):0024:trace:loaddll:build_module Loaded L\"\(path.replacing("\\", with: "\\\\"))\" at 00400000: native\n"
    }

    // MARK: Writing

    @Test func linesSayWhichProgramTheyAreFrom() {
        let kernel = #"C:\windows\system32\kernel32.dll"#
        let lines = format([
            "Hello\r\n",
            loaded("0030", #"C:\windows\system32\services.exe"#) + loaded("0030", kernel),
            loaded("0020", #"C:\Games\My game.exe"#) + loaded("0020", kernel) + loaded("0020", #"C:\Games\icons.exe"#),
            "0020:0024:err:d3d:init no\n0030:0034:warn:service:x\nfrom printf\n",
            loaded("0040", #"C:\Games\other.exe"#), "0040:0044:err:d3d:init no\nfrom printf\n00f0:00f4:err:seh:x\n",
            // Wine gives the number of a program that has ended to a new one.
            loaded("0020", #"C:\Games\third.exe"#) + loaded("0020", kernel) + "0020:0024:err:d3d:init no\n",
        ])
        #expect(lines == ["[] Hello", "[My game.exe] 0020:0024:err:d3d:init no", "[services.exe] 0030:0034:warn:service:x", "[My game.exe] from printf",
                          "[other.exe] 0040:0044:err:d3d:init no", "[] from printf", "[] 00f0:00f4:err:seh:x", "[third.exe] 0020:0024:err:d3d:init no", ""])
        #expect(format([loaded("0020", #"C:\a.exe"#)], hidesModules: false).first?.hasPrefix("[a.exe] 0020:0024:trace:loaddll:") == true)
    }

    @Test func namesFromWine() {
        func name(_ path: String) -> String { Data(path.utf8).withUnsafeBytes { String(decoding: LogFormatter.fileName($0), as: UTF8.self) } }
        #expect(name(#"C:\\Games\\Pok\00e9mon\\Pok\00e9mon [1].exe"#) == "Pokémon [1_.exe")
        #expect(name(#"x.exe"#) == "x.exe" && name(#"C:\\"#) == "" && name("\\") == "\\")
        #expect(name(String(repeating: "é", count: 90)).utf8.count == 60)
    }

    @Test func linesInPieces() {
        #expect(format(["one", " and two\nthr", "ee"]) == ["[] one and two", "[] three"])
        let long = format([String(repeating: "x", count: 100_000), "yz\nend\n"])
        #expect(long.count == 4 && long[0].count == 3 + (1 << 16) && long[1].hasSuffix("xyz") && long[2] == "[] end")
    }

    @Test func prefixesAreRecognised() {
        func length(_ line: String) -> Int? { Data(line.utf8).withUnsafeBytes { LogFormat.prefix(of: $0)?.length } }
        #expect(length("2026-12-22 03:06:07.123 [] x") == 27 && length("2026-12-22 03:06:07.123 [a b.exe] ") == 34)
        for line in ["", "# Program", "2026-12-22 03:06:07.123 x", "2026-12-22 03:06:07.123 [", "2026-12-22 03:06:07.123 [a", "2026-12-22 03:06:0x.123 [] x"] { #expect(length(line) == nil) }
    }

    /// Runs the writer on what `body` writes to a pipe.
    private func write(_ options: LogWriter.Options, header: String = "", _ body: (FileHandle) throws -> Void) async throws -> LogFile {
        let log = LogFile(url: try directory.file("logs/2026-12-22 03.06.07.123 game.exe.log", Data(header.utf8)), created: .now)
        try await write(options, to: log.url.path, body)
        return log
    }

    /// The writer has a thread of its own: it and `body` wait for each other, and tasks share
    /// a few threads with all other tests.
    private func write(_ options: LogWriter.Options, to path: String, _ body: (FileHandle) throws -> Void) async throws {
        let pipe = Pipe(), (writer, end) = AsyncStream<Void>.makeStream()
        Thread.detachNewThread {
            LogWriter.run(input: pipe.fileHandleForReading.fileDescriptor, path: path, options: options)
            end.finish()
        }
        try body(pipe.fileHandleForWriting)
        try pipe.fileHandleForWriting.close()
        for await _ in writer {}
    }

    private func smallLimits() -> LogWriter.Options {
        var options = LogWriter.Options()
        options.limits = .init(beginning: 100_000, part: 100_000, parts: 3)
        return options
    }

    /// Everything in a log, in pages.
    private func all(_ log: LogFile, _ direction: LogReader.Direction, limit: Int = 777, filter: LogFilter = LogFilter()) -> [LogLine] {
        let reader = LogReader(log)
        var page = reader.read(direction, limit: limit, matching: filter), lines = page.lines, rounds = 0
        while !(direction == .later ? page.isAtEnd : page.isAtStart), rounds < 10_000 {
            rounds += 1
            page = reader.read(direction, from: direction == .later ? page.end : page.start, limit: limit, matching: filter)
            lines = direction == .later ? lines + page.lines : page.lines + lines
        }
        #expect(rounds < 10_000)
        return lines
    }

    @Test func aLongLogKeepsItsBeginningAndItsEnd() async throws {
        let log = try await write(smallLimits(), header: "# Program: game.exe\n\n") { file in
            for number in 0..<60_000 { try file.write(contentsOf: Data("line \(number)\n".utf8)) }
        }
        // A piece of the output can go over a limit, by what the pipe holds at most.
        #expect(log.parts().count == 4 && log.size < 4 * (100_000 + 6 * 65_536))
        let lines = all(log, .later)
        #expect(lines.first?.text == "# Program: game.exe" && lines.first?.time == nil && lines[2].text == "line 0" && lines[2].time != nil)
        #expect(lines.last?.text == "line 59999" && lines.filter(\.isGap).count == 1)
        #expect(all(log, .earlier) == lines && all(log, .earlier, limit: 100_000) == lines)
        #expect(zip(lines, lines.dropFirst()).allSatisfy { $0.position < $1.position })
        // Positions stay valid, wherever they point.
        let reader = LogReader(log), last = lines[lines.count - 1]
        #expect(reader.read(.later, from: last.position).lines == [last])
        #expect(reader.read(.later, from: last.position - 3).lines == [last])
        #expect(reader.read(.earlier, from: last.position + 3, limit: 1).lines == [lines[lines.count - 2]])
        #expect(reader.read(.later, from: last.position + 1000).isAtEnd)
        let text = log.text()
        #expect(text.hasPrefix("# Program: game.exe\n\nline 0\nline 1\n") && text.hasSuffix("line 59998\nline 59999\n"))
        let short = log.text(limit: 4000)
        #expect(short.utf8.count < 4100 && short.hasPrefix("# Program") && short.hasSuffix("line 59999\n") && !short.contains("[]"))
    }

    @Test func aFloodDoesntHoldUpTheProgram() async throws {
        var options = smallLimits()
        // Enough to keep the note about lost lines, whenever the first ones are lost.
        options.limits.parts = 100
        options.queue = 1 << 20
        options.burst = 1 << 20
        options.rate = 1 << 16
        let line = Data((String(repeating: "x", count: 99) + "\n").utf8), block = Data((0..<1000).flatMap { _ in line })
        let clock = ContinuousClock(), start = clock.now
        let log = try await write(options) { file in
            for _ in 0..<500 { try file.write(contentsOf: block) }
            try file.write(contentsOf: Data("the end\n".utf8))
        }
        // At the speed of this disk limit, 50 MB would take 12 minutes.
        #expect(clock.now - start < .seconds(120))
        let lines = all(log, .later, limit: 5000)
        #expect(lines.last?.text == "the end" && lines.contains { $0.text.contains("lines were left out here") })
    }

    /// A program can print for hours without a new line, such as a counter with only \r.
    @Test func aLogWithoutLinesHasALimitToo() async throws {
        var options = smallLimits()
        options.rate = 1 << 30
        let log = try await write(options) { pipe in
            for _ in 0..<64 { try pipe.write(contentsOf: Data(repeating: UInt8(ascii: "x"), count: 1 << 16)) }
        }
        #expect(log.size < 2 << 20, "\(log.size)")
    }

    @Test func aProblemWithTheDiskDoesntStopTheProgram() async throws {
        try await write(.init(), to: directory.path("missing/x.log").path) { try $0.write(contentsOf: Data(count: 1 << 20)) }
    }

    // MARK: Reading

    private let sample = """
        # Program: game.exe

        2026-12-22 03:06:07.123 [game.exe] 0020:0024:err:d3d:init No Device
        2026-12-22 03:06:07.124 [helper.exe] 0030:0034:warn:file:x
        2026-12-22 03:06:07.125 [] info:  DXMT \u{1b}[31m0.\u{202E}81\ta
        2026-12-22 03:06:07.126 [] err:   Failed to create metal view
        2026-12-22 03:06:07.127 [game.exe] 0020:0024:fixme:d3d:x
        2026-12-22 03:06:07.128 [game.exe] 0020:0024:trace:seh:x
        2026-12-22 03:06:07.129 [] wine: Unhandled page fault: ÄÖ

        """

    @Test func filters() throws {
        let log = LogFile(url: try directory.file("a.log", Data(sample.utf8)), created: .now)
        #expect(all(log, .later).map(\.severity) == [.info, .info, .error, .warning, .info, .error, .info, .detail, .error])
        func found(_ filter: LogFilter) -> [String] {
            let lines = all(log, .later, limit: 1, filter: filter)
            #expect(all(log, .earlier, limit: 2, filter: filter) == lines)
            return lines.map(\.text)
        }
        #expect(found(LogFilter(severity: .error)).count == 3 && found(LogFilter(severity: .warning)).count == 4)
        #expect(found(LogFilter(program: "Game.EXE")).count == 3)
        #expect(found(LogFilter(severity: .error, program: "game.exe", text: "no device")) == ["0020:0024:err:d3d:init No Device"])
        #expect(found(LogFilter(text: "äö")) == ["wine: Unhandled page fault: ÄÖ"])
        // Without the control characters.
        #expect(found(LogFilter(text: "dxmt")) == ["info:  DXMT [31m0.81 a"])
        let first = try #require(all(log, .later, filter: LogFilter(severity: .error)).first)
        #expect(first.program == "game.exe" && first.time?.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted)) != nil)
        #expect(first.time.map { Calendar.current.component(.second, from: $0) } == 7)
    }

    @Test func errorsOfEveryStartAreNotErrors() {
        #expect(LogReader.isUsual(#"0028:002c:err:wineboot:process_run_key Error running cmd L"C:\\windows\\system32\\winemenubuilder.exe -a -r" (126)."#))
        #expect(LogReader.isUsual(#"00ac:00bc:err:ntoskrnl:ZwLoadDriver failed to create driver L"\\Registry\\Machine\\System\\CurrentControlSet\\Services\\winebth": c00000e5"#))
        #expect(LogReader.isUsual("0104:0108:err:winediag:wined3d_dll_init Using the OpenGL renderer."))
        #expect(!LogReader.isUsual(#"00ac:00bc:err:ntoskrnl:ZwLoadDriver failed to create driver L"\\Registry\\Machine\\System\\CurrentControlSet\\Services\\other": c00000e5"#))
    }

    @Test func aSearchReturnsNowAndThen() throws {
        let text = String(repeating: String(repeating: "x", count: 99) + "\n", count: 3000) + "needle\n"
        var reader = LogReader(LogFile(url: try directory.file("a.log", Data(text.utf8)), created: .now))
        reader.scanLimit = 100_000
        let page = reader.read(.later, matching: LogFilter(text: "needle"))
        #expect(page.lines.isEmpty && !page.isAtEnd && page.end >= 100_000 && page.end < 200_000)
        #expect(all(reader.log, .later, filter: LogFilter(text: "needle")).count == 1)
    }

    @Test func logsFromOlderVersions() throws {
        let lines = (0..<500).map { "0024:err:module:import \($0) \(String(repeating: "x", count: $0 * 7))" }
        let log = LogFile(url: try directory.file("a.log", Data(lines.joined(separator: "\r\n").utf8)), created: .now)
        for direction in [LogReader.Direction.later, .earlier] {
            let found = all(log, direction)
            #expect(found.map(\.text) == lines && found.allSatisfy { $0.time == nil && $0.program == nil && $0.severity == .error })
        }
        #expect(log.text().hasPrefix(lines[0]))
        let endless = LogFile(url: try directory.file("b.log", Data(repeating: 0x78, count: 3 << 20)), created: .now)
        #expect(all(endless, .later).count == 3 && all(endless, .earlier).count == 3)
        let empty = LogFile(url: directory.path("none.log"), created: .now)
        #expect(all(empty, .later).isEmpty && all(empty, .earlier).isEmpty && empty.text() == "")
    }

    @Test func anUnfinishedLineWaits() async throws {
        let url = try directory.file("a.log"), log = LogFile(url: url, created: .now)
        do {
            guard var output = LogOutput(path: url.path) else { Issue.record("no log"); return }
            _ = output.write(Array("one\ntw".utf8), startsLine: true)
            #expect(log.isBeingWritten)
            #expect(LogReader(log).read(.later).lines.map(\.text) == ["one"] && LogReader(log).read(.earlier).lines.map(\.text) == ["one"])
            let end = LogReader(log).read(.later).end
            #expect(end == 4)
            _ = output.write(Array("o\n".utf8), startsLine: false)
            #expect(LogReader(log).read(.later, from: end).lines.map(\.text) == ["two"])
            _ = output.write(Array("three".utf8), startsLine: true)
        }
        #expect(!log.isBeingWritten && LogReader(log).read(.later).lines.map(\.text) == ["one", "two", "three"])
    }

    // MARK: All logs of a bottle

    @Test func logsOfABottleHaveALimit() throws {
        let paths = BottlePaths(directory: directory.url)
        var store = LogStore(paths)
        store.budget = 10_000
        func add(_ size: Int) throws -> LogFile {
            // Names have the time in them, and the order depends on it.
            usleep(2000)
            let log = try store.create(for: "x.exe", header: "")
            try Data(count: size).write(to: log.url)
            return log
        }
        let writing = try add(8000)
        try Data(count: 1000).write(to: URL(filePath: LogFormat.partName(log: writing.url.path, position: 9000)))
        #expect(writing.size == 9000)
        var writer = Holder(writing.url.path)
        #expect(writer != nil && writing.isBeingWritten)
        let old = try add(4000), new = try add(4000)
        #expect(store.all().map(\.url) == [new, old, writing].map(\.url))
        let newest = try add(3000)
        #expect(store.all().map(\.url) == [newest, new, old, writing].map(\.url))
        writer = nil
        let last = try add(0)
        #expect(store.all().map(\.url) == [last, newest, new].map(\.url))
        #expect(try FileManager.default.contentsOfDirectory(atPath: paths.logs.path).count == 3)
    }

    @Test func detail() async throws {
        let test = try TestWorkspace(), bottle = try await test.bottles.create(name: "A", sandbox: .off)
        let program = try test.program()
        func channels(_ request: LaunchRequest) throws -> String? { try test.runner.plan(request, in: bottle.id).process.environment["WINEDEBUG"] }
        #expect(try channels(LaunchRequest(program: program)) == "fixme-all")
        #expect(try channels(LaunchRequest(program: program, logDetail: .detailed))?.contains("warn+all") == true)
        _ = try await test.bottles.updateSettings(bottle.id) { $0.logDetail = .detailed; $0.wineDebug = "+file" }
        #expect(try channels(LaunchRequest(program: program))?.hasSuffix(",+file") == true)
        #expect(try channels(LaunchRequest(program: program, logDetail: .normal)) == "+file")
    }

    private final class Holder {
        let output: LogOutput
        init?(_ path: String) {
            guard let output = LogOutput(path: path) else { return nil }
            self.output = output
        }
    }
}
