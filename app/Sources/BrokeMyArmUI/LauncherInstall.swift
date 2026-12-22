import BrokeMyArmCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// What the person chose on the sheet that installs a launcher.
@MainActor @Observable
public final class LauncherInstallModel: Identifiable {
    public var recipe: LauncherRecipe {
        didSet { if recipe != oldValue { folder = suggestedGamesFolder(for: recipe); installer = nil } }
    }
    public var installer: URL?
    public var usesGamesFolder = true
    public var folder: URL
    public var engine: String?
    @ObservationIgnored private let model: AppModel

    init(recipe: LauncherRecipe, installer: URL?, model: AppModel) {
        self.recipe = recipe
        self.installer = installer
        self.model = model
        folder = suggestedGamesFolder(for: recipe)
        engine = model.engines.first(where: \.showsLaunchers)?.id ?? model.engines.first?.id
    }

    /// Something that stops the installation, or nil.
    var problem: String? {
        if model.engines.isEmpty { return "No engine is installed. Install one on the All Games page first." }
        guard let installer else { return "Choose the installer that you downloaded." }
        let type = installer.pathExtension.lowercased()
        return type == "exe" || type == "msi" ? nil : "That isn't an installer. It should be a .exe or .msi file."
    }

    /// Something to know before going on.
    var warnings: [String] {
        var result: [String] = []
        if let installer, !recipe.installer.matches(installer) {
            result.append("The file isn't called like \(recipe.name)'s installer (\(recipe.installer.fileNames.joined(separator: ", "))). Make sure it's from the official page.")
        }
        if let caution = model.launcherCaution(engine: model.engines.first { $0.id == engine }) { result.append(caution) }
        return result
    }

    public func install() {
        guard problem == nil, let installer else { return }
        model.install(NewInstallation(name: model.freeName(recipe.name), installer: installer, engine: engine, isSandboxed: false,
                                      launcher: recipe, folder: usesGamesFolder ? folder : nil), icon: nil)
    }
}

/// Install a launcher in three steps.
public struct LauncherInstallSheet: View {
    @Bindable var sheet: LauncherInstallModel
    let model: AppModel
    @Environment(\.dismiss) private var dismiss

    public init(sheet: LauncherInstallModel, model: AppModel) {
        self.sheet = sheet
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("Launcher", selection: $sheet.recipe) {
                        ForEach(model.workspace.recipes.launchers) { Text($0.name).tag($0) }
                    }
                } header: {
                    Text("Install a Launcher")
                }
                Section("1. Download the installer") {
                    Text("Get it from the official page of \(sheet.recipe.name). BrokeMyArm doesn't download it for you.")
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open the Official Page") { model.openDownloadPage(sheet.recipe) }
                }
                Section("2. Choose the file you downloaded") {
                    LabeledContent("Installer", value: sheet.installer?.lastPathComponent ?? "None yet")
                    Button("Choose Installer…") { chooseInstaller() }
                }
                Section("3. Choose where games go") {
                    Toggle("Give it a games folder of its own, as drive D:", isOn: $sheet.usesGamesFolder)
                    if sheet.usesGamesFolder {
                        LabeledContent("Folder", value: sheet.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        Button("Choose Folder…") { chooseFolder() }
                        FootNote(text: "In \(sheet.recipe.name), choose drive D: when it asks where to install a game.")
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            Divider()
            // Outside the form, so that nobody has to scroll to read it.
            VStack(spacing: 6) {
                FootNote(text: "\(sheet.recipe.name) needs the internet, so it runs without the sandbox. It, and every game it installs, can use the internet and read, change and delete every file you can, not only its games. Only go on if you trust it.", isWarning: true)
                ForEach(sheet.warnings, id: \.self) { FootNote(text: $0, isWarning: true) }
                if let problem = sheet.problem, sheet.installer != nil || model.engines.isEmpty { FootNote(text: problem, isWarning: true) }
            }
            .padding([.horizontal, .top], 20)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Install Without the Sandbox") {
                    sheet.install()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(sheet.problem != nil)
            }
            .padding(20)
        }
        .frame(width: 560, height: 680)
    }

    private func chooseInstaller() {
        let panel = NSOpenPanel()
        panel.message = "Choose the \(sheet.recipe.name) installer that you downloaded."
        panel.prompt = "Choose"
        panel.allowedContentTypes = ["exe", "msi"].compactMap { UTType(filenameExtension: $0) }
        panel.begin { response in if response == .OK, let url = panel.url { sheet.installer = url } }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.message = "Choose a folder for \(sheet.recipe.name)'s games."
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.begin { response in if response == .OK, let url = panel.url { sheet.folder = url } }
    }
}
