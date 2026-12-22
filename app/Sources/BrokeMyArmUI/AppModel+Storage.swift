import AppKit
import BrokeMyArmCore
import Observation

/// A game that someone is moving, from choosing a place to the end.
@MainActor @Observable
public final class MoveModel: Identifiable {
    public nonisolated let id = UUID()
    public nonisolated let ref: GameRef
    public nonisolated let name: String
    /// Whether the game is on its bottle's C drive now.
    public nonisolated let isInBottle: Bool
    public internal(set) var target: MoveTarget?
    public internal(set) var plan: MovePlan?
    /// Why the game can't go there, or why the move failed.
    public internal(set) var problem: String?
    /// Set while the game moves.
    public internal(set) var progress: BottleProgress?
    /// Set when it has moved and there is still something to say.
    public internal(set) var result: MoveResult?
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
}

extension AppModel {
    // MARK: Moving a game

    public func startMoving(_ ref: GameRef) {
        guard moving == nil, let entry = entry(ref) else { return }
        moving = MoveModel(entry: entry)
    }

    /// Looks at what a move there would do. Changes nothing.
    public func chooseDestination(_ target: MoveTarget) {
        guard let move = moving, !move.isMoving else { return }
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

    public func move() {
        guard let move = moving, let target = move.target, move.plan?.estimate.fits == true, !move.isMoving else { return }
        move.progress = .preparing
        move.problem = nil
        let store = workspace.bottles, ref = move.ref
        move.work = Task {
            do {
                let result = try await store.moveGame(ref, to: target) { step in
                    Task { @MainActor in if move.isMoving { move.progress = step } }
                }
                move.progress = nil
                await refresh()
                if result.old == nil { closeMove() } else { move.result = result }
            } catch is CancellationError {
                move.progress = nil
                closeMove()
            } catch {
                move.progress = nil
                move.problem = Self.words(error)
                await refresh()
            }
        }
    }

    /// Stops a move, which leaves the game where it was, or closes the sheet.
    public func cancelMove() {
        guard let move = moving else { return }
        if move.isMoving { move.work?.cancel() } else { closeMove() }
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
        storage.isMeasuring = true
        storage.problem = nil
        defer { storage.isMeasuring = false }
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
