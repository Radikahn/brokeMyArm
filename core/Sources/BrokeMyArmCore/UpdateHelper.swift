import Foundation

/// The running copies of an app. Tests replace it.
public protocol AppControl: Sendable {
    /// All processes of the app in this folder, except our own.
    func processes(of app: URL) -> [Int32]
    /// Asks it to quit, as from its menu.
    func quit(_ process: Int32)
    func end(_ process: Int32)
    func open(_ app: URL, inFront: Bool) async throws
}

extension AppControl {
    public func end(_ process: Int32) { kill(process, SIGKILL) }
    public func open(_ app: URL, inFront: Bool) async throws { try await MacOpener.open(app, inFront: inFront) }

    public func processes(of app: URL) -> [Int32] {
        guard let real = realpath(app.appending(path: "Contents/MacOS/BrokeMyArm").path, nil) else { return [] }
        defer { free(real) }
        let program = String(cString: real)
        let size = Int(proc_listallpids(nil, 0))
        var all = [Int32](repeating: 0, count: size + 64)
        let count = Int(proc_listallpids(&all, Int32(all.count * MemoryLayout<Int32>.size)))
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return all.prefix(max(0, min(count, all.count))).filter { process in
            guard process > 0, process != getpid() else { return false }
            let length = Int(proc_pidpath(process, &buffer, UInt32(buffer.count)))
            return length > 0 && String(decoding: buffer.prefix(length), as: UTF8.self) == program
        }
    }
}

/// The last step of an update: waits until the app has quit, swaps it for the new
/// version, opens that, and undoes it all if that one doesn't start.
///
/// The app runs this in a process of its own, instead of showing its windows, when it's
/// started with `argument`.
public struct UpdateHelper: Sendable {
    public static let argument = "--finish-update"

    let updater: Updater
    let control: any AppControl
    /// How long the app may take to quit, and the new one to start.
    var quitLimit = Duration.seconds(20), startLimit = Duration.seconds(60)
    /// How long the new one has to stay open, to count as started.
    var trial = Duration.seconds(3)

    public init(_ updater: Updater, control: any AppControl) {
        self.updater = updater
        self.control = control
    }

    private struct Problem: Error {
        let reason: String
        var running: [String]?
    }

    public func run() async {
        // Whoever waits for the outcome looks at this lock now and then, for a moment.
        var held = updater.helperLock.take()
        for _ in 0..<50 where held == nil {
            try? await Task.sleep(for: .milliseconds(20))
            held = updater.helperLock.take()
        }
        guard let mine = held else { return }
        defer { mine.release() }
        guard let plan = updater.read(UpdatePlan.self, from: updater.planFile), plan.app.path == updater.app?.path, updater.lastOutcome?.id != plan.id else { return }
        // Whoever asked for this lets go of it at about the same time.
        var work = updater.workLock.take()
        for _ in 0..<50 where work == nil {
            try? await Task.sleep(for: .milliseconds(100))
            work = updater.workLock.take()
        }
        defer { work?.release() }
        try? FileManager.default.removeItem(at: updater.lifeSignFile)

        var hasQuit = false
        do {
            guard work != nil else { throw Problem(reason: "another window or command is busy with an update") }
            let asksForPermissions = try await swap(plan, hasQuit: &hasQuit)
            finish(plan, .installed, asksForPermissions: asksForPermissions)
        } catch {
            finish(plan, .failed, problem(from: error))
            if hasQuit { try? await control.open(plan.app, inFront: plan.inFront) }
        }
    }

    private func problem(from error: any Error) -> Problem {
        if let problem = error as? Problem { return problem }
        // The outcome's message puts the same words around the reason once more.
        if case CoreError.updateFailed(let reason) = error { return Problem(reason: reason) }
        return Problem(reason: (error as? CoreError)?.description ?? error.localizedDescription)
    }

    private func finish(_ plan: UpdatePlan, _ result: UpdateOutcome.Result, _ problem: Problem? = nil, asksForPermissions: Bool = false) {
        guard updater.lastOutcome?.id != plan.id else { return }
        try? updater.write(UpdateOutcome(id: plan.id, result: result, from: plan.from, update: plan.update, reason: problem?.reason, running: problem?.running,
                                         asksForPermissions: asksForPermissions), to: updater.outcomeFile)
    }

    /// Everything that can fail comes before the swap, and that is one step for the disk.
    private func swap(_ plan: UpdatePlan, hasQuit: inout Bool) async throws -> Bool {
        let files = FileManager.default
        guard let old = InstalledApp(url: plan.app) else { throw Problem(reason: "there is no BrokeMyArm at \(plan.app.path)") }
        // On the same disk and with nothing in between, so that it can change places.
        let folder = plan.app.deletingLastPathComponent(), prefix = ".BrokeMyArm-update-"
        for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(prefix) { try? files.removeItem(at: folder.appending(path: name)) }
        let other = folder.appending(path: "\(prefix)\(plan.id.uuidString).app", directoryHint: .isDirectory)
        defer { try? files.removeItem(at: other) }
        try files.copyItem(at: updater.ready, to: other)
        try await updater.check(other, is: plan.update)
        var asksForPermissions = true
        if let new = InstalledApp(url: other) { asksForPermissions = await !old.isSameToMacOS(as: new) }

        try requireQuiet()
        let running = control.processes(of: plan.app)
        // Asked again now and then: a sheet keeps the app open until it has noticed the update.
        var asked: ContinuousClock.Instant?
        guard await isOver(quitLimit, {
            let left = control.processes(of: plan.app)
            if !left.isEmpty, asked.map({ .now - $0 >= .seconds(1) }) ?? true {
                for process in left { control.quit(process) }
                asked = .now
            }
            return left.isEmpty
        }) else {
            throw Problem(reason: "BrokeMyArm didn't quit. It may still be adding or moving a game, or installing an engine")
        }
        hasQuit = !running.isEmpty
        // A game can start until the app has quit.
        try requireQuiet()

        try exchange(plan.app, other)
        do {
            try await start(plan)
        } catch {
            let problem = error as? Problem ?? Problem(reason: error.localizedDescription)
            for process in control.processes(of: plan.app) { control.end(process) }
            _ = await isOver(.seconds(5)) { control.processes(of: plan.app).isEmpty }
            try exchange(plan.app, other)
            // Not offered again as if it were ready to use.
            try? files.removeItem(at: updater.ready)
            finish(plan, .undone, problem)
            hasQuit = true
            throw problem
        }
        try? files.removeItem(at: updater.ready)
        keep(other, old.version)
        return asksForPermissions
    }

    private func requireQuiet() throws {
        let running = try updater.whatRuns()
        guard running.isEmpty else { throw Problem(reason: "something runs in a bottle", running: running) }
    }

    private func exchange(_ app: URL, _ other: URL) throws {
        guard renamex_np(other.path, app.path, UInt32(RENAME_SWAP)) == 0 else { throw Problem(reason: "macOS didn't let the app be replaced (\(posixReason()))") }
    }

    private func start(_ plan: UpdatePlan) async throws {
        try await control.open(plan.app, inFront: plan.inFront)
        guard await isOver(.seconds(15), { !control.processes(of: plan.app).isEmpty || sign(plan) != nil }) else { throw Problem(reason: "it ended right away") }
        let hasEnded = { control.processes(of: plan.app).isEmpty }
        guard await isOver(startLimit, { sign(plan) != nil || hasEnded() }), let sign = sign(plan) else {
            throw Problem(reason: hasEnded() ? "it ended right away" : "it didn't get as far as showing the library")
        }
        guard await !isOver(trial, { !sign.process.isAlive }) else { throw Problem(reason: "it ended after a moment") }
    }

    private func sign(_ plan: UpdatePlan) -> LifeSign? {
        updater.read(LifeSign.self, from: updater.lifeSignFile).flatMap { $0.commit == plan.update.commit ? $0 : nil }
    }

    /// Keeps the replaced version, and only that one.
    private func keep(_ old: URL, _ version: String) {
        let files = FileManager.default
        try? files.removeItem(at: updater.previous)
        try? files.createDirectory(at: updater.previous, withIntermediateDirectories: true)
        try? files.moveItem(at: old, to: updater.previous.appending(path: "BrokeMyArm \(version)", directoryHint: .isDirectory))
    }

    private func isOver(_ limit: Duration, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }
}
