import BrokeMyArmCore
import Foundation

/// The levels of `SandboxLevel` as an assistant sees them: `sandbox`, `internet` and `local_connections`.
extension Parameter {
    static let internet = flag("internet", "true for the sandbox with internet. See set_sandbox.")
    static let localConnections = flag("local_connections", "true for the sandbox with local connections. internet has them anyway.")
}

extension ToolCall {
    /// Nil if the call doesn't say. `sandbox` is the name of the tool's own flag for it.
    func sandboxLevel(_ sandbox: String = "sandbox") throws -> SandboxLevel? {
        switch (flag(sandbox), flag("internet"), flag("local_connections")) {
        case (nil, nil, nil): return nil
        case (false, false, _): throw ToolError("Only the sandbox keeps programs away from the internet. Leave out internet, or keep the sandbox on.")
        case (false, _, _): return .off
        case (_, true, _): return .withInternet
        case (_, _, true): return .withLocalConnections
        default: return .on
        }
    }

    /// For a question or an answer: what won't work with an engine, or nothing.
    func caution(_ level: SandboxLevel, engine: String?) -> String {
        guard let engine = try? workspace.engines.engine(engine), let caution = level.caution(engine) else { return "" }
        return " " + caution
    }
}

extension SandboxLevel {
    var hasInternet: Bool { self >= .withInternet }
    var hasLocalConnections: Bool { self >= .withLocalConnections }
}
