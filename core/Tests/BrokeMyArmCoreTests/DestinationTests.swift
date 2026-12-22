import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport

struct DestinationTests {
    let test: TestWorkspace
    var store: BottleStore { test.bottles }
    var files: FileManager { .default }

    init() throws { test = try TestWorkspace() }

    private func folder(_ name: String) throws -> URL {
        let url = test.directory.path(name)
        try files.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func newGame(_ destination: GameDestination, name: String = "Tiny Orbit", bottle: Bottle.ID? = nil) async throws -> NewGame {
        _ = try test.program("installed/\(name)/\(name).exe")
        var new = NewGame(try await GameScan.scan(test.directory.path("installed/\(name)")))
        new.destination = destination
        new.bottle = bottle
        return new
    }
    private func exists(_ name: String) -> Bool { files.fileExists(atPath: test.directory.path(name).path) }

    @Test func copiedToAFolder() async throws {
        let library = try folder("disk/Library")
        let ref = try await store.addGame(newGame(.copy(to: library)))
        let bottle = try store.bottle(ref.bottle), game = try store.game(ref.game, in: ref.bottle)
        #expect(bottle.settings.folders == [BottleFolder(letter: "D", path: library.path)])
        #expect(game.program == #"D:\Tiny Orbit\Tiny Orbit.exe"# && game.folder == #"D:\Tiny Orbit"#)
        #expect(exists("disk/Library/Tiny Orbit/Tiny Orbit.exe") && exists("installed/Tiny Orbit/Tiny Orbit.exe"))
        #expect(try store.files(of: ref.game, in: ref.bottle) == GameFiles(folder: library.appending(path: "Tiny Orbit"), canDelete: true))

        // A second one uses the same drive, in another folder.
        let other = try await store.addGame(newGame(.copy(to: library), bottle: ref.bottle))
        #expect(try store.game(other.game, in: ref.bottle).folder == #"D:\Tiny Orbit 2"#)
        #expect(try store.bottle(ref.bottle).settings.folders.count == 1)

        try await store.removeGame(ref.game, in: ref.bottle, deletingFiles: true)
        #expect(!exists("disk/Library/Tiny Orbit") && exists("disk/Library/Tiny Orbit 2/Tiny Orbit.exe"))
    }

    @Test func twoOfTheSameNameAtOnce() async throws {
        let library = try folder("disk/Library")
        var one = try await newGame(.copy(to: library)), two = one
        // Each into a bottle of its own, so that only the folder is shared.
        one.bottle = try await store.addGame(newGame(.bottle, name: "First")).bottle
        two.bottle = try await store.addGame(newGame(.bottle, name: "Second")).bottle
        async let first = store.addGame(one)
        async let second = store.addGame(two)
        let refs = try await [first, second]
        let folders = try refs.map { try store.game($0.game, in: $0.bottle).folder }
        #expect(Set(folders) == [#"D:\Tiny Orbit"#, #"D:\Tiny Orbit 2"#])
        #expect(try files.contentsOfDirectory(atPath: library.path).sorted() == ["Tiny Orbit", "Tiny Orbit 2"])
    }

    @Test func playedWhereItIs() async throws {
        let new = try await newGame(.inPlace)
        let ref = try await store.addGame(new)
        let game = try store.game(ref.game, in: ref.bottle)
        #expect(game.program == #"D:\Tiny Orbit.exe"# && game.folder == nil)
        #expect(try store.bottle(ref.bottle).settings.folders[0].path == test.directory.path("installed/Tiny Orbit").path)
        #expect(try store.files(of: ref.game, in: ref.bottle).canDelete == false)
        await #expect(throws: CoreError.self) { try await store.removeGame(ref.game, in: ref.bottle, deletingFiles: true) }
        try await store.removeGame(ref.game, in: ref.bottle, deletingFiles: false)
        #expect(exists("installed/Tiny Orbit/Tiny Orbit.exe"))
    }

    @Test func aBottleCopyCanBeDeletedButNotAnotherFolderOfTheSameName() async throws {
        let inside = try await store.addGame(newGame(.bottle))
        #expect(try store.files(of: inside.game, in: inside.bottle).canDelete)

        let library = try folder("disk/Library")
        let ref = try await store.addGame(newGame(.copy(to: library)))
        // Someone points the drive at another folder that has a game of the same name.
        _ = try folder("disk/Other/Tiny Orbit")
        try test.directory.file("disk/Other/Tiny Orbit/save.dat")
        _ = try await store.changeFolder("D", of: ref.bottle, to: test.directory.path("disk/Other"))
        #expect(try !store.files(of: ref.game, in: ref.bottle).canDelete)
        await #expect(throws: CoreError.self) { try await store.removeGame(ref.game, in: ref.bottle, deletingFiles: true) }
        #expect(exists("disk/Other/Tiny Orbit/save.dat"))
    }

    @Test func aFolderThatAnotherGameUsesStays() async throws {
        let library = try folder("disk/Library")
        let ref = try await store.addGame(newGame(.copy(to: library)))
        let second = try await store.addGame(newGame(.inPlace, name: "Other"))
        _ = try await store.updateSettings(second.bottle) {
            $0.folders = [BottleFolder(letter: "D", path: library.path)]
            $0.games[0].program = #"D:\Tiny Orbit\Tiny Orbit.exe"#
        }
        #expect(try !store.files(of: ref.game, in: ref.bottle).canDelete)
    }

    @Test func nothingStaysAfterAFailure() async throws {
        let library = try folder("disk/Library")
        var new = try await newGame(.copy(to: library))
        new.engine = "missing"
        await #expect(throws: CoreError.self) { try await store.addGame(new) }
        #expect(try files.contentsOfDirectory(atPath: library.path).isEmpty)
        test.wine.state.withLock { $0.setupStatus = .exited(1) }
        await #expect(throws: CoreError.self) { try await store.addGame(try await newGame(.copy(to: library))) }
        #expect(try files.contentsOfDirectory(atPath: library.path).isEmpty)
        #expect(try store.list().bottles.isEmpty)
    }

    @Test func refusedPlaces() async throws {
        await #expect(throws: CoreError.self) { try await store.addGame(try await newGame(.copy(to: URL(filePath: "/")))) }
        var single = try await newGame(.inPlace)
        single.program = ""
        await #expect(throws: CoreError.self) { try await store.addGame(single) }
    }

    @Test func installInAFolder() async throws {
        let library = try folder("disk/Library"), setup = try test.program("disc/setup.exe")
        var new = NewInstallation(name: "A", installer: URL(filePath: setup))
        new.folder = library
        let running = try await test.runner.install(new)
        #expect(try store.bottle(running.bottle).settings.folders == [BottleFolder(letter: "D", path: library.path)])
        #expect(running.plan.process.arguments.contains(library.path))
    }
}
