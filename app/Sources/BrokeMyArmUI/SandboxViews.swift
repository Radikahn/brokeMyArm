import BrokeMyArmCore
import SwiftUI

/// The three choices, for something that nothing has run in yet. A warning is enough here.
struct SandboxChoice: View {
    @Binding var level: SandboxLevel
    let engine: Engine?
    var levels = SandboxLevel.allCases

    var body: some View {
        SandboxPicker(level: $level, levels: levels)
        SandboxNote(level: level, engine: engine, advice: " Only do this if you trust them.")
    }
}

/// The same for a bottle that is in use. Giving it more asks first.
struct SandboxSetting: View {
    let bottle: Bottle
    /// Whose bottle it is, such as the game's name.
    let name: String
    let model: AppModel
    var levels = SandboxLevel.allCases
    let isDisabled: Bool
    @State private var asked: SandboxLevel?

    private var level: SandboxLevel { bottle.settings.sandboxLevel }

    var body: some View {
        SandboxPicker(level: Binding { level } set: { new in if new > level { asked = new } else { model.setSandbox(bottle.id, new) } }, levels: levels)
            .disabled(isDisabled)
            .confirmationDialog(asked == .off ? "Turn off the sandbox for \(name)?" : "Let \(name) use the internet?",
                                isPresented: Binding { asked != nil } set: { if !$0 { asked = nil } }, presenting: asked) { new in
                Button(new == .off ? "Turn Off the Sandbox" : "Allow the Internet", role: new == .off ? .destructive : nil) { model.setSandbox(bottle.id, new) }
            } message: { new in
                Text(new.warning + " Anything that programs left behind there earlier can do this too, so only allow it if you trust all of it.")
            }
        SandboxNote(level: level, engine: model.engine(for: bottle))
    }
}

private struct SandboxPicker: View {
    @Binding var level: SandboxLevel
    let levels: [SandboxLevel]

    var body: some View {
        Picker("Access", selection: $level) {
            // A bottle can have a level that isn't offered here.
            ForEach(SandboxLevel.allCases.filter { levels.contains($0) || $0 == level }, id: \.self) { Text($0.name).tag($0) }
        }
    }
}

/// What programs can reach, in one line, and what won't work.
private struct SandboxNote: View {
    let level: SandboxLevel
    let engine: Engine?
    /// Added when there is no sandbox.
    var advice = ""

    var body: some View {
        FootNote(text: level.reach + (level == .off ? advice : ""), isWarning: level == .off)
        if level == .withInternet, let engine, !engine.checksCertificatesInSandbox { FootNote(text: Engine.certificateCaution, isWarning: true) }
    }
}
