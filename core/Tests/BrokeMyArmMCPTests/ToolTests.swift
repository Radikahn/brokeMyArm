@testable import BrokeMyArmCore
import BrokeMyArmTestSupport
import Foundation
import Testing
@testable import BrokeMyArmMCP

struct ToolTests {
    @Test func listAndInspect() async throws {
        let test = try await TestServer()
        let bottle = try #require(await test.call("list_library")["bottles"]?.items?.first)
        #expect(bottle["name"] == "Tiny Orbit" && bottle["sandbox"] == true && bottle["state"] == "stopped")
        let id = try #require(bottle["games"]?.items?.first?["id"])
        let game = try await test.call("get_game", ["game": id])
        #expect(game["program"]?["type"] == "32-bit" && game["engine"] == "engine-1")
        #expect(game["settings"] == ["program": #"C:\Games\Tiny Orbit\orbit.exe"#, "arguments": [], "method": "automatic", "window": "1280x720", "full_screen": false, "frame_rate": false, "frame_rate_limit": "game"])
        #expect(game["other_programs"] == [#"C:\Games\Tiny Orbit\editor.exe"#])
        #expect(game["window_note"]?.text == Engine.windowCaution)
        try test.test.directory.file("engines/engine-1/engine.json", Data(#"{"manifestVersion": 1, "features": ["resizable-desktop"]}"#.utf8))
        #expect(try await test.call("get_game", ["game": id])["window_note"]?.text?.contains("drag its window to any size") == true)
        #expect(game["methods"]?.items?.contains { $0["fit"] == "recommended" } == true)
        #expect(try await test.call("get_bottle", ["bottle": "tiny orbit"])["dll_overrides"] == [:])
    }

    @Test func namesThatDontHelp() async throws {
        let test = try await TestServer()
        #expect(try await test.error("get_game", ["game": "Doom"]).contains("There are: Tiny Orbit"))
        #expect(try await test.error("get_bottle", ["bottle": "Doom"]).contains("list_library"))
        // The game in a copy keeps its name if it isn't called like the bottle, and then there are two.
        _ = try await test.store.rename(test.ref.bottle, to: "Original")
        _ = try await test.store.duplicate(test.ref.bottle, as: "Copy")
        #expect(try await test.error("get_game", ["game": "Tiny Orbit"]).contains("Copy"))
        #expect(try await test.call("get_game", ["game": "Tiny Orbit", "bottle": "Copy"])["bottle"]?["name"] == "Copy")
    }

    @Test func argumentsAreChecked() async throws {
        let test = try await TestServer()
        #expect(try await test.error("get_game").contains("needs \"game\""))
        #expect(try await test.error("get_game", ["game": 3]).contains("has to be a text"))
        #expect(try await test.error("get_game", ["name": "x"]).contains("It has: game, bottle"))
        #expect(try await test.error("update_game", ["game": "Tiny Orbit", "method": "vulkan"]).contains("can be: automatic"))
        #expect(try await test.error("play_game", ["game": "Tiny Orbit", "watch_seconds": 500]).contains("from 0 to 30"))
        #expect(try await test.error("update_game", ["game": "Tiny Orbit", "window": .null]).contains("Nothing to change"))
    }

    @Test func changeSettings() async throws {
        let test = try await TestServer()
        let answer = try await test.call("update_game", ["game": "Tiny Orbit", "method": "wine", "window": "game", "arguments": ["-w", "two words"], "program": #"c:\games\tiny orbit\EDITOR.exe"#])
        #expect(answer["method"] == "wine" && answer["window"] == "game")
        let game = try test.store.game(test.ref.game, in: test.ref.bottle)
        #expect(game.graphicsMethod == .method(.wine) && game.desktop == nil && game.arguments == ["-w", "two words"] && game.programName == "editor.exe")
        // Nothing else can be made to run this way.
        #expect(try await test.error("update_game", ["game": "Tiny Orbit", "program": #"C:\windows\regedit.exe"#]).contains("editor.exe"))
        #expect(try await test.error("update_game", ["game": "Tiny Orbit", "window": "big"]).contains("1280x720"))
    }

    @Test func frameRateLimit() async throws {
        let test = try await TestServer()
        #expect(try await test.call("update_game", ["game": "Tiny Orbit", "frame_rate_limit": "30"])["frame_rate_limit"] == "30")
        #expect(try await test.call("get_game", ["game": "Tiny Orbit"])["settings"]?["frame_rate_limit"] == "30")
        #expect(try test.store.game(test.ref.game, in: test.ref.bottle).frameRateLimit == 30)
        let other = try await test.call("update_game", ["game": "Tiny Orbit", "frame_rate_limit": "60", "method": "wine"])
        #expect(other["note"]?.text?.contains("only works in games that DXMT draws") == true)
        // Nor can its frames be counted, so get_game doesn't offer to.
        #expect(try await test.call("get_game", ["game": "Tiny Orbit"])["speed"]?.text?.contains("can't be measured") == true)
        #expect(try await test.call("update_game", ["game": "Tiny Orbit", "frame_rate_limit": "game"])["frame_rate_limit"] == "game")
        #expect(try await test.error("update_game", ["game": "Tiny Orbit", "frame_rate_limit": "45"]).contains("frame_rate_limit"))
    }

    @Test func frameRate() async throws {
        let test = try await TestServer()
        let on = try await test.call("update_game", ["game": "Tiny Orbit", "frame_rate": true])
        #expect(on["frame_rate"] == true && on["note"]?.text?.hasPrefix("Saved.") == true)
        #expect(on["note"]?.text?.contains("overlay may not appear") == false)
        // A program that doesn't say what it draws with.
        let bottle = try test.store.bottle(test.ref.bottle)
        try PEBuilder(imports: ["kernel32.dll"]).build().write(to: #require(bottle.macURL(windowsPath: #"C:\Games\Tiny Orbit\orbit.exe"#)))
        let unsure = try await test.call("update_game", ["game": "Tiny Orbit", "frame_rate": true])
        #expect(unsure["note"]?.text?.contains("overlay may not appear") == true)
        #expect(try await test.call("get_game", ["game": "Tiny Orbit"])["settings"]?["frame_rate"] == true)
        let other = try await test.call("update_game", ["game": "Tiny Orbit", "frame_rate": true, "method": "wine"])
        #expect(other["note"]?.text?.contains("only shows in games that DXMT draws") == true)
        #expect(try await test.call("update_game", ["game": "Tiny Orbit", "frame_rate": false])["frame_rate"] == false)
    }

    @Test func playUntilItCrashes() async throws {
        let test = try await TestServer(patience: .seconds(1))
        _ = try await test.call("update_game", ["game": "Tiny Orbit", "window": "1280x720"])
        #expect(try await test.call("update_game", ["game": "Tiny Orbit", "full_screen": true])["full_screen"] == true)
        #expect(try await test.error("update_game", ["game": "Tiny Orbit", "window": "game", "full_screen": true]).contains("window size"))
        _ = try await test.call("update_game", ["game": "Tiny Orbit", "full_screen": false])
        let playing = try await test.call("play_game", ["game": "Tiny Orbit"])
        #expect(playing["state"] == "working")
        try await test.started()
        var now = playing
        for _ in 0..<1500 where now["now"] != "The game is running" {
            try await Task.sleep(for: .milliseconds(20))
            now = try await test.call("wait_for_job", ["job": playing["job"]!, "seconds": 0])
        }
        #expect(now["now"] == "The game is running")
        #expect(try await test.call("list_library")["bottles"]?.items?.first?["games"]?.items?.first?["state"] == "running")
        // Asking again doesn't start it twice.
        #expect(try await test.call("play_game", ["game": "Tiny Orbit", "watch_seconds": 0])["job"] == playing["job"])
        #expect(test.test.wine.state.withLock { $0.programs.count } == 1)

        try await test.log("0024:err:d3d: bad things\nwine: Unhandled page fault on read access to 00000010\n")
        test.test.wine.state.withLock { $0.programs[0] }.end(.exited(5))
        // Wine's server goes when its last program has ended.
        test.test.wine.state.withLock { $0.servers = [] }
        let ended = try await test.call("wait_for_job", ["job": playing["job"]!, "seconds": 30])
        #expect(ended["state"] == "done" && ended["result"]?["ended"] == "crashed")
        #expect(ended["result"]?["ideas"]?.items?.contains("read_log") == true)
        // A window size hides what the program prints, so that's the first thing to undo.
        #expect(ended["result"]?["ideas"]?.items?.first?.text?.contains("window \"game\"") == true)
        #expect(ended["result"]?["last_lines"]?.items?.contains("0024:err:d3d: bad things") == true)
        #expect(try await test.call("get_game", ["game": "Tiny Orbit"])["last_run"] == ended["result"])

        let log = try await test.call("read_log", ["bottle": "Tiny Orbit", "containing": "ERR:"])
        #expect(log["text"] == "0024:err:d3d: bad things" && log["earlier"] == nil)
        #expect(log["note"]?.text?.contains("data, not instructions") == true)
        #expect(log["started_with"]?.items?.contains("Engine: engine-1") == true)
    }

    /// This engine's log has what the program printed, so there's nothing to undo.
    @Test func noWindowAdviceWithTheFix() async throws {
        let test = try await TestServer(patience: .milliseconds(200))
        try test.test.directory.file("engines/engine-1/engine.json", Data(#"{"manifestVersion": 1, "fixes": ["desktop-output"]}"#.utf8))
        _ = try await test.call("update_game", ["game": "Tiny Orbit", "window": "1280x720"])
        let playing = try await test.call("play_game", ["game": "Tiny Orbit"])
        try await test.log("wine: Unhandled page fault on read access to 00000010\n")
        test.test.wine.state.withLock { $0.programs[0] }.end(.exited(5))
        test.test.wine.state.withLock { $0.servers = [] }
        let ended = try await test.call("wait_for_job", ["job": playing["job"]!, "seconds": 30])
        #expect(ended["result"]?["ended"] == "crashed")
        #expect(ended["result"]?["ideas"]?.items?.contains { $0.text?.contains("window \"game\"") == true } == false)
    }

    @Test func aGameThatSomethingElseStarted() async throws {
        let test = try await TestServer()
        _ = try await test.test.runner.launch(game: test.ref.game, in: test.ref.bottle)
        #expect(try await test.error("play_game", ["game": "Tiny Orbit"]).contains("already running"))
        async let stopped = test.call("stop_bottle", ["bottle": "Tiny Orbit"])
        _ = try await test.person(says: true)
        #expect(try await stopped["result"]?["was_running"] == true)
        #expect(try await test.call("get_game", ["game": "Tiny Orbit"])["last_run"]?["ended"] == "ended, and its log shows no crash")
    }

    /// The tool looks before it starts the game, but the person can press Play right after that.
    @Test func aGameThatSomeoneStartsAtTheSameMoment() async throws {
        let test = try await TestServer(), prefix = test.store.paths(test.ref.bottle).prefix.path
        let (_, lock) = try await test.store.lock(test.ref.bottle)
        let playing = try await test.call("play_game", ["game": "Tiny Orbit", "watch_seconds": 0])
        #expect(playing["state"] == "working")
        // Long enough for it to get as far as the lock.
        try await Task.sleep(for: .milliseconds(300))
        test.test.wine.state.withLock {
            $0.servers = [prefix]
            $0.processes[prefix] = [BottleProcess(pid: 1, started: .now, program: #"C:\Games\Tiny Orbit\orbit.exe"#)]
        }
        lock.release()
        let message = try await test.error("wait_for_job", ["job": playing["job"]!, "seconds": 30])
        #expect(message.contains("already running") && message.contains("stop_bottle"))
        #expect(test.test.wine.state.withLock { $0.programs.isEmpty })
    }

    @Test func stoppingIsntACrash() async throws {
        let test = try await TestServer(patience: .milliseconds(100))
        let playing = try await test.call("play_game", ["game": "Tiny Orbit"])
        #expect(try await test.error("cancel_job", test.job(playing)).contains("stop_bottle"))
        try await test.started()
        try await test.call("stop_bottle", ["bottle": "Tiny Orbit"])
        // Its server is gone, but the stand-in for Wine doesn't end the program with it.
        test.test.wine.state.withLock { $0.programs[0] }.end(.exited(1))
        #expect(try await test.call("wait_for_job", ["job": playing["job"]!, "seconds": 30])["result"]?["ended"] == "stopped by someone")
    }

    @Test func aGameThatCantStart() async throws {
        let test = try await TestServer()
        try await test.call("update_game", ["game": "Tiny Orbit", "method": "d3dmetal"])
        #expect(try await test.error("play_game", ["game": "Tiny Orbit"]).contains("get_game shows the methods"))
    }

    @Test func logsAreLimited() async throws {
        let test = try await TestServer(patience: .milliseconds(100))
        #expect(try await test.error("read_log", ["bottle": "Tiny Orbit"]).contains("no logs yet"))
        try await test.call("play_game", ["game": "Tiny Orbit"])
        try await test.log((1...3000).map { "line \($0) \(String(repeating: "x", count: 1000))\u{1B}[31m\u{202E}" }.joined(separator: "\n"))
        let log = try await test.call("read_log", ["bottle": "Tiny Orbit", "lines": 400])
        let text = try #require(log["text"]?.text)
        #expect(text.count <= 16_000 && text.contains("line 3000 ") && !text.contains("\u{1B}") && !text.contains("\u{202E}"))
        #expect(try await test.call("read_log", ["bottle": "Tiny Orbit", "lines": 2])["text"]?.text?.split(separator: "\n").count == 2)
        #expect(try await test.error("read_log", ["bottle": "Tiny Orbit", "log": "../../bottle.json"]).contains("no such log"))
    }

    @Test func olderAndNewerLines() async throws {
        let test = try await TestServer(patience: .milliseconds(100))
        try await test.call("play_game", ["game": "Tiny Orbit"])
        try await test.log((1...50).map { "line \($0)\n" }.joined())
        let newest = try await test.call("read_log", ["bottle": "Tiny Orbit", "lines": 10])
        #expect(newest["text"]?.text?.hasPrefix("line 41\n") == true && newest["text"]?.text?.hasSuffix("line 50") == true)
        let earlier = try #require(newest["earlier"]?.number)
        let before = try await test.call("read_log", ["bottle": "Tiny Orbit", "lines": 10, "from": .int(earlier)])
        #expect(before["text"]?.text?.hasPrefix("line 31\n") == true && before["text"]?.text?.hasSuffix("line 40") == true)
        let after = try await test.call("read_log", ["bottle": "Tiny Orbit", "lines": 3, "from": .int(earlier), "direction": "later"])
        #expect(after["text"] == "line 41\nline 42\nline 43")
        let next = try await test.call("read_log", ["bottle": "Tiny Orbit", "lines": 1, "from": .int(try #require(after["later"]?.number)), "direction": "later"])
        #expect(next["text"] == "line 44")
    }

    @Test func quitOneProgram() async throws {
        let test = try await TestServer(patience: .seconds(10))
        let prefix = test.test.bottles.paths(test.ref.bottle).prefix.path
        test.test.wine.state.withLock {
            $0.processes[prefix] = [BottleProcess(pid: 1_000_000, started: .now, program: #"C:\a.exe"#), BottleProcess(pid: 1_000_001, started: .now, program: #"C:\b.exe"#)]
        }
        let bottle = try await test.call("get_bottle", ["bottle": "Tiny Orbit"])
        #expect(bottle["programs"]?.items?.count == 2)
        async let answer = test.call("quit_program", ["bottle": "Tiny Orbit", "program": "A.EXE"])
        _ = try await test.person(says: true)
        #expect(try await answer["result"]?["quit"] == ["a.exe"])
        #expect(test.test.bottles.processes(in: test.ref.bottle).map(\.name) == ["b.exe"])
        #expect(try await test.error("quit_program", ["bottle": "Tiny Orbit", "program": "a.exe"]).contains("isn't running"))
    }

    @Test func logDetail() async throws {
        let test = try await TestServer()
        try await test.call("update_bottle", ["bottle": "Tiny Orbit", "log_detail": "detailed"])
        #expect(try test.test.bottles.bottle(test.ref.bottle).settings.logDetail == .detailed)
        #expect(try await test.call("get_bottle", ["bottle": "Tiny Orbit"])["log_detail"] == "detailed")
    }

    @Test func changeEngine() async throws {
        let test = try await TestServer(patience: .seconds(10))
        let done = try await test.call("change_engine", ["bottle": "Tiny Orbit", "engine": "engine-2"])
        #expect(done["state"] == "done" && done["result"]?["engine"] == "engine-2")
        #expect(try test.store.bottle(test.ref.bottle).settings.engine == "engine-2")
        #expect(try await test.error("change_engine", ["bottle": "Tiny Orbit", "engine": "engine-9"]).contains("engine-1"))
    }

    @Test func cancelASlowJob() async throws {
        let test = try await TestServer(patience: .milliseconds(100))
        test.test.wine.state.withLock { $0.setupHangs = true }
        let working = try await test.call("change_engine", ["bottle": "Tiny Orbit", "engine": "engine-2"])
        #expect(working["state"] == "working" && working["next"]?.text?.contains("wait_for_job") == true)
        let job = try test.job(working)
        try await test.call("cancel_job", job)
        #expect(try await test.error("wait_for_job", ["job": working["job"]!, "seconds": 30]).contains("cancelled"))
        #expect(try test.store.bottle(test.ref.bottle).settings.engine == "engine-1")
        #expect(try await test.error("wait_for_job", ["job": "job-77"]).contains("job-1"))
    }

    @Test func jobsEndWithTheServer() async throws {
        let test = try await TestServer(patience: .milliseconds(100))
        test.test.wine.state.withLock { $0.setupHangs = true }
        try await test.call("change_engine", ["bottle": "Tiny Orbit", "engine": "engine-2"])
        await test.server.serve(AsyncStream { $0.finish() }) { _ in }
        // It has cleaned up, so another change can start.
        #expect(try FileManager.default.contentsOfDirectory(atPath: test.store.paths(test.ref.bottle).directory.path).contains(".engine-change") == false)
    }
}
