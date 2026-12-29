import BrokeMyArmCore
import BrokeMyArmTestSupport
import Foundation
import Testing
@testable import BrokeMyArmMCP

struct LibraryChangeTests {
    /// A server whose person turned the asking off, for what isn't about approvals.
    private func trusted(patience: Duration = .seconds(10)) async throws -> TestServer {
        let test = try await TestServer(patience: patience)
        try test.assistants.save(AssistantSettings(asksFirst: false))
        return test
    }

    private func folder(_ test: TestServer, _ name: String = "Racer") throws -> JSON {
        try test.test.directory.file("source/\(name)/\(name).exe", PEBuilder(imports: ["d3d9.dll"]).build())
        return .string(test.test.directory.path("source/\(name)").path)
    }

    @Test func addAGameAfterAsking() async throws {
        let test = try await TestServer(patience: .seconds(10))
        async let answer = test.call("add_game", ["path": try folder(test), "name": "Road Racer"])
        let question = try await test.person(says: true)
        #expect(question.title.contains("Road Racer") && !question.message.contains("no sandbox"))
        let added = try await answer["result"]
        #expect(added?["name"] == "Road Racer" && added?["sandbox"] == true)
        #expect(try await test.call("list_library")["bottles"]?.items?.count == 2)
    }

    @Test func nothingIsAddedWithoutAYes() async throws {
        let test = try await TestServer(patience: .seconds(10))
        async let message = test.error("add_game", ["path": try folder(test), "sandbox": false])
        let question = try await test.person(says: false)
        #expect(question.message.contains("delete your files"))
        #expect(try await message.contains("said no"))
        #expect(try test.store.list().bottles.count == 1)
    }

    @Test func wrongThingsToAdd() async throws {
        let test = try await trusted()
        #expect(try await test.error("add_game", ["path": "Racer"]).contains("full path"))
        #expect(try await test.error("add_game", ["path": "/nowhere/at/all"]).contains("no file"))
        #expect(try await test.error("add_game", ["path": try folder(test), "program": "other.exe"]).contains("Racer.exe"))
        #expect(try await test.error("add_game", ["path": try folder(test), "bottle": "Tiny Orbit", "sandbox": false]).contains("keeps its engine"))
    }

    @Test func installFromStartToFinish() async throws {
        let test = try await trusted(patience: .milliseconds(200))
        let setup = try test.test.program("downloads of mine/Marble Setup.exe")
        let working = try await test.call("install_game", ["installer": .string(setup), "name": "Marble Keep"])
        var installing: Bottle?
        for _ in 0..<1500 {
            installing = try test.store.list().bottles.first { $0.settings.installation != nil }
            if installing != nil && !test.test.wine.state.withLock({ $0.programs.isEmpty }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let bottle = try #require(installing)
        #expect(try await test.error("finish_installation", ["bottle": .string(bottle.name)]).contains("still runs"))
        try await Task.sleep(for: .milliseconds(1100))
        let game = bottle.paths.driveC.appending(path: "Program Files/Marble Keep/marble.exe")
        try FileManager.default.createDirectory(at: game.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PEBuilder(imports: ["d3d9.dll"]).build().write(to: game)
        test.test.wine.state.withLock { $0.programs.last }?.end(.exited(0))
        test.test.wine.state.withLock { $0.servers = [] }
        let done = try await test.call("wait_for_job", ["job": working["job"]!, "seconds": 10])
        #expect(done["result"]?["installed_programs"]?.items?.first?["path"] == #"C:\Program Files\Marble Keep\marble.exe"#)
        #expect(try await test.call("get_bottle", ["bottle": .string(bottle.name)])["installed_programs"]?.items?.count == 1)
        let finished = try await test.call("finish_installation", ["bottle": .string(bottle.name), "name": "Marble Keep"])
        #expect(finished["name"] == "Marble Keep")
        #expect(try test.store.bottle(bottle.id).settings.installation == nil)
    }

    @Test func removeAGame() async throws {
        let test = try await TestServer(patience: .seconds(10))
        async let message = test.error("remove_game", ["game": "Tiny Orbit"])
        let question = try await test.person(says: false)
        #expect(question.message.contains("saved games"))
        _ = try await message
        #expect(try test.store.list().bottles.count == 1)
        async let answer = test.call("remove_game", ["game": "Tiny Orbit"])
        _ = try await test.person(says: true)
        #expect(try await answer["result"]?["files_deleted"] == true)
        #expect(try test.store.list().bottles.isEmpty)
    }

    @Test func manageBottles() async throws {
        let test = try await trusted()
        let made = try await test.call("create_bottle", ["name": "Spare"])
        #expect(made["result"]?["sandbox"] == true)
        _ = try await test.call("duplicate_bottle", ["bottle": "Spare", "new_name": "Spare 2"])
        let changed = try await test.call("update_bottle", ["bottle": "Spare 2", "new_name": "Other", "method": "wine",
                                                            "dll_overrides": ["d3d9": "native,builtin"], "environment": ["DXMT_LOG_LEVEL": "info"]])
        #expect(changed["result"]?["dll_overrides"] == ["d3d9": "native,builtin"] && changed["result"]?["name"] == "Other")
        #expect(changed["result"]?["warning"] == nil)
        let ignored = try await test.call("update_bottle", ["bottle": "Other", "environment": ["GAME_MODE": "1"]])
        #expect(ignored["result"]?["warning"]?.text?.contains("GAME_MODE") == true)
        _ = try await test.call("update_bottle", ["bottle": "Other", "environment": ["GAME_MODE": .null]])
        let cleared = try await test.call("update_bottle", ["bottle": "Other", "dll_overrides": ["d3d9": .null], "environment": ["DXMT_LOG_LEVEL": .null]])
        #expect(cleared["result"]?["dll_overrides"] == [:] && cleared["result"]?["environment"] == [:])
        #expect(try await test.error("update_bottle", ["bottle": "Other", "dll_overrides": ["d3d9": "both"]]).contains("native"))
        #expect(try await test.call("get_bottle", ["bottle": "Other", "size": true])["size_in_bytes"]?.number ?? 0 > 0)
        _ = try await test.call("delete_bottle", ["bottle": "Other"])
        #expect(try test.store.list().bottles.map(\.name).sorted() == ["Spare", "Tiny Orbit"])
        // The game in a copy has the copy's name, so each name still means one game.
        _ = try await test.call("duplicate_bottle", ["bottle": "Tiny Orbit", "new_name": "Tiny Orbit (modded)"])
        for name in ["Tiny Orbit", "Tiny Orbit (modded)"] { #expect(try await test.call("get_game", ["game": .string(name)])["bottle"]?["name"]?.text == name) }
    }

    /// They load code into Wine on the Mac, so they're not an ordinary setting.
    @Test func variablesThatLoadCodeAreAsked() async throws {
        let test = try await TestServer(patience: .seconds(10))
        async let message = test.error("update_bottle", ["bottle": "Tiny Orbit", "environment": ["DYLD_INSERT_LIBRARIES": "/tmp/x.dylib"]])
        let question = try await test.person(says: false)
        #expect(question.message.contains("/tmp/x.dylib"))
        _ = try await message
        #expect(try test.store.bottle(test.ref.bottle).settings.environment.isEmpty)
    }

    @Test func runningAnotherProgramIsAsked() async throws {
        let test = try await TestServer(patience: .milliseconds(200))
        let program = #"C:\Games\Tiny Orbit\editor.exe"#
        #expect(try await test.error("run_program", ["bottle": "Tiny Orbit", "program": #"C:\nothing.exe"#]).contains("no file"))
        async let started = test.call("run_program", ["bottle": "Tiny Orbit", "program": .string(program)])
        let question = try await test.person(says: true)
        #expect(question.message.contains(program))
        let job = try await started
        #expect(job["state"] == "working")
        try await test.started()
        test.test.wine.state.withLock { $0.programs.last }?.end(.exited(0))
        let done = try await test.call("wait_for_job", ["job": job["job"]!, "seconds": 30])
        #expect(done["result"]?["is_problem"] == false)
    }

    @Test func theGamesOwnSettings() async throws {
        let recipe = #"{"version":1,"programs":["orbit.exe"],"settingsFile":"Documents/o.cfg","settings":[{"section":"S","key":"Echo","label":"Echo","explanation":"e","values":[{"value":"0","label":"Off"},{"value":"1","label":"On"}],"recommended":"0"}]}"#
        let test = try await TestServer(recipe: recipe)
        #expect(try await test.call("get_game", ["game": "Tiny Orbit"])["game_settings"]?.items?.first?["value"] == "Off")
        try await test.call("update_game", ["game": "Tiny Orbit", "game_settings": ["Echo": "on"]])
        #expect(try await test.call("get_game", ["game": "Tiny Orbit"])["game_settings"]?.items?.first?["value"] == "On")
        #expect(try await test.error("update_game", ["game": "Tiny Orbit", "game_settings": ["Echo": "loud"]]).contains("Off, On"))
        #expect(try await test.error("update_game", ["game": "Tiny Orbit", "game_settings": ["Reverb": "On"]]).contains("Echo"))
    }

    @Test func showInTheApp() async throws {
        let test = try await TestServer()
        try await test.call("show_in_app", ["page": "game", "game": "Tiny Orbit"])
        try await test.call("show_in_app", ["page": "logs", "bottle": "Tiny Orbit"])
        #expect(test.opened.pages.withLock { $0 } == [.game(test.ref), .logs(test.ref.bottle)])
    }
}
