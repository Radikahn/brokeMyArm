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
        try app.isDisabled("Install in the Sandbox")
        try app.press("Open the official page")
        try app.expect("the official page") { openedPages.withLock { $0.map(\.host) } == ["moonbase.example"] }
        try app.press("Choose the installer")
        try app.answerPanel(test.directory.path("Downloads/MoonbaseSetup.exe"), saying: "Moonbase installer")
        try app.see("MoonbaseSetup.exe")
        try app.choose("Inside its bottle", from: "Where its games go")
        try app.seeNo("Folder for its games")
        try app.see("Nobody has tried Moonbase in the sandbox yet")
        try app.choose("No sandbox", from: "What it can reach")
        try app.see("Only go on if you trust Moonbase")
        try app.choose("Sandbox with internet", from: "What it can reach")
        try app.press("Install in the Sandbox")
        try app.expect("a launcher") { model.launchers.count == 1 && model.launchers.first?.bottle.settings.sandboxLevel == .withInternet && test.wine.state.withLock { !$0.programs.isEmpty } }
        try app.title("Moonbase")
        try app.see("Follow the steps in the installer's window")

        // What the installer and the launcher do.
        let id = try app.main { model.launchers[0].id }
        try TestLauncher.fill(test.bottles.paths(id))
        let prefix = test.bottles.paths(id).prefix.path
        test.wine.state.withLock { $0.processes[prefix] = [TestLauncher.process(1), TestLauncher.process(2, game: "Lunar Drift")] }
        try app.see("Comet Chess")
        try app.checkLabels("a launcher's page")
        try app.press("Measure Speed of Lunar Drift")
        try app.see("Lunar Drift is measured the next time you press Play")
        try app.see("Moonbase has to be quit then")
        try app.checkLabels("a launcher's game that is to be measured")
        try app.press("Don't measure Lunar Drift")
        try app.seeNo("is measured the next time")
        try app.press("Advanced")
        try app.checkLabels("a launcher's advanced settings")
        try app.press("Show Logs")
        try app.expect("the log window") { Driver.windows.contains { $0.title.contains("Log") } }
        try app.press("Quit Lunar Drift")
        try app.press("Quit Game")
        try app.expect("only the game ended") { test.wine.state.withLock { $0.signals.map(\.pid) } == [2] }
        // A name of its own shows wherever the launcher does.
        try app.choose("Rename…", from: "More")
        try app.checkLabels("the sheet for a launcher's name")
        try app.type("Moonbase (modded)", into: "Name")
        try app.press("Rename")
        try app.title("Moonbase (modded)")
        try app.see("Moonbase · 2 games")
        try app.menu("Game", "Open Moonbase (modded)")
        try app.menu("Game", "Quit Moonbase (modded)…")
        try app.press("Quit")
        try app.expect("asked to quit") { test.wine.state.withLock { $0.specs.last?.arguments.last == "-shutdown" } }
        try app.sidebar("All Games")
        try app.see("From Moonbase (modded)")
        try app.checkLabels("a launcher's games in the library")
        try app.rightClick("Comet Chess", choose: "Show in Finder")
        try app.expectInFinder("Comet Chess")
        try app.press("Comet Chess")
        try app.title("Moonbase (modded)")
        try app.sidebar("All Games")
        try app.sidebar("Moonbase (modded)")
        try app.title("Moonbase (modded)")
    },
    Check(name: "launcher-window-black", prepare: { samples in
        try await samples.addLauncherEngine()
        samples.model.startInstallingLauncher(installer: try samples.test.directory.file("Downloads/MoonbaseSetup.exe", PEBuilder().build()))
        samples.model.launcherInstall?.usesGamesFolder = false
        samples.model.launcherInstall?.install()
        samples.model.launcherInstall = nil
        while samples.model.launchers.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            await samples.model.refresh()
        }
        let paths = samples.test.bottles.paths(samples.model.launchers[0].id)
        try TestLauncher.fill(paths, hasGames: false)
        samples.test.wine.state.withLock { $0.processes[paths.prefix.path] = [TestLauncher.process(1)] }
        await samples.model.refresh()
        samples.model.selection = .launcher(samples.model.launchers[0].id)
    }) { app in
        let test = try app.main { app.samples.test }, id = try app.main { app.model.launchers[0].id }
        let prefix = test.bottles.paths(id).prefix.path
        try app.see("Its window stays black or empty")
        try app.see("It uses the first way now")
        try app.press("Try the Second Way")
        try app.press("Quit and Open Again")
        try app.expect("asked to quit") { test.wine.state.withLock { $0.specs.last?.arguments.last == "-shutdown" } }
        test.wine.state.withLock { state in
            state.processes[prefix] = nil
            state.servers.remove(prefix)
        }
        try app.expect("opened again") { test.wine.state.withLock { $0.specs.last?.arguments.last?.hasSuffix("moonbase.exe") == true } }
        test.wine.state.withLock { $0.processes[prefix] = [TestLauncher.process(2)] }
        try app.see("It uses the second way now")
        try app.press("Go Back to the First Way")
        try app.press("Cancel")
        try app.checkLabels("the page of a launcher without games")
    },
]
