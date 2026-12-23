import BrokeMyArmCore

/// A game whose speed can be measured.
public struct SpeedKey: Hashable, Sendable {
    public let bottle: Bottle.ID
    public let target: SpeedRecorder.Target

    public init(bottle: Bottle.ID, target: SpeedRecorder.Target) {
        self.bottle = bottle
        self.target = target
    }

    public init(_ ref: GameRef) { self.init(bottle: ref.bottle, target: .game(ref.game)) }
}

/// What the page of a game says about its speed.
public struct SpeedStatus: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case idle
        /// The next play is recorded.
        case waiting
        /// With what goes on.
        case recording(String)
    }

    public var step = Step.idle
    /// The last measurement, also one that `bma speed` or an assistant made.
    public var report: SpeedReport?
    /// Why the last play wasn't recorded.
    public var problem: String?
}

extension AppModel {
    public func speed(_ key: SpeedKey) -> SpeedStatus { speeds[key] ?? SpeedStatus() }

    /// Only what DXMT draws can be counted, and a launcher passes its method on.
    func canMeasureSpeed(_ game: LauncherGame, of status: LauncherStatus) -> Bool {
        guard game.isInstalled, let engine = engine(for: status.bottle) else { return false }
        return engine.methods.contains(.dxmt) && [.automatic, .method(.dxmt)].contains(status.bottle.settings.graphicsMethod)
    }

    /// Records the next time the game is played here.
    public func measureSpeed(_ key: SpeedKey) {
        speeds[key, default: SpeedStatus()].step = .waiting
        speeds[key]?.problem = nil
    }

    public func cancelSpeedMeasurement(_ key: SpeedKey) {
        if speeds[key]?.step == .waiting { speeds[key]?.step = .idle }
    }

    /// Reads the last measurement from the disk.
    public func loadSpeed(_ key: SpeedKey) async {
        let store = workspace.bottles
        let report = await Task.detached { store.speedReport(of: key.target, in: key.bottle) }.value
        // One that couldn't be kept is still worth showing.
        if let report, speeds[key]?.report != report { speeds[key, default: SpeedStatus()].report = report }
    }

    /// Starts a game: through the recorder if its speed is to be measured, else with `play`.
    func start(_ target: SpeedRecorder.Target, in id: Bottle.ID, _ play: () async throws -> RunningProgram) async throws -> RunningProgram {
        let key = SpeedKey(bottle: id, target: target)
        guard speeds[key]?.step == .waiting else { return try await play() }
        let recorder = SpeedRecorder(runner: workspace.runner, meter: meter)
        // If it can't be started this way, it stays marked, for another try.
        let running = try await recorder.start(target, in: id)
        record(running, key, with: recorder)
        return running
    }

    private func record(_ running: RunningProgram, _ key: SpeedKey, with recorder: SpeedRecorder) {
        speeds[key]?.step = .recording("Waiting for the game to draw")
        speeds[key]?.problem = nil
        // Until the game closes.
        let options = SpeedRecorder.Options(skip: speedSkip, length: nil)
        Task {
            do {
                let report = try await recorder.report(on: running, key.target, in: key.bottle, options: options) { step in
                    Task { @MainActor in
                        if case .recording = self.speeds[key]?.step { self.speeds[key]?.step = .recording(step) }
                    }
                }
                speeds[key]?.report = report
            } catch {
                speeds[key]?.problem = (error as? CoreError)?.description ?? error.localizedDescription
            }
            if case .recording = speeds[key]?.step { speeds[key]?.step = .idle }
        }
    }
}
