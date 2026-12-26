import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport

struct PlayTests {
    let test: TestWorkspace
    var store: BottleStore { test.bottles }
    var runner: ProgramRunner { test.runner }

    init() throws { test = try TestWorkspace(engines: ["engine-1", "engine-2"]) }

    private func addGame(engine: String? = nil) async throws -> GameRef {
        try test.directory.file("installed/Tiny Orbit/orbit.exe", PEBuilder(imports: ["d3d11.dll"]).build())
        var new = NewGame(try await GameScan.scan(test.directory.path("installed/Tiny Orbit")))
        new.engine = engine
        new.arguments = ["-x"]
        return try await store.addGame(new)
    }

    private func isRunning(_ game: Game, _ ref: GameRef) throws -> Bool {
        try store.runningGames(in: store.bottle(ref.bottle), activity: store.activity(ref.bottle)).contains(game.id)
    }

    @Test func playInADesktop() async throws {
        let ref = try await addGame()
        let running = try await runner.launch(game: ref.game, in: ref.bottle)
        #expect(running.plan.isSandboxed && running.plan.desktop == .standard)
        #expect(running.plan.process.arguments.drop { $0 != "--" } == ["--", "explorer", "/desktop=Tiny-Orbit,1280x720", #"C:\Games\Tiny Orbit\orbit.exe"#, "-x"])
        #expect(running.plan.process.workingDirectory.lastPathComponent == "Tiny Orbit")
        let game = try store.game(ref.game, in: ref.bottle)
        #expect(game.lastPlayed != nil)
        #expect(try isRunning(game, ref))
        try await runner.stop(ref.bottle)
        #expect(try !isRunning(game, ref))
    }

    @Test func theWindowIsNamedAfterTheGame() async throws {
        let ref = try await addGame()
        for (name, title) in [("Pokémon, Édition 2™", "Pokemon-Edition-2"), ("TEST do not play", "TEST-do-not-play"), ("大航海", "orbit")] {
            try await store.updateGame(ref.game, in: ref.bottle) { $0.name = name }
            let plan = try runner.plan(LaunchRequest(store.game(ref.game, in: ref.bottle)), in: ref.bottle)
            #expect(plan.process.arguments.contains("/desktop=\(title),1280x720"))
        }
    }

    @Test func playWithoutADesktop() async throws {
        let ref = try await addGame()
        try await store.updateGame(ref.game, in: ref.bottle) { $0.desktop = nil }
        let game = try store.game(ref.game, in: ref.bottle)
        let plan = try runner.plan(LaunchRequest(game), in: ref.bottle)
        #expect(plan.process.arguments.suffix(2).first?.hasSuffix("/drive_c/Games/Tiny Orbit/orbit.exe") == true)
    }

    @Test func aProgramOutsideTheBottleInADesktop() async throws {
        let bottle = try await store.create(name: "A", sandbox: .off)
        let program = try test.program("tools/mod tool.exe")
        let plan = try runner.plan(LaunchRequest(program: program, desktop: .standard), in: bottle.id)
        #expect(plan.process.arguments == ["explorer", "/desktop=mod-tool,1280x720", "Z:" + program.replacing("/", with: "\\")])
    }

    @Test func aChosenMethodIsUsedEvenIfItDoesntFit() async throws {
        let ref = try await addGame()
        try await store.updateGame(ref.game, in: ref.bottle) { $0.graphicsMethod = .method(.wine) }
        #expect(try runner.plan(LaunchRequest(store.game(ref.game, in: ref.bottle)), in: ref.bottle).method.id == .wine)
        try await store.updateGame(ref.game, in: ref.bottle) { $0.graphicsMethod = .method(.d3dmetal) }
        await #expect(throws: CoreError.self) { try await runner.launch(game: ref.game, in: ref.bottle) }
    }

    @Test func otherProgramsInTheBottleAreNotTheGame() async throws {
        let ref = try await addGame()
        let game = try store.game(ref.game, in: ref.bottle)
        _ = try await runner.launch(LaunchRequest(program: test.program("tools/tool.exe")), in: ref.bottle)
        #expect(store.activity(ref.bottle).isRunning)
        #expect(try !isRunning(game, ref))
    }

    @Test func aLauncherCountsUntilItsGameEnds() throws {
        let alive = try #require(ProcessIdentity(pid: getpid()))
        func session(_ programs: [StartedProgram]) -> BottleSession {
            BottleSession(engine: "e", sandbox: .on, started: .now, program: "x", processes: programs)
        }
        let launcher = StartedProgram(path: "/launcher", process: nil), tool = StartedProgram(path: "/tool", process: alive)
        #expect(session([launcher]).state(of: "/launcher") == .ended)
        #expect(session([launcher, tool]).state(of: "/launcher") == .notStarted && session([launcher, tool]).state(of: "/tool") == .running)
        #expect(session([]).state(of: "/launcher") == .notStarted)
    }

    // MARK: Not twice

    private var programsStarted: Int { test.wine.state.withLock { $0.programs.count } }

    /// Makes what starts from now on count as running, until the process that this returns ends.
    private func startsRealPrograms() throws -> Process {
        let sleeper = Process()
        sleeper.executableURL = URL(filePath: "/bin/sleep")
        sleeper.arguments = ["120"]
        try sleeper.run()
        test.wine.state.withLock { $0.processIdentifier = sleeper.processIdentifier }
        return sleeper
    }

    @Test func aGameThatRunsIsntStartedAgain() async throws {
        let ref = try await addGame(), sleeper = try startsRealPrograms()
        defer { sleeper.terminate() }
        _ = try await runner.launch(game: ref.game, in: ref.bottle)
        let played = try store.game(ref.game, in: ref.bottle).lastPlayed
        await #expect(throws: CoreError.gameRunning(name: "Tiny Orbit")) { try await runner.launch(game: ref.game, in: ref.bottle) }
        #expect(programsStarted == 1 && runner.logs(ref.bottle).count == 1)
        #expect(try store.game(ref.game, in: ref.bottle).lastPlayed == played)
        // Whoever names a program instead of a game gets what they ask for.
        _ = try await runner.launch(LaunchRequest(program: store.game(ref.game, in: ref.bottle).program), in: ref.bottle)
        #expect(programsStarted == 2)

        // Wine's server stays for a few seconds. That's no reason to wait.
        sleeper.terminate()
        // Not `waitUntilExit()`: on another thread than the one that started the process,
        // it sometimes never returns.
        while sleeper.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(store.activity(ref.bottle).isRunning)
        _ = try await runner.launch(game: ref.game, in: ref.bottle)
        #expect(programsStarted == 3)
    }

    /// The app, `bma` and an assistant press Play at the same moment.
    @Test func ofSeveralStartsAtOnceOneWorks() async throws {
        let ref = try await addGame(), sleeper = try startsRealPrograms()
        defer { sleeper.terminate() }
        let (_, lock) = try await store.lock(ref.bottle)
        let starts = (0..<4).map { _ in Task { [runner] in try await runner.launch(game: ref.game, in: ref.bottle) } }
        // Long enough for all of them to get as far as the lock, while nothing runs yet.
        try await Task.sleep(for: .milliseconds(300))
        lock.release()
        var refused = 0
        for start in starts {
            do {
                _ = try await start.value
            } catch CoreError.gameRunning(name: "Tiny Orbit") { refused += 1 }
        }
        #expect(refused == 3 && programsStarted == 1)
    }

    /// Something other than BrokeMyArm started it, or a program in its bottle did.
    @Test func aGameIsKnownByItsFile() async throws {
        let ref = try await addGame(), prefix = store.paths(ref.bottle).prefix.path
        test.wine.state.withLock {
            $0.servers = [prefix]
            $0.processes[prefix] = [BottleProcess(pid: 1, started: .now, program: #"C:\games\tiny orbit\ORBIT.exe"#)]
        }
        await #expect(throws: CoreError.gameRunning(name: "Tiny Orbit")) { try await runner.launch(game: ref.game, in: ref.bottle) }
        #expect(programsStarted == 0)
    }

    /// Steam or the EA app stays open when its game has ended, and it decides itself what
    /// a second start of the game does.
    @Test func gamesThatNeedALauncherAreLeftToIt() async throws {
        let ref = try await addGame(), prefix = store.paths(ref.bottle).prefix.path
        _ = try await runner.launch(game: ref.game, in: ref.bottle)
        // The game has passed itself on to a launcher that someone installed next to it.
        test.wine.state.withLock { $0.processes[prefix] = [BottleProcess(pid: 1, started: .now, program: #"C:\Moonbase\moonbase.exe"#)] }
        let folder = store.paths(ref.bottle).driveC.appending(path: "Moonbase")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try PEBuilder().build().write(to: folder.appending(path: "moonbase.exe"))
        #expect(try isRunning(store.game(ref.game, in: ref.bottle), ref))
        _ = try await runner.launch(game: ref.game, in: ref.bottle)
        #expect(programsStarted == 2)

        // In the bottle of a launcher, not even the game itself keeps a second start back.
        _ = try await store.updateSettings(ref.bottle) { $0.launcher = BottleLauncher(recipe: "moonbase") }
        test.wine.state.withLock { $0.processes[prefix] = [BottleProcess(pid: 1, started: .now, program: #"C:\Games\Tiny Orbit\orbit.exe"#)] }
        let launchers = ProgramRunner(store: store, sandboxTool: runner.sandboxTool, recipes: try launcherRecipes())
        _ = try await launchers.launch(game: ref.game, in: ref.bottle)
        #expect(programsStarted == 3)
    }

    private func launcherRecipes() throws -> RecipeStore {
        try test.directory.file("recipes/a-launcher/launcher.json", Data(LauncherTests.recipe.utf8))
        return RecipeStore(directory: test.directory.path("recipes"))
    }

    // MARK: Changing the engine

    @Test func changeEngine() async throws {
        let ref = try await addGame(engine: "engine-1")
        let save = try store.bottle(ref.bottle).paths.driveC.appending(path: "users/me/Documents/save.dat")
        try Data("progress".utf8).write(to: save)
        let changed = try await runner.changeEngine(ref.bottle, to: "engine-2")
        #expect(changed.settings.engine == "engine-2" && changed.settings.games.count == 1)
        #expect(try Data(contentsOf: save) == Data("progress".utf8))
        // Programs that ran in the bottle could have changed what this runs.
        let update = try #require(test.wine.state.withLock { $0.specs.last { $0.arguments.contains("--update") } })
        #expect(update.executable == runner.sandboxTool && update.arguments.contains(test.directory.path("engines/engine-2").path))
        // Otherwise a launcher would start, because it starts with Windows.
        #expect(update.arguments.contains("--init"))
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: changed.paths.directory.path)) == ["bottle.json", "data", "logs"])
    }

    @Test func setupDoesNotWaitForServices() async throws {
        let ref = try await addGame(engine: "engine-1")
        let bottle = try store.bottle(ref.bottle)
        test.wine.state.withLock { $0.setupLeavesService = true }
        let setup = try WindowsSetup(engine: store.engines.engine("engine-2"), paths: bottle.paths, runtime: store.runtime, patience: .milliseconds(50))
        try await setup.run(.update)
        #expect(!test.wine.isServerRunning(prefix: bottle.paths.prefix))
        #expect(test.wine.state.withLock { $0.specs.last?.arguments } == ["-k"])
    }

    @Test func aFailedChangeOfEngineChangesNothing() async throws {
        let ref = try await addGame(engine: "engine-1")
        let before = try store.bottle(ref.bottle)
        test.wine.state.withLock { $0.setupStatus = .exited(1) }
        await #expect(throws: CoreError.self) { try await runner.changeEngine(ref.bottle, to: "engine-2") }
        #expect(try store.bottle(ref.bottle) == before)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: before.paths.directory.path)) == ["bottle.json", "data", "logs"])
        await #expect(throws: CoreError.self) { try await runner.changeEngine(ref.bottle, to: "engine-9") }
        // Without the sandbox tool it must not fall back to running outside.
        let count = test.wine.state.withLock { $0.specs.count }
        await #expect(throws: CoreError.sandboxToolMissing) { try await ProgramRunner(store: store, sandboxTool: nil).changeEngine(ref.bottle, to: "engine-2") }
        #expect(test.wine.state.withLock { $0.specs[count...].allSatisfy { $0.executable.lastPathComponent == "wineserver" } })
    }

    // MARK: Which engine

    @Test func recommendedEngine() throws {
        let directory = TemporaryDirectory()
        let store = EngineStore(directory: directory.path("engines"))
        func program(_ builder: PEBuilder) throws -> WindowsProgram { try WindowsProgram(url: directory.file("p.exe", builder.build())) }
        let old32 = try program(PEBuilder(imports: ["d3d8.dll"])), new32 = try program(PEBuilder(imports: ["d3d11.dll"])), new64 = try program(PEBuilder(is64: true, imports: ["d3d11.dll"]))
        #expect(store.recommended(for: new32) == nil)

        try TestWorkspace.addEngine(Engine.provenID, in: directory)
        func manifest(_ built: String, fixes: String = "") -> String {
            #"{"manifestVersion": 1, "built": "\#(built)", "windowsArchitectures": ["i386", "x86_64"], "graphicsMethods": ["dxmt", "wine"]\#(fixes)}"#
        }
        try TestWorkspace.addEngine("faulty", manifest: manifest("2026-12-20T00:00:00Z"), in: directory)
        #expect(store.recommended(for: new64)?.id == "faulty")
        #expect(store.recommended(for: new32)?.id == Engine.provenID)
        // Here the proven one crashes every time.
        #expect(store.recommended(for: old32)?.id == "faulty")

        try TestWorkspace.addEngine("fixed", manifest: manifest("2026-12-01T00:00:00Z", fixes: #", "fixes": ["wow64-mode-switch"]"#), in: directory)
        #expect(store.recommended(for: new32)?.id == "fixed" && store.recommended(for: old32)?.id == "fixed")
        // 64-bit programs don't have the problem, so the newest is best.
        #expect(store.recommended(for: new64)?.id == "faulty")
    }

    @Test func engineNames() throws {
        let directory = TemporaryDirectory()
        try TestWorkspace.addEngine(Engine.provenID, in: directory)
        try TestWorkspace.addEngine("mine", in: directory)
        try TestWorkspace.addEngine("built", manifest: #"{"manifestVersion": 1, "components": {"wine": "12.0-rc3", "dxmt": "0.81"}}"#, in: directory)
        #expect(EngineStore(directory: directory.path("engines")).all().map(\.displayName) == ["Wine 12.0-rc3 with DXMT 0.81", "Wine 8.16 with DXMT 0.81", "mine"])
    }
}

// Swift Testing has a type with this name too.
private typealias ExitStatus = BrokeMyArmCore.ExitStatus

struct RunReportTests {
    // Real messages from the engines we have.
    static let crash = "wine: Unhandled page fault on write access to 00000004 at address 00401234 (thread 0024), starting debugger..."
    static let modeSwitch = "wine: Unhandled page fault on read access to 00002EC5 at address 7BC01135 (thread 0024), starting debugger..."
    static let stackLimits = "0144:err:seh:NtRaiseException Exception frame is not in stack limits => unable to dispatch exception."

    let directory = TemporaryDirectory()

    private func context(_ builder: PEBuilder = PEBuilder(imports: ["d3d11.dll"]), fixedEngine: Bool = false) throws -> RunReport.Context {
        try TestWorkspace.addEngine("engine-1", in: directory)
        if fixedEngine {
            try TestWorkspace.addEngine("fixed", manifest: #"{"manifestVersion": 1, "windowsArchitectures": ["i386"], "graphicsMethods": ["dxmt", "wine"], "fixes": ["wow64-mode-switch"]}"#, in: directory)
        }
        let engines = EngineStore(directory: directory.path("engines")).all().filter { fixedEngine || $0.id != "fixed" }
        return .init(program: try WindowsProgram(url: directory.file("p.exe", builder.build())), engine: engines.first { $0.id == "engine-1" }, method: .dxmt, engines: engines)
    }

    private func report(_ status: ExitStatus?, _ log: String = "", after duration: TimeInterval = 100, wasStopped: Bool = false, context: RunReport.Context = .init()) -> RunReport {
        RunReport(name: "Orbit", status: status, duration: duration, log: log, wasStopped: wasStopped, context: context)
    }

    @Test func goodEndings() {
        #expect(!report(.exited(0)).isProblem)
        // Many games end with a code of their own.
        #expect(!report(.exited(3)).isProblem)
        #expect(report(.killed(signal: SIGKILL), Self.crash).outcome == .stopped)
        #expect(report(.exited(5), Self.crash, wasStopped: true).outcome == .stopped)
        #expect(!report(nil).isProblem)
    }

    @Test func crashes() throws {
        // In a Windows desktop the status is always 0, so the log has to tell.
        for status in [ExitStatus.exited(0), .exited(5), nil] { #expect(report(status, Self.crash).outcome == .crashed) }
        #expect(report(.exited(5), Self.crash).evidence == Self.crash)
        #expect(report(.killed(signal: SIGSEGV)).outcome == .crashed)
        // The header repeats what someone typed, so it proves nothing.
        #expect(!report(.exited(0), "# Note: \(Self.crash)").isProblem)
    }

    @Test func theKnownFault() throws {
        for line in [Self.modeSwitch, Self.stackLimits] {
            let alone = report(.exited(5), line, context: try context())
            #expect(alone.message.contains("known fault") && alone.suggestions == [.playAgain, .readLog])
            let fixable = report(.exited(5), line, context: try context(fixedEngine: true))
            #expect(fixable.message.contains("change to that engine") && fixable.suggestions == [.useEngine("fixed"), .playAgain, .readLog])
        }
        // On an engine without the fault, or in a 64-bit program, it must be something else.
        var fixed = try context(fixedEngine: true)
        fixed.engine = fixed.engines.first { $0.id == "fixed" }
        #expect(!report(.exited(5), Self.modeSwitch, context: fixed).message.contains("known fault"))
        #expect(!report(.exited(5), Self.modeSwitch, context: try context(PEBuilder(is64: true, imports: ["d3d11.dll"]))).message.contains("known fault"))
    }

    @Test func missingFiles() {
        let missing = #"0024:err:module:import_dll Library MSVCR100.dll (which is needed by L"C:\\Games\\orbit.exe") not found"#
        let failed = #"0024:err:module:loader_init Importing dlls for L"C:\\Games\\orbit.exe" failed, status c0000135"#
        let found = report(.exited(53), missing + "\n" + failed, after: 1)
        #expect(found.outcome == .missingFile("MSVCR100.dll") && found.message.contains("Visual C++"))
        // On its own it's only a plugin that wasn't loaded.
        #expect(!report(.exited(0), missing).isProblem)
    }

    @Test func otherTrouble() throws {
        #expect(report(.exited(1), after: 2).outcome == .endedEarly)
        #expect(report(.exited(0), after: 2).outcome == .endedEarly)
        #expect(report(.exited(1), "err: Failed to create metal view", context: try context(fixedEngine: true)).suggestions.contains(.useEngine("fixed")))
        let refused = RunReport(name: "Orbit", error: CoreError.noSuitableMethod(program: "orbit.exe", explanation: "Because."), context: try context(fixedEngine: true))
        #expect(refused.outcome == .notStarted && refused.suggestions.contains(.useEngine("fixed")))
        #expect(RunReport(name: "Orbit", error: CoreError.sandboxToolMissing, context: try context(fixedEngine: true)).suggestions.isEmpty)
    }
}
