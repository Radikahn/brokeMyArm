import ArgumentParser
import BrokeMyArmCore
import Foundation

struct SnapshotCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "snapshot", abstract: "Keep how a bottle is now, and go back to it later.",
        discussion: "A snapshot has Windows, saved games, settings and the games inside the bottle, not games in folders outside it. It takes a disk with clones (APFS).",
        subcommands: [Take.self, List.self, Restore.self, Delete.self])

    struct Take: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Take a snapshot of a stopped bottle.")
        @Argument(help: "The bottle's name.") var bottle: String
        @Argument(help: "What it is, such as \"before the mod\".") var name: String?

        func run() async throws {
            let bottle = try workspace.bottles.bottle(named: bottle)
            let snapshot = try await workspace.bottles.takeSnapshot(of: bottle.id, name: name)
            print("Took \(describe(snapshot))")
        }
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List a bottle's snapshots, newest first.")
        @Argument(help: "The bottle's name.") var bottle: String

        func run() async throws {
            let snapshots = try workspace.bottles.snapshots(of: workspace.bottles.bottle(named: bottle).id)
            if snapshots.isEmpty { print("No snapshots.") }
            for snapshot in snapshots { print(describe(snapshot)) }
        }
    }

    struct Restore: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Go back to a snapshot.", discussion: "How the bottle is now is kept as a snapshot called \"Before going back\".")
        @Argument(help: "The bottle's name.") var bottle: String
        @Argument(help: "The snapshot's ID or name. See `bma bottle snapshot list`.") var snapshot: String
        @Flag(help: "Don't ask for confirmation.") var yes = false

        func run() async throws {
            let bottle = try workspace.bottles.bottle(named: bottle), snapshot = try find(snapshot, in: bottle)
            for note in try workspace.bottles.notesForGoingBack(to: snapshot.id, in: bottle.id) { print(note) }
            guard try confirm("Put \"\(bottle.name)\" back to \(describe(snapshot))?", yes: yes) else { return }
            let result = try await workspace.bottles.goBack(to: snapshot.id, in: bottle.id)
            print("Done. How it was is kept as \(describe(result.kept))")
        }
    }

    struct Delete: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Delete a snapshot. The bottle stays as it is.")
        @Argument(help: "The bottle's name.") var bottle: String
        @Argument(help: "The snapshot's ID or name.") var snapshot: String
        @Flag(help: "Don't ask for confirmation.") var yes = false

        func run() async throws {
            let bottle = try workspace.bottles.bottle(named: bottle), snapshot = try find(snapshot, in: bottle)
            guard try confirm("Delete \(describe(snapshot))? This can't be undone.", yes: yes) else { return }
            try await workspace.bottles.deleteSnapshot(snapshot.id, in: bottle.id)
            print("Deleted.")
        }
    }
}

private func describe(_ snapshot: Snapshot) -> String {
    "\(snapshot.id.uuidString)  \(snapshot.date.formatted(date: .abbreviated, time: .standard))  \(snapshot.name ?? "")"
}

private func find(_ text: String, in bottle: Bottle) throws -> Snapshot {
    let all = try workspace.bottles.snapshots(of: bottle.id)
    if let found = all.first(where: { $0.id.uuidString.caseInsensitiveCompare(text) == .orderedSame }) { return found }
    let named = all.filter { $0.name?.caseInsensitiveCompare(text) == .orderedSame }
    guard named.count == 1 else { throw ValidationError(named.isEmpty ? "There is no snapshot \"\(text)\"." : "Several snapshots are called \"\(text)\". Use the ID.") }
    return named[0]
}

private func confirm(_ question: String, yes: Bool) throws -> Bool {
    if yes { return true }
    guard isatty(STDIN_FILENO) != 0 else { throw ValidationError("Add --yes to do this without being asked.") }
    print("\(question) [y/N] ", terminator: "")
    fflush(stdout)
    if ["y", "yes"].contains(readLine()?.lowercased()) { return true }
    print("Nothing was changed.")
    return false
}
