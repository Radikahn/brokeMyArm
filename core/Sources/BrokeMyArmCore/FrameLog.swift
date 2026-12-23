import Foundation

/// The frames that Metal's overlay wrote to a program's output.
///
/// With `MTL_HUD_ENABLED` and `MTL_HUD_LOG_ENABLED`, a program writes about one line
/// a second to its error output, also in the sandbox:
///
///     2026-12-22 13:48:40.661 wine[56172:22444296] metal-HUD: 200,36.38,140.56,8.33,0.15,8.33,0.13
///
/// After the number of the line's last frame and the memory for graphics and for the
/// process come two numbers for each frame, in milliseconds: how long the picture
/// before it was on the display, and how long the graphics chip worked on it.
///
/// The overlay often leaves out a picture that stayed for longer than about 200 ms, and
/// sometimes lists it. When it's left out, the frame numbers skip it and the line comes
/// later by its length, which is how it's found again.
public struct FrameLog: Hashable, Sendable {
    public struct Frame: Hashable, Sendable {
        /// When it was shown, give or take the time until the line was written.
        public var shown: Date
        public var intervalMS: Double
        public var gpuMS: Double
    }

    /// By process ID on the Mac. A launcher and its game are two of them.
    public private(set) var frames: [Int32: [Frame]] = [:]
    /// Frames that were shown but whose time nobody knows: their line is missing or
    /// damaged, because several programs write to the same log, or the overlay left out
    /// more than one, and all their time went into one freeze.
    public private(set) var missing: [Int32: Int] = [:]

    private var lastNumber: [Int32: Int] = [:]
    private var lastWritten: [Int32: Date] = [:]
    private let clock: DateFormatter

    public static func == (a: Self, b: Self) -> Bool { a.frames == b.frames && a.missing == b.missing }
    public func hash(into hasher: inout Hasher) { hasher.combine(frames) }

    /// `timeZone` is the one the program ran in.
    public init(_ log: String = "", timeZone: TimeZone = .current) {
        clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = timeZone
        clock.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        for line in log.split(whereSeparator: \.isNewline) { add(line) }
    }

    /// The settings that make a program write these lines. The overlay itself is
    /// invisible.
    public static let environment = [
        "MTL_HUD_ENABLED": "1", "MTL_HUD_LOG_ENABLED": "1", "MTL_HUD_OPACITY": "0", "MTL_HUD_DISABLE_MENU_BAR": "1",
    ]

    /// `environment`, but with the overlay on the picture if someone asked to see it.
    static func recording(showsOverlay: Bool) -> [String: String] {
        showsOverlay ? environment.filter { $0.key.hasPrefix("MTL_HUD_LOG") || $0.key == "MTL_HUD_ENABLED" } : environment
    }

    mutating func add(_ line: Substring) {
        guard line.contains("metal-HUD: ") else { return }
        // Another program's text can come right before the time.
        let pattern = /(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{3})\S* [^\[\]]*\[(\d+):[0-9a-fA-Fx]+\] (?:\[[^\]]*\] )?metal-HUD: (\d+),([0-9.,]+)$/
        guard let match = line.firstMatch(of: pattern),
              let process = Int32(match.2), let last = Int(match.3), let written = clock.date(from: String(match.1)) else { return }
        let parts = match.4.split(separator: ",", omittingEmptySubsequences: false)
        let values = parts.compactMap { Double($0) }
        // Memory for graphics, memory for the process, then pairs.
        guard values.count == parts.count, values.count >= 4, values.count.isMultiple(of: 2) else { return }
        let count = (values.count - 2) / 2
        var frozen: Frame?
        if let before = lastNumber[process], last > before {
            var lost = max(0, last - before - count)
            // A line that is lost as a whole takes many more frames with it than a freeze.
            if (1...10).contains(lost), let then = lastWritten[process] {
                func column(_ first: Int) -> [Double] { stride(from: first, to: values.count, by: 2).map { values[$0] } }
                let listed = column(2).reduce(0, +)
                let others = Double(lost - 1) * column(2).sorted()[count / 2]
                let left = written.timeIntervalSince(then) * 1000 - listed - others
                // Less than this is the lines' own unevenness, and the overlay lists such frames.
                if left >= 150 {
                    frozen = Frame(shown: written - listed / 1000, intervalMS: left, gpuMS: column(3).sorted()[count / 2])
                    lost -= 1
                }
            }
            missing[process, default: 0] += lost
        }
        lastNumber[process] = last
        lastWritten[process] = written

        var shown = written
        var new: [Frame] = []
        for index in stride(from: values.count - 2, to: 1, by: -2) {
            new.append(Frame(shown: shown, intervalMS: values[index], gpuMS: values[index + 1]))
            shown -= values[index] / 1000
        }
        frames[process, default: []] += (frozen.map { [$0] } ?? []) + new.reversed()
    }

    /// The process that showed the most frames: the game rather than its launcher.
    public var busiest: Int32? { frames.max { $0.value.count < $1.value.count }?.key }
}
