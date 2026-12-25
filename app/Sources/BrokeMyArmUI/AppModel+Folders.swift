import BrokeMyArmCore
import Foundation

/// A folder of a bottle, with what the disk says about it right now.
public struct FolderStatus: Identifiable, Hashable, Sendable {
    public let folder: BottleFolder
    public let state: BottleFolderState
    public let freeSpace: Int64?
    public var id: String { folder.letter }
}

extension AppModel {
    /// Looks at the disks, so it runs off the main thread.
    public func folderStatus(_ bottle: Bottle) async -> [FolderStatus] {
        let folders = bottle.settings.folders
        return await Task.detached { folders.map { FolderStatus(folder: $0, state: $0.state, freeSpace: $0.freeSpace) } }.value
    }

    public func files(of ref: GameRef) async -> GameFiles? {
        let store = workspace.bottles
        return await Task.detached { try? store.files(of: ref.game, in: ref.bottle) }.value
    }

    /// What to know before adding a folder. Nil and a message if it can't be one.
    public func folderNotes(_ url: URL, for bottle: Bottle.ID) async -> [FolderNote]? {
        let store = workspace.bottles
        do {
            return try await Task.detached { try store.folderNotes(url, for: bottle) }.value
        } catch {
            show(error, title: "This folder can't be used")
            return nil
        }
    }

    public func addFolder(_ url: URL, to bottle: Bottle.ID) async {
        await change("The folder couldn't be added") { _ = try await $0.addFolder(url, to: bottle) }
    }

    public func moveFolder(_ letter: String, of bottle: Bottle.ID, to url: URL) async {
        await change("The drive couldn't be changed") { _ = try await $0.changeFolder(letter, of: bottle, to: url) }
    }

    public func removeFolder(_ letter: String, from bottle: Bottle.ID) async {
        await change("The drive couldn't be removed") { try await $0.removeFolder(letter, from: bottle) }
    }

    /// Closes the ports of this Mac that were open to a bottle, and no longer runs its helper.
    public func closePorts(of bottle: Bottle.ID) async {
        await change("The ports couldn't be closed") { try await $0.setPorts(bottle, nil) }
    }

    /// Why a bottle's helper can't run. Looks at the disk, so it runs off the main thread.
    public func helperProblem(_ bottle: Bottle) async -> String? {
        let store = workspace.bottles
        return await Task.detached { bottle.settings.ports?.helper.flatMap(store.problem) }.value
    }

    private func change(_ title: String, _ change: (BottleStore) async throws -> Void) async {
        await finishSaving()
        do {
            try await change(workspace.bottles)
        } catch {
            show(error, title: title)
        }
        await refresh()
    }
}
