import BrokeMyArmCore
import SwiftUI

/// What games, bottles, launchers, engines and logs take on each disk.
struct StoragePage: View {
    let model: AppModel
    @State private var doomed: StorageItem?
    @State private var again = 0

    var body: some View {
        let storage = model.storage
        Group {
            if storage.disks.isEmpty && storage.isMeasuring {
                ProgressView("Measuring…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Form {
                    if let problem = storage.problem { FootNote(text: problem, isWarning: true) }
                    ForEach(storage.disks) { disk in section(disk) }
                    if storage.disks.isEmpty { Text("There is nothing yet.").foregroundStyle(.secondary) }
                }
                .formStyle(.grouped)
            }
        }
        .navigationTitle("Storage")
        .navigationSubtitle(storage.isMeasuring ? "Measuring…" : "")
        .toolbar {
            ToolbarItem { Button("Measure Again", systemImage: "arrow.clockwise") { again += 1 }.disabled(storage.isMeasuring) }
        }
        // Leaving the page stops the measuring. Again when something was added, moved or removed.
        .task(id: measured) { await model.loadStorage() }
        .confirmationDialog("Remove \(doomed?.name ?? "")?", isPresented: Binding { doomed != nil } set: { if !$0 { doomed = nil } }, presenting: doomed) { item in
            Button("Remove Engine", role: .destructive) {
                if case .engine(let id) = item.kind {
                    Task {
                        await model.removeEngine(id)
                        again += 1
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("Its files are deleted\(item.bytes.map { ", which frees \($0.formatted(.byteCount(style: .file)))" } ?? ""). Installing it again means downloading or building it again.")
        }
    }

    private var measured: [String] {
        ["\(again)"] + model.games.map { "\($0.id.game) \($0.game.program)" } + model.bottles.map(\.id.description) + model.engines.map(\.id)
    }

    private func section(_ disk: StorageDisk) -> some View {
        // Small logs would only make the list long.
        let items = disk.items.filter { item in
            if case .logs = item.kind { return (item.bytes ?? 0) >= 1_000_000 }
            return true
        }
        return Section {
            ForEach(items) { row($0) }
        } header: {
            Text(disk.name)
        } footer: {
            Text(disk.isConnected ? "\(Self.text(disk.free)) free of \(Self.text(disk.total)). \(Self.text(disk.used)) is BrokeMyArm's."
                 : "This disk isn't connected.")
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ item: StorageItem) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name(item)).lineLimit(1)
                Text(detail(item)).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).help(item.folder.path)
            }
            Spacer()
            if item.size == .measuring {
                ProgressView().controlSize(.mini).accessibilityLabel("Measuring \(name(item))")
            } else {
                Text(Self.text(item.bytes)).monospacedDigit()
            }
            Menu("Actions for \(name(item)), \(item.type)", systemImage: "ellipsis.circle") { actions(item) }
                .labelStyle(.iconOnly).menuStyle(.borderlessButton).fixedSize()
        }
    }

    /// A bottle whose settings can't be read has no name, only a long number.
    private func name(_ item: StorageItem) -> String {
        if case .bottle(let id) = item.kind, model.damaged.contains(where: { $0.id == id }) { "Damaged bottle" } else { item.name }
    }

    private func detail(_ item: StorageItem) -> String {
        var parts = [item.type]
        var isEngine = false
        if case .engine(let id) = item.kind {
            isEngine = true
            parts.append(id)
        }
        if case .game = item.kind, item.bottles.count > 1 { parts.append("in \(item.bottles.joined(separator: ", "))") }
        if case .launcherGame = item.kind { parts.append("in \(item.bottles.joined(separator: ", "))") }
        if case .unknown(let problem) = item.size { parts.append(problem) }
        // Where it is only matters when a person chose the place. The help has every path.
        if !item.folder.path.hasPrefix(model.workspace.bottles.directory.path + "/"), !isEngine { parts.append((item.folder.path as NSString).abbreviatingWithTildeInPath) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func actions(_ item: StorageItem) -> some View {
        switch item.kind {
        case .game(let ref):
            Button("Move…") { model.startMoving(ref) }.disabled(model.entry(ref).map { model.state(of: $0).isActive } ?? true)
            Button("Show Game Page") { model.selection = .game(ref) }
        case .bottle:
            Button("Show Bottles") { model.selection = .bottles }
        case .launcher(let id):
            Button("Show Launcher Page") { model.selection = .launcher(id) }
        case .launcherGame(let id, _):
            Button("How to Move or Uninstall It…") { if let recipe = model.launcher(id)?.recipe { model.explainMoving(recipe) } }
            Button("Show Launcher Page") { model.selection = .launcher(id) }
        case .engine:
            Button("Remove Engine…") { doomed = item }
        case .snapshots(let id):
            Button("Show Snapshots…") { model.showSnapshots(of: id) }
        case .logs(let id):
            Button("Show Logs") { if let bottle = model.bottles.first(where: { $0.id == id }) { model.openLogs(LogTarget(bottle), openWindow) } }
        }
    }

    @Environment(\.openWindow) private var openWindow

    private static func text(_ bytes: Int64?) -> String { bytes?.formatted(.byteCount(style: .file)) ?? "-" }
}
