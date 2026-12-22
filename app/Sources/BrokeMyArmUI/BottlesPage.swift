import BrokeMyArmCore
import SwiftUI

/// Every bottle: what's in it, and creating, renaming, copying and deleting them.
struct BottlesPage: View {
    let model: AppModel
    @State private var sizes: [Bottle.ID: Int64] = [:]
    @State private var sheet: NameSheet.Purpose?

    var body: some View {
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
            ToolbarItem { Button("New Bottle", systemImage: "waterbottle") { sheet = .create }.help("Make an empty bottle").disabled(model.engines.isEmpty) }
        }
        .sheet(item: $sheet) { NameSheet(purpose: $0, model: model) }
        // Again when a program ends, because it may have written a lot.
        .task(id: measured) { await measure() }
    }

    private var count: Int { model.bottles.count + model.damaged.count }

    private var empty: some View {
        CenteredPage {
            VStack(spacing: 14) {
                Image(systemName: "waterbottle").font(.system(size: 56, weight: .light)).foregroundStyle(.secondary).accessibilityHidden(true)
                Text("No bottles yet").font(.title.weight(.semibold))
                Text("A bottle is a separate Windows. Adding a game makes one for it.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Button("New Bottle…") { sheet = .create }.controlSize(.large).padding(.top, 4).disabled(model.engines.isEmpty)
            }
            .padding(40)
        }
    }

    private var list: some View {
        Form {
            ForEach(model.damaged) { damaged in
                Section { DamagedRow(damaged: damaged, size: sizes[damaged.id], model: model) }
            }
            ForEach(model.bottles) { bottle in
                Section { BottleRow(bottle: bottle, size: sizes[bottle.id], model: model) { sheet = $0 } }
            }
        }
        .formStyle(.grouped)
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
    let ask: (NameSheet.Purpose) -> Void
    @State private var asksToDelete = false
    @State private var asksToStop = false

    private var isRunning: Bool { model.isBottleRunning(bottle.id) }
    private var isInstallation: Bool { bottle.settings.installation != nil }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(bottle.name).font(.headline)
                if isRunning { Label("Running", systemImage: "circle.fill").foregroundStyle(.green).font(.subheadline).imageScale(.small) }
            }
            Spacer()
            if isRunning { Button("Stop…") { asksToStop = true }.accessibilityLabel("Stop everything in \(bottle.name)") }
            Button("Rename…") { ask(.rename(bottle)) }.accessibilityLabel("Rename \(bottle.name)")
            Button("Duplicate…") { ask(.duplicate(bottle)) }
                .disabled(isRunning || isInstallation)
                .help(isRunning ? "Stop it first" : isInstallation ? "Finish the installation first" : "Make a copy with everything in it")
                .accessibilityLabel("Duplicate \(bottle.name)")
            Button("Delete…", role: .destructive) { asksToDelete = true }
                .disabled(isRunning && !isInstallation)
                .help(isRunning && !isInstallation ? "Stop it first" : "Delete the bottle and everything in it")
                .accessibilityLabel("Delete \(bottle.name)")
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
        LabeledContent("Games") {
            if bottle.settings.games.isEmpty {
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
        LabeledContent("Sandbox", value: bottle.settings.sandbox ? "On" : "Off: programs can reach your files and the internet")
        LabeledContent("Size on disk", value: sizeText(size))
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
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label("Damaged bottle", systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(.orange)
            Spacer()
            Button("Show in Finder") { Finder.reveal(damaged.paths.settings) }
            Button("Delete…", role: .destructive) { asksToDelete = true }.accessibilityLabel("Delete the damaged bottle")
        }
        .confirmationDialog("Delete the damaged bottle?", isPresented: $asksToDelete) {
            Button("Delete Bottle", role: .destructive) { Task { await model.deleteBottle(damaged.id) } }
        } message: {
            Text("This deletes everything in the bottle, including any games and saved games that are still in it. It can't be undone. To rescue files first, use Show in Finder.")
        }
        Text(damaged.error.description).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        LabeledContent("Size on disk", value: sizeText(size))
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
    @State private var isSandboxed = true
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
                if case .create = purpose { Section { SandboxChoice(isOn: $isSandboxed, offNote: "Everything in this bottle can") } }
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
        case .create: model.create(NewBottle(name: name, engine: engine, isSandboxed: isSandboxed))
        case .rename(let bottle): Task { await model.rename(bottle.id, to: name) }
        case .duplicate(let bottle): model.duplicate(bottle, as: name)
        }
        dismiss()
    }
}
