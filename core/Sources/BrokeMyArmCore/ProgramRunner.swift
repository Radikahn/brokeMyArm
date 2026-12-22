import Foundation
import Observation

/// Runs Windows programs in bottles.
public struct ProgramRunner: Sendable {
    public let store: BottleStore
    /// tools/sandbox/sandboxed-wine, or nil when it wasn't found.
    public let sandboxTool: URL?
    let personalHome: URL

    private var runtime: WineRuntime { store.runtime }
    private var sessions: SessionTracker { SessionTracker(servers: store.runtime.servers) }

    public init(store: BottleStore, sandboxTool: URL?, personalHome: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.store = store
        self.sandboxTool = sandboxTool
        self.personalHome = personalHome
    }

    /// Works out what `launch` would do, without starting anything.
    public func plan(_ request: LaunchRequest, in id: Bottle.ID) throws -> LaunchPlan {
        let bottle = try store.bottle(id)
        try bottle.paths.checkFolders()
        return try LaunchPlan(request: request, bottle: bottle, engine: store.engines.engine(bottle.settings.engine),
                              sandboxTool: sandboxTool, personalHome: personalHome)
    }

    /// Starts a program and returns once it's running. The program carries on if
    /// this process ends.
    @concurrent
    public func launch(_ request: LaunchRequest, in id: Bottle.ID) async throws -> RunningProgram {
        let (_, lock) = try await store.lock(id)
        defer { lock.release() }
        let bottle = try store.bottle(id)
        try await checkCompatible(plan(request, in: id), with: bottle)
        // Plan again now that no program of another mode can be changing the bottle.
        let plan = try plan(request, in: id)
        if plan.isSandboxed {
            // sandboxed-wine writes this file from outside the sandbox. If an earlier
            // program left a link here, that would overwrite whatever it points to.
            try DirectoryHandle.open(bottle.paths.directory.path).open("data").removeFile("sandbox.sb")
            // Before the program starts, so that no crash or failure can skip it.
            if !bottle.settings.sandbox { try store.save(id) { $0.sandbox = true } }
        }

        let header = Self.logHeader(plan, bottle: bottle)
        let log = try LogStore(bottle.paths).create(for: plan.program.name, header: header)
        var process = plan.process
        process.log = log.url

        // Record the session first, so that a crash here can't leave a program
        // running that nobody knows the mode of.
        var session: BottleSession
        if case .running(let current?) = sessions.activity(bottle.paths) {
            session = current
            session.program = plan.program.name
            session.processes.removeAll { !$0.isAlive }
        } else {
            session = BottleSession(engine: plan.engine.directory.path, isSandboxed: plan.isSandboxed, started: .now,
                                    program: plan.program.name, processes: [])
        }
        try sessions.save(session, bottle.paths)
        let launched = try WineSupport.launch(process, engine: plan.engine, runtime: runtime)
        if let identity = ProcessIdentity(pid: launched.processIdentifier) {
            session.processes.append(identity)
            do {
                try sessions.save(session, bottle.paths)
            } catch {
                launched.send(signal: SIGKILL)
                throw error
            }
        }
        return await RunningProgram(bottle: id, plan: plan, log: log, headerLength: header.utf8.count, process: launched)
    }

    /// Force quits everything in the bottle. Unsaved progress is lost.
    /// - Returns: False if nothing was running.
    @concurrent
    @discardableResult
    public func stop(_ id: Bottle.ID) async throws -> Bool {
        let paths = store.paths(id)
        guard case .running(let session) = store.activity(id) else { return false }
        let settings = try? store.bottle(id).settings
        let engine = try session.flatMap { Engine(directory: URL(filePath: $0.engine, directoryHint: .isDirectory)) }
            ?? store.engines.engine(settings?.engine)
        // The programs we started go first. One that hasn't reached its server yet
        // would survive it, and one that loses its server claims to have succeeded.
        for process in session?.processes ?? [] where process.isAlive { kill(process.pid, SIGKILL) }
        await WineSupport.killServer(engine: engine, paths: paths, runtime: runtime)
        guard try await sessions.waitUntilStopped(paths, timeout: .seconds(10)) else {
            throw CoreError.bottleWouldNotStop(name: settings?.name ?? id.description)
        }
        return true
    }

    /// Newest first.
    public func logs(_ id: Bottle.ID) -> [LogFile] { LogStore(store.paths(id)).all() }

    /// Wine's server opens files on behalf of its programs. If a sandboxed program
    /// shared a server with a normal one, it could reach files through it.
    private func checkCompatible(_ plan: LaunchPlan, with bottle: Bottle) async throws {
        func conflict() -> CoreError? {
            guard case .running(let session) = sessions.activity(bottle.paths) else { return nil }
            guard let session else { return .bottleModeConflict(name: bottle.name, runningSandboxed: nil) }
            if session.isSandboxed != plan.isSandboxed { return .bottleModeConflict(name: bottle.name, runningSandboxed: session.isSandboxed) }
            if session.engine != plan.engine.directory.path {
                return .bottleEngineConflict(name: bottle.name, runningEngine: URL(filePath: session.engine).lastPathComponent)
            }
            return nil
        }
        // The server stays for a few seconds after the last program ends.
        if conflict() != nil { _ = try await sessions.waitUntilStopped(bottle.paths, timeout: .seconds(6)) }
        if let error = conflict() { throw error }
        // A record left from an earlier session no longer applies.
        if !sessions.activity(bottle.paths).isRunning { sessions.clear(bottle.paths) }
    }

    private static func logHeader(_ plan: LaunchPlan, bottle: Bottle) -> String {
        let environment = plan.process.environment
        var lines = [
            "Program: \(plan.program.url.path) (\(plan.program.bitness))",
            "Bottle: \(bottle.name)",
            "Engine: \(plan.engine.id)",
            "Graphics: \(plan.method.name). \(plan.methodReason)",
            "Sandbox: \(plan.isSandboxed ? "on" : "off")",
            "WINEDLLOVERRIDES: \(environment["WINEDLLOVERRIDES"] ?? "")",
            "WINEDEBUG: \(environment["WINEDEBUG"] ?? "")",
        ]
        for key in bottle.settings.environment.keys.sorted() { lines.append("\(key): \(environment[key] ?? "")") }
        lines += plan.notes.map { "Note: \($0)" }
        return lines.map { "# \($0)\n" }.joined() + "\n"
    }
}

/// A program that was started. SwiftUI views update when `state` changes.
@MainActor @Observable
public final class RunningProgram: Identifiable {
    public enum State: Hashable, Sendable {
        case running
        case ended(ExitStatus)
    }

    public nonisolated let id = UUID()
    public nonisolated let bottle: Bottle.ID
    public nonisolated let plan: LaunchPlan
    public nonisolated let log: LogFile
    public private(set) var state = State.running

    private nonisolated let process: any LaunchedProcess
    private nonisolated let headerLength: Int

    init(bottle: Bottle.ID, plan: LaunchPlan, log: LogFile, headerLength: Int, process: any LaunchedProcess) {
        self.bottle = bottle
        self.plan = plan
        self.log = log
        self.headerLength = headerLength
        self.process = process
        Task { [weak self] in
            let status = await process.waitForExit()
            self?.state = .ended(status)
        }
    }

    /// Waits for this program. Others that it started may still be running, as
    /// with a launcher that starts a game. `BottleStore.activity` covers those.
    public nonisolated func waitUntilEnded() async -> ExitStatus { await process.waitForExit() }

    /// What the program and Wine print, as it happens, until the program ends.
    public nonisolated func output() -> AsyncStream<Data> {
        let ended = Task { [process] in _ = await process.waitForExit() }
        let flag = EndFlag()
        Task { await ended.value; await flag.set() }
        return log.follow(from: headerLength) { await flag.isSet }
    }

    /// Ends this program only, by force if it doesn't react within five seconds.
    @concurrent
    public nonisolated func terminate() async {
        process.send(signal: SIGTERM)
        let force = Task { [process] in
            try await Task.sleep(for: .seconds(5))
            process.send(signal: SIGKILL)
        }
        _ = await process.waitForExit()
        force.cancel()
    }
}

private actor EndFlag {
    private(set) var isSet = false
    func set() { isSet = true }
}
