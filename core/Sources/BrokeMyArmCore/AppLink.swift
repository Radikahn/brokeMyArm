import Foundation

/// A page of the app, as a `brokemyarm://` link. Any website can open such a link,
/// so one only ever shows something and never does anything.
public enum AppPage: Hashable, Sendable {
    case library
    /// What takes space on the disks.
    case storage
    /// The questions that assistants have for the person.
    case approvals
    case game(GameRef)
    case logs(Bottle.ID)

    public static let scheme = "brokemyarm"

    public var url: URL {
        let path = switch self {
        case .library: "library"
        case .storage: "storage"
        case .approvals: "approvals"
        case .game(let ref): "game/\(ref.bottle)/\(ref.game.uuidString)"
        case .logs(let bottle): "logs/\(bottle)"
        }
        return URL(string: "\(Self.scheme)://\(path)")!
    }

    public init?(url: URL) {
        guard url.scheme == Self.scheme, let host = url.host() else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        switch (host, parts.count) {
        case ("library", 0): self = .library
        case ("storage", 0): self = .storage
        case ("approvals", 0): self = .approvals
        case ("game", 2):
            guard let bottle = Bottle.ID(parts[0]), let game = UUID(uuidString: parts[1]) else { return nil }
            self = .game(GameRef(bottle: bottle, game: game))
        case ("logs", 1):
            guard let bottle = Bottle.ID(parts[0]) else { return nil }
            self = .logs(bottle)
        default: return nil
        }
    }
}

/// Opens the app from another program, such as `bma`.
public struct AppOpener: Sendable {
    public var open: @Sendable (AppPage) async throws -> Void

    public init(open: @escaping @Sendable (AppPage) async throws -> Void) { self.open = open }

    /// The app that contains this program, or else the installed one.
    ///
    /// With a `BMA_BOTTLES` of its own, a program works on a different library than
    /// the app, so it only opens the app that `BMA_APP` names. Tests rely on this:
    /// they must never open a window on someone's Mac.
    public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) -> AppOpener {
        AppOpener { page in
            var arguments: [String]
            if let app = environment["BMA_APP"], !app.isEmpty {
                arguments = ["-a", app]
                for name in ["BMA_BOTTLES", "BMA_CACHE"] { if let value = environment[name] { arguments += ["--env", "\(name)=\(value)"] } }
            } else if environment["BMA_BOTTLES"]?.isEmpty == false {
                throw CoreError.appNotOpened(reason: "BMA_BOTTLES is set, and the app shows another library. Set BMA_APP to the path of an app to open")
            } else if Bundle.main.bundleURL.pathExtension == "app" {
                arguments = ["-a", Bundle.main.bundleURL.path]
            } else {
                arguments = ["-b", "org.brokemyarm.BrokeMyArm"]
            }
            let spec = ProcessSpec(executable: URL(filePath: "/usr/bin/open"), arguments: arguments + [page.url.absoluteString], environment: [:],
                                   workingDirectory: URL(filePath: "/"), log: nil)
            guard case .exited(0) = try await SystemProcessLauncher().launch(spec).waitForExit() else {
                throw CoreError.appNotOpened(reason: "macOS couldn't find or open it")
            }
        }
    }
}
