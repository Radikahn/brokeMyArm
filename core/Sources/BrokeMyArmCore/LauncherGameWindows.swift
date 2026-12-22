import Foundation

/// A window of its own for a game that a launcher starts. Without one, the game
/// opens its windows however it and its launcher like.
public struct GameWindow: Codable, Hashable, Sendable {
    /// The size of the screen that the game sees.
    public var size: DesktopSize
    public var startsInFullScreen: Bool

    public init(size: DesktopSize = .standard, startsInFullScreen: Bool = false) {
        self.size = size
        self.startsInFullScreen = startsInFullScreen
    }
}

extension ProgramRunner {
    /// Gives a launcher's game a window of its own, or takes it away with nil. It
    /// counts from the game's next start.
    @concurrent
    public func setGameWindow(_ window: GameWindow?, for game: LauncherGame.ID, in id: Bottle.ID) async throws {
        let bottle = try store.bottle(id)
        guard bottle.settings.launcher != nil else { throw CoreError.invalidSetting(reason: "\"\(bottle.name)\" has no game launcher") }
        guard LauncherRecipe.isID(game) else { throw CoreError.invalidSetting(reason: "\"\(game.prefix(100))\" can't be a game's ID") }
        if let window, !window.size.isValid { throw CoreError.invalidSetting(reason: "a window of \(window.size) isn't possible") }
        _ = try await store.updateSettings(id) {
            var windows = $0.launcher?.gameWindows ?? [:]
            windows[game] = window
            $0.launcher?.gameWindows = windows.isEmpty ? nil : windows
        }
        // A launcher that runs may start the game itself at any time.
        if store.activity(id).isRunning { try await setUpGameWindows(in: id) }
    }

    /// Writes the windows of a launcher's games to the bottle's registry, where Wine
    /// looks them up by the name of each program.
    func setUpGameWindows(in id: Bottle.ID) async throws {
        guard let recipe = try launcher(in: id), let settings = try store.bottle(id).settings.launcher,
              settings.gameWindows != nil || settings.windowPrograms != nil else { return }
        let windows = settings.gameWindows ?? [:]
        // Without the list of games we don't know their programs, so leave things as they are.
        let library = windows.isEmpty ? LauncherLibrary() : try await store.launcherLibrary(recipe, in: id)

        let (handle, lock) = try await store.lock(id)
        defer { lock.release() }
        let bottle = try store.bottle(id)
        let launchers = Set((recipe.programs.map { String($0.split(separator: "\\").last ?? "") } + recipe.browserArguments.keys).map { $0.lowercased() })
        // Wine tells programs apart by file name only. A name that games with
        // different wishes share, such as a crash reporter's, is left alone.
        var owners: [String: [(program: String, game: LauncherGame)]] = [:]
        for game in library.games {
            guard let folder = bottle.macURL(windowsPath: game.folder) else { continue }
            for program in Self.programs(in: folder) where !launchers.contains(program.lowercased()) {
                owners[program.lowercased(), default: []].append((program, game))
            }
        }
        var programs: [String: (game: LauncherGame, window: GameWindow)] = [:]
        for named in owners.values {
            guard let first = named.first, let window = windows[first.game.id], named.allSatisfy({ windows[$0.game.id] == window }) else { continue }
            programs[first.program] = (first.game, window)
        }

        let removed = Set(settings.windowPrograms ?? []).subtracting(programs.keys)
        let registry = Self.gameWindowRegistry(programs, removed: removed)
        let version = registry.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        guard settings.windowsSetUp != String(version, radix: 16) else { return }
        try bottle.paths.checkFolders()
        let name = "BrokeMyArm windows.reg", folder = try handle.open("data").open("tmp")
        try folder.replaceFile(name, with: registry)
        defer { try? folder.removeFile(name) }
        if bottle.settings.sandbox && sandboxTool == nil { throw CoreError.sandboxToolMissing }
        try await WindowsSetup(engine: store.engines.engine(bottle.settings.engine), paths: bottle.paths, runtime: store.runtime,
                               sandboxTool: bottle.settings.sandbox ? sandboxTool : nil)
            .importRegistry(bottle.paths.temporary.appending(path: name))
        try store.save(id) {
            $0.launcher?.windowPrograms = programs.isEmpty ? nil : programs.keys.sorted()
            $0.launcher?.windowsSetUp = String(version, radix: 16)
        }
    }

    /// The names of the programs directly in a game's folder and one level down,
    /// where the game itself almost always is. Links aren't followed.
    static func programs(in folder: URL) -> [String] {
        func contents(_ url: URL) -> [URL] {
            (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? []
        }
        func isLink(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true }
        let top = contents(folder).filter { !isLink($0) }
        let below = top.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .flatMap(contents).filter { !isLink($0) }
        // The name becomes part of a registry key.
        let names = (top + below).map(\.lastPathComponent).filter { $0.wholeMatch(of: /[^\\\[\]"\p{Cc}]{1,100}\.[Ee][Xx][Ee]/) != nil }
        return Array(Set(names).sorted().prefix(100))
    }

    /// A file for Wine's `regedit`.
    static func gameWindowRegistry(_ programs: [String: (game: LauncherGame, window: GameWindow)], removed: Set<String>) -> Data {
        let base = #"HKEY_CURRENT_USER\Software\Wine"#
        var lines = ["Windows Registry Editor Version 5.00\r\n"]
        var sizes: [String: DesktopSize] = [:]
        for (program, entry) in programs.sorted(by: { $0.key < $1.key }) {
            // The desktop's name is the window's title, and the name of the file
            // where our Mac driver remembers where it was left.
            var desktop = LaunchPlan.desktopName(entry.game.name)
            if desktop.isEmpty || sizes[desktop].map({ $0 != entry.window.size }) == true {
                desktop = LaunchPlan.desktopName("Game \(entry.game.id)")
            }
            sizes[desktop] = entry.window.size
            lines.append("[\(base)\\AppDefaults\\\(program)\\Explorer]\r\n\"Desktop\"=\"\(desktop)\"\r\n")
            lines.append("[\(base)\\AppDefaults\\\(program)\\Mac Driver]\r\n\"PresentedFullScreen\"=\"\(entry.window.startsInFullScreen ? "y" : "n")\"\r\n\"PresentedName\"=\"\(desktop)\"\r\n")
        }
        for program in removed.sorted() {
            lines.append("[\(base)\\AppDefaults\\\(program)\\Explorer]\r\n\"Desktop\"=-\r\n")
            lines.append("[\(base)\\AppDefaults\\\(program)\\Mac Driver]\r\n\"PresentedFullScreen\"=-\r\n\"PresentedName\"=-\r\n")
        }
        if !sizes.isEmpty {
            lines.append("[\(base)\\Explorer\\Desktops]\r\n" + sizes.sorted { $0.key < $1.key }.map { "\"\($0.key)\"=\"\($0.value)\"\r\n" }.joined())
        }
        // Version 5 files are UTF-16.
        return Data([0xFF, 0xFE]) + lines.joined(separator: "\r\n").data(using: .utf16LittleEndian)!
    }
}
