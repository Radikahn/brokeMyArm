import BrokeMyArmCore
import Foundation

extension NewGameModel {
    public enum Location: Hashable, Sendable {
        case bottle, copy, inPlace
    }

    /// Playing where it is needs the whole game in a folder of its own.
    public var canPlayInPlace: Bool { found?.onlyFile == nil && installer == nil }

    var destination: GameDestination {
        switch location {
        case .bottle: .bottle
        case .copy: chosenFolder.map(GameDestination.copy) ?? .bottle
        case .inPlace: .inPlace
        }
    }

    /// The folder that would become a drive.
    public var driveFolder: URL? {
        switch location {
        case .bottle: nil
        case .copy: chosenFolder
        case .inPlace: found?.folder
        }
    }

    var folderObstacle: String? {
        if location == .copy && chosenFolder == nil { return "Choose a folder." }
        if location == .inPlace && !canPlayInPlace { return "This program is in a folder with other files, so it can't be played where it is." }
        return folderProblem
    }

    /// Looks at the folder off the main thread, because it can be on a slow disk.
    func folderChanged() {
        folderTask?.cancel()
        folderNotes = []
        folderProblem = nil
        guard let folder = driveFolder else { return }
        let store = workspace.bottles, bottle = bottle
        folderTask = Task {
            let result = await Task.detached { Result { try store.folderNotes(folder, for: bottle) } }.value
            guard !Task.isCancelled, folder == driveFolder else { return }
            switch result {
            case .success(let notes): folderNotes = notes
            case .failure(let error): folderProblem = (error as? CoreError)?.description ?? error.localizedDescription
            }
        }
    }

    public func finishLooking() async { await folderTask?.value }
}
