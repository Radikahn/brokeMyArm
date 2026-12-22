import BrokeMyArmCore
import Foundation
import Observation

/// The installed engines, the ones that can be installed, and one that is installing.
@MainActor @Observable
public final class EnginesModel {
    public struct Installation: Equatable, Sendable {
        public let engine: ReadyMadeEngine
        public var progress: EngineProgress
    }

    public internal(set) var installed: [InstalledEngine] = []
    public internal(set) var readyMade: [ReadyMadeEngine] = []
    public internal(set) var installation: Installation?
    @ObservationIgnored var task: Task<Void, Never>?

    public var recommended: ReadyMadeEngine? { readyMade.first(where: \.isRecommended) }
    /// The ready-made engines that aren't installed.
    public var missing: [ReadyMadeEngine] { readyMade.filter { ready in !installed.contains { $0.id == ready.id } } }
}

extension AppModel {
    /// Reads sizes and what uses what, which takes a moment.
    public func loadEngineList() async {
        let store = workspace.bottles, installer = workspace.engineInstaller
        await reloadEngines()
        if let ready = try? await installer.available() { engineList.readyMade = ready }
        if let installed = try? await store.installedEngines() { engineList.installed = installed }
    }

    /// Downloads and installs a ready-made engine. Only one at a time.
    /// - Parameter id: Nil for the recommended one.
    public func installEngine(_ id: String? = nil) {
        guard engineList.task == nil else { return }
        let installer = workspace.engineInstaller
        engineList.task = Task {
            defer {
                engineList.task = nil
                engineList.installation = nil
            }
            do {
                let ready = try await installer.available()
                engineList.readyMade = ready
                let wanted = id.map { id in ready.first { $0.id == id || $0.name == id } } ?? ready.first
                guard let wanted else { throw CoreError.engineNotReadyMade(name: id ?? "", available: ready.map(\.name)) }
                engineList.installation = .init(engine: wanted, progress: .preparing)
                _ = try await installer.install(wanted.id) { step in
                    Task { @MainActor in
                        if self.engineList.installation != nil { self.engineList.installation?.progress = step }
                    }
                }
            } catch is CancellationError {
            } catch {
                show(error, title: "The engine couldn't be installed")
            }
            await loadEngineList()
        }
    }

    public func cancelEngineInstall() { engineList.task?.cancel() }

    /// Deletes an engine. The core refuses while a bottle uses it.
    public func removeEngine(_ id: String) async {
        let store = workspace.bottles
        do {
            try await store.removeEngine(id)
        } catch {
            show(error, title: "The engine couldn't be removed")
        }
        await loadEngineList()
    }
}
