import BrokeMyArmCore
import BrokeMyArmTestSupport
@testable import BrokeMyArmUI
import Foundation
import Testing

/// "Measure Speed" on the page of a game.
@MainActor
struct SpeedTests {
    private func app(launcher: String? = nil) async throws -> TestApp {
        let app = try await TestApp(launcher: launcher)
        app.model.meter = FakeMeter(programs: [4242: 0.5, 2: 0.5])
        app.model.speedSkip = .zero
        return app
    }

    /// Pretends that the process is the game, and has it draw until it has said a few lines.
    private func draw(_ app: TestApp, in bottle: Bottle.ID, _ processes: [BottleProcess], frames pid: Int32) async throws {
        let prefix = app.test.bottles.paths(bottle).prefix.path
        app.test.wine.state.withLock { $0.processes[prefix] = processes; $0.servers.insert(prefix) }
        let log = try #require(app.test.runner.logs(bottle).first)
        try await FakeMeter.write(30, frames: log.url, process: pid)
    }

    /// The game and whatever else runs in its bottle ends.
    private func close(_ app: TestApp, _ bottle: Bottle.ID) {
        let prefix = app.test.bottles.paths(bottle).prefix.path
        app.test.wine.state.withLock { $0.processes[prefix] = nil; $0.servers.remove(prefix) }
        app.program?.end(.exited(0))
    }

    private var environment: (TestApp) -> [String: String]? { { app in app.test.wine.state.withLock { $0.specs.last?.environment } } }

    @Test func theNextPlayIsMeasuredOnce() async throws {
        let app = try await app(), ref = try await app.game(), key = SpeedKey(ref)
        app.model.measureSpeed(key)
        #expect(app.model.speed(key).step == .waiting)
        app.model.cancelSpeedMeasurement(key)
        #expect(app.model.speed(key) == SpeedStatus())

        app.model.measureSpeed(key)
        await app.model.play(ref)
        #expect(environment(app)?["MTL_HUD_LOG_ENABLED"] == "1")
        let program = try #require(app.model.entry(ref)).game.program
        try await draw(app, in: ref.bottle, [BottleProcess(pid: 4242, started: .now, program: program)], frames: 4242)
        close(app, ref.bottle)
        try await eventually("there is a report") { app.model.speed(key).report != nil && app.model.speed(key).step == .idle }
        let report = try #require(app.model.speed(key).report)
        #expect(SpeedVerdict(report).summary == "20 frames a second, no freezes")
        #expect(app.model.speed(key).problem == nil)

        // It's on the disk too, for the next start of the app.
        let again = TestApp.model(app.test)
        await again.loadSpeed(key)
        #expect(again.speed(key).report?.frames == report.frames)

        // The play after that is an ordinary one.
        await app.model.play(ref)
        #expect(environment(app)?["MTL_HUD_LOG_ENABLED"] == nil)
        app.endServers()
        app.program?.end(.exited(0))
    }

    @Test func aGameThatClosesBeforeItDrawsSaysSo() async throws {
        let app = try await app(), ref = try await app.game(), key = SpeedKey(ref)
        app.model.measureSpeed(key)
        await app.model.play(ref)
        close(app, ref.bottle)
        try await eventually("it gave up") { app.model.speed(key).problem != nil }
        #expect(app.model.speed(key).problem?.contains("drew no frame") == true)
        #expect(app.model.speed(key).step == .idle && app.model.speed(key).report == nil)
    }

    @Test func aLaunchersGameIsMeasuredOnlyFromAClosedLauncher() async throws {
        let app = try await app(launcher: TestLauncher.recipe)
        let setup = try app.test.directory.file("downloads/MoonbaseSetup.exe", PEBuilder().build())
        let recipe = try #require(app.test.runner.recipes.launcher("moonbase"))
        let id = try await app.test.runner.install(NewInstallation(name: "Moonbase", installer: setup, sandbox: .off, launcher: recipe)).bottle
        try TestLauncher.fill(app.test.bottles.paths(id))
        _ = try await app.test.runner.stop(id)
        await app.model.refresh()
        let game = try #require(app.model.launcher(id)?.library.games.first { $0.name == "Lunar Drift" })
        let key = SpeedKey(bottle: id, target: .launcherGame(game.id))
        // Only what DXMT draws can be measured.
        #expect(app.model.canMeasureSpeed(game, of: try #require(app.model.launcher(id))))
        app.model.updateBottle(id) { $0.graphicsMethod = .method(.wine) }
        await app.model.finishSaving()
        await app.model.refresh()
        #expect(!app.model.canMeasureSpeed(game, of: try #require(app.model.launcher(id))))
        app.model.updateBottle(id) { $0.graphicsMethod = .automatic }
        await app.model.finishSaving()
        await app.model.refresh()
        app.model.measureSpeed(key)

        // The launcher runs: nothing is started, and the wish stays.
        let prefix = app.test.bottles.paths(id).prefix.path
        app.test.wine.state.withLock { $0.processes[prefix] = [TestLauncher.process(1)]; $0.servers.insert(prefix) }
        let started = app.test.wine.state.withLock { $0.specs.count }
        await app.model.playLauncherGame(game, in: id)
        #expect(app.model.notice?.message.contains("Quit Moonbase") == true, "\(app.model.notice?.message ?? "")")
        #expect(app.test.wine.state.withLock { $0.specs.count } == started)
        #expect(app.model.speed(key).step == .waiting)

        app.test.wine.state.withLock { $0.processes[prefix] = nil; $0.servers.remove(prefix) }
        let programs = app.test.wine.state.withLock { $0.programs.count }
        let playing = Task { await app.model.playLauncherGame(game, in: id) }
        try await eventually("the launcher started") { app.test.wine.state.withLock { $0.programs.count > programs } }
        try await draw(app, in: id, [TestLauncher.process(1), TestLauncher.process(2, game: "Lunar Drift")], frames: 2)
        await playing.value
        close(app, id)
        try await eventually("there is a report") { app.model.speed(key).report != nil }
        #expect(app.model.speed(key).report?.program == "Lunar Drift")
    }
}
