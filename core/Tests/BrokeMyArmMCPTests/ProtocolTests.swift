import Foundation
import Synchronization
import Testing
@testable import BrokeMyArmMCP

struct ProtocolTests {
    static let meta: JSON = [
        "io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [:],
        "io.modelcontextprotocol/clientInfo": ["name": "test", "title": "Test Client", "version": "1"],
    ]

    @Test func discover() async throws {
        let server = try await TestServer().server
        let result = try #require(await server.respond(to: ["jsonrpc": "2.0", "id": "probe-1", "method": "server/discover", "params": ["_meta": Self.meta]])?["result"])
        #expect(result["supportedVersions"]?.items?.first == "2026-07-28")
        #expect(result["resultType"] == "complete" && result["ttlMs"] != nil && result["cacheScope"] == "public")
        #expect(result["capabilities"] == ["tools": [:]])
        #expect(result["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"] == "brokemyarm")
    }

    @Test func olderClientsStartWithAHandshake() async throws {
        let server = try await TestServer().server
        for (asked, answered) in [("2025-06-18", "2025-06-18"), ("2025-11-25", "2025-11-25"), ("1999-01-01", "2025-11-25")] {
            let response = await server.respond(to: ["jsonrpc": "2.0", "id": 0, "method": "initialize", "params": ["protocolVersion": .string(asked), "capabilities": [:], "clientInfo": ["name": "old"]]])
            #expect(response?["result"]?["protocolVersion"] == .string(answered))
        }
        #expect(await server.respond(to: ["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)
        #expect(await server.respond(to: ["jsonrpc": "2.0", "id": 1, "method": "ping"])?["result"] == [:])
        let list = await server.respond(to: ["jsonrpc": "2.0", "id": 2, "method": "tools/list"])?["result"]
        #expect(list?["tools"]?.items?.count == Tool.all.count && list?["resultType"] == nil)
    }

    @Test func aVersionWeDontKnow() async throws {
        let server = try await TestServer().server
        let error = await server.respond(to: ["jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": ["_meta": ["io.modelcontextprotocol/protocolVersion": "2031-01-01"]]])?["error"]
        #expect(error?["code"] == -32022 && error?["data"]?["requested"] == "2031-01-01")
        #expect(error?["data"]?["supported"]?.items?.contains("2026-07-28") == true)
    }

    @Test func wrongRequests() async throws {
        let server = try await TestServer().server
        #expect(await server.respond(to: ["jsonrpc": "2.0", "id": 1, "method": "resources/list"])?["error"]?["code"] == -32601)
        #expect(await server.respond(to: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "format_disk"]])?["error"]?["code"] == -32602)
        #expect(await server.respond(to: [["jsonrpc": "2.0"]])?["error"]?["code"] == -32600)
        #expect(await server.respond(to: ["jsonrpc": "2.0", "id": 1])?["error"]?["code"] == -32600)
    }

    /// Clients refuse a server whose tools break these rules, or models get confused.
    @Test func definitions() throws {
        #expect(Set(Tool.all.map(\.name)).count == Tool.all.count)
        for tool in Tool.all {
            #expect(tool.name.wholeMatch(of: /[a-z]+(_[a-z]+)*/) != nil && tool.name.count <= 40, "\(tool.name)")
            #expect(tool.description.count > 40 && tool.description.count < 900, "\(tool.name)")
            #expect(Set(tool.parameters.map(\.name)).count == tool.parameters.count, "\(tool.name)")
            for parameter in tool.parameters { #expect(!parameter.description.isEmpty, "\(tool.name)") }
            #expect(tool.definition["inputSchema"]?["type"] == "object")
        }
    }

    @Test func messagesOnAStream() async throws {
        let server = try await TestServer().server
        let sent = Mutex<[JSON]>([])
        // A line separator is a normal character in JSON, and pieces can end anywhere.
        let text = "{\"jsonrpc\":\"2.0\",\"id\":\"a\u{2028}b\",\"method\":\"ping\"}\n\nnot json\r\n{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"ping\"}\n"
        var splitter = LineSplitter()
        let lines = Array(text.utf8).chunked(5).flatMap { splitter.add($0) }
        #expect(lines.count == 4)
        let stream = AsyncStream { continuation in
            for line in lines { continuation.yield(line) }
            continuation.finish()
        }
        await server.serve(stream) { data in sent.withLock { $0.append(try! JSON(parsing: data)) } }
        let messages = sent.withLock { $0 }
        #expect(messages.count == 3)
        #expect(Set(messages.compactMap { $0["id"] }) == ["a\u{2028}b", 7, .null])
        #expect(messages.contains { $0["error"]?["code"] == -32700 })
    }

    @Test func aCancelledRequestGetsNoAnswer() async throws {
        let slow = Tool("slow", title: "Slow", .reads, "Waits.") { _ in
            try await Task.sleep(for: .seconds(30))
            return "too late"
        }
        let server = try await TestServer(tools: [slow]).server
        let sent = Mutex<[Data]>([])
        let (stream, input) = AsyncStream.makeStream(of: Data.self)
        input.yield(JSON(["jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": ["name": "slow"]]).data)
        input.yield(JSON(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 5]]).data)
        input.finish()
        await server.serve(stream) { data in sent.withLock { $0.append(data) } }
        #expect(sent.withLock { $0.isEmpty })
    }
}

extension JSON { init(_ value: JSON) { self = value } }

extension Array {
    fileprivate func chunked(_ size: Int) -> [[Element]] { stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) } }
}
