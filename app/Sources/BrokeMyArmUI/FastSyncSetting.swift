import BrokeMyArmCore
import SwiftUI

/// Under Advanced, for the bottle.
struct FastSyncSetting: View {
    let bottle: Bottle
    let model: AppModel

    var body: some View {
        if let engine = model.engine(for: bottle) {
            if engine.hasFastSync {
                Toggle("Fast sync", isOn: Binding { bottle.settings.usesFastSync } set: { new in model.updateBottle(bottle.id) { $0.usesFastSync = new } })
                FootNote(text: "Threads of Windows programs wait for each other without asking Wine's server each time. Turn it off if a program hangs.")
                if model.isBottleRunning(bottle.id) { FootNote(text: BottleSettings.fastSyncNextStart, isWarning: true) }
            } else {
                FootNote(text: Engine.noFastSync)
            }
        }
    }
}
