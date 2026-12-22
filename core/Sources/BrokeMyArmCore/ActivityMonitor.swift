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

    @concurrent
    private nonisolated static func scan(_ store: BottleStore) async -> (running: [Bottle.ID: BottleActivity], processes: [Bottle.ID: [BottleProcess]]) {
        guard let listing = try? store.list() else { return ([:], [:]) }
        var result: [Bottle.ID: BottleActivity] = [:]
        for id in listing.bottles.map(\.id) + listing.damaged.map(\.id) {
            let activity = store.activity(id)
            if activity.isRunning { result[id] = activity }
        }
        return (result, store.processes(in: result.keys))
    }
}
