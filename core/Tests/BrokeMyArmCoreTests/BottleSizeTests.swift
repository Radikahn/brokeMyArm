import BrokeMyArmTestSupport
@testable import BrokeMyArmCore
import Foundation
import Testing

struct BottleSizeTests {
    @Test func countsFilesAndFollowsNoLinks() async throws {
        let test = try TestWorkspace(engines: ["engine-1"])
        let bottle = try await test.bottles.create(name: "Size")
        let before = try await test.bottles.size(of: bottle.id)
        try Data(repeating: 1, count: 1_000_000).write(to: bottle.paths.driveC.appending(path: "file"))
        try test.directory.file("outside/big", Data(repeating: 1, count: 3_000_000))
        try FileManager.default.createSymbolicLink(at: bottle.paths.driveC.appending(path: "link"), withDestinationURL: test.directory.path("outside"))
        let after = try await test.bottles.size(of: bottle.id)
        #expect(after - before >= 1_000_000 && after - before < 2_000_000)
    }
}
