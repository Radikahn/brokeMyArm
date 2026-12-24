import AppKit
import BrokeMyArmCore

/// What the pages of game launchers do.
extension AppModel {
    public func launcher(_ id: Bottle.ID) -> LauncherStatus? { launchers.first { $0.id == id } }

    /// Reads each launcher's games and looks at what runs.
    ///
    /// Their folders can be on a disk that sleeps, or that macOS first asks the person about.
    /// Nothing else has to wait for that, so this returns after a moment. What it finds shows
    /// up once it's there, and until then nobody asks the disk again.
    func readLaunchers() async {
        guard !isWaitingForLaunchers else { return }
        let read = launcherReader, bottles = bottles, processes = monitor.processes
        let (end, isOver) = AsyncStream.makeStream(of: Void.self)
        var isDone = false
        Task {
            let found = await read(bottles, processes)
            if found != launchers { launchers = found }
            if case .launcher(let id) = selection, launcher(id) == nil { selection = .library }
            isDone = true
            isWaitingForLaunchers = false
            isOver.finish()
        }
        let limit = Task { [launcherPatience] in
            try? await Task.sleep(for: launcherPatience)
            isOver.finish()
        }
        for await _ in end {}
        limit.cancel()
        if !isDone { isWaitingForLaunchers = true }
    }

    public func state(of game: LauncherGame, in id: Bottle.ID) -> GameState {
        let key = LauncherGameKey(bottle: id, game: game.id)
        if quittingGames.contains(key) { return .stopping }
        if launcher(id)?.runningGames.contains(game.id) == true { return .running }
        return startingGames.contains(key) ? .starting : .stopped
    }

    func state(of status: LauncherStatus) -> LauncherState {
        if quittingLaunchers.contains(status.id) { return .quitting }
        if status.isRunning { return .running }
        if !status.isInstalled { return isBottleRunning(status.id) ? .installing : .notInstalled }
        if openingLaunchers.contains(status.id) { return .opening }
        return isBottleRunning(status.id) ? .bottleBusy : .stopped
    }

    /// Why the engine of a launcher's bottle, or a new one's, can't show its window.
    public func launcherCaution(engine: Engine?) -> String? {
        engine.map { $0.showsLaunchers ? nil : Engine.launcherCaution } ?? nil
    }

    /// Opens the official page in the browser, where the person downloads the
    /// installer. We never download it for them.
    public func openDownloadPage(_ recipe: LauncherRecipe) {
        openWebPage(recipe.page)
    }

    public func openLauncher(_ id: Bottle.ID) async {
        guard let status = launcher(id), openingLaunchers.insert(id).inserted else { return }
        defer { openingLaunchers.remove(id) }
        await finishSaving()
        do {
            _ = try await workspace.runner.openLauncher(in: id)
        } catch {
            show(error, title: "\(status.recipe.name) couldn't be opened")
            return await refresh()
        }
        await refresh()
        // Its window takes a while, so say that something happens until it runs.
        await wait(30) { $0.launcher(id)?.isRunning != false || !$0.isBottleRunning(id) }
    }

    /// Looks once a second, at most so many times.
    /// - Returns: Whether it happened.
    @discardableResult
    private func wait(_ times: Int, until condition: (AppModel) -> Bool) async -> Bool {
        for _ in 0..<times {
            if condition(self) { return true }
            guard (try? await Task.sleep(for: launcherCheck)) != nil else { return false }
            await refresh()
        }
        return condition(self)
    }

    /// Gives a launcher's game a window of its own, or takes it away with nil.
    public func setGameWindow(_ window: GameWindow?, for game: LauncherGame.ID, in id: Bottle.ID) async {
        await finishSaving()
        do {
            try await workspace.runner.setGameWindow(window, for: game, in: id)
        } catch {
            show(error, title: "The window couldn't be changed")
        }
        await refresh()
    }

    /// Changes how a launcher's built-in browser draws, and opens the launcher that way.
    /// One that runs has to end first, along with everything in its bottle. Ask the
    /// person before that.
    public func setLauncherBrowser(_ browser: LauncherBrowser, in id: Bottle.ID) async {
        guard let status = launcher(id) else { return }
        await finishSaving()
        do {
            _ = try await workspace.bottles.setLauncherBrowser(browser, in: id)
            if isBottleRunning(id) {
                quittingLaunchers.insert(id)
                defer { quittingLaunchers.remove(id) }
                // Asking lets it save what it wants to. It may not listen, or there is no way to ask.
                let wasAsked = status.isRunning ? try await workspace.runner.quitLauncher(in: id) : false
                if wasAsked { await wait(20) { !$0.isBottleRunning(id) } }
                if isBottleRunning(id) { await stop(id) }
            }
        } catch {
            return show(error, title: "The way to draw couldn't be changed")
        }
        await refresh()
        await openLauncher(id)
    }

    /// Has the launcher start a game, and waits for the game to show up.
    public func playLauncherGame(_ game: LauncherGame, in id: Bottle.ID) async {
        let key = LauncherGameKey(bottle: id, game: game.id)
        guard launcher(id) != nil, !startingGames.contains(key) else { return }
        startingGames.insert(key)
        defer { startingGames.remove(key) }
        await finishSaving()
        do {
            _ = try await start(.launcherGame(game.id), in: id) { try await workspace.runner.play(game.id, withLauncherIn: id) }
            // A launcher may update itself first, which can take a while.
            for step in 0..<90 {
                await refresh()
                if launcher(id)?.runningGames.contains(game.id) == true { break }
                // Nothing runs any more, so nothing will start it.
                if step > 10 && !isBottleRunning(id) { break }
                try await Task.sleep(for: launcherCheck)
            }
        } catch is CancellationError {
        } catch {
            show(error, title: "\(game.name) couldn't be started")
        }
    }

    /// Ends a game and leaves its launcher running. Ask the person first.
    public func quitLauncherGame(_ game: LauncherGame, in id: Bottle.ID) async {
        let key = LauncherGameKey(bottle: id, game: game.id)
        quittingGames.insert(key)
        defer { quittingGames.remove(key) }
        do {
            _ = try await workspace.runner.quitGame(game, in: id)
        } catch {
            show(error, title: "\(game.name) couldn't be quit")
        }
        await refresh()
    }

    /// Asks a launcher to end. Ask the person first, and say what else ends.
    public func quitLauncher(_ id: Bottle.ID) async {
        guard let status = launcher(id), quittingLaunchers.insert(id).inserted else { return }
        defer { quittingLaunchers.remove(id) }
        do {
            if try await !workspace.runner.quitLauncher(in: id) {
                notice = Notice(title: "\(status.recipe.name) can't be asked to quit",
                                message: "Use its own menu to quit it. Stop Everything forces it to end, along with anything else in its bottle.")
            } else if await !wait(30, until: { $0.launcher(id)?.isRunning != true }) {
                notice = Notice(title: "\(status.recipe.name) is still running",
                                message: "It was asked to quit. Its window may have a question for you. If it doesn't react any more, choose Stop Everything in the menu at the top right of its page.")
            }
        } catch {
            show(error, title: "\(status.recipe.name) couldn't be quit")
        }
        await refresh()
    }

    /// Deletes a launcher's bottle. Folders on the Mac with its games stay. Ask the person first.
    public func removeLauncher(_ id: Bottle.ID) async {
        if isBottleRunning(id) { await stop(id) }
        await deleteBottle(id)
    }

    /// Asks for the installer of a launcher, and where its games should go.
    public func startInstallingLauncher(_ recipe: LauncherRecipe? = nil, installer: URL? = nil) {
        // Steam is the one most people want. The picker stays sorted by name.
        guard let recipe = recipe ?? workspace.recipes.launcher("steam") ?? workspace.recipes.launchers.first else { return }
        launcherInstall = LauncherInstallModel(recipe: recipe, installer: installer, model: self)
    }
}

/// What a launcher does right now.
enum LauncherState {
    case notInstalled, installing, stopped, opening, running, quitting
    /// Something else runs in its bottle, such as a game that outlived it.
    case bottleBusy
}

struct LauncherGameKey: Hashable, Sendable {
    let bottle: Bottle.ID
    let game: LauncherGame.ID
}
