import Foundation
import Observation

/// Keeps track of which bottles are running, including programs started from the
/// command line or before the app was opened. For SwiftUI views to observe.
@MainActor @Observable
public final class ActivityMonitor {
    /// The bottles that are running. Stopped ones aren't in here.
    public private(set) var running: [Bottle.ID: BottleActivity] = [:]
    /// The programs in them, oldest first.
    public private(set) var processes: [Bottle.ID: [BottleProcess]] = [:]
    /// The games that run in them, as opposed to something else.
    public private(set) var games: [Bottle.ID: Set<Game.ID>] = [:]

    private let store: BottleStore
    @ObservationIgnored private var task: Task<Void, Never>?

    public init(store: BottleStore) { self.store = store }

    public func activity(_ id: Bottle.ID) -> BottleActivity { running[id] ?? .stopped }

    /// Checks every bottle now.
    public func refresh() async {
        let found = await Self.scan(store)
        // Assigning an equal value would still redraw every view.
        if found.running != running { running = found.running }
        if found.processes != processes { processes = found.processes }
        if found.games != games { games = found.games }
    }

    /// Checks at an interval until `stop` is called or the monitor goes away.
    public func start(every interval: Duration = .seconds(1)) {
        task?.cancel()
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                if self == nil { return }
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    private struct Findings {
        var running: [Bottle.ID: BottleActivity] = [:]
        var processes: [Bottle.ID: [BottleProcess]] = [:]
        var games: [Bottle.ID: Set<Game.ID>] = [:]
    }

    @concurrent
    private nonisolated static func scan(_ store: BottleStore) async -> Findings {
        guard let listing = try? store.list() else { return Findings() }
        var result = Findings()
        for id in listing.bottles.map(\.id) + listing.damaged.map(\.id) {
            let activity = store.activity(id)
            if activity.isRunning { result.running[id] = activity }
        }
        result.processes = store.processes(in: result.running.keys)
        for bottle in listing.bottles {
            guard let activity = result.running[bottle.id] else { continue }
            result.games[bottle.id] = store.runningGames(in: bottle, activity: activity, processes: result.processes[bottle.id] ?? [])
        }
        return result
    }
}
