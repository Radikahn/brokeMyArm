import Foundation

/// How fast a program ran, frame by frame. Made by `bma speed` and `tools/speed-test`.
public struct SpeedReport: Codable, Hashable, Sendable {
    public var program: String
    public var engine: String
    public var started: Date
    public var seconds: Double
    public var width: Int?
    public var height: Int?
    /// Of the display, in hertz.
    public var refreshRate: Double?

    public var frames: Int
    public var averageFPS: Double
    /// Frames a second during the slowest 1% of frames.
    public var slowestPercentFPS: Double
    public var medianMS: Double
    /// The average of the slowest 1% of frames.
    public var slowestPercentMS: Double
    public var longestMS: Double
    /// Frames that stayed on the display for longer than this: visible freezes.
    public var over50MS: Int
    public var over100MS: Int
    /// Frames that took over 50 ms and at least three times as long as the median one:
    /// a slow game's frames aren't freezes. Nil in a report from before this was counted.
    public var freezes: Int?
    /// How long those took together.
    public var freezeSeconds: Double?
    /// How long the graphics chip worked on a frame, on average.
    public var gpuMS: Double?
    /// New shaders, which had to be compiled. Nil if nobody counted.
    public var shadersCompiled: Int?
    /// By program. 1.0 is one processor core.
    public var processorShares: [String: Double]
    /// Whether nothing else kept the Mac busy. If something did, the numbers don't count.
    public var isQuiet: Bool

    /// Nil without frames.
    public init?(
        program: String, engine: String, frames: [FrameLog.Frame], width: Int? = nil, height: Int? = nil, refreshRate: Double? = nil,
        shadersCompiled: Int? = nil, processorShares: [String: Double] = [:], isQuiet: Bool
    ) {
        let intervals = frames.map(\.intervalMS).sorted()
        guard let first = frames.first, let longest = intervals.last, longest > 0 else { return nil }
        let total = intervals.reduce(0, +)
        // At least one frame, also of fewer than a hundred.
        let slowest = intervals.suffix(max(1, Int((Double(intervals.count) / 100).rounded())))
        self.program = program
        self.engine = engine
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
        self.shadersCompiled = shadersCompiled
        self.processorShares = processorShares
        self.isQuiet = isQuiet
        started = first.shown - first.intervalMS / 1000
        seconds = total / 1000
        self.frames = intervals.count
        averageFPS = Double(intervals.count) * 1000 / total
        medianMS = intervals.count.isMultiple(of: 2)
            ? (intervals[intervals.count / 2 - 1] + intervals[intervals.count / 2]) / 2 : intervals[intervals.count / 2]
        slowestPercentMS = slowest.reduce(0, +) / Double(slowest.count)
        slowestPercentFPS = 1000 / slowestPercentMS
        longestMS = longest
        over50MS = intervals.count { $0 > 50 }
        over100MS = intervals.count { $0 > 100 }
        let median = medianMS, stalls = intervals.filter { $0 > 50 && $0 >= 3 * median }
        freezes = stalls.count
        freezeSeconds = stalls.reduce(0, +) / 1000
        gpuMS = frames.map(\.gpuMS).reduce(0, +) / Double(frames.count)
    }
}
