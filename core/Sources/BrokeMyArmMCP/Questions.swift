import BrokeMyArmCore
import Foundation

/// What a question to the person says, and what their yes counts for.
extension ToolCall {
    /// Asks about a bottle, and says what's in it: an assistant can rename a bottle and
    /// its games without asking. The yes only counts if the bottle is still the same.
    func ask(_ job: Job, about bottle: Bottle, _ title: String, message: String) async throws {
        try await job.ask(title, message: message + "\n\n" + Self.contents(bottle))
        func settings(_ bottle: Bottle) -> BottleSettings {
            var settings = bottle.settings
            for index in settings.games.indices { settings.games[index].lastPlayed = nil }
            return settings
        }
        guard let now = try? workspace.bottles.bottle(bottle.id), settings(now) == settings(bottle) else {
            throw ToolError("\"\(PlainText.clean(bottle.name, limit: 100))\" changed while the person was asked. Nothing was done. Look at it and try again.")
        }
    }

    private static func contents(_ bottle: Bottle) -> String {
        let games = bottle.settings.games.prefix(8).map { game in
            let played = game.lastPlayed.map { "last played \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "never played"
            return "\(PlainText.visible(game.name)) (\(PlainText.visible(game.program)), \(played))"
        }
        let more = bottle.settings.games.count - games.count
        return "In the bottle \"\(PlainText.visible(bottle.name))\": "
            + (games.isEmpty ? "no game from the library" : games.joined(separator: ", ")) + (more > 0 ? " and \(more) more" : "") + "."
    }

    /// What programs in a bottle start with that isn't the default, for a question that
    /// lets them out of the sandbox. Empty if there's nothing.
    static func startsWith(_ bottle: Bottle) -> String {
        let settings = bottle.settings
        let lines = settings.environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            + settings.dllOverrides.sorted { $0.key < $1.key }.map { "\($0.key).dll: \($0.value.rawValue)" }
            + settings.games.filter { !$0.arguments.isEmpty }.map { "\($0.name): \(ArgumentText.join($0.arguments))" }
        return lines.isEmpty ? "" : "\n\nPrograms in it start with these settings:\n" + lines.map { PlainText.visible($0) }.joined(separator: "\n")
    }
}

/// A file that the person is asked about. Links are followed first, so that the question
/// names the file that counts.
struct AskedFile: Sendable {
    let url: URL
    private let stamp: [Int64]

    init(_ file: URL) throws {
        guard let real = realpath(file.path, nil) else { throw CoreError.fileNotFound(path: file.path) }
        defer { free(real) }
        url = URL(filePath: String(cString: real))
        stamp = Self.stamp(url)
    }

    private static func stamp(_ url: URL) -> [Int64] {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return [] }
        return [Int64(info.st_dev), Int64(bitPattern: info.st_ino), info.st_size, Int64(info.st_mtimespec.tv_sec), Int64(info.st_mtimespec.tv_nsec)]
    }

    /// The answer was about this file, so it mustn't count for another in its place.
    func requireSame() throws {
        guard let now = try? AskedFile(url), now.url.path == url.path, now.stamp == stamp, !stamp.isEmpty else {
            throw ToolError("\(PlainText.clean(url.path, limit: 400)) changed while the person was asked. Nothing was run. Look at it and try again.")
        }
    }
}

/// What this server started, which it may stop again without asking. Anything else may
/// be a game that someone is playing.
actor Started {
    private var starting: [Bottle.ID: Int] = [:]
    private var sessions: [Bottle.ID: (since: Date, count: Int)] = [:]
    /// Processes of launchers' games that this server had the launcher start.
    private var games: Set<String> = []

    /// Starts a program in a bottle and remembers it.
    func start<Result: Sendable>(in id: Bottle.ID, _ store: BottleStore, _ work: @Sendable () async throws -> Result) async throws -> Result {
        starting[id, default: 0] += 1
        defer { starting[id, default: 1] -= 1 }
        let result = try await work()
        note(id, store)
        return result
    }

    /// Call it right after starting a program in a bottle, if `start` can't be used.
    func note(_ id: Bottle.ID, _ store: BottleStore) {
        guard case .running(let session?) = store.activity(id) else { return }
        let known = sessions[id].flatMap { $0.since == session.started ? $0.count : nil } ?? 0
        sessions[id] = (session.started, known + 1)
    }

    func note(_ processes: [BottleProcess]) { games.formUnion(processes.map(\.id)) }

    /// Whether everything in a bottle was started by this server.
    func isOurs(_ id: Bottle.ID, _ store: BottleStore) async -> Bool {
        // A program that is just starting can run already without being noted here.
        for _ in 0..<40 where starting[id, default: 0] > 0 { try? await Task.sleep(for: .milliseconds(50)) }
        guard case .running(let session?) = store.activity(id) else { return false }
        let known = sessions[id].flatMap { $0.since == session.started ? $0.count : nil } ?? 0
        return known >= session.startedCount
    }

    func areOurs(_ processes: [BottleProcess]) -> Bool { processes.allSatisfy { games.contains($0.id) } }
}

extension ToolCall {
    /// Whether ending everything in a bottle could cost someone their progress. In a
    /// launcher's own window, the person can start games in a bottle that we started.
    func mayEndSomeonesGame(_ bottle: Bottle) async throws -> Bool {
        guard workspace.bottles.activity(bottle.id).isRunning else { return false }
        guard await server.started.isOurs(bottle.id, workspace.bottles) else { return true }
        return bottle.settings.launcher == nil ? false : try await !launcherGamesAreOurs(bottle)
    }

    func launcherGamesAreOurs(_ bottle: Bottle, only game: LauncherGame? = nil) async throws -> Bool {
        let games = if let game { [game] } else { try await launcherStatus(bottle).library.games }
        return await server.started.areOurs(games.flatMap { workspace.bottles.processes(of: $0, in: bottle.id) })
    }
}
