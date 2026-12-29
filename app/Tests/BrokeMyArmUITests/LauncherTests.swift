import AppKit
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport
@testable import BrokeMyArmUI
import Foundation
import Testing

/// Launchers and their games.
@MainActor
struct LauncherTests {
    private static let bothWays = #"{"manifestVersion": 1, "windowsArchitectures": ["i386", "x86_64"], "graphicsMethods": ["dxmt", "wine"], "features": ["browser-arguments", "cross-process-windows"]}"#

    /// A launcher whose installer is done, not running.
    private func installed(_ app: TestApp, icons: [String: Data] = [:]) async throws -> Bottle.ID {
        let setup = try app.test.directory.file("downloads/MoonbaseSetup.exe", PEBuilder().build())
        let recipe = try #require(app.test.runner.recipes.launcher("moonbase"))
        let id = try await app.test.runner.install(NewInstallation(name: "Moonbase", installer: setup, sandbox: .off, launcher: recipe)).bottle
        try TestLauncher.fill(app.test.bottles.paths(id), icons: icons)
        _ = try await app.test.runner.stop(id)
        await app.model.refresh()
        return id
    }

    private func runs(_ app: TestApp, _ id: Bottle.ID, _ processes: [BottleProcess]) async {
        let prefix = app.test.bottles.paths(id).prefix.path
        app.test.wine.state.withLock { state in
            state.processes[prefix] = processes
            if processes.isEmpty { state.servers.remove(prefix) } else { state.servers.insert(prefix) }
        }
        await app.model.refresh()
    }

    private func state(_ app: TestApp, _ id: Bottle.ID) throws -> LauncherState { app.model.state(of: try #require(app.model.launcher(id))) }

    /// A picture that is nothing but a size, to tell icons apart.
    private func picture(_ size: Int) throws -> Data {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    @Test func openingAndQuitting() async throws {
        let app = try await TestApp(launcher: TestLauncher.recipe), id = try await installed(app)
        #expect(try state(app, id) == .stopped)
        let opening = Task { await app.model.openLauncher(id) }
        try await eventually("it opens") { try state(app, id) == .opening && app.test.wine.state.withLock { $0.programs.count == 2 } }
        await runs(app, id, [TestLauncher.process(1)])
        await opening.value
        #expect(try state(app, id) == .running)

        let quitting = Task { await app.model.quitLauncher(id) }
        try await eventually("it was asked") { try state(app, id) == .quitting && app.test.wine.state.withLock { $0.specs.last?.arguments.last == "-shutdown" } }
        await runs(app, id, [])
        await quitting.value
        #expect(try state(app, id) == .stopped)
        #expect(app.model.notice == nil)
    }

    /// Its bottle holds nothing else, so Add Game doesn't offer it.
    @Test func noOtherGameJoinsALauncher() async throws {
        let app = try await TestApp(launcher: TestLauncher.recipe), id = try await installed(app)
        let tools = try await app.test.bottles.create(name: "Tools")
        await app.model.refresh()
        #expect(Set(app.model.bottles.map(\.id)) == [id, tools.id])
        app.model.startAdding(try app.install())
        #expect(app.model.newGame?.bottles.map(\.id) == [tools.id])
        #expect(app.model.gameCount == app.model.launcher(id)?.library.games.count && app.model.gameCount > 0)
        app.model.selection = .launcher(id)
        #expect(app.model.selectedLauncher?.id == id && app.model.selectedGame == nil)
    }

    /// It's named as the person calls it, who may have two of them.
    @Test func aLauncherThatDoesNotQuit() async throws {
        let app = try await TestApp(launcher: TestLauncher.recipe), id = try await installed(app)
        await app.model.rename(id, to: "Moonbase (modded)")
        await runs(app, id, [TestLauncher.process(1)])
        await app.model.quitLauncher(id)
        #expect(app.model.notice?.title == "Moonbase (modded) is still running")
        #expect(try state(app, id) == .running)
        await runs(app, id, [TestLauncher.process(2, game: "Lunar Drift")])
        #expect(try state(app, id) == .bottleBusy)
    }

    /// The first thing to try when a launcher's window stays black.
    @Test func theOtherWayToDraw() async throws {
        let app = try await TestApp(launcher: TestLauncher.recipe)
        // An engine that doesn't have it says so, and nothing is quit.
        let id = try await installed(app)
        await runs(app, id, [TestLauncher.process(1)])
        await app.model.setLauncherBrowser(.separateProcess, in: id)
        #expect(app.model.notice?.title == "The way to draw couldn't be changed")
        #expect(try state(app, id) == .running)
        app.model.notice = nil

        try TestWorkspace.addEngine("engine-1", manifest: Self.bothWays, in: app.test.directory)
        await app.model.reloadEngines()
        // It doesn't listen, so it's stopped, and opened again.
        let changing = Task { await app.model.setLauncherBrowser(.separateProcess, in: id) }
        try await eventually("it opens again") { app.test.wine.state.withLock { $0.specs.last?.arguments.last?.hasSuffix("moonbase.exe") == true } }
        await runs(app, id, [TestLauncher.process(3)])
        await changing.value
        let arguments = app.test.wine.state.withLock { $0.specs.map { $0.arguments.last } }
        #expect(arguments.suffix(3).contains("-k") || arguments.contains("-k"))
        #expect(app.model.launcher(id)?.bottle.settings.launcher?.browser == .separateProcess)
        #expect(app.model.notice == nil)
    }

    @Test func iconsOfALauncherAndItsGames() async throws {
        let app = try await TestApp(launcher: TestLauncher.recipe)
        let id = try await installed(app, icons: ["Moonbase": try picture(16), "Lunar Drift": try picture(32)])
        let status = try #require(app.model.launcher(id)), icons = app.model.icons
        let drift = try #require(status.library.games.first { $0.name == "Lunar Drift" }), chess = try #require(status.library.games.first { $0.name == "Comet Chess" })
        // Never at once: the disk may be slow.
        #expect(icons.icon(for: status) == nil && icons.icon(for: drift, in: status) == nil)
        try await eventually("the icons") { icons.icon(for: status) != nil && icons.icon(for: drift, in: status) != nil }
        #expect(icons.icon(for: chess, in: status) == nil)
        // Its disk is gone.
        let folder = try #require(status.bottle.macURL(windowsPath: drift.folder))
        try FileManager.default.removeItem(at: folder)
        #expect(icons.icon(for: drift, in: status) != nil)
    }

    @Test func wordsForAGame() async throws {
        let app = try await TestApp(launcher: TestLauncher.recipe), id = try await installed(app)
        await runs(app, id, [TestLauncher.process(1), TestLauncher.process(2, game: "Lunar Drift")])
        let status = try #require(app.model.launcher(id))
        func label(_ game: LauncherGame) -> String { "\(game.label(in: status, app.model))" }
        #expect(status.library.games.map(label) == [#"plain("Ready to play")"#, "running"])
        func game(isInstalled: Bool, isPaused: Bool) -> LauncherGame {
            LauncherGame(id: "1", name: "X", folder: #"C:\X"#, isInstalled: isInstalled, download: .init(done: 1, total: 4, isPaused: isPaused), size: nil)
        }
        #expect(label(game(isInstalled: false, isPaused: false)).contains("Downloading 25"))
        #expect(label(game(isInstalled: true, isPaused: false)).contains("Updating 25"))
        #expect(label(game(isInstalled: true, isPaused: true)).contains("Download paused 25"))
    }
}
