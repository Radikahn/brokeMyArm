import BrokeMyArmCore
import SwiftUI
import UniformTypeIdentifiers

/// One game: play it, change how it runs, and find out what went wrong.
public struct GamePage: View {
    let entry: GameEntry
    let model: AppModel
    @State private var asksToRemove = false
    @State private var files: GameFiles?
    @State private var newEngine: Engine?
    @State private var missingDrives: [FolderStatus] = []
    @State private var showsMethods: Bool
    @State private var showsAdvanced: Bool
    private let showsSpeed: Bool
    @Environment(\.openWindow) private var openWindow

    /// - Parameter isExpanded: Whether the graphics methods, the last measurement and the advanced settings show from the start.
    public init(entry: GameEntry, model: AppModel, isExpanded: Bool = false) {
        self.entry = entry
        self.model = model
        _showsMethods = State(initialValue: isExpanded)
        _showsAdvanced = State(initialValue: isExpanded)
        showsSpeed = isExpanded
    }

    private var details: GameDetails? { model.details[entry.id] }
    private var advice: MethodAdvice? { model.advice(for: entry) }
    private var state: GameState { model.state(of: entry) }
    private var engine: Engine? { model.engine(for: entry.bottle) }

    public var body: some View {
        Form {
            Section {
                header
                problems
            }
            display
            speed
            if let recipe = model.recipe(for: entry), !recipe.settings.isEmpty { GameSettingsSection(recipe: recipe, entry: entry, model: model) }
            game
            PortsSection(bottle: entry.bottle, model: model, isBusy: state.isActive)
            advanced
            if showsAdvanced { FoldersSection(bottle: entry.bottle, model: model, isBusy: state.isActive) }
        }
        .formStyle(.grouped)
        .navigationTitle(entry.name)
        .navigationSubtitle(state == .running ? "Running" : "")
        // Again when the game ends, because it saves its settings then.
        .task(id: "\(entry.game.program) \(entry.bottle.settings.engine ?? "") \(state.isActive)") { await model.loadDetails(entry.id) }
        .task(id: "\(entry.id) \(state.isActive)") { await model.loadSpeed(SpeedKey(entry.id)) }
        .task(id: "\(entry.bottle.settings.folders) \(state.isActive)") { missingDrives = await model.folderStatus(entry.bottle).filter { $0.state.problem != nil } }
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

    private var header: some View {
        PageHeader(name: entry.name, icon: model.icons.icon(for: entry.programURL)) {
            if let program = details?.program { ProgramFacts(program: program) }
            switch state {
            case .running: StatusLabel.running
            case .bottleBusy: StatusLabel.plain("Another program is running in this bottle")
            default: StatusLabel.plain(LastPlayed.text(entry.game.lastPlayed))
            }
        } actions: {
            PlayButton(entry: entry, model: model, size: .large)
        }
    }

    @ViewBuilder private var problems: some View {
        let report = model.reports[entry.id]
        if let report { ReportView(report: report, entry: entry, model: model) }
        if let problem = details?.problem { FootNote(text: problem, isWarning: true) }
        if let step = model.engineChanges[entry.bottle.id] {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("\(step.message)…").foregroundStyle(.secondary)
            }
        }
        // A report has its own advice about the engine.
        if report == nil, !state.isActive, let program = details?.program, let caution = engine?.caution(for: program.bitness) {
            let better = EngineStore.recommended(for: program, among: model.engines).flatMap { $0.caution(for: program.bitness) == nil ? $0 : nil }
            note(caution, isWarning: true, better: better, label: "Change to an engine without this problem")
        }
        if state == .running { FootNote(text: "What you change here applies the next time you play.") }
    }

    /// A note about the engine, with a way to change to one that doesn't need it.
    private func note(_ text: String, isWarning: Bool = false, better: Engine?, label: String) -> some View {
        HStack(spacing: 12) {
            FootNote(text: text, isWarning: isWarning)
            if let better {
                Button("Change Engine…") { newEngine = better }
                    .disabled(isEngineLocked)
                    .help(state.isActive ? "Quit the game first" : "Change to \(EngineNames.name(of: better, among: model.engines))")
                    .accessibilityLabel(label)
            }
        }
    }

    private var isEngineLocked: Bool { state.isActive || model.engineChanges[entry.bottle.id] != nil }

    /// What the picture looks like: the window, and what draws in it.
    private var display: some View {
        Section("Display") {
            let isScaled = engine?.showsDesktopsAtAnySize ?? false
            DesktopPicker(desktop: entry.game.desktop) { size in model.update(entry.id) { $0.desktop = size } }
            if entry.game.desktop == nil {
                FootNote(text: "The game makes its own windows and may switch to full screen. This hasn't been tested much, so go back to a fixed size if the picture goes wrong.")
            } else if isScaled {
                Picker("Starts as", selection: Binding { entry.game.startsInFullScreen } set: { new in model.update(entry.id) { $0.startsInFullScreen = new } }) {
                    Text("Window").tag(false)
                    Text("Full Screen").tag(true)
                }
                FootNote(text: "Set the same resolution in the game's own settings. You can drag its window to any size, or use the green button for full screen.")
            } else {
                note("Set the same resolution in the game's own settings. \(Engine.windowCaution)", better: model.engines.first(where: \.showsDesktopsAtAnySize),
                     label: "Change to an engine with full screen")
            }
            methods
            frameRate
            frameRateLimit
        }
    }

    /// Only where it can work, or to turn it off again.
    @ViewBuilder private var frameRate: some View {
        if let advice {
            let problem = advice.frameRateProblem(entry.game, in: entry.bottle.settings)
            if problem == nil || entry.game.showsFrameRate {
                Toggle(isOn: Binding { entry.game.showsFrameRate } set: { new in model.update(entry.id) { $0.showsFrameRate = new } }) {
                    Text("Show frame rate")
                    Text(problem ?? "In Metal's overlay, on top of the game's picture.")
                }
            }
        }
    }

    /// How it ran, and "Measure Speed". Only for a game whose frames can be counted.
    @ViewBuilder private var speed: some View {
        let key = SpeedKey(entry.id), status = model.speed(key)
        let canMeasure = advice?.isDrawnByDXMT(entry.game) == true
        if canMeasure || status != SpeedStatus() {
            Section("Speed") {
                SpeedRows(key: key, title: "How it ran", name: entry.name, model: model, isExpanded: showsSpeed)
                if canMeasure && status.step == .idle {
                    LabeledContent {
                        Button("Measure Speed") { model.measureSpeed(key) }
                    } label: {
                        Text(status.report == nil ? "How fast it runs" : "Measure again")
                        Text("Records the next time you play.")
                    }
                }
            }
        }
    }

    /// Only where it can work, or to take it away again.
    @ViewBuilder private var frameRateLimit: some View {
        if let advice {
            let problem = advice.frameRateLimitProblem(entry.game, in: entry.bottle.settings)
            if problem == nil || entry.game.frameRateLimit != nil {
                Picker("Frame rate limit", selection: Binding { entry.game.frameRateLimit } set: { new in model.update(entry.id) { $0.frameRateLimit = new } }) {
                    Text("The Game's Own").tag(Int?.none)
                    ForEach(Game.frameRateLimits, id: \.self) { Text("\($0) frames a second").tag(Int?.some($0)) }
                }
                if let problem { FootNote(text: problem, isWarning: true) }
            }
        }
    }

    @ViewBuilder private var methods: some View {
        let chosen: MethodAssessment? = if case .method(let id) = entry.game.graphicsMethod { advice?[id] } else { nil }
        let problems = chosen?.problems.map(\.message).joined(separator: " ") ?? ""
        let automatic = advice?.recommended.map { "Automatic: \($0.name)" } ?? "Automatic"
        DisclosureRow(title: "Graphics method", value: chosen?.method.name ?? automatic,
                      detail: chosen == nil ? advice?.explanation : problems.isEmpty ? chosen?.method.summary : problems,
                      isWarning: chosen == nil ? advice.map { $0.recommended == nil } ?? false : !problems.isEmpty, isExpanded: $showsMethods)
        if showsMethods {
            MethodRow(title: automatic, detail: "Picks the one that fits the game. Right for almost every game.",
                      isWarning: false, isSelected: entry.game.graphicsMethod == .automatic, isEnabled: true) { choose(.automatic) }
            ForEach(advice?.assessments ?? []) { assessment in
                MethodRow(title: assessment.method.name,
                          detail: assessment.problems.isEmpty ? assessment.method.summary : assessment.problems.map(\.message).joined(separator: " "),
                          isWarning: !assessment.problems.isEmpty && assessment.canBeForced,
                          isSelected: entry.game.graphicsMethod == .method(assessment.id), isEnabled: assessment.canBeForced) { choose(.method(assessment.id)) }
            }
        }
    }

    private func choose(_ method: MethodChoice) { model.update(entry.id) { $0.graphicsMethod = method } }

    private var game: some View {
        Section("Game") {
            CommitField(title: "Name", prompt: "Name", value: entry.name) { text in
                let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { model.update(entry.id) { $0.name = name } }
            }
            FilesRow(entry: entry, model: model, isBusy: state.isActive)
            SandboxSetting(bottle: entry.bottle, name: entry.name, model: model, isDisabled: state.isActive)
        }
    }

    /// What few people need. The row says what is set there, so that nobody has to open it to find out.
    private var advanced: some View {
        Section {
            DisclosureRow(title: "Advanced", detail: advancedSummary, isWarning: !missingDrives.isEmpty || engine == nil, isExpanded: $showsAdvanced)
            if showsAdvanced {
                launch
                AdvancedSettings(bottle: entry.bottle, sharedWith: entry.bottle.settings.games.count > 1 ? " These settings apply to every game in this bottle." : "", model: model)
            }
        }
    }

    private var advancedSummary: String {
        let settings = entry.bottle.settings
        func count(_ number: Int, _ one: String, _ many: String) -> String? { number == 0 ? nil : number == 1 ? "1 \(one)" : "\(number) \(many)" }
        let missing = missingDrives.map { "\($0.folder.letter):" }
        return [missing.isEmpty ? nil : "Drive \(missing.formatted(.list(type: .and))) can't be used", engine.map { EngineNames.name(of: $0, among: model.engines) } ?? "Its engine is missing",
                entry.game.arguments.isEmpty ? nil : "arguments",
                count(settings.dllOverrides.count, "DLL", "DLLs"), count(settings.environment.count, "variable", "variables"),
                count(settings.folders.count, "drive", "drives"), settings.logDetail == .normal ? nil : "log detail"]
            .compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private var launch: some View {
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
        .disabled(isEngineLocked)
    }

    /// A program's path without the game's folder in front.
    private func shortName(_ path: String) -> String {
        let folder = entry.folderPath
        guard path.hasPrefix(folder + "\\") else { return path }
        return String(path.dropFirst(folder.count + 1))
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem {
            Menu("More", systemImage: "ellipsis.circle") {
                Button("Show in Finder") { Finder.showFiles(of: entry) }
                Button("Show Logs") { model.openLogs(LogTarget(entry), openWindow) }
                Button("Snapshots…") { model.showSnapshots(of: entry.bottle.id) }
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
    let change: (DesktopSize?) -> Void
    @State private var isCustom = false

    private static let sizes = [DesktopSize(width: 1024, height: 768), .standard, DesktopSize(width: 1600, height: 900), DesktopSize(width: 1920, height: 1080), DesktopSize(width: 2560, height: 1440)]
    private enum Choice: Hashable { case size(DesktopSize), game, custom }

    var body: some View {
        Picker("Window size", selection: Binding(get: { choice }, set: choose)) {
            ForEach(Self.sizes, id: \.self) { Text("\(String($0.width)) × \(String($0.height))").tag(Choice.size($0)) }
            Text("Custom…").tag(Choice.custom)
            Divider()
            Text("Let the game decide").tag(Choice.game)
        }
        if choice == .custom, let desktop {
            CommitField(title: "Width", prompt: "1280", value: String(desktop.width)) { resize(width: Int($0)) }
            CommitField(title: "Height", prompt: "720", value: String(desktop.height)) { resize(height: Int($0)) }
        }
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
