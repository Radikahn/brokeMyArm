import BrokeMyArmCore
import BrokeMyArmTestSupport
import Foundation
import Testing
@testable import BrokeMyArmMCP

struct StorageToolTests {
    private func folder(_ test: TestServer) throws -> String {
        try test.test.directory.file("disk/keep.txt")
        return try BottleStore.realFolderPath(test.test.directory.path("disk"))
    }

    @Test func movingAGameAndBack() async throws {
        let test = try await TestServer(), path = try folder(test)
        async let moved = test.call("move_game", ["game": "Tiny Orbit", "folder": .string(path)])
        let question = try await test.person(says: true)
        #expect(question.message.contains(path) && question.message.contains("/Games/Tiny Orbit") && question.message.contains("is deleted after"))
        #expect(question.message.contains("change and delete everything in this folder"))
        #expect(try await moved["result"]?["folder"] == .string(path + "/Tiny Orbit"))
        #expect(FileManager.default.fileExists(atPath: path + "/Tiny Orbit/orbit.exe"))

        async let back = test.call("move_game", ["game": "Tiny Orbit", "into_bottle": true])
        _ = try await test.person(says: true)
        #expect(try await back["result"]?["moved"] == "Tiny Orbit")
        #expect(try test.store.game(test.ref.game, in: test.ref.bottle).program == #"C:\Games\Tiny Orbit\orbit.exe"#)
        #expect(FileManager.default.fileExists(atPath: path + "/keep.txt"))
    }

    @Test func noMeansNo() async throws {
        let test = try await TestServer(), path = try folder(test)
        async let message = test.error("move_game", ["game": "Tiny Orbit", "folder": .string(path)])
        _ = try await test.person(says: false)
        #expect(try await message.contains("said no"))
        #expect(try test.store.game(test.ref.game, in: test.ref.bottle).program.hasPrefix("C:"))
    }

    @Test func whatCantBeDoneIsNotAsked() async throws {
        let test = try await TestServer()
        #expect(try await test.error("move_game", ["game": "Tiny Orbit"]).contains("Say where"))
        #expect(try await test.error("move_game", ["game": "Tiny Orbit", "into_bottle": true]).contains("in its bottle already"))
        #expect(try await test.error("move_game", ["game": "Tiny Orbit", "folder": "/"]).contains("whole disk"))
        _ = try await test.test.runner.launch(game: test.ref.game, in: test.ref.bottle)
        #expect(try await test.error("move_game", ["game": "Tiny Orbit", "into_bottle": true]).contains("stop_bottle"))
        #expect(test.assistants.pending().isEmpty)
    }

    @Test func aLaunchersGameIsMovedThere() async throws {
        let test = try await TestServer(launcher: TestLauncher.recipe), recipe = try #require(test.test.runner.recipes.launcher("moonbase"))
        let setup = try test.test.directory.file("downloads/MoonbaseSetup.exe", PEBuilder().build())
        let id = try await test.test.runner.install(NewInstallation(name: "Moonbase", installer: setup, isSandboxed: false, launcher: recipe)).bottle
        try TestLauncher.fill(test.store.paths(id))
        #expect(try await test.error("move_game", ["game": "Lunar Drift", "into_bottle": true]).contains("Moonbase moves its games itself"))
    }

    @Test func whatTakesSpace() async throws {
        let test = try await TestServer()
        try Data(repeating: 1, count: 2 << 20).write(to: test.store.paths(test.ref.bottle).driveC.appending(path: "Games/Tiny Orbit/data.pak"))
        let disk = try #require(await test.call("get_storage")["result"]?["disks"]?.items?.first)
        let item = try #require(disk["items"]?.items?.first)
        #expect(item["name"] == "Tiny Orbit" && item["type"] == "Game" && item["to_free"]?.text?.contains("move_game") == true)
        #expect(disk["free"] != nil && disk["small_items_left_out"] != nil)
    }
}
