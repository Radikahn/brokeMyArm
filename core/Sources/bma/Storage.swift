import ArgumentParser
import BrokeMyArmCore
import Foundation

extension GameCommand {
    struct Move: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Move a game to a folder anywhere on the Mac, such as one on an external disk, or back into its bottle.",
            discussion: """
                The game gets a folder of its own in the one you choose, which becomes a drive of its bottle. Saved games and settings stay in the \
                bottle, unless the game keeps them in its own folder. The old files are deleted only after the copy was compared with them, and only \
                if BrokeMyArm or an installer in the bottle made their folder. If something interrupts this, the game stays where it was.

                  bma game move "Tiny Orbit" --to /Volumes/Games/Library
                  bma game move "Tiny Orbit" --to-bottle
                """)
        @Argument(help: "The game's name.") var game: String
        @Option(help: ArgumentHelp("The folder that the game's folder goes into. It has to exist.", valueName: "folder")) var to: String?
        @Flag(help: "Move the game into its bottle.") var toBottle = false
        @Option(help: "The bottle it's in, when several games have this name.") var bottle: String?
        @Flag(help: "Only say what would happen.") var dryRun = false

        func validate() throws {
            if (to != nil) == toBottle { throw ValidationError("Say where the game goes with --to FOLDER or --to-bottle.") }
        }

        func run() async throws {
            await workspace.bottles.finishMoves()
            let match: (bottle: Bottle, game: Game)
            do {
                match = try GameCommand.find(game, bottle: bottle)
            } catch {
                // A launcher's games aren't in our list.
                let launchers = await workspace.bottles.launcherStatuses(workspace.recipes, of: try workspace.bottles.list().bottles)
                guard let owner = launchers.first(where: { $0.library.games.contains { $0.name.caseInsensitiveCompare(game) == .orderedSame } }) else { throw error }
                throw ValidationError(owner.recipe.howToMoveGames)
            }
            let ref = GameRef(bottle: match.bottle.id, game: match.game.id), target = to.map { MoveTarget.folder(fileURL($0)) } ?? .bottle
            let plan = try await workspace.bottles.planMove(ref, to: target)
            let size = plan.size.formatted(.byteCount(style: .file))
            printError("From \(plan.from.path) to \(plan.to.path): \(size), \(plan.isInstant ? "which takes no space on the same disk" : "copied and then compared").")
            if !plan.alsoMoves.isEmpty { printError("In the same folder, so they move along: \(plan.alsoMoves.joined(separator: ", "))") }
            if !plan.deletesOriginal { printError("The old files stay, because BrokeMyArm didn't make their folder or something else uses it.") }
            for note in plan.notes { printError("Note: \(note.message)") }
            if dryRun {
                if !plan.estimate.fits { throw CoreError.notEnoughSpace(needed: plan.estimate.needed, available: plan.estimate.available) }
                return
            }

            let work = Task {
                try await workspace.bottles.moveGame(ref, to: target) { step in
                    switch step {
                    case .copying(let copy?) where copy.copied > 0: return
                    case .checking(let copy) where copy.copied > 0: return
                    default: printError("\(step.message)...")
                    }
                }
            }
            let signals = onInterrupt { work.cancel() }
            defer { signals.forEach { $0.cancel() } }
            do {
                let result = try await work.value
                print("Moved \"\(match.game.name)\" to \(result.folder.path)")
                if let old = result.old { printError("Note: \(old.message)") }
            } catch is CancellationError {
                printError("Cancelled. The game is where it was.")
                throw ExitCode(130)
            }
        }
    }
}

struct StorageCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "storage", abstract: "Show what games, bottles, launchers, engines and logs take on each disk, the largest first.",
        discussion: """
            To free space: `bma game move` for a game, `bma game remove` or `bma bottle delete` for what you don't play any more, and `bma engine remove`. \
            A launcher moves and removes its games itself.
            """)
    @Flag(help: "Also list what takes less than 1 MB.") var all = false

    func run() async throws {
        printError("Measuring...")
        let disks = try await workspace.bottles.storage(workspace.recipes)
        if disks.isEmpty { return print("There is nothing yet.") }
        func text(_ bytes: Int64?) -> String { bytes?.formatted(.byteCount(style: .file)) ?? "-" }
        for disk in disks {
            print("\(disk.name): " + (disk.isConnected ? "\(text(disk.free)) free of \(text(disk.total)), \(text(disk.used)) used here" : "can't be reached"))
            let items = disk.items.filter { all || $0.bytes.map { $0 >= 1_000_000 } ?? true }
            printTable(items.map { item in
                var place = item.folder.path
                if case .unknown(let problem) = item.size { place += " (\(problem))" }
                return ["  " + text(item.bytes), item.type, item.name, place]
            })
            if items.count < disk.items.count { print("  \(disk.items.count - items.count) more below 1 MB") }
            print("")
        }
    }
}
