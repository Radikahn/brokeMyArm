import BrokeMyArmCore
import SwiftUI
import UniformTypeIdentifiers

/// One game: play it, change how it runs, and find out what went wrong.
struct GamePage: View {
    let entry: GameEntry
    let model: AppModel
    @State private var asksToRemove = false
    @State private var files: GameFiles?
    @State private var newEngine: Engine?
    @State private var showsAdvanced: Bool
    @Environment(\.openWindow) private var openWindow

    init(entry: GameEntry, model: AppModel) {
        self.entry = entry
        self.model = model
        _showsAdvanced = State(initialValue: !entry.bottle.settings.dllOverrides.isEmpty || !entry.bottle.settings.environment.isEmpty)
    }

    private var details: GameDetails? { model.details[entry.id] }
    private var advice: MethodAdvice? { model.advice(for: entry) }
    private var state: GameState { model.state(of: entry) }
    private var engine: Engine? { model.engine(for: entry.bottle) }

    var body: some View {
        Form {
            Section {
                GameHeader(entry: entry, model: model, details: details)
                if let report = model.reports[entry.id] { ReportView(report: report, entry: entry, model: model) }
                if let problem = details?.problem { FootNote(text: problem, isWarning: true) }
                if let step = model.engineChanges[entry.bottle.id] {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("\(step.message)…").foregroundStyle(.secondary)
                    }
                }
            }
            graphics
            window
            launch
            if let recipe = model.recipe(for: entry), !recipe.settings.isEmpty { GameSettingsSection(recipe: recipe, entry: entry, model: model) }
            safety
            fileSection
            FoldersSection(bottle: entry.bottle, model: model, isBusy: state.isActive)
            Section {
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
                if showsAdvanced { AdvancedSettings(bottle: entry.bottle, sharedWith: hasOwnBottle ? "" : " These settings apply to every game in this bottle.", model: model) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(entry.name)
        .navigationSubtitle(state == .running ? "Running" : "")
        // Again when the game ends, because it saves its settings then.
        .task(id: "\(entry.game.program) \(entry.bottle.settings.engine ?? "") \(state.isActive)") { await model.loadDetails(entry.id) }
        .toolbar { toolbar }
        .confirmationDialog("Change the engine to \(newEngine?.displayName ?? "")?", isPresented: Binding { newEngine != nil } set: { if !$0 { newEngine = nil } }, presenting: newEngine) { engine in
            Button("Change Engine") { Task { await model.changeEngine(entry.bottle.id, to: engine.id) } }
        } message: { engine in
            Text("Wine's own files in this bottle are replaced, which takes about 15 seconds. The game and its saved games stay."
                + (details?.program.flatMap { engine.caution(for: $0.bitness) }.map { "\n\n\($0)" } ?? ""))
        }
        .confirmationDialog("Remove \(entry.name)?", isPresented: $asksToRemove) {
            // A bottle of its own takes the files inside it along anyway.
            if files?.canDelete == true && (isOutsideBottle || !hasOwnBottle) {
                Button(hasOwnBottle ? "Delete Game, Saved Games and Its Folder" : "Remove and Delete Its Folder", role: .destructive) {
                    Task { await model.remove(entry.id, deletingFiles: true, deletingBottle: hasOwnBottle) }
                }
                Button(hasOwnBottle ? "Delete Game and Saved Games, Keep the Folder" : "Remove from Library, Keep the Folder", role: .destructive) {
                    Task { await model.remove(entry.id, deletingBottle: hasOwnBottle) }
                }
            } else {
                Button(hasOwnBottle ? "Delete Game and Saved Games" : "Remove from Library", role: .destructive) { Task { await model.remove(entry.id, deletingBottle: hasOwnBottle) } }
            }
        } message: {
            Text(removalMessage)
        }
    }

    /// Until the disk has been read, assume that the bottle has to stay.
    private var hasOwnBottle: Bool { files?.hasOwnBottle == true }
    private var isOutsideBottle: Bool { !entry.game.program.uppercased().hasPrefix("C:") }

    private var removalMessage: String {
        var text = hasOwnBottle
            ? "This deletes the bottle with its settings and saved games. It can't be undone."
            : "There is more in its bottle, so this only takes the game off the list."
        if isOutsideBottle {
            text += " The game's files are in \(files?.folder?.path ?? "a folder that isn't there right now"), outside the bottle."
            text += files?.canDelete == true ? " BrokeMyArm made that folder, so you can delete it too." : " They stay there."
        } else {
            if hasOwnBottle {
                text += " That includes BrokeMyArm's copy of the game. The folder you added it from isn't touched."
            } else {
                text += files?.canDelete == true ? " You can delete its folder in the bottle too, or leave it there." : " Its files stay in the bottle."
            }
        }
        return text
    }

    // MARK: Sections

    private var graphics: some View {
        Section {
            MethodRow(title: advice?.recommended.map { "Automatic: \($0.name)" } ?? "Automatic", detail: advice?.explanation ?? "Picks the method that fits the game.",
                      isWarning: advice.map { $0.recommended == nil } ?? false, isSelected: entry.game.graphicsMethod == .automatic, isEnabled: true) { choose(.automatic) }
            ForEach(advice?.assessments ?? []) { assessment in
                MethodRow(title: assessment.method.name,
                          detail: assessment.problems.isEmpty ? assessment.method.summary : assessment.problems.map(\.message).joined(separator: " "),
                          isWarning: !assessment.problems.isEmpty && assessment.canBeForced,
                          isSelected: entry.game.graphicsMethod == .method(assessment.id), isEnabled: assessment.canBeForced) { choose(.method(assessment.id)) }
            }
        } header: {
            Text("Graphics method")
        } footer: {
            if state == .running { Text("Changes apply the next time you play.").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
        }
    }

    private func choose(_ method: MethodChoice) { model.update(entry.id) { $0.graphicsMethod = method } }

    private var window: some View {
        Section("Window") {
            let isScaled = engine?.showsDesktopsAtAnySize ?? false
            DesktopPicker(desktop: entry.game.desktop, isScaled: isScaled) { size in model.update(entry.id) { $0.desktop = size } }
            if entry.game.desktop != nil {
                Picker("Starts as", selection: Binding { entry.game.startsInFullScreen } set: { new in model.update(entry.id) { $0.startsInFullScreen = new } }) {
                    Text("Window").tag(false)
                    Text("Full Screen").tag(true)
                }
                .disabled(!isScaled)
                if !isScaled {
                    FootNote(text: Engine.windowCaution)
                    if let better = model.engines.first(where: \.showsDesktopsAtAnySize) {
                        Button("Use \(EngineNames.name(of: better, among: model.engines))…") { newEngine = better }
                    }
                }
            }
        }
    }

    private var launch: some View {
        Section("Game") {
            CommitField(title: "Name", prompt: "Name", value: entry.name) { text in
                let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { model.update(entry.id) { $0.name = name } }
            }
            if let choices = details?.choices, !choices.isEmpty {
                Picker("Program to play", selection: Binding { entry.game.program } set: { new in model.update(entry.id) { $0.program = new } }) {
                    ForEach([entry.game.program] + choices.filter { $0 != entry.game.program }, id: \.self) { Text(shortName($0)).tag($0) }
                }
            } else {
                LabeledContent("Program to play", value: entry.game.programName)
            }
            CommitField(title: "Arguments", prompt: "None", value: ArgumentText.join(entry.game.arguments)) { text in
                model.update(entry.id) { $0.arguments = ArgumentText.split(text) }
            }
            Picker("Engine", selection: Binding { engine?.id ?? "" } set: { id in if id != engine?.id { newEngine = model.engines.first { $0.id == id } } }) {
                if engine == nil { Text("\(entry.bottle.settings.engine ?? "None") (missing)").tag("") }
                ForEach(model.engines) { Text(EngineNames.name(of: $0, among: model.engines)).tag($0.id) }
            }
            .disabled(state.isActive || model.engineChanges[entry.bottle.id] != nil)
            if let caution = details?.program.flatMap({ engine?.caution(for: $0.bitness) }) { FootNote(text: caution, isWarning: true) }
        }
    }

    /// A program's path without the game's folder in front.
    private func shortName(_ path: String) -> String {
        let folder = entry.folderPath
        guard path.hasPrefix(folder + "\\") else { return path }
        return String(path.dropFirst(folder.count + 1))
    }

    private var safety: some View {
        Section("Safety") {
            SandboxSetting(bottle: entry.bottle, name: entry.name, model: model, isDisabled: state.isActive)
        }
    }

    private var fileSection: some View {
        Section("Files") {
            LabeledContent("Game folder") { Button("Show in Finder") { Finder.showFiles(of: entry) } }
            MoveRow(entry: entry, model: model, isBusy: state.isActive)
            LabeledContent("Logs") { Button("Show Logs") { model.openLogs(LogTarget(entry), openWindow) } }
            LabeledContent("Other programs") {
                Menu("Run Another Program") { OtherPrograms(entry: entry, model: model, details: details) }.fixedSize()
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem {
            Menu("More", systemImage: "ellipsis.circle") {
                Button("Show in Finder") { Finder.showFiles(of: entry) }
                Button("Show Logs") { model.openLogs(LogTarget(entry), openWindow) }
                Menu("Run Another Program") { OtherPrograms(entry: entry, model: model, details: details) }
                Divider()
                Button("Remove…", role: .destructive) {
                    Task {
                        files = await model.files(of: entry.id)
                        asksToRemove = true
                    }
                }
                .disabled(state.isActive)
            }
            .help("More things to do with this game")
        }
    }
}

struct OtherPrograms: View {
    let entry: GameEntry
    let model: AppModel
    let details: GameDetails?

    var body: some View {
        ForEach(details?.others ?? [], id: \.self) { url in
            Button(url.lastPathComponent) { Task { await model.run(url, with: entry.id) } }
        }
        if details?.others.isEmpty == false { Divider() }
        Button("Choose…") { RunProgramPanel.show(for: entry, model: model) }
    }
}

@MainActor
enum RunProgramPanel {
    static func show(for entry: GameEntry, model: AppModel) {
        let panel = NSOpenPanel()
        panel.message = "Choose a Windows program to run in the bottle of \(entry.name), such as a settings or mod tool."
        panel.prompt = "Run"
        panel.directoryURL = entry.folderURL
        panel.allowedContentTypes = [UTType(filenameExtension: "exe") ?? .exe]
        panel.begin { response in
            if response == .OK, let url = panel.url { Task { await model.run(url, with: entry.id) } }
        }
    }
}

private struct GameHeader: View {
    let entry: GameEntry
    let model: AppModel
    let details: GameDetails?

    var body: some View {
        HStack(spacing: 18) {
            GameIcon(image: model.icons.icon(for: entry.programURL), size: 88)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name).font(.title2.weight(.semibold)).lineLimit(3).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                if let program = details?.program { ProgramFacts(program: program) }
                Text(status).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            PlayButton(entry: entry, model: model, size: .large)
        }
        .padding(.vertical, 6)
    }

    private var status: String {
        switch model.state(of: entry) {
        case .running: "Running"
        case .bottleBusy: "Another program is running in this bottle"
        default: LastPlayed.text(entry.game.lastPlayed)
        }
    }
}

private struct ReportView: View {
    let report: RunReport
    let entry: GameEntry
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NoteBox(symbol: "exclamationmark.triangle.fill", tint: .orange, title: report.title, message: report.message) {
            ForEach(report.suggestions, id: \.self) { suggestion in
                Button(title(suggestion)) {
                    if suggestion == .readLog { model.openLogs(LogTarget(entry), openWindow) } else { Task { await model.follow(suggestion, for: entry.id) } }
                }
                .help(help(suggestion))
            }
            Button("Dismiss") { model.dismissReport(entry.id) }
        }
    }

    private func help(_ suggestion: RunReport.Suggestion) -> String {
        guard case .useEngine(let id) = suggestion, let engine = model.engines.first(where: { $0.id == id }) else { return "" }
        return "Changes to \(EngineNames.name(of: engine, among: model.engines)) and plays again"
    }

    private func title(_ suggestion: RunReport.Suggestion) -> String {
        switch suggestion {
        case .playAgain: "Play Again"
        case .useMethod(let id): "Try \(GraphicsMethod.with(id: id).name)"
        case .useEngine: "Change Engine"
        case .readLog: "Show Log"
        }
    }
}

/// A radio button with an explanation, because a menu has no room for reasons.
private struct MethodRow: View {
    let title: String
    let detail: String
    let isWarning: Bool
    let isSelected: Bool
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        if isEnabled {
            Button(action: action) { row }.buttonStyle(.plain).accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            // Not a disabled button: that would be too pale to read the reason.
            row.accessibilityElement(children: .combine).accessibilityHint("Can't be used for this game")
        }
    }

    private var row: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: isSelected ? "largecircle.fill.circle" : isEnabled ? "circle" : "circle.slash")
                .foregroundStyle(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(isEnabled ? .secondary : .tertiary)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(isEnabled ? .primary : .secondary)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if isWarning { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Warning") }
                    Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

private struct DesktopPicker: View {
    let desktop: DesktopSize?
    /// The engine can give the window any size and scale the picture.
    let isScaled: Bool
    let change: (DesktopSize?) -> Void
    @State private var isCustom = false

    private static let sizes = [DesktopSize(width: 1024, height: 768), .standard, DesktopSize(width: 1600, height: 900), DesktopSize(width: 1920, height: 1080), DesktopSize(width: 2560, height: 1440)]
    private enum Choice: Hashable { case size(DesktopSize), game, custom }

    var body: some View {
        Picker("Size", selection: Binding(get: { choice }, set: choose)) {
            ForEach(Self.sizes, id: \.self) { Text("\(String($0.width)) × \(String($0.height))").tag(Choice.size($0)) }
            Text("Custom…").tag(Choice.custom)
            Divider()
            Text("Let the game decide").tag(Choice.game)
        }
        if choice == .custom, let desktop {
            CommitField(title: "Width", prompt: "1280", value: String(desktop.width)) { resize(width: Int($0)) }
            CommitField(title: "Height", prompt: "720", value: String(desktop.height)) { resize(height: Int($0)) }
        }
        FootNote(text: desktop == nil ? "The game makes its own windows and may switch to full screen. This hasn't been tested much, so go back to a fixed size if the picture goes wrong."
            : isScaled ? "The game sees a screen of this size, so set the same resolution in the game's own settings. Drag its window to any size, or use the green button for full screen. The next start puts the window back where you left it."
            : "The game runs in one Mac window of this size. Set the same resolution in the game's own settings.")
    }

    private var choice: Choice {
        guard let desktop else { return .game }
        return isCustom || !Self.sizes.contains(desktop) ? .custom : .size(desktop)
    }

    private func choose(_ new: Choice) {
        isCustom = new == .custom
        switch new {
        case .size(let size): change(size)
        case .game: change(nil)
        case .custom: change(desktop ?? .standard)
        }
    }

    private func resize(width: Int? = nil, height: Int? = nil) {
        guard let desktop else { return }
        let size = DesktopSize(width: width ?? desktop.width, height: height ?? desktop.height)
        if size.isValid { change(size) }
    }
}

/// A text field that reports its text when someone is done typing.
struct CommitField: View {
    let title: String
    let prompt: String
    let value: String
    let commit: (String) -> Void
    @State private var text = ""
    @State private var commits = 0
    @FocusState private var isFocused: Bool

    init(title: String, prompt: String, value: String, commit: @escaping (String) -> Void) {
        self.title = title
        self.prompt = prompt
        self.value = value
        self.commit = commit
        _text = State(initialValue: value)
    }

    var body: some View {
        TextField(title, text: $text, prompt: Text(prompt))
            .focused($isFocused)
            .onSubmit(finish)
            .onChange(of: isFocused) { if !isFocused { finish() } }
            .onChange(of: value) { text = value }
            // If it wasn't accepted, `value` stays the same and the field shows it again.
            // Not in `finish`, which would still see the value from before the change.
            .onChange(of: commits) { text = value }
            .onDisappear(perform: finish)
    }

    private func finish() {
        guard text != value else { return }
        commit(text)
        commits += 1
    }
}

enum EngineNames {
    /// Adds the build time when two engines have the same name.
    static func name(of engine: Engine, among engines: [Engine]) -> String {
        guard engines.contains(where: { $0.id != engine.id && $0.displayName == engine.displayName }) else { return engine.displayName }
        return "\(engine.displayName), built \(engine.built.formatted(date: .abbreviated, time: .shortened))"
    }
}
