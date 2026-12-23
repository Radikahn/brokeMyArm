import BrokeMyArmCore
import SwiftUI

/// DLL overrides and environment variables, which belong to the bottle.
struct AdvancedSettings: View {
    let bottle: Bottle
    /// Says who else these settings apply to, after the first sentence. May be empty.
    let sharedWith: String
    let model: AppModel
    @State private var dll = ""
    @State private var load = DLLOverride.nativeThenBuiltin
    @State private var variable = ""
    @State private var value = ""

    private var settings: BottleSettings { bottle.settings }

    var body: some View {
        FootNote(text: "Mods often bring a DLL that Windows has too, such as dinput8 or d3d11. Add it here so that the game loads the mod's own."
            + sharedWith)
        ForEach(settings.dllOverrides.sorted { $0.key < $1.key }, id: \.key) { name, order in
            HStack {
                Text(name + ".dll").monospaced()
                Spacer()
                Picker("Which \(name).dll to load", selection: Binding { order } set: { new in setOverride(name, new) }) { options }.labelsHidden().fixedSize()
                RemoveButton(label: "Remove \(name).dll") { setOverride(name, nil) }
            }
        }
        HStack {
            TextField("DLL name", text: $dll, prompt: Text("DLL, such as d3d11")).labelsHidden().onSubmit(addOverride)
            Picker("Which one to load", selection: $load) { options }.labelsHidden().fixedSize()
            Button("Add", action: addOverride).disabled(dllName.isEmpty).accessibilityLabel("Add DLL")
        }
        ForEach(settings.environment.sorted { $0.key < $1.key }, id: \.key) { key, text in
            HStack {
                Text(key).monospaced().lineLimit(1)
                CommitField(title: "Value of \(key)", prompt: "Empty", value: text) { setVariable(key, $0) }.labelsHidden()
                RemoveButton(label: "Remove \(key)") { setVariable(key, nil) }
            }
        }
        HStack {
            TextField("Environment variable", text: $variable, prompt: Text("Environment variable")).labelsHidden()
            TextField("Value", text: $value, prompt: Text("Value")).labelsHidden().onSubmit(addVariable)
            Button("Add", action: addVariable).disabled(variableName.isEmpty).accessibilityLabel("Add variable")
        }
        Picker("Log detail", selection: Binding { settings.logDetail } set: { new in model.updateBottle(bottle.id) { $0.logDetail = new } }) {
            ForEach(LogDetail.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        FootNote(text: settings.logDetail.explanation, isWarning: settings.logDetail == .detailed)
        FastSyncSetting(bottle: bottle, model: model)
        if bottle.settings.sandbox { FootNote(text: "The sandbox only passes on variables that start with WINE, DXMT_, DXVK_, MTL_, MVK_ or LC_, and LANG and ROSETTA_ADVERTISE_AVX.") }
    }

    private var options: some View {
        ForEach(DLLOverride.allCases, id: \.self) { Text($0.title).tag($0) }
    }

    private var dllName: String {
        let name = dll.trimmingCharacters(in: .whitespaces).lowercased()
        return name.hasSuffix(".dll") ? String(name.dropLast(4)) : name
    }
    private var variableName: String { variable.trimmingCharacters(in: .whitespaces) }

    private func addOverride() {
        guard !dllName.isEmpty else { return }
        setOverride(dllName, load)
        dll = ""
    }

    private func addVariable() {
        guard !variableName.isEmpty else { return }
        setVariable(variableName, value)
        variable = ""
        value = ""
    }

    private func setOverride(_ name: String, _ order: DLLOverride?) { model.updateBottle(bottle.id) { $0.dllOverrides[name] = order } }
    private func setVariable(_ name: String, _ text: String?) { model.updateBottle(bottle.id) { $0.environment[name] = text } }
}

private struct RemoveButton: View {
    let label: String
    let action: () -> Void
    var body: some View {
        Button(label, systemImage: "minus.circle", action: action).labelStyle(.iconOnly).buttonStyle(.borderless).help(label)
    }
}

extension DLLOverride {
    var title: String {
        switch self {
        case .native: "The game's own only"
        case .builtin: "Wine's only"
        case .nativeThenBuiltin: "The game's own, then Wine's"
        case .builtinThenNative: "Wine's, then the game's own"
        case .disabled: "Neither"
        }
    }
}
