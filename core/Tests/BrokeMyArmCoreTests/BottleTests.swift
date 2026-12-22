import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport

struct BottleTests {
    let test: TestWorkspace
    var store: BottleStore { test.bottles }
    let files = FileManager.default

    init() throws { test = try TestWorkspace() }

    private func write(_ text: String, to bottle: Bottle) throws { try Data(text.utf8).write(to: bottle.paths.settings) }

    // MARK: Creating

    @Test func create() async throws {
        #expect(try store.list().bottles.isEmpty)
        let bottle = try await store.create(name: "My game", method: .method(.dxmt))
        #expect(bottle.settings.engine == "engine-1")
        #expect(try store.list().bottles == [bottle])
        #expect(try store.bottle(named: "MY GAME") == bottle)
        #expect(try files.contentsOfDirectory(atPath: store.directory.path) == [bottle.id.description])
        let boot = try #require(test.wine.state.withLock { $0.specs.first })
        #expect(boot.environment["WINEPREFIX"]!.hasPrefix(store.directory.path))
        #expect(boot.environment["HOME"]!.hasPrefix(store.directory.path))
        #expect(boot.environment["WINEDLLOVERRIDES"]!.contains("appwiz.cpl=;"))
    }

    @Test func newBottleHasFoldersInsteadOfLinks() async throws {
        let bottle = try await store.create(name: "A")
        for name in ["Documents", "Desktop"] {
            let attributes = try files.attributesOfItem(atPath: bottle.paths.driveC.path + "/users/me/" + name)
            #expect(attributes[.type] as? FileAttributeType == .typeDirectory)
        }
    }

    @Test func namesAreUniqueAndChecked() async throws {
        _ = try await store.create(name: "A")
        await #expect(throws: CoreError.bottleNameTaken(name: "a")) { try await store.create(name: "a") }
        for name in ["", "  ", " a", "a\nb", "-rf", String(repeating: "x", count: 101), UUID().uuidString] {
            await #expect(throws: CoreError.self) { try await store.create(name: name) }
        }
        // These would be dangerous if names were used as paths.
        let odd = try await store.create(name: "../../etc")
        #expect(odd.paths.directory.deletingLastPathComponent().path == store.directory.path)
    }

    @Test func failedSetupLeavesNothing() async throws {
        test.wine.state.withLock { $0.setupStatus = .exited(1) }
        await #expect(throws: CoreError.self) { try await store.create(name: "A") }
        #expect(try files.contentsOfDirectory(atPath: store.directory.path).isEmpty)
    }

    @Test func cancelledSetupLeavesNothing() async throws {
        test.wine.state.withLock { $0.setupHangs = true }
        let task = Task { [store] in try await store.create(name: "A") }
        while test.wine.state.withLock({ $0.specs.isEmpty }) { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try files.contentsOfDirectory(atPath: store.directory.path).isEmpty)
    }

    // MARK: Changing

    @Test func rename() async throws {
        let a = try await store.create(name: "A")
        _ = try await store.create(name: "B")
        await #expect(throws: CoreError.bottleNameTaken(name: "b")) { try await store.rename(a.id, to: "b") }
        let renamed = try await store.rename(a.id, to: "a")
        #expect(renamed.name == "a" && renamed.paths == a.paths)
        #expect(try store.bottle(a.id) == renamed)
    }

    @Test func updateKeepsChangesMadeByHand() async throws {
        let bottle = try await store.create(name: "A")
        try write(#"{"version": 1, "name": "A", "environment": {"X": "1"}}"#, to: bottle)
        let updated = try await store.updateSettings(bottle.id) { $0.graphicsMethod = .method(.wine) }
        #expect(updated.settings.environment == ["X": "1"])
        #expect(try store.bottle(bottle.id).settings.graphicsMethod == .method(.wine))
        await #expect(throws: CoreError.self) { try await store.updateSettings(bottle.id) { $0.environment["WINEPREFIX"] = "/" } }
        #expect(try store.bottle(bottle.id) == updated)
    }

    @Test func duplicate() async throws {
        let original = try await store.create(name: "A")
        let users = original.paths.driveC.path + "/users/me/"
        try Data("save".utf8).write(to: URL(filePath: users + "save.dat"))
        // Wine makes links like this one when it updates a prefix.
        try files.createSymbolicLink(atPath: users + "Music", withDestinationPath: original.paths.home.path + "/Music")
        try files.createSymbolicLink(atPath: users + "Chosen", withDestinationPath: "/Volumes")
        let copy = try await store.duplicate(original.id, as: "B")
        #expect(copy.id != original.id && copy.settings.engine == original.settings.engine)
        let copied = copy.paths.driveC.path + "/users/me/"
        #expect(try Data(contentsOf: URL(filePath: copied + "save.dat")) == Data("save".utf8))
        #expect(try files.destinationOfSymbolicLink(atPath: copied + "Music") == copy.paths.home.path + "/Music")
        #expect(try files.destinationOfSymbolicLink(atPath: copied + "Chosen") == "/Volumes")
        #expect(try store.list().bottles.count == 2)
        await #expect(throws: CoreError.bottleNameTaken(name: "A")) { try await store.duplicate(original.id, as: "A") }
    }

    // MARK: Settings files

    @Test func settingsAreReadable() async throws {
        let bottle = try await store.create(name: "A")
        let text = try String(contentsOf: bottle.paths.settings, encoding: .utf8)
        #expect(text.contains(#""version" : 1"#) && text.contains(#""graphicsMethod" : "automatic""#))
    }

    @Test(arguments: [
        ("{", "JSON"), ("[]", "curly braces"), ("{}", "version"), (#"{"version": 1}"#, "\"name\" is missing"),
        (#"{"version": 1, "name": "A", "enviroment": {}}"#, "enviroment"),
        (#"{"version": 1, "name": "A", "graphicsMethod": "directx"}"#, "dxmt"),
        (#"{"version": 1, "name": "A", "dllOverrides": {"d3d9": "x"}}"#, "native,builtin"),
        (#"{"version": 1, "name": "A", "dllOverrides": {"d3d9;x=": "native"}}"#, "dllOverrides"),
        (#"{"version": 1, "name": "A", "environment": {"HOME": "/"}}"#, "HOME"),
        (#"{"version": 1, "name": 5}"#, "wrong kind"), (#"{"version": 1, "name": ""}"#, "empty"),
    ])
    func damagedSettings(text: String, hint: String) async throws {
        let bottle = try await store.create(name: "A")
        try write(text, to: bottle)
        let listing = try store.list()
        #expect(listing.bottles.isEmpty)
        let error = try #require(listing.damaged.first?.error)
        guard case .settingsDamaged = error else { Issue.record("\(error)"); return }
        #expect(error.description.contains(hint), "\(error)")
        await #expect(throws: error) { try await store.rename(bottle.id, to: "B") }
        await #expect(throws: error) { try await store.updateSettings(bottle.id) { _ in } }
        await #expect(throws: error) { try await store.duplicate(bottle.id, as: "B") }
        #expect(throws: CoreError.bottleNotFound(name: "A", damaged: [bottle.paths.settings.path])) { try store.bottle(named: "A") }
        #expect(try String(contentsOf: bottle.paths.settings, encoding: .utf8) == text)
        try await store.delete(bottle.id)
        #expect(try store.list().damaged.isEmpty)
    }

    @Test func newerSettings() async throws {
        let bottle = try await store.create(name: "A")
        let text = #"{"version": 2, "name": "A", "new": true}"#
        try write(text, to: bottle)
        let error = CoreError.settingsTooNew(path: bottle.paths.settings.path, version: 2, supported: 1)
        await #expect(throws: error) { try await store.rename(bottle.id, to: "B") }
        #expect(try String(contentsOf: bottle.paths.settings, encoding: .utf8) == text)
    }

    // MARK: Deleting

    @Test func deleteDoesNotFollowLinks() async throws {
        let outside = try test.directory.file("outside/keep.txt")
        let bottle = try await store.create(name: "A")
        try files.createSymbolicLink(atPath: bottle.paths.driveC.path + "/folder", withDestinationPath: outside.deletingLastPathComponent().path)
        try files.createSymbolicLink(atPath: bottle.paths.driveC.path + "/file", withDestinationPath: outside.path)
        try await store.delete(bottle.id)
        #expect(files.fileExists(atPath: outside.path))
        #expect(try files.contentsOfDirectory(atPath: store.directory.path).isEmpty)
    }

    @Test func deleteRefusesALinkInPlaceOfABottle() async throws {
        let outside = try test.directory.file("outside/keep.txt")
        _ = try await store.create(name: "A")
        let id = Bottle.ID()
        let link = store.directory.path + "/" + id.description
        try files.createSymbolicLink(atPath: link, withDestinationPath: outside.deletingLastPathComponent().path)
        await #expect(throws: CoreError.self) { try await store.delete(id) }
        #expect(files.fileExists(atPath: outside.path))
        #expect(try store.list().bottles.count == 1)
    }

    @Test func onlyExactIDsAreAccepted() async throws {
        for text in ["", ".", "..", "../x", "/", "a/b", UUID().uuidString.lowercased(), UUID().uuidString + "/..", UUID().uuidString + "/"] {
            #expect(Bottle.ID(text) == nil)
        }
        let id = Bottle.ID()
        await #expect(throws: CoreError.bottleNotFound(name: id.description)) { try await store.delete(id) }
    }

    @Test func runningBottlesAreLeftAlone() async throws {
        let bottle = try await store.create(name: "A")
        test.wine.state.withLock { _ = $0.servers.insert(bottle.paths.prefix.path) }
        #expect(store.activity(bottle.id) == .running(nil))
        await #expect(throws: CoreError.bottleRunning(name: "A", action: "delete")) { try await store.delete(bottle.id) }
        await #expect(throws: CoreError.bottleRunning(name: "A", action: "duplicate")) { try await store.duplicate(bottle.id, as: "B") }
        _ = try await store.rename(bottle.id, to: "C")
    }

    @Test func leftoversOfKilledCommandsAreCleanedUp() async throws {
        _ = try await store.create(name: "A")
        func leftover(_ name: String) throws -> URL {
            let folder = store.directory.appending(path: name)
            try files.createDirectory(at: folder.appending(path: "data/prefix"), withIntermediateDirectories: true)
            return folder
        }
        let dead = try leftover(".creating-dead"), deleted = try leftover(".deleting-dead"), busy = try leftover(".creating-busy")
        let lock = try await DirectoryHandle.open(busy.path).lock()
        test.wine.state.withLock { _ = $0.servers.insert(dead.path + "/data/prefix") }

        _ = try await store.create(name: "B")
        #expect(!files.fileExists(atPath: dead.path) && !files.fileExists(atPath: deleted.path))
        #expect(files.fileExists(atPath: busy.path))
        #expect(test.wine.state.withLock { $0.servers.isEmpty })
        lock.release()
        _ = try await store.create(name: "C")
        #expect(!files.fileExists(atPath: busy.path))
    }
}
