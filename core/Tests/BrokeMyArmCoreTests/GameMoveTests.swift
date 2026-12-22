import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport

struct GameMoveTests {
    let test: TestWorkspace
    var store: BottleStore { test.bottles }
    var files: FileManager { .default }
    private struct Interrupted: Error {}

    init() throws { test = try TestWorkspace() }

    private func folder(_ name: String) throws -> URL {
        let url = test.directory.path(name)
        try files.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private let program = PEBuilder(imports: ["d3d11.dll"]).build()
    private func add(_ name: String = "Orbit", _ destination: GameDestination = .bottle, to bottle: Bottle.ID? = nil, sandbox: Bool = true) async throws -> GameRef {
        try test.directory.file("installed/\(name)/bin/\(name).exe", program)
        try test.directory.file("installed/\(name)/data/level.pak", Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 / 7) }))
        try test.directory.file("installed/\(name)/save.dat", Data("progress".utf8))
        try? files.createSymbolicLink(atPath: test.directory.path("installed/\(name)/latest").path, withDestinationPath: "data/level.pak")
        var new = NewGame(try await GameScan.scan(test.directory.path("installed/\(name)")))
        new.name = name
        new.destination = destination
        new.bottle = bottle
        new.sandbox = sandbox ? .on : .off
        return try await store.addGame(new)
    }
    /// As if an installer had put it there.
    private func install(_ windows: String, extra: [String] = []) async throws -> GameRef {
        let bottle = try await store.create(name: "Installed")
        for path in [windows] + extra {
            let file = try #require(bottle.macURL(windowsPath: path))
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try program.write(to: file)
        }
        _ = try await store.updateSettings(bottle.id) { $0.installation = Installation(installer: "/setup.exe", started: .distantPast) }
        let found = try await store.installedPrograms(in: bottle.id)
        return try await store.finishInstallation(bottle.id, with: try #require(found.first { $0.path == windows }))
    }

    private func names(_ folder: URL) throws -> [String] { try files.contentsOfDirectory(atPath: folder.path).sorted() }
    /// Whether the game in the settings is whole and starts.
    private func expectPlayable(_ ref: GameRef, _ note: Comment = "") throws {
        let bottle = try store.bottle(ref.bottle), game = try store.game(ref.game, in: ref.bottle)
        let windows = try #require(game.folder), folder = try #require(bottle.macURL(windowsPath: windows))
        #expect(try Data(contentsOf: folder.appending(path: "save.dat")) == Data("progress".utf8), note)
        #expect(try Data(contentsOf: folder.appending(path: "data/level.pak")).count == 100_000, note)
        _ = try test.runner.plan(LaunchRequest(game), in: ref.bottle)
    }
    private func leftovers(_ ref: GameRef) throws -> Int { try store.bottle(ref.bottle).settings.leftovers.count }

    // MARK: There and back

    @Test func outOfTheBottleAndBack() async throws {
        let ref = try await add(), library = try folder("disk/Library"), other = try folder("disk/Other")
        _ = try await store.updateGame(ref.game, in: ref.bottle) { $0.arguments = [#"-config=c:\games\orbit\my.ini"#, "-window"] }
        let plan = try await store.planMove(ref, to: .folder(library))
        #expect(plan.isInstant && plan.deletesOriginal && plan.drive?.letter == "D" && plan.isNewDrive && plan.size > 100_000)

        let out = try await store.moveGame(ref, to: .folder(library))
        #expect(out.old == nil && out.folder.path == library.path + "/Orbit")
        var game = try store.game(ref.game, in: ref.bottle)
        #expect(game.program == #"D:\Orbit\bin\Orbit.exe"# && game.folder == #"D:\Orbit"# && game.installedFolder == nil)
        #expect(game.arguments == [#"-config=D:\Orbit\my.ini"#, "-window"])
        #expect(try names(store.paths(ref.bottle).driveC.appending(path: "Games")).isEmpty)
        #expect(try store.files(of: ref.game, in: ref.bottle).canDelete)
        try expectPlayable(ref)

        // From folder to folder keeps the letter, because the first drive isn't needed any more.
        _ = try await store.moveGame(ref, to: .folder(other))
        #expect(try store.bottle(ref.bottle).settings.folders.map(\.path) == [other.path])
        #expect(try store.game(ref.game, in: ref.bottle).program == game.program)
        #expect(try names(library).isEmpty)
        try expectPlayable(ref)

        _ = try await store.moveGame(ref, to: .bottle)
        game = try store.game(ref.game, in: ref.bottle)
        #expect(game.program == #"C:\Games\Orbit\bin\Orbit.exe"# && game.arguments[0] == #"-config=C:\Games\Orbit\my.ini"#)
        #expect(try store.bottle(ref.bottle).settings.folders.isEmpty && names(other).isEmpty && leftovers(ref) == 0)
        try expectPlayable(ref)
        await #expect(throws: CoreError.self) { try await store.moveGame(ref, to: .bottle) }
    }

    @Test func aFolderThatThePersonMadeStays() async throws {
        let ref = try await add("Orbit", .inPlace), library = try folder("disk/Library")
        #expect(try await !store.planMove(ref, to: .folder(library)).deletesOriginal)
        let result = try await store.moveGame(ref, to: .folder(library))
        #expect(result.old?.reason == .notOurs && result.old?.folder.path == test.directory.path("installed/Orbit").path)
        #expect(files.fileExists(atPath: test.directory.path("installed/Orbit/save.dat").path))
        #expect(try store.bottle(ref.bottle).settings.folders.map(\.path) == [library.path])
        #expect(try store.files(of: ref.game, in: ref.bottle).canDelete, "The new folder is ours")
        try expectPlayable(ref)
    }

    @Test func drivesThatAreStillNeededStay() async throws {
        let library = try folder("disk/Library"), other = try folder("disk/Other")
        let ref = try await add("Orbit", .copy(to: library)), second = try await add("Racer", .copy(to: library), to: ref.bottle)
        _ = try await store.moveGame(ref, to: .folder(other))
        #expect(try store.bottle(ref.bottle).settings.folders.map(\.path) == [library.path, other.path])
        try expectPlayable(ref)
        try expectPlayable(second)
        // One that the person asked for stays, even if it's empty.
        _ = try await store.addFolder(library, to: ref.bottle)
        _ = try await store.moveGame(second, to: .bottle)
        #expect(try store.bottle(ref.bottle).settings.folders.map(\.path) == [library.path, other.path])
    }

    @Test func aNameThatIsTaken() async throws {
        let ref = try await add(), library = try folder("disk/Library")
        try test.directory.file("disk/Library/Orbit/theirs.txt")
        let result = try await store.moveGame(ref, to: .folder(library))
        #expect(result.folder.lastPathComponent == "Orbit 2" )
        #expect(try names(library) == ["Orbit", "Orbit 2"])
        #expect(try names(library.appending(path: "Orbit")) == ["theirs.txt"])
        try expectPlayable(ref)
    }

    @Test func twoGamesInOneFolder() async throws {
        let ref = try await add(), library = try folder("disk/Library")
        let tool = Game(name: "Tool", program: #"c:\games\ORBIT\bin\orbit.exe"#)
        _ = try await store.updateSettings(ref.bottle) { $0.games.append(tool) }
        #expect(try await store.planMove(ref, to: .folder(library)).alsoMoves == ["Tool"])
        #expect(try await store.moveGame(ref, to: .folder(library)).old == nil)
        #expect(try store.game(tool.id, in: ref.bottle).program == #"D:\Orbit\bin\orbit.exe"#)
    }

    // MARK: Interruptions

    /// Stops a move at each point, as a crash would, and looks at what's there.
    @Test(arguments: [MovePlan.Way.clone, .copy, .rename], [true, false])
    func interruptedAnywhere(_ way: MovePlan.Way, out: Bool) async throws {
        for step in MoveStep.allCases {
            if way == .rename && [.recorded, .copied, .checked].contains(step) { continue }
            let test = try GameMoveTests()
            let library = try test.folder("disk/Library"), ref = try await test.add("Orbit", out ? .bottle : .copy(to: library))
            let bottle = try test.store.bottle(ref.bottle), games = bottle.paths.driveC.appending(path: "Games")
            let note: Comment = "\(way) stopped at \(step)"
            let (_, lock) = try await test.store.lock(ref.bottle)
            await #expect(throws: Interrupted.self, note) {
                try await test.store.moveLocked(ref, to: out ? .folder(library) : .bottle, way: way, progress: { _ in }) { if $0 == step { throw Interrupted() } }
            }
            lock.release()
            // At once, unless the folder itself was moved. Then it's put back before anything uses it.
            if way != .rename { try test.expectPlayable(ref, note) }
            await test.store.finishMoves()
            try test.expectPlayable(ref, note)
            #expect(try test.leftovers(ref) == 0, note)

            // One copy, and nothing else.
            let isMoved = [.saved, .deleted].contains(step)
            let inLibrary = try test.names(library), inBottle = (try? test.names(games)) ?? []
            #expect(inLibrary == (isMoved == out ? ["Orbit"] : []) && inBottle == (isMoved == out ? [] : ["Orbit"]), note)
            // And it can still be moved.
            _ = try await test.store.moveGame(ref, to: isMoved == out ? .bottle : .folder(library))
            try test.expectPlayable(ref, note)
        }
    }

    @Test func aHalfCopiedGame() async throws {
        let ref = try await add(), library = try folder("disk/Library")
        let (_, lock) = try await store.lock(ref.bottle)
        await #expect(throws: Interrupted.self) {
            try await store.moveLocked(ref, to: .folder(library), way: .copy, progress: { _ in }) { step in
                guard step == .recorded else { return }
                let half = library.path + "/" + (try store.bottle(ref.bottle).settings.leftovers[0].temporary)
                try files.createDirectory(atPath: half + "/data", withIntermediateDirectories: true)
                try Data("half".utf8).write(to: URL(filePath: half + "/data/level.pak"))
                chmod(half + "/data", 0o500)
                throw Interrupted()
            }
        }
        lock.release()
        try expectPlayable(ref)
        // Any use of the bottle cleans up, not only the next move.
        _ = try await store.updateSettings(ref.bottle) { $0.wineDebug = "+seh" }
        #expect(try names(library).isEmpty && leftovers(ref) == 0)
    }

    @Test func aDamagedCopyIsNoticed() async throws {
        let ref = try await add(), library = try folder("disk/Library")
        let (_, lock) = try await store.lock(ref.bottle)
        await #expect(throws: CoreError.self) {
            try await store.moveLocked(ref, to: .folder(library), way: .copy, progress: { _ in }) { step in
                guard step == .copied else { return }
                let file = library.path + "/" + (try store.bottle(ref.bottle).settings.leftovers[0].temporary) + "/data/level.pak"
                let handle = try FileHandle(forWritingTo: URL(filePath: file))
                try handle.seek(toOffset: 77_777)
                try handle.write(contentsOf: Data([0xFF]))
            }
        }
        store.settleMoves(ref.bottle)
        lock.release()
        try expectPlayable(ref)
        #expect(try names(library).isEmpty)
    }

    /// A disk that is pulled out: the folder is gone, then it's back.
    @Test func aDiskThatIsNotThere() async throws {
        for step in [MoveStep.copied, .saved] {
            let test = try GameMoveTests()
            let from = try test.folder("one/Games"), to = try test.folder("two/Games"), ref = try await test.add("Orbit", .copy(to: from))
            let lost = step == .copied ? "two" : "one"
            let (_, lock) = try await test.store.lock(ref.bottle)
            _ = try? await test.store.moveLocked(ref, to: .folder(to), way: .copy, progress: { _ in }) {
                guard $0 == step else { return }
                try test.files.moveItem(at: test.test.directory.path(lost), to: test.test.directory.path("unplugged"))
            }
            test.store.settleMoves(ref.bottle)
            lock.release()
            try test.expectPlayable(ref, "\(step)")
            #expect(try test.leftovers(ref) == 1)
            try test.files.moveItem(at: test.test.directory.path("unplugged"), to: test.test.directory.path(lost))
            await test.store.finishMoves()
            try test.expectPlayable(ref, "\(step)")
            #expect(try test.leftovers(ref) == 0 && test.names(test.test.directory.path(lost + "/Games")).isEmpty)
        }
    }

    @Test func whatChangedInTheOldFolderIsKept() async throws {
        let ref = try await add(), library = try folder("disk/Library"), old = store.paths(ref.bottle).driveC.appending(path: "Games/Orbit")
        let (_, lock) = try await store.lock(ref.bottle)
        // Before the switch, the move is off.
        await #expect(throws: CoreError.self) {
            try await store.moveLocked(ref, to: .folder(library), way: .copy, progress: { _ in }) { if $0 == .copied { try Data().write(to: old.appending(path: "mod.txt")) } }
        }
        store.settleMoves(ref.bottle)
        #expect(try names(library).isEmpty)
        // After it, the old folder stays.
        let result = try await store.moveLocked(ref, to: .folder(library), way: .copy, progress: { _ in }) { if $0 == .saved { try Data("new".utf8).write(to: old.appending(path: "save.dat")) } }
        lock.release()
        #expect(result.old?.reason == .changed)
        #expect(try Data(contentsOf: old.appending(path: "save.dat")) == Data("new".utf8))
        #expect(try leftovers(ref) == 0)
        try expectPlayable(ref)
    }

    @Test func cancelling() async throws {
        let ref = try await add(), library = try folder("disk/Library")
        let work = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.moveGame(ref, to: .folder(library))
        }
        await #expect(throws: (any Error).self) { try await work.value }
        try expectPlayable(ref)
        #expect(try names(library).isEmpty && leftovers(ref) == 0)
    }

    @Test func linksAreNeverFollowed() async throws {
        let ref = try await add(), library = try folder("disk/Library"), old = store.paths(ref.bottle).driveC.appending(path: "Games/Orbit")
        try test.directory.file("personal/letter.txt", Data("dear".utf8))
        try files.createSymbolicLink(atPath: old.path + "/out", withDestinationPath: test.directory.path("personal").path)
        for (way, target) in [(MovePlan.Way.copy, MoveTarget.folder(library)), (.clone, .bottle)] {
            let (_, lock) = try await store.lock(ref.bottle)
            let result = try await store.moveLocked(ref, to: target, way: way)
            lock.release()
            #expect(result.old == nil && Self.isLink(result.folder.path + "/out"))
            #expect(files.fileExists(atPath: test.directory.path("personal/letter.txt").path))
        }
        // One in place of the game itself.
        let folder = store.paths(ref.bottle).driveC.appending(path: "Games/Orbit")
        try files.moveItem(at: folder, to: test.directory.path("elsewhere"))
        try files.createSymbolicLink(at: folder, withDestinationURL: test.directory.path("elsewhere"))
        await #expect(throws: CoreError.self) { try await store.moveGame(ref, to: .folder(library)) }
    }
    private static func isLink(_ path: String) -> Bool { BottleStore.kind(path) == S_IFLNK }

    // MARK: Installed games

    @Test func anInstalledGameLeavesALink() async throws {
        let place = #"C:\Program Files\Orbit"#, library = try folder("disk/Library")
        // The program is deep inside, and what it needs is further up.
        let ref = try await install(place + #"\Engine\Binaries\Win64\orbit.exe"#, extra: [place + #"\Content\level.exe"#])
        #expect(try await store.planMove(ref, to: .folder(library)).deletesOriginal)
        #expect(try await store.moveGame(ref, to: .folder(library)).old == nil)
        let bottle = try store.bottle(ref.bottle), game = try store.game(ref.game, in: ref.bottle)
        #expect(game.program == #"D:\Orbit\Engine\Binaries\Win64\orbit.exe"# && game.installedFolder == place)
        let link = try #require(bottle.macURL(windowsPath: place)).path
        #expect(try files.destinationOfSymbolicLink(atPath: link) == library.path + "/Orbit")
        #expect(files.fileExists(atPath: link + "/Content/level.exe"))

        // A program that broke the link doesn't get far, and the next place is as true.
        try files.removeItem(atPath: link)
        let running = try await test.runner.launch(game: ref.game, in: ref.bottle)
        #expect(try files.destinationOfSymbolicLink(atPath: link) == library.path + "/Orbit")
        try await test.runner.stop(running.bottle)
        let other = try folder("disk/Other")
        _ = try await store.moveGame(ref, to: .folder(other))
        #expect(try files.destinationOfSymbolicLink(atPath: link) == other.path + "/Orbit")

        _ = try await store.moveGame(ref, to: .bottle)
        #expect(!Self.isLink(link) && files.fileExists(atPath: link + "/Content/level.exe"))
        #expect(try store.game(ref.game, in: ref.bottle).program == place + #"\Engine\Binaries\Win64\orbit.exe"#)
    }

    @Test func commonFilesStays() async throws {
        let shared = #"C:\Program Files\Common Files"#, library = try folder("disk/Library")
        let ref = try await install(shared + #"\Vendor\orbit.exe"#, extra: [shared + #"\Other\other.dll"#])
        let plan = try await store.planMove(ref, to: .folder(library))
        #expect(plan.from.path == (try store.bottle(ref.bottle).macURL(windowsPath: shared + #"\Vendor"#))?.path)
    }

    /// The name that the game was on its way to is someone else's by the time things are put right.
    @Test func anotherFolderIsNotRenamedBack() async throws {
        let ref = try await add("Orbit", .inPlace), library = try folder("disk/Library")
        let original = test.directory.path("installed/Orbit"), away = test.directory.path("installed/Elsewhere")
        let (_, lock) = try await store.lock(ref.bottle)
        await #expect(throws: Interrupted.self) {
            try await store.moveLocked(ref, to: .folder(library), way: .rename, progress: { _ in }) { step in
                guard step == .named else { return }
                try files.moveItem(at: original, to: away)
                try test.directory.file("disk/Library/Orbit/theirs.txt")
                throw Interrupted()
            }
        }
        lock.release()
        await store.finishMoves()
        #expect(try names(library.appending(path: "Orbit")) == ["theirs.txt"])
        #expect(!files.fileExists(atPath: original.path))
        #expect(try leftovers(ref) == 0)
    }

    @Test func deletingAMovedInstalledGame() async throws {
        let ref = try await install(#"C:\Program Files\Orbit\orbit.exe"#), library = try folder("disk/Library")
        _ = try await store.moveGame(ref, to: .folder(library))
        #expect(try store.files(of: ref.game, in: ref.bottle) == GameFiles(folder: library.appending(path: "Orbit"), canDelete: true, hasOwnBottle: true))
        try await store.removeGame(ref.game, in: ref.bottle, deletingFiles: true)
        #expect(try names(library).isEmpty && names(store.paths(ref.bottle).driveC.appending(path: "Program Files")).isEmpty)
    }

    @Test func aGameInstalledOnADriveKeepsItsPath() async throws {
        let library = try folder("disk/Library"), other = try folder("disk/Other")
        let running = try await test.runner.install({
            var new = NewInstallation(name: "A", installer: URL(filePath: try test.program("disc/setup.exe")))
            new.folder = library
            return new
        }())
        _ = try await test.runner.stop(running.bottle)
        try test.directory.file("disk/Library/Orbit/orbit.exe", program)
        let found = try #require(try await store.installedPrograms(in: running.bottle).first)
        let ref = try await store.finishInstallation(running.bottle, with: found)
        // Its registry says D:\Orbit, which can't be true in the bottle or on a second drive.
        await #expect(throws: CoreError.self) { try await store.moveGame(ref, to: .bottle) }
        let result = try await store.moveGame(ref, to: .folder(other))
        #expect(try store.game(ref.game, in: ref.bottle).program == #"D:\Orbit\orbit.exe"#)
        #expect(try store.bottle(ref.bottle).settings.folders.map(\.path) == [other.path])
        #expect(result.old?.reason == .notOurs && files.fileExists(atPath: library.path + "/Orbit/orbit.exe"))
        _ = try await store.moveGame(ref, to: .folder(folder("disk/Third")))
        #expect(try store.game(ref.game, in: ref.bottle).program == #"D:\Orbit\orbit.exe"# && names(other).isEmpty)
    }

    /// Changing the engine and duplicating copy the files, so their numbers change.
    @Test func aCopiedBottleAlsoGetsItsSpaceBack() async throws {
        let ref = try await add(), library = try folder("disk/Library")
        let copy = try await store.duplicate(ref.bottle, as: "Copy"), twin = GameRef(bottle: copy.id, game: ref.game)
        #expect(try !store.files(of: twin.game, in: twin.bottle).canDelete, "Only a move may")
        #expect(try await store.moveGame(twin, to: .folder(library)).old == nil)
        #expect(try names(copy.paths.driveC.appending(path: "Games")).isEmpty)
        try expectPlayable(ref)
        try expectPlayable(twin)
    }

    // MARK: Refusals

    @Test func refused() async throws {
        let library = try folder("disk/Library"), ref = try await add(sandbox: false)
        // Shared with a bottle that has the sandbox.
        let boxed = try await store.create(name: "Boxed")
        _ = try await store.addFolder(library, to: boxed.id)
        await #expect(throws: CoreError.folderSharedAcrossSandbox(path: library.path, bottle: "Boxed", sandbox: .on)) { try await store.moveGame(ref, to: .folder(library)) }
        // Not a place for games.
        for path in ["/", store.paths(ref.bottle).driveC.path, test.directory.path("missing").path] {
            await #expect(throws: CoreError.self) { try await store.moveGame(ref, to: .folder(URL(filePath: path))) }
        }
        let other = try folder("disk/Other")
        _ = try await test.runner.launch(game: ref.game, in: ref.bottle)
        await #expect(throws: CoreError.bottleRunning(name: "Orbit", action: "move a game of")) { try await store.moveGame(ref, to: .folder(other)) }
        _ = try await test.runner.stop(ref.bottle)

        _ = try await store.moveGame(ref, to: .folder(other))
        await #expect(throws: CoreError.self) { try await store.moveGame(ref, to: .folder(other)) }
        await #expect(throws: CoreError.self) { try await store.moveGame(ref, to: .folder(other.appending(path: "Orbit/data"))) }
        try expectPlayable(ref)
        #expect(try leftovers(ref) == 0)
    }

    @Test func aFolderThatARunningBottleUses() async throws {
        let library = try folder("disk/Library"), ref = try await add(), second = try await add("Racer", .copy(to: library))
        _ = try await test.runner.launch(game: second.game, in: second.bottle)
        await #expect(throws: CoreError.self) { try await store.moveGame(ref, to: .folder(library)) }
        _ = try await test.runner.stop(second.bottle)
        _ = try await store.moveGame(ref, to: .folder(library))
    }

    @Test func pathsInArguments() {
        func moved(_ text: String) -> String { BottleStore.moved(text, from: #"C:\Games\X"#, to: #"D:\X"#) }
        #expect(moved(#"/i "c:\games\x" -a=C:\Games\X\a.ini"#) == #"/i "D:\X" -a=D:\X\a.ini"#)
        #expect(moved(#"C:\Games\X2\a"#) == #"C:\Games\X2\a"# && moved("windowed") == "windowed")
        #expect(BottleStore.moved(#"D:\bin\a.exe"#, from: "D:", to: #"E:\X"#) == #"E:\X\bin\a.exe"#)
    }
}
