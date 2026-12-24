import BrokeMyArmCore
import Foundation

extension Parameter {
    /// For tools that work on a game: use both, then `ToolCall.game()`.
    static let game = [
        Parameter.text("game", "The game's name or id.").required,
        Parameter.text("bottle", "Its bottle, only if several games have the same name."),
    ]
    /// For tools that work on a bottle: use it with `ToolCall.bottle()`.
    static let bottle = Parameter.text("bottle", "The bottle's name or id.").required
}

struct FoundGame {
    let bottle: Bottle
    let game: Game
    var ref: GameRef { GameRef(bottle: bottle.id, game: game.id) }
}

extension ToolCall {
    func bottle() throws -> Bottle { try workspace.bottles.bottle(named: required("bottle")) }

    func game() throws -> FoundGame {
        let wanted = try required("game")
        let bottles = try text("bottle").map { [try workspace.bottles.bottle(named: $0)] } ?? workspace.bottles.list().bottles
        let all = bottles.flatMap { bottle in bottle.settings.games.map { FoundGame(bottle: bottle, game: $0) } }
        let matches = all.filter { $0.game.id.uuidString.caseInsensitiveCompare(wanted) == .orderedSame || $0.game.name.caseInsensitiveCompare(wanted) == .orderedSame }
        guard let match = matches.first else {
            throw ToolError("There is no game \"\(PlainText.clean(wanted, limit: 100))\". "
                + (all.isEmpty ? "The library is empty." : "There are: \(all.prefix(50).map { PlainText.clean($0.game.name, limit: 100) }.joined(separator: ", "))."))
        }
        guard matches.count == 1 else {
            throw ToolError("Several games match. Add \"bottle\" with one of: \(matches.map { "\($0.bottle.name) (\($0.bottle.id))" }.joined(separator: ", ")).")
        }
        return match
    }

    func isRunning(_ found: FoundGame) -> Bool {
        workspace.runner.isRunning(found.game, in: found.bottle.id, activity: workspace.bottles.activity(found.bottle.id))
    }
}

extension JSON {
    /// A name or path that a Windows program may have chosen.
    static func name(_ text: String) -> JSON { .string(PlainText.clean(text, limit: 400)) }
}

extension Tool {
    static let library = [listLibrary]

    private static let listLibrary = Tool(
        "list_library", title: "List games and bottles", .reads,
        """
        Lists every bottle with its games, what is running, game launchers and their games, and the installed engines. Start here: the other tools take the \
        names or ids from this list. get_game and get_bottle have the details.
        """
    ) { call in
        let listing = try call.workspace.bottles.list()
        let processes = call.workspace.bottles.processes(in: listing.bottles.map(\.id))
        let launchers = await call.workspace.bottles.launcherStatuses(call.workspace.recipes, of: listing.bottles, processes: processes)
        return .fields([
            "note": call.workspace.updater.isOutdated ? .string(ToolCall.oldServer) : nil,
            "engines": .array(call.workspace.engines.all().map { engine in
                ["id": .string(engine.id), "runs": .strings(engine.bitness.sorted().map(\.description))]
            }),
            "bottles": .array(listing.bottles.map { bottle in
                let activity = call.workspace.bottles.activity(bottle.id)
                var program: String?
                if case .running(let session?) = activity { program = session.program }
                return .fields([
                    "id": .string(bottle.id.description), "name": .name(bottle.name), "sandbox": .bool(bottle.settings.sandbox), "internet": .bool(bottle.settings.sandboxLevel.hasInternet),
                    "state": activity.isRunning ? "running" : "stopped", "last_started_program": program.map(JSON.name),
                    "installing": bottle.settings.installation.map { .name($0.installer) },
                    "launcher": launchers.first { $0.id == bottle.id }.map { .launcher($0, call.workspace.bottles) },
                    "games": .array(bottle.settings.games.map { game in
                        .fields([
                            "id": .string(game.id.uuidString), "name": .name(game.name),
                            "state": call.workspace.runner.isRunning(game, in: bottle.id, activity: activity, processes: processes[bottle.id] ?? []) ? "running" : "stopped",
                            "last_played": game.lastPlayed.map(JSON.date),
                        ])
                    }),
                ])
            }),
            "launchers_available": .array(call.workspace.recipes.launchers.map {
                ["id": .string($0.id), "name": .string($0.name), "download_page": .string($0.page.absoluteString)]
            }),
            "damaged_bottles": listing.damaged.isEmpty ? nil : .array(listing.damaged.map { ["id": .string($0.id.description), "problem": .name($0.error.description)] }),
        ])
    }
}
