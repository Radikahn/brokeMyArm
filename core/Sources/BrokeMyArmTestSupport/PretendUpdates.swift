import BrokeMyArmCore
import Foundation
import Synchronization

/// Stands in for the place where new versions come from. It downloads nothing: a download
/// from it either goes on until it's stopped, or fails.
public final class PretendUpdates: UpdateSource {
    public enum Answer: Sendable {
        case nothing
        case update(AppUpdate)
        case offline
        /// Looking can't work, such as before anything was published.
        case unavailable
    }

    private struct State {
        var answer: Answer
        /// Why the download fails. Without it, the download goes on until someone stops it.
        var failure: String?
        var looks = 0
    }
    private let state: Mutex<State>

    public init(_ answer: Answer = .update(PretendUpdates.next)) { state = Mutex(State(answer: answer)) }

    /// What is on offer unless a test says otherwise.
    public static let next = AppUpdate(version: "0.5", commit: String(repeating: "5", count: 40),
                                       news: ["Games can fly.", "You can play with friends."])

    public func set(_ answer: Answer) { state.withLock { $0.answer = answer } }
    public func setFailure(_ reason: String?) { state.withLock { $0.failure = reason } }
    /// How often somebody looked.
    public var looks: Int { state.withLock { $0.looks } }

    public func newest(for app: InstalledApp, in folder: URL) async throws -> AppUpdate? {
        let answer = state.withLock { state in
            state.looks += 1
            return state.answer
        }
        switch answer {
        case .nothing: return nil
        case .update(let update): return update
        case .offline: throw CoreError.updateOffline
        case .unavailable: throw CoreError.updateUnavailable(reason: "no version has been published")
        }
    }

    public func get(_ update: AppUpdate, for app: InstalledApp, in folder: URL, progress: @Sendable (UpdateProgress) -> Void) async throws -> URL {
        progress(.downloading(0))
        progress(.downloading(0.4))
        while true {
            if let failure = state.withLock({ $0.failure }) { throw CoreError.updateFailed(reason: failure) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
