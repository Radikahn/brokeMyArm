import BrokeMyArmCore
import BrokeMyArmTestSupport
import Foundation
import Testing
@testable import BrokeMyArmMCP

struct EngineToolTests {
    private static let own = "local-wine-12.0-rc3-dxmt-0.81"

    @Test func listsInstalledAndReadyMade() async throws {
        let test = try await TestServer()
        let answer = try await test.call("list_engines")
        let installed = try #require(answer["installed"]?.items)
        #expect(installed.compactMap { $0["id"]?.text }.sorted() == ["engine-1", "engine-2"])
        #expect(installed.first { $0["id"] == "engine-1" }?["used_by_bottles"]?.items?.count == 1)
        let ready = try #require(answer["can_install"]?.items)
        #expect(ready.compactMap { $0["engine"]?.text } == ["wine-12.0-rc3", "wine-8.16-3shain", "wine-11.23"])
        #expect(ready.map { $0["recommended"] } == [true, false, false])
    }

    @Test func installingAsksFirst() async throws {
        let test = try await TestServer()
        async let answer = test.call("install_engine")
        let question = try await test.person(says: true)
        #expect(question.title.contains("Wine 12.0-rc3") && question.message.contains("212 MB"))
        #expect(try await answer["result"]?["engine"] == .string(Self.own))
        #expect(test.test.workspace.engines.all().contains { $0.id == Self.own })
        // A second time there is nothing to ask.
        #expect(try await test.call("install_engine", ["engine": "wine-12.0-rc3"])["result"]?["already_installed"] == true)
    }

    @Test func aNoInstallsNothing() async throws {
        let test = try await TestServer()
        async let answer = test.error("install_engine", ["engine": "wine-11.23"])
        _ = try await test.person(says: false)
        #expect(try await answer.contains("said no"))
        #expect(test.test.workspace.engines.all().count == 2)
    }

    @Test func removingAsksAndIsRefusedWhileUsed() async throws {
        let test = try await TestServer()
        #expect(try await test.error("remove_engine", ["engine": "engine-1"]).contains("Tiny Orbit"))
        #expect(test.assistants.pending().isEmpty)
        async let answer = test.call("remove_engine", ["engine": "engine-2"])
        _ = try await test.person(says: true)
        #expect(try await answer["result"]?["removed"] == "engine-2")
        #expect(test.test.workspace.engines.all().map(\.id) == ["engine-1"])
        #expect(try await test.error("remove_engine", ["engine": ".."]).contains("isn't installed"))
    }
}
