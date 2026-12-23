import Foundation

/// A program that someone plays, as listed in its bottle's settings.
public struct Game: Identifiable, Codable, Hashable, Sendable {
    /// Unique within its bottle. A copy of the bottle has the same IDs.
    public let id: UUID
    public var name: String
    /// A Windows path on the bottle's C drive or in one of its folders, such as
    /// `C:\Games\Name\game.exe`.
    public var program: String
    /// The folder that holds the whole game, as a Windows path. Nil if it isn't known.
    public var folder: String?
    public var arguments: [String]
    public var graphicsMethod: MethodChoice
    /// The size of the Windows desktop that the game runs in, as one Mac window.
    /// Nil lets the game make its own windows and ask for full screen.
    public var desktop: DesktopSize?
    /// The window of that desktop starts in full screen. It takes an engine with
    /// `showsDesktopsAtAnySize`, and does nothing without a desktop.
    public var startsInFullScreen: Bool
    /// Metal's overlay with the frame rate, for a game that DXMT draws. See `frameRateProblem`.
    public var showsFrameRate: Bool
    /// Frames a second that a game that DXMT draws runs at most. Nil for the game's own.
    public var frameRateLimit: Int?
    public var added: Date
    public var lastPlayed: Date?
    /// The file number of `folder`, if BrokeMyArm made it. Removing the game may delete
    /// only such a folder.
    public internal(set) var madeFolder: UInt64?
    /// When it was made. FAT disks give a new folder the number of one that was deleted.
    var madeFolderDate: Date?
    /// Where an installer put the game, as a Windows path. The registry says so too, so
    /// this place has to keep leading to the game when it's moved.
    public internal(set) var installedFolder: String?

    public init(id: UUID = UUID(), name: String, program: String, folder: String? = nil, arguments: [String] = [],
                graphicsMethod: MethodChoice = .automatic, desktop: DesktopSize? = .standard, startsInFullScreen: Bool = false, showsFrameRate: Bool = false,
                added: Date = .now, lastPlayed: Date? = nil) {
        self.id = id
        self.name = name
        self.program = program
        self.folder = folder
        self.arguments = arguments
        self.graphicsMethod = graphicsMethod
        self.desktop = desktop
        self.startsInFullScreen = startsInFullScreen
        self.showsFrameRate = showsFrameRate
        self.added = added
        self.lastPlayed = lastPlayed
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, program, folder, arguments, graphicsMethod, desktop, startsInFullScreen = "fullScreen", showsFrameRate = "frameRate", frameRateLimit, added, lastPlayed, madeFolder, madeFolderDate, installedFolder
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        program = try c.decode(String.self, forKey: .program)
        folder = try c.decodeIfPresent(String.self, forKey: .folder)
        arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? []
        graphicsMethod = try c.decodeIfPresent(MethodChoice.self, forKey: .graphicsMethod) ?? .automatic
        desktop = try c.decodeIfPresent(DesktopSize.self, forKey: .desktop)
        startsInFullScreen = try c.decodeIfPresent(Bool.self, forKey: .startsInFullScreen) ?? false
        showsFrameRate = try c.decodeIfPresent(Bool.self, forKey: .showsFrameRate) ?? false
        frameRateLimit = try c.decodeIfPresent(Int.self, forKey: .frameRateLimit)
        added = try c.decodeIfPresent(Date.self, forKey: .added) ?? .distantPast
        lastPlayed = try c.decodeIfPresent(Date.self, forKey: .lastPlayed)
        madeFolder = try c.decodeIfPresent(UInt64.self, forKey: .madeFolder)
        madeFolderDate = try c.decodeIfPresent(Date.self, forKey: .madeFolderDate)
        installedFolder = try c.decodeIfPresent(String.self, forKey: .installedFolder)
    }

    /// Notes that BrokeMyArm made the game's folder.
    mutating func made(_ path: String) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return (madeFolder, madeFolderDate) = (nil, nil) }
        madeFolder = UInt64(info.st_ino)
        madeFolderDate = Date(timeIntervalSince1970: TimeInterval(info.st_birthtimespec.tv_sec))
    }

    func isMade(_ info: stat) -> Bool {
        guard info.st_mode & S_IFMT == S_IFDIR, UInt64(info.st_ino) == madeFolder else { return false }
        guard let madeFolderDate else { return true }
        // Those disks also keep local time, so in summer it's an hour off.
        return (info.st_birthtimespec.tv_sec - Int(madeFolderDate.timeIntervalSince1970)) % 3600 == 0
    }

    /// The file name of the program, such as `game.exe`.
    public var programName: String { program.split(separator: "\\").last.map(String.init) ?? program }

    func validate() throws {
        func fail(_ reason: String) -> CoreError { .invalidSetting(reason: reason) }
        try Self.validateName(name)
        for path in [program, folder, installedFolder].compactMap({ $0 }) where path.wholeMatch(of: /[C-Yc-y]:\\.+/) == nil || path.contains(where: Self.isUnprintable) {
            throw fail("\"\(path)\" isn't a path on the bottle's C drive or in one of its folders, such as C:\\Games\\game.exe")
        }
        if arguments.contains(where: { $0.contains("\0") }) { throw fail("the arguments of \"\(name)\" contain a character that isn't allowed") }
        if let frameRateLimit, !Self.frameRateLimits.contains(frameRateLimit) {
            throw fail("a frame rate limit of \(frameRateLimit) isn't one of \(Self.frameRateLimits.map(String.init).joined(separator: ", "))")
        }
        if let desktop, !desktop.isValid {
            throw fail("a window of \(desktop) isn't possible. Use sizes from \(DesktopSize.limits.lowerBound) to \(DesktopSize.limits.upperBound)")
        }
    }

    public static func validateName(_ name: String) throws {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw CoreError.invalidSetting(reason: "the game needs a name") }
        if name.count > 100 { throw CoreError.invalidSetting(reason: "the game's name is longer than 100 characters") }
        if name.contains(where: isUnprintable) { throw CoreError.invalidSetting(reason: "the game's name contains characters that can't be shown") }
    }

    private static func isUnprintable(_ character: Character) -> Bool {
        character.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }
}

/// The size of Wine's virtual desktop, written `1280x720`.
public struct DesktopSize: Codable, Hashable, Sendable, CustomStringConvertible {
    public var width: Int
    public var height: Int

    static let limits = 200...16384
    /// The size that the first game was tested with.
    public static let standard = DesktopSize(width: 1280, height: 720)

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public init?(_ text: String) {
        guard let match = text.wholeMatch(of: /(\d{1,5})x(\d{1,5})/), let width = Int(match.1), let height = Int(match.2) else { return nil }
        self.init(width: width, height: height)
    }

    public var isValid: Bool { Self.limits.contains(width) && Self.limits.contains(height) }
    public var description: String { "\(width)x\(height)" }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let size = DesktopSize(text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "\"\(text)\" isn't a size such as 1280x720")
        }
        self = size
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// Turns command-line text into arguments and back, for people who type them in one field.
public enum ArgumentText {
    /// Splits at spaces, except inside double quotes.
    public static func split(_ text: String) -> [String] {
        var result: [String] = [], current = "", isQuoted = false, hasStarted = false
        for character in text {
            if character == "\"" {
                isQuoted.toggle()
                hasStarted = true
            } else if character.isWhitespace && !isQuoted {
                if hasStarted { result.append(current) }
                current = ""
                hasStarted = false
            } else {
                current.append(character)
                hasStarted = true
            }
        }
        if hasStarted { result.append(current) }
        return result
    }

    public static func join(_ arguments: [String]) -> String {
        arguments.map { $0.isEmpty || $0.contains(where: \.isWhitespace) ? "\"\($0)\"" : $0 }.joined(separator: " ")
    }
}
