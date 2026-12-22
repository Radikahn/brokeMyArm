import BrokeMyArmCore
import SwiftUI

struct LibraryView: View {
    let model: AppModel

    var body: some View {
        Group {
            if !model.hasLoaded {
                Color.clear
            } else if model.games.isEmpty && model.damaged.isEmpty && model.launchers.allSatisfy(\.library.games.isEmpty) {
                EmptyLibrary(model: model)
            } else {
                grid
            }
        }
        .navigationTitle("All Games")
        .navigationSubtitle(model.games.isEmpty ? "" : model.games.count == 1 ? "1 game" : "\(model.games.count) games")
    }

    private var grid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if model.engines.isEmpty { MissingEngine(model: model) }
                ForEach(model.damaged) { DamagedNote(damaged: $0) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 16)], alignment: .leading, spacing: 16) {
                    ForEach(model.games) { GameCard(entry: $0, model: model) }
                }
                ForEach(model.launchers.filter { !$0.library.games.isEmpty }) { LauncherShelf(status: $0, model: model) }
            }
            .padding(20)
        }
    }
}

private struct GameCard: View {
    let entry: GameEntry
    let model: AppModel
    @State private var isHovered = false

    var body: some View {
        let state = model.state(of: entry)
        VStack(spacing: 10) {
            Button { model.selection = .game(entry.id) } label: {
                VStack(spacing: 10) {
                    GameIcon(image: model.icons.icon(for: entry.programURL), size: 80)
                    VStack(spacing: 3) {
                        Text(entry.name).font(.headline).lineLimit(2, reservesSpace: true).multilineTextAlignment(.center)
                        CardStatus(entry: entry, state: state, report: model.reports[entry.id])
                    }
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entry.name)
            .accessibilityHint("Shows the game's page")
            PlayButton(entry: entry, model: model, size: .regular)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(isHovered ? 0.08 : 0.04)))
        .onHover { isHovered = $0 }
        .contextMenu { GameCommands(entry: entry, model: model) }
    }
}

private struct CardStatus: View {
    let entry: GameEntry
    let state: GameState
    let report: RunReport?

    var body: some View {
        Group {
            if state == .running {
                Label("Running", systemImage: "circle.fill").foregroundStyle(.green).imageScale(.small)
            } else if let report {
                Label(report.outcome == .notStarted ? "Didn't start" : "Had a problem", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).imageScale(.small)
            } else {
                Text(LastPlayed.text(entry.game.lastPlayed)).foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
        .lineLimit(1)
    }
}

enum LastPlayed {
    static func text(_ date: Date?, now: Date = .now) -> String {
        guard let date else { return "Not played yet" }
        if now.timeIntervalSince(date) < 60 { return "Played just now" }
        return "Played " + date.formatted(.relative(presentation: .named))
    }
}

/// Play, or Stop while the game runs. Asks before stopping.
struct PlayButton: View {
    enum Size { case regular, large }

    let entry: GameEntry
    let model: AppModel
    let size: Size
    @State private var asksToStop = false

    var body: some View {
        let state = model.state(of: entry)
        Group {
            switch state {
            case .running, .bottleBusy:
                Button { asksToStop = true } label: { label("Stop", "stop.fill") }
                    .buttonStyle(.bordered)
                    .help(state == .running ? "Force quit the game" : "Another program is running in this game's bottle")
            case .starting, .stopping:
                Button {} label: {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(state == .starting ? "Starting" : "Stopping")
                    }
                    .frame(minWidth: size == .large ? 96 : 64)
                }
                .buttonStyle(.bordered)
                .disabled(true)
            case .stopped:
                Button { Task { await model.play(entry.id) } } label: { label("Play", "play.fill") }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.engineChanges[entry.bottle.id] != nil)
            }
        }
        .controlSize(size == .large ? .extraLarge : .regular)
        .accessibilityLabel(state == .stopped ? "Play \(entry.name)" : state == .running || state == .bottleBusy ? "Stop \(entry.name)" : "\(entry.name) is \(state == .starting ? "starting" : "stopping")")
        .stopConfirmation(isPresented: $asksToStop, entry: entry, model: model)
    }

    private func label(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).labelStyle(.titleAndIcon).frame(minWidth: size == .large ? 96 : 64)
    }
}

extension View {
    func stopConfirmation(isPresented: Binding<Bool>, entry: GameEntry, model: AppModel) -> some View {
        confirmationDialog("Stop \(entry.name)?", isPresented: isPresented) {
            Button("Stop", role: .destructive) { Task { await model.stop(entry.bottle.id) } }
        } message: {
            Text("This force quits everything in the game's bottle. Progress you haven't saved is lost. It's safer to quit from the game's own menu.")
        }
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

private struct MissingEngine: View {
    let model: AppModel

    var body: some View {
        NoteBox(symbol: "shippingbox", tint: .orange, title: "No engine is installed",
                message: "An engine is what runs Windows programs, and BrokeMyArm can't download one yet. To install the ready-made one, run tools/fetch-prebuilt-engine.sh from the project's folder.") {
            Button("Look Again") { Task { await model.reloadEngines() } }
        }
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
                HStack(spacing: 8) { actions }.padding(.top, 2)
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
