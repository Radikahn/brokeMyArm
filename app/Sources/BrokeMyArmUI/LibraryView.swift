import BrokeMyArmCore
import SwiftUI

struct LibraryView: View {
    let model: AppModel

    var body: some View {
        Group {
            if !model.hasLoaded {
                Color.clear
            } else if count == 0 && model.damaged.isEmpty {
                EmptyLibrary(model: model)
            } else {
                grid
            }
        }
        .navigationTitle("All Games")
        .navigationSubtitle(count == 0 ? "" : count == 1 ? "1 game" : "\(count) games")
    }

    private var count: Int { model.games.count + model.launchers.map(\.library.games.count).reduce(0, +) }

    private var grid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if model.engines.isEmpty { MissingEngine(model: model) }
                ForEach(model.damaged) { DamagedNote(damaged: $0) }
                if !model.games.isEmpty { TileGrid { ForEach(model.games) { GameCard(entry: $0, model: model) } } }
                ForEach(model.launchers.filter { !$0.library.games.isEmpty }) { LauncherShelf(status: $0, model: model) }
            }
            .padding(20)
        }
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

    private var content: some View {
        VStack(spacing: 24) {
            if model.engines.isEmpty { MissingEngine(model: model).frame(maxWidth: 520) }
            VStack(spacing: 14) {
                Image(systemName: "gamecontroller").font(.system(size: 56, weight: .light)).foregroundStyle(.secondary).accessibilityHidden(true)
                Text("Add your first game").font(.title.weight(.semibold))
                Text("Drop the folder of an installed Windows game here, or choose it.\nBrokeMyArm makes its own copy and leaves the original alone.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Button { AddGamePanel.show(for: model) } label: { Text("Add Game…").frame(minWidth: 110) }
                    .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 4)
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

private struct DamagedNote: View {
    let damaged: DamagedBottle

    var body: some View {
        NoteBox(symbol: "exclamationmark.triangle.fill", tint: .orange, title: "One bottle can't be used", message: damaged.error.description) {
            Button("Show in Finder") { Finder.reveal(damaged.paths.settings) }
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
