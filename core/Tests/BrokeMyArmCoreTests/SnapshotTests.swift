import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport

struct SnapshotTests {
    let test: TestWorkspace
    var store: BottleStore { test.bottles }
    var files: FileManager { .default }

    init() throws { test = try TestWorkspace(engines: ["engine-1", "engine-2"]) }

    private func add() async throws -> GameRef {
        try test.directory.file("installed/Orbit/orbit.exe", PEBuilder(imports: ["d3d11.dll"]).build())
        try test.directory.file("installed/Orbit/save.dat", Data("one".utf8))
        var new = NewGame(try await GameScan.scan(test.directory.path("installed/Orbit")))
        new.name = "Orbit"
        new.engine = "engine-1"
        return try await store.addGame(new)
    }
    private func game(_ ref: GameRef) throws -> URL {
        let bottle = try store.bottle(ref.bottle), program = try store.game(ref.game, in: ref.bottle).program
        return try #require(bottle.macURL(windowsPath: program)).deletingLastPathComponent()
    }
    private func save(_ ref: GameRef) throws -> String { String(decoding: try Data(contentsOf: game(ref).appending(path: "save.dat")), as: UTF8.self) }
    private func hasMod(_ ref: GameRef) throws -> Bool { files.fileExists(atPath: try game(ref).appending(path: "mod.dll").path) }
    private func mod(_ ref: GameRef) async throws {
        try Data("two".utf8).write(to: game(ref).appending(path: "save.dat"))
        try Data("mod".utf8).write(to: game(ref).appending(path: "mod.dll"))
        _ = try await store.updateSettings(ref.bottle) { $0.dllOverrides = ["mod": .native] }
    }
    private func expectState(_ ref: GameRef, isModded: Bool, _ note: Comment = "") throws {
        #expect(try save(ref) == (isModded ? "two" : "one"), note)
        #expect(try hasMod(ref) == isModded, note)
        #expect(try store.bottle(ref.bottle).settings.dllOverrides == (isModded ? ["mod": .native] : [:]), note)
    }

    @Test func thereAndBack() async throws {
        let ref = try await add()
        let snapshot = try await store.takeSnapshot(of: ref.bottle, name: " before the mod ")
        #expect(snapshot.name == "before the mod" && snapshot.games == ["Orbit"])
        try await mod(ref)

        let result = try await store.goBack(to: snapshot.id, in: ref.bottle)
        try expectState(ref, isModded: false)
        // Its folder is a copy now, and still one that BrokeMyArm may delete.
        #expect(try store.files(of: ref.game, in: ref.bottle).canDelete)
        #expect(result.kept.name == "Before going back")
        #expect(try store.snapshots(of: ref.bottle).map(\.id) == [result.kept.id, snapshot.id])
        // The snapshot stays as it was, however much the bottle changes.
        try await mod(ref)
        _ = try await store.goBack(to: snapshot.id, in: ref.bottle)
        try expectState(ref, isModded: false)
        _ = try await store.goBack(to: result.kept.id, in: ref.bottle)
        try expectState(ref, isModded: true)
    }

    /// Stops after each step, as a crash would. The next use finds one state or the other.
    @Test(arguments: BottleStore.SnapshotStep.allCases)
    func interrupted(_ step: BottleStore.SnapshotStep) async throws {
        let ref = try await add(), snapshot = try await store.takeSnapshot(of: ref.bottle)
        try await mod(ref)
        await #expect(throws: SnapshotInterruption.self) {
            try await store.goBack(to: snapshot.id, in: ref.bottle) { if $0 == step { throw SnapshotInterruption() } }
        }
        // Whatever uses the bottle next takes its lock.
        _ = try await store.updateSettings(ref.bottle) { $0.wineDebug = "+seh" }
        try expectState(ref, isModded: step == .kept || step == .prepared, "stopped at \(step)")
        #expect(!files.fileExists(atPath: store.paths(ref.bottle).directory.appending(path: ".going-back").path))
        _ = try await store.goBack(to: snapshot.id, in: ref.bottle)
        try expectState(ref, isModded: false)
    }

    @Test func anyOtherFailureLeavesItAsItWas() async throws {
        struct Full: Error {}
        for step in [BottleStore.SnapshotStep.prepared, .kept] {
            let test = try SnapshotTests(), ref = try await test.add(), snapshot = try await test.store.takeSnapshot(of: ref.bottle)
            try await test.mod(ref)
            await #expect(throws: Full.self) { try await test.store.goBack(to: snapshot.id, in: ref.bottle) { if $0 == step { throw Full() } } }
            try test.expectState(ref, isModded: true, "\(step)")
        }
    }

    @Test func neverMoreAccessAndTheEngine() async throws {
        let ref = try await add()
        _ = try await store.setSandbox(ref.bottle, .off)
        _ = try await store.updateSettings(ref.bottle) { $0.engine = "engine-2" }
        let open = try await store.takeSnapshot(of: ref.bottle)
        _ = try await store.setSandbox(ref.bottle, .on)
        _ = try await store.updateSettings(ref.bottle) { $0.engine = "engine-1" }
        #expect(try store.notesForGoingBack(to: open.id, in: ref.bottle).contains { $0.contains("don't get back") })
        _ = try await store.goBack(to: open.id, in: ref.bottle)
        #expect(try store.bottle(ref.bottle).settings.sandboxLevel == .on)
        #expect(try store.bottle(ref.bottle).settings.engine == "engine-2")

        _ = try await store.updateSettings(ref.bottle) { $0.engine = "engine-1" }
        try files.removeItem(at: test.directory.path("engines/engine-2"))
        let result = try await store.goBack(to: open.id, in: ref.bottle)
        #expect(result.notes.contains { $0.contains("engine-2, isn't installed") })
        #expect(try store.bottle(ref.bottle).settings.engine == "engine-1")
    }

    @Test func aGameMovedOutOfTheBottle() async throws {
        let ref = try await add(), inside = try await store.takeSnapshot(of: ref.bottle)
        let library = test.directory.path("disk")
        try files.createDirectory(at: library, withIntermediateDirectories: true)
        _ = try await store.moveGame(ref, to: .folder(library))
        let outside = try await store.takeSnapshot(of: ref.bottle)

        let back = try await store.goBack(to: inside.id, in: ref.bottle)
        #expect(back.notes.contains { $0.contains("moved out of the bottle") })
        #expect(try store.game(ref.game, in: ref.bottle).program.hasPrefix("C:") && save(ref) == "one")
        // The folder it was moved to stays, and going forward again finds it there.
        #expect(files.fileExists(atPath: library.path + "/Orbit/orbit.exe"))
        _ = try await store.goBack(to: outside.id, in: ref.bottle)
        #expect(try store.game(ref.game, in: ref.bottle).program.hasPrefix("D:") && save(ref) == "one")

        // Moved into the bottle since: the old place is gone, so it plays from where it is now.
        _ = try await store.moveGame(ref, to: .bottle)
        let notes = try store.notesForGoingBack(to: outside.id, in: ref.bottle)
        #expect(notes.contains { $0.contains("Not in the bottle") || $0.contains("isn't in that place") })
    }

    @Test func whatIsRefused() async throws {
        let ref = try await add(), snapshot = try await store.takeSnapshot(of: ref.bottle)
        await #expect(throws: CoreError.self) { try await store.takeSnapshot(of: ref.bottle, name: "a\nb") }
        await #expect(throws: CoreError.self) { try await store.goBack(to: UUID(), in: ref.bottle) }
        _ = try await test.runner.launch(game: ref.game, in: ref.bottle)
        await #expect(throws: CoreError.self) { try await store.takeSnapshot(of: ref.bottle) }
        await #expect(throws: CoreError.self) { try await store.goBack(to: snapshot.id, in: ref.bottle) }
        #expect(try store.snapshots(of: ref.bottle).count == 1)
    }

    @Test func deletingDuplicatingAndWhatTakesSpace() async throws {
        let ref = try await add()
        let size = try await store.size(of: ref.bottle)
        let snapshot = try await store.takeSnapshot(of: ref.bottle)
        // What it shares with the bottle doesn't count twice.
        #expect(try await store.size(of: ref.bottle) == size)
        let items = try await store.storage(test.runner.recipes).flatMap(\.items)
        let item = try #require(items.first { $0.kind == .snapshots(ref.bottle) })
        #expect(item.bytes == nil && item.type == "Snapshots")

        let copy = try await store.duplicate(ref.bottle, as: "Copy")
        #expect(try store.snapshots(of: copy.id).isEmpty)
        // Locked files don't keep a snapshot from going.
        chflags(store.paths(ref.bottle).directory.path + "/snapshots/\(snapshot.id.uuidString)/data/prefix/system.reg", UInt32(UF_IMMUTABLE))
        try await store.deleteSnapshot(snapshot.id, in: ref.bottle)
        #expect(try store.snapshots(of: ref.bottle).isEmpty)
        _ = try await store.takeSnapshot(of: ref.bottle)
        try await store.delete(ref.bottle)
        #expect(!files.fileExists(atPath: store.paths(ref.bottle).directory.path))
    }
}
