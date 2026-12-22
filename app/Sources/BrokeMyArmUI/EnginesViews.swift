import BrokeMyArmCore
import SwiftUI

/// How far an installation is, with a way to stop it.
struct EngineInstallProgress: View {
    let model: AppModel
    let installation: EnginesModel.Installation

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                if case .downloading(let copy) = installation.progress {
                    ProgressView(value: copy.fraction)
                    Text("Downloading \(copy.copied.formatted(.byteCount(style: .file))) of \(copy.total.formatted(.byteCount(style: .file)))")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ProgressView().progressViewStyle(.linear)
                    Text(installation.progress.message).font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 260)
            Button("Cancel") { model.cancelEngineInstall() }
        }
    }
}

/// The library before there is an engine or a game.
struct FirstEngine: View {
    let model: AppModel

    var body: some View {
        let installation = model.engineList.installation
        VStack(spacing: 24) {
            EmptyPage(symbol: "shippingbox", title: installation == nil ? "Install an engine" : "Installing the engine",
                      message: "An engine is what runs Windows games on your Mac.\nOnce it's here, you can add your first game.") {
                if let installation {
                    EngineInstallProgress(model: model, installation: installation)
                } else {
                    Button { model.installEngine() } label: { Text("Install Engine").frame(minWidth: 110) }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                }
            }
            if installation == nil, let size = model.engineList.recommended?.sizes {
                Text("\(size). Settings > Engines has others.").font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(40)
        .task { await model.loadEngineList() }
    }
}

/// Above the games in the library while there is no engine.
struct MissingEngine: View {
    let model: AppModel

    var body: some View {
        let installation = model.engineList.installation
        NoteBox(symbol: "shippingbox", tint: .orange, title: installation == nil ? "No engine is installed" : "Installing the engine",
                message: "Your games need an engine to run." + (installation == nil ? model.engineList.recommended.map { " \($0.sizes)." } ?? "" : "")) {
            if let installation {
                EngineInstallProgress(model: model, installation: installation)
            } else {
                Button("Install Engine") { model.installEngine() }.buttonStyle(.borderedProminent)
            }
        }
        .task { await model.loadEngineList() }
    }
}

private extension ReadyMadeEngine {
    var sizes: String { "\(downloadSize.formatted(.byteCount(style: .file))) to download, \(installedSize.formatted(.byteCount(style: .file))) on the disk" }
}

/// The Engines tab of the Settings window.
public struct EnginesSettings: View {
    let model: AppModel
    @State private var doomed: InstalledEngine?

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        Form {
            Section {
                if model.engineList.installed.isEmpty { Text("No engine is installed.").foregroundStyle(.secondary) }
                ForEach(model.engineList.installed) { item in
                    row(EngineNames.name(of: item.engine, among: model.engines), purpose: item.engine.purpose, details: details(item)) {
                        Button("Remove…") { doomed = item }
                            .disabled(!item.bottles.isEmpty)
                            .help(item.bottles.isEmpty ? "Delete this engine" : "A bottle uses it")
                            .accessibilityLabel("Remove \(item.engine.id)")
                    }
                }
            } header: {
                Text("Installed")
            } footer: {
                if model.engineList.installed.count > 1 {
                    FootNote(text: "You don't have to choose. A new game or launcher gets the engine that suits it best, and you can change that on its page.")
                        .multilineTextAlignment(.leading)
                }
            }
            if let installation = model.engineList.installation {
                Section("Installing \(installation.engine.displayName)") {
                    EngineInstallProgress(model: model, installation: installation)
                }
            }
            if !model.engineList.missing.isEmpty {
                Section("Can be installed") {
                    ForEach(model.engineList.missing) { engine in
                        row(engine.displayName, purpose: engine.purpose,
                            details: engine.sizes) {
                            Button("Install") { model.installEngine(engine.id) }
                                .disabled(model.engineList.installation != nil)
                                .accessibilityLabel("Install \(engine.displayName)")
                        }
                    }
                }
            }
            Section {
                FootNote(text: "Our own build from source can do the most, but isn't published yet. To make it, run engine/build.sh from the project's folder.")
            }
        }
        .formStyle(.grouped)
        .task { await model.loadEngineList() }
        .confirmationDialog("Remove \(doomed?.engine.displayName ?? "")?", isPresented: Binding { doomed != nil } set: { if !$0 { doomed = nil } }, presenting: doomed) { item in
            Button("Remove Engine", role: .destructive) { Task { await model.removeEngine(item.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("Its files are deleted\(item.size.map { ", which frees \($0.formatted(.byteCount(style: .file)))" } ?? ""). Installing it again means downloading or building it again.")
        }
    }

    private func details(_ item: InstalledEngine) -> String {
        var parts = [item.size.map { $0.formatted(.byteCount(style: .file)) }, item.engine.bitness.sorted().map(\.description).joined(separator: " and ") + " programs"]
        parts += item.engine.abilities
        parts.append(item.bottles.isEmpty ? "not used" : "used by " + item.bottles.joined(separator: ", "))
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    private func row(_ name: String, purpose: String?, details: String, @ViewBuilder button: () -> some View) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                if let purpose { Text(purpose).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                Text(details).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            button()
        }
    }
}
