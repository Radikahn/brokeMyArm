import BrokeMyArmCore
import SwiftUI

/// Every bottle: what's in it, and creating, renaming, copying and deleting them. A
/// bottle is one short row, and a click on it shows the rest.
public struct BottlesPage: View {
    let model: AppModel
    @State private var sizes: [Bottle.ID: Int64] = [:]
    @State private var sheet: NameSheet.Purpose?
    @State private var expanded: Set<Bottle.ID>

    /// - Parameter expanded: The bottles whose details show from the start.
    public init(model: AppModel, expanded: Set<Bottle.ID> = []) {
        self.model = model
        _expanded = State(initialValue: expanded)
    }

    public var body: some View {
        Group {
            if !model.hasLoaded {
                Color.clear
            } else if model.bottles.isEmpty && model.damaged.isEmpty {
                empty
            } else {
                list
            }
        }
        .navigationTitle("Bottles")
        .navigationSubtitle(count == 0 ? "" : count == 1 ? "1 bottle" : "\(count) bottles")
        .toolbar {
            ToolbarItem {
                // With its name, because the plus next to it adds a game.
                Button("New Bottle", systemImage: "waterbottle") { sheet = .create }
                    .labelStyle(.titleAndIcon).help("Make an empty bottle").disabled(model.engines.isEmpty)
            }
        }
        .sheet(item: $sheet) { NameSheet(purpose: $0, model: model) }
        // Again when a program ends, because it may have written a lot.
        .task(id: measured) { await measure() }
    }

    private var count: Int { model.bottles.count + model.damaged.count }

    private var empty: some View {
        CenteredPage {
            EmptyPage(symbol: "waterbottle", title: "No bottles yet", message: "A bottle is a separate Windows. Adding a game makes one for it.") {
                Button("New Bottle…") { sheet = .create }.controlSize(.large).disabled(model.engines.isEmpty)
            }
            .padding(40)
        }
    }

    private var list: some View {
        Form {
            if !model.damaged.isEmpty {
                Section { ForEach(model.damaged) { DamagedRow(damaged: $0, size: sizes[$0.id], model: model) } }
            }
            if !model.bottles.isEmpty {
                Section {
                    ForEach(model.bottles) { bottle in
                        BottleRow(bottle: bottle, size: sizes[bottle.id], model: model, isExpanded: isExpanded(bottle.id)) { sheet = $0 }
                    }
                } footer: {
                    FootNote(text: "A bottle is a separate Windows. What happens in one doesn't change the others.")
                }
            }
        }
        .formStyle(.grouped)
    }

    private func isExpanded(_ id: Bottle.ID) -> Binding<Bool> {
        Binding { expanded.contains(id) } set: { isOn in withAnimation(.snappy(duration: 0.2)) { if isOn { expanded.insert(id) } else { expanded.remove(id) } } }
    }

    private var measured: [String] {
        model.bottles.map { "\($0.id) \(model.isBottleRunning($0.id))" } + model.damaged.map(\.id.description)
    }

    private func measure() async {
        let store = model.workspace.bottles
        for id in model.bottles.map(\.id) + model.damaged.map(\.id) {
            guard let size = try? await store.size(of: id) else { continue }
            if Task.isCancelled { return }
            sizes[id] = size
        }
    }
}

private func sizeText(_ size: Int64?) -> String { size.map { $0.formatted(.byteCount(style: .file)) } ?? "Measuring…" }

private struct BottleRow: View {
    let bottle: Bottle
    let size: Int64?
    let model: AppModel
    @Binding var isExpanded: Bool
    let ask: (NameSheet.Purpose) -> Void
    @State private var asksToDelete = false
    @State private var asksToStop = false

    private var isRunning: Bool { model.isBottleRunning(bottle.id) }
    private var isInstallation: Bool { bottle.settings.installation != nil }

    private var launcher: LauncherStatus? { model.launcher(bottle.id) }
    private var games: [GameEntry] { model.games.filter { $0.bottle.id == bottle.id } }

    var body: some View {
        HStack(spacing: 10) {
            Button { isExpanded.toggle() } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0)).accessibilityHidden(true)
                    icon
                    VStack(alignment: .leading, spacing: 2) {
                        Text(bottle.name).lineLimit(1)
                        HStack(spacing: 4) {
                            if isRunning { StatusLabel.running } else if model.engine(for: bottle) == nil { StatusLabel.problem("Its engine is missing") }
                            Text((isRunning || model.engine(for: bottle) == nil ? "· " : "") + contents).foregroundStyle(.secondary)
                        }
                        .font(.callout).lineLimit(1)
                    }
                    Spacer(minLength: 12)
                    Text(sizeText(size)).foregroundStyle(.secondary).monospacedDigit().help("Size on disk")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Details of \(bottle.name)")
            .accessibilityValue((isExpanded ? "Expanded" : "Collapsed") + ", \(isRunning ? "running, " : "")\(contents), \(sizeText(size))")
            if isRunning { Button("Stop…") { asksToStop = true }.accessibilityLabel("Stop everything in \(bottle.name)") }
        }
        .contextMenu {
            Button("Rename…") { ask(.rename(bottle)) }
            Button("Duplicate…") { ask(.duplicate(bottle)) }.disabled(!canDuplicate)
            Divider()
            Button("Delete…", role: .destructive) { asksToDelete = true }.disabled(!canDelete)
        }
        .confirmationDialog("Delete \(bottle.name)?", isPresented: $asksToDelete) {
            Button("Delete Bottle", role: .destructive) { Task { await model.deleteBottle(bottle.id) } }
        } message: {
            Text(deletion)
        }
        .confirmationDialog("Stop everything in \(bottle.name)?", isPresented: $asksToStop) {
            Button("Stop", role: .destructive) { Task { await model.stop(bottle.id) } }
        } message: {
            Text("This force quits every program in the bottle. Progress you haven't saved is lost.")
        }
        // Under the name, so that it's clear what they belong to.
        if isExpanded { Group { details }.padding(.leading, 60) }
    }

    private var canDuplicate: Bool { !isRunning && !isInstallation }
    private var canDelete: Bool { !isRunning || isInstallation }

    @ViewBuilder private var icon: some View {
        if let launcher {
            GameIcon(image: model.icons.icon(for: launcher), size: 32, symbol: "shippingbox.fill")
        } else {
            GameIcon(image: games.first.flatMap { model.icons.icon(for: $0.programURL) }, size: 32, symbol: "waterbottle.fill")
        }
    }

    /// What's in it, in a few words. A game with the bottle's own name isn't repeated.
    private var contents: String {
        if let launcher {
            let count = launcher.library.games.count
            return count == 0 ? "Launcher" : count == 1 ? "Launcher with 1 game" : "Launcher with \(count) games"
        }
        let names = bottle.settings.games.map(\.name)
        if names.isEmpty { return isInstallation ? "Waiting for an installer" : "Empty" }
        return names == [bottle.name] ? "1 game" : names.formatted(.list(type: .and))
    }

    @ViewBuilder private var details: some View {
        LabeledContent(launcher == nil ? "Games" : "Launcher") {
            if let launcher {
                Button(launcher.recipe.name) { model.selection = .launcher(bottle.id) }
                    .buttonStyle(.link).accessibilityHint("Shows the launcher's page")
            } else if bottle.settings.games.isEmpty {
                Text(isInstallation ? "Waiting for an installer" : "None").foregroundStyle(.secondary)
            } else {
                VStack(alignment: .trailing, spacing: 2) {
                    ForEach(bottle.settings.games) { game in
                        Button(game.name) { model.selection = .game(GameRef(bottle: bottle.id, game: game.id)) }
                            .buttonStyle(.link).accessibilityHint("Shows the game's page")
                    }
                }
            }
        }
        LabeledContent("Engine", value: model.engine(for: bottle)?.displayName ?? "Missing: \(bottle.settings.engine ?? "none installed")")
        LabeledContent("Access", value: bottle.settings.sandboxLevel.name + (bottle.settings.ports.map { ", and UDP \($0.text) on this Mac" } ?? ""))
            .help(bottle.settings.sandboxLevel.reach)
        HStack {
            Button("Rename…") { ask(.rename(bottle)) }.accessibilityLabel("Rename \(bottle.name)")
            Button("Duplicate…") { ask(.duplicate(bottle)) }
                .disabled(!canDuplicate)
                .help(isRunning ? "Stop it first" : isInstallation ? "Finish the installation first" : "Make a copy with everything in it")
                .accessibilityLabel("Duplicate \(bottle.name)")
            Spacer()
            Button("Delete…", role: .destructive) { asksToDelete = true }
                .disabled(!canDelete)
                .help(canDelete ? "Delete the bottle and everything in it" : "Stop it first")
                .accessibilityLabel("Delete \(bottle.name)")
        }
    }

    /// Exactly what goes, in words.
    private var deletion: String {
        let names = bottle.settings.games.map(\.name)
        let what = names.isEmpty ? "everything that was installed or saved in it"
            : "\(names.formatted(.list(type: .and))), with \(names.count == 1 ? "its" : "their") files, settings and saved games, and everything else in the bottle"
        return "This deletes \(what). It can't be undone. Files outside the bottle, such as the folders or installers you added from, aren't touched."
    }
}

private struct DamagedRow: View {
    let damaged: DamagedBottle
    let size: Int64?
    let model: AppModel
    @State private var asksToDelete = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").font(.title2).foregroundStyle(.orange).frame(width: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Damaged bottle")
                Text(damaged.error.description).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Text(sizeText(size)).foregroundStyle(.secondary).monospacedDigit().help("Size on disk")
            Button("Show in Finder") { Finder.reveal(damaged.paths.settings) }
            Button("Delete…", role: .destructive) { asksToDelete = true }.accessibilityLabel("Delete the damaged bottle")
        }
        .confirmationDialog("Delete the damaged bottle?", isPresented: $asksToDelete) {
            Button("Delete Bottle", role: .destructive) { Task { await model.deleteBottle(damaged.id) } }
        } message: {
            Text("This deletes everything in the bottle, including any games and saved games that are still in it. It can't be undone. To rescue files first, use Show in Finder.")
        }
    }
}

/// Asks for a bottle's name: a new one's, a copy's, or the one to change to.
struct NameSheet: View {
    enum Purpose: Identifiable {
        case create, rename(Bottle), duplicate(Bottle)

        var id: String {
            switch self {
            case .create: "create"
            case .rename(let bottle): "rename \(bottle.id)"
            case .duplicate(let bottle): "duplicate \(bottle.id)"
            }
        }
    }

    let purpose: Purpose
    let model: AppModel
    @State private var name: String
    @State private var engine: String?
    @State private var sandbox = SandboxLevel.on
    @Environment(\.dismiss) private var dismiss

    init(purpose: Purpose, model: AppModel) {
        self.purpose = purpose
        self.model = model
        _engine = State(initialValue: model.engines.first?.id)
        let suggested = switch purpose {
        case .create: model.freeName("New Bottle")
        case .rename(let bottle): bottle.name
        case .duplicate(let bottle): model.freeName("\(bottle.name) copy")
        }
        _name = State(initialValue: suggested)
    }

    private var title: String {
        switch purpose {
        case .create: "New Bottle"
        case .rename(let bottle): "Rename \(bottle.name)"
        case .duplicate(let bottle): "Duplicate \(bottle.name)"
        }
    }

    private var action: String {
        switch purpose {
        case .create: "Create"
        case .rename: "Rename"
        case .duplicate: "Duplicate"
        }
    }

    private var problem: String? {
        let id: Bottle.ID? = if case .rename(let bottle) = purpose { bottle.id } else { nil }
        return model.nameProblem(name, for: id)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $name)
                    if case .create = purpose {
                        Picker("Engine", selection: $engine) {
                            ForEach(model.engines) { Text($0.displayName).tag(String?.some($0.id)) }
                        }
                    }
                } header: {
                    Text(title)
                } footer: {
                    if let problem { FootNote(text: problem, isWarning: true) }
                }
                if case .create = purpose { Section { SandboxChoice(level: $sandbox, engine: model.engines.first { $0.id == engine }) } }
            }
            .formStyle(.grouped)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(action) { finish() }.keyboardShortcut(.defaultAction).disabled(problem != nil)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 460)
    }

    private func finish() {
        switch purpose {
        case .create: model.create(NewBottle(name: name, engine: engine, sandbox: sandbox))
        case .rename(let bottle): Task { await model.rename(bottle.id, to: name) }
        case .duplicate(let bottle): model.duplicate(bottle, as: name)
        }
        dismiss()
    }
}
