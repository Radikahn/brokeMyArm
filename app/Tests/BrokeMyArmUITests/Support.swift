import BrokeMyArmCore
import BrokeMyArmTestSupport
@testable import BrokeMyArmUI
import Foundation
import Testing

/// The app's model on a workspace with fake engines.
@MainActor
struct TestApp {
    static let fixedEngine = #"{"manifestVersion": 1, "windowsArchitectures": ["i386", "x86_64"], "graphicsMethods": ["dxmt", "wine"], "fixes": ["wow64-mode-switch"]}"#

    let test: TestWorkspace
    let model: AppModel

    init(engines: [String] = ["engine-1"], recipe: String? = nil, launcher: String? = nil) async throws {
        test = try TestWorkspace(engines: engines, recipe: recipe, launcher: launcher)
        model = Self.model(test)
        await model.reloadEngines()
        await model.refresh()
    }

    static func model(_ test: TestWorkspace) -> AppModel {
        let model = AppModel(workspace: test.workspace)
        model.launcherCheck = .milliseconds(5)
        // Other tests may keep this Mac busy.
        model.launcherPatience = .seconds(60)
        return model
    }

    @discardableResult
    func install(_ name: String = "Tiny Orbit", _ builder: PEBuilder = PEBuilder(imports: ["d3d11.dll"])) throws -> URL {
        try test.directory.file("installed/\(name)/\(name).exe", builder.build())
        return test.directory.path("installed/\(name)")
    }

    func newGame(_ name: String = "Tiny Orbit", _ builder: PEBuilder = PEBuilder(imports: ["d3d11.dll"])) async throws -> NewGame {
        NewGame(try await GameScan.scan(install(name, builder)))
    }

    /// A game that is in the library already.
    func game(_ name: String = "Tiny Orbit", engine: String? = nil, bottle: Bottle.ID? = nil) async throws -> GameRef {
        var new = try await newGame(name)
        new.engine = engine
        new.bottle = bottle
        let ref = try await test.bottles.addGame(new)
        await model.refresh()
        return ref
    }

    func state(_ ref: GameRef) throws -> GameState { model.state(of: try #require(model.entry(ref))) }

    var program: FakeProcess? { test.wine.state.withLock { $0.programs.last } }

    /// What Wine's server does when the last program ends.
    func endServers() { test.wine.state.withLock { $0.servers = [] } }

    /// Ends the program that was started last, after it wrote something to its log.
    func end(_ status: BrokeMyArmCore.ExitStatus, in ref: GameRef, log text: String = "", serverStays: Bool = false) throws {
        try end(status, inBottle: ref.bottle, log: text, serverStays: serverStays)
    }

    func end(_ status: BrokeMyArmCore.ExitStatus, inBottle bottle: Bottle.ID, log text: String = "", serverStays: Bool = false) throws {
        let log = try #require(test.runner.logs(bottle).first)
        let file = try FileHandle(forWritingTo: log.url)
        try file.seekToEnd()
        try file.write(contentsOf: Data(text.utf8))
        try file.close()
        if !serverStays { endServers() }
        try #require(program).end(status)
    }
}

/// Waits for something that happens in the background.
@MainActor
func eventually(_ what: Comment, _ condition: () throws -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    for _ in 0..<6000 {
        if try condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("Timed out: \(what)", sourceLocation: sourceLocation)
}
