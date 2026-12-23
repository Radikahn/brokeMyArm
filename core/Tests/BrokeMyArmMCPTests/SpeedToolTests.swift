import BrokeMyArmCore
import BrokeMyArmTestSupport
import Foundation
import Testing
@testable import BrokeMyArmMCP

struct SpeedToolTests {
    /// Waits for the program that was started, pretends that it's the game, and has it draw.
    private func draw(_ test: TestServer, in bottle: Bottle.ID, _ process: BottleProcess) async throws {
        try await test.started()
        let prefix = test.store.paths(bottle).prefix.path
        test.test.wine.state.withLock { $0.processes[prefix] = [process]; $0.servers.insert(prefix) }
        let log = try #require(test.test.runner.logs(bottle).first)
        try await FakeMeter.write(30, frames: log.url, process: process.pid)
    }

    @Test func recordsAGameAndReportsItsFrames() async throws {
        let test = try await TestServer()
        let game = try test.store.game(test.ref.game, in: test.ref.bottle)
        async let answer = test.call("measure_speed", ["game": "Tiny Orbit", "skip_seconds": 0, "seconds": 2])
        try await draw(test, in: test.ref.bottle, BottleProcess(pid: 4242, started: .now, program: game.program))
        let report = try #require(try await answer["result"])
        #expect(report["game"] == "Tiny Orbit" && report["engine"] == "engine-1" && report["display_hz"]?.number == 120)
        #expect(report["median_frame_ms"]?.number == 50 && report["frames_per_second"]?.number == 20 && report["graphics_chip_ms_per_frame"]?.number == 5)
        #expect(report["processor_cores"]?["orbit.exe"] == .double(0.5))
        #expect(report["mac_was_quiet"] == true)
        #expect(report["summary"] == "20 frames a second, no freezes" && report["findings"]?.items?.first?["cause"] == "unclear")
        // It's kept, so that "why is it slow?" can be answered later.
        let kept = try #require(try await test.call("get_game", ["game": "Tiny Orbit"])["speed"])
        #expect(kept["summary"] == report["summary"] && kept["findings"] == report["findings"])
        let environment = try #require(test.test.wine.state.withLock { $0.specs.last?.environment })
        #expect(environment["MTL_HUD_LOG_ENABLED"] == "1" && environment["MTL_HUD_OPACITY"] == "0")
    }

    @Test func aGameThatWasNeverMeasuredSaysHowToMeasureIt() async throws {
        let test = try await TestServer()
        #expect(try await test.call("get_game", ["game": "Tiny Orbit"])["speed"]?.text?.contains("measure_speed") == true)
    }

    @Test func playingNormallyRecordsNothing() async throws {
        let test = try await TestServer()
        _ = try await test.call("play_game", ["game": "Tiny Orbit", "watch_seconds": 0])
        try await test.started()
        let environment = try #require(test.test.wine.state.withLock { $0.specs.last?.environment })
        #expect(environment["MTL_HUD_LOG_ENABLED"] == nil && environment["MTL_HUD_ENABLED"] == nil)
        test.test.wine.state.withLock { $0.programs.last }?.end(.exited(0))
    }

    @Test func aBusyMacIsSaidSo() async throws {
        let test = try await TestServer(meter: FakeMeter(busy: 8, programs: [4242: 1]))
        let game = try test.store.game(test.ref.game, in: test.ref.bottle)
        async let answer = test.call("measure_speed", ["game": "Tiny Orbit", "skip_seconds": 0, "seconds": 2])
        try await draw(test, in: test.ref.bottle, BottleProcess(pid: 4242, started: .now, program: game.program))
        let report = try #require(try await answer["result"])
        #expect(report["mac_was_quiet"] == false && report["findings"]?.items?.first?["cause"] == "busy_mac")
    }

    @Test func aGameThatStopsBeforeItDrawsIsNamed() async throws {
        let test = try await TestServer()
        async let message = test.error("measure_speed", ["game": "Tiny Orbit", "skip_seconds": 0, "seconds": 2])
        try await test.started()
        // It ends, and the bottle stops with it.
        test.test.wine.state.withLock { $0.programs.last?.end(.exited(1)); $0.servers = [] }
        #expect(try await message.contains("drew no frame"))
    }

    // MARK: Launchers

    private func launcher() async throws -> (TestServer, Bottle.ID) {
        let test = try await TestServer(launcher: TestLauncher.recipe)
        let setup = try test.test.directory.file("downloads/MoonbaseSetup.exe", PEBuilder().build())
        let recipe = try #require(test.test.runner.recipes.launcher("moonbase"))
        let id = try await test.test.runner.install(NewInstallation(name: "Moonbase", installer: setup, sandbox: .off, launcher: recipe)).bottle
        try TestLauncher.fill(test.store.paths(id))
        _ = try await test.test.runner.stop(id)
        return (test, id)
    }

    @Test func recordsAGameThatALauncherStarts() async throws {
        let (test, id) = try await launcher()
        let programs = test.test.wine.state.withLock { $0.programs.count }
        async let answer = test.call("measure_speed", ["game": "Lunar Drift", "skip_seconds": 0, "seconds": 2])
        try await test.started(programs + 1)
        let prefix = test.store.paths(id).prefix.path
        let game = TestLauncher.process(2, game: "Lunar Drift"), its = TestLauncher.process(1)
        test.test.wine.state.withLock { $0.processes[prefix] = [its, game]; $0.servers.insert(prefix) }
        let log = try #require(test.test.runner.logs(id).first)
        try await FakeMeter.write(30, frames: log.url, process: game.pid)
        let report = try #require(try await answer["result"])
        #expect(report["game"] == "Lunar Drift" && report["median_frame_ms"]?.number == 50)
        let listed = try #require(try await test.call("list_library")["bottles"]?.items?.compactMap { $0["launcher"]?["games"]?.items }.joined()
            .first { $0["name"] == "Lunar Drift" })
        #expect(listed["speed"]?["summary"] == report["summary"])
        let spec = try #require(test.test.wine.state.withLock { $0.specs.last })
        #expect(spec.environment["MTL_HUD_LOG_ENABLED"] == "1" && spec.arguments.suffix(2) == ["-play", "12"])
    }

    @Test func aLauncherThatAlreadyRunsIsLeftAlone() async throws {
        let (test, id) = try await launcher()
        let prefix = test.store.paths(id).prefix.path
        test.test.wine.state.withLock { $0.processes[prefix] = [TestLauncher.process(1)]; $0.servers.insert(prefix) }
        let before = test.test.wine.state.withLock { $0.specs.count }
        let message = try await test.error("measure_speed", ["game": "Lunar Drift", "seconds": 2])
        #expect(message.contains("Quit Moonbase"), "\(message)")
        #expect(test.test.wine.state.withLock { $0.specs.count } == before)
        #expect(test.test.wine.state.withLock { $0.signals.isEmpty })
    }
}
