import BrokeMyArmCore
import BrokeMyArmTestSupport
@testable import BrokeMyArmUI
import Foundation
import Testing

@MainActor
struct FolderTests {
    @Test func addingAGameToAFolderAndRemovingIt() async throws {
        let app = try await TestApp()
        let library = app.test.directory.path("disk/Library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)

        let source = try app.install()
        let sheet = NewGameModel(url: source, workspace: app.test.workspace, engines: app.model.engines, bottles: [])
        sheet.scan()
        await sheet.finishScanning()
        sheet.location = .copy
        #expect(sheet.obstacle == "Choose a folder.")
        sheet.chosenFolder = URL(filePath: "/")
        await sheet.finishLooking()
        #expect(sheet.folderProblem != nil && !sheet.canAdd)
        sheet.chosenFolder = library
        await sheet.finishLooking()
        let new = try #require(sheet.result)
        #expect(new.destination == .copy(to: library))

        let ref = try await app.test.bottles.addGame(new)
        await app.model.refresh()
        let entry = try #require(app.model.entry(ref))
        let status = await app.model.folderStatus(entry.bottle)
        #expect(status.map(\.folder.letter) == ["D"] && status[0].state == .ready && status[0].freeSpace != nil)
        let files = await app.model.files(of: ref)
        #expect(files?.canDelete == true)

        await app.model.remove(ref, deletingFiles: true)
        #expect(app.model.notice == nil && app.model.games.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: library.appending(path: "Tiny Orbit").path))
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test func addingAndRemovingADrive() async throws {
        let app = try await TestApp()
        let ref = try await app.game()
        let folder = app.test.directory.path("disk/Games")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(await app.model.folderNotes(folder, for: ref.bottle) == [])
        await app.model.addFolder(folder, to: ref.bottle)
        #expect(app.model.entry(ref)?.bottle.settings.folders.map(\.letter) == ["D"])
        await app.model.removeFolder("D", from: ref.bottle)
        #expect(app.model.entry(ref)?.bottle.settings.folders == [])
        await app.model.addFolder(URL(filePath: "/"), to: ref.bottle)
        #expect(app.model.notice != nil)
    }
}
