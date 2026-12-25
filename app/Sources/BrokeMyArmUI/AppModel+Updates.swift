import AppKit
import BrokeMyArmCore
import Observation

/// What the window about updates shows.
public enum UpdateScreen: Equatable, Sendable {
    /// After "Check for Updates…", while it looks.
    case looking
    /// With the version that is installed.
    case upToDate(String)
    case offer(AppUpdate)
    case installing(AppUpdate, UpdateProgress)
    /// `update` is there if it can be tried again without looking first.
    case failed(title: String, message: String, update: AppUpdate?)
    /// How the last update ended, shown once after the app started again.
    case finished(UpdateOutcome)
}

/// New versions of the app. See `Updater` in `core/`, which does the work.
@MainActor @Observable
public final class UpdatesModel {
    /// The newest version, if this app doesn't have it. Nil also when nobody could look.
    public internal(set) var found: AppUpdate?
    /// What the update window shows. Nil while it's closed.
    public var screen: UpdateScreen?
    /// The version that is installed, once somebody looked.
    public internal(set) var version: String?
    /// What runs in bottles, which an update waits for.
    public internal(set) var running: [String] = []
    /// Whether the library can't be read, so that nobody can tell what runs.
    var isUnsure = false
    /// A version that didn't start the last time, which the library doesn't offer again.
    var failedCommit: String?
    @ObservationIgnored var lookup: Task<AppUpdate?, any Error>?
    @ObservationIgnored var installation: Task<Void, Never>?
    @ObservationIgnored var periodic: Task<Void, Never>?
    /// How often it looks by itself, and how soon again after it couldn't. Tests can't wait.
    @ObservationIgnored var interval = Duration.seconds(4 * 3600)
    @ObservationIgnored var retry = Duration.seconds(300)
    /// How long it is until it looks by itself again, as the last look left it.
    @ObservationIgnored var nextLook = Duration.zero
}

extension AppModel {
    private var updater: Updater { workspace.updater }

    /// What the library offers, quietly.
    public var offeredUpdate: AppUpdate? { appUpdates.found.flatMap { $0.commit == appUpdates.failedCommit ? nil : $0 } }

    /// Why the app can't be replaced now, in a sentence. Nil if it can.
    public var updateBlocker: String? {
        if additions.contains(where: { $0.error == nil }) { return "A game or bottle is still being made. Update once it's done." }
        if !moves.isEmpty { return "A game is still being moved. Update once it's done." }
        if engineList.task != nil { return "An engine is still being installed. Update once it's done." }
        if appUpdates.isUnsure { return "The library can't be read, so it can't be seen whether a game is running." }
        return appUpdates.running.isEmpty ? nil : "Quit \(appUpdates.running.formatted(.list(type: .and))) first. Then you can update."
    }

    /// Looks by itself, now and every few hours.
    func startLookingForUpdates() {
        guard appUpdates.periodic == nil else { return }
        appUpdates.periodic = Task { [weak self] in
            while !Task.isCancelled {
                await self?.lookForUpdate()
                guard let updates = self?.appUpdates else { return }
                try? await Task.sleep(for: updates.nextLook)
            }
        }
    }

    /// Looks for a new version and says nothing if that fails, such as without internet or
    /// right after an update, while its last step still runs. Returns whether it could look.
    @discardableResult
    public func lookForUpdate() async -> Bool {
        appUpdates.nextLook = appUpdates.retry
        guard appUpdates.installation == nil else { return false }
        do {
            appUpdates.found = try await newestVersion()
        } catch CoreError.updateUnavailable {
            // Such as a version that needs a newer macOS: that doesn't change in minutes.
            appUpdates.nextLook = appUpdates.interval
            return false
        } catch {
            return false
        }
        appUpdates.nextLook = appUpdates.interval
        appUpdates.version = updater.installed?.version
        await readWhatRuns()
        return true
    }

    /// Two looks at once would get in each other's way, so they share one.
    private func newestVersion() async throws -> AppUpdate? {
        if let lookup = appUpdates.lookup { return try await lookup.value }
        let updater = updater
        let lookup = Task { try await updater.check() }
        appUpdates.lookup = lookup
        defer { appUpdates.lookup = nil }
        return try await lookup.value
    }

    /// From the menu: looks and shows what there is, also when there's nothing new.
    public func checkForUpdates() {
        // While it installs, the window shows that.
        guard appUpdates.installation == nil, appUpdates.screen != .looking else { return }
        appUpdates.screen = .looking
        Task {
            do {
                let update = try await newestVersion()
                appUpdates.found = update
                appUpdates.version = updater.installed?.version
                await readWhatRuns()
                // Somebody may have closed the window meanwhile.
                guard appUpdates.screen == .looking else { return }
                appUpdates.screen = update.map(UpdateScreen.offer) ?? .upToDate(appUpdates.version ?? AppVersion.running)
            } catch {
                guard appUpdates.screen == .looking else { return }
                appUpdates.screen = .failed(title: "BrokeMyArm couldn't look for a new version", message: Self.message(of: error), update: nil)
            }
        }
    }

    /// Shows what the offered version brings.
    public func showUpdate() {
        if appUpdates.installation == nil, let found = appUpdates.found { appUpdates.screen = .offer(found) }
    }

    /// Only ever after a click. The app quits and opens again, unless something goes wrong.
    public func installUpdate(_ update: AppUpdate) {
        guard appUpdates.installation == nil else { return }
        appUpdates.screen = .installing(update, .downloading(0))
        let updater = updater
        appUpdates.installation = Task {
            defer { appUpdates.installation = nil }
            await finishSaving()
            _ = try? await appUpdates.lookup?.value
            await readWhatRuns()
            guard updateBlocker == nil else {
                appUpdates.screen = .offer(update)
                return
            }
            do {
                let outcome = try await updater.install(update, inFront: true) { step in
                    Task { @MainActor in self.show(step, of: update) }
                }
                updater.markSeen(outcome)
                appUpdates.found = nil
                appUpdates.screen = .finished(outcome)
            } catch is CancellationError {
                appUpdates.screen = .offer(update)
            } catch {
                // What the helper wrote down has been said now.
                if let outcome = updater.lastOutcome, outcome.update == update { updater.markSeen(outcome) }
                noteFailedUpdates()
                await readWhatRuns()
                appUpdates.screen = .failed(title: "BrokeMyArm wasn't updated", message: Self.message(of: error), update: update)
            }
        }
    }

    private func show(_ step: UpdateProgress, of update: AppUpdate) {
        // Steps can arrive out of order, and a late one mustn't bring the window back.
        guard case .installing(_, let now) = appUpdates.screen, step.fraction >= now.fraction else { return }
        appUpdates.screen = .installing(update, step)
    }

    /// Stops it, which works until the app restarts.
    public func cancelUpdate() { appUpdates.installation?.cancel() }

    /// Waits for the installation to end. For tests.
    func finishUpdating() async { await appUpdates.installation?.value }

    public func closeUpdate() {
        // While it installs, the window stays: closing only hides it.
        if appUpdates.installation == nil { appUpdates.screen = nil }
    }

    private func readWhatRuns() async {
        let updater = updater
        let running = appUpdates.found == nil ? [] : await Task.detached { try? updater.whatRuns() }.value
        if (running == nil) != appUpdates.isUnsure { appUpdates.isUnsure = running == nil }
        if (running ?? []) != appUpdates.running { appUpdates.running = running ?? [] }
    }

    private func noteFailedUpdates() {
        let outcome = updater.lastOutcome
        let failed = outcome?.result == .undone ? outcome?.update.commit : nil
        if failed != appUpdates.failedCommit { appUpdates.failedCommit = failed }
    }

    /// With everything else that is read every second.
    func noticeUpdates() async {
        // An assistant or `bma` may be updating, and then the app has to quit when asked,
        // also with a sheet open.
        if updater.isInstalling {
            for window in NSApp?.windows ?? [] { window.preventsApplicationTerminationWhenModal = false }
        }
        noteFailedUpdates()
        if appUpdates.found != nil { await readWhatRuns() }
        // The last step of an update writes this a few seconds after the new app started.
        guard appUpdates.installation == nil, let outcome = updater.lastOutcome, !outcome.isSeen else { return }
        updater.markSeen(outcome)
        if outcome.result == .installed { appUpdates.found = nil }
        appUpdates.screen = .finished(outcome)
    }

    private static func message(of error: any Error) -> String { (error as? CoreError)?.description ?? error.localizedDescription }
}
