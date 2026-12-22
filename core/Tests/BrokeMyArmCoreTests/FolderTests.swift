import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport

struct FolderTests {
    let test: TestWorkspace
    var store: BottleStore { test.bottles }
    var runner: ProgramRunner { test.runner }
    var home: URL { test.directory.path("me") }

    init() throws { test = try TestWorkspace() }

    private func folder(_ name: String = "disk/Games") throws -> URL {
        let url = test.directory.path(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func link(_ name: String, in bottle: Bottle) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: bottle.paths.prefix.path + "/dosdevices/" + name)
    }

    // MARK: Settings

    @Test func addMoveRemove() async throws {
        let bottle = try await store.create(name: "A")
        let first = try await store.addFolder(folder(), to: bottle.id)
        #expect(first == BottleFolder(letter: "D", path: test.directory.path("disk/Games").path))
        #expect(try await store.addFolder(folder(), to: bottle.id) == first)
        #expect(try await store.addFolder(folder("other"), to: bottle.id, letter: "s").letter == "S")
        #expect(try await store.addFolder(folder("third"), to: bottle.id).letter == "E")
        #expect(try store.bottle(bottle.id).settings.folders.map(\.letter) == ["D", "S", "E"])
        await #expect(throws: CoreError.self) { try await store.addFolder(folder("fourth"), to: bottle.id, letter: "D") }
        for letter in ["C", "Z", "A", "DD", "1", ""] {
            await #expect(throws: CoreError.self) { try await store.addFolder(folder("fourth"), to: bottle.id, letter: letter) }
        }

        #expect(try await store.changeFolder("d:", of: bottle.id, to: folder("moved")).path == test.directory.path("moved").path)
        try await store.removeFolder("S", from: bottle.id)
        #expect(try store.bottle(bottle.id).settings.folders.map(\.letter) == ["D", "E"])
        await #expect(throws: CoreError.driveNotFound(letter: "S")) { try await store.removeFolder("S", from: bottle.id) }
        #expect(FileManager.default.fileExists(atPath: test.directory.path("other").path))
    }

    @Test func aGameKeepsItsFolder() async throws {
        let bottle = try await store.create(name: "A")
        try await store.addFolder(folder(), to: bottle.id)
        _ = try await store.updateSettings(bottle.id) { $0.games = [Game(name: "X", program: #"d:\X\x.exe"#)] }
        await #expect(throws: CoreError.folderInUse(letter: "D", games: ["X"])) { try await store.removeFolder("D", from: bottle.id) }
        _ = try await store.changeFolder("D", of: bottle.id, to: folder("moved"))
    }

    @Test func settingsFile() throws {
        func read(_ folders: String) throws -> [BottleFolder] {
            try BottleSettings.read(Data(#"{"version": 1, "name": "A", "folders": \#(folders)}"#.utf8), path: "x").folders
        }
        #expect(try read(#"[{"letter": "D", "path": "/Volumes/X/Games"}]"#) == [BottleFolder(letter: "D", path: "/Volumes/X/Games")])
        #expect(try BottleSettings.read(Data(#"{"version": 1, "name": "A"}"#.utf8), path: "x").folders.isEmpty)
        for wrong in [#"[{"letter": "C", "path": "/x"}]"#, #"[{"letter": "d", "path": "/x"}]"#, #"[{"letter": "D", "path": "x"}]"#, #"[{"letter": "D", "path": "/"}]"#,
                      #"[{"letter": "D", "path": "/x/../y"}]"#, #"[{"letter": "D", "path": "/x/"}]"#, #"[{"letter": "D", "path": "/x\n"}]"#, #"[{"letter": "D"}]"#,
                      #"[{"letter": "D", "path": "/x"}, {"letter": "D", "path": "/y"}]"#] {
            #expect(throws: CoreError.self, "\(wrong)") { try read(wrong) }
        }
    }

    @Test func theBottleHasToBeStopped() async throws {
        let bottle = try await store.create(name: "A")
        _ = try await runner.launch(LaunchRequest(program: test.program()), in: bottle.id)
        await #expect(throws: CoreError.bottleRunning(name: "A", action: "change the folders of")) { try await store.addFolder(folder(), to: bottle.id) }
    }

    // MARK: Which folders

    @Test func foldersThatCantBeADrive() throws {
        let rules = FolderRules(home: home, bottles: test.directory.path("bottles"), engines: [test.directory.path("cache/engines")])
        for name in ["me/Documents/Games", "me/Library/Caches/brokemyarm/x", "me/.config/x", "me/Library/Messages", "me/Games", "bottles/A/data", "cache/engines/e", "shared", "me/X.app/Contents"] {
            _ = try folder(name)
        }
        func check(_ url: URL) throws { try rules.check(FolderRules.realFolder(url)) }
        for name in ["me/Documents/Games", "me/Library/Caches/brokemyarm/x", "me/Games", "shared"] { try check(test.directory.path(name)) }
        for name in ["me", ".", "me/Documents", "me/Library", "me/Library/Messages", "me/Library/Caches", "me/.config", "me/.config/x", "me/X.app/Contents",
                     "bottles", "bottles/A", "bottles/A/data", "cache", "cache/engines", "cache/engines/e", "nothing"] {
            #expect(throws: CoreError.self, "\(name)") { try check(test.directory.path(name)) }
        }
        for path in ["/", "/Users", "/Volumes", "/Volumes/Macintosh HD", "/Applications", "/Applications/Utilities", "/System/Volumes/Data", "/Library", "/Library/Fonts", "/usr/local", "/private", "/tmp", "/etc", "/private/var/folders", "/opt"]
        where FileManager.default.fileExists(atPath: path) {
            #expect(throws: CoreError.self, "\(path)") { try check(URL(filePath: path)) }
        }
        // Other ways to write the same folder.
        try FileManager.default.createSymbolicLink(at: test.directory.path("shortcut"), withDestinationURL: home.appending(path: "Documents"))
        for path in [test.directory.path("shortcut").path, "/System/Volumes/Data" + home.path + "/Documents", home.path + "/documents"] {
            #expect(throws: CoreError.self, "\(path)") { try check(URL(filePath: path)) }
        }
    }

    @Test func linksAreResolved() async throws {
        let bottle = try await store.create(name: "A")
        try FileManager.default.createSymbolicLink(at: test.directory.path("shortcut"), withDestinationURL: folder())
        #expect(try await store.addFolder(test.directory.path("shortcut"), to: bottle.id).path == test.directory.path("disk/Games").path)
    }

    @Test func oneFolderInAnother() async throws {
        let bottle = try await store.create(name: "A")
        try await store.addFolder(folder("disk/Games"), to: bottle.id)
        for name in ["disk", "disk/Games/Sub"] {
            await #expect(throws: CoreError.self) { try await store.addFolder(folder(name), to: bottle.id) }
        }
        _ = try await store.addFolder(folder("disk/Games 2"), to: bottle.id)
        // The one that is replaced doesn't count.
        _ = try await store.changeFolder("D", of: bottle.id, to: folder("disk/Games/Sub"))
    }

    @Test func notes() async throws {
        let bottle = try await store.create(name: "A")
        #expect(try store.folderNotes(folder()) == [])
        try test.directory.file("disk/Games/x.txt")
        try await store.addFolder(folder(), to: bottle.id)
        #expect(try store.folderNotes(folder(), for: bottle.id) == [.holdsFiles])
        #expect(try store.folderNotes(folder()) == [.holdsFiles, .shared(bottles: ["A"])])
        chmod(test.directory.path("disk/Games").path, 0o500)
        defer { chmod(test.directory.path("disk/Games").path, 0o700) }
        #expect(try store.folderNotes(folder(), for: bottle.id) == [.holdsFiles, .readOnly(isWindowsDisk: false)])
    }

    @Test func sharingBetweenBottles() async throws {
        let boxed = try await store.create(name: "Boxed"), open = try await store.create(name: "Open", isSandboxed: false)
        try await store.addFolder(folder(), to: boxed.id)
        // A sandboxed program could leave something there that then runs without the sandbox.
        for name in ["disk/Games", "disk", "disk/Games/Sub"] {
            await #expect(throws: CoreError.folderSharedAcrossSandbox(path: test.directory.path(name).path, bottle: "Boxed", isSandboxed: true)) {
                try await store.addFolder(folder(name), to: open.id)
            }
        }
        let copy = try await store.duplicate(boxed.id, as: "Copy")
        #expect(copy.settings.folders == (try store.bottle(boxed.id).settings.folders))
        await #expect(throws: CoreError.self) { try await store.setSandboxed(copy.id, false) }
        try await store.removeFolder("D", from: boxed.id)
        _ = try await store.setSandboxed(copy.id, false)
        // The first sandboxed run would turn the sandbox on for good.
        try await store.addFolder(folder(), to: open.id)
        await #expect(throws: CoreError.self) { try await runner.launch(LaunchRequest(program: test.program(), isSandboxed: true), in: open.id) }
        #expect(try !store.bottle(open.id).settings.sandbox)
    }

    @Test func deletingABottleKeepsTheFolder() async throws {
        let bottle = try await store.create(name: "A")
        try test.directory.file("disk/Games/save.dat", Data("mine".utf8))
        try await store.addFolder(folder(), to: bottle.id)
        try await runner.launch(LaunchRequest(program: test.program()), in: bottle.id).terminate()
        _ = try await runner.stop(bottle.id)
        #expect(link("d:", in: bottle) != nil)
        try await store.delete(bottle.id)
        #expect(try String(contentsOf: test.directory.path("disk/Games/save.dat"), encoding: .utf8) == "mine")
    }

    // MARK: Paths

    @Test func paths() async throws {
        var bottle = try await store.create(name: "A")
        try await store.addFolder(folder(), to: bottle.id)
        bottle = try store.bottle(bottle.id)
        let root = test.directory.path("disk/Games").path
        for (windows, mac) in [(#"D:\X\x.exe"#, root + "/X/x.exe"), ("d:/X", root + "/X"), (#"D:\"#, root), ("D:", root), (#"C:\X"#, bottle.paths.driveC.path + "/X")] {
            #expect(bottle.macURL(windowsPath: windows)?.path == mac, "\(windows)")
        }
        for wrong in [#"E:\X"#, #"Z:\X"#, #"D:\..\X"#, "X", #"\\server\X"#] { #expect(bottle.macURL(windowsPath: wrong) == nil, "\(wrong)") }
        for (mac, windows) in [(root + "/X/x.exe", #"D:\X\x.exe"#), (root, #"D:\"#), (root + " 2/x", "Z:" + (root + " 2/x").replacing("/", with: "\\")), (bottle.paths.driveC.path + "/X", #"C:\X"#)] {
            #expect(bottle.windowsPath(URL(filePath: mac)) == windows)
        }
    }

    // MARK: Starting

    @Test func launchInAFolder() async throws {
        let bottle = try await store.create(name: "A", isSandboxed: false)
        let program = try test.program("disk/Games/X/x.exe")
        try await store.addFolder(folder(), to: bottle.id)
        for given in [#"D:\X\x.exe"#, "d:/X/x.exe", program] {
            let plan = try runner.plan(LaunchRequest(program: given), in: bottle.id)
            #expect(plan.program.url.path == program)
            #expect(plan.process.arguments == [#"D:\X\x.exe"#])
            #expect(plan.process.workingDirectory.path == test.directory.path("disk/Games/X").path)
        }
        #expect(try runner.plan(LaunchRequest(program: program, desktop: .standard), in: bottle.id).process.arguments.last == #"D:\X\x.exe"#)
        #expect(throws: CoreError.driveNotFound(letter: "E")) { try runner.plan(LaunchRequest(program: #"E:\X\x.exe"#), in: bottle.id) }

        let game = Game(name: "X", program: #"D:\X\x.exe"#)
        _ = try await store.updateSettings(bottle.id) { $0.games = [game] }
        _ = try await runner.launch(game: game.id, in: bottle.id)
        #expect(runner.isRunning(game, in: bottle.id, activity: store.activity(bottle.id)))

        // What macOS says about it, when a launcher started it.
        func processes(_ path: String) -> [BottleProcess] {
            test.wine.state.withLock { $0.processes[bottle.paths.prefix.path] = [BottleProcess(pid: 1, started: .now, program: "Z:" + path.replacing("/", with: "\\"))] }
            return store.processes(in: bottle.id)
        }
        _ = try await store.updateSettings(bottle.id) { $0.games.append(Game(name: "Y", program: #"D:\Y\y.exe"#)) }
        let other = try test.program("disk/Games/Y/y.exe"), outside = try test.program()
        let running = processes(other)
        #expect(running.map(\.program) == [#"D:\Y\y.exe"#])
        #expect(store.processes(in: [bottle.id])[bottle.id] == running)
        #expect(runner.isRunning(Game(name: "Y", program: #"D:\Y\y.exe"#), in: bottle.id, activity: store.activity(bottle.id), processes: running))
        #expect(!runner.isRunning(game, in: bottle.id, activity: store.activity(bottle.id), processes: running))
        #expect(processes(outside).map(\.program) == ["Z:" + outside.replacing("/", with: "\\")])
    }

    @Test func sandboxOpensTheFolders() async throws {
        let bottle = try await store.create(name: "A")
        let program = try test.program("disk/Games/X/x.exe"), root = test.directory.path("disk/Games").path
        try await store.addFolder(folder(), to: bottle.id)
        let start = ["--engine", test.directory.path("engines/engine-1").path, "--run-dir", bottle.paths.data.path]
        #expect(try runner.plan(LaunchRequest(program: program), in: bottle.id).process.arguments == start + ["--write", root, "--", #"D:\X\x.exe"#])
        let other = try test.program()
        #expect(try runner.plan(LaunchRequest(program: other), in: bottle.id).process.arguments
            == start + ["--write", root, "--read", test.directory.path("games").path, "--", other])
        chmod(root, 0o500)
        defer { chmod(root, 0o700) }
        #expect(try runner.plan(LaunchRequest(program: program), in: bottle.id).process.arguments == start + ["--read", root, "--", #"D:\X\x.exe"#])
    }

    @Test func sandboxChecksTheSettingsAgain() async throws {
        let bottle = try await store.create(name: "A")
        // As if someone had edited the file.
        try store.save(bottle.id) { $0.folders = [BottleFolder(letter: "D", path: test.directory.url.path)] }
        #expect(throws: CoreError.self) { try runner.plan(LaunchRequest(program: test.program()), in: bottle.id) }
    }

    @Test func aFolderThatIsGone() async throws {
        let bottle = try await store.create(name: "A")
        _ = try test.program("disk/Games/X/x.exe")
        try await store.addFolder(folder(), to: bottle.id)
        try FileManager.default.moveItem(at: test.directory.path("disk"), to: test.directory.path("unplugged"))
        let folder = try store.bottle(bottle.id).settings.folders[0]
        #expect(folder.state == .missing)
        #expect(folder.freeSpace == nil)
        #expect(BottleFolder(letter: "D", path: "/Volumes/no such disk/Games").state == .diskNotConnected(name: "no such disk"))
        #expect(throws: CoreError.folderUnavailable(letter: "D", path: folder.path, reason: folder.state.problem!)) {
            try runner.plan(LaunchRequest(program: #"D:\X\x.exe"#), in: bottle.id)
        }
        // Other programs still start, and the letter isn't given to another disk.
        let running = try await runner.launch(LaunchRequest(program: test.program()), in: bottle.id)
        #expect(running.plan.notes.contains { $0.hasPrefix("Drive D:") })
        #expect(!running.plan.process.arguments.contains("--write"))
        #expect(link("d:", in: bottle) == folder.path)
    }

    @Test func aFolderReplacedByALink() async throws {
        let bottle = try await store.create(name: "A")
        _ = try test.program("disk/Games/X/x.exe")
        try await store.addFolder(folder(), to: bottle.id)
        try FileManager.default.moveItem(at: test.directory.path("disk"), to: test.directory.path("private"))
        try FileManager.default.createSymbolicLink(at: test.directory.path("disk"), withDestinationURL: test.directory.path("private"))
        #expect(try store.bottle(bottle.id).settings.folders[0].state == .leadsElsewhere(test.directory.path("private/Games").path))
        #expect(throws: CoreError.self) { try runner.plan(LaunchRequest(program: #"D:\X\x.exe"#), in: bottle.id) }
        #expect(try !runner.plan(LaunchRequest(program: test.program()), in: bottle.id).process.arguments.contains("--write"))
    }

    @Test func linksOutOfAFolderAreRefused() async throws {
        let bottle = try await store.create(name: "A")
        _ = try test.program("private/x.exe")
        try await store.addFolder(folder(), to: bottle.id)
        try FileManager.default.createSymbolicLink(at: test.directory.path("disk/Games/X"), withDestinationURL: test.directory.path("private"))
        for program in [#"D:\X\x.exe"#, test.directory.path("disk/Games/X/x.exe").path] {
            #expect(throws: CoreError.self) { try runner.plan(LaunchRequest(program: program), in: bottle.id) }
        }
    }

    @Test func drivesAreSetRightBeforeEachStart() async throws {
        let bottle = try await store.create(name: "A")
        try await store.addFolder(folder(), to: bottle.id)
        let devices = bottle.paths.prefix.path + "/dosdevices/", files = FileManager.default
        try files.createSymbolicLink(atPath: devices + "d:", withDestinationPath: "/etc")
        try files.createSymbolicLink(atPath: devices + "d::", withDestinationPath: "/dev/rdisk9")
        try files.createSymbolicLink(atPath: devices + "e:", withDestinationPath: "/etc")
        try files.createDirectory(atPath: devices + "f:/x", withIntermediateDirectories: true)
        try files.createSymbolicLink(atPath: devices + "z:", withDestinationPath: "/")
        try files.createSymbolicLink(atPath: devices + "com1", withDestinationPath: "/dev/null")
        let registry = """
            WINE REGISTRY Version 2

            [Software\\\\Wine\\\\Drives] 1797936943
            #time=1dd9202fd7faf3c
            "d:"="floppy"
            "e:"="cdrom"

            [Software\\\\Wine\\\\Other] 1797936943
            "d:"="floppy"

            """
        try Data(registry.utf8).write(to: URL(filePath: bottle.paths.prefix.path + "/system.reg"))
        _ = try await runner.launch(LaunchRequest(program: test.program()), in: bottle.id)
        #expect(try files.contentsOfDirectory(atPath: devices).sorted() == ["c:", "com1", "d:", "z:"])
        #expect(link("d:", in: bottle) == test.directory.path("disk/Games").path)
        #expect(try String(contentsOfFile: bottle.paths.prefix.path + "/system.reg", encoding: .utf8)
            == registry.replacing("#time=1dd9202fd7faf3c\n\"d:\"=\"floppy\"\n", with: "#time=1dd9202fd7faf3c\n"))

        // While it runs, only our own links are looked after.
        try files.removeItem(atPath: devices + "d:")
        try files.createSymbolicLink(atPath: devices + "e:", withDestinationPath: "/dev/null")
        _ = try await runner.launch(LaunchRequest(program: test.program()), in: bottle.id)
        #expect(link("d:", in: bottle) == test.directory.path("disk/Games").path)
        #expect(link("e:", in: bottle) == "/dev/null")
    }

    @Test func driveTypes() {
        func remove(_ text: String) -> String? { BottlePaths.removeDriveTypes(["D", "E"], from: Data(text.utf8)).map { String(decoding: $0, as: UTF8.self) } }
        let title = #"[Software\\Wine\\Drives]"#
        #expect(remove("") == nil)
        #expect(remove("[Other]\n\"d:\"=\"hd\"\n") == nil)
        #expect(remove("\(title) 1\n\"f:\"=\"floppy\"\n") == nil)
        #expect(remove("\(title) 1\n\"D:\"=\"floppy\"\n\"f:\"=\"hd\"\n\n[B]\n\"d:\"=\"x\"\n\(title) 2\n\"e:\"=\"cdrom\"")
            == "\(title) 1\n\"f:\"=\"hd\"\n\n[B]\n\"d:\"=\"x\"\n\(title) 2\n".trimmingCharacters(in: .newlines))
    }

    // MARK: Installing

    @Test func aGameInstalledInAFolder() async throws {
        let bottle = try await store.create(name: "A")
        try await store.addFolder(folder(), to: bottle.id)
        _ = try test.program("disk/Games/New Game/Bin/newgame.exe")
        try store.save(bottle.id) { $0.installation = Installation(installer: "/x/setup.exe", started: .now) }
        let found = try await store.installedPrograms(in: bottle.id)
        #expect(found.map(\.path) == [#"D:\New Game\Bin\newgame.exe"#])
        let ref = try await store.finishInstallation(bottle.id, with: found[0])
        #expect(try store.game(ref.game, in: ref.bottle).folder == #"D:\New Game"#)
        #expect(try runner.plan(LaunchRequest(program: found[0].path), in: bottle.id).process.arguments.last == found[0].path)
    }
}
