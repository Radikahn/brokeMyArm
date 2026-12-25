import BrokeMyArmCore
import Foundation

/// Something an assistant can do. `core/README.md` explains how to add one.
public struct Tool: Sendable {
    /// Tells the assistant's program how careful to be.
    public enum Effect: Sendable {
        case reads
        case changes
        /// Something can be lost, such as unsaved progress.
        case destroys
    }

    public let name: String
    /// For people, in the assistant's program.
    public let title: String
    /// For the model: what it does, when to use it, and what to do next.
    public let description: String
    public let effect: Effect
    public let parameters: [Parameter]
    let run: @Sendable (ToolCall) async throws -> JSON

    public init(_ name: String, title: String, _ effect: Effect, _ description: String, parameters: [Parameter] = [],
                run: @escaping @Sendable (ToolCall) async throws -> JSON) {
        self.name = name
        self.title = title
        self.effect = effect
        self.description = description
        self.parameters = parameters
        self.run = run
    }

    var definition: JSON {
        [
            "name": .string(name), "title": .string(title), "description": .string(description),
            "inputSchema": [
                "type": "object", "additionalProperties": false,
                "properties": .object(Dictionary(uniqueKeysWithValues: parameters.map { ($0.name, $0.schema) })),
                "required": .strings(parameters.filter(\.isRequired).map(\.name)),
            ],
            "annotations": [
                "title": .string(title), "readOnlyHint": .bool(effect == .reads), "destructiveHint": .bool(effect == .destroys), "openWorldHint": false,
            ],
        ]
    }
}

public struct Parameter: Sendable {
    enum Kind: Sendable {
        case text(choices: [String])
        case number(ClosedRange<Int>)
        case numbers(ClosedRange<Int>)
        case flag
        case texts
        /// Names with a text each, or null to remove that name.
        case map
    }

    let name: String
    let description: String
    let kind: Kind
    var isRequired = false

    /// - Parameter choices: The only values that are allowed, if there is a fixed list.
    public static func text(_ name: String, _ description: String, choices: [String] = []) -> Parameter {
        Parameter(name: name, description: description, kind: .text(choices: choices))
    }
    public static func number(_ name: String, _ description: String, in range: ClosedRange<Int>) -> Parameter {
        Parameter(name: name, description: description, kind: .number(range))
    }
    /// A list of them.
    public static func numbers(_ name: String, _ description: String, in range: ClosedRange<Int>) -> Parameter {
        Parameter(name: name, description: description, kind: .numbers(range))
    }
    public static func flag(_ name: String, _ description: String) -> Parameter { Parameter(name: name, description: description, kind: .flag) }
    public static func texts(_ name: String, _ description: String) -> Parameter { Parameter(name: name, description: description, kind: .texts) }
    public static func map(_ name: String, _ description: String) -> Parameter { Parameter(name: name, description: description, kind: .map) }

    public var required: Parameter {
        var copy = self
        copy.isRequired = true
        return copy
    }

    var schema: JSON {
        var schema: [String: JSON] = ["description": .string(description)]
        switch kind {
        case .text(let choices):
            schema["type"] = "string"
            if !choices.isEmpty { schema["enum"] = .strings(choices) }
        case .number(let range):
            schema["type"] = "integer"
            schema["minimum"] = .int(range.lowerBound)
            schema["maximum"] = .int(range.upperBound)
        case .numbers(let range):
            schema["type"] = "array"
            schema["items"] = ["type": "integer", "minimum": .int(range.lowerBound), "maximum": .int(range.upperBound)]
        case .flag: schema["type"] = "boolean"
        case .texts:
            schema["type"] = "array"
            schema["items"] = ["type": "string"]
        case .map:
            schema["type"] = "object"
            schema["additionalProperties"] = ["type": ["string", "null"]]
        }
        return .object(schema)
    }

    /// What's wrong with a value, or nil.
    func problem(with value: JSON) -> String? {
        switch kind {
        case .text(let choices):
            guard let text = value.text else { return "\"\(name)\" has to be a text." }
            return choices.isEmpty || choices.contains(text) ? nil : "\"\(name)\" can be: \(choices.joined(separator: ", "))."
        case .number(let range):
            return value.number.map(range.contains) == true ? nil : "\"\(name)\" has to be a whole number from \(range.lowerBound) to \(range.upperBound)."
        case .numbers(let range):
            return value.items?.allSatisfy { $0.number.map(range.contains) == true } == true ? nil
                : "\"\(name)\" has to be a list of whole numbers from \(range.lowerBound) to \(range.upperBound), such as [\(range.lowerBound), \(range.upperBound)]."
        case .flag: return value.flag != nil ? nil : "\"\(name)\" has to be true or false."
        case .texts: return value.items?.allSatisfy { $0.text != nil } == true ? nil : "\"\(name)\" has to be a list of texts, such as [\"a\", \"b\"]."
        case .map:
            return value.members?.values.allSatisfy { $0 == .null || $0.text != nil } == true ? nil
                : "\"\(name)\" has to be an object with a text for each name, or null to remove a name."
        }
    }
}

/// An error whose text tells the model what to do instead.
public struct ToolError: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }

    init(_ error: any Error) {
        switch error {
        case let error as ToolError: self = error
        case let error as CoreError: message = PlainText.clean(error.description, limit: 4000, keepsLines: true) + Self.advice(for: error)
        case is CancellationError: message = "This was cancelled."
        default: message = error.localizedDescription
        }
    }

    private static func advice(for error: CoreError) -> String {
        switch error {
        case .bottleRunning, .bottleModeConflict, .bottleEngineConflict, .folderOutOfReach, .updateWaits:
            " The tool for that is stop_bottle. It ends the programs by force, so ask the person first if someone may be playing."
        case .gameRunning: " read_log shows its messages, and stop_bottle ends it by force."
        case .bottleNotFound, .gameNotFound: " list_library shows what there is."
        case .engineNotFound, .engineCannotRun, .noSuitableMethod, .methodUnavailable: " get_game shows the methods and engines that suit a game."
        default: ""
        }
    }
}

/// One use of a tool: what the model passed, and what the tool can work with.
public struct ToolCall: Sendable {
    public let workspace: Workspace
    /// What the assistant's program calls itself.
    public let client: String
    let tool: Tool
    let arguments: [String: JSON]
    let server: ServerParts

    /// Checks the arguments, so that tools can rely on them.
    init(_ tool: Tool, arguments: JSON?, client: String, server: ServerParts) throws {
        guard let given = arguments == .null ? [:] : (arguments ?? [:]).members else { throw ToolError("The arguments have to be a JSON object.") }
        // Some models pass null for what they leave out.
        let arguments = given.filter { $0.value != .null }
        for name in given.keys.sorted() where !tool.parameters.contains(where: { $0.name == name }) {
            let known = tool.parameters.map(\.name).joined(separator: ", ")
            throw ToolError("\(tool.name) has no parameter \"\(PlainText.clean(name, limit: 100))\"." + (known.isEmpty ? " It has none." : " It has: \(known)."))
        }
        for parameter in tool.parameters {
            if let value = arguments[parameter.name] {
                if let problem = parameter.problem(with: value) { throw ToolError(problem) }
            } else if parameter.isRequired {
                throw ToolError("\(tool.name) needs \"\(parameter.name)\": \(parameter.description)")
            }
        }
        self.tool = tool
        self.arguments = arguments
        self.client = client
        self.server = server
        workspace = server.workspace
    }

    // MARK: Arguments

    public func text(_ name: String) -> String? { arguments[name]?.text }
    public func number(_ name: String) -> Int? { arguments[name]?.number }
    public func numbers(_ name: String) -> [Int]? { arguments[name]?.items?.compactMap(\.number) }
    public func flag(_ name: String) -> Bool? { arguments[name]?.flag }
    public func texts(_ name: String) -> [String]? { arguments[name]?.items?.compactMap(\.text) }
    /// A name whose value is nil has to be removed.
    public func map(_ name: String) -> [String: String?]? { arguments[name]?.members?.mapValues(\.text) }

    /// For a parameter that is `required`.
    public func required(_ name: String) throws -> String {
        guard let text = text(name) else { throw ToolError("\(tool.name) needs \"\(name)\".") }
        return text
    }

    // MARK: Things to do

    /// Does something that can take longer than a few seconds. The answer comes after
    /// `patience` at the latest, and the work goes on: the model follows it with
    /// `wait_for_job`. An identical call joins the work that is already under way.
    public func job(_ title: String, key: String? = nil, patience: Duration? = nil, canCancel: Bool = true, _ work: @escaping @Sendable (Job) async throws -> JSON) async throws -> JSON {
        let key = key ?? tool.name + JSON.object(arguments).line
        let job = await server.jobs.start(title, key: key, client: client, canCancel: canCancel, server: server, work)
        return try await job.wait(patience ?? server.patience)
    }
}

/// What all tools of a server share.
struct ServerParts: Sendable {
    let workspace: Workspace
    let app: AppOpener
    let jobs = Jobs()
    let runs = Runs()
    let started = Started()
    /// How long a call waits for a job. The shortest limit of a client that we know of
    /// is 60 seconds.
    var patience = Duration.seconds(20)
    var approvalLimit = Duration.seconds(300)
    /// What measures the Mac for `measure_speed`. Tests replace it.
    var meter: any SystemMeter = MacMeter()
}
