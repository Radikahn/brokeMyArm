import BrokeMyArmCore
import BrokeMyArmTestSupport
import Foundation
import Synchronization
import Testing
@testable import BrokeMyArmMCP

/// A server with a workspace of its own, a stand-in for Wine and one game in it.
final class TestServer: Sendable {
    let test: TestWorkspace
    let server: MCPServer
    let ref: GameRef
    /// What the server wanted the app to show.
    let opened: Opened
    final class Opened: Sendable { let pages = Mutex<[AppPage]>([]) }

    var store: BottleStore { test.bottles }
    var assistants: AssistantStore { test.workspace.assistants }

    init(patience: Duration = .seconds(10), approvalLimit: Duration = .seconds(30), tools: [Tool] = Tool.all, recipe: String? = nil, launcher: String? = nil,
         meter: any SystemMeter = FakeMeter(programs: [4242: 0.5]), app bundle: URL? = nil, configure: (inout Workspace) -> Void = { _ in }) async throws {
        let test = try TestWorkspace(engines: ["engine-1", "engine-2"], recipe: recipe, launcher: launcher, app: bundle), opened = Opened()
        try test.directory.file("installed/Tiny Orbit/orbit.exe", PEBuilder(imports: ["d3d11.dll"]).build())
        try test.directory.file("installed/Tiny Orbit/editor.exe", PEBuilder(imports: ["d3d9.dll"]).build())
        var new = NewGame(try await GameScan.scan(test.directory.path("installed/Tiny Orbit")))
        new.program = "orbit.exe"
        new.name = "Tiny Orbit"
        new.engine = "engine-1"
        ref = try await test.bottles.addGame(new)
        let app = AppOpener { page in opened.pages.withLock { $0.append(page) } }
        var workspace = test.workspace
        configure(&workspace)
        server = MCPServer(parts: ServerParts(workspace: workspace, app: app, patience: patience, approvalLimit: approvalLimit, meter: meter), tools: tools)
        self.test = test
        self.opened = opened
    }

    /// A tool's answer. Throws the tool's error.
    @discardableResult
    func call(_ tool: String, _ arguments: JSON = [:]) async throws -> JSON {
        let response = try #require(await server.respond(to: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": .string(tool), "arguments": arguments]]))
        let result = try #require(response["result"], "\(response.line)")
        let text = try #require(result["content"]?.items?.first?["text"]?.text)
        if result["isError"] == true { throw ToolError(text) }
        return try JSON(parsing: Data(text.utf8))
    }

    func error(_ tool: String, _ arguments: JSON = [:]) async throws -> String {
        do {
            let answer = try await call(tool, arguments)
            Issue.record("No error: \(answer.line)")
            return ""
        } catch let error as ToolError { return error.message }
    }

    func job(_ answer: JSON) throws -> JSON { ["job": try #require(answer["job"])] }

    /// Answers the next question, as the app would. A busy Mac can take long to ask it.
    func person(says isAllowed: Bool) async throws -> Approval {
        for _ in 0..<1500 {
            if let question = assistants.pending().first {
                try assistants.answer(question, isAllowed: isAllowed)
                return question
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw ToolError("Nobody asked.")
    }

    /// Waits until so many programs have been started in all: a call with little patience
    /// can return before that.
    func started(_ count: Int = 1) async throws {
        for _ in 0..<1500 {
            if test.wine.state.withLock({ $0.programs.count >= count }) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw ToolError("Nothing was started.")
    }

    func log(_ text: String) async throws {
        try await started()
        let log = try #require(test.runner.logs(ref.bottle).first), file = try FileHandle(forWritingTo: log.url)
        try file.seekToEnd()
        try file.write(contentsOf: Data(text.utf8))
    }
}
