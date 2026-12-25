import BrokeMyArmCore
import BrokeMyArmTestSupport
@testable import BrokeMyArmUI
import Foundation
import Testing

@MainActor
struct UpdatesTests {
    let updates = PretendUpdates()
    let test: TestWorkspace
    let model: AppModel

    init() async throws {
        test = try TestWorkspace(updates: updates)
        model = TestApp.model(test)
        await model.reloadEngines()
        await model.refresh()
    }

    private var next: AppUpdate { PretendUpdates.next }

    private func isInstalling() -> Bool {
        if case .installing = model.appUpdates.screen { true } else { false }
    }

    /// Waits until the download has begun, where it stays until a test ends it.
    private func startInstalling() async throws {
        model.installUpdate(next)
        try await eventually("the download") {
            if case .installing(_, .downloading(0.4)) = model.appUpdates.screen { true } else { false }
        }
    }

    @Test func findsOneByItself() async throws {
        #expect(model.offeredUpdate == nil && model.appUpdates.screen == nil)
        #expect(await model.lookForUpdate())
        #expect(model.offeredUpdate == next && model.appUpdates.version == "0.4")
        // It says nothing more, and installs nothing.
        #expect(model.appUpdates.screen == nil && model.appUpdates.installation == nil && model.updateBlocker == nil)
    }

    @Test func saysNothingWhenItCannotLook() async throws {
        await model.lookForUpdate()
        updates.set(.offline)
        #expect(!(await model.lookForUpdate()))
        #expect(model.offeredUpdate == next && model.appUpdates.screen == nil && model.notice == nil)
        updates.set(.nothing)
        #expect(await model.lookForUpdate())
        #expect(model.offeredUpdate == nil)
    }

    @Test func triesAgainSoonOnlyIfThatCanHelp() async throws {
        updates.set(.offline)
        await model.lookForUpdate()
        #expect(model.appUpdates.nextLook == model.appUpdates.retry)
        updates.set(.unavailable)
        await model.lookForUpdate()
        #expect(model.appUpdates.nextLook == model.appUpdates.interval)
        updates.set(.nothing)
        await model.lookForUpdate()
        #expect(model.appUpdates.nextLook == model.appUpdates.interval)
    }

    @Test func looksOnItsOwnNowAndThen() async throws {
        model.appUpdates.interval = .milliseconds(20)
        model.appUpdates.retry = .milliseconds(10)
        updates.set(.offline)
        model.start()
        try await eventually("it looks again") { updates.looks >= 2 }
        updates.set(.update(next))
        try await eventually("the offer") { model.offeredUpdate == next }
    }

    @Test func checkingFromTheMenuAlwaysAnswers() async throws {
        updates.set(.nothing)
        model.checkForUpdates()
        #expect(model.appUpdates.screen == .looking)
        try await eventually("an answer") { model.appUpdates.screen == .upToDate("0.4") }
        model.closeUpdate()

        updates.set(.offline)
        model.checkForUpdates()
        try await eventually("a failure") {
            if case .failed(_, let message, nil) = model.appUpdates.screen { message.contains("internet") } else { false }
        }
        model.closeUpdate()

        updates.set(.update(next))
        model.checkForUpdates()
        try await eventually("the offer") { model.appUpdates.screen == .offer(next) }
    }

    @Test func aClosedWindowStaysClosed() async throws {
        model.checkForUpdates()
        model.closeUpdate()
        try await eventually("the answer") { model.offeredUpdate == next }
        #expect(model.appUpdates.screen == nil)
    }

    @Test func waitsForAGame() async throws {
        let bottle = try await test.bottles.create(name: "Playing")
        test.wine.state.withLock { _ = $0.servers.insert(bottle.paths.prefix.path) }
        await model.refresh()
        await model.lookForUpdate()
        #expect(model.appUpdates.running == ["Playing"] && model.updateBlocker?.contains("Quit Playing first") == true)
        // Even if asked to, it doesn't start.
        model.installUpdate(next)
        await model.finishUpdating()
        #expect(model.appUpdates.screen == .offer(next) && updates.looks == 1)
        // And offers it again once the game has ended.
        test.wine.state.withLock { $0.servers = [] }
        await model.refresh()
        #expect(model.updateBlocker == nil && model.offeredUpdate == next)
    }

    @Test func aLibraryThatCannotBeReadIsNoQuietMac() async throws {
        _ = try await test.bottles.create(name: "Playing")
        await model.refresh()
        let library = test.bottles.directory.path
        chmod(library, 0)
        defer { chmod(library, 0o700) }
        await model.lookForUpdate()
        #expect(model.updateBlocker?.contains("can't be read") == true)
        chmod(library, 0o700)
        await model.refresh()
        #expect(model.updateBlocker == nil)
    }

    @Test func waitsForWhatTheAppIsDoing() async throws {
        let engines = try TestWorkspace(engines: [], updates: updates)
        try engines.setInstallerMode("slow")
        let model = TestApp.model(engines)
        model.installEngine()
        try await eventually("the engine") { model.engineList.installation != nil }
        #expect(model.updateBlocker?.contains("engine") == true)
        model.cancelEngineInstall()
        try await eventually("no engine") { model.engineList.task == nil }
        #expect(model.updateBlocker == nil)
    }

    @Test func installingCanBeStopped() async throws {
        try await startInstalling()
        // Closing the window doesn't stop it, and looking again doesn't get in the way.
        model.closeUpdate()
        model.checkForUpdates()
        #expect(isInstalling())
        model.cancelUpdate()
        await model.finishUpdating()
        #expect(model.appUpdates.screen == .offer(next) && model.appUpdates.installation == nil)
    }

    @Test func aFailureIsExplainedAndCanBeTriedAgain() async throws {
        updates.setFailure("the server has a problem")
        model.installUpdate(next)
        await model.finishUpdating()
        guard case .failed(let title, let message, let update) = model.appUpdates.screen else {
            Issue.record("\(String(describing: model.appUpdates.screen))")
            return
        }
        #expect(title == "BrokeMyArm wasn't updated" && message.contains("the server has a problem") && update == next)
        updates.setFailure(nil)
        try await startInstalling()
        model.cancelUpdate()
        await model.finishUpdating()
    }

    @Test func saysHowTheLastOneEndedOnce() async throws {
        await model.lookForUpdate()
        let outcome = UpdateOutcome(result: .installed, from: "0.3", update: next, asksForPermissions: true)
        try test.endUpdate(outcome)
        await model.refresh()
        #expect(model.appUpdates.screen == .finished(outcome) && model.offeredUpdate == nil)
        model.closeUpdate()
        await model.refresh()
        #expect(model.appUpdates.screen == nil && test.workspace.updater.lastOutcome?.isSeen == true)
        // The next start of the app doesn't say it again either.
        let again = TestApp.model(test)
        await again.refresh()
        #expect(again.appUpdates.screen == nil)
    }

    @Test func aVersionThatDidNotStartIsNotOfferedAgain() async throws {
        try test.endUpdate(UpdateOutcome(result: .undone, from: "0.4", update: next, reason: "it ended right away"))
        await model.refresh()
        await model.lookForUpdate()
        #expect(model.offeredUpdate == nil && model.appUpdates.found == next)
        // Asking for it still shows it, and a newer one is offered.
        model.closeUpdate()
        model.checkForUpdates()
        try await eventually("the offer") { model.appUpdates.screen == .offer(next) }
        let fixed = AppUpdate(version: "0.6", commit: String(repeating: "6", count: 40), news: [])
        updates.set(.update(fixed))
        await model.lookForUpdate()
        #expect(model.offeredUpdate == fixed)
    }
}
