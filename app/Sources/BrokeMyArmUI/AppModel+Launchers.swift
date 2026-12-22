import AppKit
import BrokeMyArmCore

/// What the pages of game launchers do.
extension AppModel {
    public func launcher(_ id: Bottle.ID) -> LauncherStatus? { launchers.first { $0.id == id } }

    /// Reads each launcher's games and looks at what runs.
    func readLaunchers() async {
        let found = await workspace.bottles.launcherStatuses(workspace.recipes, of: bottles, processes: monitor.processes)
        if found != launchers { launchers = found }
        if case .launcher(let id) = selection, launcher(id) == nil { selection = .library }
    }

    public func state(of game: LauncherGame, in id: Bottle.ID) -> GameState {
        let key = LauncherGameKey(bottle: id, game: game.id)
        if quittingGames.contains(key) { return .stopping }
        if launcher(id)?.runningGames.contains(game.id) == true { return .running }
        return startingGames.contains(key) ? .starting : .stopped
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
        guard let status = launcher(id) else { return }
        await finishSaving()
        do {
            _ = try await workspace.runner.openLauncher(in: id)
        } catch {
            show(error, title: "\(status.recipe.name) couldn't be opened")
        }
        await refresh()
    }

    /// Has the launcher start a game, and waits for the game to show up.
    public func playLauncherGame(_ game: LauncherGame, in id: Bottle.ID) async {
        let key = LauncherGameKey(bottle: id, game: game.id)
        guard launcher(id) != nil, !startingGames.contains(key) else { return }
        startingGames.insert(key)
        defer { startingGames.remove(key) }
        await finishSaving()
        do {
            _ = try await workspace.runner.play(game.id, withLauncherIn: id)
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
        guard let status = launcher(id) else { return }
        do {
            if try await !workspace.runner.quitLauncher(in: id) {
                notice = Notice(title: "\(status.recipe.name) can't be asked to quit",
                                message: "Use its own menu to quit it. Stop Everything forces it to end, along with anything else in its bottle.")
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
        guard let recipe = recipe ?? workspace.recipes.launchers.first else { return }
        launcherInstall = LauncherInstallModel(recipe: recipe, installer: installer, model: self)
    }
}

struct LauncherGameKey: Hashable, Sendable {
    let bottle: Bottle.ID
    let game: LauncherGame.ID
}
