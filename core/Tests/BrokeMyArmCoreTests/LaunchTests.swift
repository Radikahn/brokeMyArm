import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport

struct LaunchTests {
    let test: TestWorkspace
    var store: BottleStore { test.bottles }
    var runner: ProgramRunner { test.runner }

    init() throws { test = try TestWorkspace() }

    // MARK: Planning

    @Test func plan() async throws {
        let bottle = try await store.create(name: "A", sandbox: .off)
        let program = try test.program()
        let plan = try runner.plan(LaunchRequest(program: program, arguments: ["-w", "a b"]), in: bottle.id)
        #expect(plan.method.id == .dxmt)
        #expect(plan.process.executable.path.hasSuffix("engine-1/bin/wine"))
        #expect(plan.process.arguments == [program, "-w", "a b"])
        #expect(plan.process.workingDirectory.path == test.directory.path("games").path)
        let environment = plan.process.environment
        #expect(environment["WINEPREFIX"] == bottle.paths.prefix.path)
        #expect(environment["HOME"] == bottle.paths.home.path)
        #expect(environment["WINEDLLOVERRIDES"] == "d3d10core=b;d3d11=b;dxgi=b;mscoree=;mshtml=;winedbg.exe=;winemenubuilder.exe=;winemetal=b")
        // Nothing from our own environment may leak into a Windows program.
        let expected: Set = ["PATH", "USER", "LOGNAME", "HOME", "TMPDIR", "LANG", "WINEPREFIX", "WINEDLLOVERRIDES", "WINEDEBUG",
                             "WINE_D3D_CONFIG", "DXMT_LOG_PATH", "DXMT_SHADER_CACHE_PATH", "MVK_CONFIG_LOG_LEVEL"]
        #expect(Set(environment.keys.filter { !$0.hasPrefix("LC_") }) == expected)
    }

    @Test func theDriverHearsHowToShowADesktop() async throws {
        let bottle = try await store.create(name: "A", sandbox: .off)
        let program = try test.program()
        var game = Game(name: "My Game!", program: program)
        game.desktop = .standard
        var request = LaunchRequest(game)
        request.program = program
        var plan = try runner.plan(request, in: bottle.id)
        #expect(plan.process.environment["WINE_PRESENTED_NAME"] == "My-Game")
        #expect(plan.process.environment["WINE_PRESENTED_FULLSCREEN"] == nil)
        #expect(!plan.notes.contains(Engine.windowCaution))

        request.isFullScreen = true
        plan = try runner.plan(request, in: bottle.id)
        #expect(plan.process.environment["WINE_PRESENTED_FULLSCREEN"] == "y")
        // The test engine doesn't say that it can, so the person is told.
        #expect(plan.notes.contains(Engine.windowCaution))

        request.desktop = nil
        plan = try runner.plan(request, in: bottle.id)
        #expect(plan.process.environment["WINE_PRESENTED_NAME"] == nil)
        #expect(plan.process.environment["WINE_PRESENTED_FULLSCREEN"] == nil)
    }

    @Test func frameRate() async throws {
        let bottle = try await store.create(name: "A", sandbox: .off)
        let program = try test.program()
        var game = Game(name: "G", program: program)
        func hud(_ settings: BottleSettings? = nil) throws -> (variable: String?, problem: String?) {
            var request = LaunchRequest(game)
            request.program = program
            let plan = try runner.plan(request, in: bottle.id)
            let advice = MethodAdvice(program: plan.program, engine: plan.engine)
            return (plan.process.environment["MTL_HUD_ENABLED"], advice.frameRateProblem(game, in: settings ?? bottle.settings))
        }
        #expect(try hud() == (nil, nil))
        game.showsFrameRate = true
        #expect(try hud() == ("1", nil))
        game.graphicsMethod = .method(.dxmt)
        #expect(try hud() == ("1", nil))
        // Metal can't count what OpenGL draws.
        game.graphicsMethod = .method(.wine)
        #expect(try hud().variable == nil && hud().problem?.contains("DXMT") == true)
        // What someone set themselves wins.
        game.graphicsMethod = .automatic
        let settings = try await store.updateSettings(bottle.id) { $0.environment = ["MTL_HUD_ENABLED": "0"] }.settings
        #expect(try hud(settings).variable == "0" && hud(settings).problem?.contains("MTL_HUD_ENABLED=0") == true)
    }

    @Test func frameRateLimit() async throws {
        let bottle = try await store.create(name: "A", sandbox: .off)
        let program = try test.program()
        var game = Game(name: "G", program: program)
        func limit(_ settings: BottleSettings? = nil) throws -> (variable: String?, problem: String?) {
            var request = LaunchRequest(game)
            request.program = program
            let plan = try runner.plan(request, in: bottle.id)
            let advice = MethodAdvice(program: plan.program, engine: plan.engine)
            return (plan.process.environment["DXMT_CONFIG"], advice.frameRateLimitProblem(game, in: settings ?? bottle.settings))
        }
        #expect(try limit() == (nil, nil))
        game.frameRateLimit = 60
        #expect(try limit() == ("d3d11.preferredMaxFrameRate=60;", nil))
        // Only DXMT reads it.
        game.graphicsMethod = .method(.wine)
        #expect(try limit().variable == nil && limit().problem?.contains("DXMT") == true)
        game.graphicsMethod = .automatic
        // What someone wrote for DXMT stays, and a later line of it counts.
        var settings = try await store.updateSettings(bottle.id) { $0.environment = ["DXMT_CONFIG": "dxgi.customVendorId=10de;"] }.settings
        #expect(try limit(settings) == ("d3d11.preferredMaxFrameRate=60;dxgi.customVendorId=10de;", nil))
        settings = try await store.updateSettings(bottle.id) { $0.environment = ["DXMT_CONFIG": "d3d11.preferredMaxFrameRate=40;"] }.settings
        #expect(try limit(settings).variable == "d3d11.preferredMaxFrameRate=60;d3d11.preferredMaxFrameRate=40;")
        #expect(try limit(settings).problem?.contains("DXMT_CONFIG") == true)
    }

    @Test func settingsWinOverTheMethod() async throws {
        let bottle = try await store.create(name: "A", sandbox: .off)
        _ = try await store.updateSettings(bottle.id) {
            $0.dllOverrides = ["DXGI": .nativeThenBuiltin]
            $0.environment = ["WINE_D3D_CONFIG": "renderer=vulkan", "MY_FLAG": "1"]
        }
        let environment = try runner.plan(LaunchRequest(program: test.program()), in: bottle.id).process.environment
        #expect(environment["WINEDLLOVERRIDES"]!.contains("dxgi=n,b;"))
        #expect(environment["WINE_D3D_CONFIG"] == "renderer=vulkan")
        #expect(environment["MY_FLAG"] == "1")
    }

    @Test func methodChoice() async throws {
        let bottle = try await store.create(name: "A", method: .method(.wine), sandbox: .off)
        let program = try test.program()
        func plan(_ method: MethodChoice?, force: Bool = false) throws -> LaunchPlan {
            try runner.plan(LaunchRequest(program: program, method: method, forceMethod: force), in: bottle.id)
        }
        #expect(throws: CoreError.self) { try plan(nil) }
        #expect(try plan(.automatic).method.id == .dxmt)
        #expect(try plan(.method(.wine), force: true).method.id == .wine)
        // Force is for doubtful detection, not for things that can't work.
        #expect(throws: CoreError.self) { try plan(.method(.dxvk), force: true) }
        #expect(throws: CoreError.self) { try plan(.method(.d3dmetal), force: true) }
    }

    @Test func windowsPaths() async throws {
        let bottle = try await store.create(name: "A", sandbox: .off)
        let game = bottle.paths.driveC.appending(path: "Games/x.exe")
        try FileManager.default.createDirectory(at: game.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PEBuilder().build().write(to: game)
        let plan = try runner.plan(LaunchRequest(program: #"C:\Games\x.exe"#), in: bottle.id)
        #expect(plan.program.url.path == game.path)
        #expect(throws: CoreError.self) { try runner.plan(LaunchRequest(program: #"C:\Games\y.exe"#), in: bottle.id) }
    }

    @Test func sandboxPlan() async throws {
        let bottle = try await store.create(name: "A", sandbox: .off)
        _ = try await store.updateSettings(bottle.id) { $0.environment = ["MY_FLAG": "1", "DXMT_CONFIG": "x", "ROSETTA_ADVERTISE_AVX": "1"] }
        let program = try test.program()
        let plan = try runner.plan(LaunchRequest(program: program, arguments: ["--read", "/"], isSandboxed: true), in: bottle.id)
        #expect(plan.process.executable == runner.sandboxTool)
        #expect(plan.process.arguments == [
            "--engine", test.directory.path("engines/engine-1").path, "--run-dir", bottle.paths.data.path,
            "--read", test.directory.path("games").path, "--", program, "--read", "/",
        ])
        #expect(plan.notes.contains { $0.contains("MY_FLAG") && !$0.contains("DXMT_CONFIG") && !$0.contains("ROSETTA") })
    }

    @Test func sandboxRefusesPersonalFolders() async throws {
        let bottle = try await store.create(name: "A", sandbox: .off)
        let runner = ProgramRunner(store: store, sandboxTool: runner.sandboxTool, personalHome: test.directory.path("me"))
        for path in ["me/x.exe", "x.exe", "me/Downloads/x.exe", "me/Documents/x.exe"] {
            let program = try test.program(path)
            #expect(throws: CoreError.sandboxFolderTooBroad(path: URL(filePath: program).deletingLastPathComponent().path)) {
                try runner.plan(LaunchRequest(program: program, isSandboxed: true), in: bottle.id)
            }
        }
        _ = try runner.plan(LaunchRequest(program: test.program("me/Downloads/setup/x.exe"), isSandboxed: true), in: bottle.id)
    }

    @Test func linksOutOfTheBottleAreRefused() async throws {
        let bottle = try await store.create(name: "A", sandbox: .off)
        _ = try test.program("private/x.exe")
        try FileManager.default.createSymbolicLink(at: bottle.paths.driveC.appending(path: "game"), withDestinationURL: test.directory.path("private"))
        #expect(throws: CoreError.self) { try runner.plan(LaunchRequest(program: #"C:\game\x.exe"#, isSandboxed: true), in: bottle.id) }

        // A program may also replace the prefix itself.
        try FileManager.default.moveItem(at: bottle.paths.prefix, to: test.directory.path("elsewhere"))
        try FileManager.default.createSymbolicLink(at: bottle.paths.prefix, withDestinationURL: test.directory.path("elsewhere"))
        #expect(throws: CoreError.self) { try runner.plan(LaunchRequest(program: test.program()), in: bottle.id) }
    }

    @Test func missingSandboxToolStartsNothing() async throws {
        let bottle = try await store.create(name: "A", sandbox: .off)
        let runner = ProgramRunner(store: store, sandboxTool: nil)
        let request = LaunchRequest(program: try test.program(), isSandboxed: true)
        await #expect(throws: CoreError.sandboxToolMissing) { try await runner.launch(request, in: bottle.id) }
        #expect(test.wine.state.withLock { $0.programs.isEmpty })
    }

    // MARK: Running

    @Test func launchAndEnd() async throws {
        let bottle = try await store.create(name: "A", sandbox: .off)
        let running = try await runner.launch(LaunchRequest(program: test.program()), in: bottle.id)
        #expect(await running.state == .running)
        guard case .running(let session?) = store.activity(bottle.id) else { Issue.record("not running"); return }
        #expect(session.program == "game.exe" && !session.isSandboxed)

        let monitor = await ActivityMonitor(store: store)
        await monitor.refresh()
        #expect(await monitor.activity(bottle.id).isRunning)

        test.wine.state.withLock { $0.programs[0] }.end(.exited(3))
        #expect(await running.waitUntilEnded() == .exited(3))
        for _ in 0..<3000 where await running.state == .running { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await running.state == .ended(.exited(3)))

        let log = try #require(runner.logs(bottle.id).first)
        #expect(log.url == running.log.url)
        #expect(try String(contentsOf: log.url, encoding: .utf8).contains("# Graphics: DXMT. Recommended."))
    }

    @Test func stop() async throws {
        let bottle = try await store.create(name: "A", sandbox: .off)
        #expect(try await runner.stop(bottle.id) == false)
        _ = try await runner.launch(LaunchRequest(program: test.program()), in: bottle.id)
        #expect(try await runner.stop(bottle.id))
        #expect(store.activity(bottle.id) == .stopped)
    }

    @Test(arguments: [true, false])
    func sandboxedAndNormalProgramsAreNotMixed(sandboxedFirst: Bool) async throws {
        let bottle = try await store.create(name: "A", sandbox: .off)
        let program = try test.program()
        _ = try await runner.launch(LaunchRequest(program: program, isSandboxed: sandboxedFirst), in: bottle.id)
        _ = try await runner.launch(LaunchRequest(program: program, isSandboxed: sandboxedFirst), in: bottle.id)
        // Editing the file is the only way to ask for a normal run while a sandboxed one is going.
        func editSandbox(_ value: Bool) throws {
            try Data(#"{"version": 1, "name": "A", "sandbox": \#(value)}"#.utf8).write(to: bottle.paths.settings)
        }
        try editSandbox(false)
        await #expect(throws: CoreError.bottleModeConflict(name: "A", running: sandboxedFirst ? .on : .off)) {
            try await runner.launch(LaunchRequest(program: program, isSandboxed: !sandboxedFirst), in: bottle.id)
        }
        #expect(test.wine.state.withLock { $0.programs.count } == 2)
        _ = try await runner.stop(bottle.id)
        _ = try await runner.launch(LaunchRequest(program: program, isSandboxed: !sandboxedFirst), in: bottle.id)
    }

    @Test func sandboxedBottleStaysSandboxed() async throws {
        let bottle = try await store.create(name: "A", sandbox: .off)
        let program = try test.program()
        func launchNormally(_ id: Bottle.ID) async throws -> Bool {
            let running = try await runner.launch(LaunchRequest(program: program), in: id)
            try await runner.stop(id)
            return running.plan.isSandboxed
        }
        #expect(try await launchNormally(bottle.id) == false)
        #expect(try store.bottle(bottle.id).settings.sandbox == false)

        _ = try await runner.launch(LaunchRequest(program: program, isSandboxed: true), in: bottle.id)
        #expect(try store.bottle(bottle.id).settings.sandbox)
        await #expect(throws: CoreError.bottleRunning(name: "A", action: "change the sandbox of")) {
            try await store.setSandbox(bottle.id, .off)
        }
        try await runner.stop(bottle.id)

        #expect(try await launchNormally(bottle.id))
        // Neither other changes nor a copy lose the setting.
        _ = try await store.updateSettings(bottle.id) { $0.wineDebug = "-all" }
        _ = try await store.rename(bottle.id, to: "B")
        let copy = try await store.duplicate(bottle.id, as: "C")
        #expect(try await launchNormally(bottle.id))
        #expect(try await launchNormally(copy.id))

        #expect(try await store.setSandbox(bottle.id, .off).settings.sandbox == false)
        #expect(try await launchNormally(bottle.id) == false)
        #expect(try store.bottle(copy.id).settings.sandbox)
    }

    @Test func refusedSandboxRunChangesNothing() async throws {
        let bottle = try await store.create(name: "A", sandbox: .off)
        let request = LaunchRequest(program: test.directory.path("missing.exe").path, isSandboxed: true)
        await #expect(throws: CoreError.self) { try await runner.launch(request, in: bottle.id) }
        #expect(try store.bottle(bottle.id) == bottle)
    }

    @Test func oldLogsAreRemoved() async throws {
        let bottle = try await store.create(name: "A", sandbox: .off)
        for _ in 0..<25 { _ = try LogStore(bottle.paths).create(for: "../a b.exe", header: "") }
        let logs = runner.logs(bottle.id)
        #expect(logs.count == 20)
        #expect(logs.allSatisfy { $0.url.lastPathComponent.hasSuffix(" .._a_b.exe.log") })
        #expect(logs.allSatisfy { $0.belongs(to: "../a b.exe") && !$0.belongs(to: "b.exe") })
        #expect(LogFile(url: bottle.paths.logs.appending(path: "0000 setup.log"), created: .now).programName == nil)
    }
}

/// The process code for real, with shell commands in place of Wine.
struct SystemProcessTests {
    let directory = TemporaryDirectory()

    private func launch(_ script: String) throws -> any LaunchedProcess {
        try SystemProcessLauncher().launch(ProcessSpec(
            executable: URL(filePath: "/bin/sh"), arguments: ["-c", script], environment: ["GREETING": "hello"],
            workingDirectory: directory.url, log: directory.path("log")))
    }

    @Test func exitCodesAndSignals() async throws {
        #expect(try await launch("exit 7").waitForExit() == .exited(7))
        let sleeper = try launch("exec sleep 60")
        #expect(ProcessIdentity(pid: sleeper.processIdentifier)?.isAlive == true)
        sleeper.send(signal: SIGKILL)
        #expect(await sleeper.waitForExit() == .killed(signal: SIGKILL))
        #expect(await sleeper.waitForExit() == .killed(signal: SIGKILL))
        #expect(ProcessIdentity(pid: sleeper.processIdentifier) == nil)
    }

    @Test func outputReachesTheFollower() async throws {
        try directory.file("log", Data("header\n".utf8))
        let process = try launch("echo $GREETING; sleep 0.3; pwd >&2; env | wc -l")
        let ended = Task { await process.waitForExit() }
        let done = DoneFlag()
        Task { _ = await ended.value; await done.set() }
        var output = Data()
        for await chunk in LogFile(url: directory.path("log"), created: .now).follow(from: 7, until: { await done.value }) { output += chunk }
        let lines = String(decoding: output, as: UTF8.self).split(separator: "\n")
        #expect(lines.first == "hello")
        #expect(lines.dropFirst().first.map(String.init) == directory.url.path)
        // The log itself also has the times, so the helper was there to write it.
        #expect(try String(contentsOf: directory.path("log"), encoding: .utf8).contains("] hello\n"))
    }

    @Test func lockIsExclusive() async throws {
        let handle = try DirectoryHandle.open(directory.url.path)
        let first = try await handle.lock()
        await #expect(throws: CoreError.bottleBusy) { try await handle.lock(timeout: .milliseconds(100)) }
        first.release()
        _ = try await handle.lock(timeout: .milliseconds(100))
    }

    @Test func noServerInAnUnusedPrefix() {
        #expect(!SystemWineServerLocator().isServerRunning(prefix: directory.url))
    }

    private actor DoneFlag {
        private(set) var value = false
        func set() { value = true }
    }
}
