import BrokeMyArmCore
import SwiftUI

/// One launcher: open and quit it, its games, and what to do when it doesn't work.
struct LauncherPage: View {
    let status: LauncherStatus
    let model: AppModel
    @State private var asksToQuit = false
    @State private var asksToStop = false
    @State private var asksToRemove = false
    @State private var asksToRedraw = false
    @State private var renaming: NameSheet.Purpose?
    @State private var newEngine: Engine?
    @State private var showsAdvanced = false
    @Environment(\.openWindow) private var openWindow

    private var name: String { status.name }
    private var engine: Engine? { model.engine(for: status.bottle) }
    private var state: LauncherState { model.state(of: status) }
    /// Whether anything runs in the bottle, not only the launcher.
    private var isActive: Bool { model.isBottleRunning(status.id) }
    private var isChanging: Bool { model.engineChanges[status.id] != nil }

    var body: some View {
        Form {
            Section {
                header
                problems
            }
            if status.isInstalled { games }
            troubleshooting
            Section("Safety") {
                SandboxSetting(bottle: status.bottle, name: name, model: model, levels: SandboxLevel.forLaunchers, isDisabled: isActive)
                if status.bottle.settings.sandbox, let note = status.recipe.sandboxNote {
                    FootNote(text: "\(note) If something doesn't work, quit \(name), turn the sandbox off here and try again.")
                }
            }
            PortsSection(bottle: status.bottle, model: model, isBusy: isActive)
            FoldersSection(bottle: status.bottle, model: model, isBusy: isActive, note: isActive ? "Quit \(name) before adding or changing a drive." : nil)
        }
        .formStyle(.grouped)
        .navigationTitle(name)
        .navigationSubtitle(state == .running ? "Running" : "")
        .toolbar { toolbar }
        .sheet(item: $renaming) { NameSheet(purpose: $0, model: model) }
        .confirmationDialog("Change the engine to \(newEngine?.displayName ?? "")?", isPresented: Binding { newEngine != nil } set: { if !$0 { newEngine = nil } }, presenting: newEngine) { engine in
            Button("Change Engine") { Task { await model.changeEngine(status.id, to: engine.id) } }
        } message: { _ in
            Text("Wine's own files in this bottle are replaced, which takes about 15 seconds. \(name), its games and your settings stay.")
        }
        .confirmationDialog("Quit \(name)?", isPresented: $asksToQuit) {
            if status.recipe.quitArguments != nil { Button("Quit") { Task { await model.quitLauncher(status.id) } } }
            Button("Stop Everything", role: .destructive) { Task { await model.stop(status.id) } }
        } message: {
            Text((status.recipe.quitArguments != nil ? "" : "\(name) can only be quit from its own menu. If you can't get there, stop everything. ")
                + (status.whatElseEnds.map { $0 + " " } ?? "") + "Stop Everything force quits \(name) and all that runs in its bottle, without saving.")
        }
        .confirmationDialog("Stop everything in \(name)'s bottle?", isPresented: $asksToStop) {
            Button("Stop Everything", role: .destructive) { Task { await model.stop(status.id) } }
        } message: {
            Text("This force quits \(name), its games and anything else in the bottle. Progress you haven't saved is lost, and downloads stop. " + (status.whatElseEnds ?? ""))
        }
        .confirmationDialog("Remove \(name)?", isPresented: $asksToRemove) {
            Button("Remove", role: .destructive) { Task { await model.removeLauncher(status.id) } }
        } message: {
            Text("This deletes its bottle with everything in it, including games on drive C: and saved games. Folders on your Mac that hold its games aren't touched.")
        }
        .confirmationDialog("Quit \(name) and open it again?", isPresented: $asksToRedraw) {
            Button("Quit and Open Again") { redraw() }
        } message: {
            Text("Everything in its bottle has to end first. "
                + (status.recipe.quitArguments == nil ? "\(name) can't be asked to quit, so it's force quit, without saving. " : "What doesn't end by itself is force quit, without saving. ")
                + (status.whatElseEnds ?? ""))
        }
    }

    // MARK: Header

    private var header: some View {
        PageHeader(name: name, icon: model.icons.icon(for: status), symbol: "shippingbox.fill") {
            if !summary.isEmpty { Text(summary).foregroundStyle(.secondary) }
            statusLabel
        } actions: {
            mainButton.controlSize(.extraLarge)
            if state == .running {
                Button { asksToQuit = true } label: { Text("Quit…").frame(maxWidth: .infinity) }.accessibilityLabel("Quit \(name)")
            } else if isActive && state != .quitting {
                Button { asksToStop = true } label: { Text("Stop…").frame(maxWidth: .infinity) }.accessibilityLabel("Stop everything in \(name)'s bottle")
            }
        }
    }

    /// Which launcher it is if it's called something else, and how many games it has.
    private var summary: String {
        [name == status.recipe.name ? nil : status.recipe.name, status.isInstalled ? gameCount : nil].compactMap(\.self).joined(separator: " · ")
    }

    private var gameCount: String {
        switch status.library.games.count {
        case 0: "No games yet"
        case 1: "1 game"
        case let count: "\(count) games"
        }
    }

    @ViewBuilder private var mainButton: some View {
        switch state {
        case .installing: BusyControl("Installing", name: name, size: .large)
        case .opening: BusyControl("Opening", name: name, size: .large)
        case .quitting: BusyControl("Quitting", name: name, size: .large)
        case .notInstalled:
            Button { Task { await model.repeatInstaller(status.id) } } label: { ControlLabel("Install", "arrow.down.circle.fill", .large) }
                .buttonStyle(.borderedProminent).help("Run the installer again").accessibilityLabel("Install \(name)")
        case .stopped, .running, .bottleBusy:
            Button { Task { await model.openLauncher(status.id) } } label: { ControlLabel("Open", "macwindow", .large) }
                .buttonStyle(.borderedProminent).disabled(isChanging)
                .help(state == .running ? "Show its window" : "Start \(name)").accessibilityLabel("Open \(name)")
        }
    }

    @ViewBuilder private var statusLabel: some View {
        switch state {
        case .running:
            let downloads = status.downloads.filter { $0.download?.isPaused == false }
            HStack(spacing: 4) {
                StatusLabel.running
                if !downloads.isEmpty { Text("· Downloading \(downloads.count == 1 ? downloads[0].name : "\(downloads.count) games")").foregroundStyle(.secondary).lineLimit(1) }
            }
        case .stopped, .quitting: StatusLabel.plain("Not open")
        case .opening: StatusLabel.plain("Its window can take a minute to show up")
        case .installing: StatusLabel.plain("Follow the steps in the installer's window")
        case .notInstalled: StatusLabel.plain("Not installed")
        case .bottleBusy: StatusLabel.plain("Something else is running in its bottle")
        }
    }

    @ViewBuilder private var problems: some View {
        if state == .notInstalled {
            let report = model.installerReports[status.id]
            NoteBox(symbol: "exclamationmark.triangle.fill", tint: .orange, title: report?.title ?? "\(name) isn't installed",
                    message: report?.message ?? "The installer ended before it was done. You can run it again.") {
                Button("Show Log") { model.openLogs(LogTarget(status.bottle), openWindow) }
            }
        }
        if model.launcherCaution(engine: engine) != nil {
            let better = model.engines.first(where: \.showsLaunchers)
            let title = "This engine can't show \(name)'s pages", problem = "Its window will probably stay black. "
            if let better {
                NoteBox(symbol: "exclamationmark.triangle.fill", tint: .orange, title: title,
                        message: problem + (isActive ? "Quit \(name), then change to a newer engine." : "Change to a newer engine before you open it.")) {
                    Button("Change Engine…") { newEngine = better }.disabled(isActive || isChanging)
                        .help("Change to \(EngineNames.name(of: better, among: model.engines))")
                }
            } else {
                NoteBox(symbol: "exclamationmark.triangle.fill", tint: .orange, title: title, message: problem + "It needs a newer engine than the ones on this Mac.") {}
            }
        }
        if let step = model.engineChanges[status.id] {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("\(step.message)…").foregroundStyle(.secondary)
            }
        }
        if let problem = status.libraryProblem { FootNote(text: "The list of games can't be read: \(problem)", isWarning: true) }
    }

    // MARK: Sections

    private var games: some View {
        Section("Games") {
            if status.library.games.isEmpty {
                Text("No games yet. Open \(name), sign in and install one. It shows up here and in All Games.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(status.library.games) { game in
                // On the row, which is always there: the ones below only once there is something to say.
                LauncherGameRow(game: game, status: status, model: model)
                    .task(id: status.runningGames.contains(game.id)) { await model.loadSpeed(SpeedKey(bottle: status.id, target: .launcherGame(game.id))) }
                SpeedRows(key: SpeedKey(bottle: status.id, target: .launcherGame(game.id)), title: "How \(game.name) ran", name: game.name, model: model,
                          condition: "\(name) has to be quit then, with all that runs with it: it can't record a game if it's already open.")
            }
            ForEach(status.library.missingFolders, id: \.path) {
                FootNote(text: "Games in \($0.path) aren't listed, but they aren't gone: \($0.problem).", isWarning: true)
            }
        }
    }

    private var troubleshooting: some View {
        Section("If something goes wrong") {
            if status.isInstalled { drawing }
            LabeledContent("Logs") { Button("Show Logs") { model.openLogs(LogTarget(status.bottle), openWindow) } }
            Picker("Engine", selection: Binding { engine?.id ?? "" } set: { id in if id != engine?.id { newEngine = model.engines.first { $0.id == id } } }) {
                if engine == nil { Text("\(status.bottle.settings.engine ?? "None") (missing)").tag("") }
                ForEach(model.engines) { Text(EngineNames.name(of: $0, among: model.engines)).tag($0.id) }
            }
            .disabled(isActive || isChanging)
            DisclosureRow(title: "Advanced", isExpanded: $showsAdvanced)
            if showsAdvanced { AdvancedSettings(bottle: status.bottle, sharedWith: " These settings apply to \(name) and every game it installed.", model: model) }
        }
    }

    // MARK: A window that stays black

    private var hasOtherWay: Bool { engine?.showsOtherProcesses == true }
    /// What it really uses: an engine without the second way falls back to the first.
    private var usesSecondWay: Bool { hasOtherWay && status.bottle.settings.launcher?.browser == .separateProcess }

    /// The first thing to try, in words for someone who only sees that it's black.
    private var drawing: some View {
        LabeledContent {
            if hasOtherWay {
                Button(usesSecondWay ? "Go Back to the First Way" : "Try the Second Way") { if isActive { asksToRedraw = true } else { redraw() } }
                    .disabled(isChanging || state == .opening || state == .quitting)
                    .help("Open \(name) again and draw its pages the other way")
            } else if let better = model.engines.first(where: \.showsOtherProcesses) {
                Button("Change Engine…") { newEngine = better }.disabled(isActive || isChanging).help(isActive ? "Quit \(name) first" : "")
                    .accessibilityLabel("Change to an engine with a second way to draw")
            }
        } label: {
            Text("Its window stays black or empty")
            Text(hasOtherWay ? "There are two ways to draw \(name)'s pages, and only trying shows which one works. It uses the \(usesSecondWay ? "second" : "first") way now."
                : "There's a second way to draw \(name)'s pages, but it needs a newer engine.")
        }
    }

    private func redraw() {
        let new = usesSecondWay ? LauncherBrowser.oneProcess : .separateProcess
        Task { await model.setLauncherBrowser(new, in: status.id) }
    }

    private var toolbar: some ToolbarContent {
        ToolbarItem {
            Menu("More", systemImage: "ellipsis.circle") {
                Button("Rename…") { renaming = .rename(status.bottle) }
                Button("Show Logs") { model.openLogs(LogTarget(status.bottle), openWindow) }
                Button("Stop Everything…") { asksToStop = true }.disabled(!isActive)
                Divider()
                Button("Remove…", role: .destructive) { asksToRemove = true }
            }
            .help("More things to do with this launcher")
        }
    }
}
