import BrokeMyArmCore
import SwiftUI

/// Settings of the game itself that matter here, such as one that breaks the sound.
/// They come from the game's recipe.
struct GameSettingsSection: View {
    let recipe: GameRecipe
    let entry: GameEntry
    let model: AppModel

    private var details: GameDetails? { model.details[entry.id] }
    private var isActive: Bool { model.state(of: entry).isActive }

    var body: some View {
        Section {
            if let settings = details?.settings {
                ForEach(recipe.settings) { setting in
                    GameSettingRow(setting: setting, value: settings.value(of: setting)) { model.setGameSetting(setting, to: $0, for: entry.id) }
                }
                .disabled(isActive)
            } else if let problem = details?.settingsProblem {
                FootNote(text: problem, isWarning: true)
            }
        } header: {
            Text("In-game settings")
        } footer: {
            if isActive {
                Text("Change these in the game while it runs, or here after it ends.").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct GameSettingRow: View {
    let setting: GameRecipe.Setting
    /// Nil when the game hasn't written it.
    let value: String?
    let change: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if setting.isSwitch, value == nil || setting.values.contains(where: { $0.value == value }) {
                Toggle(isOn: Binding { value == setting.values[1].value } set: { change(setting.values[$0 ? 1 : 0].value) }) {
                    Text(setting.label)
                    Text(setting.explanation)
                }
            } else {
                Picker(selection: Binding { value ?? "" } set: { if $0 != value ?? "" { change($0) } }) {
                    if !setting.values.contains(where: { $0.value == value }) { Text(value ?? "Not set").tag(value ?? "") }
                    ForEach(setting.values, id: \.value) { Text($0.label).tag($0.value) }
                } label: {
                    Text(setting.label)
                    Text(setting.explanation)
                }
            }
            if let recommended = setting.recommended, let value, value != recommended {
                FootNote(text: "Recommended: \(setting.label(of: recommended))", isWarning: true)
            }
        }
    }
}
