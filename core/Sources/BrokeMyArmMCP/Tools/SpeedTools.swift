import BrokeMyArmCore
import Foundation

extension Tool {
    static let speed = [measureSpeed]

    private static let measureSpeed = Tool(
        "measure_speed", title: "Measure how fast a game runs", .changes,
        """
        Starts a game, also one that a launcher installed, and records how long each frame takes while the person plays it. It opens a window on the person's \
        screen and keeps the game running afterwards. It waits until the game has drawn, lets it load for "skip_seconds", records for "seconds" and reports \
        frames per second, the slowest frames and freezes, the graphics chip's and processor's work. The game has to be stopped first, and for a launcher's \
        game the launcher too: it can't pass the recording on if it already runs, and this tool doesn't quit it. Only games that draw with Metal, such as \
        with DXMT, can be measured. The answer says what held the game back and what to try, and is kept: get_game shows it later, and list_library for a \
        launcher's game. The job takes a while: follow it with wait_for_job.
        """,
        parameters: Parameter.game + [
            .number("skip_seconds", "Seconds after the first picture that don't count, because the game loads. Defaults to 30.", in: 0...600),
            .number("seconds", "Seconds to record. Defaults to 60.", in: 1...1800),
        ]
    ) { call in
        let id: Bottle.ID, target: SpeedRecorder.Target, name: String
        do {
            let found = try call.game()
            (id, target, name) = (found.bottle.id, .game(found.game.id), found.game.name)
        } catch {
            guard let launched = try await call.launcherGame() else { throw error }
            (id, target, name) = (launched.status.id, .launcherGame(launched.game.id), launched.game.name)
        }
        let options = SpeedRecorder.Options(
            skip: .seconds(call.number("skip_seconds") ?? 30), length: .seconds(call.number("seconds") ?? 60))
        let recorder = SpeedRecorder(runner: call.workspace.runner, meter: call.server.meter)
        let workspace = call.workspace, started = call.server.started
        return try await call.job("Measure \(name)", key: "measure \(id) \(name)") { job in
            let running = try await started.start(in: id, workspace.bottles) { try await recorder.start(target, in: id) }
            let report = try await recorder.report(on: running, target, in: id, options: options) { job.report($0) }
            return .speed(report, game: name)
        }
    }
}

extension JSON {
    static func speed(_ report: SpeedReport, game: String) -> JSON {
        func rounded(_ value: Double) -> JSON { .double((value * 10).rounded() / 10) }
        let verdict = SpeedVerdict(report)
        return .fields([
            "game": .name(game), "summary": .string(verdict.summary),
            "findings": .array(verdict.findings.map { finding in
                .fields(["cause": .string(finding.cause.rawValue), "what": .name(finding.what), "try": finding.advice.isEmpty ? nil : .string(finding.advice)])
            }),
            "measured": .date(report.started), "engine": .name(report.engine), "seconds": rounded(report.seconds),
            "frames": .int(report.frames), "frames_per_second": rounded(report.averageFPS),
            "slowest_1_percent_fps": rounded(report.slowestPercentFPS), "median_frame_ms": rounded(report.medianMS),
            "longest_frame_ms": rounded(report.longestMS), "freezes": report.freezes.map(JSON.int), "frames_over_50_ms": .int(report.over50MS), "frames_over_100_ms": .int(report.over100MS),
            "graphics_chip_ms_per_frame": report.gpuMS.map(rounded), "display_hz": report.refreshRate.map(rounded),
            "processor_cores": .object(Dictionary(report.processorShares.filter { $0.value >= 0.05 }.map { (PlainText.clean($0.key, limit: 100), rounded($0.value)) }) { first, _ in first }),
            "width": report.width.map(JSON.int), "height": report.height.map(JSON.int), "mac_was_quiet": .bool(report.isQuiet),
        ])
    }
}
