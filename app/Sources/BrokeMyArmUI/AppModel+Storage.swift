import AppKit
import BrokeMyArmCore
import Observation

/// A game that someone is moving: first in the sheet that asks where to, then while it moves.
@MainActor @Observable
public final class MoveModel: Identifiable {
    public nonisolated let id = UUID()
    public nonisolated let ref: GameRef
    public nonisolated let name: String
    /// Whether the game is on its bottle's C drive now.
    public nonisolated let isInBottle: Bool
    public internal(set) var target: MoveTarget?
    public internal(set) var plan: MovePlan?
    /// Why the game can't go there.
    public internal(set) var problem: String?
    /// Set while the game moves.
    public internal(set) var progress: BottleProgress?
    @ObservationIgnored var planning: Task<Void, Never>?
    @ObservationIgnored var work: Task<Void, Never>?

    public var isMoving: Bool { progress != nil }
    public var isPlanning: Bool { target != nil && plan == nil && problem == nil }

    init(entry: GameEntry) {
        ref = entry.id
        name = entry.name
        isInBottle = entry.game.program.uppercased().hasPrefix("C:")
    }
}

/// What takes space, as far as it has been measured.
@MainActor @Observable
public final class StorageModel {
    public internal(set) var disks: [StorageDisk] = []
    public internal(set) var isMeasuring = false
    public internal(set) var problem: String?
    /// Counts the measurements, so that a cancelled one doesn't end the next one.
    @ObservationIgnored var latest = 0
}

extension AppModel {
    // MARK: Moving a game

    public func startMoving(_ ref: GameRef) {
        guard moving == nil, moves[ref] == nil, let entry = entry(ref), !state(of: entry).isActive else { return }
        moving = MoveModel(entry: entry)
    }

    /// Looks at what a move there would do. Changes nothing.
    public func chooseDestination(_ target: MoveTarget) {
        guard let move = moving else { return }
        move.planning?.cancel()
        move.target = target
        move.plan = nil
        move.problem = nil
        let store = workspace.bottles, ref = move.ref
        move.planning = Task {
            await finishSaving()
            do {
                let plan = try await store.planMove(ref, to: target)
                if !Task.isCancelled { move.plan = plan }
            } catch {
                if !Task.isCancelled { move.problem = Self.words(error) }
            }
        }
    }

    /// Closes the sheet and moves the game, which the person can follow on the game's page.
    public func move() {
        guard let move = moving, let target = move.target, move.plan?.estimate.fits == true, moves[move.ref] == nil else { return }
        let store = workspace.bottles, ref = move.ref
        move.progress = .preparing
        moves[ref] = move
        moving = nil
        move.work = Task {
            // A Mac that goes to sleep would leave the copy half done.
            let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Moving a game")
            defer {
                ProcessInfo.processInfo.endActivity(awake)
                moves[ref] = nil
            }
            await finishSaving()
            do {
                let result = try await store.moveGame(ref, to: target) { step in
                    Task { @MainActor in if move.isMoving { move.progress = step } }
                }
                if let old = result.old { notice = Notice(title: "\(move.name) was moved", message: "It's now in \(result.folder.path). \(old.message)") }
            } catch is CancellationError {
            } catch {
                notice = Notice(title: "\(move.name) couldn't be moved", message: Self.words(error))
            }
            move.progress = nil
            await refresh()
        }
    }

    /// Whether a game of this bottle is on its way, so that nothing in it can start.
    public func isMoving(in bottle: Bottle.ID) -> Bool { moves.keys.contains { $0.bottle == bottle } }

    /// Says why nothing is deleted from a bottle that a game is moving in or out of.
    /// The person confirmed what was there before the move.
    func refusesWhileMoving(_ bottle: Bottle.ID) -> Bool {
        guard isMoving(in: bottle) else { return false }
        notice = Notice(title: "A game is being moved", message: "Wait until it has moved, or stop the move first.")
        return true
    }

    /// Stops a move, which leaves the game where it was.
    public func cancelMove(_ ref: GameRef) { moves[ref]?.work?.cancel() }

    /// Stops every move and waits until what they left is cleaned up, before the app quits.
    public func cancelMoves() async {
        let running = Array(moves.values)
        for move in running { move.work?.cancel() }
        for move in running { await move.work?.value }
    }

    public func closeMove() {
        moving?.planning?.cancel()
        moving = nil
    }

    /// Why a launcher's game can't be moved here.
    public func explainMoving(_ recipe: LauncherRecipe) {
        notice = Notice(title: "Move it in \(recipe.name)", message: recipe.howToMoveGames)
    }

    // MARK: What takes space

    /// Measures everything, which can take a while on a slow disk. Cancel the task to stop.
    public func loadStorage() async {
        let store = workspace.bottles, recipes = workspace.recipes
        storage.latest += 1
        let current = storage.latest
        storage.isMeasuring = true
        storage.problem = nil
        defer { if storage.latest == current { storage.isMeasuring = false } }
        let (updates, continuation) = AsyncStream.makeStream(of: [StorageDisk].self, bufferingPolicy: .bufferingNewest(1))
        async let measured: [StorageDisk] = {
            defer { continuation.finish() }
            return try await store.storage(recipes) { continuation.yield($0) }
        }()
        for await disks in updates {
            // Keep what was known before while the first numbers come in.
            if storage.disks.isEmpty || disks.allSatisfy(\.isMeasured) { storage.disks = disks }
        }
        do {
            storage.disks = try await measured
        } catch is CancellationError {
        } catch {
            storage.problem = Self.words(error)
        }
    }

    // MARK: Interrupted moves

    /// Cleans up after moves that were interrupted, or whose old disk wasn't connected.
    public func finishMoves() async {
        await workspace.bottles.finishMoves()
    }

    /// Now, and again whenever a disk is connected.
    func watchDisks() {
        Task { [weak self] in
            let mounts = NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.didMountNotification).map { _ in }
            await self?.finishMoves()
            for await _ in mounts {
                guard let self else { return }
                await finishMoves()
            }
        }
    }

    private static func words(_ error: any Error) -> String { (error as? CoreError)?.description ?? error.localizedDescription }
}
