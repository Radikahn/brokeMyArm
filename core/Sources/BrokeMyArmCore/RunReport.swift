import Foundation

/// What happened to a program, in words for someone who doesn't know Wine, and
/// what they could try next.
public struct RunReport: Hashable, Sendable {
    public enum Suggestion: Hashable, Sendable {
        case playAgain
        case useMethod(GraphicsMethod.ID)
        case useEngine(String)
        case useDesktop
        /// Turn off a DLL override or method the program can't work with, or read more.
        case readLog
    }

    public enum Outcome: Hashable, Sendable {
        case ended
        case stopped
        case crashed
        case missingFile(String)
        case noPicture
        /// It closed so quickly that it probably didn't work.
        case endedEarly
        /// It couldn't be started at all.
        case notStarted
    }

    public let outcome: Outcome
    public let title: String
    public let message: String
    /// The line in the log that this is based on.
    public let evidence: String?
    public let suggestions: [Suggestion]

    public var isProblem: Bool { outcome != .ended && outcome != .stopped }

    public init(outcome: Outcome, title: String, message: String, evidence: String? = nil, suggestions: [Suggestion] = []) {
        self.outcome = outcome
        self.title = title
        self.message = message
        self.evidence = evidence
        self.suggestions = suggestions
    }

    /// - Parameters:
    ///   - status: Nil when we didn't start the program ourselves, so only the log can tell.
    ///   - alternatives: From `alternatives(to:engine:program:engines:)`.
    public init(name: String, status: ExitStatus?, duration: TimeInterval, log: String, wasStopped: Bool, alternatives: [Suggestion] = []) {
        if wasStopped || status == .killed(signal: SIGKILL) || status == .killed(signal: SIGTERM) {
            self.init(outcome: .stopped, title: "\(name) was stopped", message: "")
            return
        }
        let findings = LogFindings(log)
        if let (dll, line) = findings.missing {
            self.init(outcome: .missingFile(dll), title: "\(name) needs a file that isn't there",
                      message: "Windows couldn't find \(dll). \(Self.origin(of: dll))", evidence: line, suggestions: [.readLog])
        } else if let line = findings.modeSwitch, status != .exited(0) || findings.crash != nil {
            self.init(outcome: .crashed, title: "\(name) crashed",
                      message: "This is a known fault in the engine, not in the game. It strikes 32-bit programs at random, so playing again may be enough.",
                      evidence: line, suggestions: [.playAgain] + alternatives.filter { if case .useEngine = $0 { true } else { false } } + [.readLog])
        } else if let line = findings.noView {
            self.init(outcome: .noPicture, title: "\(name) couldn't show a picture",
                      message: "The graphics method didn't get a window to draw in. Another engine may be able to.",
                      evidence: line, suggestions: alternatives + [.readLog])
        } else if let line = findings.crash {
            self.init(outcome: .crashed, title: "\(name) crashed",
                      message: alternatives.isEmpty ? "The log may show why." : "Another graphics method or engine may help. The log has the details.",
                      evidence: line, suggestions: [.playAgain] + alternatives + [.readLog])
        } else if case .killed(let signal) = status {
            self.init(outcome: .crashed, title: "\(name) crashed", message: "macOS ended it with signal \(signal). The log may show why.",
                      suggestions: [.playAgain] + alternatives + [.readLog])
        } else if duration < 15, let status {
            let code: Int32 = if case .exited(let code) = status { code } else { 0 }
            self.init(outcome: .endedEarly, title: "\(name) closed right after starting",
                      message: (code == 0 ? "It didn't report an error." : "It ended with code \(code).")
                          + (alternatives.isEmpty ? " The log may show why." : " Another graphics method or engine may help."),
                      suggestions: alternatives + [.readLog])
        } else {
            self.init(outcome: .ended, title: "\(name) ended", message: "")
        }
    }

    /// For a program that couldn't be started.
    public init(name: String, error: any Error, alternatives: [Suggestion] = []) {
        self.init(outcome: .notStarted, title: "\(name) couldn't be started", message: (error as? CoreError)?.description ?? error.localizedDescription, suggestions: alternatives)
    }

    /// Other methods that suit the program on its engine, then the best other engine.
    public static func alternatives(to method: GraphicsMethod.ID?, engine: Engine?, program: WindowsProgram, engines: [Engine]) -> [Suggestion] {
        var result: [Suggestion] = []
        if let engine {
            result += MethodAdvice(program: program, engine: engine).assessments
                .filter { $0.isSuitable && $0.id != method }.map { .useMethod($0.id) }
        }
        let others = engines.filter { $0.id != engine?.id && MethodAdvice(program: program, engine: $0).recommended != nil }
        if let best = EngineStore.recommended(for: program, among: others) { result.append(.useEngine(best.id)) }
        return result
    }

    /// Where a missing DLL usually comes from.
    private static func origin(of dll: String) -> String {
        let name = dll.lowercased()
        let source: String? = switch true {
        case name.hasPrefix("msvc") || name.hasPrefix("vcruntime") || name.hasPrefix("concrt") || name.hasPrefix("vcomp") || name.hasPrefix("mfc"):
            "Microsoft Visual C++ Redistributable"
        case name.hasPrefix("d3dx") || name.hasPrefix("d3dcompiler") || name.hasPrefix("xinput") || name.hasPrefix("xaudio") || name.hasPrefix("x3daudio"):
            "DirectX End-User Runtimes"
        case name.hasPrefix("physx") || name.hasPrefix("nxcharacter"): "PhysX System Software"
        case name.hasPrefix("openal"): "OpenAL"
        default: nil
        }
        guard let source else { return "The copy of the game may be incomplete." }
        return "It's part of \(source). Games often bring an installer for it, in a folder such as Redist. You can run that with Run Another Program."
    }
}

/// Messages in Wine's log that explain why a program ended.
private struct LogFindings {
    var crash: String?
    var modeSwitch: String?
    var missing: (dll: String, line: String)?
    var noView: String?

    init(_ log: String) {
        var notFound: (String, String)?
        for part in log.split(whereSeparator: \.isNewline) where !part.hasPrefix("#") {
            let line = String(part)
            if line.contains("wine: Unhandled") { crash = line }
            // How it looks when Wine's 64-bit code runs in 32-bit mode. See docs/feasibility.md.
            if line.contains("Exception frame is not in stack limits") || line.contains(/read access to (00002EC5|00002DC1)\b/) { modeSwitch = line }
            if line.contains("Failed to create metal view") { noView = line }
            if let match = line.firstMatch(of: /Library (\S+) \(which is needed by .*\) not found/) { notFound = (String(match.1), line) }
            // A missing library only stops the program when this follows.
            if line.contains(/Importing dlls for .* failed, status c0000135/), let notFound { missing = notFound }
        }
    }
}

extension LogFile {
    /// The end of the log as text. Logs can get very long.
    public func text(limit: Int = 2 << 20) -> String {
        guard let file = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? file.close() }
        let end = (try? file.seekToEnd()) ?? 0
        try? file.seek(toOffset: end > UInt64(limit) ? end - UInt64(limit) : 0)
        return String(decoding: (try? file.readToEnd()) ?? Data(), as: UTF8.self)
    }
}
