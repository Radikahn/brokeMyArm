import Foundation

/// How an update ended. In a file, because the app that asked for it has quit by then.
public struct UpdateOutcome: Codable, Hashable, Sendable {
    public enum Result: String, Codable, Sendable {
        case installed
        /// The old app stayed where it was.
        case failed
        /// The new one was there and didn't start, so the old one is back.
        case undone
    }

    public let id: UUID
    public let result: Result
    /// What was there before.
    public let from: String
    public let update: AppUpdate
    /// What went wrong, without a period at the end.
    public var reason: String?
    /// What still ran in a bottle, if that was in the way.
    public var running: [String]?
    /// macOS takes the new app for another one, so it asks for permissions once more.
    public var asksForPermissions = false
    /// Whether the person has seen it in the app.
    public var isSeen = false

    public static let asksAgain = "macOS asks for permissions once more, such as for an external disk."

    public init(id: UUID = UUID(), result: Result, from: String, update: AppUpdate, reason: String? = nil, running: [String]? = nil, asksForPermissions: Bool = false) {
        (self.id, self.result, self.from, self.update, self.reason, self.running, self.asksForPermissions) = (id, result, from, update, reason, running, asksForPermissions)
    }

    /// For the person, however it ended.
    public var message: String {
        error?.description ?? "BrokeMyArm \(update.version) is installed." + (asksForPermissions ? " " + Self.asksAgain : "")
    }

    public var error: CoreError? {
        switch result {
        case .installed: nil
        case .failed: running.map { .updateWaits(running: $0) } ?? .updateFailed(reason: reason ?? "it stopped without saying why")
        case .undone: .updateUndone(version: update.version, reason: reason ?? "it stopped without saying why")
        }
    }
}

/// Replaces the app with a newer version.
///
/// The work before the last step happens beside the installed app. Then an `UpdateHelper`
/// swaps the two, because a program can't replace itself and open again.
public struct Updater: Sendable {
    /// The app to replace. Nil if this program isn't in one.
    let app: URL?
    let directory: URL
    let source: any UpdateSource
    let bottles: BottleStore
    /// What was installed when this program started.
    private let startedCommit: String?
    /// Starts the installed app as an `UpdateHelper`. Tests replace it.
    var startHelper: @Sendable (Updater) async throws -> Void = { try await $0.openHelper() }
    /// How long to wait for another look for a new version to end. Tests can't wait as long.
    var patience = Duration.seconds(10)

    init(app: URL?, directory: URL, source: any UpdateSource, bottles: BottleStore) {
        self.app = app
        self.directory = directory
        self.source = source
        self.bottles = bottles
        startedCommit = app.flatMap(InstalledApp.init)?.commit
    }

    /// Which app a program updates: the one that it's in.
    ///
    /// With a `BMA_BOTTLES` of its own, a program works on a different library than that
    /// app, and wouldn't see a game that runs in it. So then it only updates the app that
    /// `BMA_APP` names, as with `AppOpener`.
    static func app(environment: [String: String]) -> URL? {
        let app: URL? = if let named = environment["BMA_APP"], !named.isEmpty {
            URL(filePath: named, directoryHint: .isDirectory)
        } else {
            environment["BMA_BOTTLES"]?.isEmpty == false ? nil : InstalledApp.containing(Bundle.main.executableURL)
        }
        // The helper compares it, and may have got there by another path.
        guard let app, let real = realpath(app.path, nil) else { return app }
        defer { free(real) }
        return URL(filePath: String(cString: real), directoryHint: .isDirectory)
    }

    // MARK: Files

    var ready: URL { directory.appending(path: "ready/BrokeMyArm.app", directoryHint: .isDirectory) }
    /// The version to go back to by hand. It isn't called .app, or macOS could open it
    /// in place of the installed one.
    public var previous: URL { directory.appending(path: "previous", directoryHint: .isDirectory) }
    var planFile: URL { directory.appending(path: "plan.json") }
    var outcomeFile: URL { directory.appending(path: "outcome.json") }
    var lifeSignFile: URL { directory.appending(path: "started.json") }

    func write(_ value: some Encodable, to file: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
    }
    func read<Value: Decodable>(_ type: Value.Type, from file: URL) -> Value? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    /// Held by whoever gets or installs an update.
    var workLock: FileLock { FileLock(file: directory.appending(path: "work.lock")) }
    /// Held by the helper, so that others know that the app is about to be replaced.
    var helperLock: FileLock { FileLock(file: directory.appending(path: "helper.lock")) }

    // MARK: Looking

    /// The app as it is on the disk now. An update may have replaced it since this program started.
    public var installed: InstalledApp? { app.flatMap(InstalledApp.init) }

    /// Whether this program was replaced by an update and only has to start again.
    public var isOutdated: Bool { installed.map { $0.commit != startedCommit } ?? false }

    /// The newest version, or nil if there is nothing new. Needs the internet and takes
    /// a few seconds.
    @concurrent
    public func check() async throws -> AppUpdate? {
        let installed = try updatable()
        let lock = try await lockForWork()
        defer { lock.release() }
        return try await source.newest(for: installed, in: directory)
    }

    /// What an update has to wait for: games, launchers and whatever else runs in a bottle.
    /// Throws if nobody can tell.
    public func whatRuns() throws -> [String] {
        let listing: BottleStore.Listing
        do {
            listing = try bottles.list()
        } catch {
            let reason = (error as? CoreError)?.description ?? error.localizedDescription
            throw CoreError.updateFailed(reason: "it can't be seen whether a game is running, because the library can't be read (\(PlainText.clean(reason, limit: 300)))")
        }
        return listing.bottles.flatMap { bottle -> [String] in
            let activity = bottles.activity(bottle.id)
            guard activity.isRunning else { return [] }
            let games = bottles.runningGames(in: bottle, activity: activity)
            let names = bottle.settings.games.filter { games.contains($0.id) }.map(\.name)
            return names.isEmpty ? [bottle.name] : names
        } + listing.damaged.filter { bottles.activity($0.id).isRunning }.map { _ in "a bottle whose settings can't be read" }
    }

    /// Whether this version is built already, so that installing it takes only seconds.
    public func isReady(_ update: AppUpdate) -> Bool { InstalledApp(url: ready)?.commit == update.commit }

    /// How the last update ended.
    public var lastOutcome: UpdateOutcome? { read(UpdateOutcome.self, from: outcomeFile) }
    public func markSeen(_ outcome: UpdateOutcome) {
        guard var last = lastOutcome, last.id == outcome.id, !last.isSeen else { return }
        last.isSeen = true
        try? write(last, to: outcomeFile)
    }

    // MARK: Installing

    /// Gets the version, checks it, and has it take the place of the installed app, which
    /// quits and opens again. When the app itself calls this, it doesn't return on success.
    /// Cancelling works until the app restarts.
    ///
    /// Whatever goes wrong, the installed app stays or comes back.
    /// - Parameter inFront: Whether the new app comes to the front, as after a click in the old one.
    @concurrent
    public func install(_ update: AppUpdate, inFront: Bool, progress: @Sendable (UpdateProgress) -> Void = { _ in }) async throws -> UpdateOutcome {
        let installed = try updatable()
        // Before minutes of work. The helper looks again.
        try requireQuiet()
        let lock = try await lockForWork()
        do {
            defer { lock.release() }
            if !isReady(update) {
                let new = try await source.get(update, for: installed, in: directory, progress: progress)
                progress(.checking)
                try await check(new, is: update)
                try? FileManager.default.removeItem(at: ready)
                try FileManager.default.createDirectory(at: ready.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: new, to: ready)
            }
            try Task.checkCancellation()
            try requireQuiet()
        }
        progress(.installing)
        let plan = UpdatePlan(id: UUID(), app: installed.url, from: installed.version, update: update, inFront: inFront)
        try write(plan, to: planFile)
        try await startHelper(self)
        return try await outcome(of: plan)
    }

    private func requireQuiet() throws {
        let running = try whatRuns()
        guard running.isEmpty else { throw CoreError.updateWaits(running: running) }
    }

    /// The right to look for or make a new version. Somebody who only looks has it for a few
    /// seconds, such as the app right after it starts, so this waits a little. The helper's lock
    /// is another matter: it means that the app is being replaced.
    private func lockForWork() async throws -> FileLock.Held {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let end = ContinuousClock.now + patience
        while !helperLock.isHeld {
            if let lock = workLock.take() { return lock }
            guard ContinuousClock.now < end else { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw CoreError.updateFailed(reason: "another window or command is busy with an update. Try again in a few minutes")
    }

    /// The installed app, if it can be replaced at all.
    private func updatable() throws -> InstalledApp {
        guard let app else { throw CoreError.updateUnavailable(reason: "this isn't the app but a program on its own") }
        guard let installed = InstalledApp(url: app) else { throw CoreError.updateUnavailable(reason: "there is no BrokeMyArm at \(app.path)") }
        guard access(app.deletingLastPathComponent().path, W_OK) == 0, access(app.path, W_OK) == 0 else {
            throw CoreError.updateUnavailable(reason: "it's in a folder that this account can't change (\(app.deletingLastPathComponent().path))")
        }
        return installed
    }

    /// Whether what was made is what was wanted, and can run.
    func check(_ new: URL, is update: AppUpdate) async throws {
        func refuse(_ reason: String) -> CoreError { .updateFailed(reason: "something is wrong with the new version: \(reason)") }
        guard let app = InstalledApp(url: new) else { throw refuse("it isn't BrokeMyArm") }
        guard app.commit == update.commit, app.version == update.version else { throw refuse("it's another one than expected") }
        if let damage = await app.damage() { throw refuse("its files aren't as they were signed (\(damage))") }
        var said: [String] = []
        let status = try? await LineReader.run(app.tool, ["--version"], environment: [:]) { said.append($0) }
        guard status == .exited(0), said.last == update.version else { throw refuse("it doesn't run on this Mac") }
    }

    private func outcome(of plan: UpdatePlan) async throws -> UpdateOutcome {
        // The app needs time to quit and to start.
        let deadline = ContinuousClock.now + .seconds(180)
        var hasStarted = false, quietSince: ContinuousClock.Instant?
        while ContinuousClock.now < deadline {
            if let outcome = lastOutcome, outcome.id == plan.id {
                if let error = outcome.error { throw error }
                return outcome
            }
            if helperLock.isHeld {
                hasStarted = true
                quietSince = nil
            } else {
                let since = quietSince ?? .now
                quietSince = since
                // It writes the outcome before it lets go of the lock.
                if ContinuousClock.now - since > (hasStarted ? .seconds(2) : .seconds(20)) { break }
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw CoreError.updateFailed(reason: hasStarted ? "the last step stopped halfway" : "the last step didn't start")
    }

    /// Opens the installed app a second time, as the helper. Through macOS and not as our
    /// own child: that way it's BrokeMyArm that changes BrokeMyArm, also when an assistant
    /// or a terminal started this. macOS keeps other programs from changing an app.
    private func openHelper() async throws {
        guard let app else { return }
        do {
            try await MacOpener.open(app, hidden: true, inFront: false, arguments: [UpdateHelper.argument])
        } catch {
            throw CoreError.updateFailed(reason: "macOS didn't start the last step")
        }
    }

    // MARK: For the app

    /// The app calls this once it has read its engines and bottles: a new version that gets
    /// this far works. Without it, the helper brings the old version back. Call it before
    /// anything that may wait for a person, such as a look at another disk.
    public func reportStart() {
        guard helperLock.isHeld, let identity = ProcessIdentity(pid: getpid()) else { return }
        try? write(LifeSign(process: identity, commit: AppVersion.commit), to: lifeSignFile)
    }

    /// Whether the app is being replaced right now, and is asked to quit for that.
    public var isInstalling: Bool { helperLock.isHeld }
}

struct UpdatePlan: Codable, Hashable, Sendable {
    let id: UUID
    let app: URL
    let from: String
    let update: AppUpdate
    let inFront: Bool
}

struct LifeSign: Codable, Hashable, Sendable {
    let process: ProcessIdentity
    let commit: String?
}

/// Opens an app through macOS.
enum MacOpener {
    /// Always a new process, even if one runs already. Our own settings go along, so that
    /// tests stay in their folders.
    static func open(_ app: URL, hidden: Bool = false, inFront: Bool, arguments: [String] = []) async throws {
        var options = ["-n", "-a", app.path]
        if !inFront { options.append("-g") }
        if hidden { options.append("-j") }
        for (name, value) in ProcessInfo.processInfo.environment.sorted(by: { $0.key < $1.key }) where name.hasPrefix("BMA_") { options += ["--env", "\(name)=\(value)"] }
        if !arguments.isEmpty { options += ["--args"] + arguments }
        var said: [String] = []
        let status = try await LineReader.run(URL(filePath: "/usr/bin/open"), options, environment: [:]) { said.append($0) }
        guard status == .exited(0) else { throw CoreError.appNotOpened(reason: said.last.map { PlainText.clean($0, limit: 200) } ?? "macOS didn't say why") }
    }
}

/// A lock that ends with the process that holds it, however that ends.
struct FileLock: Sendable {
    let file: URL

    final class Held: Sendable {
        private let descriptor: Int32
        fileprivate init(_ descriptor: Int32) { self.descriptor = descriptor }
        func release() { flock(descriptor, LOCK_UN) }
        deinit { close(descriptor) }
    }

    /// Nil if somebody else has it.
    func take() -> Held? {
        let descriptor = open(file.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return nil
        }
        return Held(descriptor)
    }

    var isHeld: Bool {
        let descriptor = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        // Closing it ends the shared lock again.
        return flock(descriptor, LOCK_SH | LOCK_NB) != 0
    }
}
