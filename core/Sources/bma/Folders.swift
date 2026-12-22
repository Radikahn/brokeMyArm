import ArgumentParser
import BrokeMyArmCore
import Foundation

struct FolderCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "folder", abstract: "Choose folders that programs in a bottle see as drives, for example to keep games on an external disk.",
        discussion: """
            A launcher in the bottle can install games on such a drive, and games that are there already can be played \
            without a copy. Programs in the bottle can change everything in these folders, even in the sandbox.

              bma folder add "Launcher" /Volumes/Games/Library
              bma run "Launcher" 'D:\\MyGame\\game.exe'
            """,
        subcommands: [Add.self, List.self, Move.self, Remove.self])

    struct Add: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show a folder to a bottle as a drive. The bottle has to be stopped.")
        @Argument(help: "The bottle's name.") var bottle: String
        @Argument(help: "The folder. It has to exist.") var folder: String
        @Option(help: "The drive's letter, from D to Y. Defaults to the first one that's free.") var letter: String?

        func run() async throws {
            let bottle = try workspace.bottles.bottle(named: bottle), url = URL(filePath: folder)
            let notes = try workspace.bottles.folderNotes(url, for: bottle.id)
            let added = try await workspace.bottles.addFolder(url, to: bottle.id, letter: letter)
            print("Drive \(added.letter): of \"\(bottle.name)\" is \(added.path)")
            for note in notes { printError("Note: \(note.message)") }
        }
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List a bottle's folders, with their free space and whether they can be used.")
        @Argument(help: "The bottle's name.") var bottle: String

        func run() async throws {
            let bottle = try workspace.bottles.bottle(named: bottle)
            guard !bottle.settings.folders.isEmpty else {
                print("\"\(bottle.name)\" has no folders. Add one with: bma folder add \"\(bottle.name)\" FOLDER")
                return
            }
            printTable([["DRIVE", "FREE", "FOLDER", "STATE"]] + bottle.settings.folders.map { folder in
                [folder.letter + ":", folder.freeSpace?.formatted(.byteCount(style: .file)) ?? "-", folder.path, folder.state.problem ?? "ready"]
            })
        }
    }

    struct Move: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Point a drive at another folder, for example after you moved it. Copies nothing.")
        @Argument(help: "The bottle's name.") var bottle: String
        @Argument(help: "The drive's letter.") var letter: String
        @Argument(help: "Where the folder is now.") var folder: String

        func run() async throws {
            let bottle = try workspace.bottles.bottle(named: bottle)
            let changed = try await workspace.bottles.changeFolder(letter, of: bottle.id, to: URL(filePath: folder))
            print("Drive \(changed.letter): of \"\(bottle.name)\" is \(changed.path)")
        }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Take a drive out of a bottle. The folder and its files stay on the Mac.")
        @Argument(help: "The bottle's name.") var bottle: String
        @Argument(help: "The drive's letter.") var letter: String

        func run() async throws {
            let bottle = try workspace.bottles.bottle(named: bottle)
            try await workspace.bottles.removeFolder(letter, from: bottle.id)
            print("\"\(bottle.name)\" no longer has this drive. The folder and its files are still there.")
        }
    }
}
