import BrokeMyArmCore
@testable import BrokeMyArmUI
import Foundation
import Testing

@MainActor
struct SnapshotTests {
    @Test func takingGoingBackAndDeleting() async throws {
        let app = try await TestApp(), ref = try await app.game()
        app.model.showSnapshots(of: ref.bottle)
        let shown = try #require(app.model.snapshotSheet)
        await app.model.takeSnapshot(named: "before the mod")
        let snapshot = try #require(shown.snapshots.first)
        #expect(snapshot.name == "before the mod" && shown.message == nil)

        app.model.update(ref) { $0.arguments = ["-mod"] }
        app.model.askToGoBack(to: snapshot)
        #expect(shown.returning?.snapshot == snapshot)
        await app.model.goBack(to: snapshot)
        #expect(app.model.entry(ref)?.game.arguments == [] && shown.snapshots.count == 2 && shown.message?.isProblem == false)

        await app.model.deleteSnapshot(snapshot)
        #expect(shown.snapshots.map(\.name) == ["Before going back"])
        app.model.closeSnapshots()
        #expect(app.model.snapshotSheet == nil)
    }
}
