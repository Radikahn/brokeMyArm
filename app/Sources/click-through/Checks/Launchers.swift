import AppSamples
import BrokeMyArmCore
import BrokeMyArmTestSupport
import Foundation
import Synchronization

private let openedPages = Mutex<[URL]>([])

/// Installing a launcher and using its page.
let launcherChecks = [
    Check(name: "launchers", prepare: { samples in
        samples.model.openWebPage = { url in openedPages.withLock { $0.append(url) } }
        _ = try samples.test.directory.file("Downloads/MoonbaseSetup.exe", PEBuilder().build())
        _ = try samples.test.directory.file("Games/placeholder")
        await samples.model.reloadEngines()
    }) { app in
        let test = try app.main { app.samples.test }, model = app.model
        try app.press("Install a Launcher…")
        try app.checkLabels("the sheet that installs a launcher")
        try app.isDisabled("Install Without the Sandbox")
        try app.press("Open the Official Page")
        try app.expect("the official page") { openedPages.withLock { $0.map(\.host) } == ["moonbase.example"] }
        try app.press("Choose Installer…")
        try app.answerPanel(test.directory.path("Downloads/MoonbaseSetup.exe"), saying: "Moonbase installer")
        try app.see("MoonbaseSetup.exe")
        try app.press("Give it a games folder of its own, as drive D:")
        try app.press("Install Without the Sandbox")
        try app.expect("a launcher") { model.launchers.count == 1 && test.wine.state.withLock { !$0.programs.isEmpty } }
        try app.title("Moonbase")
        try app.see("Installing")

        // What the installer and the launcher do.
        let id = try app.main { model.launchers[0].id }
        try TestLauncher.fill(test.bottles.paths(id))
        let prefix = test.bottles.paths(id).prefix.path
        test.wine.state.withLock { $0.processes[prefix] = [TestLauncher.process(1), TestLauncher.process(2, game: "Lunar Drift")] }
        try app.see("Comet Chess")
        try app.checkLabels("a launcher's page")
        try app.press("Advanced")
        try app.checkLabels("a launcher's advanced settings")
        try app.press("Show Logs")
        try app.expect("the log window") { Driver.windows.contains { $0.title.contains("Log") } }
        try app.press("Quit Lunar Drift")
        try app.press("Quit Game")
        try app.expect("only the game ended") { test.wine.state.withLock { $0.signals.map(\.pid) } == [2] }
        try app.press("Quit Moonbase…")
        try app.press("Quit")
        try app.expect("asked to quit") { test.wine.state.withLock { $0.specs.last?.arguments.last == "-shutdown" } }
        try app.sidebar("All Games")
        try app.see("From Moonbase")
        try app.checkLabels("a launcher's games in the library")
    },
]
