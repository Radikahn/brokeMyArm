import BrokeMyArmCore
import SwiftUI

/// Shows what was found and asks what's needed before a game is copied.
public struct NewGameSheet: View {
    @Bindable var sheet: NewGameModel
    let model: AppModel
    @Environment(\.dismiss) private var dismiss

    public init(sheet: NewGameModel, model: AppModel) {
        self.sheet = sheet
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 0) {
            switch sheet.phase {
            case .scanning:
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Looking through \(sheet.url.lastPathComponent)…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).padding(48)
            case .failed(let message):
                NoteBox(symbol: "exclamationmark.triangle.fill", tint: .orange, title: "This can't be added", message: message) {}.padding(20)
            case .ready:
                header
                if sheet.installer == nil { form } else { installerForm }
            }
            Divider()
            buttons
        }
        .frame(width: 540)
    }

    private var header: some View {
        HStack(spacing: 16) {
            GameIcon(image: sheet.icon, size: 64)
            VStack(alignment: .leading, spacing: 6) {
                TextField("Name", text: $sheet.name).textFieldStyle(.roundedBorder).font(.title3).labelsHidden().accessibilityLabel("Name")
                if let program = sheet.program { ProgramFacts(program: program.program) }
            }
        }
        .padding([.horizontal, .top], 20)
    }

    /// Every program that was found, the likely ones first.
    private func programPicker(_ title: String) -> some View {
        Picker(title, selection: $sheet.programID) {
            ForEach(sheet.likely) { Text($0.relativePath).tag($0.id) }
            if !sheet.unlikely.isEmpty {
                Divider()
                ForEach(sheet.unlikely) { Text($0.relativePath).tag($0.id) }
            }
        }
    }

    private var installerForm: some View {
        Form {
            Section {
                if (sheet.found?.candidates.count ?? 0) > 1 {
                    programPicker("Installer")
                } else {
                    LabeledContent("Installer", value: sheet.installer?.lastPathComponent ?? "")
                }
                if let engine = sheet.engine { LabeledContent("Engine", value: engine.displayName) }
            } footer: {
                SheetFooter("This is an installer. It runs in a new bottle, a separate Windows, and opens its own windows. When it's done, you pick the game it installed.")
            }
            LocationSection(sheet: sheet)
            Section { SandboxChoice(isOn: $sheet.isSandboxed, offNote: "The installer, and everything it installs, can") }
            if let obstacle = sheet.obstacle { Section { FootNote(text: obstacle, isWarning: true) } }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var form: some View {
        Form {
            Section {
                if (sheet.found?.candidates.count ?? 0) > 1 {
                    programPicker("Program to play")
                } else if let program = sheet.program {
                    LabeledContent("Program to play", value: program.relativePath)
                }
                LabeledContent(sheet.location == .inPlace ? "Found in" : "Copied from") {
                    let path = sheet.found.map { ($0.source.path as NSString).abbreviatingWithTildeInPath } ?? ""
                    Text(path).lineLimit(1).truncationMode(.middle).help(path)
                }
                if let estimate = sheet.estimate, sheet.location == .bottle { LabeledContent("Size") { SizeText(estimate: estimate) } }
            }
            LocationSection(sheet: sheet)
            Section {
                Picker("Graphics method", selection: $sheet.method) { MethodOptions(advice: sheet.advice) }
                if let advice = sheet.advice {
                    MethodReason(choice: sheet.method, advice: advice)
                }
                if let engine = sheet.engine {
                    LabeledContent("Engine", value: engine.displayName)
                    if let program = sheet.program, let caution = engine.caution(for: program.program.bitness) { FootNote(text: caution, isWarning: true) }
                }
                if !sheet.bottles.isEmpty {
                    Picker("Bottle", selection: $sheet.bottle) {
                        Text("New bottle (recommended)").tag(Bottle.ID?.none)
                        Divider()
                        ForEach(sheet.bottles) { Text($0.name).tag(Bottle.ID?.some($0.id)) }
                    }
                }
            } footer: {
                SheetFooter(sheet.bottle == nil ? "The game gets its own bottle, a separate Windows." : "The game shares this bottle's Windows, engine and sandbox setting.")
            }
            if sheet.bottle == nil { Section { SandboxChoice(isOn: $sheet.isSandboxed, offNote: "Everything in this bottle can") } }
            if let obstacle = sheet.obstacle { Section { FootNote(text: obstacle, isWarning: true) } }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var buttons: some View {
        HStack {
            Spacer()
            Button(sheet.phase.isFailed ? "Close" : "Cancel", role: .cancel) {
                sheet.cancel()
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            if !sheet.phase.isFailed {
                Button(sheet.installer == nil ? "Add Game" : "Install") {
                    if let new = sheet.installation {
                        dismiss()
                        model.install(new, icon: sheet.icon)
                    } else if let new = sheet.result {
                        dismiss()
                        model.add(new, icon: sheet.icon)
                    }
                }
                .keyboardShortcut(.defaultAction).disabled(!sheet.canAdd)
            }
        }
        .padding(16)
    }
}

private struct SheetFooter: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The switch for a new bottle. Nothing has run in it yet, so a warning is enough here.
struct SandboxChoice: View {
    @Binding var isOn: Bool
    /// The start of the sentence that says what happens without it.
    let offNote: String

    var body: some View {
        Toggle(isOn: $isOn) {
            Text("Run in the sandbox")
            Text("No internet, and no access to your files. Turn it off for launchers such as Steam, and for anything else that needs the internet.")
        }
        if !isOn { FootNote(text: "\(offNote) use the internet, and read, change and delete every file you can, not only the game's. Only do this if you trust it.", isWarning: true) }
    }
}

extension NewGameModel.Phase {
    var isFailed: Bool { if case .failed = self { true } else { false } }
}

private struct SizeText: View {
    let estimate: CopyEstimate

    var body: some View {
        let size = estimate.size.formatted(.byteCount(style: .file))
        Text(estimate.isClone ? "\(size), copied instantly without using more space" : "\(size) to copy, \(estimate.available.formatted(.byteCount(style: .file))) free")
    }
}

/// What kind of program it is: "32-bit · DirectX 11".
struct ProgramFacts: View {
    let program: WindowsProgram

    var body: some View { Text(Self.text(program)).foregroundStyle(.secondary) }

    static func text(_ program: WindowsProgram) -> String {
        var parts = [program.bitness.description]
        if let version = program.directXVersions.first {
            parts.append(GraphicsAPI.directX(version).description)
        } else if let other = program.graphics?.first {
            parts.append(other.description)
        } else {
            parts.append("DirectX version unknown")
        }
        return parts.joined(separator: " · ")
    }
}

/// The entries of a method menu, with the ones that can't work turned off.
struct MethodOptions: View {
    let advice: MethodAdvice?

    var body: some View {
        Text(advice?.recommended.map { "Automatic (\($0.name))" } ?? "Automatic").tag(MethodChoice.automatic)
        Divider()
        ForEach(advice?.assessments ?? MethodAdvice(program: nil, engine: nil).assessments) { assessment in
            Text(assessment.method.name).tag(MethodChoice.method(assessment.id)).selectionDisabled(!assessment.canBeForced)
        }
    }
}

/// Why the chosen method is or isn't a good idea.
struct MethodReason: View {
    let choice: MethodChoice
    let advice: MethodAdvice

    var body: some View {
        switch choice {
        case .automatic: FootNote(text: advice.explanation, isWarning: advice.recommended == nil)
        case .method(let id):
            let problems = advice[id].problems.map(\.message).joined(separator: " ")
            FootNote(text: problems.isEmpty ? advice[id].method.summary : problems, isWarning: !problems.isEmpty)
        }
    }
}

struct FootNote: View {
    let text: String
    var isWarning = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if isWarning { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Warning") }
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .foregroundStyle(isWarning ? .primary : .secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
