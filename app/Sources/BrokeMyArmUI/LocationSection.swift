import AppKit
import BrokeMyArmCore
import SwiftUI

/// In the sheet that adds a game: where its files go.
struct LocationSection: View {
    @Bindable var sheet: NewGameModel

    var body: some View {
        Section {
            Picker(sheet.installer == nil ? "Files" : "Install into", selection: $sheet.location) {
                if sheet.installer == nil {
                    Text("Copy into the bottle").tag(NewGameModel.Location.bottle)
                    Text("Copy to a folder you choose").tag(NewGameModel.Location.copy)
                    if sheet.canPlayInPlace { Text("Play where they are").tag(NewGameModel.Location.inPlace) }
                } else {
                    Text("The bottle").tag(NewGameModel.Location.bottle)
                    Text("A folder you choose").tag(NewGameModel.Location.copy)
                }
            }
            if sheet.location == .copy {
                LabeledContent("Folder") {
                    HStack {
                        Text(sheet.chosenFolder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "None").lineLimit(1).truncationMode(.middle)
                        Button("Choose…") { FolderPanel.choose(message: "Choose a folder for games, such as one on an external disk.") { sheet.chosenFolder = $0 } }
                    }
                }
                if sheet.installer != nil && sheet.chosenFolder != nil { FootNote(text: "The folder shows up as drive D: in the installer. Pick it there.") }
            }
            if let problem = sheet.folderProblem { FootNote(text: problem, isWarning: true) }
            ForEach(sheet.folderNotes, id: \.message) { FootNote(text: $0.message, isWarning: true) }
        } footer: {
            if sheet.location == .inPlace {
                Text("Programs in the bottle can change and delete everything in the game's folder.").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

@MainActor
enum FolderPanel {
    static func choose(message: String, then: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = message
        panel.prompt = "Choose"
        panel.begin { response in
            if response == .OK, let url = panel.url { then(url) }
        }
    }
}
