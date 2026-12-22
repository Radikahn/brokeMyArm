import BrokeMyArmCore
import BrokeMyArmTestSupport
import Foundation
import Testing
@testable import BrokeMyArmMCP

struct SnapshotToolTests {
    @Test func takingGoingBackAndDeleting() async throws {
        let test = try await TestServer(), bottle: JSON = .string(test.ref.bottle.description)
        let taken = try await test.call("take_snapshot", ["bottle": bottle, "name": "before the mod"])
        #expect(taken["result"]?["snapshot"]?["name"] == "before the mod")
        _ = try await test.store.updateSettings(test.ref.bottle) { $0.dllOverrides = ["mod": .builtin] }

        async let refused = test.error("go_back_to_snapshot", ["bottle": bottle, "snapshot": "before the mod"])
        let question = try await test.person(says: false)
        #expect(question.message.contains("kept as a snapshot") && question.message.contains("Tiny Orbit"))
        #expect(try await refused.contains("said no"))
        #expect(try test.store.bottle(test.ref.bottle).settings.dllOverrides == ["mod": .builtin])

        async let back = test.call("go_back_to_snapshot", ["bottle": bottle, "snapshot": "before the mod"])
        _ = try await test.person(says: true)
        #expect(try await back["result"]?["kept_how_it_was"]?["name"] == "Before going back")
        #expect(try test.store.bottle(test.ref.bottle).settings.dllOverrides.isEmpty)
        #expect(try await test.call("get_bottle", ["bottle": bottle])["snapshots"]?.items?.count == 2)

        async let deleted = test.call("delete_snapshot", ["bottle": bottle, "snapshot": "Before going back"])
        _ = try await test.person(says: true)
        _ = try await deleted
        #expect(try test.store.snapshots(of: test.ref.bottle).map(\.name) == ["before the mod"])
    }
}
