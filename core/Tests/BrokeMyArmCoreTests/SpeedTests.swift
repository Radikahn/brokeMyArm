import Foundation
import Testing
@testable import BrokeMyArmCore

@Suite struct SpeedTests {
    private let utc = TimeZone(identifier: "UTC")!

    /// A line as Metal's overlay writes it.
    private func line(_ last: Int, _ intervals: [Double], gpu: Double = 2, process: Int = 100, at time: String = "12:00:10.000") -> String {
        "2026-12-22 \(time) wine[\(process):2244] metal-HUD: \(last),36.38,140.56,"
            + intervals.map { "\($0),\(gpu)" }.joined(separator: ",")
    }

    @Test func readsFramesAndTheirTimes() throws {
        let log = FrameLog("err: something else\r\n" + line(3, [10, 20, 30]) + "\r\nmore\n", timeZone: utc)
        let frames = try #require(log.frames[100])
        #expect(frames.map(\.intervalMS) == [10, 20, 30])
        #expect(frames.map(\.gpuMS) == [2, 2, 2])
        let last = try Date("2026-12-22T12:00:10Z", strategy: .iso8601)
        #expect(frames.map { ($0.shown.timeIntervalSince(last) * 1000).rounded() } == [-50, -30, 0])
    }

    @Test func readsALineAfterAnotherProgramsText() {
        let log = FrameLog("0118:0128:err:ntoskrnl:ZwLoadDriver failed" + line(2, [10, 10]), timeZone: utc)
        #expect(log.frames[100]?.count == 2)
    }

    @Test func countsMissingFramesAndLeavesOutDamagedLines() {
        let broken = String(line(6, [10, 10, 10]).dropLast(4)) + "x"
        let log = FrameLog([line(3, [10, 10, 10]), broken, line(9, [10, 10, 10])].joined(separator: "\n"), timeZone: utc)
        #expect(log.frames[100]?.count == 6)
        #expect(log.missing[100] == 3)
    }

    /// The overlay left out a picture that stayed for 400 ms: the numbers skip one,
    /// and the next line comes that much later.
    @Test func findsAFreezeThatTheOverlayLeftOut() throws {
        let log = FrameLog([line(3, [10, 10, 10]), line(7, [10, 10, 10], at: "12:00:10.430")].joined(separator: "\n"), timeZone: utc)
        let frames = try #require(log.frames[100])
        #expect(frames.map { $0.intervalMS.rounded() } == [10, 10, 10, 400, 10, 10, 10])
        #expect(log.missing[100] == 0 && frames[3].gpuMS == 2)
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.shown <= $1.shown })
    }

    @Test func putsTheTimeOfSeveralLostFramesIntoOneFreeze() throws {
        let log = FrameLog([line(3, [10, 10, 10]), line(10, [10, 10, 10], at: "12:00:12.530")].joined(separator: "\n"), timeZone: utc)
        #expect(log.frames[100]?.map { $0.intervalMS.rounded() } == [10, 10, 10, 2470, 10, 10, 10])
        #expect(log.missing[100] == 3)
    }

    /// Without a skipped number, a late line is no freeze. Nor is a lost line.
    @Test func makesUpNoFreeze() {
        let late = FrameLog([line(3, [10, 10, 10]), line(6, [10, 10, 10], at: "12:00:11.000")].joined(separator: "\n"), timeZone: utc)
        #expect(late.frames[100]?.count == 6)
        let lost = FrameLog([line(3, [10, 10, 10]), line(106, [10, 10, 10], at: "12:00:12.000")].joined(separator: "\n"), timeZone: utc)
        #expect(lost.frames[100]?.count == 6 && lost.missing[100] == 100)
        let onTime = FrameLog([line(3, [10, 10, 10]), line(7, [10, 10, 10], at: "12:00:10.040")].joined(separator: "\n"), timeZone: utc)
        #expect(onTime.frames[100]?.count == 6 && onTime.missing[100] == 1)
    }

    @Test(arguments: [
        "metal-HUD: 5,1,1,8,1", "2026-12-22 12:00:10.000 wine[1:2] metal-HUD: ", "2026-12-22 12:00:10.000 wine[1:2] metal-HUD: 5,1,1,8",
        "2026-12-22 12:00:10.000 wine[1:2] metal-HUD: 5,1,1", "2026-12-22 12:00:10.000 wine[1:2] metal-HUD: 99999999999999999999,1,1,8,1",
        "2026-99-99 12:00:10.000 wine[1:2] metal-HUD: 5,1,1,8,1", "2026-12-22 12:00:10.000 wine[1:2] metal-HUD: 5,1,1,,1",
    ]) func leavesOutWhatIsNotALineOfFrames(_ line: String) {
        #expect(FrameLog(line).frames.isEmpty)
    }

    @Test func tellsAGameFromItsLauncher() {
        let log = FrameLog([line(2, [10, 10], process: 7), line(4, [10, 10, 10, 10], process: 8)].joined(separator: "\n"))
        #expect(log.busiest == 8)
        #expect(FrameLog("").busiest == nil)
    }

    @Test func calculatesTheNumbersThatPeopleRead() throws {
        // 200 frames: 197 of 10 ms, and three freezes.
        let intervals = [Double](repeating: 10, count: 197) + [40, 60, 120]
        let frames = intervals.map { FrameLog.Frame(shown: Date(timeIntervalSince1970: 1000), intervalMS: $0, gpuMS: 4) }
        let report = try #require(SpeedReport(program: "Game", engine: "engine", frames: frames, isQuiet: true))
        #expect(report.frames == 200)
        #expect(abs(report.seconds - 2.19) < 1e-9)
        #expect(abs(report.averageFPS - 200 / 2.19) < 1e-9)
        #expect(report.medianMS == 10)
        #expect(report.slowestPercentMS == 90)  // the slowest two of 200
        #expect(abs(report.slowestPercentFPS - 1000.0 / 90) < 1e-9)
        #expect(report.longestMS == 120)
        #expect(report.over50MS == 2)
        #expect(report.over100MS == 1)
        #expect(report.gpuMS == 4)
        #expect(try JSONDecoder().decode(SpeedReport.self, from: JSONEncoder().encode(report)) == report)
    }

    @Test func hasNoReportWithoutFrames() {
        #expect(SpeedReport(program: "Game", engine: "engine", frames: [], isQuiet: true) == nil)
    }
}

@Suite struct SpeedRecorderTests {
    @Test func readsProcessorTimesFromPs() {
        let processes = MacMeter.parse("  412   1:02.50 /usr/libexec/x y\n    1 2:00:01.00 /sbin/launchd\nrubbish\n  7 x:y /bad\n")
        #expect(processes[412] == .init(path: "/usr/libexec/x y", seconds: 62.5))
        #expect(processes[1]?.seconds == 7201 && processes.count == 2)
    }

    @Test func sharesTheProcessorBetweenTheGameAndTheRest() throws {
        func sample(_ at: Double, _ seconds: [Int32: (String, Double)], busy: Double) -> ProcessorSample {
            ProcessorSample(taken: Date(timeIntervalSince1970: at), processes: seconds.mapValues { .init(path: $0.0, seconds: $0.1) }, busySeconds: busy)
        }
        let before = sample(0, [1: ("/e/bin/wine", 10), 2: ("/e/bin/wineserver", 1), 3: ("/usr/sbin/WindowServer", 5), 4: ("/other/bin/wineserver", 0)], busy: 0)
        let after = sample(10, [1: ("/e/bin/wine", 25), 2: ("/e/bin/wineserver", 2), 3: ("/usr/sbin/WindowServer", 8), 4: ("/other/bin/wineserver", 30), 5: ("/bin/compiler", 40)], busy: 60)
        let (shares, other) = SpeedRecorder.usage(from: before, to: after, programs: [1: "game.exe"], engine: "/e")
        #expect(shares == ["game.exe": 1.5, "wineserver": 0.1, "WindowServer": 0.3])
        #expect(try #require(other) == 6 - 1.9)
        #expect(SpeedRecorder.usage(from: nil, to: after, programs: [:], engine: "/e").other == nil)
    }

    @Test func recordingKeepsAnOverlayThatWasAskedFor() {
        #expect(FrameLog.recording(showsOverlay: false)["MTL_HUD_OPACITY"] == "0")
        #expect(FrameLog.recording(showsOverlay: true) == ["MTL_HUD_ENABLED": "1", "MTL_HUD_LOG_ENABLED": "1"])
    }
}
