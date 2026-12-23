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
public struct FrameLog: Hashable, Sendable {
    public struct Frame: Hashable, Sendable {
        /// When it was shown, give or take the time until the line was written.
        public var shown: Date
        public var intervalMS: Double
        public var gpuMS: Double
    }

    /// By process ID on the Mac. A launcher and its game are two of them.
    public private(set) var frames: [Int32: [Frame]] = [:]
    /// Frames that were shown but whose line is missing or damaged, because several
    /// programs write to the same log.
    public private(set) var missing: [Int32: Int] = [:]

    private var lastNumber: [Int32: Int] = [:]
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
        if let before = lastNumber[process], last > before { missing[process, default: 0] += max(0, last - before - count) }
        lastNumber[process] = last

        var shown = written
        var new: [Frame] = []
        for index in stride(from: values.count - 2, to: 1, by: -2) {
            new.append(Frame(shown: shown, intervalMS: values[index], gpuMS: values[index + 1]))
            shown -= values[index] / 1000
        }
        frames[process, default: []] += new.reversed()
    }

    /// The process that showed the most frames: the game rather than its launcher.
    public var busiest: Int32? { frames.max { $0.value.count < $1.value.count }?.key }
}
