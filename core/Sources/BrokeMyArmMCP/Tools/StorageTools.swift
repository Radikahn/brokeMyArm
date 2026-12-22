import BrokeMyArmCore
import Foundation

extension Tool {
    static let storage = [getStorage, moveGame]

    private static let getStorage = Tool(
        "get_storage", title: "See what takes space", .reads,
        """
        Lists each disk's free space and what games, bottles, launchers, engines and logs take there, the largest first. Use it when a disk is full or before \
        a big install. It reads every file, so it can take a minute. "to_free" says which tool helps.
        """
    ) { call in
        try await call.job("Measure what takes space") { _ in
            let disks = try await call.workspace.bottles.storage(call.workspace.recipes)
            return ["disks": .array(disks.map { disk in
                // The model needs the big ones. What's left out is small.
                let shown = disk.items.filter { $0.bytes.map { $0 >= 1_000_000 } ?? true }.prefix(40)
                return .fields([
                    "disk": .name(disk.name), "path": .name(disk.path), "connected": .bool(disk.isConnected),
                    "free": disk.free.map(JSON.size), "total": disk.total.map(JSON.size), "used_by_brokemyarm": .size(disk.used),
                    "items": .array(shown.map(JSON.item)),
                    "small_items_left_out": shown.count == disk.items.count ? nil : .int(disk.items.count - shown.count),
                ])
            })]
        }
    }

    private static let moveGame = Tool(
        "move_game", title: "Move a game", .changes,
        """
        Moves a game's files to a folder anywhere on the Mac, such as one on an external disk, or back into its bottle. Saved games and settings stay. The copy is \
        compared with the original before that is deleted, so a big game takes a while. The person is asked first. Nothing may be running in the bottle. \
        A launcher's games can't be moved with this.
        """,
        parameters: Parameter.game + [
            .text("folder", "The folder that the game's folder goes into, as a full path. It has to exist, and becomes a drive of the bottle."),
            .flag("into_bottle", "true to move the game into its bottle instead."),
        ]
    ) { call in
        let intoBottle = call.flag("into_bottle") == true
        guard intoBottle != (call.text("folder") != nil) else { throw ToolError("Say where the game goes: folder, or into_bottle true.") }
        if let owner = await call.launcherOfGame() { throw ToolError(owner.howToMoveGames) }
        let found = try call.game(), bottle = found.bottle, ref = GameRef(bottle: bottle.id, game: found.game.id), store = call.workspace.bottles
        if store.activity(bottle.id).isRunning { throw ToolError("\"\(bottle.name)\" is running. stop_bottle ends it first.") }
        let shared = intoBottle ? nil : URL(filePath: try BottleStore.realFolderPath(call.macPath("folder")), directoryHint: .isDirectory)
        let target = shared.map(MoveTarget.folder) ?? .bottle
        return try await call.job("Move \(found.game.name)") { job in
            job.report("Looking at the game's files")
            let plan = try await store.planMove(ref, to: target)
            guard plan.estimate.fits else { throw CoreError.notEnoughSpace(needed: plan.estimate.needed, available: plan.estimate.available) }
            var message = "BrokeMyArm will move this folder (\(plan.size.formatted(.byteCount(style: .file)))):\n\(PlainText.visible(plan.from.path))\n\n"
                + (shared.map { "It goes into this one:\n\(PlainText.visible($0.path))" } ?? "It goes into its bottle.")
            message += plan.deletesOriginal ? "\n\nThe old folder is deleted after the new one was checked." : "\n\nThe old folder stays, because BrokeMyArm didn't make it or something else uses it."
            if !plan.alsoMoves.isEmpty { message += " These games are in the same folder and move along: \(plan.alsoMoves.map { PlainText.visible($0) }.joined(separator: ", "))." }
            if let shared { message += Tool.access(shared, plan.isNewDrive ? nil : plan.drive, plan.notes) }
            try await call.ask(job, about: bottle, "Move \"\(found.game.name)\"?", message: message)
            if let shared { try Tool.requireSame(shared) }
            // What the person said yes to, and not what became of it since.
            let now = try await store.planMove(ref, to: target)
            guard now.from == plan.from, now.deletesOriginal == plan.deletesOriginal, now.alsoMoves == plan.alsoMoves else {
                throw ToolError("The game's folder changed while the person was asked. Nothing was moved. Try again.")
            }
            let result = try await store.moveGame(ref, to: target) { step in
                switch step {
                case .copying(let copy?) where copy.total > 0: job.report("Copying, \(Int(copy.fraction * 100))% done")
                case .checking(let copy): job.report("Checking the copy, \(Int(copy.fraction * 100))% done")
                default: job.report(step)
                }
            }
            return .fields(["moved": .name(found.game.name), "folder": .name(result.folder.path), "old_files": result.old.map { .string(PlainText.clean($0.message, limit: 600)) }])
        }
    }
}

extension ToolCall {
    /// The launcher that has the game in question, if it isn't one from our own list.
    fileprivate func launcherOfGame() async -> LauncherRecipe? {
        guard (try? game()) == nil, let name = text("game"), let bottles = try? workspace.bottles.list().bottles else { return nil }
        return await workspace.bottles.launcherStatuses(workspace.recipes, of: bottles)
            .first { $0.library.games.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame || $0.id == name } }?.recipe
    }
}

extension JSON {
    fileprivate static func size(_ bytes: Int64) -> JSON { .string(bytes.formatted(.byteCount(style: .file))) }

    fileprivate static func item(_ item: StorageItem) -> JSON {
        var problem: String?
        if case .unknown(let reason) = item.size { problem = reason }
        let advice = switch item.kind {
        case .game: "move_game, or remove_game with delete_files"
        case .bottle: "delete_bottle, which also deletes its games and saved games"
        case .launcher: "delete_bottle, which also deletes the launcher's games in it"
        case .launcherGame: "The person moves or uninstalls it in the launcher"
        case .engine: "remove_engine, if no bottle uses it"
        case .logs: "Nothing to do: BrokeMyArm deletes old logs itself"
        case .snapshots: "delete_snapshot, for those of this bottle that get_bottle lists"
        }
        return .fields([
            "type": .string(item.type), "name": .name(item.name), "bottles": item.bottles.isEmpty ? nil : .array(item.bottles.map(JSON.name)),
            "size": item.bytes.map(JSON.size), "problem": problem.map(JSON.string), "folder": .name(item.folder.path), "to_free": .string(advice),
        ])
    }
}
