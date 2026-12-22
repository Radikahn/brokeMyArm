import BrokeMyArmCore
import SwiftUI

/// A program that can use `bma mcp`, and what to tell it.
public enum AssistantClient: String, CaseIterable, Identifiable, Sendable {
    case claudeCode = "Claude Code", claudeDesktop = "Claude Desktop", cursor = "Cursor", vsCode = "VS Code", codex = "Codex", other = "Other"

    public var id: Self { self }

    var instructions: String {
        switch self {
        case .claudeCode: "Run this in Terminal. Then start claude there and ask it to play a game."
        case .claudeDesktop: "In Claude, open Settings > Developer > Edit Config, add this to the file and restart Claude."
        case .cursor: "Add this to ~/.cursor/mcp.json."
        case .vsCode: "Run MCP: Open User Configuration and add this to the file."
        case .codex: "Run this in Terminal. Then start codex there and ask it to play a game."
        case .other: "Add a server that runs this command and talks over standard input and output."
        }
    }

    /// - Parameter path: Where `bma` is.
    func text(path: String) -> String {
        func shell(_ text: String) -> String { "'" + text.replacing("'", with: "'\\''") + "'" }
        func json(_ top: String, _ server: [String: Any]) -> String {
            let data = try! JSONSerialization.data(withJSONObject: [top: ["brokemyarm": server]], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            return String(decoding: data, as: UTF8.self)
        }
        return switch self {
        case .claudeCode: "claude mcp add --scope user brokemyarm -- \(shell(path)) mcp"
        case .claudeDesktop, .cursor: json("mcpServers", ["command": path, "args": ["mcp"]])
        case .vsCode: json("servers", ["type": "stdio", "command": path, "args": ["mcp"]])
        case .codex: "codex mcp add brokemyarm -- \(shell(path)) mcp"
        case .other: "\(shell(path)) mcp"
        }
    }
}

/// The Settings window.
public struct SettingsView: View {
    enum Page { case assistants, engines }

    @Bindable var model: AppModel
    let tool: URL?
    @State private var client = AssistantClient.claudeCode
    @State private var copied = false

    /// - Parameter tool: The `bma` to tell assistants about. The default is the one in the app.
    public init(model: AppModel, tool: URL? = Bundle.main.executableURL?.deletingLastPathComponent().appending(path: "bma")) {
        self.model = model
        self.tool = tool.flatMap { FileManager.default.isExecutableFile(atPath: $0.path) ? $0 : nil }
    }

    public var body: some View {
        TabView(selection: $model.settingsTab) {
            Tab("Assistants", systemImage: "sparkles", value: .assistants) { assistants }
            Tab("Engines", systemImage: "shippingbox", value: .engines) { EnginesSettings(model: model) }
        }
        .frame(width: 560, height: 500)
    }

    private var assistants: some View {
        Form {
            Section {
                Toggle(isOn: setting(\.isOn)) {
                    Text("Let assistants use BrokeMyArm")
                    Text("An assistant such as Claude can then add, play, change and fix your games.")
                }
                Toggle(isOn: setting(\.asksFirst)) {
                    Text("Ask me before anything risky")
                    Text("Turning a sandbox off, deleting something, or running a program that isn't in the library.")
                }
                .disabled(!model.assistantSettings.isOn)
                if model.assistantSettings.isOn && !model.assistantSettings.asksFirst {
                    Label("Assistants can now delete games and saved games, and let programs reach your files, without asking.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            Section("Connect an assistant") {
                Picker("Assistant", selection: $client) {
                    ForEach(AssistantClient.allCases) { Text($0.rawValue).tag($0) }
                }
                if let tool {
                    Text(client.instructions).font(.callout).foregroundStyle(.secondary)
                    let text = client.text(path: tool.path)
                    Text(verbatim: text).font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    HStack {
                        Button(copied ? "Copied" : "Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                            copied = true
                        }
                        Spacer()
                        Text("Copy again if you move the app.").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("This copy of BrokeMyArm has no bma inside. Build the app with app/build.sh.").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: client) { copied = false }
    }

    private func setting(_ key: WritableKeyPath<AssistantSettings, Bool>) -> Binding<Bool> {
        Binding { model.assistantSettings[keyPath: key] } set: { value in
            var settings = model.assistantSettings
            settings[keyPath: key] = value
            model.setAssistants(settings)
        }
    }
}
