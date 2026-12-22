import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport

/// GOG Galaxy, the Epic Games Launcher, Ubisoft Connect and Battle.net, with made-up files.
struct MoreLauncherTests {
    let directory = TemporaryDirectory()
    static let recipes = RecipeStore(directory: URL(filePath: #filePath).appending(path: "../../../../recipes").standardized)

    private func recipe(_ id: String) throws -> LauncherRecipe { try #require(Self.recipes.launcher(id)) }

    private func put(_ path: String, _ text: String = "") throws { try directory.file("p/" + path, Data(text.utf8)) }
    private func folder(_ path: String) throws { try FileManager.default.createDirectory(at: directory.path("p/" + path), withIntermediateDirectories: true) }

    private func read(_ id: String, folders: [BottleFolder] = []) throws -> LauncherLibrary {
        try folder("drive_c")
        return try LauncherLibraryReader(library: recipe(id).library, driveC: directory.path("p/drive_c"), folders: folders).read()
    }

    /// A key as Wine writes it. The names and values are escaped already.
    private static func key(_ path: String, _ values: [(String, String)]) -> String {
        "[\(path.replacing("\\", with: "\\\\"))] 1766400000\n#time=1dc73\n"
            + values.map { "\"\($0.0)\"=\"\($0.1.replacing("\\", with: "\\\\").replacing("\"", with: "\\\""))\"\n" }.joined() + "\n"
    }
    private func registry(_ keys: String...) throws { try put("system.reg", "WINE REGISTRY Version 2\n\n" + keys.joined()) }

    @Test func whichWorkInTheSandbox() throws {
        #expect(Self.recipes.launchers.filter(\.worksInSandbox).map(\.id).sorted() == ["ea-app", "steam"])
        #expect(try recipe("steam").sandboxNote == nil && recipe("battle-net").sandboxNote == "Nobody has tried Battle.net in the sandbox yet.")
    }

    // MARK: Reading the registry's file

    private func keys(_ text: String, in path: String = #"Software\A"#) -> [WineRegistry.Key] { WineRegistry(data: Data(text.utf8)).keys(in: path) }

    @Test func registryEscapes() throws {
        let text = #"""
        [software\\a\\One] 12
        "Name"="Caf\x00e9 \"Orbit\"\x2122 \\o/"
        "Accent"="\x00e9a"
        "Octal"="a\0b\tc\1011"
        "Path"=str(2):"%A%\\x"
        "Binary"=hex:00,01,\
          02,03
        "Number"=dword:00000001
        "Cut"="no end
        @="default"

        [software\\a\\One\\Inner] 12
        "Name"="not listed"

        [SOFTWARE\\A\\Two\x2122] 12

        [software\\ab\\Three] 12
        "Name"="not listed"
        """#
        let found = keys(text)
        #expect(found.map(\.name) == ["One", "Two™"])
        #expect(found[0].texts == ["name": "Café \"Orbit\"™ \\o/", "accent": "éa", "octal": "a\0b\tcA1", "path": #"%A%\x"#])
    }

    @Test(arguments: ["", "[software\\\\a\\\\", "[software\\\\a\\\\x", "[software\\\\a\\\\One] 1\n\"Name\"=\"half", "[software\\\\a\\\\One] 1\n\"Name\\"])
    func damagedRegistry(text: String) {
        #expect(keys(text).allSatisfy { $0.texts.isEmpty })
    }

    /// The app asks once a second, so an unchanged file isn't read again.
    @Test func theRegistryIsReadAgainOnlyWhenItChanged() throws {
        let file = directory.path("p/system.reg").path
        func write(_ name: String) throws {
            try registry(Self.key(#"Software\A\"# + name, []))
        }
        func names() throws -> [String]? {
            try WineRegistry.keys(in: [#"Software\A"#], file: "system.reg", of: DirectoryHandle.open(directory.path("p").path))?.map(\.name)
        }
        try folder("")
        #expect(try names() == nil)
        try write("One")
        #expect(try names() == ["One"])

        // Changed in place with the same size and date, which nothing but a test does.
        var before = stat()
        #expect(stat(file, &before) == 0)
        let handle = try FileHandle(forWritingTo: URL(filePath: file))
        let text = try String(contentsOfFile: file, encoding: .utf8).replacing("One", with: "Two")
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
        var times = [before.st_atimespec, before.st_mtimespec]
        #expect(utimensat(AT_FDCWD, file, &times, 0) == 0)
        #expect(try names() == ["One"])

        // As Wine saves it: a new file takes the old one's place.
        try write("Six")
        #expect(try names() == ["Six"])
        try FileManager.default.removeItem(atPath: file)
        #expect(try names() == nil)
    }

    // MARK: GOG Galaxy

    private static let gog = #"Software\Wow6432Node\GOG.com\Games\"#

    @Test func gogGames() throws {
        try registry(
            Self.key(Self.gog + "1207", [("gameName", "Tiny Orbit"), ("path", #"C:\GOG Games\Tiny Orbit"#)]),
            Self.key(Self.gog + "1208", [("gameName", "Extra"), ("path", #"C:\GOG Games\Tiny Orbit"#), ("dependsOn", "1207")]),
            Self.key(Self.gog + "1209", [("path", #"C:\GOG Games\No Name\"#)]),
            Self.key(Self.gog + "1210", [("gameName", "Removed"), ("path", #"C:\GOG Games\Removed"#)]),
            Self.key(Self.gog + "1211", [("gameName", "No folder")]),
            Self.key(Self.gog + "1212", [("gameName", "Outside"), ("path", #"C:\GOG Games\..\..\secret"#)]),
            Self.key(Self.gog + "1213", [("gameName", "Quoted"), ("path", #"C:\GOG Games\a" /x"#)]),
            Self.key(Self.gog + "12 14", [("gameName", "Bad ID"), ("path", #"C:\GOG Games\Tiny Orbit"#)]),
            Self.key(Self.gog + "1215", [("gameName", "Link"), ("path", #"C:\GOG Games\Link"#)]),
            Self.key(Self.gog + "1216", [("gameName", "Far"), ("path", #"D:\Far"#)]),
            // Without Wow6432Node, as a 64-bit program would write it.
            Self.key(#"Software\GOG.com\Games\1217"#, [("gameName", "Other place"), ("path", "C:/GOG Games/Tiny Orbit")]))
        try folder("drive_c/GOG Games/Tiny Orbit")
        try folder("drive_c/GOG Games/No Name")
        try folder("secret")
        try FileManager.default.createSymbolicLink(at: directory.path("p/drive_c/GOG Games/Link"), withDestinationURL: directory.path("p/secret"))
        try folder("disk/Far")

        let library = try read("gog-galaxy", folders: [BottleFolder(letter: "D", path: directory.path("p/disk").path)])
        #expect(library.games.map(\.id) == ["1216", "1209", "1217", "1207"])
        #expect(library.games.map(\.name) == ["Far", "No Name", "Other place", "Tiny Orbit"])
        #expect(library.games.map(\.folder) == [#"D:\Far"#, #"C:\GOG Games\No Name"#, #"C:\GOG Games\Tiny Orbit"#, #"C:\GOG Games\Tiny Orbit"#])
        #expect(library.games.allSatisfy { $0.isInstalled && $0.download == nil })
        #expect(library.folders.sorted() == [#"C:\GOG Games"#, #"D:\"#] && library.missingFolders.isEmpty)

        let without = try read("gog-galaxy", folders: [BottleFolder(letter: "D", path: "/Volumes/BrokeMyArm no such disk/Games")])
        #expect(without.games.map(\.id) == ["1209", "1217", "1207"])
        #expect(without.missingFolders == [.init(path: #"D:\"#, problem: "the disk \"BrokeMyArm no such disk\" isn't connected")])
    }

    @Test func noRegistryAndAHugeOne() throws {
        #expect(try read("gog-galaxy").games.isEmpty)
        let file = directory.path("p/system.reg")
        try put("system.reg")
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(WineRegistry.fileLimit) + 1)
        try handle.close()
        #expect(throws: CoreError.self) { try read("gog-galaxy") }
    }

    // MARK: Ubisoft Connect

    @Test func ubisoftGames() throws {
        let key = #"Software\Wow6432Node\Ubisoft\Launcher\Installs\"#
        try registry(["1", "2", "3", "4"].map { Self.key(key + $0, [("InstallDir", "C:/Ubisoft/Game \($0)/")]) }.joined())
        for number in 1...3 { try folder("drive_c/Ubisoft/Game \(number)") }
        try directory.file("p/drive_c/Ubisoft/Game 1/uplay_install.state", Data([0x0A, 1]))
        try directory.file("p/drive_c/Ubisoft/Game 2/uplay_install.state", Data([0x08]))
        let games = try read("ubisoft-connect").games
        #expect(games.map(\.name) == ["Game 1", "Game 2", "Game 3"])
        #expect(games.map(\.isInstalled) == [true, false, true])
    }

    // MARK: Battle.net

    @Test func battleNetGames() throws {
        let key = #"Software\Wow6432Node\Microsoft\Windows\CurrentVersion\Uninstall\"#
        func entry(_ name: String, _ uid: String) -> String {
            Self.key(key + name, [("DisplayName", name), ("InstallLocation", #"C:\Games\"# + name),
                                  ("UninstallString", #""C:\ProgramData\Battle.net\Agent\Blizzard Uninstaller.exe" --lang=enUS --uid="# + uid + " --displayname=x")])
        }
        try registry(entry("Hearthstone", "hs_beta"), entry("StarCraft II", "s2_enus"), entry("Battle.net", "battle.net"),
                     Self.key(key + "Other", [("DisplayName", "Other"), ("InstallLocation", #"C:\Games\Other"#), ("UninstallString", "unins000.exe")]))
        for name in ["Hearthstone", "StarCraft II", "Battle.net", "Other"] { try folder("drive_c/Games/\(name)") }
        let games = try read("battle-net").games
        #expect(games.map(\.id) == ["hs_beta", "s2_enus"] && games.map(\.name) == ["Hearthstone", "StarCraft II"])
    }

    // MARK: The Epic Games Launcher

    @Test func epicGames() throws {
        let manifests = "drive_c/ProgramData/Epic/EpicGamesLauncher/Data/Manifests/"
        func item(_ file: String, _ app: String, _ more: String = "", path: String? = nil, catalog: Bool = true) throws {
            let ids = catalog ? #""CatalogNamespace": "ns", "CatalogItemId": "item","# : ""
            try put(manifests + file + ".item", #"{"AppName": "\#(app)", "InstallLocation": "C:\\Epic\\\#(path ?? app)", \#(ids) "DisplayName": "Game \#(app)" \#(more)}"#)
            try folder("drive_c/Epic/\(path ?? app)")
        }
        try item("a", "Whole", #", "InstallSize": 5000, "MainGameAppName": "Whole""#)
        try item("b", "Partial", #", "bIsIncompleteInstall": true"#)
        try item("c", "Extra", #", "AppCategories": ["public", "addons"]"#)
        try item("d", "Launchable", #", "AppCategories": ["addons", "addons/launchable"], "InstallSize": "much""#)
        try item("e", "Plugin", #", "AppCategories": ["plugins", "plugins/engine"]"#)
        try item("f", "Part", #", "MainGameAppName": "Whole""#)
        try item("g", "Bare", catalog: false)
        try item("h", "bad id")
        try item("i", "Whole")
        try put(manifests + "empty.item")
        try put(manifests + "broken.item", #"{"AppName": "x""#)
        try put(manifests + "list.item", "[1]")
        try put(manifests + "wrong.item", #"{"AppName": 7, "InstallLocation": ["x"]}"#)
        try put(manifests + "other.txt", #"{"AppName": "Text", "InstallLocation": "C:\\Epic\\Whole"}"#)
        try put(manifests + "huge.item", String(repeating: " ", count: 4 << 20) + #"{"AppName": "Huge", "InstallLocation": "C:\\Epic\\Whole"}"#)
        let games = try read("epic-games").games
        #expect(games.map(\.id) == ["Bare", "ns:item:Launchable", "ns:item:Partial", "ns:item:Whole"])
        #expect(games.map(\.isInstalled) == [true, true, false, true])
        #expect(games.map(\.size) == [nil, nil, nil, 5000])
    }

    // MARK: Starting and quitting

    @Test func arguments() throws {
        #expect(try recipe("gog-galaxy").arguments(toPlay: "1207", in: #"C:\GOG Games\Tiny Orbit"#)
                == ["/command=runGame", "/gameId=1207", #"/path=C:\GOG Games\Tiny Orbit"#])
        #expect(try recipe("epic-games").arguments(toPlay: "ns:item:app")
                == ["-SkipBuildPatchPrereq", "com.epicgames.launcher://apps/ns%3Aitem%3Aapp?action=launch&silent=true"])
        #expect(try recipe("ubisoft-connect").arguments(toPlay: "635") == ["uplay://launch/635/0"])
        let battle = try recipe("battle-net")
        #expect(try battle.arguments(toPlay: "hs_beta") == ["--exec=launch WTCG"])
        #expect(try battle.arguments(toPlay: "s2_enus") == ["--exec=launch S2"])
        #expect(try battle.arguments(toPlay: "wow_classic") == ["--exec=launch WoW_wow_classic"])
        #expect(try battle.arguments(toPlay: "newgame") == ["--exec=launch newgame"])
        #expect(throws: CoreError.self) { try battle.arguments(toPlay: "a b") }
        #expect(try recipe("gog-galaxy").quitArguments == ["/command=shutdown"])
        #expect(battle.quitArguments == ["--exec=shutdown"])
        #expect(try recipe("epic-games").quitArguments == nil && recipe("ubisoft-connect").quitArguments == nil)
    }

    @Test(arguments: [("EpicInstaller-19.1.3 (1).msi", "epic-games"), ("EpicGamesLauncherInstaller.msi", "epic-games"), ("GOG_Galaxy_2.0.exe", "gog-galaxy"),
                      ("setup_galaxy_2.1.1.exe", "gog-galaxy"), ("UbisoftConnectInstaller.exe", "ubisoft-connect"), ("Battle.net-Setup.exe", "battle-net")])
    func installers(file: String, id: String) {
        #expect(Self.recipes.launcher(installedBy: URL(filePath: "/x/" + file))?.id == id)
    }

    @Test(arguments: [("\"folder\": \"path\",", ""), ("\"registry\": {", "\"registri\": {"), ("\"format\": \"registry\"", "\"format\": \"epic\""),
                      ("HKEY_LOCAL_MACHINE\\\\Software\\\\GOG.com", "HKEY_USERS\\\\GOG.com"),
                      ("\"partOf\": \"dependsOn\"", "\"state\": { \"file\": \"a/b\", \"installed\": 1 }"), ("/gameId={id}", "/gameId=")])
    func mistakesInARegistryRecipe(old: String, new: String) throws {
        let text = try String(contentsOf: URL(filePath: #filePath).appending(path: "../../../../recipes/gog-galaxy/launcher.json").standardized, encoding: .utf8)
        #expect(text.contains(old))
        #expect(throws: CoreError.self) { try LauncherRecipe(data: Data(text.replacingOccurrences(of: old, with: new).utf8)) }
    }
}
