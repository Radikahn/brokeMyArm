import BrokeMyArmCore
import BrokeMyArmTestSupport
@testable import BrokeMyArmUI
import Foundation
import Testing

@MainActor
struct LibraryTests {
    @Test func findingAndSorting() {
        struct Named: LibraryGame, Equatable { var name: String; var lastPlayed: Date? }
        let now = Date.now
        let games = [Named(name: "Café Racer"), Named(name: "Night Signal", lastPlayed: now - 60), Named(name: "Orbit"), Named(name: "Tiny Orbit 2", lastPlayed: now)]
        func names(_ order: LibraryOrder, _ search: String = "") -> [String] { order.arrange(games, search: search).map(\.name) }
        #expect(names(.name) == games.map(\.name))
        // What was never played stays by name, at the end.
        #expect(names(.lastPlayed) == ["Tiny Orbit 2", "Night Signal", "Café Racer", "Orbit"])
        #expect(names(.name, "orbit") == ["Orbit", "Tiny Orbit 2"] && names(.lastPlayed, " 2  ORB ") == ["Tiny Orbit 2"])
        #expect(names(.name, "cafe") == ["Café Racer"] && names(.name, "chess").isEmpty && names(.name, "  ").count == 4)
    }

    // MARK: Adding

    @Test func addThroughTheSheet() async throws {
        let app = try await TestApp(), model = app.model
        #expect(model.hasLoaded && model.games.isEmpty)
        model.startAdding(try app.install("Tiny Orbit", PEBuilder(imports: ["d3d11.dll"], productName: "Tiny Orbit Deluxe")))
        let sheet = try #require(model.newGame)
        #expect(sheet.phase == .scanning && !sheet.canAdd)
        await sheet.finishScanning()
        #expect(sheet.phase == .ready && sheet.canAdd && sheet.name == "Tiny Orbit Deluxe")
        #expect(sheet.engine?.id == "engine-1" && sheet.advice?.recommended?.id == .dxmt && sheet.desktop == .standard)
        sheet.name = "  Orbit "
        sheet.method = .method(.wine)
        model.add(try #require(sheet.result), icon: nil)
        let addition = try #require(model.additions.first)
        #expect(model.selection == .addition(addition.id))
        await addition.task?.value
        let entry = try #require(model.games.first)
        #expect(model.additions.isEmpty && model.selection == .game(entry.id))
        #expect(entry.name == "Orbit" && entry.game.graphicsMethod == .method(.wine) && entry.isSandboxed)
        #expect(FileManager.default.fileExists(atPath: try #require(entry.programURL).path))
        #expect(FileManager.default.fileExists(atPath: try #require(entry.folderURL).path))
    }

    @Test func whatStopsAdding() async throws {
        let app = try await TestApp()
        func sheet(_ url: URL, engines: [Engine]? = nil) async -> NewGameModel {
            let sheet = NewGameModel(url: url, workspace: app.test.workspace, engines: engines ?? app.model.engines, bottles: [])
            sheet.scan()
            await sheet.finishScanning()
            return sheet
        }
        let game = try app.install()
        let named = await sheet(game)
        named.name = " "
        #expect(named.obstacle != nil && named.result == nil)
        #expect(await sheet(game, engines: []).obstacle != nil)
        // Someone dropped the installer that came with a game, then picked the game itself.
        try app.test.directory.file("installed/Tiny Orbit/setup.exe", PEBuilder().build())
        let dropped = await sheet(app.test.directory.path("installed/Tiny Orbit/setup.exe"))
        #expect(dropped.program?.role == .installer && dropped.result == nil && dropped.installation?.name == "Tiny Orbit")
        dropped.programID = try #require(dropped.likely.first { $0.relativePath == "Tiny Orbit.exe" }).id
        #expect(dropped.result != nil && dropped.installation == nil)
        try app.test.directory.file("empty/readme.txt")
        guard case .failed = await sheet(app.test.directory.path("empty")).phase else { Issue.record("An empty folder has no game"); return }
    }

    @Test func joinABottle() async throws {
        let app = try await TestApp(engines: ["engine-1", "engine-2"]), model = app.model
        let first = try await app.game(engine: "engine-2")
        model.startAdding(try app.install("Second"))
        let sheet = try #require(model.newGame)
        await sheet.finishScanning()
        #expect(sheet.bottles.map(\.id) == [first.bottle])
        sheet.bottle = first.bottle
        #expect(sheet.engine?.id == "engine-2")
        model.add(try #require(sheet.result), icon: nil)
        await model.additions.first?.task?.value
        #expect(model.games.count == 2 && Set(model.games.map(\.bottle.id)) == [first.bottle])

        // Removing one of them must leave the bottle alone.
        let entry = try #require(model.entry(first))
        #expect(await model.files(of: first)?.hasOwnBottle == false)
        await model.remove(first)
        #expect(model.games.map(\.name) == ["Second"] && model.notice == nil)
        #expect(FileManager.default.fileExists(atPath: try #require(entry.programURL).path))
    }

    @Test func aFailedAdditionCanBeRepeated() async throws {
        let app = try await TestApp(), model = app.model
        app.test.wine.state.withLock { $0.setupStatus = .exited(1) }
        model.add(try await app.newGame(), icon: nil)
        let addition = try #require(model.additions.first)
        await addition.task?.value
        #expect(addition.error != nil && model.games.isEmpty)
        app.test.wine.state.withLock { $0.setupStatus = .exited(0) }
        model.retry(addition)
        await addition.task?.value
        #expect(model.games.count == 1 && model.additions.isEmpty)
    }

    @Test func cancelAnAddition() async throws {
        let app = try await TestApp(), model = app.model
        app.test.wine.state.withLock { $0.setupHangs = true }
        model.add(try await app.newGame(), icon: nil)
        try await eventually("the setup") { !app.test.wine.state.withLock { $0.specs.isEmpty } }
        await model.cancelAdditions()
        #expect(model.additions.isEmpty && model.selection == .library)
        #expect(try app.test.bottles.list().bottles.isEmpty)
    }

    // MARK: Installing

    @Test func installAGame() async throws {
        let app = try await TestApp(), model = app.model
        model.startAdding(try app.test.directory.file("disc/setup_tiny_orbit_1.0.2.exe", PEBuilder().build()))
        let sheet = try #require(model.newGame)
        await sheet.finishScanning()
        #expect(sheet.name == "Tiny Orbit" && sheet.canAdd && sheet.result == nil)
        model.install(try #require(sheet.installation), icon: nil)
        await model.additions.first?.task?.value
        let bottle = try #require(model.installations.first)
        #expect(model.selection == .installation(bottle.id) && model.isInstalling(bottle.id) && model.games.isEmpty && model.additions.isEmpty)
        await model.findInstalled(bottle.id)
        #expect(model.installed[bottle.id] == nil, "Not before it has ended")

        let folder = bottle.paths.driveC.appending(path: "Program Files/Orbit")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try PEBuilder(imports: ["d3d11.dll"]).build().write(to: folder.appending(path: "orbit.exe"))
        app.endServers()
        app.program?.end(.exited(0))
        await model.refresh()

        // The app can be restarted before the person comes back.
        let later = TestApp.model(app.test)
        await later.reloadEngines()
        await later.refresh()
        await later.findInstalled(bottle.id)
        let program = try #require(later.installed[bottle.id]?.first)
        await later.finishInstallation(bottle.id, with: program, name: " Tiny Orbit ")
        let entry = try #require(later.games.first)
        #expect(entry.name == "Tiny Orbit" && later.selection == .game(entry.id) && later.installations.isEmpty && later.notice == nil)
        await model.refresh()
        #expect(model.selection == .library && model.games.count == 1)
    }

    @Test func anInstallerThatFails() async throws {
        let app = try await TestApp(), model = app.model
        let setup = try app.test.directory.file("disc/setup.exe", PEBuilder().build())
        model.install(NewInstallation(name: "Orbit", installer: setup), icon: nil)
        await model.additions.first?.task?.value
        let id = try #require(model.installations.first?.id)
        try app.end(.exited(5), inBottle: id, log: "wine: Unhandled page fault on read access to 0000000000000010 at address 0000000140001000 (thread 0024), starting debugger...\n")
        try await eventually("a report") { model.installerReports[id]?.outcome == .crashed }
        await model.refresh()
        await model.findInstalled(id)
        #expect(model.installed[id] == [])
        await model.repeatInstaller(id)
        #expect(model.isInstalling(id) && model.installerReports[id] == nil && model.installed[id] == nil)
        #expect(model.installation(id)?.settings.sandbox == true)
        app.endServers()
        app.program?.end(.exited(1))
        await model.repeatInstaller(id, sandbox: .off)
        #expect(model.isInstalling(id) && model.installation(id)?.settings.sandbox == false && model.notice == nil)
        await model.cancelInstallation(id)
        #expect(model.installations.isEmpty && model.notice == nil)
        #expect(try app.test.bottles.list().bottles.isEmpty && FileManager.default.fileExists(atPath: setup.path))
    }

    @Test func aPackageHasNoProgramToRead() async throws {
        let app = try await TestApp()
        app.model.startAdding(try app.test.directory.file("disc/Orbit Setup.msi", Data("x".utf8)))
        let sheet = try #require(app.model.newGame)
        await sheet.finishScanning()
        #expect(sheet.phase == .ready && sheet.name == "Orbit" && sheet.installation?.engine == "engine-1" && sheet.result == nil)
    }

    @Test func theSandboxIsAChoice() async throws {
        let app = try await TestApp(), model = app.model
        func open(_ url: URL) async throws -> NewGameModel {
            model.startAdding(url)
            let sheet = try #require(model.newGame)
            await sheet.finishScanning()
            return sheet
        }
        let game = try await open(app.install())
        #expect(game.sandbox == .on && game.result?.sandbox == .on)
        game.sandbox = .off
        model.add(try #require(game.result), icon: nil)
        await model.additions.first?.task?.value
        #expect(model.games.count == 1 && model.games.first?.isSandboxed == false)

        let setup = try await open(app.test.directory.file("disc/setup.exe", PEBuilder().build()))
        #expect(setup.sandbox == .on && setup.installation?.sandbox == .on)
        setup.sandbox = .withInternet
        #expect(setup.installation?.sandbox == .withInternet)
    }

    // MARK: The library

    @Test func removeAGame() async throws {
        let app = try await TestApp(), ref = try await app.game(), model = app.model
        model.selection = .game(ref)
        #expect(await model.files(of: ref)?.hasOwnBottle == true)
        await model.play(ref)
        await model.remove(ref, deletingBottle: true)
        #expect(model.notice != nil && model.games.count == 1, "Not while it runs")
        await model.stop(ref.bottle)
        await model.remove(ref, deletingBottle: true)
        #expect(model.games.isEmpty && model.selection == .library)
        #expect(try app.test.bottles.list().bottles.isEmpty)
    }

    @Test func changesFromOutsideAppear() async throws {
        let app = try await TestApp(), ref = try await app.game(), model = app.model
        try await app.test.bottles.updateGame(ref.game, in: ref.bottle) { $0.name = "Renamed by bma" }
        await model.refresh()
        #expect(model.entry(ref)?.name == "Renamed by bma")
        try app.test.directory.file("bottles/\(UUID().uuidString)/bottle.json", Data("{".utf8))
        await model.refresh()
        #expect(model.damaged.count == 1 && model.games.count == 1)
    }

    // MARK: Settings

    @Test func changesAreSavedInOrder() async throws {
        let app = try await TestApp(), ref = try await app.game(), model = app.model
        for number in 0..<30 {
            model.update(ref) { $0.name = "Name \(number)" }
            #expect(model.entry(ref)?.name == "Name \(number)")
        }
        model.updateBottle(ref.bottle) { $0.environment = ["A": "b"] }
        model.setSandbox(ref.bottle, .off)
        await model.finishSaving()
        let entry = try #require(model.entry(ref))
        #expect(entry.name == "Name 29" && entry.bottle.settings.environment == ["A": "b"] && !entry.isSandboxed)
        #expect(try app.test.bottles.game(ref.game, in: ref.bottle).name == "Name 29")
    }

    @Test func aChangeThatCantBeSavedIsTakenBack() async throws {
        let app = try await TestApp(), ref = try await app.game(), model = app.model
        model.update(ref) { $0.name = "" }
        await model.finishSaving()
        #expect(model.entry(ref)?.name == "Tiny Orbit" && model.notice != nil)
    }

    @Test func inGameSettings() async throws {
        let app = try await TestApp(recipe: #"{"version": 1, "programs": ["tiny orbit.exe"], "settingsFile": "Documents/orbit/orbit.cfg", "settings": [{"section": "Sound", "key": "Echo", "label": "Echo", "explanation": "x", "recommended": "0", "values": [{"value": "0", "label": "Off"}, {"value": "1", "label": "On"}]}]}"#)
        let ref = try await app.game(), model = app.model
        let entry = try #require(model.entry(ref)), echo = try #require(model.recipe(for: entry)?.settings.first)
        await model.loadDetails(ref)
        #expect(model.details[ref]?.settings?.value(of: echo) == "0", "What it will get")
        model.setGameSetting(echo, to: "1", for: ref)
        #expect(model.details[ref]?.settings?.value(of: echo) == "1")
        await model.finishSaving()
        let file = app.test.bottles.paths(ref.bottle).driveC.appending(path: "users/me/Documents/orbit/orbit.cfg")
        #expect(try String(contentsOf: file, encoding: .utf8) == "[Sound]\r\nEcho=1\r\n")

        // Too late: the game has it open. What is shown goes back to what the file says.
        await model.play(ref)
        model.setGameSetting(echo, to: "0", for: ref)
        try await eventually("the refusal") { model.notice != nil && model.details[ref]?.settings?.value(of: echo) == "1" }
        await model.stop(ref.bottle)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: URL(filePath: "/etc/hosts"))
        await model.loadDetails(ref)
        #expect(model.details[ref]?.settingsProblem != nil && model.details[ref]?.settings == nil)
    }

    @Test func details() async throws {
        let app = try await TestApp(), ref = try await app.game(), model = app.model
        let entry = try #require(model.entry(ref)), folder = try #require(entry.folderURL)
        try PEBuilder(imports: ["user32.dll"]).build().write(to: folder.appending(path: "Settings.exe"))
        await model.loadDetails(ref)
        let details = try #require(model.details[ref])
        #expect(details.program?.bitness == .bits32 && details.problem == nil && details.others.map(\.lastPathComponent) == ["Settings.exe"])
        #expect(details.choices.allSatisfy { $0.hasPrefix(#"C:\"#) } && model.advice(for: entry)?.recommended?.id == .dxmt)
        // Settings written by hand may leave out the folder.
        try await app.test.bottles.updateGame(ref.game, in: ref.bottle) { $0.folder = nil }
        await model.refresh()
        await model.loadDetails(ref)
        #expect(model.details[ref] == details && details.choices.count == 1)
        #expect(model.entry(ref)?.folderURL?.path == folder.path)
        try FileManager.default.removeItem(at: #require(entry.programURL))
        await model.loadDetails(ref)
        #expect(model.details[ref]?.problem != nil && model.advice(for: entry) == nil)
    }
}
