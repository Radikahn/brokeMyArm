import BrokeMyArmCore
import SwiftUI

struct LibraryView: View {
    let model: AppModel
    @State private var search = ""
    @FocusState private var isSearching: Bool
    @AppStorage(LibraryOrder.key) private var order = LibraryOrder.name

    var body: some View {
        let count = model.gameCount
        Group {
            if !model.hasLoaded {
                Color.clear
            } else if count == 0 && model.isWaitingForLaunchers {
                ContentUnavailableView("Reading your launchers", systemImage: "hourglass",
                                       description: Text("If macOS asks whether BrokeMyArm may open a disk, choose Allow. The games on it show up then."))
            } else if count == 0 && model.damaged.isEmpty {
                EmptyLibrary(model: model)
            } else {
                grid
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { UpdateLine(model: model) }
        .navigationTitle("All Games")
        .navigationSubtitle(count == 0 ? "" : count == 1 ? "1 game" : "\(count) games")
    }

    private var grid: some View {
        let games = order.arrange(model.games, search: search)
        let shelves = model.launchers.map { (launcher: $0, games: order.arrange($0.library.games, search: search)) }.filter { !$0.games.isEmpty }
        return ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                // Whoever searches wants a game, not to hear what else is wrong.
                if search.isEmpty {
                    if model.engines.isEmpty { MissingEngine(model: model) }
                    if !model.damaged.isEmpty { DamagedNote(count: model.damaged.count, model: model) }
                }
                if !games.isEmpty { TileGrid { ForEach(games) { GameCard(entry: $0, model: model) } } }
                ForEach(shelves, id: \.launcher.id) { LauncherShelf(status: $0.launcher, games: $0.games, model: model) }
            }
            .padding(20)
        }
        .overlay { if games.isEmpty && shelves.isEmpty && !search.isEmpty { ContentUnavailableView.search(text: search) } }
        .searchable(text: $search, placement: .toolbar, prompt: "Search games")
        .searchFocused($isSearching)
        .onChange(of: model.wantsSearch, initial: true) {
            if model.wantsSearch { isSearching = true }
            model.wantsSearch = false
        }
        .toolbar {
            ToolbarItem {
                Menu("Sort By", systemImage: "arrow.up.arrow.down") { SortPicker().pickerStyle(.inline) }.help("Choose the order of the games")
            }
        }
    }
}

/// How the library is sorted. `AppModel` and launchers give their games by name.
enum LibraryOrder: String, CaseIterable, Identifiable {
    case name, lastPlayed

    static let key = "libraryOrder"

    var id: Self { self }
    var title: String { self == .name ? "Name" : "Last Played" }

    /// The games whose names contain every word of the search, in this order. Games
    /// that were never played come last.
    func arrange<Game: LibraryGame>(_ games: [Game], search: String = "") -> [Game] {
        let words = search.split(whereSeparator: \.isWhitespace)
        let found = games.filter { game in words.allSatisfy { game.name.localizedStandardContains($0) } }
        return self == .name ? found : found.sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }
    }
}

protocol LibraryGame {
    var name: String { get }
    var lastPlayed: Date? { get }
}
extension GameEntry: LibraryGame { var lastPlayed: Date? { game.lastPlayed } }
extension LauncherGame: LibraryGame {}

/// For the toolbar and the menu bar.
struct SortPicker: View {
    @AppStorage(LibraryOrder.key) private var order = LibraryOrder.name

    var body: some View {
        Picker("Sort By", selection: $order) { ForEach(LibraryOrder.allCases) { Text($0.title).tag($0) } }
    }
}

private struct GameCard: View {
    let entry: GameEntry
    let model: AppModel

    var body: some View {
        LibraryTile(name: entry.name, icon: model.icons.icon(for: entry.programURL), hint: "Shows the game's page") {
            model.selection = .game(entry.id)
        } status: {
            status
        } action: {
            PlayButton(entry: entry, model: model, size: .regular)
        } commands: {
            GameCommands(entry: entry, model: model)
        }
    }

    private var status: StatusLabel {
        if model.state(of: entry) == .running { return .running }
        if let report = model.reports[entry.id] { return .problem(report.outcome == .notStarted ? "Didn't start" : "Had a problem") }
        return .plain(LastPlayed.text(entry.game.lastPlayed))
    }
}

private struct EmptyLibrary: View {
    let model: AppModel

    var body: some View {
        CenteredPage { content }
    }

    /// Without an engine, nothing else is worth doing.
    @ViewBuilder private var content: some View {
        if model.engines.isEmpty { FirstEngine(model: model) } else { firstGame }
    }

    private var firstGame: some View {
        VStack(spacing: 24) {
            EmptyPage(symbol: "gamecontroller", title: "Add your first game",
                      message: "Drop the folder of an installed Windows game here, or choose it.\nBrokeMyArm makes its own copy and leaves the original alone.") {
                Button { AddGamePanel.show(for: model) } label: { Text("Add Game…").frame(minWidth: 110) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                if !model.workspace.recipes.launchers.isEmpty {
                    Button("Install a Launcher…") { model.startInstallingLauncher() }
                }
            }
            Text("It's the folder with the game's .exe file in it. An installer, such as setup.exe, works too.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(40)
    }
}

/// What a page says while there is nothing on it, and what to do about it.
struct EmptyPage<Actions: View>: View {
    let symbol: String
    let title: String
    let message: String
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 56, weight: .light)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(title).font(.title.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 14) { actions }.padding(.top, 4)
        }
    }
}

/// Says that games may be missing. What exactly is wrong is on the Bottles page.
private struct DamagedNote: View {
    let count: Int
    let model: AppModel

    var body: some View {
        NoteBox(symbol: "exclamationmark.triangle.fill", tint: .orange, title: count == 1 ? "One bottle can't be used" : "\(count) bottles can't be used",
                message: "BrokeMyArm can't read \(count == 1 ? "its" : "their") settings, so the games in \(count == 1 ? "it" : "them") don't show here. Nothing was deleted.") {
            Button("Show Bottles") { model.selection = .bottles }
        }
    }
}

/// Centers its content, and scrolls when the window is too small for it. Without the
/// scroll view, text that wraps would force the window to be very tall.
struct CenteredPage<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { page in
            ScrollView { content.frame(maxWidth: .infinity, minHeight: page.size.height) }
                .scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// A box with a message and what can be done about it.
struct NoteBox<Actions: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let message: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title2).foregroundStyle(tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                if !message.isEmpty { Text(message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                if Actions.self != EmptyView.self { HStack(spacing: 8) { actions }.padding(.top, 2) }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(tint.opacity(0.12)))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(tint.opacity(0.35)) }
    }
}

struct AdditionPage: View {
    let addition: Addition
    let model: AppModel

    var body: some View {
        CenteredPage { content }
            .navigationTitle(addition.name)
            .navigationSubtitle("")
    }

    private var content: some View {
        VStack(spacing: 18) {
            GameIcon(image: addition.icon, size: 96)
            Text(addition.name).font(.title.weight(.semibold)).multilineTextAlignment(.center)
            if let error = addition.error {
                NoteBox(symbol: "exclamationmark.triangle.fill", tint: .orange, title: addition.isBottle ? "The bottle couldn't be made" : "It couldn't be added", message: error) {
                    Button("Try Again") { model.retry(addition) }
                    Button("Remove") { model.cancel(addition) }
                    if addition.isShortOfSpace { Button("See What Takes Space") { model.selection = .storage } }
                }
                .frame(maxWidth: 480)
            } else {
                AdditionProgress(progress: addition.progress).frame(width: 320)
                Button("Cancel", role: .cancel) { model.cancel(addition) }
            }
        }
        .padding(40)
    }
}

private struct AdditionProgress: View {
    let progress: BottleProgress

    var body: some View {
        VStack(spacing: 8) {
            if case .copying(let copy?) = progress {
                ProgressView(value: copy.fraction)
                Text("Copying: \(copy.copied.formatted(.byteCount(style: .file))) of \(copy.total.formatted(.byteCount(style: .file)))").monospacedDigit()
            } else {
                ProgressView().progressViewStyle(.linear)
                Text(progress == .installingWindows ? "Setting up Windows. This takes about 15 seconds." : progress.message + "…")
            }
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}
