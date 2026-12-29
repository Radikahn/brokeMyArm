import Foundation

/// What is known about the programs running in a bottle.
public struct BottleSession: Hashable, Sendable, Codable {
    /// The engine's directory.
    public let engine: String
    public let isSandboxed: Bool
    /// Nil in the record of an older version, which had no such choice.
    private let hasInternet: Bool?
    private let hasLocalConnections: Bool?
    /// Outside the bottle, what its programs can open in the sandbox. Nil without the
    /// sandbox, and in the record of an older version.
    let folders: [String]?
    public let started: Date
    /// The most recently started program.
    public var program: String
    /// Every program started since the bottle was last stopped, including ended ones.
    var processes: [StartedProgram]

    /// How many programs were started from outside the bottle, by the app, `bma` or a tool.
    public var startedCount: Int { processes.count }

    init(engine: String, sandbox: SandboxLevel, folders: [String]? = nil, started: Date, program: String, processes: [StartedProgram]) {
        self.engine = engine
        isSandboxed = sandbox.isSandboxed
        hasInternet = sandbox == .withInternet
        hasLocalConnections = sandbox == .withLocalConnections
        self.folders = folders
        self.started = started
        self.program = program
        self.processes = processes
    }

    /// What Wine's server was started with, which counts for all that runs now.
    public var sandbox: SandboxLevel { SandboxLevel(isSandboxed: isSandboxed, hasInternet: hasInternet, hasLocalConnections: hasLocalConnections) }

    /// The first of these folders that the programs that run now can't open. Wine's server
    /// opens files for all of them, and it keeps the sandbox that it was started with.
    func firstOutOfReach(_ needed: [String]) -> String? {
        guard let folders else { return nil }
        return needed.first { item in !folders.contains { FolderRules.contains($0, item) } }
    }

    enum ProgramState { case notStarted, running, ended }

    /// What became of a program that we started. When it has ended, but something
    /// else that we started still runs, there's no reason to think that anything in
    /// the bottle belongs to it, so it counts as not started.
    /// - Parameter path: The program's real path on the Mac.
    func state(of path: String) -> ProgramState {
        let mine = processes.filter { $0.path == path }
        if mine.contains(where: \.isAlive) { return .running }
        return mine.isEmpty || processes.contains(where: \.isAlive) ? .notStarted : .ended
    }
}

struct StartedProgram: Hashable, Sendable, Codable {
    let path: String
    /// Nil when it ended before we could look at it.
    let process: ProcessIdentity?

    var isAlive: Bool { process?.isAlive == true }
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
