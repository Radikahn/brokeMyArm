import BrokeMyArmCore
import Foundation
import Synchronization

/// Work that goes on after the call that started it.
public final class Job: Sendable {
    enum State: Sendable {
        case working(String)
        case ended(Result<JSON, ToolError>)
    }

    let id: String
    let title: String
    let key: String
    let canCancel: Bool
    private let client: String
    private let server: ServerParts
    private let state: Mutex<(state: State, advice: String?)>
    private let task = Mutex<Task<Void, Never>?>(nil)

    init(id: String, title: String, key: String, client: String, canCancel: Bool, server: ServerParts) {
        self.id = id
        self.title = title
        self.key = key
        self.client = client
        self.canCancel = canCancel
        self.server = server
        state = Mutex((.working("Starting"), nil))
    }

    // MARK: For tools

    /// Says what is going on right now, for whoever asks.
    /// - Parameter advice: What the model can do meanwhile, instead of waiting.
    public func report(_ message: String, advice: String? = nil) {
        state.withLock { current in
            if case .working = current.state { current = (.working(message), advice) }
        }
    }

    public func report(_ progress: BottleProgress) { report(progress.message) }

    /// Asks the person in the app, unless they turned that off there. Throws if they don't
    /// say yes.
    /// - Parameters:
    ///   - title: A question that names the thing, such as `Delete the bottle "X"?`
    ///   - message: Exactly what will happen, in plain words.
    public func ask(_ title: String, message: String) async throws {
        let store = server.workspace.assistants
        guard store.settings().asksFirst else { return }
        guard Approval.fits(title: title, message: message) else {
            throw ToolError("The question to the person would be too long to show, so nothing was done. Use shorter arguments or fewer changes at once.")
        }
        report("Waiting for a person to answer a question in the BrokeMyArm app: \(title)", advice: "Tell the person to look at the app. No answer within \(server.approvalLimit.components.seconds / 60) minutes means no.")
        let answer = try await store.ask(title, message: message, client: client, limit: server.approvalLimit) { [self] in
            do {
                try await server.app.open(.approvals)
            } catch {
                report("Waiting for a person to answer a question in the BrokeMyArm app: \(title)", advice: "\(ToolError(error).message) Ask the person to open BrokeMyArm. No answer means no.")
            }
        }
        switch answer {
        case .allowed: report("Allowed. Working")
        case .denied: throw ToolError("The person said no to this question in the app: \(title) Nothing was changed. Don't try again or look for a way around it unless they tell you to.")
        case .noAnswer: throw ToolError("Nobody answered this question in the BrokeMyArm app in time, which means no: \(title) Nothing was changed. Ask the person before you try again.")
        }
    }

    // MARK: For the server

    func start(_ work: @escaping @Sendable (Job) async throws -> JSON) {
        let running = Task {
            let result: Result<JSON, ToolError>
            do { result = .success(try await work(self)) } catch { result = .failure(ToolError(error)) }
            state.withLock { $0.state = .ended(result) }
        }
        task.withLock { $0 = running }
    }

    var isWorking: Bool { state.withLock { if case .working = $0.state { true } else { false } } }
    func cancel() { task.withLock { $0 }?.cancel() }

    /// Returns when it has ended or time is up, with what is known by then. Throws the
    /// error if it failed.
    func wait(_ limit: Duration) async throws -> JSON {
        let deadline = ContinuousClock.now + limit
        while isWorking && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        let (state, advice) = state.withLock { $0 }
        switch state {
        case .working(let message):
            return ["job": .string(id), "state": "working", "title": .string(title), "now": .string(message),
                    "next": .string(advice ?? "Call wait_for_job with this job until it's done.")]
        case .ended(.success(let result)):
            return ["job": .string(id), "state": "done", "title": .string(title), "result": result]
        case .ended(.failure(let error)):
            throw error
        }
    }
}

actor Jobs {
    /// Oldest first. Ended ones stay for a while, so that the model can still ask.
    private var all: [Job] = []
    private var count = 0

    func start(_ title: String, key: String, client: String, canCancel: Bool, server: ServerParts, _ work: @escaping @Sendable (Job) async throws -> JSON) -> Job {
        if let same = all.first(where: { $0.key == key && $0.isWorking }) { return same }
        count += 1
        let job = Job(id: "job-\(count)", title: title, key: key, client: client, canCancel: canCancel, server: server)
        all.append(job)
        while all.count > 50, let old = all.firstIndex(where: { !$0.isWorking }) { all.remove(at: old) }
        job.start(work)
        return job
    }

    func job(_ id: String) throws -> Job {
        if let job = all.first(where: { $0.id == id }) { return job }
        let known = all.map { "\($0.id) (\($0.title))" }
        throw ToolError("There is no job \"\(PlainText.clean(id, limit: 50))\". " + (known.isEmpty
            ? "Jobs are forgotten when this server starts again. list_library shows how things are now." : "There are: \(known.joined(separator: ", "))."))
    }

    /// Cancels what can be cancelled and waits a moment, so that nothing half done stays behind.
    func end(within limit: Duration) async {
        for job in all where job.canCancel { job.cancel() }
        let deadline = ContinuousClock.now + limit
        while all.contains(where: { $0.canCancel && $0.isWorking }) && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }
}
