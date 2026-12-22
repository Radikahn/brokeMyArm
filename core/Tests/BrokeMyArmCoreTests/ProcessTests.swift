import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport

struct ProcessTests {
    let test: TestWorkspace
    var store: BottleStore { test.bottles }
    var runner: ProgramRunner { test.runner }

    init() throws { test = try TestWorkspace() }

    private func parse(_ strings: [String]) -> SystemProcessTable.Arguments? {
        // Wine leaves gaps where it moved the arguments.
        let data = Data([3, 0, 0, 0]) + strings.map { Data($0.utf8) + [0, 0] }.joined()
        return data.withUnsafeBytes { SystemProcessTable.parse($0) }
    }

    @Test func argumentsAndEnvironment() throws {
        let new = try #require(parse(["/e/lib/wine/x86_64-unix/wine", #"C:\a b.exe"#, "-x", "HOME=/h", "WINEPREFIX=/b/prefix", "executable_path=/e"]))
        #expect(new.program == #"C:\a b.exe"# && new.prefix == "/b/prefix")
        // Older versions keep themselves in the list.
        let old = try #require(parse(["/e/lib/wine/../../bin/wine-preloader", "/e/lib/wine/../../bin/wine-preloader", "game", "WINEPREFIX=/fake", "WINEPREFIX=/b/prefix"]))
        #expect(old.program == "game" && old.prefix == "/b/prefix")
        #expect(parse(["/e/bin/wine", "game", "HOME=/h"])?.prefix == nil)
        #expect(parse(["/e/bin/wine"]) == nil && parse([]) == nil)
        #expect(!SystemProcessTable.isWine("/e/bin/wineserver") && SystemProcessTable.isWine("/e/bin/wine64"))
    }

    @Test func aProcessKeepsItsIdentity() throws {
        let identity = try #require(ProcessIdentity(pid: getpid(), afterExec: true))
        #expect(identity.isAlive)
        let process = BottleProcess(pid: identity.pid, started: identity.startDate, program: #"C:\Games\x.exe"#)
        #expect(process.name == "x.exe" && process.id == "\(identity.pid)-\(identity.started)")
        #expect(BottleProcess(pid: 1, started: .now, program: "x").name == "x")
        // This process isn't Wine, so it's in no bottle.
        #expect(SystemProcessTable().processes(in: [BottlePaths(directory: test.directory.url)]).isEmpty)
    }

    private func run(_ programs: [(Int32, String, Bool)], in id: Bottle.ID) -> [BottleProcess] {
        let list = programs.map { BottleProcess(pid: $0.0, started: Date(timeIntervalSince1970: 1), program: $0.1, isPartOfWindows: $0.2) }
        test.wine.state.withLock { $0.processes[store.paths(id).prefix.path] = list }
        return list
    }

    @Test func quitEndsOneProgram() async throws {
        let bottle = try await store.create(name: "A")
        let list = run([(1_000_000, #"C:\a.exe"#, false), (1_000_001, #"C:\b.exe"#, false)], in: bottle.id)
        try await runner.quit(list[0], in: bottle.id)
        #expect(store.processes(in: bottle.id) == [list[1]])
        #expect(test.wine.state.withLock { $0.signals.map(\.signal) } == [SIGTERM])
        // It's gone, and its ID may be someone else's now.
        try await runner.quit(list[0], in: bottle.id)
        #expect(test.wine.state.withLock { $0.signals.count } == 1)
        let other = try await store.create(name: "B")
        try await runner.quit(list[1], in: other.id)
        #expect(store.processes(in: [bottle.id, other.id]) == [bottle.id: [list[1]]])
    }

    @Test func quitUsesForceAfterAWhile() async throws {
        let bottle = try await store.create(name: "A")
        let list = run([(1_000_000, #"C:\a.exe"#, false)], in: bottle.id)
        test.wine.state.withLock { $0.stubborn = [1_000_000] }
        try await runner.quit(list[0], in: bottle.id)
        #expect(test.wine.state.withLock { $0.signals.map(\.signal) } == [SIGTERM, SIGKILL])
    }

    @Test func aGameThatALauncherStartedIsTheOneThatRuns() async throws {
        let bottle = try await store.create(name: "A")
        let paths = bottle.paths
        try FileManager.default.createDirectory(at: paths.driveC.appending(path: "Games"), withIntermediateDirectories: false)
        for name in ["launcher.exe", "game.exe", "helper.exe"] {
            try PEBuilder(imports: ["d3d11.dll"]).build().write(to: paths.driveC.appending(path: "Games/" + name))
        }
        let launcher = Game(name: "Launcher", program: #"C:\Games\launcher.exe"#, folder: #"C:\Games"#)
        let game = Game(name: "Game", program: #"C:\Games\game.exe"#, folder: #"C:\Games"#)
        _ = try await store.updateSettings(bottle.id) { $0.games = [launcher, game] }
        // The stand-in has no process, which looks like a launcher that has ended.
        _ = try await runner.launch(LaunchRequest(launcher), in: bottle.id)
        func running() throws -> [Bool] {
            let found = try store.runningGames(in: store.bottle(bottle.id), activity: store.activity(bottle.id))
            return [launcher, game].map { found.contains($0.id) }
        }
        #expect(try running() == [true, false])
        _ = run([(1_000_000, #"C:\windows\system32\services.exe"#, true)], in: bottle.id)
        #expect(try running() == [true, false])
        _ = run([(1_000_001, #"C:\Games\GAME.exe"#, false)], in: bottle.id)
        #expect(try running() == [false, true])
        // Something the library doesn't know, so it may belong to the launcher.
        _ = run([(1_000_002, #"C:\Games\helper.exe"#, false)], in: bottle.id)
        #expect(try running() == [true, false])
        _ = run([(1_000_003, #"C:\Games\launcher.exe"#, false), (1_000_001, #"C:\Games\game.exe"#, false)], in: bottle.id)
        #expect(try running() == [true, true])
    }
}
