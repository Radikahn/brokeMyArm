import Foundation

/// What a `SpeedReport` says in everyday words: how well the game ran, what held it
/// back and what to try. It says only what the report itself shows.
public struct SpeedVerdict: Hashable, Sendable {
    public enum Cause: String, Hashable, Sendable {
        /// Other programs kept the Mac busy, or it was too hot.
        case busyMac = "busy_mac"
        case graphicsChip = "graphics_chip"
        case processor
        case wineServer = "wine_server"
        /// It ran at a round limit.
        case nothing
        case unclear
        case freezes
    }

    public struct Finding: Hashable, Sendable {
        public var cause: Cause
        /// What happened.
        public var what: String
        /// What to try. Empty if there is nothing.
        public var advice: String
    }

    /// Such as "59.8 frames a second, 2 short freezes".
    public let summary: String
    /// Never empty. What makes the others doubtful comes first.
    public let findings: [Finding]

    public init(_ report: SpeedReport) {
        let freezes = Self.freezes(report)
        // With freezes, the longest frame is one of them.
        let kind = report.longestMS <= 100 ? "short freeze" : "freeze"
        summary = "\(Self.number(report.averageFPS)) frames a second, "
            + (freezes == 0 ? "no freezes" : "\(freezes) \(kind)\(freezes == 1 ? "" : "s")")

        var findings: [Finding] = []
        if !report.isQuiet {
            // Without a single sample of the processors, nobody knows what else ran.
            findings.append(report.processorShares.isEmpty
                ? Finding(cause: .busyMac, what: "The recording was too short to tell whether other programs kept the Mac busy.",
                          advice: "Measure again and play a little longer.")
                : Finding(cause: .busyMac, what: "Other programs kept the Mac busy, or it was too hot. That can make a game slower than it is.",
                          advice: "Quit what else runs, let the Mac cool down, and measure again."))
        }
        findings.append(Self.limit(report))
        if freezes > 0 {
            let longest = Self.number(max(0.1, report.longestMS / 1000))
            findings.append(Finding(
                cause: .freezes,
                what: freezes == 1 ? "It froze once, for \(longest) seconds." : "It froze \(freezes) times, the longest for \(longest) seconds.",
                advice: "Freezes often come the first time something new appears, while its graphics are prepared. "
                    + "Play the same part again and measure once more. Loading screens count too."))
        }
        self.findings = findings
    }

    private static func freezes(_ report: SpeedReport) -> Int { report.freezes ?? report.over50MS }

    /// What kept it from running faster.
    private static func limit(_ report: SpeedReport) -> Finding {
        // The frames of a game that a limit holds nearly all take exactly as long as it allows.
        let limits = [30, 60, 120] + [report.refreshRate?.rounded()].compactMap { $0.map(Int.init) }
        // Freezes are told apart, so what a limit holds is judged by the other frames.
        let rest = report.seconds - (report.freezeSeconds ?? 0)
        let betweenFreezes = report.freezeSeconds != nil && rest > 0 ? Double(report.frames - freezes(report)) / rest : report.averageFPS
        if let limit = limits.first(where: { abs(report.medianMS * Double($0) / 1000 - 1) <= 0.02 && betweenFreezes >= 0.93 * Double($0) }) {
            return Finding(
                cause: .nothing,
                what: (freezes(report) > 0 ? "Apart from the freezes, nothing" : "Nothing") + " held it back: it kept to \(limit) frames a second, "
                    + "which is most likely a limit of the game, of its settings or of the display.",
                advice: "")
        }
        // Freezes make the average longer and vertical sync makes the median jump, so take the shorter.
        let frame = min(report.medianMS, 1000 / report.averageFPS)
        let isWaitingForChip = report.gpuMS.map { $0 >= 0.8 * frame } ?? false
        if let gpu = report.gpuMS, isWaitingForChip {
            return Finding(
                cause: .graphicsChip,
                what: "The graphics chip held it back: it needed \(number(gpu)) of the \(number(frame)) milliseconds that a frame took.",
                advice: "Lower the resolution or the graphics settings in the game's own settings.")
        }
        // Each of these runs on one core only, or says how many it used.
        let server = report.processorShares["wineserver"] ?? 0
        if server >= 0.8 {
            return Finding(
                cause: .wineServer,
                what: "Wine's server, which the game has to ask about many things, kept \(Int((min(1, server) * 100).rounded()))% of a processor core busy.",
                advice: "There is no setting in the game for this.")
        }
        let ofTheMac = ["WindowServer", "coreaudiod", "wineserver"]
        let busiest = report.processorShares.filter { !ofTheMac.contains($0.key) }.max { ($0.value, $1.key) < ($1.value, $0.key) }
        if let busiest, busiest.value >= 0.9 {
            return Finding(
                cause: .processor,
                what: "The processor was probably what held it back: \(PlainText.clean(busiest.key, limit: 60)) kept \(number(busiest.value)) cores busy"
                    + (report.gpuMS == nil ? "." : ", and the graphics chip had time to spare."),
                advice: "A lower resolution won't help much. Turn down what fills the game's world, such as traffic, crowds or view distance, "
                    + "and quit other programs.")
        }
        return Finding(cause: .unclear, what: "The recording doesn't show what held it back. The game may limit its frame rate itself.", advice: "")
    }

    private static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)).grouping(.never).locale(Locale(identifier: "en_US")))
    }
}

extension MethodAdvice {
    /// Only what DXMT draws shows its frames to Metal's overlay.
    public func isDrawnByDXMT(_ game: Game) -> Bool {
        let method: GraphicsMethod? = if case .method(let id) = game.graphicsMethod { self[id].method } else { recommended }
        return method?.id == .dxmt
    }
}
