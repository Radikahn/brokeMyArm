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
    /// Without the sandbox, until someone has tried a real launcher in it.
    public var sandbox = SandboxLevel.off
    @ObservationIgnored private let model: AppModel

    init(recipe: LauncherRecipe, installer: URL?, model: AppModel) {
        self.recipe = recipe
        self.installer = installer
        self.model = model
        folder = suggestedGamesFolder(for: recipe)
        engine = model.engines.first(where: \.showsLaunchers)?.id ?? model.engines.first?.id
    }

    static let untried = "Nobody has tried a real launcher in the sandbox yet. If something doesn't work, turn the sandbox off on the launcher's page."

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
        let engine = model.engines.first { $0.id == engine }
        if let caution = model.launcherCaution(engine: engine) { result.append(caution) }
        if sandbox == .withInternet, let engine, !engine.checksCertificatesInSandbox { result.append(Engine.certificateCaution) }
        return result
    }

    public func install() {
        guard problem == nil, let installer else { return }
        model.install(NewInstallation(name: model.freeName(recipe.name), installer: installer, engine: engine, sandbox: sandbox,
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

    private var name: String { sheet.recipe.name }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                GameIcon(image: nil, size: 64, symbol: "shippingbox.fill")
                VStack(alignment: .leading, spacing: 4) {
                    Text("Install a Launcher").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text("Sign in to \(name) and play the games you own there.").foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding([.horizontal, .top], 20)
            // All of it has to fit without scrolling, also on a small display.
            Form {
                Section {
                    Picker("Launcher", selection: $sheet.recipe) {
                        ForEach(model.workspace.recipes.launchers) { Text($0.name).tag($0) }
                    }
                }
                Section {
                    LabeledContent {
                        Button("Open Page") { model.openDownloadPage(sheet.recipe) }.accessibilityLabel("Open the official page")
                    } label: {
                        StepLabel(1, "Download the installer", "From the official page of \(name). BrokeMyArm doesn't download it for you.")
                    }
                    LabeledContent {
                        Button("Choose…") { chooseInstaller() }.accessibilityLabel("Choose the installer")
                    } label: {
                        StepLabel(2, "Choose the file you downloaded", sheet.installer?.lastPathComponent ?? "It's probably called \(sheet.recipe.installer.fileNames[0]).", isDone: sheet.installer != nil)
                    }
                    LabeledContent {
                        Picker("Where its games go", selection: $sheet.usesGamesFolder) {
                            Text("In a folder on this Mac").tag(true)
                            Text("Inside its bottle").tag(false)
                        }
                        .labelsHidden().fixedSize()
                    } label: {
                        StepLabel(3, "Choose where its games go", sheet.usesGamesFolder ? "In \(name), pick drive D: when it asks where to install a game." : "They're deleted along with \(name) when you remove it.")
                    }
                    if sheet.usesGamesFolder {
                        LabeledContent("Folder for its games") {
                            HStack {
                                Text((sheet.folder.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).help(sheet.folder.path)
                                Button("Change…") { chooseFolder() }.accessibilityLabel("Change the folder for its games")
                            }
                        }
                    }
                }
                Section {
                    Picker(selection: $sheet.sandbox) {
                        ForEach(SandboxLevel.forLaunchers, id: \.self) { Text($0.name).tag($0) }
                    } label: {
                        Text("What it can reach")
                        Text(sheet.sandbox.reach)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 6) {
                FootNote(text: sheet.sandbox == .off ? "Only go on if you trust \(name) and every game that it installs." : LauncherInstallModel.untried, isWarning: true)
                ForEach(sheet.warnings, id: \.self) { FootNote(text: $0, isWarning: true) }
                if let problem = sheet.problem, sheet.installer != nil || model.engines.isEmpty { FootNote(text: problem, isWarning: true) }
            }
            .padding(.horizontal, 20).padding(.bottom, 16)
            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(sheet.sandbox == .off ? "Install Without the Sandbox" : "Install in the Sandbox") {
                    sheet.install()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(sheet.problem != nil)
            }
            .padding(16)
        }
        .frame(width: 540)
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

/// One step of several: its number, what to do, and a hint or what was chosen.
private struct StepLabel: View {
    let number: Int
    let title: String
    let detail: String
    let isDone: Bool

    init(_ number: Int, _ title: String, _ detail: String, isDone: Bool = false) {
        self.number = number
        self.title = title
        self.detail = detail
        self.isDone = isDone
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: isDone ? "checkmark.circle.fill" : "\(number).circle.fill").font(.title3)
                .foregroundStyle(isDone ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary)).accessibilityLabel(isDone ? "Done" : "Step \(number)")
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension SandboxLevel {
    /// A launcher can't do anything without the internet.
    static let forLaunchers = [withInternet, off]
}
