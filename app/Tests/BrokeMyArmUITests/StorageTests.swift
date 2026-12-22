import BrokeMyArmCore
import BrokeMyArmTestSupport
@testable import BrokeMyArmUI
import Foundation
import Testing

@MainActor
struct StorageTests {
    private func folder(_ app: TestApp, _ path: String) throws -> URL {
        try app.test.directory.file(path + "/.here").deletingLastPathComponent()
    }

    /// Chooses a place in the sheet and waits until it says what a move there does.
    private func plan(_ app: TestApp, _ ref: GameRef, to target: MoveTarget) async throws -> MoveModel {
        app.model.startMoving(ref)
        let move = try #require(app.model.moving)
        app.model.chooseDestination(target)
        try await eventually("a plan") { move.plan != nil || move.problem != nil }
        return move
    }

    @Test func movingInTheBackground() async throws {
        let app = try await TestApp(), ref = try await app.game(), library = try folder(app, "disk/Library")
        let move = try await plan(app, ref, to: .folder(library))
        #expect(move.problem == nil && move.plan?.to.path == library.path && move.plan?.name == "Tiny Orbit")
        #expect(FileManager.default.fileExists(atPath: library.path + "/Tiny Orbit") == false, "Looking changes nothing")

        app.model.move()
        #expect(app.model.moving == nil && app.model.moves[ref] === move && app.model.isMoving(in: ref.bottle))
        // Nothing in the bottle starts, and nobody moves the game twice.
        await app.model.play(ref)
        #expect(app.program == nil)
        app.model.startMoving(ref)
        #expect(app.model.moving == nil)
        // Nothing is deleted from under it.
        await app.model.remove(ref, deletingFiles: true)
        #expect(app.model.notice != nil && app.model.entry(ref) != nil)
        app.model.notice = nil
        await app.model.deleteBottle(ref.bottle)
        #expect(app.model.notice != nil && app.model.entry(ref) != nil)
        app.model.notice = nil

        try await eventually("the end of the move") { app.model.moves.isEmpty }
        #expect(app.model.notice == nil)
        #expect(app.model.entry(ref)?.game.program.hasPrefix("D:") == true)
        #expect(FileManager.default.fileExists(atPath: library.path + "/Tiny Orbit/Tiny Orbit.exe"))
    }

    @Test func stoppingAMove() async throws {
        let app = try await TestApp(), ref = try await app.game(), library = try folder(app, "disk/Library")
        _ = try await plan(app, ref, to: .folder(library))
        app.model.move()
        // As when the app quits.
        await app.model.cancelMoves()
        #expect(app.model.moves.isEmpty && app.model.notice == nil)
        #expect(app.model.entry(ref)?.game.program.hasPrefix("C:") == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: library.path).filter { $0 != ".here" }.isEmpty)
    }

    @Test func aPlaceThatWontDo() async throws {
        let app = try await TestApp(), ref = try await app.game()
        let move = try await plan(app, ref, to: .bottle)
        #expect(move.problem != nil && move.plan == nil)
        app.model.move()
        #expect(app.model.moves.isEmpty)
        app.model.closeMove()
        #expect(app.model.moving == nil)
    }

    @Test func whatTakesSpace() async throws {
        let app = try await TestApp(), ref = try await app.game()
        await app.model.loadStorage()
        let items = app.model.storage.disks.flatMap(\.items)
        #expect(!app.model.storage.isMeasuring && app.model.storage.problem == nil)
        let game = try #require(items.first { $0.kind == .game(ref) })
        #expect(game.name == "Tiny Orbit" && game.bytes ?? 0 > 0)
        let engine = BrokeMyArmCore.StorageItem.Kind.engine("engine-1")
        #expect(items.contains { $0.kind == engine })
    }

    /// The page starts again when something changes, and the old measurement ends later.
    @Test func measuringAgainWhileItMeasures() async throws {
        let app = try await TestApp(), storage = app.model.storage
        for _ in 0..<20 {
            var isDone = false
            let first = Task { await app.model.loadStorage() }
            while !storage.isMeasuring { await Task.yield() }
            first.cancel()
            let second = Task {
                await app.model.loadStorage()
                isDone = true
            }
            while storage.latest % 2 == 1 { await Task.yield() }
            await first.value
            #expect(storage.isMeasuring || isDone)
            await second.value
            #expect(!storage.isMeasuring && storage.problem == nil && !storage.disks.isEmpty)
        }
    }
}
