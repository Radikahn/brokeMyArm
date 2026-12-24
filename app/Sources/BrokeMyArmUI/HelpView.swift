import BrokeMyArmCore
import SwiftUI

/// The Help window: topics on the left, the chosen one on the right. The texts are in `core/`.
public struct HelpView: View {
    let model: AppModel
    @State private var chosen: HelpTopic.ID?
    @State private var search: String
    @FocusState private var isSearching: Bool
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    public init(model: AppModel, topic: HelpTopic.ID? = nil, search: String = "") {
        self.model = model
        _chosen = State(initialValue: topic)
        _search = State(initialValue: search)
    }

    private var topics: [HelpTopic] { HelpTopic.search(search) }
    /// A search that leaves out the chosen topic shows the best one that it found.
    private var topic: HelpTopic? { topics.first { $0.id == chosen } ?? topics.first }

    public var body: some View {
        NavigationSplitView {
            List(topics, selection: Binding { topic?.id } set: { chosen = $0 }) { Text($0.title).lineLimit(2) }
                .toolbar(removing: .sidebarToggle)
                // Last, or it has no effect.
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } detail: {
            if let topic { page(topic) } else { ContentUnavailableView.search(text: search) }
        }
        .searchable(text: $search, placement: .sidebar, prompt: "Search help")
        .searchFocused($isSearching)
        .onChange(of: model.wantsHelpSearch, initial: true) {
            if model.wantsHelpSearch { isSearching = true }
            model.wantsHelpSearch = false
        }
        .frame(minWidth: 560, minHeight: 320)
        .navigationTitle("BrokeMyArm Help")
    }

    private func page(_ topic: HelpTopic) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(topic.title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                ForEach(topic.text.components(separatedBy: "\n\n"), id: \.self) { paragraph in
                    Text((try? AttributedString(markdown: paragraph)) ?? AttributedString(paragraph)).lineSpacing(3)
                }
                if let destination = topic.destination {
                    Button(destination.label) { go(to: destination) }.disabled(!canGo(to: destination)).padding(.top, 6)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: 520, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .id(topic.id)
    }

    /// The sheets that are open already belong to something that the person is doing.
    private func canGo(to destination: HelpTopic.Destination) -> Bool {
        switch destination {
        case .addGame: model.newGame == nil
        case .installLauncher: model.launcherInstall == nil && !model.workspace.recipes.launchers.isEmpty
        default: true
        }
    }

    private func go(to destination: HelpTopic.Destination) {
        switch destination {
        case .addGame:
            openWindow(id: "main")
            AddGamePanel.show(for: model)
        case .installLauncher:
            openWindow(id: "main")
            model.startInstallingLauncher()
        case .bottles: show(.bottles)
        case .storage: show(.storage)
        case .logs: model.openLogs(nil, openWindow)
        case .engines: showSettings(.engines)
        case .assistants: showSettings(.assistants)
        case .updates:
            openWindow(id: "main")
            model.checkForUpdates()
            openWindow(id: "update")
        }
    }

    private func show(_ page: SidebarItem) {
        openWindow(id: "main")
        model.selection = page
    }

    private func showSettings(_ page: SettingsView.Page) {
        model.settingsTab = page
        openSettings()
    }
}

private extension HelpTopic.Destination {
    var label: String {
        switch self {
        case .addGame: "Add Game…"
        case .installLauncher: "Install a Launcher…"
        case .bottles: "Show Bottles"
        case .storage: "Show Storage"
        case .logs: "Show All Logs"
        case .engines: "Show Engines"
        case .updates: "Check for Updates"
        case .assistants: "Open Settings"
        }
    }
}
