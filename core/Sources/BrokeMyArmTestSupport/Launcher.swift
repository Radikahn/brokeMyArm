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
