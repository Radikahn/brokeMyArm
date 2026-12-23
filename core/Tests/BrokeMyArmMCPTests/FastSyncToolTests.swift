import BrokeMyArmCore
import BrokeMyArmTestSupport
import Foundation
import Testing
@testable import BrokeMyArmMCP

struct FastSyncToolTests {
    private func giveFastSync(_ test: TestServer) throws {
        try test.test.directory.file("engines/engine-1/engine.json", Data(#"{"manifestVersion": 1, "features": ["fast-sync"]}"#.utf8))
    }

    @Test func turnOffAndOn() async throws {
        let test = try await TestServer()
        try giveFastSync(test)
        #expect(try await test.call("get_bottle", ["bottle": "Tiny Orbit"])["fast_sync"] == true)
        let off = try await test.call("update_bottle", ["bottle": "Tiny Orbit", "fast_sync": false])
        #expect(off.line.contains("\"fast_sync\":false") && !off.line.contains("next_start"))
        #expect(try !test.store.bottle(test.ref.bottle).settings.usesFastSync)
        #expect(try await test.call("get_bottle", ["bottle": "Tiny Orbit"])["fast_sync"] == false)
        try await test.call("update_bottle", ["bottle": "Tiny Orbit", "fast_sync": true])
        #expect(try test.store.bottle(test.ref.bottle).settings.usesFastSync)
    }

    @Test func aRunningBottleChangesAtItsNextStart() async throws {
        let test = try await TestServer()
        try giveFastSync(test)
        test.test.wine.state.withLock { _ = $0.servers.insert(test.store.paths(test.ref.bottle).prefix.path) }
        let answer = try await test.call("update_bottle", ["bottle": "Tiny Orbit", "fast_sync": false])
        #expect(answer.line.contains(BottleSettings.fastSyncNextStart))
    }

    @Test func anEngineWithoutItSaysSo() async throws {
        let test = try await TestServer()
        #expect(try await test.error("update_bottle", ["bottle": "Tiny Orbit", "fast_sync": false]) == Engine.noFastSync)
        #expect(try await test.call("get_bottle", ["bottle": "Tiny Orbit"])["fast_sync"] == nil)
        #expect(try test.store.bottle(test.ref.bottle).settings.usesFastSync)
    }
}
