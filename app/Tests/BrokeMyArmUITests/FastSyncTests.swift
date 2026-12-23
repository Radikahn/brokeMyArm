import BrokeMyArmCore
@testable import BrokeMyArmUI
import Foundation
import Testing

@MainActor
struct FastSyncTests {
    /// What the setting under Advanced does.
    @Test func turningItOffReachesTheNextStart() async throws {
        let app = try await TestApp(), model = app.model
        try app.test.directory.file("engines/engine-1/engine.json", Data(#"{"manifestVersion": 1, "features": ["fast-sync"]}"#.utf8))
        let ref = try await app.game()
        await model.reloadEngines()
        var bottle = try #require(model.bottles.first)
        #expect(model.engine(for: bottle)?.hasFastSync == true && bottle.settings.usesFastSync)

        model.updateBottle(ref.bottle) { $0.usesFastSync = false }
        await model.finishSaving()
        bottle = try #require(model.bottles.first)
        #expect(!bottle.settings.usesFastSync && model.notice == nil)
        await model.play(ref)
        #expect(app.test.wine.state.withLock { $0.specs.last { $0.arguments.contains("explorer") }?.environment["WINEMSYNC"] } == "0")
    }
}
