import BrokeMyArmCore
import Foundation

/// The three levels of `SandboxLevel` as an assistant sees them: `sandbox` and `internet`.
extension Parameter {
    static let internet = flag("internet", "true for the sandbox with internet: programs also reach the internet and the home network, but none of the person's other files. Enough for most installers that download something, and for online games.")
}

extension ToolCall {
    /// Nil if the call doesn't say. `sandbox` is the name of the tool's own flag for it.
    func sandboxLevel(_ sandbox: String = "sandbox") throws -> SandboxLevel? {
        switch (flag(sandbox), flag("internet")) {
        case (nil, nil): return nil
        case (false, false): throw ToolError("Only the sandbox keeps programs away from the internet. Leave out internet, or keep the sandbox on.")
        case (false, _): return .off
        case (_, true): return .withInternet
        default: return .on
        }
    }

    /// For a question or an answer: what won't work with an engine, or nothing.
    func caution(_ level: SandboxLevel, engine: String?) -> String {
        guard level == .withInternet, let engine = try? workspace.engines.engine(engine), !engine.checksCertificatesInSandbox else { return "" }
        return " " + Engine.certificateCaution
    }
}

extension SandboxLevel {
    var hasInternet: Bool { self != .on }
}
