@testable import BrokeMyArmCore
import BrokeMyArmTestSupport
import Foundation
import Testing

/// The sandbox with internet, between the full sandbox and none.
struct SandboxLevelTests {
    let test: TestWorkspace
    var store: BottleStore { test.bottles }
    var runner: ProgramRunner { test.runner }

    init() throws { test = try TestWorkspace() }

    private func start(_ id: Bottle.ID, _ program: String? = nil, isSandboxed: Bool = false) async throws -> LaunchPlan {
        try await runner.launch(LaunchRequest(program: program ?? test.program(), isSandboxed: isSandboxed), in: id).plan
    }

    @Test func theToolGetsTheOption() async throws {
        for level in SandboxLevel.allCases {
            let bottle = try await store.create(name: level.name, sandbox: level)
            let plan = try await start(bottle.id)
            let options = plan.process.arguments.prefix { $0 != "--" }
            #expect(plan.sandbox == level && options.contains("--internet") == (level == .withInternet))
            #expect((plan.process.executable.lastPathComponent == "sandboxed-wine") == level.isSandboxed)
        }
    }

    /// An app that only knows `sandbox` must never give a program more than this one.
    @Test func theFileNeverSaysLess() async throws {
        func saved(_ level: SandboxLevel) async throws -> [String: Any] {
            let bottle = try await store.create(name: level.name, sandbox: level)
            #expect(try store.bottle(bottle.id).settings.sandboxLevel == level)
            return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: bottle.paths.settings)) as? [String: Any])
        }
        let on = try await saved(.on), internet = try await saved(.withInternet), off = try await saved(.off)
        #expect(on["sandbox"] as? Bool == true && on["sandboxInternet"] == nil)
        #expect(internet["sandbox"] as? Bool == true && internet["sandboxInternet"] as? Bool == true)
        // Without the new key, so that an older app still opens these.
        #expect(off["sandbox"] as? Bool == false && off["sandboxInternet"] == nil)
    }

    @Test func onlyMoreAccessNeedsAStoppedBottle() async throws {
        let bottle = try await store.create(name: "A", sandbox: .withInternet)
        _ = try await start(bottle.id)
        await #expect(throws: CoreError.bottleRunning(name: "A", action: "change the sandbox of")) { try await store.setSandbox(bottle.id, .off) }
        #expect(try await store.setSandbox(bottle.id, .on).settings.sandboxLevel == .on)
        // Wine's server still has the internet, so nothing that mustn't have it may join.
        await #expect(throws: CoreError.bottleModeConflict(name: "A", running: .withInternet)) { try await start(bottle.id) }
        try await runner.stop(bottle.id)
        #expect(try await start(bottle.id).sandbox == .on)
    }

    @Test func aRunWithoutInternetLasts() async throws {
        let bottle = try await store.create(name: "A", sandbox: .withInternet)
        #expect(try await start(bottle.id, isSandboxed: true).sandbox == .on)
        #expect(try store.bottle(bottle.id).settings.sandboxLevel == .on)
    }

    @Test func aFolderIsForOneLevel() async throws {
        try FileManager.default.createDirectory(at: test.directory.path("disk/Games"), withIntermediateDirectories: true)
        let folder = test.directory.path("disk/Games")
        let bottles = [try await store.create(name: "On"), try await store.create(name: "Internet", sandbox: .withInternet), try await store.create(name: "Off", sandbox: .off)]
        for owner in bottles {
            let drive = try await store.addFolder(folder, to: owner.id)
            for other in bottles where other.id != owner.id {
                await #expect(throws: CoreError.folderSharedAcrossSandbox(path: folder.path, bottle: owner.name, sandbox: owner.settings.sandboxLevel)) {
                    try await store.addFolder(folder, to: other.id)
                }
            }
            try await store.removeFolder(drive.letter, from: owner.id)
        }
    }

    @Test func nothingRunsWithMoreThanWhereItCameFrom() async throws {
        let on = try await store.create(name: "On"), internet = try await store.create(name: "Internet", sandbox: .withInternet), off = try await store.create(name: "Off", sandbox: .off)
        func program(in bottle: Bottle) throws -> String {
            let file = bottle.paths.driveC.appending(path: "left/left.exe")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PEBuilder(imports: ["d3d11.dll"]).build().write(to: file)
            return file.path
        }
        for (from, into) in [(on, internet), (on, off), (internet, off)] {
            await #expect(throws: CoreError.self, "\(from.name) into \(into.name)") { try await start(into.id, program(in: from)) }
        }
        _ = try await start(internet.id, program(in: off))
    }

    @Test func aLauncherNeedsTheInternet() async throws {
        let test = try TestWorkspace(launcher: TestLauncher.recipe)
        let setup = try test.directory.file("downloads/MoonbaseSetup.exe", PEBuilder().build())
        let recipe = try #require(test.runner.recipes.launcher("moonbase"))
        await #expect(throws: CoreError.self) { try await test.runner.install(NewInstallation(name: "A", installer: setup, launcher: recipe)) }
        let running = try await test.runner.install(NewInstallation(name: "B", installer: setup, sandbox: .withInternet, launcher: recipe))
        #expect(running.plan.sandbox == .withInternet)
    }

    @Test func anOldWineIsPointedOut() async throws {
        let bottle = try await store.create(name: "A", sandbox: .withInternet)
        let program = try test.program(), engine = try store.engines.engine(bottle.settings.engine)
        #expect(!engine.checksCertificatesInSandbox)
        #expect(try runner.plan(LaunchRequest(program: program), in: bottle.id).notes.contains(Engine.certificateCaution))
        let text = try #require("xHostImportedCertificates".data(using: .utf16LittleEndian))
        try test.directory.file("engines/\(engine.id)/lib/wine/x86_64-windows/crypt32.dll", text)
        #expect(try !runner.plan(LaunchRequest(program: program), in: bottle.id).notes.contains(Engine.certificateCaution))
    }
}
