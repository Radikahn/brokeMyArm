import BrokeMyArmTestSupport
import Foundation
import Testing
@testable import BrokeMyArmCore

@Suite struct SpeedVerdictTests {
    /// A minute of frames that each took so long, with these freezes in it.
    private func report(_ intervalMS: Double, gpu: Double = 2, freezes: [Double] = [], shares: [String: Double] = ["game.exe": 0.3],
                        refreshRate: Double? = 120, isQuiet: Bool = true) throws -> SpeedReport {
        let intervals = [Double](repeating: intervalMS, count: Int(60_000 / intervalMS)) + freezes
        let frames = intervals.map { FrameLog.Frame(shown: Date(timeIntervalSince1970: 1000), intervalMS: $0, gpuMS: gpu) }
        return try #require(SpeedReport(program: "Game", engine: "engine", frames: frames, refreshRate: refreshRate, processorShares: shares, isQuiet: isQuiet))
    }

    private func causes(_ report: SpeedReport) -> [SpeedVerdict.Cause] { SpeedVerdict(report).findings.map(\.cause) }

    @Test func saysInOneLineHowItRan() throws {
        #expect(SpeedVerdict(try report(1000 / 59.8)).summary == "59.8 frames a second, no freezes")
        #expect(SpeedVerdict(try report(1000 / 60, freezes: [80])).summary == "59.9 frames a second, 1 short freeze")
        #expect(SpeedVerdict(try report(25, freezes: [80, 90])).summary == "39.9 frames a second, 2 short freezes")
        #expect(SpeedVerdict(try report(25, freezes: [80, 1500])).summary == "39 frames a second, 2 freezes")
    }

    /// As Most Wanted once ran: most frames over 50 ms, and nothing stood still.
    @Test func aSlowGamesFramesAreNoFreezes() throws {
        let slow = try report(58, freezes: [120, 170])
        #expect(slow.over50MS > 1000 && slow.freezes == 0)
        #expect(SpeedVerdict(slow).summary == "17.2 frames a second, no freezes")
        #expect(!causes(slow).contains(.freezes))
        // Three times as long as the others is one.
        let stuck = try report(58, freezes: [174, 600])
        #expect(stuck.freezes == 2 && SpeedVerdict(stuck).summary.hasSuffix(", 2 freezes"))
        // At 60 frames a second it's still over 50 ms.
        #expect(try report(1000 / 60, freezes: [50, 51]).freezes == 1)
    }

    @Test(arguments: [30.0, 60, 120]) func nothingHeldAGameBackThatKeptToALimit(_ limit: Double) throws {
        // Also when the chip is busy most of the time: it may run slower then, to save power.
        let verdict = SpeedVerdict(try report(1000 / limit, gpu: 900 / limit, shares: ["game.exe": 2]))
        #expect(verdict.findings.map(\.cause) == [.nothing])
        #expect(verdict.findings[0].what.contains("\(Int(limit)) frames a second") && verdict.findings[0].advice.isEmpty)
    }

    @Test func namesTheGraphicsChipWhenItTakesMostOfAFrame() throws {
        let finding = SpeedVerdict(try report(25, gpu: 23, shares: ["game.exe": 1.4])).findings[0]
        #expect(finding.cause == .graphicsChip && finding.what.contains("23 of the 25 milliseconds"), "\(finding)")
        #expect(causes(try report(25, gpu: 15)) == [.unclear])
    }

    @Test func namesTheProgramThatKeptACoreBusy() throws {
        let finding = SpeedVerdict(try report(25, shares: ["game.exe": 1.4, "helper.exe": 0.2, "WindowServer": 3, "coreaudiod": 2])).findings[0]
        #expect(finding.cause == .processor && finding.what.contains("game.exe kept 1.4 cores busy"), "\(finding)")
        #expect(causes(try report(25, shares: ["game.exe": 0.8, "WindowServer": 3])) == [.unclear])
        // Wine's server has one thread, so less than a whole core of it is already tight.
        #expect(causes(try report(25, shares: ["game.exe": 1.4, "wineserver": 0.85])) == [.wineServer])
    }

    @Test func saysFirstThatTheMacWasBusy() throws {
        let verdict = SpeedVerdict(try report(25, gpu: 23, freezes: [300], isQuiet: false))
        #expect(verdict.findings.map(\.cause) == [.busyMac, .graphicsChip, .freezes])
        #expect(verdict.findings[0].what.hasPrefix("Other programs kept the Mac busy"))
        #expect(verdict.findings[2].what == "It froze once, for 0.3 seconds.")
        // Without a sample, nobody knows.
        #expect(SpeedVerdict(try report(25, shares: [:], isQuiet: false)).findings[0].what.contains("too short to tell"))
    }

    @Test func freezesDoNotHideALimit() throws {
        let verdict = SpeedVerdict(try report(1000 / 60, freezes: [120, 700]))
        #expect(verdict.findings.map(\.cause) == [.nothing, .freezes])
        #expect(verdict.findings[0].what.hasPrefix("Apart from the freezes"))
        #expect(verdict.findings[1].what == "It froze 2 times, the longest for 0.7 seconds.")
        // Long ones pull the average far below what the game does between them.
        #expect(causes(try report(1000 / 60, freezes: [2500, 2500, 2500, 2500])) == [.nothing, .freezes])
    }

    @Test func keepsTheLastReportOfEachGameBesideTheBottle() async throws {
        let test = try TestWorkspace()
        let bottle = try await test.bottles.create(name: "Bottle")
        let first = UUID(), launched = SpeedRecorder.Target.launcherGame("12")
        #expect(test.bottles.speedReport(of: .game(first), in: bottle.id) == nil)
        var one = try report(25), other = try report(1000 / 60)
        (one.started, other.started) = (Date(timeIntervalSince1970: 1000), Date(timeIntervalSince1970: 2000))
        try await test.bottles.saveSpeedReport(one, of: .game(first), in: bottle.id)
        try await test.bottles.saveSpeedReport(other, of: launched, in: bottle.id)
        #expect(test.bottles.speedReport(of: .game(first), in: bottle.id) == one)
        #expect(test.bottles.speedReport(of: launched, in: bottle.id) == other)
        try await test.bottles.saveSpeedReport(other, of: .game(first), in: bottle.id)
        #expect(test.bottles.speedReport(of: .game(first), in: bottle.id) == other)

        // Outside what a sandboxed program can change, and nothing bad comes of one that is damaged.
        let file = bottle.paths.directory.appending(path: "speed.json")
        #expect(FileManager.default.fileExists(atPath: file.path))
        try Data("rubbish".utf8).write(to: file)
        #expect(test.bottles.speedReport(of: launched, in: bottle.id) == nil)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: test.directory.url.appending(path: "elsewhere.json"))
        #expect(test.bottles.speedReport(of: launched, in: bottle.id) == nil)
    }
}
