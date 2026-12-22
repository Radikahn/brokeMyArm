import AppSamples
import BrokeMyArmCore

/// Getting an engine without one, and the Engines tab of the Settings window. The
/// script that installs them is a pretend one.
let engineChecks = [
    Check(name: "install-engine", hasEngines: false, prepare: { samples in try samples.test.setInstallerMode("slow") }) { app in
        let test = try app.main { app.samples.test }
        try app.see("No engine is installed")
        try app.see("to download")
        try app.press("Install Engine")
        try app.see("Downloading")
        try app.checkLabels("an engine that downloads")
        try app.press("Cancel")
        try app.seeNo("Downloading")
        try app.expect("no engine") { app.model.engines.isEmpty }
        // What goes wrong is explained, and it can be tried again.
        try test.setInstallerMode("offline")
        try app.press("Install Engine")
        try app.see("Check the internet connection")
        try app.press("OK")
        try test.setInstallerMode(nil)
        try app.press("Install Engine")
        try app.expect("an engine") { app.model.engines.count == 1 }
        try app.seeNo("No engine is installed")
        try app.see("Add your first game")
    },
    Check(name: "engines-settings") { app in
        let (old, new) = try app.main { (Samples.oldEngine, Samples.newEngine) }
        try app.key(",")
        try app.press("Engines")
        try app.see("Can be installed")
        try app.see("engine/build.sh")
        try app.checkLabels("the Engines settings")
        try app.press("Remove \(new)")
        try app.see("Installing it again")
        try app.press("Cancel")
        try app.press("Remove \(new)")
        try app.press("Remove Engine")
        try app.expect("one engine") { app.model.engines.map(\.id) == [old] }
        try app.press("Install Wine 11.23 with DXMT 0.81")
        try app.expect("two engines again") { app.model.engines.count == 2 }
    },
]
