import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport

struct LauncherTests {
    static let recipe = """
        {"version": 1, "id": "moonbase", "name": "Moonbase", "page": "https://moonbase.example/get",
         "installer": {"fileNames": ["MoonbaseSetup.exe"], "arguments": ["/start"]},
         "programs": ["C:\\\\Program Files\\\\Moonbase\\\\new.exe", "C:\\\\Program Files\\\\Moonbase\\\\moonbase.exe"],
         "ownPrograms": ["moonbase.exe"],
         "arguments": ["-quiet"], "playArguments": ["-play", "moon://{id}"], "quitArguments": ["-shutdown"],
         "library": {"format": "steam", "folder": "C:\\\\Program Files\\\\Moonbase", "hidden": ["7"]},
         "browserArguments": {"moonweb.exe": "--one --two=\\"a b\\""},
         "dllOverrides": {"moonui": "native"}, "environment": {"MOON": "full"},
         "registry": [{"key": "HKEY_CURRENT_USER\\\\Software\\\\Moonbase", "name": "Path", "text": "C:\\\\Games"},
                      {"key": "HKEY_CURRENT_USER\\\\Software\\\\Moonbase", "name": "Count", "number": 258}]}
        """
    let test: TestWorkspace
    var store: BottleStore { test.bottles }
    var runner: ProgramRunner { test.runner }

    init() throws { test = try TestWorkspace(launcher: Self.recipe) }

    private func recipe() throws -> LauncherRecipe { try #require(runner.recipes.launcher("moonbase")) }
    private func put(_ path: String, _ data: Data, in id: Bottle.ID) throws {
        let file = store.paths(id).driveC.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }
    private func put(_ path: String, _ text: String, in id: Bottle.ID) throws { try put(path, Data(text.utf8), in: id) }
    /// A bottle whose installer has put the launcher in place.
    private func installed() async throws -> Bottle.ID {
        let installer = try test.directory.file("downloads/MoonbaseSetup.exe", PEBuilder().build())
        let id = try await runner.install(NewInstallation(name: "Moonbase", installer: installer, sandbox: .off, launcher: recipe())).bottle
        try put("Program Files/Moonbase/moonbase.exe", PEBuilder().build(), in: id)
        return id
    }
    private func features(_ names: [String]) throws {
        try test.directory.file("engines/engine-1/engine.json", JSONEncoder().encode(EngineManifest(manifestVersion: 1, features: names)))
    }
    private var lastArguments: [String] { test.wine.state.withLock { $0.specs.last { $0.executable.lastPathComponent == "wine" }?.arguments ?? [] } }

    // MARK: The recipe

    /// The ones we ship. A mistake in one would only show as a missing launcher.
    @Test func ourRecipesCanBeRead() throws {
        let folder = URL(filePath: #filePath).appending(path: "../../../../recipes").standardized
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).map { $0.appending(path: "launcher.json") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        #expect(files.count >= 2)
        for file in files {
            let recipe = try LauncherRecipe(data: Data(contentsOf: file))
            #expect(recipe.id == file.deletingLastPathComponent().lastPathComponent)
            #expect(recipe.programs.allSatisfy { path in recipe.ownPrograms.contains { path.lowercased().hasSuffix("\\" + $0.lowercased()) } })
        }
        let recipes = RecipeStore(directory: folder)
        #expect(recipes.launcher(installedBy: URL(filePath: "/x/SteamSetup (1).exe"))?.id == "steam")
        #expect(recipes.launcher(installedBy: URL(filePath: "/x/eaappinstaller.exe"))?.id == "ea-app")
        #expect(recipes.launcher(installedBy: URL(filePath: "/x/setup.exe")) == nil)
        #expect(try recipes.launcher("ea-app")?.arguments(toPlay: "1006,1007") == ["origin2://game/launch?offerIds=1006,1007&autoDownload=1"])
    }

    @Test(arguments: [
        ("\"version\": 1", "\"version\": 2"), ("https://moonbase.example/get", "http://moonbase.example"), ("\"id\": \"moonbase\"", "\"id\": \"../x\""),
        ("moon://{id}", "moon://"), ("\"arguments\": [\"-quiet\"]", "\"argumnets\": []"), ("moonweb.exe", "a\\\\moonweb.exe"),
        ("[\"moonbase.exe\"]", "[\"a\\\\moonbase.exe\"]"),
        ("HKEY_CURRENT_USER\\\\Software\\\\Moonbase\", \"name\": \"Path", "HKEY_USERS\\\\x]\", \"name\": \"Path"), ("\"MOON\"", "\"WINEPREFIX\""),
        ("C:\\\\\\\\Program Files\\\\\\\\Moonbase\\\\\\\\new.exe".replacing("\\\\\\\\", with: "\\\\"), "D:\\\\new.exe"),
    ])
    func mistakesInARecipe(old: String, new: String) throws {
        #expect(Self.recipe.contains(old))
        #expect(throws: CoreError.self) { try LauncherRecipe(data: Data(Self.recipe.replacingOccurrences(of: old, with: new).utf8)) }
    }

    @Test func registryFile() throws {
        let file = try #require(try recipe().registryFile())
        #expect(file.prefix(2) == Data([0xFF, 0xFE]))
        #expect(String(data: file, encoding: .utf16) == [
            "Windows Registry Editor Version 5.00", "",
            #"[HKEY_CURRENT_USER\Software\Moonbase]"#, #""Path"="C:\\Games""#, "",
            #"[HKEY_CURRENT_USER\Software\Moonbase]"#, #""Count"=dword:00000102"#, "",
            #"[HKEY_CURRENT_USER\Software\Wine\AppDefaults\moonweb.exe]"#, #""BrowserArguments"="--one --two=\"a b\"""#, "",
            #"[HKEY_CURRENT_USER\Software\Wine\AppDefaults\moonbase.exe]"#, #""StepsBack"="y""#, "", "",
        ].joined(separator: "\r\n"))
    }

    // MARK: Installing and starting

    @Test func installsAndPlays() async throws {
        let id = try await installed()
        let bottle = try store.bottle(id)
        #expect(bottle.settings.launcher?.recipe == "moonbase" && !bottle.settings.sandbox)
        #expect(bottle.settings.environment == ["MOON": "full"] && bottle.settings.dllOverrides == ["moonui": .native])
        #expect(lastArguments.last == "/start")
        #expect(test.wine.state.withLock { $0.registryFiles.count } == 1)
        #expect(!FileManager.default.fileExists(atPath: bottle.paths.temporary.path + "/BrokeMyArm launcher.reg"))

        let running = try await runner.openLauncher(in: id)
        #expect(running.plan.program.name == "moonbase.exe" && running.plan.method.id == .dxmt)
        #expect(Array(lastArguments.suffix(1)) == ["-quiet"])
        #expect(test.wine.state.withLock { $0.specs.last { $0.display != nil }?.display?.except } == ["moonbase.exe"])
        #expect(try store.bottle(id).settings.installation == nil)
        _ = try await runner.play("12", withLauncherIn: id)
        #expect(Array(lastArguments.suffix(3)) == ["-quiet", "-play", "moon://12"])
        await #expect(throws: CoreError.self) { try await runner.play("1 -x", withLauncherIn: id) }
        #expect(try await runner.quitLauncher(in: id))
        #expect(lastArguments.last == "-shutdown")
        // Nothing changed, so the registry is left alone.
        #expect(test.wine.state.withLock { $0.registryFiles.count } == 1)

        try await runner.stop(id)
        let count = test.wine.state.withLock { $0.specs.count }
        #expect(try await runner.quitLauncher(in: id))
        #expect(test.wine.state.withLock { $0.specs.count } == count)
    }

    /// Someone can change a recipe and try again without installing anything again.
    @Test func aChangedRecipeIsSetUpAgain() async throws {
        let id = try await installed()
        try test.directory.file("recipes/a-launcher/launcher.json", Data(Self.recipe.replacing("--one", with: "--three").utf8))
        let changed = ProgramRunner(store: store, sandboxTool: nil, recipes: RecipeStore(directory: test.directory.path("recipes")))
        _ = try await changed.openLauncher(in: id)
        let files = test.wine.state.withLock { $0.registryFiles }
        #expect(files.count == 2 && files[1].contains("--three"))
        try await runner.stop(id)
    }

    /// Two changes in a row: the first one waits while the second one is saved.
    @Test func aWindowThatIsTakenBackAtOnceIsNotSetUp() async throws {
        let id = try await installed()
        try put("Program Files/Moonbase/steamapps/appmanifest_12.acf", #""AppState" { "appid" "12" "name" "Drift" "installdir" "Drift" "StateFlags" "4" }"#, in: id)
        try put("Program Files/Moonbase/steamapps/common/Drift/drift.exe", PEBuilder().build(), in: id)
        _ = try await store.updateSettings(id) { $0.launcher?.gameWindows = ["12": GameWindow()] }
        let (_, lock) = try await store.lock(id)
        async let first: Void = runner.setUpGameWindows(in: id)
        try await Task.sleep(for: .milliseconds(500))
        try store.save(id) { $0.launcher?.gameWindows = nil }
        lock.release()
        try await first
        #expect(!test.wine.state.withLock { $0.registryFiles.contains { $0.contains("drift.exe") } })
        #expect(try store.bottle(id).settings.launcher?.windowPrograms == nil)
        try await runner.stop(id)
    }

    /// Wine doesn't add the switches to a program that we start ourselves.
    @Test func aLauncherThatIsItsOwnBrowserGetsTheSwitches() async throws {
        let id = try await installed()
        try features(["browser-arguments", "cross-process-windows"])
        try test.directory.file("recipes/a-launcher/launcher.json", Data(Self.recipe.replacing("moonweb.exe", with: "MoonBase.exe").utf8))
        let runner = ProgramRunner(store: store, sandboxTool: nil, recipes: RecipeStore(directory: test.directory.path("recipes")))
        _ = try await runner.openLauncher(in: id)
        #expect(Array(lastArguments.suffix(3)) == ["-quiet", "--one", "--two=a b"])
        _ = try await runner.play("12", withLauncherIn: id)
        #expect(Array(lastArguments.suffix(5)) == ["-quiet", "-play", "moon://12", "--one", "--two=a b"])
        #expect(try await runner.quitLauncher(in: id))
        #expect(Array(lastArguments.suffix(3)) == ["-shutdown", "--one", "--two=a b"])
        // However it's started, but no switch twice, and not for other programs.
        let program = #"C:\Program Files\Moonbase\moonbase.exe"#
        #expect(try runner.plan(LaunchRequest(program: program, arguments: ["--two=c"]), in: id).process.arguments.suffix(2) == ["--two=c", "--one"])
        try put("other.exe", PEBuilder().build(), in: id)
        #expect(try runner.plan(LaunchRequest(program: #"C:\other.exe"#, arguments: ["-x"]), in: id).process.arguments.last == "-x")

        try await store.setLauncherBrowser(.separateProcess, in: id)
        #expect(try runner.plan(LaunchRequest(program: program, arguments: ["-x"]), in: id).process.arguments.last == "-x")
        // An engine that can't show other processes' windows gets them all the same.
        try features([])
        #expect(try runner.plan(LaunchRequest(program: program), in: id).process.arguments.last == "--two=a b")
        try await runner.stop(id)
    }

    /// A 32-bit Chromium's pages don't start with its own sandbox, in either way.
    @Test func aSeparateProcessKeepsOnlyTheSandboxSwitch() throws {
        let recipe = try LauncherRecipe(data: Data(Self.recipe.replacing(#"--one --two=\"a b\""#, with: "--in-process-gpu --no-sandbox --disable-gpu").utf8))
        let file = try #require(recipe.registryFile(.separateProcess).flatMap { String(data: $0, encoding: .utf16) })
        #expect(file.contains(#""BrowserArguments"="--no-sandbox""#))
        #expect(recipe.switches(.oneProcess) == recipe.browserArguments)
        #expect(try self.recipe().switches(.separateProcess) == ["moonweb.exe": ""])
    }

    /// The two ways to keep a launcher's window from staying black.
    @Test func theBrowserCanDrawFromASeparateProcess() async throws {
        let id = try await installed()
        #expect(try store.bottle(id).settings.launcher?.browser == .oneProcess)
        await #expect(throws: CoreError.self) { try await store.setLauncherBrowser(.separateProcess, in: id) }

        try features(["browser-arguments", "cross-process-windows"])
        try await store.setLauncherBrowser(.separateProcess, in: id)
        #expect(try BottleSettings.read(store.bottle(id).settings.encoded(), path: "x").launcher?.browser == .separateProcess)
        _ = try await runner.openLauncher(in: id)
        var files = test.wine.state.withLock { $0.registryFiles }
        #expect(files.count == 2 && files[1].contains(#""BrowserArguments"=-"#) && !files[1].contains("--one"))

        try await store.setLauncherBrowser(.oneProcess, in: id)
        _ = try await runner.openLauncher(in: id)
        files = test.wine.state.withLock { $0.registryFiles }
        #expect(files.count == 3 && files[2].contains("--one"))

        // An engine without it gets the switches, whatever was chosen.
        try await store.setLauncherBrowser(.separateProcess, in: id)
        try features([])
        _ = try await runner.openLauncher(in: id)
        #expect(test.wine.state.withLock { $0.registryFiles.count } == 3)
        try await runner.stop(id)
        let other = try await store.create(name: "Any").id
        await #expect(throws: CoreError.self) { try await store.setLauncherBrowser(.oneProcess, in: other) }
    }

    @Test func whatALauncherNeeds() async throws {
        let installer = try test.directory.file("downloads/MoonbaseSetup.exe", PEBuilder().build()), launcher = try recipe()
        await #expect(throws: CoreError.self) { try await runner.install(NewInstallation(name: "A", installer: installer, launcher: launcher)) }
        let id = try await store.create(name: "Any").id
        await #expect(throws: CoreError.self) { try await runner.openLauncher(in: id) }
        #expect(try await !runner.quitLauncher(in: id))
    }

    /// Two of a kind can only be told apart by what the person calls them.
    @Test func aLauncherWithANameOfItsOwn() async throws {
        let id = try await installed()
        try put("Program Files/Moonbase/steamapps/appmanifest_15.acf", Self.app("15", "Big Orbit", "Big", flags: 1026, more: "\"BytesToDownload\" \"400\" \"BytesDownloaded\" \"100\""), in: id)
        #expect(await store.launcherStatus(of: try store.bottle(id), recipe: try recipe()).name == "Moonbase")
        let status = await store.launcherStatus(of: try await store.rename(id, to: "Moonbase (modded)"), recipe: try recipe())
        #expect(status.name == "Moonbase (modded)" && status.recipe.name == "Moonbase")
        #expect(status.whatElseEnds == "Downloading Big Orbit stops until you open Moonbase (modded) again.")
        try await runner.stop(id)
    }

    // MARK: Steam's library

    private static func app(_ id: String, _ name: String, _ folder: String, flags: Int, more: String = "") -> String {
        "\"AppState\"\n{\n\t\"appid\"\t\t\"\(id)\"\n\t\"name\"\t\t\"\(name)\"\n\t\"StateFlags\"\t\t\"\(flags)\"\n\t\"installdir\"\t\t\"\(folder)\"\n\(more)}\n"
    }

    @Test func steamLibrary() async throws {
        let id = try await installed(), apps = "Program Files/Moonbase/steamapps/"
        try put(apps + "libraryfolders.vdf", #"""
            "libraryfolders"
            {
                "0" { "path" "C:\\Program Files\\Moonbase" "label" "" "apps" { "12" "1000" } }
                "1" { "path" "C:\\More Games" }
                "2" "E:\\Old"   // how older versions wrote it
                "contentstatsid" "-1"
            }
            """#, in: id)
        try put(apps + "appmanifest_12.acf", Self.app("12", "Tiny Orbit™", "Tiny Orbit", flags: 4, more: "\"SizeOnDisk\" \"1000\" \"LastPlayed\" \"1700000000\" \"UserConfig\" { \"name\" \"no\" }"), in: id)
        try put(apps + "appmanifest_7.acf", Self.app("7", "Shared parts", "Shared", flags: 4), in: id)
        try put(apps + "appmanifest_13.acf", "\"AppState\" { \"appid\" \"13\"", in: id)
        try put(apps + "appmanifest_14.acf", Self.app("14", "Evil", "..\\\\..\\\\x", flags: 4), in: id)
        try put("More Games/steamapps/appmanifest_15.acf", Self.app("15", "Big Orbit", "Big", flags: 1026, more: "\"BytesToDownload\" \"400\" \"BytesDownloaded\" \"100\""), in: id)
        try put("More Games/steamapps/appmanifest_16.acf", Self.app("16", "Calm Orbit", "Calm", flags: 518, more: "\"BytesToDownload\" \"400\" \"BytesDownloaded\" \"900\""), in: id)

        let library = try await store.launcherLibrary(recipe(), in: id)
        #expect(library.folders == [#"C:\Program Files\Moonbase"#, #"C:\More Games"#, #"E:\Old"#] && library.missingFolders == [.init(path: #"E:\Old"#, problem: "drive E: isn't one of this bottle's folders")])
        #expect(library.games == [
            LauncherGame(id: "15", name: "Big Orbit", folder: #"C:\More Games\steamapps\common\Big"#, isInstalled: false, download: .init(done: 100, total: 400, isPaused: false), size: nil),
            LauncherGame(id: "16", name: "Calm Orbit", folder: #"C:\More Games\steamapps\common\Calm"#, isInstalled: true, download: .init(done: 400, total: 400, isPaused: true), size: nil),
            LauncherGame(id: "12", name: "Tiny Orbit™", folder: #"C:\Program Files\Moonbase\steamapps\common\Tiny Orbit"#, isInstalled: true, download: nil, size: 1000,
                         lastPlayed: Date(timeIntervalSince1970: 1_700_000_000)),
        ])
        try await runner.stop(id)
    }

    @Test func aLibraryOnAnotherDrive() throws {
        let disk = test.directory.path("disk")
        try test.directory.file("disk/Games/steamapps/appmanifest_12.acf", Data(Self.app("12", "Orbit", "Orbit", flags: 4).utf8))
        try test.directory.file("c/S/steamapps/libraryfolders.vdf", Data(#""libraryfolders" { "0" { "path" "C:\\S" } "1" { "path" "d:\\Games" } }"#.utf8))
        // A link in a library could lead anywhere.
        try test.directory.file("secret/steamapps/appmanifest_13.acf", Data(Self.app("13", "Secret", "S", flags: 4).utf8))
        let library = LauncherRecipe.Library(format: .steam, folder: #"C:\S"#, folderSetting: nil, hidden: [])
        func read() throws -> LauncherLibrary { try LauncherLibraryReader(library: library, driveC: test.directory.path("c"), folders: [BottleFolder(letter: "D", path: disk.path)]).read() }
        #expect(try read().games.map(\.folder) == [#"d:\Games\steamapps\common\Orbit"#])
        try FileManager.default.removeItem(at: disk.appending(path: "Games"))
        try FileManager.default.createSymbolicLink(at: disk.appending(path: "Games"), withDestinationURL: test.directory.path("secret"))
        #expect(try read().games.isEmpty && read().missingFolders.map(\.path) == [#"d:\Games"#])
    }

    /// For a game's icon. Launchers don't say which program is the game.
    @Test func theProgramOfAGame() async throws {
        let id = try await installed(), folder = "Program Files/Moonbase/steamapps/common/Tiny Orbit"
        try put("Program Files/Moonbase/steamapps/appmanifest_12.acf", Self.app("12", "Tiny Orbit", "Tiny Orbit", flags: 4), in: id)
        func programs() async throws -> [String] {
            let status = await store.launcherStatus(of: try store.bottle(id), recipe: try recipe())
            return try status.likelyPrograms(of: try #require(status.library.games.first)).map(\.name)
        }
        // Not there yet, as with a disk that is gone: that isn't an answer.
        await #expect(throws: CoreError.self) { try await programs() }
        for helper in ["_CommonRedist/vcredist_x64.exe", "unins000.exe", "CrashReporter.exe", "setup.exe"] { try put(folder + "/" + helper, PEBuilder().build(), in: id) }
        #expect(try await programs() == [])
        try put(folder + "/OrbitSettings.exe", PEBuilder().build(), in: id)
        #expect(try await programs() == ["OrbitSettings.exe"])
        try put(folder + "/converter.exe", PEBuilder().build(), in: id)
        try put(folder + "/TinyOrbit.exe", PEBuilder().build(), in: id)
        try put(folder + "/Engine/Binaries/Win64/TinyOrbit-Win64-Shipping.exe", PEBuilder(imports: ["d3d11.dll"]).build(), in: id)
        try put(folder + "/a/b/c/d/e/TinyOrbitTooDeep.exe", PEBuilder().build(), in: id)
        #expect(try await programs() == ["TinyOrbit-Win64-Shipping.exe", "TinyOrbit.exe"])
        // A link could lead to any file of the person.
        let secret = try test.directory.file("secret/TinyOrbit.exe", PEBuilder().build()), root = store.paths(id).driveC.appending(path: folder)
        try FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "TinyOrbit.exe"), withDestinationURL: secret)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "bin"), withDestinationURL: secret.deletingLastPathComponent())
        #expect(try await programs() == [])
        try await runner.stop(id)
    }

    @Test func aNewSteamHasNoLibrary() async throws {
        let id = try await installed()
        #expect(try await store.launcherLibrary(recipe(), in: id).games.isEmpty)
        try await runner.stop(id)
    }

    @Test(arguments: ["\"a\"", "\"a\" {", "}", "\"a\" \"b", "{ }", "\"a\" }", String(repeating: "\"a\" {", count: 100_000)])
    func damagedKeyValues(text: String) { #expect(KeyValues(Data(text.utf8)) == nil) }

    // MARK: The EA app's library

    @Test func eaLibrary() throws {
        let new = #"<?xml version="1.0" encoding="utf-8"?><DiPManifest version="4.0"><contentIDs><contentID>1006</contentID><contentID>71</contentID></contentIDs><gameTitles><gameTitle locale="de_DE">Kleiner</gameTitle><gameTitle locale="en_US">Tiny &amp; Orbit</gameTitle></gameTitles></DiPManifest>"#
        let old = #"<game><contentIDs><contentID>2</contentID></contentIDs><metadata><localeInfo locale="en_US"><title>Old Orbit</title><eula>x</eula></localeInfo></metadata></game>"#
        let bomb = #"<!DOCTYPE x [<!ENTITY a "aaaaaaaaaa">]><game><contentIDs><contentID>3</contentID></contentIDs><title>&a;</title></game>"#
        for (path, text) in [("c/Program Files/EA Games/Tiny/__Installer/installerdata.xml", new), ("d/EA/Old/__Installer/installerdata.xml", old),
                             ("d/EA/Bomb/__Installer/installerdata.xml", bomb), ("d/EA/Empty/__Installer/installerdata.xml", "<game/>"), ("d/EA/readme.txt", ""),
                             ("c/users/me/AppData/Local/EA/user_12.ini", "user.other=1\nuser.downloadinplacedir=D:\\EA\\\n"), ("c/users/Public/x", "")] {
            try test.directory.file(path, Data(text.utf8))
        }
        let library = LauncherRecipe.Library(format: .ea, folder: #"C:\Program Files\EA Games"#,
                                             folderSetting: .init(file: "AppData/Local/EA/user_*.ini", key: "user.downloadinplacedir"), hidden: [])
        let found = try LauncherLibraryReader(library: library, driveC: test.directory.path("c"), folders: [BottleFolder(letter: "D", path: test.directory.path("d").path)]).read()
        #expect(found.games.map(\.id) == ["2", "1006,71"] && found.games.map(\.name) == ["Old Orbit", "Tiny & Orbit"])
        #expect(found.games.map(\.folder) == [#"D:\EA\Old"#, #"C:\Program Files\EA Games\Tiny"#])
        // The disk isn't connected.
        let without = try LauncherLibraryReader(library: library, driveC: test.directory.path("c"), folders: [BottleFolder(letter: "D", path: "/Volumes/BrokeMyArm no such disk/Games")]).read()
        #expect(without.games.map(\.id) == ["1006,71"] && without.missingFolders == [.init(path: #"D:\EA"#, problem: "the disk \"BrokeMyArm no such disk\" isn't connected")])
    }

    /// The EA app keeps a game that is in another folder than the one for new games.
    @Test func eaGamesElsewhere() throws {
        func game(_ id: String) -> Data { Data("<game><contentIDs><contentID>\(id)</contentID></contentIDs><metadata><localeInfo locale=\"en_US\"><title>Orbit \(id)</title></localeInfo></metadata></game>".utf8) }
        for (path, id) in [("c/Program Files/EA Games/One", "1"), ("d/Old/Two", "2"), ("d/Three", "3")] { try test.directory.file(path + "/__Installer/installerdata.xml", game(id)) }
        try test.directory.file("c/Program Files/Tool/tool.exe", Data())
        let places = [#"C:\\Program Files\\EA Games\\One\\"#, #"D:\\Old\\Two\\"#, #"d:\\Three"#, #"C:\\Program Files\\Tool"#, #"D:\\Gone"#, #"E:\\Disk\\Four"#]
        let entries = places.enumerated().map { #"[Software\\Wow6432Node\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\{\#($0)}]\#n"InstallLocation"="\#($1)"\#n"# }
        try test.directory.file("system.reg", Data(("WINE REGISTRY Version 2\n\n" + entries.joined(separator: "\n")).utf8))
        let library = try #require(RecipeStore(directory: URL(filePath: #filePath).appending(path: "../../../../recipes").standardized).launcher("ea-app")).library
        let found = try LauncherLibraryReader(library: library, driveC: test.directory.path("c"), folders: [BottleFolder(letter: "D", path: test.directory.path("d").path)]).read()
        #expect(found.games.map(\.id) == ["1", "2", "3"] && found.games.map(\.folder) == [#"C:\Program Files\EA Games\One"#, #"D:\Old\Two"#, #"d:\Three"#])
        #expect(found.folders == [#"C:\Program Files\EA Games"#, #"D:\Old"#, #"d:\"#, #"E:\Disk"#] && found.missingFolders == [.init(path: #"E:\Disk"#, problem: "drive E: isn't one of this bottle's folders")])
    }
}
