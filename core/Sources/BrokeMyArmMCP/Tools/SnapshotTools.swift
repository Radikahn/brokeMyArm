import BrokeMyArmCore
import Foundation

extension Tool {
    static let snapshots = [takeSnapshot, goBackToSnapshot, deleteSnapshot]

    private static let takeSnapshot = Tool(
        "take_snapshot", title: "Take a snapshot of a bottle", .changes,
        """
        Keeps a bottle as it is now, with its Windows, saved games, settings and the games inside it, so that go_back_to_snapshot can bring that back. \
        Take one before installing a mod or changing files. Instant, and takes almost no space. The bottle has to be stopped. \
        Games in folders outside the bottle aren't in it. get_bottle lists snapshots.
        """,
        parameters: [.bottle, .text("name", "What it is, such as \"before the mod\".")]
    ) { call in
        let bottle = try call.bottle(), name = call.text("name")
        return try await call.job("Take a snapshot of \(bottle.name)") { _ in
            let snapshot = try await call.workspace.bottles.takeSnapshot(of: bottle.id, name: name)
            let outside = bottle.settings.games.filter { !$0.program.uppercased().hasPrefix("C:") }.map { JSON.name($0.name) }
            return .fields(["snapshot": .snapshot(snapshot), "not_in_it": outside.isEmpty ? nil : .array(outside)])
        }
    }

    private static let goBackToSnapshot = Tool(
        "go_back_to_snapshot", title: "Go back to a snapshot", .destroys,
        """
        Puts a bottle back to how it was in a snapshot: files, saved games, engine and settings. The person is asked first. \
        How it is now is kept as a snapshot called "Before going back". The bottle has to be stopped.
        """,
        parameters: [.bottle, .snapshotChoice]
    ) { call in
        let bottle = try call.bottle(), snapshot = try call.snapshot(of: bottle)
        if call.workspace.bottles.activity(bottle.id).isRunning { throw ToolError("\"\(bottle.name)\" is running. stop_bottle ends it first.") }
        let notes = try call.workspace.bottles.notesForGoingBack(to: snapshot.id, in: bottle.id)
        return try await call.job("Go back to a snapshot of \(bottle.name)") { job in
            let text = "Files, saved games and settings go back to \(snapshot.date.formatted(date: .abbreviated, time: .shortened)). How it is now is kept as a snapshot."
                + (notes.isEmpty ? "" : "\n\n" + notes.map { PlainText.visible($0) }.joined(separator: "\n"))
            // A question has room for 2,000 characters, and the bottle's contents follow.
            try await call.ask(job, about: bottle, "Go back to \"\(PlainText.visible(snapshot.title))\" in \"\(bottle.name)\"?", message: String(text.prefix(1200)))
            let result = try await call.workspace.bottles.goBack(to: snapshot.id, in: bottle.id)
            return .fields([
                "went_back_to": .snapshot(snapshot), "kept_how_it_was": .snapshot(result.kept),
                "notes": .array(result.notes.map { .string(PlainText.clean($0, limit: 600)) }),
            ])
        }
    }

    private static let deleteSnapshot = Tool(
        "delete_snapshot", title: "Delete a snapshot", .destroys,
        "Deletes one snapshot of a bottle. The bottle itself stays as it is. It can't be undone, and the person is asked first.",
        parameters: [.bottle, .snapshotChoice]
    ) { call in
        let bottle = try call.bottle(), snapshot = try call.snapshot(of: bottle)
        return try await call.job("Delete a snapshot of \(bottle.name)") { job in
            try await call.ask(job, about: bottle, "Delete the snapshot \"\(PlainText.visible(snapshot.title))\" of \"\(bottle.name)\"?",
                               message: "It was taken \(snapshot.date.formatted(date: .abbreviated, time: .shortened)). You can't go back to it afterwards.")
            try await call.workspace.bottles.deleteSnapshot(snapshot.id, in: bottle.id)
            return ["deleted": .snapshot(snapshot)]
        }
    }
}

extension Parameter {
    fileprivate static var snapshotChoice: Parameter { .text("snapshot", "The snapshot's id from get_bottle, or its name.").required }
}

extension ToolCall {
    fileprivate func snapshot(of bottle: Bottle) throws -> Snapshot {
        let wanted = try required("snapshot"), all = try workspace.bottles.snapshots(of: bottle.id)
        if let found = all.first(where: { $0.id.uuidString.caseInsensitiveCompare(wanted) == .orderedSame }) { return found }
        let named = all.filter { $0.name?.caseInsensitiveCompare(wanted) == .orderedSame }
        if named.count == 1 { return named[0] }
        throw ToolError(named.isEmpty ? "There is no such snapshot. get_bottle lists them." : "Several snapshots have this name. Pass the id from get_bottle.")
    }
}

extension JSON {
    static func snapshot(_ snapshot: Snapshot) -> JSON {
        .fields([
            "id": .string(snapshot.id.uuidString), "name": snapshot.name.map(JSON.name), "taken": .date(snapshot.date),
            "games": .array(snapshot.games.map(JSON.name)),
        ])
    }
}
