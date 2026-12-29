import BrokeMyArmCore
import SwiftUI

/// A bottle with an installer: wait for it, then pick the game it installed.
struct InstallationPage: View {
    let bottle: Bottle
    let model: AppModel
    @State private var asksToDelete = false
    @State private var asksForAccess = false
    @State private var chosen: InstalledProgram.ID?
    @State private var name: String
    @Environment(\.openWindow) private var openWindow

    init(bottle: Bottle, model: AppModel) {
        self.bottle = bottle
        self.model = model
        _name = State(initialValue: bottle.name)
    }

    private var isRunning: Bool { model.isInstalling(bottle.id) }
    private var found: [InstalledProgram]? { model.installed[bottle.id] }
    private var pick: InstalledProgram? { found?.first { $0.id == chosen } ?? found?.first }

    var body: some View {
        CenteredPage {
            VStack(spacing: 18) {
                GameIcon(image: pick.flatMap { model.icons.icon(for: $0.program.url) }, size: 96)
                Text(bottle.name).font(.title.weight(.semibold)).multilineTextAlignment(.center)
                if isRunning {
                    running
                } else if let found {
                    if found.isEmpty { nothing } else { choice(found) }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(40)
        }
        .navigationTitle(bottle.name)
        .navigationSubtitle(isRunning ? "Installing" : "")
        .task(id: isRunning) {
            await model.findInstalled(bottle.id)
            // "setup.exe" didn't tell what it installs, but the game does.
            if name.hasPrefix("New Game"), let pick { name = pick.name }
        }
        .confirmationDialog("Delete \(bottle.name)?", isPresented: $asksToDelete) {
            Button("Delete", role: .destructive) { Task { await model.cancelInstallation(bottle.id) } }
        } message: {
            Text("This stops the installer and deletes the bottle with everything it installed. The installer itself isn't touched.")
        }
        .confirmationDialog("What may the installer reach?", isPresented: $asksForAccess) {
            if bottle.settings.sandboxLevel < .withInternet { Button("Allow the Internet") { Task { await model.repeatInstaller(bottle.id, sandbox: .withInternet) } } }
            Button("Turn Off the Sandbox", role: .destructive) { Task { await model.repeatInstaller(bottle.id, sandbox: .off) } }
        } message: {
            Text((bottle.settings.sandboxLevel < .withInternet ? "With the internet: \(SandboxLevel.withInternet.reach)\n\n" : "") + "Without the sandbox: \(SandboxLevel.off.reach)\n\nIt lasts, for everything in this bottle. Only do this if you trust it.")
        }
    }

    private var running: some View {
        VStack(spacing: 14) {
            ProgressView().progressViewStyle(.linear).frame(width: 320)
            Text("The installer is running in its own window. Follow its steps, then close it.\nIf it offers to start the game, say no: you can play it from here afterwards.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Button("Cancel…") { asksToDelete = true }
        }
        .frame(maxWidth: 480)
    }

    private var nothing: some View {
        let report = model.installerReports[bottle.id]
        return NoteBox(symbol: "exclamationmark.triangle.fill", tint: .orange, title: report?.title ?? "No game was installed",
                       message: report?.message ?? "The installer ended without leaving a program behind. It may have been cancelled." + (bottle.settings.sandboxLevel < .withInternet ? " Or it needs the internet, which it can't use in the sandbox." : "")) {
            Button("Run Again") { Task { await model.repeatInstaller(bottle.id) } }
            if bottle.settings.sandbox { Button("Run With More Access…") { asksForAccess = true } }
            Button("Show Log") { model.openLogs(LogTarget(bottle), openWindow) }
            Button("Delete…") { asksToDelete = true }
        }
        .frame(maxWidth: 520)
    }

    private func choice(_ found: [InstalledProgram]) -> some View {
        VStack(spacing: 14) {
            Text("The installer is done. Is this the game?").foregroundStyle(.secondary)
            Form {
                TextField("Name", text: $name)
                Picker("Program to play", selection: Binding { pick?.id ?? "" } set: { chosen = $0 }) {
                    ForEach(found) { Text(shortName($0)).tag($0.id) }
                }
                if let pick { LabeledContent("Kind", value: ProgramFacts.text(pick.program)) }
            }
            .formStyle(.grouped).scrollDisabled(true).scrollContentBackground(.hidden).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button("Delete…") { asksToDelete = true }
                Button("Run Installer Again") { Task { await model.repeatInstaller(bottle.id) } }
                Button("Add Game") { if let pick { Task { await model.finishInstallation(bottle.id, with: pick, name: name) } } }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .frame(maxWidth: 520)
    }

    /// Without the folder that everything gets installed in.
    private func shortName(_ program: InstalledProgram) -> String {
        for folder in [#"C:\Program Files\"#, #"C:\Program Files (x86)\"#] where program.path.hasPrefix(folder) { return String(program.path.dropFirst(folder.count)) }
        return program.path
    }
}
