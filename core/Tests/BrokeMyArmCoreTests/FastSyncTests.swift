import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport

struct FastSyncTests {
    let test: TestWorkspace
    var store: BottleStore { test.bottles }
    var runner: ProgramRunner { test.runner }

    init() throws { test = try TestWorkspace(engines: ["engine-1", "engine-2"]) }

    private func giveFastSync(to engine: String) throws {
        try test.directory.file("engines/\(engine)/engine.json", Data(#"{"manifestVersion": 1, "features": ["fast-sync"]}"#.utf8))
    }

    private func addGame() async throws -> GameRef {
        try test.directory.file("installed/Tiny Orbit/orbit.exe", PEBuilder(imports: ["d3d11.dll"]).build())
        var new = NewGame(try await GameScan.scan(test.directory.path("installed/Tiny Orbit")))
        new.engine = "engine-1"
        return try await store.addGame(new)
    }

    private func plan(_ ref: GameRef) throws -> LaunchPlan {
        try runner.plan(LaunchRequest(store.game(ref.game, in: ref.bottle)), in: ref.bottle)
    }

    @Test func onUnlessTurnedOff() async throws {
        let bottle = try await store.create(name: "A")
        #expect(bottle.settings.usesFastSync)
        // Nothing is written for on, so that an app without the setting reads the bottle.
        let saved = { try String(contentsOf: bottle.paths.settings, encoding: .utf8) }
        #expect(try !saved().contains("fastSync"))
        _ = try await store.updateSettings(bottle.id) { $0.usesFastSync = false }
        #expect(try saved().contains(#""fastSync" : false"#) || saved().contains(#""fastSync":false"#))
        #expect(try !store.bottle(bottle.id).settings.usesFastSync)
        _ = try await store.updateSettings(bottle.id) { $0.usesFastSync = true }
        #expect(try store.bottle(bottle.id).settings.usesFastSync && !saved().contains("fastSync"))
    }

    @Test func offReachesEveryProgram() async throws {
        try giveFastSync(to: "engine-1")
        try giveFastSync(to: "engine-2")
        let ref = try await addGame()
        #expect(try plan(ref).process.environment["WINEMSYNC"] == nil)
        _ = try await store.updateSettings(ref.bottle) { $0.usesFastSync = false }
        #expect(try plan(ref).process.environment["WINEMSYNC"] == "0")
        // Windows' own setup starts Wine's server too.
        _ = try await runner.changeEngine(ref.bottle, to: "engine-2")
        let update = try #require(test.wine.state.withLock { $0.specs.last { $0.arguments.contains("--update") } })
        #expect(update.environment["WINEMSYNC"] == "0")
    }

    @Test func theSettingWinsOverAVariable() async throws {
        try giveFastSync(to: "engine-1")
        let ref = try await addGame()
        _ = try await store.updateSettings(ref.bottle) { $0.environment["WINEMSYNC"] = "0" }
        let plan = try plan(ref)
        #expect(plan.process.environment["WINEMSYNC"] == nil)
        #expect(plan.notes.contains { $0.contains("WINEMSYNC") })
    }

    @Test func anEngineWithoutItIsLeftAlone() async throws {
        let ref = try await addGame()
        #expect(try !store.engines.engine("engine-1").hasFastSync)
        _ = try await store.updateSettings(ref.bottle) { $0.usesFastSync = false }
        #expect(try plan(ref).process.environment["WINEMSYNC"] == nil)
    }
}
