import Foundation

/// What the person lets assistants such as Claude do through `bma mcp`. Only the
/// app changes this. No tool can.
public struct AssistantSettings: Codable, Hashable, Sendable {
    public var isOn = true
    /// Ask in the app before something risky: turning a sandbox off, deleting
    /// something, or running a program that isn't in the library yet.
    public var asksFirst = true

    public init(isOn: Bool = true, asksFirst: Bool = true) {
        self.isOn = isOn
        self.asksFirst = asksFirst
    }

    /// A setting that a file doesn't have yet keeps its default.
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        isOn = try fields.decodeIfPresent(Bool.self, forKey: .isOn) ?? true
        asksFirst = try fields.decodeIfPresent(Bool.self, forKey: .asksFirst) ?? true
    }
}

/// A question from an assistant that only a person can answer, in the app.
public struct Approval: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    /// What the assistant's program calls itself, such as "Claude Code". Not verified.
    public let client: String
    /// A question, such as "Delete the bottle "Tiny Orbit"?"
    public let title: String
    /// What exactly happens after a yes.
    public let message: String
    public let created: Date
    public let expires: Date
    let asker: ProcessIdentity?

    init(client: String, title: String, message: String, limit: TimeInterval) {
        id = UUID()
        self.client = PlainText.clean(client, limit: 60)
        self.title = PlainText.clean(PlainText.visible(title), limit: Self.titleLimit)
        self.message = PlainText.clean(PlainText.visible(message, keepsLines: true), limit: Self.messageLimit, keepsLines: true)
        // Whole seconds, so that writing and reading it changes nothing.
        created = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded())
        expires = created.addingTimeInterval(limit)
        asker = ProcessIdentity(pid: getpid())
    }

    static let titleLimit = 300, messageLimit = 2000

    /// Whether the person would see all of it. A question that is cut off could leave out
    /// what matters most.
    public static func fits(title: String, message: String) -> Bool {
        // Any number of accents on a letter count as one character.
        PlainText.visible(title).unicodeScalars.count <= titleLimit && PlainText.visible(message, keepsLines: true).unicodeScalars.count <= messageLimit
    }

    var isCurrent: Bool { expires > .now && asker?.isAlive == true }
}

/// Settings for assistants, and the questions they have for the person. `bma mcp`
/// and the app are separate programs, so everything goes through files.
public struct AssistantStore: Sendable {
    public enum Answer: Sendable { case allowed, denied, noAnswer }

    public let directory: URL
    private var settingsFile: URL { directory.appending(path: "settings.json") }
    private var questions: URL { directory.appending(path: "questions", directoryHint: .isDirectory) }

    public init(directory: URL) { self.directory = directory }

    // MARK: Settings

    /// A file that can't be read turns assistants off. It could have said so.
    public func settings() -> AssistantSettings {
        guard FileManager.default.fileExists(atPath: settingsFile.path) else { return AssistantSettings() }
        guard let data = try? Data(contentsOf: settingsFile), let settings = try? JSONDecoder().decode(AssistantSettings.self, from: data) else {
            return AssistantSettings(isOn: false)
        }
        return settings
    }

    public func save(_ settings: AssistantSettings) throws {
        try write(settings, to: settingsFile)
    }

    // MARK: Asking, in the server

    /// Asks the person and waits. No answer means no.
    /// - Parameter asked: Called once the app can find the question, to open the app.
    public func ask(_ title: String, message: String, client: String, limit: Duration = .seconds(300), asked: @Sendable () async -> Void = {}) async throws -> Answer {
        let approval = Approval(client: client, title: title, message: message, limit: TimeInterval(limit.components.seconds))
        let question = file(approval, "question"), answer = file(approval, "answer")
        // Also when the task is cancelled, which takes the question back.
        defer { for url in [question, answer] { unlink(url.path) } }
        try write(approval, to: question)
        await asked()
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
            guard let data = try? Data(contentsOf: answer) else { continue }
            // It has to be an answer to what we asked, word for word.
            guard let reply = try? JSONDecoder().decode(Reply.self, from: data), reply.question == approval else { return .denied }
            return reply.isAllowed ? .allowed : .denied
        }
        return .noAnswer
    }

    // MARK: Answering, in the app

    /// Questions that are still waiting for an answer, oldest first.
    public func pending() -> [Approval] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: questions.path)) ?? []
        return names.filter { $0.hasSuffix(".question") }.compactMap { name -> Approval? in
            guard let data = try? Data(contentsOf: questions.appending(path: name)), let approval = try? JSONDecoder().decode(Approval.self, from: data),
                  name == file(approval, "question").lastPathComponent, approval.isCurrent,
                  !FileManager.default.fileExists(atPath: file(approval, "answer").path) else { return nil }
            return approval
        }.sorted { ($0.created, $0.id.uuidString) < ($1.created, $1.id.uuidString) }
    }

    /// Only call this for a person who has read the question.
    public func answer(_ question: Approval, isAllowed: Bool) throws {
        guard question.isCurrent else { return }
        try write(Reply(question: question, isAllowed: isAllowed), to: file(question, "answer"))
    }

    private struct Reply: Codable {
        let question: Approval
        let isAllowed: Bool
    }

    private func file(_ approval: Approval, _ kind: String) -> URL { questions.appending(path: "\(approval.id.uuidString).\(kind)") }

    private func write(_ value: some Encodable, to file: URL) throws {
        do {
            let folder = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(value).write(to: file, options: .atomic)
        } catch {
            throw CoreError.fileProblem(action: "write", path: file.path, reason: error.localizedDescription)
        }
    }
}

extension Workspace {
    /// Next to the bottles, so that a workspace for tests has its own.
    public var assistants: AssistantStore {
        AssistantStore(directory: bottles.directory.appending(path: ".assistants", directoryHint: .isDirectory))
    }
}

/// Makes text from Windows programs safe to show and to pass on.
public enum PlainText {
    /// For a question about something: shows characters that can't be seen as their code,
    /// because `set<U+200B>up.exe` isn't `setup.exe`. The same for a pile of accents on
    /// one letter, which would cover the lines above.
    public static func visible(_ text: String, keepsLines: Bool = false) -> String {
        var marks = 0
        return text.unicodeScalars.map { scalar in
            marks = isMark(scalar) ? marks + 1 : 0
            return switch scalar.properties.generalCategory {
            case .control where scalar == "\n" && keepsLines: "\n"
            case .control, .lineSeparator, .paragraphSeparator: " "
            case .format, .surrogate, .privateUse, .unassigned, _ where marks > markLimit: "<U+" + String(scalar.value, radix: 16, uppercase: true) + ">"
            default: String(scalar)
            }
        }.joined()
    }

    /// More than any language puts on one letter.
    private static let markLimit = 6
    private static func isMark(_ scalar: Unicode.Scalar) -> Bool { [.nonspacingMark, .enclosingMark].contains(scalar.properties.generalCategory) }

    /// Removes characters that can't be seen or that change the direction of the text
    /// around them, and shortens it.
    public static func clean(_ text: String, limit: Int, keepsLines: Bool = false) -> String {
        var result = String.UnicodeScalarView(), marks = 0, count = 0, isCut = false
        for scalar in text.unicodeScalars {
            // Some letters join to one character without end.
            count += 1
            if count > limit * 5 { isCut = true; break }
            marks = isMark(scalar) ? marks + 1 : 0
            switch scalar.properties.generalCategory {
            case .control where scalar == "\n" && keepsLines: result.append(scalar)
            case .control, .lineSeparator, .paragraphSeparator: result.append(" ")
            case .format, .surrogate, .privateUse, .unassigned, _ where marks > markLimit: break
            default: result.append(scalar)
            }
        }
        let cleaned = String(result)
        return cleaned.count > limit || isCut ? cleaned.prefix(limit) + "…" : cleaned
    }
}
