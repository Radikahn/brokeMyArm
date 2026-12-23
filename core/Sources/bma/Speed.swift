import ArgumentParser
import BrokeMyArmCore
import Foundation

/// For `tools/speed-test`, so that it calculates the same numbers as the app.
struct SpeedReportCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "speed-report", abstract: "Turn a program's output into a report on its speed.", shouldDisplay: false)

    /// What the output doesn't say. The dates are seconds since 1970.
    private struct Facts: Decodable {
        var program: String, engine: String, from: Double?, to: Double?
        var width: Int?, height: Int?, refreshRate: Double?, shadersCompiled: Int?
        var processorShares: [String: Double], isQuiet: Bool
    }

    private struct Answer: Encodable { var report: SpeedReport?, missingFrames: Int }

    @Argument(help: "What the program printed while Metal's overlay was on.") var log: String
    @Option(help: "A JSON file that says which program it was and which part of the output counts.") var facts: String

    func run() async throws {
        let facts = try JSONDecoder().decode(Facts.self, from: Data(contentsOf: fileURL(facts)))
        let log = FrameLog(String(decoding: try Data(contentsOf: fileURL(log)), as: UTF8.self))
        let process = log.busiest
        let from = facts.from.map(Date.init(timeIntervalSince1970:)) ?? .distantPast
        let to = facts.to.map(Date.init(timeIntervalSince1970:)) ?? .distantFuture
        let frames = process.flatMap { log.frames[$0] }?.filter { from <= $0.shown && $0.shown <= to } ?? []
        let report = SpeedReport(
            program: facts.program, engine: facts.engine, frames: frames, width: facts.width, height: facts.height,
            refreshRate: facts.refreshRate, shadersCompiled: facts.shadersCompiled, processorShares: facts.processorShares, isQuiet: facts.isQuiet)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try encoder.encode(Answer(report: report, missingFrames: process.flatMap { log.missing[$0] } ?? 0)), as: UTF8.self))
    }
}

struct Speed: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Play a game and record how fast it runs.",
        discussion: """
            Starts the game with Metal's overlay writing its frame times to the log. The overlay stays invisible \
            unless the game shows its frame rate. Play as usual. The report comes when the time is up or the game \
            closes, and the game keeps running. Only games that draw with Metal, such as with DXMT, can be recorded.

            A launcher passes this on only to a game it starts after it was opened this way, so it has to be quit first.

            The last report of each game is kept: --last shows it again.
            """)
    @Argument(help: "The game's name, or a launcher game's name or ID.") var game: String
    @Option(help: "The bottle it's in, when several games have this name.") var bottle: String?
    @Option(help: "Seconds after the game's first picture that don't count, because it loads.") var skip = 30
    @Option(help: "Seconds to record. 0 records until the game closes.") var seconds = 60
    @Flag(help: "Print the report as JSON.") var json = false
    @Flag(help: "Show the last report again, without starting the game.") var last = false

    func validate() throws {
        if skip < 0 || seconds < 0 { throw ValidationError("--skip and --seconds can't be negative.") }
    }

    func run() async throws {
        let (id, target) = try await find()
        if last {
            guard let report = workspace.bottles.speedReport(of: target, in: id) else {
                printError("Error: \(game) hasn't been measured yet. Run: bma speed \"\(game)\"")
                throw ExitCode(125)
            }
            return try show(report)
        }
        let recorder = SpeedRecorder(runner: workspace.runner)
        let report: SpeedReport
        do {
            let running = try await recorder.start(target, in: id)
            report = try await recorder.report(
                on: running, target, in: id,
                options: .init(skip: .seconds(skip), length: seconds == 0 ? nil : .seconds(seconds)), progress: { printError($0) })
        } catch {
            printError("Error: \(error)")
            throw ExitCode(125)
        }
        try show(report)
    }

    private func show(_ report: SpeedReport) throws {
        if json {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(report), as: UTF8.self))
        } else {
            print(Self.text(report))
        }
    }

    private func find() async throws -> (Bottle.ID, SpeedRecorder.Target) {
        do {
            let match = try GameCommand.find(game, bottle: bottle)
            return (match.bottle.id, .game(match.game.id))
        } catch let error as ValidationError {
            // A game that a launcher installed isn't a game of the bottle.
            let bottles = try bottle.map { [try workspace.bottles.bottle(named: $0)] } ?? workspace.bottles.list().bottles
            var matches: [(Bottle.ID, LauncherGame.ID)] = []
            for status in await workspace.bottles.launcherStatuses(workspace.recipes, of: bottles) {
                matches += status.library.games.filter { $0.id == game || $0.name.caseInsensitiveCompare(game) == .orderedSame }.map { (status.id, $0.id) }
            }
            if matches.count > 1 { throw ValidationError("Several games are called \"\(game)\". Name the bottle with --bottle.") }
            guard let match = matches.first else { throw error }
            return (match.0, .launcherGame(match.1))
        }
    }

    static func text(_ report: SpeedReport) -> String {
        func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "en_US"))) }
        var rows = [
            ("Frames a second", number(report.averageFPS)),
            ("In the slowest 1% of frames", number(report.slowestPercentFPS)),
            ("Median frame, ms", number(report.medianMS)),
            ("Longest frame, ms", number(report.longestMS)),
            ("Frames over 50 ms", String(report.over50MS)),
            ("Frames over 100 ms", String(report.over100MS)),
        ]
        if let gpu = report.gpuMS { rows.append(("Graphics chip per frame, ms", number(gpu))) }
        for (name, cores) in report.processorShares.sorted(by: { $0.value > $1.value }) where cores >= 0.05 {
            rows.append(("\(name), processor cores", number(cores)))
        }
        let width = rows.map { $0.0.count }.max() ?? 0
        var lines = ["\(report.program), \(number(report.seconds)) s on \(report.engine)"]
        lines += rows.map { $0.0.padding(toLength: width + 2, withPad: " ", startingAt: 0) + $0.1 }
        let verdict = SpeedVerdict(report)
        lines += ["", verdict.summary]
        lines += verdict.findings.map { $0.advice.isEmpty ? $0.what : "\($0.what) \($0.advice)" }
        return lines.joined(separator: "\n")
    }
}
