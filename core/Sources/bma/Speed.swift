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
