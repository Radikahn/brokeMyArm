import BrokeMyArmTestSupport
@testable import BrokeMyArmCore
import Foundation
import Synchronization
import Testing

/// Stands in for macOS, which opens and quits apps.
private final class FakeControl: AppControl {
    struct State {
        var running: Set<Int32> = []
        var opened: [String] = []
        var quits = true
        /// By version: what a new process does. Without an entry it works.
        var behaviour: [String: Behaviour] = [:]
        var afterQuit: @Sendable () -> Void = {}
    }
    enum Behaviour { case works, endsAtOnce, hangs, doesNotOpen }
    let state = Mutex(State())
    let updater: Updater
    init(_ updater: Updater, running: Set<Int32> = [100]) {
        self.updater = updater
        state.withLock { $0.running = running }
    }

    func processes(of app: URL) -> [Int32] { state.withLock { Array($0.running) } }
    func quit(_ process: Int32) {
        state.withLock { state in
            guard state.quits else { return }
            state.running.remove(process)
            state.afterQuit()
        }
    }
    func end(_ process: Int32) { _ = state.withLock { $0.running.remove(process) } }
    func open(_ app: URL, inFront: Bool) async throws {
        let installed = try #require(InstalledApp(url: app))
        let behaviour = state.withLock { state in
            state.opened.append(installed.version)
            return state.behaviour[installed.version] ?? .works
        }
        switch behaviour {
        case .doesNotOpen: throw CoreError.appNotOpened(reason: "it's damaged")
        case .endsAtOnce:
            try updater.write(LifeSign(process: try #require(ProcessIdentity(pid: getpid())), commit: "another"), to: updater.lifeSignFile)
            state.withLock { $0.running = [200] }
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                state.withLock { $0.running = [] }
            }
        case .hangs: state.withLock { $0.running = [200] }
        case .works:
            state.withLock { $0.running = [200] }
            try updater.write(LifeSign(process: try #require(ProcessIdentity(pid: getpid())), commit: installed.commit), to: updater.lifeSignFile)
        }
    }
}

struct UpdateTests {
    let repo: PretendRepo
    let test: TestWorkspace
    let app: URL
    private let control: FakeControl
    let updater: Updater

    init() throws {
        repo = try PretendRepo()
        let folder = TemporaryDirectory()
        app = try repo.install(in: folder.path("Applications"))
        test = try TestWorkspace(app: app)
        var updater = test.workspace.updater
        let control = FakeControl(updater)
        updater.startHelper = { [folder] updater in
            var helper = UpdateHelper(updater, control: control)
            helper.quitLimit = .milliseconds(500)
            helper.startLimit = .seconds(1)
            helper.trial = .milliseconds(100)
            let copy = helper
            Task { await copy.run(); _ = folder }
        }
        self.updater = updater
        self.control = control
    }

    private var installed: String? { InstalledApp(url: app)?.version }
    private func newest() async throws -> AppUpdate { try #require(try await updater.check()) }
    /// What is beside the app after an update.
    private var besides: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: app.deletingLastPathComponent().path)) ?? []).sorted() }

    // MARK: Is there something new

    @Test func nothingNew() async throws {
        #expect(try await updater.check() == nil)
        // A document is no update, and neither is a test.
        try repo.change("docs/PLAN.md", "Another plan")
        try repo.change("core/Tests/SomeTests.swift", "// a test")
        #expect(try await updater.check() == nil)
    }

    @Test func saysWhatItBrings() async throws {
        try repo.release("0.5", news: ["Games start faster.", "A new launcher works."])
        try repo.release("0.6", news: ["You can play with friends."])
        #expect(try await updater.check() == AppUpdate(version: "0.6", commit: repo.newest, news: ["You can play with friends.", "Games start faster.", "A new launcher works."]))
        // Something in the app changed, and nobody wrote about it.
        try repo.change("core/Sources/BrokeMyArmCore/Thing.swift", "// better")
        #expect(try await updater.check()?.news.count == 3)
    }

    @Test func changesWithoutNews() async throws {
        try repo.change("core/Sources/BrokeMyArmCore/Thing.swift", "// better")
        #expect(try await updater.check() == AppUpdate(version: "0.4", commit: repo.newest, news: []))
    }

    /// Built from a branch that `main` doesn't have yet, but that has all of `main`.
    @Test func anAppAheadOfMain() async throws {
        let main = try repo.newest
        try repo.change("core/Sources/BrokeMyArmCore/Thing.swift", "// better")
        _ = try repo.install(in: app.deletingLastPathComponent())
        _ = try await updater.check()
        try repo.git("reset", "-q", "--hard", main)
        #expect(try await updater.check() == nil)
    }

    /// The same, but `main` went on without that branch.
    @Test func neverAnOlderVersion() async throws {
        let main = try repo.newest
        try repo.release("0.10", news: [])
        _ = try repo.install(in: app.deletingLastPathComponent())
        try repo.git("reset", "-q", "--hard", main)
        try repo.release("0.9", news: [])
        #expect(try await updater.check() == nil)
        try repo.release("0.11", news: [])
        #expect(try await updater.check()?.version == "0.11")
    }

    @Test func offline() async throws {
        let source = "https://localhost:1/repo.git"
        try setSource(source)
        await #expect(throws: CoreError.updateOffline) { try await updater.check() }
        // And with a clone from before.
        try setSource(repo.url.path)
        _ = try await updater.check()
        try repo.git("config", "remote.origin.url", source, in: updater.directory.appending(path: "source"))
        try setSource(source)
        await #expect(throws: CoreError.updateOffline) { try await updater.check() }
        #expect(FileManager.default.fileExists(atPath: updater.directory.appending(path: "source").path))
    }

    private func setSource(_ source: String) throws {
        let file = app.appending(path: "Contents/Info.plist")
        var info = try #require(InstalledApp.information(file))
        info["BMASource"] = source
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: file)
    }

    @Test func aDamagedCloneIsMadeAgain() async throws {
        _ = try await updater.check()
        try FileManager.default.removeItem(at: updater.directory.appending(path: "source/.git/objects"))
        try repo.release("0.5", news: [])
        #expect(try await newest().version == "0.5")
    }

    /// With such a repo, Git once started one fetch inside the other until the Mac ran out
    /// of processes.
    @Test func aRepoWithoutHistory() async throws {
        try repo.release("0.5", news: ["Games start faster."])
        try repo.forgetHistory()
        let update = try await newest()
        #expect(update.version == "0.5" && update.news == ["Games start faster."])
        #expect(try await updater.install(update, inFront: false).result == .installed)
    }

    @Test func programsThatCannotBeUpdated() async throws {
        func isUnavailable(_ updater: Updater) async -> Bool {
            do { _ = try await updater.check() } catch CoreError.updateUnavailable { return true } catch {}
            return false
        }
        #expect(await isUnavailable(try TestWorkspace().workspace.updater))
        #expect(await isUnavailable(try TestWorkspace(app: test.directory.path("nothing.app")).workspace.updater))
        try setSource("")
        #expect(await isUnavailable(updater))
        // With another library it couldn't see the games that run in the app's.
        #expect(Updater.app(environment: ["BMA_BOTTLES": "/tmp/x"]) == nil)
        #expect(Updater.app(environment: ["BMA_BOTTLES": "/tmp/x", "BMA_APP": app.path])?.path == app.path)
    }

    // MARK: Installing

    @Test func fromOneVersionToTheNextAndOn() async throws {
        let steps = Mutex<[UpdateProgress]>([])
        for version in ["0.5", "0.6"] {
            try repo.release(version, news: ["News of \(version)."])
            let update = try await newest()
            #expect(update.news == ["News of \(version)."] && !updater.isReady(update))
            let outcome = try await updater.install(update, inFront: true) { step in steps.withLock { $0.append(step) } }
            #expect(outcome.result == .installed && outcome.update == update && installed == version && besides == ["BrokeMyArm.app"])
            #expect(updater.lastOutcome == outcome && !outcome.isSeen)
            #expect(try await updater.check() == nil)
        }
        #expect(control.state.withLock { $0.opened } == ["0.5", "0.6"])
        // The one before stays, and isn't an app that macOS could open by mistake.
        #expect(try FileManager.default.contentsOfDirectory(atPath: updater.previous.path) == ["BrokeMyArm 0.5"])
        #expect(!FileManager.default.fileExists(atPath: updater.ready.path))
        let seen = steps.withLock { $0 }
        #expect(seen.first == .getting && seen.contains(.building(0)) && seen.contains(.checking) && seen.last == .installing)
        #expect(seen.map(\.fraction).prefix(seen.count / 2) == seen.map(\.fraction).prefix(seen.count / 2).sorted()[...])
        updater.markSeen(try #require(updater.lastOutcome))
        #expect(updater.lastOutcome?.isSeen == true)
    }

    /// Signed ad hoc, so macOS takes each build for another app. The same happens when the
    /// certificate is lost. It still updates.
    @Test func anotherSignatureIsNoObstacle() async throws {
        try repo.release("0.5", news: [])
        #expect(try await updater.install(newest(), inFront: false).asksForPermissions)
        #expect(installed == "0.5")
    }

    @Test func sourceThatDoesNotBuild() async throws {
        try repo.change("app/mistake", "cannot find 'x' in scope")
        try repo.release("0.5", news: [])
        let update = try await newest()
        await #expect {
            _ = try await updater.install(update, inFront: true)
        } throws: {
            guard case CoreError.updateFailed(let reason) = $0 else { return false }
            return reason.contains("mistake in it") && reason.contains("app/Main.swift:1:1: error: cannot find 'x'") && !reason.contains(updater.directory.path)
        }
        #expect(installed == "0.4" && control.state.withLock { $0.running == [100] && $0.opened.isEmpty })
        // Fixed since.
        try repo.git("rm", "-q", "app/mistake")
        try repo.release("0.5.1", news: [])
        #expect(try await updater.install(newest(), inFront: true).update.version == "0.5.1")
    }

    /// Such as a full disk. Nobody should think that waiting for a newer version helps.
    @Test func aBuildThatFailsBecauseOfThisMac() async throws {
        try repo.change("app/build.sh", "#!/bin/bash\necho 'error: No space left on device'; exit 1\n")
        let update = try await newest()
        await #expect { _ = try await updater.install(update, inFront: true) } throws: {
            guard case CoreError.updateFailed(let reason) = $0 else { return false }
            return reason.contains("couldn't be built on this Mac (error: No space left on device)") && !reason.contains("mistake in it")
        }
        #expect(installed == "0.4")
    }

    @Test func anAppThatIsNotWhatItSays() async throws {
        try repo.change("app/lies", "")
        try repo.release("0.5", news: [])
        let update = try await newest()
        await #expect(throws: CoreError.updateFailed(reason: "something is wrong with the new version: it doesn't run on this Mac")) { try await updater.install(update, inFront: true) }
        #expect(installed == "0.4" && !updater.isReady(update))
    }

    @Test func aChangedFileIsNoticed() async throws {
        #expect(await (try #require(InstalledApp(url: app))).damage() == nil)
        try Data("- Something else".utf8).write(to: app.appending(path: "Contents/Resources/WhatsNew.md"))
        #expect(await (try #require(InstalledApp(url: app))).damage() != nil)
    }

    @Test(arguments: [FakeControl.Behaviour.endsAtOnce, .hangs, .doesNotOpen])
    private func theOldOneComesBack(behaviour: FakeControl.Behaviour) async throws {
        try repo.release("0.5", news: [])
        let update = try await newest()
        control.state.withLock { $0.behaviour["0.5"] = behaviour }
        await #expect { _ = try await updater.install(update, inFront: true) } throws: {
            if case CoreError.updateUndone("0.5", _) = $0 { true } else { false }
        }
        #expect(updater.lastOutcome?.result == .undone && installed == "0.4")
        for _ in 0..<100 where control.state.withLock({ $0.opened.count }) < 2 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(control.state.withLock { $0.opened == ["0.5", "0.4"] })
        // The helper tidies up after it has said how it went.
        for _ in 0..<100 where updater.isInstalling { try await Task.sleep(for: .milliseconds(20)) }
        #expect(besides == ["BrokeMyArm.app"])
        // The next one works.
        try repo.release("0.6", news: [])
        #expect(try await updater.install(newest(), inFront: true).update.version == "0.6")
    }

    @Test func waitsForAGame() async throws {
        let bottle = try await test.bottles.create(name: "Playing")
        try repo.release("0.5", news: [])
        let update = try await newest()
        #expect(try updater.whatRuns().isEmpty)
        test.wine.state.withLock { _ = $0.servers.insert(bottle.paths.prefix.path) }
        await #expect(throws: CoreError.updateWaits(running: ["Playing"])) { try await updater.install(update, inFront: true) }
        #expect(!updater.isReady(update))
        test.wine.state.withLock { $0.servers = [] }
        #expect(try await updater.install(update, inFront: true).result == .installed)
    }

    @Test func aLibraryThatCannotBeReadIsNoQuietMac() async throws {
        _ = try await test.bottles.create(name: "Playing")
        try repo.release("0.5", news: [])
        let update = try await newest(), library = test.bottles.directory.path
        chmod(library, 0)
        defer { chmod(library, 0o700) }
        #expect(throws: CoreError.self) { try updater.whatRuns() }
        await #expect { _ = try await updater.install(update, inFront: true) } throws: {
            if case CoreError.updateFailed(let reason) = $0 { reason.contains("library can't be read") } else { false }
        }
        #expect(installed == "0.4" && !updater.isReady(update))
    }

    /// The game starts at the last moment, when the app has quit already.
    @Test func aGameThatStartsMeanwhile() async throws {
        let bottle = try await test.bottles.create(name: "Playing")
        try repo.release("0.5", news: [])
        let update = try await newest(), wine = test.wine
        control.state.withLock { $0.afterQuit = { wine.state.withLock { _ = $0.servers.insert(bottle.paths.prefix.path) } } }
        await #expect(throws: CoreError.updateWaits(running: ["Playing"])) { try await updater.install(update, inFront: true) }
        #expect(installed == "0.4" && updater.isReady(update))
        for _ in 0..<100 where updater.isInstalling { try await Task.sleep(for: .milliseconds(20)) }
        #expect(control.state.withLock { $0.opened } == ["0.4"])
        // It's built already, so now it takes seconds.
        control.state.withLock { $0.afterQuit = {} }
        wine.state.withLock { $0.servers = [] }
        let steps = Mutex<[UpdateProgress]>([])
        _ = try await updater.install(update, inFront: true) { step in steps.withLock { $0.append(step) } }
        #expect(installed == "0.5" && steps.withLock { $0 } == [.installing])
    }

    /// The library can't be read any more when the app has quit already.
    @Test func saysOnceThatItWasNotUpdated() async throws {
        _ = try await test.bottles.create(name: "Playing")
        try repo.release("0.5", news: [])
        let update = try await newest(), library = test.bottles.directory.path
        defer { chmod(library, 0o700) }
        control.state.withLock { $0.afterQuit = { chmod(library, 0) } }
        await #expect { _ = try await updater.install(update, inFront: true) } throws: {
            let said = ($0 as? CoreError)?.description ?? ""
            return said.contains("library can't be read") && said.components(separatedBy: "wasn't updated").count == 2
        }
        #expect(installed == "0.4")
    }

    /// The app looks right after it starts, and `bma update` in that moment has to wait for it.
    @Test func waitsForSomebodyWhoOnlyLooks() async throws {
        try repo.release("0.5", news: [])
        try FileManager.default.createDirectory(at: updater.directory, withIntermediateDirectories: true)
        let held = try #require(updater.workLock.take())
        var impatient = updater
        impatient.patience = .milliseconds(200)
        await #expect(throws: CoreError.self) { _ = try await impatient.check() }
        let release = Task { try await Task.sleep(for: .milliseconds(300)); held.release() }
        #expect(try await updater.check()?.version == "0.5")
        try await release.value

        // Who replaces the app is not waited for.
        let helper = try #require(updater.helperLock.take())
        defer { helper.release() }
        let start = ContinuousClock.now
        await #expect(throws: CoreError.self) { _ = try await updater.check() }
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func anAppThatStaysOpen() async throws {
        try repo.release("0.5", news: [])
        let update = try await newest()
        control.state.withLock { $0.quits = false }
        await #expect { _ = try await updater.install(update, inFront: true) } throws: {
            if case CoreError.updateFailed(let reason) = $0 { reason.contains("didn't quit") } else { false }
        }
        #expect(installed == "0.4" && besides == ["BrokeMyArm.app"] && control.state.withLock { $0.running == [100] && $0.opened.isEmpty })
    }

    @Test func oneAtATime() async throws {
        try repo.release("0.5", news: [])
        let update = try await newest()
        let lock = try #require(updater.workLock.take())
        await #expect { _ = try await updater.install(update, inFront: true) } throws: {
            if case CoreError.updateFailed(let reason) = $0 { reason.contains("busy with an update") } else { false }
        }
        lock.release()
        #expect(!updater.workLock.isHeld)
    }

    @Test func cancelling() async throws {
        try repo.change("app/build.sh", "#!/bin/bash\necho $$ > \"$1.pid\"; /bin/sleep 30 & echo $! >> \"$1.pid\"; wait\n")
        let update = try await newest(), pids = updater.directory.appending(path: "build.pid")
        let work = Task { try await updater.install(update, inFront: true) }
        func read() -> [Int32] { ((try? String(contentsOf: pids, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { Int32($0) } }
        for _ in 0..<250 where read().count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        let started = ContinuousClock.now
        work.cancel()
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(ContinuousClock.now - started < .seconds(5) && read().count == 2 && read().allSatisfy { ProcessIdentity(pid: $0) == nil })
        #expect(installed == "0.4" && !updater.workLock.isHeld)
    }

    // MARK: The repo's own files

    /// The list that an update shows comes from this file.
    @Test func whatsNewIsReadable() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../app/bundle").standardizedFileURL
        let text = try String(contentsOf: folder.appending(path: "WhatsNew.md"), encoding: .utf8)
        let news = InstalledApp.news(text), version = try #require(InstalledApp.information(folder.appending(path: "Info.plist"))?["CFBundleShortVersionString"] as? String)
        #expect(text.contains("\n## \(version)\n") && Set(news).count == news.count)
        for line in news { #expect(line.hasSuffix(".") && line.count <= 140, "\(line)") }
    }
}
