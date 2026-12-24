@testable import BrokeMyArmCore
import BrokeMyArmTestSupport
@testable import BrokeMyArmUI
import Foundation
import Synchronization
import Testing

/// Starting the app while a disk doesn't answer, as when macOS asks whether BrokeMyArm may
/// open it and nobody is there.
@MainActor
struct LaunchTests {
    /// Stands in for the disk with a launcher's games.
    private final class Disk: Sendable {
        private struct State {
            var isAnswered = false
            var looks = 0
        }
        private let state = Mutex(State())
        var looks: Int { state.withLock { $0.looks } }
        func answer() { state.withLock { $0.isAnswered = true } }
        func open() async {
            state.withLock { $0.looks += 1 }
            while !state.withLock({ $0.isAnswered }) { try? await Task.sleep(for: .milliseconds(5)) }
        }
    }

    private let disk = Disk()

    /// An app whose launchers can't be read before the question is answered.
    private func waitingModel(_ test: TestWorkspace) -> AppModel {
        let model = TestApp.model(test), read = model.launcherReader, disk = disk
        model.launcherReader = { bottles, processes in
            await disk.open()
            return await read(bottles, processes)
        }
        return model
    }

    @Test func reportsTheStartBeforeADiskAnswers() async throws {
        let test = try TestWorkspace(updates: PretendUpdates())
        defer { disk.answer() }
        let updater = test.workspace.updater
        try FileManager.default.createDirectory(at: updater.directory, withIntermediateDirectories: true)
        // As during the last step of an update.
        let helper = try #require(updater.helperLock.take())
        defer { helper.release() }
        // It would wait for longer than the test runs.
        let model = waitingModel(test)
        model.launcherPatience = .seconds(3600)
        let launch = Task { await model.launch() }
        defer { launch.cancel() }
        try await eventually("a look at the disk") { disk.looks == 1 }
        #expect(FileManager.default.fileExists(atPath: updater.lifeSignFile.path))
        #expect(model.hasLoaded && !model.engines.isEmpty)
    }

    @Test func worksWhileADiskDoesNotAnswer() async throws {
        let app = try await TestApp(), ref = try await app.game()
        let model = waitingModel(app.test)
        defer { disk.answer() }
        model.launcherPatience = .milliseconds(50)
        await model.launch()
        #expect(model.entry(ref) != nil && model.isWaitingForLaunchers)

        await model.play(ref)
        #expect(model.state(of: try #require(model.entry(ref))) == .running)
        // It keeps up with the disk, and doesn't ask the one that is silent again.
        _ = try await app.test.bottles.create(name: "Another")
        try await eventually("the new bottle") { model.bottles.contains { $0.name == "Another" } }
        #expect(disk.looks == 1)

        disk.answer()
        try await eventually("the answer") { !model.isWaitingForLaunchers }
        try await eventually("another look") { disk.looks > 1 }
    }
}
