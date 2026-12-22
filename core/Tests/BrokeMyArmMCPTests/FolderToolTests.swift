import BrokeMyArmCore
import Foundation
import Testing
@testable import BrokeMyArmMCP

struct FolderToolTests {
    private func folders(_ test: TestServer) throws -> [BottleFolder] { try test.store.bottle(test.ref.bottle).settings.folders }

    private func folder(_ test: TestServer, _ name: String) throws -> String {
        try test.test.directory.file("\(name)/keep.txt", Data("x".utf8))
        return try BottleStore.realFolderPath(test.test.directory.path(name))
    }

    @Test func addingAsksThePerson() async throws {
        let test = try await TestServer(), path = try folder(test, "disk")
        async let answer = test.call("add_folder", ["bottle": "Tiny Orbit", "folder": .string(path)])
        let question = try await test.person(says: true)
        #expect(question.message.contains(path) && question.message.contains("delete everything"))
        #expect(try await answer["result"]?["drive"] == "D:\\")
        #expect(try folders(test).map(\.path) == [path])
        let drive = try #require(await test.call("get_bottle", ["bottle": "Tiny Orbit"])["drives"]?.items?.first)
        #expect(drive["drive"] == "D:\\" && drive["free_gb"] != nil && drive["problem"] == nil)
        // Again, there is nothing to ask.
        #expect(try await test.call("add_folder", ["bottle": "Tiny Orbit", "folder": .string(path)])["drive"] == "D:\\")
    }

    @Test func noMeansNo() async throws {
        let test = try await TestServer(), path = try folder(test, "disk")
        async let message = test.error("add_folder", ["bottle": "Tiny Orbit", "folder": .string(path)])
        _ = try await test.person(says: false)
        #expect(try await message.contains("said no"))
        #expect(try folders(test).isEmpty)
    }

    @Test func moveAndRemove() async throws {
        let test = try await TestServer(), old = try folder(test, "disk"), new = try folder(test, "other disk")
        _ = try await test.store.addFolder(URL(filePath: old), to: test.ref.bottle)
        async let answer = test.call("move_folder", ["bottle": "Tiny Orbit", "letter": "d:", "folder": .string(new)])
        _ = try await test.person(says: true)
        #expect(try await answer["result"]?["drive"] == "D:\\")
        #expect(try folders(test).map(\.path) == [new])
        try await test.call("remove_folder", ["bottle": "Tiny Orbit", "letter": "D"])
        #expect(try folders(test).isEmpty)
        #expect(FileManager.default.fileExists(atPath: new + "/keep.txt"))
    }

    @Test func whatCantBeDoneIsNotAsked() async throws {
        let test = try await TestServer()
        #expect(try await test.error("add_folder", ["bottle": "Tiny Orbit", "folder": "/"]).contains("whole disk"))
        #expect(try await test.error("add_folder", ["bottle": "Tiny Orbit", "folder": "Games"]).contains("full path"))
        #expect(try await test.error("remove_folder", ["bottle": "Tiny Orbit", "letter": "E"]).contains("no folders"))
        #expect(test.assistants.pending().isEmpty)
    }

    @Test func aGameGoesToAFolderAndItsFilesGoWithIt() async throws {
        let test = try await TestServer(), library = try folder(test, "disk")
        let source = test.test.directory.path("installed/Tiny Orbit").path
        async let added = test.call("add_game", ["path": .string(source), "name": "Second", "program": "orbit.exe", "copy_to": .string(library)])
        #expect(try await test.person(says: true).message.contains("everything in this folder:\n\(library)"))
        _ = try await added
        #expect(FileManager.default.fileExists(atPath: library + "/Second/orbit.exe"))
        async let removed = test.call("remove_game", ["game": "Second", "delete_files": true])
        #expect(try await test.person(says: true).message.contains("is deleted with everything in it:\n\(library)/Second"))
        _ = try await removed
        #expect(!FileManager.default.fileExists(atPath: library + "/Second") && FileManager.default.fileExists(atPath: library + "/keep.txt"))
    }

    @Test func aGamePlayedInPlaceKeepsItsFiles() async throws {
        let test = try await TestServer()
        let source = test.test.directory.path("installed/Tiny Orbit").path
        async let added = test.call("add_game", ["path": .string(source), "name": "Second", "program": "orbit.exe", "in_place": true])
        _ = try await test.person(says: true)
        _ = try await added
        #expect(try await test.error("remove_game", ["game": "Second", "delete_files": true]).contains("won't delete"))
        #expect(test.assistants.pending().isEmpty)
    }
}
