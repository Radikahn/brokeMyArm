import Foundation
import Synchronization
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport

struct StorageTests {
    private func add(_ test: TestWorkspace, _ name: String, megabytes: Int, copyTo: URL? = nil, bottle: Bottle.ID? = nil) async throws -> GameRef {
        try test.directory.file("installed/\(name)/\(name).exe", PEBuilder(imports: ["d3d9.dll"]).build())
        try test.directory.file("installed/\(name)/data.pak", Data(repeating: 7, count: megabytes << 20))
        var new = NewGame(try await GameScan.scan(test.directory.path("installed/\(name)")))
        (new.name, new.bottle) = (name, bottle)
        if let copyTo { new.destination = .copy(to: copyTo) }
        return try await test.bottles.addGame(new)
    }

    @Test func everythingCountsOnce() async throws {
        let test = try TestWorkspace(), store = test.bottles, library = test.directory.path("library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let small = try await add(test, "Racer", megabytes: 2), big = try await add(test, "Orbit", megabytes: 5, copyTo: library, bottle: small.bottle)
        // A second bottle uses the same copy of the game.
        _ = try await store.duplicate(small.bottle, as: "Twin")
        try Data(repeating: 1, count: 1 << 20).write(to: store.paths(small.bottle).logs.appending(path: "a.log"))
        try test.directory.file("engines/engine-1/big.dll", Data(repeating: 1, count: 3 << 20))

        let updates = Mutex(0)
        let disks = try await store.storage(test.workspace.recipes) { _ in updates.withLock { $0 += 1 } }
        let disk = try #require(disks.first)
        #expect(disks.count == 1 && disk.isConnected && disk.isMeasured && disk.free! > 0 && disk.total! > disk.free! && !disk.name.isEmpty)
        #expect(updates.withLock { $0 } > disk.items.count)
        func item(_ kind: StorageItem.Kind) -> StorageItem? { disk.items.first { $0.kind == kind } }
        func megabytes(_ kind: StorageItem.Kind) -> Int64? { item(kind)?.bytes.map { $0 >> 20 } }
        #expect(disk.items.first?.kind == .game(big) && megabytes(.game(big)) == 5 && megabytes(.game(small)) == 2)
        #expect(item(.game(big))?.bottles.sorted() == ["Racer", "Twin"] && item(.game(big))?.folder.path == library.path + "/Orbit")
        #expect(megabytes(.bottle(small.bottle)) == 0 && megabytes(.logs(small.bottle)) == 1 && megabytes(.engine("engine-1")) == 3)
        #expect(disk.items.filter { $0.name == "Orbit" }.count == 1 && disk.items.filter { $0.name == "Racer" }.count == 4)
        #expect(disk.items.compactMap(\.bytes) == disk.items.compactMap(\.bytes).sorted(by: >))
    }

    @Test func aLaunchersGames() async throws {
        let test = try TestWorkspace(launcher: TestLauncher.recipe)
        let setup = try test.directory.file("downloads/MoonbaseSetup.exe", PEBuilder().build()), recipe = try #require(test.runner.recipes.launcher("moonbase"))
        let id = try await test.runner.install(NewInstallation(name: "Moonbase", installer: setup, isSandboxed: false, launcher: recipe)).bottle
        try TestLauncher.fill(test.bottles.paths(id))
        let items = try await test.bottles.storage(test.workspace.recipes).flatMap(\.items)
        #expect(items.contains { $0.kind == .launcher(id) } && items.contains { $0.kind == .launcherGame(id, "12") && $0.name == "Lunar Drift" && $0.bytes! > 0 })
        #expect(recipe.howToMoveGames.hasPrefix("Moonbase moves its games itself."))
    }

    @Test func aDiskThatIsNotConnected() async throws {
        let test = try TestWorkspace(), ref = try await add(test, "Racer", megabytes: 1)
        try test.bottles.save(ref.bottle) {
            $0.folders = [BottleFolder(letter: "D", path: "/Volumes/no such disk/Games")]
            $0.games.append(Game(name: "Far", program: #"D:\Far\far.exe"#, folder: #"D:\Far"#))
        }
        let disks = try await test.bottles.storage(test.workspace.recipes)
        let gone = try #require(disks.last)
        #expect(disks.count == 2 && gone.name == "no such disk" && !gone.isConnected && gone.free == nil && gone.isMeasured)
        #expect(gone.items.map(\.name) == ["Far"] && gone.items[0].size == .unknown("the disk \"no such disk\" isn't connected"))
    }

    @Test func aDamagedBottleCounts() async throws {
        let test = try TestWorkspace(), ref = try await add(test, "Racer", megabytes: 1)
        try Data("{".utf8).write(to: test.bottles.paths(ref.bottle).settings)
        let items = try await test.bottles.storage(test.workspace.recipes).flatMap(\.items)
        #expect(items.contains { $0.kind == .bottle(ref.bottle) && $0.bytes! > 1 << 20 })
    }
}
