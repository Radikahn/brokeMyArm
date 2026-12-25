import AppKit
import AppSamples
import BrokeMyArmCore
import BrokeMyArmTestSupport

/// A new version of the app. Nothing is downloaded: see `PretendUpdates`.
let updateChecks = [
    Check(name: "update", hasUpdate: true, prepare: { samples in _ = try await samples.addAll() }) { app in
        let (test, updates, next) = try app.main { (app.samples.test, app.samples.updates!, PretendUpdates.next) }
        // The library says so, quietly, and nothing else happens by itself.
        try app.see("BrokeMyArm 0.5 is available. You have 0.4.")
        try app.expect("no window about it") { updateWindow == nil }
        try app.press("What's New…")
        try app.see("Games can fly.")
        try app.see("quits and opens again")
        try app.checkLabels("the window about an update")
        try app.press("Not Now")
        try app.expect("no window about it") { updateWindow == nil }

        // While something runs, it can't be installed, and says what.
        let bottle = try app.main { try require(app.model.bottles.first, "a bottle") }
        test.wine.state.withLock { _ = $0.servers.insert(bottle.paths.prefix.path) }
        try app.see("after you quit \(bottle.name)")
        try app.press("What's New…")
        try app.see("first. Then you can update.")
        try app.isDisabled("Update")
        test.wine.state.withLock { $0.servers = [] }
        try app.expect("\"Update\" turned on") { Driver.control("Update")?.isEnabled == true }

        // It shows how far it is, and can be stopped.
        try app.press("Update")
        try app.see("Downloading the new version")
        try app.checkLabels("an update that is being downloaded")
        try app.press("Stop")
        try app.seeNo("Downloading the new version")

        // What goes wrong is explained, and it can be tried again.
        updates.setFailure("the server has a problem")
        try app.press("Update")
        try app.see("BrokeMyArm wasn't updated")
        try app.checkLabels("an update that failed")
        updates.setFailure(nil)
        try app.press("Try Again")
        try app.see("Downloading the new version")
        try app.press("Stop")
        try app.press("Not Now")
        try app.expect("no window about it") { updateWindow == nil }

        // After the app started again, it says how it ended, once.
        try test.endUpdate(UpdateOutcome(result: .installed, from: "0.4", update: next, asksForPermissions: true))
        try app.see("BrokeMyArm 0.5 is installed.")
        try app.see("asks for permissions once more")
        try app.press("OK")
        try app.expect("no window about it") { updateWindow == nil }
        try app.seeNo("is available")
    },
    Check(name: "check-for-updates", hasUpdate: true) { app in
        let updates = try app.main { app.samples.updates! }
        updates.set(.nothing)
        try app.appMenu("Check for Updates…")
        try app.see("BrokeMyArm 0.4 is up to date.")
        try app.press("OK")
        updates.set(.offline)
        try app.appMenu("Check for Updates…")
        try app.see("Check the internet connection")
        updates.set(.update(PretendUpdates.next))
        try app.press("Try Again")
        try app.see("Games can fly.")
        // Closing the window is a no.
        try app.main { try require(updateWindow, "the update window").performClose(nil) }
        try app.expect("no window about it") { updateWindow == nil && app.model.appUpdates.screen == nil }
    },
]

@MainActor private var updateWindow: NSWindow? { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.hasPrefix("update") == true } }
