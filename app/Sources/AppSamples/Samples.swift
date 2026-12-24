import AppKit
import BrokeMyArmCore
import BrokeMyArmTestSupport
import BrokeMyArmUI

/// Invented games in a temporary library, run by a stand-in for Wine.
@MainActor
public struct Samples {
    public let test: TestWorkspace
    public let model: AppModel

    public static let oldEngine = "prebuilt-wine-8.16-3shain-dxmt-0.81"
    public static let newEngine = "local-wine-12.0-rc3-dxmt-0.81"

    /// One setting as it should be, one that isn't, and one with several values.
    public static let recipe = #"""
        {"version": 1, "programs": ["HarbourRacer.exe", "NightSignal.exe"], "settingsFile": "Documents/Sample/settings.ini", "settings": [
          {"section": "Sound", "key": "Reverb", "label": "Reverberation", "explanation": "Sounds repeat when it's on.", "recommended": "0",
           "values": [{"value": "0", "label": "Off"}, {"value": "1", "label": "On"}]},
          {"section": "Video", "key": "Shadows", "label": "Soft shadows", "explanation": "Looks better, but can flicker.", "recommended": "0",
           "values": [{"value": "0", "label": "Off"}, {"value": "1", "label": "On"}]},
          {"section": "Video", "key": "Detail", "label": "Level of detail", "explanation": "How far away things are drawn.",
           "values": [{"value": "0", "label": "Low"}, {"value": "1", "label": "Medium"}, {"value": "2", "label": "High"}]}]}
        """#

    /// Where new versions come from. Without it, the app is one that can't update itself.
    public let updates: PretendUpdates?

    public init(hasEngines: Bool = true, hasUpdates: Bool = false) throws {
        let updates = hasUpdates ? PretendUpdates() : nil
        self.updates = updates
        test = try TestWorkspace(engines: hasEngines ? [Self.oldEngine, Self.newEngine] : [], recipe: Self.recipe, launcher: TestLauncher.recipe,
                                 updates: updates)
        model = AppModel(workspace: test.workspace)
    }

    /// Makes a game's folder as if someone had installed it, with a few other programs.
    public func folder(_ name: String, program: String, symbol: String, colors: [NSColor], is64: Bool, imports: [String]) throws -> URL {
        let builder = PEBuilder(is64: is64, imports: imports, icon: Self.icon(symbol, colors), productName: name)
        try test.directory.file("Installed/\(name)/\(program)", builder.build() + Data(count: 6_000_000))
        try test.directory.file("Installed/\(name)/Settings.exe", PEBuilder(is64: is64).build())
        try test.directory.file("Installed/\(name)/unins000.exe", PEBuilder().build())
        try test.directory.file("Installed/\(name)/Redist/vcredist_x86.exe", PEBuilder().build())
        return test.directory.path("Installed/\(name)")
    }

    public func racer() throws -> URL {
        try folder("Harbour Racer", program: "HarbourRacer.exe", symbol: "car.side.fill", colors: [.systemOrange, .systemRed], is64: false, imports: ["d3d11.dll"])
    }

    /// An engine that doesn't have the fault with 32-bit games.
    public func addFixedEngine() async throws {
        try addEngineFiles()
        await model.reloadEngines()
    }

    /// The same, for an app that hasn't noticed it yet.
    public func addEngineFiles() throws {
        try TestWorkspace.addEngine("local-wine-12.1-fixed", manifest: #"{"manifestVersion": 1, "name": "Wine 12.1 with fixes", "windowsArchitectures": ["i386", "x86_64"], "graphicsMethods": ["dxmt", "wine"], "fixes": ["wow64-mode-switch"], "features": ["resizable-desktop", "fast-sync"]}"#, in: test.directory)
    }

    /// An engine that shows launchers, and draws their pages both ways.
    public func addLauncherEngine() async throws {
        try TestWorkspace.addEngine("local-wine-12.2-launchers", manifest: #"{"manifestVersion": 1, "components": {"wine": "12.2"}, "windowsArchitectures": ["i386", "x86_64"], "graphicsMethods": ["dxmt", "wine"], "features": ["browser-arguments", "cross-process-windows"]}"#, in: test.directory)
        await model.reloadEngines()
    }

    public static var launcherIcons: [String: Data] {
        ["Moonbase": icon("moon.stars.fill", [.systemGray, .black]), "Lunar Drift": icon("sailboat.fill", [.systemMint, .systemBlue]), "Comet Chess": icon("crown.fill", [.systemYellow, .systemBrown])]
    }

    /// Keeps a measurement as one from playing would be: a minute at 40 frames a
    /// second that the graphics chip held back, with two freezes.
    public func measure(_ target: SpeedRecorder.Target, in bottle: Bottle.ID) async throws {
        let intervals = [Double](repeating: 25, count: 2400) + [80, 90]
        let line = "2026-12-22 12:00:10.000 wine[1:1] metal-HUD: \(intervals.count),1.0,1.0," + intervals.map { "\($0),23.0" }.joined(separator: ",")
        guard let report = SpeedReport(program: "Game", engine: Self.newEngine, frames: FrameLog(line).frames[1] ?? [], width: 1920, height: 1080,
                                       processorShares: ["game.exe": 0.7], isQuiet: true) else { return }
        try await model.workspace.bottles.saveSpeedReport(report, of: target, in: bottle)
    }

    public func installer() throws -> URL { try test.directory.file("Disc/setup_marble_keep_1.4.exe", PEBuilder().build()) }

    /// Ends the installer, with a game left behind as a real one would.
    public func endInstaller(leavesGame: Bool = true) async throws {
        if leavesGame { try leaveGame() }
        test.wine.state.withLock { $0.servers.removeAll() }
        test.wine.state.withLock { $0.programs.last }?.end(.exited(0))
        await model.refresh()
    }

    private func leaveGame() throws {
        let game = try folder("Marble Keep", program: "keep.exe", symbol: "building.columns.fill", colors: [.systemTeal, .systemBlue], is64: false, imports: ["d3d9.dll"])
        let programs = model.installations[0].paths.driveC.appending(path: "Program Files (x86)")
        try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: game, to: programs.appending(path: "Marble Keep"))
    }

    public func addAll() async throws -> [GameRef] {
        let folders = try [
            racer(),
            folder("Night Signal", program: "NightSignal.exe", symbol: "antenna.radiowaves.left.and.right", colors: [.systemIndigo, .black], is64: true, imports: ["d3d11.dll"]),
            folder("Marble Keep II: The Longest Winter", program: "keep2.exe", symbol: "building.columns.fill", colors: [.systemTeal, .systemBlue], is64: false, imports: ["d3d9.dll"]),
            folder("Tiny Orbit", program: "orbit.exe", symbol: "globe.americas.fill", colors: [.systemPink, .systemPurple], is64: true, imports: ["opengl32.dll"]),
        ]
        await model.reloadEngines()
        var result: [GameRef] = []
        for folder in folders {
            let scan = try await GameScan.scan(folder)
            var new = NewGame(scan)
            new.engine = EngineStore.recommended(for: scan.best.program, among: model.engines)?.id
            result.append(try await test.bottles.addGame(new))
        }
        try await test.bottles.updateGame(result[1].game, in: result[1].bottle) { $0.lastPlayed = .now - 86_400 * 1.2 }
        await model.refresh()
        return result
    }

    /// Plays a game that crashes with this line in its log.
    public func crash(_ ref: GameRef, _ line: String) async throws {
        await model.play(ref)
        let (process, log) = test.wine.state.withLock { ($0.programs.last!, $0.specs.last!.log!) }
        let file = try FileHandle(forWritingTo: log)
        try file.seekToEnd()
        try file.write(contentsOf: Data((line + "\n").utf8))
        test.wine.state.withLock { $0.servers.removeAll() }
        process.end(.exited(5))
        for _ in 0..<50 where model.reports[ref] == nil { try await Task.sleep(for: .milliseconds(100)) }
    }

    /// A bottle whose settings someone broke.
    public func damage() throws {
        let id = Bottle.ID().description
        try test.directory.file("\(test.bottles.directory.lastPathComponent)/\(id)/bottle.json", Data("{".utf8))
    }

    public static func icon(_ symbol: String, _ colors: [NSColor]) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 256, pixelsHigh: 256, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGradient(colors: colors)!.draw(in: NSBezierPath(roundedRect: NSRect(x: 8, y: 8, width: 240, height: 240), xRadius: 52, yRadius: 52), angle: -60)
        let configuration = NSImage.SymbolConfiguration(pointSize: 110, weight: .semibold).applying(.init(paletteColors: [.white]))
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) {
            image.draw(in: NSRect(x: (256 - image.size.width) / 2, y: (256 - image.size.height) / 2, width: image.size.width, height: image.size.height))
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }
}
