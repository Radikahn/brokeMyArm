import Foundation
import Synchronization

/// Records how fast a game runs while someone plays it, from the frame times that
/// Metal's overlay writes into the log of the game, or of the launcher that started it.
/// Nothing is put into the game.
public struct SpeedRecorder: Sendable {
    public enum Target: Hashable, Sendable {
        case game(Game.ID)
        /// One that the bottle's launcher installed.
        case launcherGame(LauncherGame.ID)
    }

    public struct Options: Hashable, Sendable {
        /// How long after the game's first frame nothing counts yet: it loads.
        public var skip: Duration
        /// How long is recorded. Nil until the game closes.
        public var length: Duration?
        /// How long the game gets to show its first frame. A launcher may want a
        /// sign-in or update itself first.
        public var startTimeout: Duration

        public init(skip: Duration = .seconds(30), length: Duration? = .seconds(60), startTimeout: Duration = .seconds(600)) {
            self.skip = skip
            self.length = length
            self.startTimeout = startTimeout
        }
    }

    /// More than this used by other programs, in processor cores, and the numbers don't count.
    public static let mostOtherCores = 1.5

    public let runner: ProgramRunner
    let meter: any SystemMeter

    public init(runner: ProgramRunner, meter: any SystemMeter = MacMeter()) {
        self.runner = runner
        self.meter = meter
    }

    private var store: BottleStore { runner.store }

    /// Starts the game with recording on. The game has to be stopped, and for a
    /// launcher's game everything in its bottle: the launcher passes the setting on to
    /// what it starts, but one that already runs never got it. Stops nothing.
    @concurrent
    public func start(_ target: Target, in id: Bottle.ID) async throws -> RunningProgram {
        switch target {
        case .game(let gameID):
            let game = try store.game(gameID, in: id)
            if runner.isRunning(game, in: id, activity: store.activity(id)) {
                throw CoreError.speedNotRecorded(reason: "\(game.name) already runs. Only a game that starts now can be recorded, so close it first.")
            }
            return try await runner.launch(game: gameID, in: id, recordsSpeed: true)
        case .launcherGame(let game):
            // The bottle's server stays for a few seconds after the last program.
            let sessions = SessionTracker(servers: store.runtime.servers)
            if try await !sessions.waitUntilStopped(store.paths(id), timeout: .seconds(6)) {
                let name = try runner.launcher(in: id)?.name ?? "The launcher"
                throw CoreError.speedNotRecorded(reason: "something runs in this bottle, and \(name) can't pass the recording on to a game if it was "
                    + "already open. Quit \(name) and close what else runs there, then record again.")
            }
            return try await runner.play(game, withLauncherIn: id, recordsSpeed: true)
        }
    }

    /// Watches the game that `start` started until the time is up or it closes, and
    /// reports on it. It keeps running. `progress` gets a line about what goes on.
    /// The report is also kept, see `BottleStore.speedReport`.
    @concurrent
    public func report(on running: RunningProgram, _ target: Target, in id: Bottle.ID, options: Options = Options(),
                       progress: @Sendable (String) -> Void = { _ in }) async throws -> SpeedReport {
        let game = try await watched(target, in: id)
        let log = FrameCollector(running.log)
        defer { log.stop() }

        let deadline = ContinuousClock.now + options.startTimeout
        var seen = Set<Int32>(), gone = 0, first: Date?, frameProcess: Int32?
        var before: ProcessorSample?, after: ProcessorSample?
        var programs: [Int32: String] = [:]
        progress("Waiting for \(game.name) to draw")
        while true {
            try Task.checkCancellation()
            let processes = store.processes(in: id)
            for process in processes where !process.isPartOfWindows { programs[process.pid] = process.name }
            let present = game.processes(processes)
            seen.formUnion(present)
            gone = !seen.isEmpty && present.isEmpty ? gone + 1 : 0
            let isStopped = !store.activity(id).isRunning
            // Twice in a row, so that a list made while the game changes programs doesn't end it.
            let hasEnded = gone >= 2 || isStopped

            if first == nil {
                let frames = log.frames
                frameProcess = frames.filter { seen.contains($0.key) }.max { $0.value.count < $1.value.count }?.key
                if let frameProcess { first = frames[frameProcess]?.first?.shown; progress("Recording \(game.name)") }
            }
            if let first {
                let from = first + options.skip.seconds
                if before == nil && Date.now >= from && !hasEnded { before = meter.sample() }
                if before != nil && !hasEnded && (after.map { Date.now.timeIntervalSince($0.taken) >= 2 } ?? true) { after = meter.sample() }
                if hasEnded || options.length.map({ Date.now >= from + $0.seconds }) == true { break }
            } else {
                if hasEnded { break }
                if ContinuousClock.now >= deadline {
                    throw CoreError.speedNotRecorded(reason: seen.isEmpty
                        ? "\(game.name) didn't start in \(Int(options.startTimeout.seconds)) seconds."
                        : "\(game.name) runs, but drew no frame that Metal's overlay could count. It only counts games that draw with Metal, such as with DXMT.")
                }
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        if after != nil && !store.processes(in: id).isEmpty { after = meter.sample() }
        // The lines come about once a second.
        try await Task.sleep(for: .seconds(2))
        let ended = Date.now
        await log.finish()

        // A library game may be a small program that starts the one that draws.
        if frameProcess == nil, case .game = target { frameProcess = log.busiest }
        guard let frameProcess, let all = log.frames[frameProcess], let start = all.first?.shown else {
            throw CoreError.speedNotRecorded(reason: "\(game.name) drew no frame that Metal's overlay could count. Check that it started, and that "
                + "it draws with Metal, such as with DXMT. Its log says more.")
        }
        let from = start + options.skip.seconds
        let to = options.length.map { from + $0.seconds } ?? ended
        let frames = all.filter { from <= $0.shown && $0.shown <= to }
        let usage = Self.usage(from: before, to: after, programs: programs, engine: running.plan.engine.directory.path)
        guard let report = SpeedReport(
            program: game.name, engine: running.plan.engine.id, frames: frames, width: running.plan.desktop?.width, height: running.plan.desktop?.height,
            refreshRate: meter.refreshRate, processorShares: usage.shares, isQuiet: usage.other.map { $0 <= Self.mostOtherCores && !meter.isHot } ?? false
        ) else {
            throw CoreError.speedNotRecorded(reason: "\(game.name) closed before the first \(Int(options.skip.seconds)) seconds were over, which don't count. "
                + "Record again and skip less.")
        }
        // The numbers are worth telling even if they can't be kept.
        try? await store.saveSpeedReport(report, of: target, in: id)
        return report
    }

    /// Cores used by the programs in the bottle and by what draws and plays for them,
    /// and by everything else. Nil for the others without two samples.
    static func usage(from before: ProcessorSample?, to after: ProcessorSample?, programs: [Int32: String], engine: String)
        -> (shares: [String: Double], other: Double?) {
        guard let before, let after else { return ([:], nil) }
        let elapsed = after.taken.timeIntervalSince(before.taken)
        guard elapsed >= 1 else { return ([:], nil) }
        var shares: [String: Double] = [:]
        for (pid, process) in after.processes {
            let file = String(process.path.split(separator: "/").last ?? "")
            let name: String? = if let program = programs[pid] {
                program
            } else if ["WindowServer", "coreaudiod"].contains(file) || (file == "wineserver" && process.path.hasPrefix(engine + "/")) {
                file
            } else {
                nil
            }
            guard let name else { continue }
            let used = process.seconds - (before.processes[pid]?.seconds ?? 0)
            shares[name, default: 0] += max(0, used) / elapsed
        }
        let other = (after.busySeconds - before.busySeconds) / elapsed - shares.values.reduce(0, +)
        return (shares, max(0, other))
    }

    private struct Watched {
        var name: String
        /// Of those that run, the ones that are the game.
        var processes: @Sendable ([BottleProcess]) -> [Int32]
    }

    private func watched(_ target: Target, in id: Bottle.ID) async throws -> Watched {
        let store = store
        switch target {
        case .game(let gameID):
            // Any program in the game's folder: the one the library starts may only start another.
            let game = try store.game(gameID, in: id)
            let folder = game.program.lowercased().split(separator: "\\", omittingEmptySubsequences: false).dropLast().joined(separator: "\\") + "\\"
            return Watched(name: game.name) { processes in
                processes.filter { !$0.isPartOfWindows && $0.program.lowercased().hasPrefix(folder) }.map(\.pid)
            }
        case .launcherGame(let wanted):
            guard let recipe = try runner.launcher(in: id),
                  let game = try await store.launcherLibrary(recipe, in: id).games.first(where: { $0.id == wanted }) else {
                throw CoreError.invalidSetting(reason: "the launcher has no game \"\(wanted.prefix(100))\"")
            }
            return Watched(name: game.name) { processes in
                processes.filter { !store.runningGames([game], in: id, processes: [$0]).isEmpty }.map(\.pid)
            }
        }
    }
}

extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

/// Reads the frames from a log while it grows. A long one loses its middle later.
private final class FrameCollector: Sendable {
    private let log = Mutex(FrameLog())
    private let isFinished = Mutex(false)
    private let task = Mutex<Task<Void, Never>?>(nil)

    init(_ file: LogFile) {
        task.withLock { task in
            task = Task.detached { [self] in
                var rest = Data()
                for await data in file.follow(until: { self.isFinished.withLock { $0 } }) {
                    rest += data
                    while let end = rest.firstIndex(of: 0x0a) {
                        let line = String(decoding: rest[rest.startIndex..<end], as: UTF8.self)
                        rest = Data(rest[rest.index(after: end)...])
                        self.log.withLock { $0.add(Substring(line)) }
                    }
                }
            }
        }
    }

    var frames: [Int32: [FrameLog.Frame]] { log.withLock { $0.frames } }
    var busiest: Int32? { log.withLock { $0.busiest } }

    /// Reads the rest of the log.
    func finish() async {
        isFinished.withLock { $0 = true }
        await task.withLock { $0 }?.value
    }

    func stop() { task.withLock { $0 }?.cancel() }
}
