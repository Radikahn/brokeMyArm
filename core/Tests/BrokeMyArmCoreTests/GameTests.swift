import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport

struct GameScanTests {
    let directory = TemporaryDirectory()

    private func add(_ path: String, _ builder: PEBuilder = PEBuilder(), size: Int = 0) throws {
        try directory.file(path, builder.build() + Data(count: size))
    }

    @Test func findsTheGame() async throws {
        // The programs of a real game from 2012, with other names.
        try add("Speed/Racer13.exe", PEBuilder(imports: ["d3d11.dll"], icon: Data([1, 2, 3, 4]), productName: "Racer™ Most Wanted"), size: 4_000_000)
        try add("Speed/EA.Game.RegFix.exe")
        try add("Speed/Redist/vcredist_x86.exe", PEBuilder(imports: ["d3d9.dll"]), size: 9_000_000)
        try add("Speed/D3D11Installer/D3D11Install.exe")
        try add("Speed/Core/ActivationUI.exe")
        try add("Speed/unins000.exe")
        try directory.file("Speed/broken.exe", Data("not a program".utf8))
        let scan = try await GameScan.scan(directory.path("Speed"))
        #expect(scan.best.relativePath == "Racer13.exe")
        #expect(scan.candidates.dropFirst().allSatisfy { $0.role == .support })
        #expect(scan.candidates.count == 6)
        #expect(scan.suggestedName == "Racer Most Wanted")
        #expect(scan.fileCount == 7 && scan.size > 13_000_000)
        #expect(!scan.isInstaller && scan.onlyFile == nil)
    }

    @Test func prefersTheRealGameToItsStarter() async throws {
        try add("The Winter Game/WinterGame.exe", PEBuilder(is64: true))
        try add("The Winter Game/Winter/Binaries/Win64/Winter-Win64-Shipping.exe", PEBuilder(is64: true, imports: ["d3d11.dll"]), size: 6_000_000)
        try add("The Winter Game/Engine/Extras/Redist/en-us/UE4PrereqSetup_x64.exe", PEBuilder(is64: true), size: 6_000_000)
        try add("The Winter Game/Launcher.exe", PEBuilder(imports: ["d3d9.dll"]))
        let scan = try await GameScan.scan(directory.path("The Winter Game"))
        #expect(scan.best.program.name == "Winter-Win64-Shipping.exe")
        #expect(scan.candidates.map(\.role) == [.game, .game, .tool, .support])
        #expect(scan.suggestedName == "The Winter Game")
    }

    @Test(arguments: [
        ("sh2pc.exe", GameScan.Role.game), ("setup.exe", .installer), ("Setup_Game_1.2.exe", .installer), ("bin/GameInstaller.exe", .installer), ("autorun.exe", .installer),
        ("UnityCrashHandler64.exe", .support), ("CrashReportClient.exe", .support), ("_CommonRedist/DirectX/Jun2010/DXSETUP.exe", .support), ("Uninstall.exe", .support),
        ("GameConfig.exe", .tool), ("DedicatedServer.exe", .tool), ("Peace.exe", .game),
    ])
    func roles(path: String, role: GameScan.Role) { #expect(ProgramNames.role(relativePath: path) == role) }

    @Test func resemblance() {
        #expect(ProgramNames.resemble("witcher3", "The Witcher 3"))
        #expect(ProgramNames.resemble("sh2pc", "Silent Hill 2"))
        #expect(ProgramNames.resemble("Night Signal", "NightSignal"))
        #expect(!ProgramNames.resemble("server", "Silent Hill 2"))
        #expect(!ProgramNames.resemble("game", ""))
    }

    @Test func aProgramStandsForItsFolder() async throws {
        try add("Games/Orbit/Binaries/Win64/orbit.exe")
        try add("Games/Orbit/other.exe", PEBuilder(imports: ["d3d11.dll"]), size: 5_000_000)
        let scan = try await GameScan.scan(directory.path("Games/Orbit/Binaries/Win64/orbit.exe"), personalHome: directory.path("Games/nobody"))
        #expect(scan.folder.lastPathComponent == "Orbit")
        // The one that was chosen comes first, even if another looks more likely.
        #expect(scan.best.relativePath == "Binaries/Win64/orbit.exe" && scan.suggestedName == "Orbit")
    }

    @Test func personalFoldersAreNotGames() async throws {
        try add("me/Downloads/tiny.exe", PEBuilder(productName: "Tiny Game"))
        try directory.file("me/Downloads/diary.txt")
        let home = directory.path("me")
        for folder in ["me", "me/Downloads"] {
            await #expect(throws: CoreError.folderTooBroad(path: directory.path(folder).path)) { try await GameScan.scan(directory.path(folder), personalHome: home) }
        }
        let scan = try await GameScan.scan(directory.path("me/Downloads/tiny.exe"), personalHome: home)
        #expect(scan.onlyFile?.lastPathComponent == "tiny.exe" && scan.fileCount == 1 && scan.suggestedName == "Tiny Game")
        for path in ["/", "/Applications", "/Volumes/Disk", "/Users"] { #expect(PersonalFolders(home: home).isTooBroad(URL(filePath: path))) }
        #expect(!PersonalFolders(home: home).isTooBroad(URL(filePath: "/Volumes/Disk/Game")))
    }

    @Test func nothingToFind() async throws {
        try directory.file("Empty/readme.txt")
        await #expect(throws: CoreError.noPrograms(folder: directory.path("Empty").path)) { try await GameScan.scan(directory.path("Empty")) }
        await #expect(throws: CoreError.self) { try await GameScan.scan(directory.path("missing")) }
        try add("Setup/setup.exe")
        #expect(try await GameScan.scan(directory.path("Setup")).isInstaller)
    }

    @Test(arguments: [("Need for Speed™: Most Wanted", "Need for Speed Most Wanted"), ("Élan/Vital?", "ElanVital"), ("COM1", "Game"), ("...", "Game"), ("ゲーム", "gemu"), ("A  B. ", "A B")])
    func folderNames(name: String, folder: String) { #expect(ProgramNames.folderName(for: name) == folder) }
}

struct ProgramResourcesTests {
    @Test func iconAndNames() throws {
        let picture = Data((0..<100).map { UInt8($0) })
        let data = PEBuilder(imports: ["d3d9.dll"], icon: picture, productName: "Tiny Game").build()
        let resources = ProgramResources(source: DataSource(bytes: [UInt8](data)), header: try PEFile(data: data))
        #expect(resources.productName == "Tiny Game")
        let icon = [UInt8](try #require(resources.icon))
        // One image, 256 by 256, which starts after the list of images.
        #expect(Array(icon[0..<8]) == [0, 0, 1, 0, 1, 0, 0, 0])
        #expect(Array(icon[14..<22]) == [100, 0, 0, 0, 22, 0, 0, 0])
        #expect(Data(icon[22...]) == picture)
    }

    @Test func damagedResourcesCountAsMissing() throws {
        let data = [UInt8](PEBuilder(icon: Data(count: 50), productName: "Tiny Game").build())
        #expect(ProgramResources(source: DataSource(bytes: [UInt8](PEBuilder().build())), header: try PEFile(data: PEBuilder().build())).icon == nil)
        let header = try PEFile(data: Data(data))
        // Cut off or overwritten anywhere, it may find less but must not crash.
        for length in stride(from: PEBuilder.sectionOffset, to: data.count, by: 7) {
            _ = ProgramResources(source: DataSource(bytes: Array(data[..<length])), header: header)
        }
        for position in stride(from: PEBuilder.sectionOffset, to: data.count, by: 1) {
            var damaged = data
            damaged[position] = 0xff
            _ = ProgramResources(source: DataSource(bytes: damaged), header: header)
        }
    }
}

struct GameStoreTests {
    let test: TestWorkspace
    var store: BottleStore { test.bottles }

    init() throws { test = try TestWorkspace() }

    private func newGame(_ name: String = "Tiny Orbit") async throws -> NewGame {
        try test.directory.file("installed/\(name)/bin/orbit.exe", PEBuilder(imports: ["d3d11.dll"]).build())
        try test.directory.file("installed/\(name)/data/level.dat", Data(count: 3000))
        return NewGame(try await GameScan.scan(test.directory.path("installed/\(name)")))
    }

    @Test func addsAGameInItsOwnBottle() async throws {
        let ref = try await store.addGame(newGame())
        let bottle = try store.bottle(ref.bottle), game = try store.game(ref.game, in: ref.bottle)
        #expect(bottle.name == "Tiny Orbit" && bottle.settings.sandbox && bottle.settings.engine == "engine-1")
        #expect(game.program == #"C:\Games\Tiny Orbit\bin\orbit.exe"# && game.folder == #"C:\Games\Tiny Orbit"# && game.desktop == .standard)
        #expect(FileManager.default.fileExists(atPath: bottle.paths.macURL(windowsPath: game.program)!.path))
        #expect(FileManager.default.fileExists(atPath: test.directory.path("installed/Tiny Orbit/data/level.dat").path))
        // The same name again gets another bottle.
        let second = try await store.addGame(newGame())
        #expect(try store.bottle(second.bottle).name == "Tiny Orbit 2")
    }

    @Test func addsAGameToABottleThatHasOne() async throws {
        let first = try await store.addGame(newGame())
        var new = try await newGame()
        new.bottle = first.bottle
        let second = try await store.addGame(new)
        #expect(second.bottle == first.bottle)
        #expect(try store.bottle(first.bottle).settings.games.map(\.program) == [#"C:\Games\Tiny Orbit\bin\orbit.exe"#, #"C:\Games\Tiny Orbit 2\bin\orbit.exe"#])
        try await store.forgetGame(first.game, in: first.bottle)
        #expect(try store.bottle(first.bottle).settings.games.map(\.id) == [second.game])
        #expect(throws: CoreError.gameNotFound(bottle: "Tiny Orbit")) { try store.game(first.game, in: first.bottle) }
    }

    @Test func aBottleCantRedirectTheCopy() async throws {
        let first = try await store.addGame(newGame())
        let games = try store.bottle(first.bottle).paths.driveC.appending(path: "Games")
        try FileManager.default.removeItem(at: games)
        try FileManager.default.createDirectory(at: test.directory.path("mine"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: games, withDestinationURL: test.directory.path("mine"))
        var new = try await newGame()
        new.bottle = first.bottle
        let redirected = new
        await #expect(throws: CoreError.self) { try await store.addGame(redirected) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: test.directory.path("mine").path).isEmpty)
    }

    @Test func aSingleProgram() async throws {
        let file = try test.directory.file("me/Downloads/tiny.exe", PEBuilder().build())
        try test.directory.file("me/Downloads/diary.txt")
        let ref = try await store.addGame(NewGame(try await GameScan.scan(file, personalHome: test.directory.path("me"))))
        let entry = try store.bottle(ref.bottle)
        #expect(try store.game(ref.game, in: ref.bottle).program == #"C:\Games\tiny\tiny.exe"#)
        #expect(try FileManager.default.contentsOfDirectory(atPath: entry.paths.driveC.path + "/Games/tiny") == ["tiny.exe"])
    }

    @Test func readOnlyFilesBecomeWritable() async throws {
        let new = try await newGame()
        let folder = new.source.appending(path: "data"), file = folder.appending(path: "level.dat")
        chmod(file.path, 0o444)
        lchflags(file.path, UInt32(UF_IMMUTABLE))
        chmod(folder.path, 0o555)
        defer {
            chmod(folder.path, 0o755)
            lchflags(file.path, 0)
        }
        let ref = try await store.addGame(new)
        let copy = try store.bottle(ref.bottle).paths.driveC.appending(path: "Games/Tiny Orbit/data/level.dat")
        #expect(access(copy.path, W_OK) == 0 && access(copy.deletingLastPathComponent().path, W_OK) == 0)
        try await store.delete(ref.bottle)
        // The original stays as it was.
        #expect(access(file.path, W_OK) != 0)
    }

    @Test func cancellingLeavesNothing() async throws {
        let new = try await newGame(), store = store
        test.wine.state.withLock { $0.setupHangs = true }
        let work = Task { try await store.addGame(new) }
        while test.wine.state.withLock({ $0.specs.isEmpty }) { try await Task.sleep(for: .milliseconds(5)) }
        work.cancel()
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.path).isEmpty)
    }

    @Test func aMissingProgramIsNoticedBeforeTheSlowPart() async throws {
        let new = try await newGame()
        try FileManager.default.removeItem(at: new.source)
        await #expect(throws: CoreError.self) { try await store.addGame(new) }
        #expect(test.wine.state.withLock { $0.specs.isEmpty })
    }

    @Test func space() {
        #expect(CopyEstimate(isClone: true, size: 90_000_000_000, available: 2_000_000_000).fits)
        #expect(!CopyEstimate(isClone: false, size: 90_000_000_000, available: 91_000_000_000).fits)
        #expect(CopyEstimate(from: test.directory.url, size: 5, to: test.directory.path("not/there/yet")).available > 0)
    }

    @Test func realCopyReportsProgress() throws {
        try test.directory.file("a/one.dat", Data(count: 2_000_000))
        try test.directory.file("a/b/two.dat", Data(count: 1_000_000))
        try FileManager.default.createSymbolicLink(atPath: test.directory.path("a/link").path, withDestinationPath: "/etc")
        var steps: [CopyProgress] = []
        try FileCopy.copy(test.directory.path("a").path, to: test.directory.path("copy").path, total: 3_000_000, clones: false) { steps.append($0) }
        #expect(steps.allSatisfy { $0.copied <= 3_000_000 } && steps.map(\.copied) == steps.map(\.copied).sorted() && !steps.isEmpty)
        #expect(try Data(contentsOf: test.directory.path("copy/b/two.dat")).count == 1_000_000)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: test.directory.path("copy/link").path) == "/etc")
        #expect(throws: CoreError.self) { try FileCopy.copy(test.directory.path("a").path, to: test.directory.path("copy").path, total: 1, clones: false) { _ in } }
    }

    // MARK: Settings

    @Test func settingsKeepGames() async throws {
        let ref = try await store.addGame(newGame())
        try await store.updateGame(ref.game, in: ref.bottle) {
            $0.desktop = nil
            $0.arguments = ["-w", "a b"]
            $0.graphicsMethod = .method(.wine)
        }
        let game = try store.game(ref.game, in: ref.bottle)
        #expect(game.desktop == nil && game.arguments == ["-w", "a b"] && game.graphicsMethod == .method(.wine))
        // One that isn't called like its bottle keeps its name in a copy.
        _ = try await store.rename(ref.bottle, to: "Something else")
        let copy = try await store.duplicate(ref.bottle, as: "Copy")
        #expect(copy.settings.games == [game])
        await #expect(throws: CoreError.self) { try await store.updateGame(ref.game, in: ref.bottle) { $0.name = " " } }
        await #expect(throws: CoreError.self) { try await store.updateGame(ref.game, in: ref.bottle) { $0.program = #"Z:\etc\x.exe"# } }
        await #expect(throws: CoreError.self) { try await store.updateGame(ref.game, in: ref.bottle) { $0.desktop = DesktopSize(width: 1, height: 1) } }
        #expect(try store.game(ref.game, in: ref.bottle) == game)
    }

    /// Else the library shows two games under one name.
    @Test func theGameInACopyIsCalledLikeTheCopy() async throws {
        let ref = try await store.addGame(newGame())
        let copy = try await store.duplicate(ref.bottle, as: "Tiny Orbit (modded)")
        #expect(copy.settings.games.map(\.name) == ["Tiny Orbit (modded)"])
        #expect(try store.game(ref.game, in: ref.bottle).name == "Tiny Orbit")
    }

    @Test func handWrittenGame() throws {
        let id = UUID()
        func read(_ game: String) throws -> BottleSettings {
            try BottleSettings.read(Data(#"{"version": 1, "name": "A", "games": [{"id": "\#(id)", "name": "G", \#(game)}]}"#.utf8), path: "x")
        }
        let game = try #require(try read(#""program": "C:\\Games\\g.exe", "desktop": "1024x768""#).games.first)
        #expect(game.id == id && game.desktop == DesktopSize(width: 1024, height: 768) && game.graphicsMethod == .automatic && game.programName == "g.exe")
        for wrong in [#""program": "/etc/g.exe""#, #""program": "C:\\g.exe", "desktop": "big""#, #""program": "C:\\g.exe", "desktop": "1x1""#] {
            #expect(throws: CoreError.self) { try read(wrong) }
        }
    }

    @Test func frameRateIsStored() throws {
        // A file from before the setting has it off.
        let old = Data(#"{"version": 1, "name": "A", "games": [{"id": "\#(UUID())", "name": "G", "program": "C:\\g.exe"}]}"#.utf8)
        var settings = try BottleSettings.read(old, path: "x")
        #expect(settings.games.first?.showsFrameRate == false)
        settings.games[0].showsFrameRate = true
        #expect(try BottleSettings.read(settings.encoded(), path: "x").games.first?.showsFrameRate == true)
    }

    @Test func frameRateLimitIsStored() throws {
        var settings = BottleSettings(name: "A", games: [Game(name: "G", program: #"C:\g.exe"#)])
        // Without a limit, nothing is written, so an older BrokeMyArm reads the same file.
        #expect(!String(decoding: try settings.encoded(), as: UTF8.self).contains("frameRateLimit"))
        settings.games[0].frameRateLimit = 120
        #expect(try BottleSettings.read(settings.encoded(), path: "x").games.first?.frameRateLimit == 120)
        settings.games[0].frameRateLimit = 45
        #expect(throws: CoreError.self) { try BottleSettings.read(settings.encoded(), path: "x") }
    }

    @Test func fullScreenIsStored() throws {
        var settings = BottleSettings(name: "A", games: [Game(name: "G", program: #"C:\g.exe"#)])
        #expect(try BottleSettings.read(settings.encoded(), path: "x").games.first?.startsInFullScreen == false)
        settings.games[0].startsInFullScreen = true
        let data = try settings.encoded()
        #expect(String(decoding: data, as: UTF8.self).contains(#""fullScreen" : true"#))
        #expect(try BottleSettings.read(data, path: "x").games.first?.startsInFullScreen == true)
    }

    @Test func argumentText() {
        #expect(ArgumentText.split(#" -w  "a b" --name="C D" "" "#) == ["-w", "a b", "--name=C D", ""])
        #expect(ArgumentText.split(ArgumentText.join(["-w", "a b", ""])) == ["-w", "a b", ""])
        #expect(ArgumentText.split("  ").isEmpty)
    }

    @Test func pathsThatLeaveTheDrive() throws {
        let paths = BottlePaths(directory: URL(filePath: "/b"))
        #expect(paths.macURL(windowsPath: #"C:\Games\a.exe"#)?.path == "/b/data/prefix/drive_c/Games/a.exe")
        #expect(paths.macURL(windowsPath: #"C:\..\..\x"#) == nil && paths.macURL(windowsPath: #"Z:\etc"#) == nil)
        #expect(paths.windowsPath(URL(filePath: "/b/data/prefix/drive_c/Games/a b.exe")) == #"C:\Games\a b.exe"#)
        #expect(paths.windowsPath(URL(filePath: "/Users/me/x.exe")) == #"Z:\Users\me\x.exe"#)
    }
}
