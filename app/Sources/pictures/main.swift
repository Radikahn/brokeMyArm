// Draws the app's windows, with invented games, into PNG files.
//
//   swift run --package-path app pictures FOLDER
//
// The windows are never shown, so this needs no permission and disturbs nobody.
import AppKit
import AppSamples
import BrokeMyArmCore
import BrokeMyArmTestSupport
import BrokeMyArmUI
import SwiftUI

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: pictures FOLDER\n".utf8))
    exit(64)
}
let output = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)

/// Draws its controls as if it were the active window.
final class ActiveWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

@MainActor
func draw(_ name: String, size: NSSize?, _ view: some View) async throws {
    for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let window = ActiveWindow(contentRect: NSRect(origin: .zero, size: size ?? NSSize(width: 540, height: 400)),
                                  styleMask: size == nil ? [.borderless] : [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: view.environment(\.controlActiveState, .key))
        host.safeAreaRegions = size == nil ? [] : .all
        if size == nil {
            window.backgroundColor = .windowBackgroundColor
        } else {
            host.sceneBridgingOptions = [.toolbars, .title]
        }
        window.contentView = host
        // Time for tasks, layout and images.
        for _ in 0..<20 {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(60))
        }
        window.setContentSize(size ?? host.fittingSize)
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        let frame = host.superview ?? host
        frame.displayIfNeeded()
        let scale = 2.0, bounds = frame.bounds
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale), pixelsHigh: Int(bounds.height * scale), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = bounds.size
        frame.cacheDisplay(in: bounds, to: rep)
        let file = output.appending(path: "\(name)-\(suffix).png")
        try rep.representation(using: .png, properties: [:])!.write(to: file)
        print(file.path)
        window.contentView = nil
        window.close()
    }
}

@MainActor
func drawAll() async throws {
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let window = NSSize(width: 980, height: 680), tall = NSSize(width: 980, height: 1500)

    // A new version on offer: the line in the library, and the window about it.
    let newer = try Samples(hasUpdates: true)
    _ = try await newer.addAll()
    await newer.model.lookForUpdate()
    try await draw("9-update-library", size: window, MainView(model: newer.model))
    for (name, screen): (String, UpdateScreen) in [
        ("9-update-offer", .offer(PretendUpdates.next)),
        ("9-update-downloading", .installing(PretendUpdates.next, .downloading(0.4))),
        ("9-update-done", .finished(UpdateOutcome(result: .installed, from: "0.4", update: PretendUpdates.next, asksForPermissions: true))),
        ("9-update-failed", .failed(title: "BrokeMyArm wasn't updated", message: CoreError.updateUndone(version: "0.5", reason: "it ended right away").description, update: PretendUpdates.next)),
    ] {
        newer.model.appUpdates.screen = screen
        try await draw(name, size: nil, UpdateView(model: newer.model))
    }

    let empty = try Samples()
    await empty.model.reloadEngines()
    await empty.model.refresh()
    try await draw("1-library-empty", size: window, MainView(model: empty.model))

    let bare = try Samples(hasEngines: false)
    await bare.model.refresh()
    try await draw("1-library-no-engine", size: window, MainView(model: bare.model))

    empty.model.startAdding(try empty.racer())
    await empty.model.newGame?.finishScanning()
    if let sheet = empty.model.newGame { try await draw("3-add-game", size: nil, NewGameSheet(sheet: sheet, model: empty.model)) }

    if let new = empty.model.newGame?.result {
        empty.test.wine.state.withLock { $0.setupHangs = true }
        empty.model.add(new, icon: empty.model.newGame?.icon)
        try await Task.sleep(for: .milliseconds(500))
        try await draw("3-add-game-progress", size: window, MainView(model: empty.model))
        await empty.model.cancelAdditions()
    }

    // An installer: choosing it, while it runs, and after it.
    let installing = try Samples()
    await installing.model.reloadEngines()
    installing.model.startAdding(try installing.installer())
    await installing.model.newGame?.finishScanning()
    if let sheet = installing.model.newGame, let new = sheet.installation {
        try await draw("8-installer", size: nil, NewGameSheet(sheet: sheet, model: installing.model))
        sheet.sandbox = .off
        try await draw("8-installer-no-sandbox", size: nil, NewGameSheet(sheet: sheet, model: installing.model))
        installing.model.install(new, icon: nil)
        while installing.model.installations.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        try await draw("8-installer-running", size: window, MainView(model: installing.model))
        try await installing.endInstaller()
        try await draw("8-installer-done", size: window, MainView(model: installing.model))
    }

    let failing = try Samples()
    await failing.model.reloadEngines()
    failing.model.install(NewInstallation(name: "Marble Keep", installer: try failing.installer()), icon: nil)
    while failing.model.installations.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
    try await failing.endInstaller(leavesGame: false)
    try await draw("8-installer-nothing", size: window, MainView(model: failing.model))

    // Engines: the box without one, and the tab in Settings.
    let none = try Samples(hasEngines: false)
    await none.model.refresh()
    try none.test.setInstallerMode("slow")
    none.model.installEngine()
    try await draw("13-installing-engine", size: window, MainView(model: none.model))
    none.model.cancelEngineInstall()
    let some = try Samples()
    await some.model.refresh()
    try await draw("13-engines-settings", size: NSSize(width: 560, height: 500), EnginesSettings(model: some.model))

    // Assistants: the settings, and a question.
    let assisted = try Samples()
    await assisted.model.refresh()
    let tool = URL(filePath: "/bin/ls")
    try await draw("10-settings", size: nil, SettingsView(model: assisted.model, tool: tool))
    let asked = Task { try await assisted.test.workspace.assistants.ask("Turn off the sandbox for \"Tiny Orbit\"?", message: "Everything in this bottle will be able to read, change and delete your files, and use the internet.", client: "Claude Code") }
    while assisted.model.questions.isEmpty {
        try await Task.sleep(for: .milliseconds(50))
        await assisted.model.refresh()
    }
    try await draw("10-question", size: nil, ApprovalSheet(question: assisted.model.questions[0], model: assisted.model))
    asked.cancel()

    let samples = try Samples()
    let games = try await samples.addAll()
    try await samples.addFixedEngine()
    try await samples.crash(games[2], "wine: Unhandled page fault on read access to 00002EC5 at address 7BC01135 (thread 0024), starting debugger...")
    await samples.model.play(games[0])
    try await draw("2-library", size: window, MainView(model: samples.model))
    try samples.damage()
    await samples.model.refresh()
    samples.model.selection = .bottles
    try await draw("9-bottles", size: window, MainView(model: samples.model))
    try await draw("9-bottles-details", size: window, BottlesPage(model: samples.model, expanded: [games[1].bottle]))
    samples.model.selection = .storage
    await samples.model.loadStorage()
    try await draw("9-storage", size: window, MainView(model: samples.model))
    samples.model.selection = .library

    samples.model.selection = .game(games[1])
    await samples.model.loadDetails(games[1])
    for (setting, value) in zip(samples.test.runner.recipes.recipes[0].settings, ["0", "1", "2"]) { samples.model.setGameSetting(setting, to: value, for: games[1]) }
    samples.model.updateBottle(games[1].bottle) {
        $0.dllOverrides = ["dinput8": .nativeThenBuiltin]
        $0.environment = ["DXMT_LOG_LEVEL": "info"]
    }
    await samples.model.finishSaving()
    try await samples.measure(.game(games[1].game), in: games[1].bottle)
    await samples.model.loadSpeed(SpeedKey(games[1]))
    try await draw("4-game", size: tall, MainView(model: samples.model))
    if let entry = samples.model.entry(games[1]) {
        try await draw("4-game-everything", size: NSSize(width: 760, height: 1900), GamePage(entry: entry, model: samples.model, isExpanded: true))
    }
    samples.model.selection = .game(games[0])
    await samples.model.loadDetails(games[0])
    try await draw("5-game-running", size: window, MainView(model: samples.model))
    samples.model.selection = .game(games[2])
    await samples.model.loadDetails(games[2])
    try await draw("7-game-small-window", size: NSSize(width: 720, height: 460), MainView(model: samples.model))
    try await draw("6-game-crashed", size: tall, MainView(model: samples.model))

    // A bottle with folders: one that is there and one whose disk isn't.
    let library = samples.test.directory.path("disk/Games"), gone = samples.test.directory.path("other disk/Games")
    for folder in [library, gone] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    await samples.model.addFolder(library, to: games[1].bottle)
    await samples.model.addFolder(gone, to: games[1].bottle)
    try FileManager.default.removeItem(at: gone)
    // And a mod's helper beside the game. This one's number is a Mac program's.
    let relay = try samples.test.directory.file("Relay/moon-relay", Data([0xcf, 0xfa, 0xed, 0xfe]), executable: true)
    try await samples.test.bottles.setPorts(games[1].bottle, LocalPorts(udp: [27510], helper: PortHelper(program: relay.path, arguments: ["--port", "27510"])))
    await samples.model.refresh()
    samples.model.selection = .game(games[1])
    try await draw("10-game-drives", size: NSSize(width: 980, height: 1800), MainView(model: samples.model))
    samples.model.startMoving(games[1])
    samples.model.chooseDestination(.folder(library))
    if let move = samples.model.moving {
        while move.isPlanning { try await Task.sleep(for: .milliseconds(50)) }
        try await draw("10-move-game", size: nil, MoveSheet(move: move, model: samples.model))
        samples.model.closeMove()
    }
    samples.model.startAdding(library.deletingLastPathComponent().deletingLastPathComponent().appending(path: "installed/Tiny Orbit"))
    if let sheet = samples.model.newGame {
        await sheet.finishScanning()
        sheet.location = .inPlace
        await sheet.finishLooking()
        try await draw("10-add-game-in-place", size: nil, NewGameSheet(sheet: sheet, model: samples.model))
    }

    LogModel.ignoresOcclusion = true
    try await samples.crash(games[1], "00e8:00ec:fixme:d3d:wined3d_guess_card No card matches\n00e8:00ec:err:d3d:init_adapter No Direct3D device\n00e8:00ec:warn:file:open Not found\nwine: Unhandled page fault on read access to 00002EC5")
    if let entry = samples.model.entry(games[1]) {
        samples.model.logWindow.show(LogTarget(entry))
        try await draw("11-logs", size: NSSize(width: 940, height: 560), LogView(log: samples.model.logWindow))
    }

    let logs = samples.model.logWindow
    if let folder = logs.runs.first?.log.url.deletingLastPathComponent() {
        // A long name, in the list and in the lines.
        let name = "SomeStudiosVeryLongGameName-Definitive_Edition-Win64-Shipping.exe"
        let line = "2027-01-01 12:00:00.000 [\(name)] 0100:0104:err:module:import_dll Library SomeVeryLongLibraryName_x64.dll not found\n"
        try Data(line.utf8).write(to: folder.appending(path: "2027-01-01 12.00.00.000 \(name).log"))
        await logs.refresh()
        if let run = logs.runs.first(where: { $0.program == name }) { logs.select(.run(run.id)) }
        try await draw("11-logs-long-name", size: NSSize(width: 940, height: 560), LogView(log: logs))
        logs.search = "nothing says this"
        try await draw("11-logs-no-lines", size: NSSize(width: 940, height: 560), LogView(log: logs))
    }
    let noLogs = try TestWorkspace(engines: ["engine-1"])
    try await draw("11-logs-empty", size: NSSize(width: 940, height: 560), LogView(log: LogModel(workspace: noLogs.workspace)))

    let help = NSSize(width: 720, height: 460)
    for topic in HelpTopic.all { try await draw("15-help-\(topic.id)", size: help, HelpView(model: samples.model, topic: topic.id)) }
    try await draw("15-help-search", size: help, HelpView(model: samples.model, search: "disk"))
    try await draw("15-help-nothing", size: help, HelpView(model: samples.model, search: "xyzzy"))

    try await drawLaunchers(samples)
}

/// A game launcher: the sheet that installs one, its page, and its games in the library.
@MainActor
func drawLaunchers(_ library: Samples) async throws {
    let window = NSSize(width: 980, height: 680)
    func install(_ samples: Samples, draws: Bool = false) async throws -> Bottle.ID {
        samples.model.startInstallingLauncher(installer: draws ? nil : try samples.test.directory.file("Downloads/MoonbaseSetup.exe", PEBuilder().build()))
        if let sheet = samples.model.launcherInstall {
            if draws {
                try await draw("12-install-launcher-start", size: nil, LauncherInstallSheet(sheet: sheet, model: samples.model))
                sheet.installer = try samples.test.directory.file("Downloads/MoonbaseSetup.exe", PEBuilder().build())
                try await draw("12-install-launcher", size: nil, LauncherInstallSheet(sheet: sheet, model: samples.model))
            }
            sheet.install()
            samples.model.launcherInstall = nil
        }
        while samples.model.launchers.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            await samples.model.refresh()
        }
        return samples.model.launchers[0].id
    }
    func run(_ processes: [BottleProcess], in id: Bottle.ID, _ samples: Samples) async {
        let prefix = samples.test.bottles.paths(id).prefix.path
        samples.test.wine.state.withLock { $0.processes[prefix] = processes }
        await samples.model.refresh()
        samples.model.selection = .launcher(id)
    }

    // An engine that can't show it, and an installer that did nothing.
    let old = try Samples()
    await old.model.reloadEngines()
    let failed = try await install(old, draws: true)
    old.test.wine.state.withLock { $0.servers.removeAll() }
    old.test.wine.state.withLock { $0.programs.last }?.end(.exited(0))
    await run([], in: failed, old)
    try await draw("12-launcher-not-installed", size: window, MainView(model: old.model))

    // Just installed, with a window that may be black.
    let new = try Samples()
    try await new.addLauncherEngine()
    let fresh = try await install(new)
    try TestLauncher.fill(new.test.bottles.paths(fresh), icons: Samples.launcherIcons, hasGames: false)
    await run([TestLauncher.process(1)], in: fresh, new)
    try await draw("12-launcher-new", size: window, MainView(model: new.model))

    // In use, next to other games.
    try await library.addLauncherEngine()
    let id = try await install(library)
    try TestLauncher.fill(library.test.bottles.paths(id), icons: Samples.launcherIcons)
    await run([TestLauncher.process(1), TestLauncher.process(2, game: "Lunar Drift")], in: id, library)
    // One game has been measured, and another is to be.
    for game in library.model.launcher(id)?.library.games ?? [] {
        let key = SpeedKey(bottle: id, target: .launcherGame(game.id))
        if game.name == "Lunar Drift" {
            try await library.measure(key.target, in: id)
            await library.model.loadSpeed(key)
        } else if game.name == "Comet Chess" {
            library.model.measureSpeed(key)
        }
    }
    try await draw("12-launcher", size: window, MainView(model: library.model))
    try await draw("12-launcher-small-window", size: NSSize(width: 720, height: 460), MainView(model: library.model))
    library.model.selection = .library
    try await draw("12-launcher-library", size: window, MainView(model: library.model))

    // For docs/images/library.png: the same, with nothing wrong.
    for bottle in library.model.damaged { await library.model.deleteBottle(bottle.id) }
    for entry in library.model.reports.keys { library.model.dismissReport(entry) }
    await library.model.refresh()
    try await draw("14-readme", size: window, MainView(model: library.model))

    // One that the person gave a name of its own.
    await run([], in: id, library)
    await library.model.rename(id, to: "Moonbase (modded)")
    try await draw("12-launcher-renamed", size: window, MainView(model: library.model))
    library.model.selection = .library
    try await draw("12-launcher-renamed-library", size: window, MainView(model: library.model))
}

/// A bottle's snapshots.
@MainActor
func drawSnapshots() async throws {
    let samples = try Samples()
    let ref = try await samples.addAll()[0]
    samples.model.showSnapshots(of: ref.bottle)
    guard let shown = samples.model.snapshotSheet else { return }
    try await draw("15-snapshots-none", size: nil, SnapshotSheet(shown: shown, model: samples.model))
    await samples.model.takeSnapshot(named: "Before the texture mod")
    await samples.model.takeSnapshot(named: "")
    await samples.model.goBack(to: shown.snapshots[1])
    try await draw("15-snapshots", size: nil, SnapshotSheet(shown: shown, model: samples.model))
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in
    do {
        if ProcessInfo.processInfo.environment["ONLY"] == "snapshots" { try await drawSnapshots(); exit(0) }
        try await drawAll()
        try await drawSnapshots()
        exit(0)
    } catch {
        print("failed: \(error)")
        exit(1)
    }
}
app.run()
