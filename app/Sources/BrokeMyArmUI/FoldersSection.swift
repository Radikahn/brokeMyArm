import BrokeMyArmCore
import SwiftUI

/// The bottle's folders on a game's page, with their free space and whether they're there.
struct FoldersSection: View {
    let bottle: Bottle
    let model: AppModel
    let isBusy: Bool
    /// What else to say under the drives.
    var note: String?
    @State private var status: [FolderStatus] = []
    @State private var pending: (url: URL, notes: [FolderNote])?

    var body: some View {
        Section {
            ForEach(status) { row($0) }
            Button("Add Folder…") {
                FolderPanel.choose(message: "Choose a folder that programs in this bottle see as a drive, such as one on an external disk.") { url in
                    Task {
                        guard let notes = await model.folderNotes(url, for: bottle.id) else { return }
                        if notes.isEmpty { await model.addFolder(url, to: bottle.id) } else { pending = (url, notes) }
                    }
                }
            }
            .disabled(isBusy)
        } header: {
            Text("Drives")
        } footer: {
            Text("Programs in the bottle see these folders as drives, and can change everything in them\(bottle.settings.sandboxLevel == .withInternet ? " and send it away" : "")." + (note.map { " " + $0 } ?? "")).font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Again when the folders change, or a game ends and may have written to them.
        .task(id: "\(bottle.settings.folders) \(isBusy)") { status = await model.folderStatus(bottle) }
        .confirmationDialog("Use this folder?", isPresented: Binding { pending != nil } set: { if !$0 { pending = nil } }, presenting: pending?.url) { url in
            Button("Add Folder") { Task { await model.addFolder(url, to: bottle.id) } }
        } message: { _ in
            Text(pending?.notes.map(\.message).joined(separator: "\n\n") ?? "")
        }
    }

    private func row(_ item: FolderStatus) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent("\(item.folder.letter):") {
                HStack {
                    Text((item.folder.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).help(item.folder.path)
                    Menu("Change") {
                        Button("Show in Finder") { Finder.reveal(item.folder.url) }.disabled(!item.state.isUsable)
                        Button("Use Another Folder…") {
                            FolderPanel.choose(message: "Choose where the files of drive \(item.folder.letter): are now.") { url in
                                Task { await model.moveFolder(item.folder.letter, of: bottle.id, to: url) }
                            }
                        }
                        .disabled(isBusy)
                        Button("Remove Drive") { Task { await model.removeFolder(item.folder.letter, from: bottle.id) } }.disabled(isBusy)
                    }
                    .fixedSize()
                }
            }
            if let problem = item.state.problem {
                FootNote(text: problem.prefix(1).uppercased() + problem.dropFirst() + ".", isWarning: true)
            } else if let free = item.freeSpace {
                Text("\(free.formatted(.byteCount(style: .file))) free").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
