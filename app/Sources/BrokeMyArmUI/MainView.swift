import BrokeMyArmCore
import SwiftUI
import UniformTypeIdentifiers

/// The main window: games on the left, the library or one game on the right.
public struct MainView: View {
    @Bindable var model: AppModel
    @State private var isTargeted = false
    @Environment(\.openWindow) private var openWindow

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        NavigationSplitView {
            Sidebar(model: model)
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } detail: {
            detail
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Add Game", systemImage: "plus") { AddGamePanel.show(for: model) }
                            .help("Add an installed game, or run an installer")
                    }
                }
        }
        .overlay { if isTargeted { DropHint() } }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: \.isFileURL), model.newGame == nil else { return false }
            model.startAdding(url)
            return true
        } isTargeted: { isTargeted = $0 }
        .sheet(item: $model.newGame) { sheet in NewGameSheet(sheet: sheet, model: model) }
        .sheet(item: $model.launcherInstall) { sheet in LauncherInstallSheet(sheet: sheet, model: model) }
        .alert(model.notice?.title ?? "", isPresented: Binding { model.notice != nil } set: { if !$0 { model.notice = nil } }, presenting: model.notice) { _ in
        } message: { Text($0.message) }
        .sheet(item: $model.moving) { move in MoveSheet(move: move, model: model) }
        .sheet(item: $model.snapshotSheet) { shown in SnapshotSheet(shown: shown, model: model) }
        .assistantQuestions(model)
        .onChange(of: model.appUpdates.screen != nil, initial: true) { _, hasSomething in if hasSomething { openWindow(id: "update") } }
        .onOpenURL { url in
            if url.isFileURL {
                model.startAdding(url)
            } else if let page = AppPage(url: url) {
                Task { if let logs = await model.show(page) { model.openLogs(logs, openWindow) } }
            }
        }
        .frame(minWidth: 720, minHeight: 460)
    }

    @ViewBuilder private var detail: some View {
        switch model.selection {
        case .game(let ref):
            if let entry = model.entry(ref) { GamePage(entry: entry, model: model).id(ref) } else { library }
        case .addition(let id):
            if let addition = model.additions.first(where: { $0.id == id }) { AdditionPage(addition: addition, model: model) } else { library }
        case .installation(let id):
            if let bottle = model.installation(id) { InstallationPage(bottle: bottle, model: model).id(id) } else { library }
        case .launcher(let id):
            if let status = model.launcher(id) { LauncherPage(status: status, model: model).id(id) } else { library }
        case .bottles: BottlesPage(model: model)
        case .storage: StoragePage(model: model)
        case .library, nil: library
        }
    }

    private var library: some View { LibraryView(model: model) }
}

private struct Sidebar: View {
    @Bindable var model: AppModel

    var body: some View {
        List(selection: $model.selection) {
            Section {
                page("All Games", "square.grid.2x2").tag(SidebarItem.library)
                page("Bottles", "waterbottle").tag(SidebarItem.bottles)
                page("Storage", "internaldrive").tag(SidebarItem.storage)
            }
            if !model.additions.isEmpty || !model.installations.isEmpty {
                Section("Adding") {
                    ForEach(model.additions) { addition in
                        HStack(spacing: 8) {
                            GameIcon(image: addition.icon, size: 20)
                            Text(addition.name).lineLimit(1)
                            Spacer(minLength: 4)
                            if addition.error != nil {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Failed")
                            } else {
                                ProgressView().controlSize(.mini)
                            }
                        }
                        .tag(SidebarItem.addition(addition.id))
                    }
                    ForEach(model.installations) { bottle in
                        HStack(spacing: 8) {
                            Image(systemName: "shippingbox.fill").foregroundStyle(.secondary).frame(width: 20)
                            Text(bottle.name).lineLimit(1)
                            Spacer(minLength: 4)
                            if model.isInstalling(bottle.id) { ProgressView().controlSize(.mini) }
                        }
                        .tag(SidebarItem.installation(bottle.id))
                    }
                }
            }
            if !model.moves.isEmpty {
                Section("Moving") {
                    ForEach(model.games.filter { model.moves[$0.id] != nil }) { entry in
                        HStack(spacing: 8) {
                            GameIcon(image: model.icons.icon(for: entry.programURL), size: 20)
                            Text(entry.name).lineLimit(1)
                            Spacer(minLength: 4)
                            ProgressView().controlSize(.mini)
                        }
                        .tag(SidebarItem.game(entry.id))
                    }
                }
            }
            if !model.launchers.isEmpty {
                Section("Launchers") {
                    ForEach(model.launchers) { status in
                        HStack(spacing: 8) {
                            GameIcon(image: model.icons.icon(for: status), size: 20, symbol: "shippingbox.fill")
                            Text(status.recipe.name).lineLimit(1)
                            Spacer(minLength: 4)
                            if status.isRunning { Image(systemName: "play.circle.fill").foregroundStyle(.green).accessibilityLabel("Running") }
                        }
                        .tag(SidebarItem.launcher(status.id))
                    }
                }
            }
            if !model.games.isEmpty {
                Section("Games") {
                    ForEach(model.games) { entry in SidebarRow(entry: entry, model: model).tag(SidebarItem.game(entry.id)) }
                }
            }
        }
        .listStyle(.sidebar)
    }

    /// Not a `Label`, so that its icon lines up with the ones of games.
    private func page(_ title: String, _ symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 20).accessibilityHidden(true)
            Text(title)
        }
    }
}

private struct SidebarRow: View {
    let entry: GameEntry
    let model: AppModel

    var body: some View {
        let state = model.state(of: entry)
        HStack(spacing: 8) {
            GameIcon(image: model.icons.icon(for: entry.programURL), size: 20)
            Text(entry.name).lineLimit(1).truncationMode(.tail).help(entry.name)
            Spacer(minLength: 4)
            if state == .running {
                Image(systemName: "play.circle.fill").foregroundStyle(.green).help("Running")
            } else if model.reports[entry.id] != nil {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help("Something went wrong")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.name)
        .accessibilityValue(state == .running ? "Running" : model.reports[entry.id]?.title ?? "")
        .contextMenu { GameCommands(entry: entry, model: model) }
    }
}

/// What can be done with a game, for its context menu.
struct GameCommands: View {
    let entry: GameEntry
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        switch model.state(of: entry) {
        case .stopped: Button("Play") { Task { await model.play(entry.id) } }.disabled(model.isMoving(in: entry.bottle.id))
        case .running: Button("Quit…") { StopAlert.ask(entry, model: model) }
        case .bottleBusy: Button("Stop…") { StopAlert.ask(entry, model: model) }
        case .starting, .stopping: EmptyView()
        }
        Divider()
        Button("Show Settings") { model.selection = .game(entry.id) }
        if model.moves[entry.id] == nil {
            Button("Move…") { model.startMoving(entry.id) }.disabled(model.state(of: entry).isActive)
        } else {
            Button("Cancel Move") { model.cancelMove(entry.id) }
        }
        Button("Show in Finder") { Finder.showFiles(of: entry) }
        Button("Show Logs") { model.openLogs(LogTarget(entry), openWindow) }
    }
}

private struct DropHint: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.background.opacity(0.85))
            RoundedRectangle(cornerRadius: 16).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6])).padding(16)
            VStack(spacing: 8) {
                Image(systemName: "plus.circle.fill").font(.system(size: 44)).foregroundStyle(Color.accentColor)
                Text("Drop to add this game").font(.title2.weight(.semibold))
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// A game's icon, or a stand-in when its program has none.
struct GameIcon: View {
    let image: NSImage?
    let size: CGFloat
    /// The stand-in.
    var symbol = "gamecontroller.fill"

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: size * 0.22)
                    .fill(Color.secondary.opacity(0.18))
                    .overlay { Image(systemName: symbol).font(.system(size: size * 0.42)).foregroundStyle(.secondary) }
                    .padding(size * 0.04)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

enum Finder {
    /// Shows a game's files, with its program selected.
    ///
    /// Never use `NSWorkspace.open` for a path in a bottle. It starts whatever is
    /// there, and a sandboxed program can put a link to an app of its own in place
    /// of the game's folder. That app would then run outside the sandbox. Selecting
    /// a file only ever shows it.
    @MainActor static func showFiles(of entry: GameEntry?) {
        let program = entry?.programURL.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        if let file = program ?? entry?.folderURL { reveal(file) }
    }
    @MainActor static func reveal(_ file: URL) { NSWorkspace.shared.activateFileViewerSelecting([file]) }
}

@MainActor
public enum AddGamePanel {
    public static func show(for model: AppModel) {
        guard model.newGame == nil else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose the folder of an installed game, its .exe file, or an installer."
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.folder, .exe] + ["exe", "msi"].compactMap { UTType(filenameExtension: $0) }
        panel.begin { response in
            if response == .OK, let url = panel.url { model.startAdding(url) }
        }
    }
}
