import BrokeMyArmCore
import BrokeMyArmTestSupport
@testable import BrokeMyArmUI
import Foundation
import Testing

@MainActor
struct PlayingTests {
    private static let crash = "wine: Unhandled page fault on read access to 0000000000000010 at address 0000000140001000 (thread 0024), starting debugger...\n"
    private static let modeSwitch = "0024:err:seh:NtRaiseException Exception frame is not in stack limits => unable to dispatch exception.\n"

    @Test func playAndStop() async throws {
        let app = try await TestApp(), ref = try await app.game(), model = app.model
        #expect(try app.state(ref) == .stopped)
        await model.play(ref)
        #expect(try app.state(ref) == .running && model.entry(ref)?.game.lastPlayed != nil)
        await model.stop(ref.bottle)
        #expect(try app.state(ref) == .stopped)
        try await Task.sleep(for: .milliseconds(400))
        // Someone who stops a game knows why it ended.
        #expect(model.reports.isEmpty && model.notice == nil)
    }

    @Test func aCrashIsExplained() async throws {
        let app = try await TestApp(), ref = try await app.game(), model = app.model
        await model.play(ref)
        try app.end(.exited(0), in: ref, log: Self.crash)
        try await eventually("a report") { model.reports[ref] != nil }
        #expect(model.reports[ref]?.outcome == .crashed && model.reports[ref]?.evidence != nil)
        await model.play(ref)
        #expect(model.reports[ref] == nil)
        await model.stop(ref.bottle)
    }

    @Test func aNormalEndIsNot() async throws {
        let app = try await TestApp(), ref = try await app.game(), model = app.model
        await model.play(ref)
        model.adoptRunningGames()
        try app.end(.exited(0), in: ref)
        try await eventually("the report of a quick end") { model.reports[ref] != nil }
        #expect(model.reports[ref]?.outcome == .endedEarly)
        model.dismissReport(ref)
        #expect(model.reports.isEmpty)
    }

    @Test func aStartThatFails() async throws {
        let app = try await TestApp(), ref = try await app.game(), model = app.model
        try FileManager.default.removeItem(at: #require(model.entry(ref)?.programURL))
        await model.play(ref)
        #expect(model.reports[ref]?.outcome == .notStarted)
        #expect(try app.state(ref) == .stopped)
    }

    @Test func aLauncherHandsOverToItsGame() async throws {
        let app = try await TestApp(), ref = try await app.game(), model = app.model
        await model.play(ref)
        try app.end(.exited(0), in: ref, serverStays: true)
        try await Task.sleep(for: .milliseconds(500))
        await model.refresh()
        #expect(model.reports.isEmpty)
        #expect(try app.state(ref) == .running)
        // The game that the launcher started crashes.
        let log = try #require(app.test.runner.logs(ref.bottle).first)
        let file = try FileHandle(forWritingTo: log.url)
        try file.seekToEnd()
        try file.write(contentsOf: Data(Self.crash.utf8))
        app.endServers()
        await model.refresh()
        try await eventually("a report") { model.reports[ref]?.outcome == .crashed }
    }

    /// The app was quit and opened again while the game ran.
    @Test func aGameFromAnEarlierSession() async throws {
        let app = try await TestApp(), ref = try await app.game()
        await app.model.play(ref)
        let later = TestApp.model(app.test)
        await later.reloadEngines()
        await later.refresh()
        later.adoptRunningGames()
        #expect(later.state(of: try #require(later.entry(ref))) == .running)
        try app.end(.exited(5), in: ref, log: Self.crash)
        await later.refresh()
        try await eventually("a report") { later.reports[ref]?.outcome == .crashed }

        await app.model.play(ref)
        await later.refresh()
        await later.stop(ref.bottle)
        #expect(later.state(of: try #require(later.entry(ref))) == .stopped)
    }

    /// `bma` started it a moment ago, and the app hasn't noticed yet.
    @Test func aGameThatSomethingElseJustStarted() async throws {
        let app = try await TestApp(), ref = try await app.game(), model = app.model
        let game = try #require(model.entry(ref)?.game), prefix = app.test.bottles.paths(ref.bottle).prefix.path
        _ = try await app.test.runner.launch(game: ref.game, in: ref.bottle)
        app.test.wine.state.withLock { $0.processes[prefix] = [BottleProcess(pid: 1, started: .now, program: game.program)] }
        #expect(try app.state(ref) == .stopped)
        await model.play(ref)
        #expect(app.test.wine.state.withLock { $0.programs.count } == 1)
        #expect(try app.state(ref) == .running && model.reports.isEmpty && model.notice == nil)
        // The app explains its end all the same.
        app.test.wine.state.withLock { $0.processes = [:] }
        try app.end(.exited(5), in: ref, log: Self.crash)
        await model.refresh()
        try await eventually("a report") { model.reports[ref]?.outcome == .crashed }
    }

    @Test func anotherProgramInTheBottle() async throws {
        let app = try await TestApp(), ref = try await app.game(), model = app.model
        let tool = URL(filePath: try app.test.program("tools/tool.exe"))
        await model.run(tool, with: ref)
        #expect(try app.state(ref) == .bottleBusy)
        try app.end(.exited(5), in: ref, log: Self.crash)
        try await eventually("a notice") { model.notice?.title.contains("tool.exe") == true }
        #expect(model.reports.isEmpty)

        model.notice = nil
        await model.run(app.test.directory.path("gone.exe"), with: ref)
        #expect(model.notice != nil)
    }

    /// The way out of the fault that makes 32-bit games crash at random.
    @Test func changeToAnEngineWithoutTheFault() async throws {
        let app = try await TestApp(), ref = try await app.game(engine: "engine-1"), model = app.model
        try TestWorkspace.addEngine("fixed", manifest: TestApp.fixedEngine, in: app.test.directory)
        await model.reloadEngines()
        await model.play(ref)
        try app.end(.exited(5), in: ref, log: Self.modeSwitch)
        try await eventually("a report") { model.reports[ref] != nil }
        #expect(model.reports[ref]?.suggestions.first == .useEngine("fixed"))
        await model.follow(.useEngine("fixed"), for: ref)
        #expect(model.entry(ref)?.bottle.settings.engine == "fixed" && model.reports[ref] == nil && model.engineChanges.isEmpty)
        #expect(try app.state(ref) == .running)
        #expect(await !model.changeEngine(ref.bottle, to: "engine-1"), "Not while it runs")
        #expect(model.notice != nil)
        await model.stop(ref.bottle)
    }

    @Test func anotherMethod() async throws {
        let app = try await TestApp(), ref = try await app.game(), model = app.model
        await model.follow(.useMethod(.wine), for: ref)
        #expect(try app.test.bottles.game(ref.game, in: ref.bottle).graphicsMethod == .method(.wine))
        #expect(try app.state(ref) == .running)
        await model.stop(ref.bottle)
    }

    @Test func logs() async throws {
        let app = try await TestApp(), ref = try await app.game(), model = app.model
        await model.play(ref)
        let log = model.logWindow
        log.show(LogTarget(try #require(model.entry(ref))))
        #expect(!log.isReading, "Nothing is read while nobody can see it")
        log.setSeen(true)
        try await eventually("the run") { log.selectedRun?.program == "Tiny_Orbit.exe" }
        try app.end(.exited(0), in: ref, log: "hello from Wine\nerr: it went wrong\n")
        try await eventually("the text") { log.lines.contains { $0.text == "hello from Wine" } }
        log.severity = .error
        try await eventually("only errors") { log.lines.map(\.text) == ["err: it went wrong"] }
        log.severity = nil
        log.search = "HELLO"
        try await eventually("the search") { log.lines.map(\.text) == ["hello from Wine"] }
        log.search = ""
        let file = app.test.directory.path("saved.txt")
        await log.save(to: file)
        #expect(try String(contentsOf: file, encoding: .utf8).contains("hello from Wine\n"))
        let first = try #require(log.selectedRun?.id)
        try await Task.sleep(for: .milliseconds(5))
        await model.play(ref)
        await log.refresh()
        #expect(log.selectedRun?.id != first && log.runs.contains { $0.id == first }, "It moves on to the newest run of the game")
        log.select(.run(first))
        await log.refresh()
        #expect(log.selectedRun?.id == first, "It stays with an older one that was chosen")
        log.setSeen(false)
        #expect(!log.isReading)
        await model.stop(ref.bottle)
    }

    @Test func aLongLogStaysSmallInTheWindow() async throws {
        let app = try await TestApp(), ref = try await app.game(), model = app.model
        await model.play(ref)
        let log = model.logWindow
        log.show(LogTarget(try #require(model.entry(ref))))
        log.setSeen(true)
        try await eventually("the run") { !log.lines.isEmpty }
        try app.end(.exited(0), in: ref, log: (0..<20_000).map { "line \($0)\n" }.joined(), serverStays: true)
        try await eventually("the end") { log.lines.last?.text == "line 19999" }
        #expect(log.lines.count <= 4000 && !log.isAtStart)
        // Scrolled up to the top, it reads older lines and drops the newest.
        log.isViewAtEnd = false
        let oldest = try #require(log.lines.first)
        log.wantEarlier()
        try await eventually("older lines") { log.lines.first.map { $0.position < oldest.position } == true }
        #expect(log.lines.count <= 4000)
        log.setSeen(false)
        await model.stop(ref.bottle)
    }
}
