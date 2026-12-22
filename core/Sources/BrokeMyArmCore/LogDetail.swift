import Foundation

/// How much Wine writes to the log.
public enum LogDetail: String, Codable, CaseIterable, Hashable, Sendable {
    /// What goes wrong. Costs next to nothing.
    case normal
    /// Also warnings, what Wine doesn't support yet, each error that a program
    /// handles itself, and each program that starts. For finding out why something fails.
    case detailed

    public var title: String {
        switch self {
        case .normal: "Normal"
        case .detailed: "Detailed"
        }
    }

    public var explanation: String {
        switch self {
        case .normal: "Logs what goes wrong. This doesn't slow games down."
        case .detailed: "Also logs warnings and what Wine doesn't support yet. This can slow games down a lot, so only use it to find out why something fails."
        }
    }

    /// The value of `WINEDEBUG`.
    /// - Parameter custom: `wineDebug` in `bottle.json`, for people who know Wine.
    func wineDebug(custom: String) -> String {
        switch self {
        case .normal: custom
        case .detailed: "fixme+all,warn+all,+seh,+process" + (custom == BottleSettings.defaultWineDebug ? "" : "," + custom)
        }
    }
}
