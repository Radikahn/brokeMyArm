import BrokeMyArmCore
import Foundation

/// A made-up launcher for tests, with its games where Steam keeps them.
public enum TestLauncher {
    public static let recipe = """
        {"version": 1, "id": "moonbase", "name": "Moonbase", "page": "https://moonbase.example/get",
         "installer": {"fileNames": ["MoonbaseSetup.exe"], "arguments": []},
         "programs": ["C:\\\\Program Files\\\\Moonbase\\\\moonbase.exe"],
         "arguments": [], "playArguments": ["-play", "{id}"], "quitArguments": ["-shutdown"],
         "library": {"format": "steam", "folder": "C:\\\\Program Files\\\\Moonbase", "hidden": []},
         "browserArguments": {}, "dllOverrides": {}, "environment": {}, "registry": []}
        """
    public static let games = [("12", "Lunar Drift"), ("15", "Comet Chess")]

    /// Puts the launcher and its games in a bottle, as its installer and it would.
    /// - Parameter icons: Pictures for programs, by the name of the game or "Moonbase".
    public static func fill(_ paths: BottlePaths, icons: [String: Data] = [:], hasGames: Bool = true) throws {
        let folder = paths.driveC.appending(path: "Program Files/Moonbase")
        try FileManager.default.createDirectory(at: folder.appending(path: "steamapps/common"), withIntermediateDirectories: true)
        try PEBuilder(icon: icons["Moonbase"]).build().write(to: folder.appending(path: "moonbase.exe"))
        for (id, name) in games where hasGames {
            try FileManager.default.createDirectory(at: folder.appending(path: "steamapps/common/\(name)"), withIntermediateDirectories: true)
            try PEBuilder(icon: icons[name]).build().write(to: folder.appending(path: "steamapps/common/\(name)/game.exe"))
            try Data(#""AppState" { "appid" "\#(id)" "name" "\#(name)" "installdir" "\#(name)" "StateFlags" "4" }"#.utf8)
                .write(to: folder.appending(path: "steamapps/appmanifest_\(id).acf"))
        }
    }

    /// The process of the launcher, or of one of its games.
    public static func process(_ pid: Int32, game: String? = nil) -> BottleProcess {
        BottleProcess(pid: pid, started: Date(timeIntervalSince1970: TimeInterval(pid)),
                      program: #"C:\Program Files\Moonbase\"# + (game.map { #"steamapps\common\"# + $0 + #"\game.exe"# } ?? "moonbase.exe"))
    }
}

/// A made-up launcher that keeps its games in the registry, and can't be asked to quit.
public enum TestRegistryLauncher {
    public static let recipe = """
        {"version": 1, "id": "comet", "name": "Comet", "page": "https://comet.example/get",
         "installer": {"fileNames": ["CometSetup.exe"]},
         "programs": ["C:\\\\Program Files\\\\Comet\\\\comet.exe"],
         "playArguments": ["-run", "{id}", "/path={folder}"],
         "library": {"format": "registry", "registry": {"key": "HKEY_LOCAL_MACHINE\\\\Software\\\\Comet\\\\Games",
                     "folder": "path", "name": "title", "state": {"file": "install.state", "installed": 10}}}}
        """

    /// Puts the launcher in a bottle with a game that is ready and one that is downloading.
    public static func fill(_ paths: BottlePaths) throws {
        let folder = paths.driveC.appending(path: "Program Files/Comet")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try PEBuilder().build().write(to: folder.appending(path: "comet.exe"))
        var registry = "WINE REGISTRY Version 2\n\n"
        for (id, name, state) in [("1", "Far Comet", UInt8(10)), ("2", "Slow Comet", UInt8(8))] {
            let game = paths.driveC.appending(path: "Comet Games/\(name)")
            try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
            try Data([state]).write(to: game.appending(path: "install.state"))
            registry += "[Software\\\\Wow6432Node\\\\Comet\\\\Games\\\\\(id)] 1\n\"title\"=\"\(name)\"\n\"path\"=\"C:\\\\Comet Games\\\\\(name)\"\n\n"
        }
        try Data(registry.utf8).write(to: paths.prefix.appending(path: "system.reg"))
    }
}
