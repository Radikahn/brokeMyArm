import BrokeMyArmCore
import BrokeMyArmTestSupport
@testable import BrokeMyArmUI
import Foundation
import Testing

@MainActor
struct BottlesTests {
    private func finish(_ model: AppModel) async {
        for addition in model.additions { await addition.task?.value }
    }

    @Test func createRenameDuplicateDelete() async throws {
        let app = try await TestApp(), model = app.model
        model.selection = .bottles
        model.create(NewBottle(name: "Tools", isSandboxed: false))
        #expect(model.additions.count == 1)
        await finish(model)
        var bottle = try #require(model.bottles.first)
        #expect(model.additions.isEmpty && model.selection == .bottles && bottle.name == "Tools" && !bottle.settings.sandbox && model.games.isEmpty)
        // An empty bottle can be joined by a game.
        #expect(model.joinableBottles.map(\.id) == [bottle.id])

        await model.rename(bottle.id, to: "Toolbox")
        bottle = try #require(model.bottles.first)
        #expect(bottle.name == "Toolbox" && model.notice == nil)
        #expect(model.nameProblem("toolbox") != nil && model.nameProblem("toolbox", for: bottle.id) == nil && model.nameProblem(" x") != nil)
        #expect(model.freeName("Toolbox") == "Toolbox 2")

        model.duplicate(bottle, as: "Toolbox copy")
        await finish(model)
        #expect(model.bottles.map(\.name) == ["Toolbox", "Toolbox copy"])

        await model.deleteBottle(bottle.id)
        #expect(model.bottles.map(\.name) == ["Toolbox copy"] && model.notice == nil)
    }

    @Test func deleteWithGamesAndDamaged() async throws {
        let app = try await TestApp(), model = app.model
        let ref = try await app.game()
        model.selection = .game(ref)
        await model.deleteBottle(ref.bottle)
        #expect(model.games.isEmpty && model.bottles.isEmpty && model.selection == .library)

        let id = Bottle.ID()
        try app.test.directory.file("bottles/\(id)/bottle.json", Data("{".utf8))
        await model.refresh()
        #expect(model.damaged.map(\.id) == [id])
        await model.deleteBottle(id)
        #expect(model.damaged.isEmpty && model.notice == nil)
    }

    @Test func aRunningBottleStays() async throws {
        let app = try await TestApp(), model = app.model
        let ref = try await app.game()
        await model.play(ref)
        #expect(model.isBottleRunning(ref.bottle))
        await model.deleteBottle(ref.bottle)
        #expect(model.bottles.count == 1 && model.notice != nil)
        app.endServers()
    }
}
