import BrokeMyArmCore
import SwiftUI

/// One launcher: open and quit it, its games and folders, and what it's doing.
struct LauncherPage: View {
    let status: LauncherStatus
    let model: AppModel
    @State private var asksToQuit = false
    @State private var asksToStop = false
    @State private var asksToRemove = false
    @State private var newEngine: Engine?
    @State private var showsAdvanced = false
    @Environment(\.openWindow) private var openWindow

    private var engine: Engine? { model.engine(for: status.bottle) }
    private var isChanging: Bool { model.engineChanges[status.id] != nil }

    private var isRunning: Bool { model.isBottleRunning(status.id) }
    private var name: String { status.recipe.name }

    var body: some View {
        Form {
            Section {
                LabeledContent("Status", value: statusText)
                HStack {
                    Button("Open \(name)") { Task { await model.openLauncher(status.id) } }
                        .buttonStyle(.borderedProminent).disabled(!status.isInstalled)
                    if status.isRunning, status.recipe.quitArguments != nil {
                        Button("Quit \(name)…") { asksToQuit = true }
                    }
                    if isRunning { Button("Stop Everything…", role: .destructive) { asksToStop = true } }
                }
                if let caution = model.launcherCaution(engine: engine) {
                    FootNote(text: caution, isWarning: true)
                    if let better = model.engines.first(where: \.showsLaunchers) {
                        Button("Change to \(EngineNames.name(of: better, among: model.engines))") { newEngine = better }
                            .disabled(isRunning || isChanging)
                            .help(isRunning ? "Quit \(name) first" : "Move the launcher to this engine")
                    }
                }
                if !status.isInstalled && !isRunning {
                    FootNote(text: "Nothing was installed. Run the installer again.", isWarning: true)
                    Button("Run Installer Again") { Task { await model.repeatInstaller(status.id) } }
                }
                if let report = model.installerReports[status.id] { FootNote(text: report.title + ". " + report.message, isWarning: true) }
                if let problem = status.libraryProblem { FootNote(text: "The list of games can't be read: \(problem)", isWarning: true) }
            }
            if status.isInstalled { games }
            troubleshooting
            FoldersSection(bottle: status.bottle, model: model, isBusy: isRunning, note: isRunning ? "Quit \(name) before adding or changing a drive." : nil)
            Section {
                Button("Remove \(name)…", role: .destructive) { asksToRemove = true }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(name)
        .navigationSubtitle("")
        .confirmationDialog("Change the engine to \(newEngine?.displayName ?? "")?", isPresented: Binding { newEngine != nil } set: { if !$0 { newEngine = nil } }, presenting: newEngine) { engine in
            Button("Change Engine") { Task { await model.changeEngine(status.id, to: engine.id) } }
        } message: { _ in
            Text("\(name), its games and your settings stay.")
        }
        .confirmationDialog("Quit \(name)?", isPresented: $asksToQuit) {
            Button("Quit") { Task { await model.quitLauncher(status.id) } }
        } message: {
            Text(status.whatElseEnds ?? "Nothing else is running in it.")
        }
        .confirmationDialog("Stop everything in \(name)'s bottle?", isPresented: $asksToStop) {
            Button("Stop", role: .destructive) { Task { await model.stop(status.id) } }
        } message: {
            Text("This force quits \(name), its games and anything else in the bottle. Progress you haven't saved is lost, and downloads stop. " + (status.whatElseEnds ?? ""))
        }
        .confirmationDialog("Remove \(name)?", isPresented: $asksToRemove) {
            Button("Remove", role: .destructive) { Task { await model.removeLauncher(status.id) } }
        } message: {
            Text("This deletes its bottle with everything in it, including games on drive C: and saved games. Folders on your Mac that hold its games aren't touched.")
        }
    }

    private var troubleshooting: some View {
        Section("If something goes wrong") {
            LabeledContent("Logs") { Button("Show Logs") { model.openLogs(LogTarget(status.bottle), openWindow) } }
            Picker("Engine", selection: Binding { engine?.id ?? "" } set: { id in if id != engine?.id { newEngine = model.engines.first { $0.id == id } } }) {
                if engine == nil { Text("\(status.bottle.settings.engine ?? "None") (missing)").tag("") }
                ForEach(model.engines) { Text(EngineNames.name(of: $0, among: model.engines)).tag($0.id) }
            }
            .disabled(isRunning || isChanging)
            if let step = model.engineChanges[status.id] {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("\(step.message)…").foregroundStyle(.secondary)
                }
            }
            // Not a DisclosureGroup: VoiceOver can't open those.
            Button { showsAdvanced.toggle() } label: {
                HStack {
                    Text("Advanced")
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary).rotationEffect(.degrees(showsAdvanced ? 90 : 0)).accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsAdvanced ? "Expanded" : "Collapsed")
            if showsAdvanced { AdvancedSettings(bottle: status.bottle, sharedWith: " These settings apply to \(name) and every game it installed.", model: model) }
        }
    }

    private var statusText: String {
        if !status.isInstalled { return isRunning ? "Installing. Follow the installer's windows." : "Not installed" }
        let downloads = status.downloads.filter { $0.download?.isPaused == false }.count
        if !status.isRunning { return "Not running" }
        return downloads > 0 ? "Running, downloading \(downloads == 1 ? "1 game" : "\(downloads) games")" : "Running"
    }

    private var games: some View {
        Section("Games") {
            if status.library.games.isEmpty {
                Text("No games yet. Open \(name), sign in and install one. It shows up here and in All Games.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(status.library.games) { LauncherGameRow(game: $0, status: status, model: model) }
            ForEach(status.library.missingFolders, id: \.path) {
                FootNote(text: "Games in \($0.path) aren't listed, but they aren't gone: \($0.problem).", isWarning: true)
            }
        }
    }
}

/// A game in a launcher, with Play or Quit.
struct LauncherGameRow: View {
    let game: LauncherGame
    let status: LauncherStatus
    let model: AppModel
    @State private var asksToQuit = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(game.name)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            LauncherPlayButton(game: game, bottle: status.id, model: model, asksToQuit: $asksToQuit)
        }
        .quitGameConfirmation(isPresented: $asksToQuit, game: game, bottle: status.id, model: model)
    }

    private var detail: String {
        if let download = game.download {
            let amount = download.total > 0 ? " \(Int(download.fraction * 100))%" : ""
            return (download.isPaused ? "Download paused" : "Downloading") + amount
        }
        if !game.isInstalled { return "Not installed" }
        let size = game.size.map { $0.formatted(.byteCount(style: .file)) + " · " } ?? ""
        return size + game.folder
    }
}

struct LauncherPlayButton: View {
    let game: LauncherGame
    let bottle: Bottle.ID
    let model: AppModel
    @Binding var asksToQuit: Bool

    var body: some View {
        switch model.state(of: game, in: bottle) {
        case .running, .bottleBusy:
            Button("Quit…") { asksToQuit = true }.accessibilityLabel("Quit \(game.name)")
        case .starting:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Starting") }.accessibilityElement(children: .combine)
        case .stopping:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Stopping") }.accessibilityElement(children: .combine)
        case .stopped:
            Button("Play") { Task { await model.playLauncherGame(game, in: bottle) } }
                .disabled(!game.isInstalled).accessibilityLabel("Play \(game.name)")
        }
    }
}

extension View {
    func quitGameConfirmation(isPresented: Binding<Bool>, game: LauncherGame, bottle: Bottle.ID, model: AppModel) -> some View {
        confirmationDialog("Quit \(game.name)?", isPresented: isPresented) {
            Button("Quit Game", role: .destructive) { Task { await model.quitLauncherGame(game, in: bottle) } }
        } message: {
            Text("This force quits the game. Progress you haven't saved is lost. Its launcher and downloads keep running. It's safer to quit from the game's own menu.")
        }
    }
}

/// A launcher's games, under the other games in the library.
struct LauncherShelf: View {
    let status: LauncherStatus
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button("From \(status.recipe.name)") { model.selection = .launcher(status.id) }
                .buttonStyle(.plain).font(.title3.weight(.semibold))
                .accessibilityHint("Shows the launcher's page")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 16)], alignment: .leading, spacing: 16) {
                ForEach(status.library.games) { LauncherGameCard(game: $0, status: status, model: model) }
            }
        }
    }
}

private struct LauncherGameCard: View {
    let game: LauncherGame
    let status: LauncherStatus
    let model: AppModel
    @State private var asksToQuit = false

    var body: some View {
        VStack(spacing: 10) {
            GameIcon(image: nil, size: 80)
            Text(game.name).font(.headline).lineLimit(2, reservesSpace: true).multilineTextAlignment(.center)
            Text(label).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            LauncherPlayButton(game: game, bottle: status.id, model: model, asksToQuit: $asksToQuit)
        }
        .frame(maxWidth: .infinity)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(0.04)))
        .quitGameConfirmation(isPresented: $asksToQuit, game: game, bottle: status.id, model: model)
    }

    private var label: String {
        if model.state(of: game, in: status.id) == .running { return "Running" }
        if let download = game.download { return download.isPaused ? "Paused" : "Downloading" }
        return game.isInstalled ? "Ready" : "Not installed"
    }
}
