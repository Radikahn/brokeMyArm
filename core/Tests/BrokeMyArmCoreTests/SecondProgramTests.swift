@testable import BrokeMyArmCore
import BrokeMyArmTestSupport
import Foundation
import Testing

/// A second program while something runs in the bottle: Wine's server opens files for
/// both, in the sandbox that the first one started it in.
struct SecondProgramTests {
    let test: TestWorkspace
    var runner: ProgramRunner { test.runner }

    init() throws { test = try TestWorkspace() }

    private func start(_ id: Bottle.ID, _ program: String, in folder: URL? = nil) async throws {
        _ = try await runner.launch(LaunchRequest(program: program, workingDirectory: folder), in: id)
    }

    @Test(arguments: [SandboxLevel.on, .withInternet])
    func fromAnotherFolderIsRefused(level: SandboxLevel) async throws {
        let bottle = try await test.bottles.create(name: "A", sandbox: level)
        let game = try test.program("game/game.exe"), mod = try test.program("game/mods/mod.exe"), tool = try test.program("tools/tool.exe")
        let tools = URL(filePath: tool).deletingLastPathComponent()
        let refused = CoreError.folderOutOfReach(path: tools.path, bottle: "A", isDrive: false)
        try await start(bottle.id, game)
        // The same folder, and one in it.
        try await start(bottle.id, game)
        try await start(bottle.id, mod)
        await #expect(throws: refused) { try await start(bottle.id, tool) }
        await #expect(throws: refused) { try await start(bottle.id, game, in: tools) }
        #expect(test.wine.state.withLock { $0.programs.count } == 3)
        // A refusal doesn't change what the bottle's programs can open.
        await #expect(throws: refused) { try await start(bottle.id, tool) }
        try await runner.stop(bottle.id)
        try await start(bottle.id, tool)
    }

    @Test func fromTheBottleOrWithoutTheSandboxItRuns() async throws {
        let game = try test.program("game/game.exe"), tool = try test.program("tools/tool.exe")
        let boxed = try await test.bottles.create(name: "A"), open = try await test.bottles.create(name: "B", sandbox: .off)
        try FileManager.default.copyItem(atPath: tool, toPath: boxed.paths.driveC.appending(path: "tool.exe").path)
        try await start(boxed.id, game)
        try await start(boxed.id, #"C:\tool.exe"#)
        try await start(open.id, game)
        try await start(open.id, tool)
    }

    @Test func aDriveThatCameBackNeedsAStop() async throws {
        let bottle = try await test.bottles.create(name: "A")
        let program = try test.program("disk/Games/game.exe"), games = URL(filePath: program).deletingLastPathComponent()
        _ = try await test.bottles.addFolder(games, to: bottle.id)
        let away = test.directory.path("disk/away")
        try FileManager.default.moveItem(at: games, to: away)
        try await start(bottle.id, test.program("other/other.exe"))
        try FileManager.default.moveItem(at: away, to: games)
        await #expect(throws: CoreError.folderOutOfReach(path: games.path, bottle: "A", isDrive: true)) { try await start(bottle.id, #"D:\game.exe"#) }
        // Programs that don't need the drive still start.
        try await start(bottle.id, test.program("other/other.exe"))
        try await runner.stop(bottle.id)
        try await start(bottle.id, #"D:\game.exe"#)
    }

    /// The record of a version that didn't write the folders down.
    @Test func anOlderRecordRefusesNothing() throws {
        let record = #"{"engine": "/e", "isSandboxed": true, "started": 0, "program": "a.exe", "processes": []}"#
        let session = try JSONDecoder().decode(BottleSession.self, from: Data(record.utf8))
        #expect(session.sandbox == .on && session.firstOutOfReach(["/anywhere"]) == nil)
    }
}
