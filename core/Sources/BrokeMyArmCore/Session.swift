import Foundation

/// What is known about the programs running in a bottle.
public struct BottleSession: Hashable, Sendable, Codable {
    /// The engine's directory.
    public let engine: String
    public let isSandboxed: Bool
    public let started: Date
    /// The most recently started program.
    public var program: String
    var processes: [ProcessIdentity]
}

public enum BottleActivity: Hashable, Sendable {
    case stopped
    /// The session is nil when something other than BrokeMyArm started it.
    case running(BottleSession?)

    public var isRunning: Bool { self != .stopped }
}

/// Reads and writes the session record. Callers that write hold the bottle's lock.
struct SessionTracker: Sendable {
    let servers: any WineServerLocator

    func activity(_ paths: BottlePaths) -> BottleActivity {
        let session = (try? Data(contentsOf: paths.session)).flatMap { try? JSONDecoder().decode(BottleSession.self, from: $0) }
        // A program needs a moment to start its server, so look at both.
        if servers.isServerRunning(prefix: paths.prefix) || session?.processes.contains(where: \.isAlive) == true {
            return .running(session)
        }
        return .stopped
    }

    func save(_ session: BottleSession, _ paths: BottlePaths) throws {
        do {
            try JSONEncoder().encode(session).write(to: paths.session, options: .atomic)
        } catch {
            throw CoreError.fileProblem(action: "write", path: paths.session.path, reason: error.localizedDescription)
        }
    }

    func clear(_ paths: BottlePaths) { unlink(paths.session.path) }

    /// Waits for everything in the bottle to end. Returns false if time runs out.
    func waitUntilStopped(_ paths: BottlePaths, timeout: Duration) async throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        while activity(paths).isRunning {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(100))
        }
        return true
    }
}
