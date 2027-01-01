import Foundation

/// An installed engine with what takes a while to find out.
public struct InstalledEngine: Identifiable, Hashable, Sendable {
    public let engine: Engine
    /// On the disk. Nil when it couldn't be read.
    public let size: Int64?
    /// The names of the bottles that use it.
    public let bottles: [String]

    public var id: String { engine.id }
}

extension BottleStore {
    /// Every installed engine, the default first. Reads thousands of files, so it takes a moment.
    @concurrent
    public func installedEngines() async throws -> [InstalledEngine] {
        engines.removeLeftovers()
        let users = try bottlesByEngine()
        var result: [InstalledEngine] = []
        for engine in engines.all() {
            try Task.checkCancellation()
            result.append(InstalledEngine(engine: engine, size: try? await engines.size(of: engine.id), bottles: users[engine.id] ?? []))
        }
        return result
    }
}

extension Engine {
    /// What it can do besides running programs, in plain words, for a list.
    public var abilities: [String] {
        let names = ["browser-arguments": "shows launchers", "resizable-desktop": "windows of any size", "cross-process-windows": "a second way to show launchers",
                     "launchers-step-back": "launchers that step back for a game"]
        var result = (manifest?.features ?? []).compactMap { names[$0] }
        if manifest?.fixes?.contains(Self.modeSwitchFix) == true { result.append("stable 32-bit programs") }
        if manifest?.fixes?.contains("low-priority-threads") == true { result.append("steady sound in more games") }
        if manifest?.fixes?.contains("keeps-full-screen") == true { result.append("full screen that stays when you click elsewhere") }
        if manifest?.fixes?.contains("suspended-registers") == true {
            result.append("launchers that start reliably and keep running")
        } else if manifest?.fixes?.contains("opengl-context-end") == true {
            result.append("launchers that start reliably")
        }
        return result
    }
}
