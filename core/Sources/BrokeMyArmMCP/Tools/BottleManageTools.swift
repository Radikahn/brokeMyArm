import BrokeMyArmCore
import Foundation

extension Tool {
    static let bottleManagement = [createBottle, duplicateBottle, updateBottle, deleteBottle]

    private static let createBottle = Tool(
        "create_bottle", title: "Make a new bottle", .changes,
        "Makes an empty bottle. add_game, install_game and install_launcher make their own.",
        parameters: [
            .text("name", "The bottle's name.").required,
            .text("engine", "An engine id from list_library. Defaults to the best one."),
            .flag("sandbox", "true by default. For false, the person is asked."),
            .internet,
        ]
    ) { call in
        let name = try call.required("name"), level = try call.sandboxLevel() ?? .on, engine = call.text("engine")
        try BottleSettings.validateName(name)
        return try await call.job("Create the bottle \(name)") { job in
            if level != .on {
                try await job.ask("Make the bottle \"\(name)\" \(level == .off ? "without a sandbox" : "with internet")?", message: level.warning + call.caution(level, engine: engine))
            }
            let bottle = try await call.workspace.bottles.create(name: name, engine: engine, sandbox: level) { job.report($0) }
            return ["bottle": .string(bottle.id.description), "name": .name(bottle.name), "sandbox": .bool(level.isSandboxed), "internet": .bool(level.hasInternet)]
        }
    }

    private static let duplicateBottle = Tool(
        "duplicate_bottle", title: "Copy a bottle", .changes,
        "Copies a bottle with everything in it, for example to try a change without risk. It has to be stopped. A game that's called like its bottle gets the copy's name. Snapshots aren't copied; to only be able to undo a change, take_snapshot.",
        parameters: [.bottle, .text("new_name", "The copy's name.").required]
    ) { call in
        let bottle = try call.bottle(), name = try call.required("new_name")
        try BottleSettings.validateName(name)
        return try await call.job("Copy the bottle \(bottle.name)") { job in
            let copy = try await call.workspace.bottles.duplicate(bottle.id, as: name) { job.report($0) }
            return ["bottle": .string(copy.id.description), "name": .name(copy.name)]
        }
    }

    private static let updateBottle = Tool(
        "update_bottle", title: "Change a bottle's settings", .changes,
        """
        Renames a bottle, or changes what all programs in it start with, from the next start. get_bottle shows the settings. A null in a map removes that \
        name. Without the full sandbox, the person is asked about variables and overrides, so pass all of them in one call.
        """,
        parameters: [
            .bottle,
            .text("new_name", "A new name for the bottle."),
            .text("method", "The graphics method for programs that don't choose one.", choices: MethodChoice.allTexts),
            .map("dll_overrides", "DLL names without .dll, such as d3d9, with native, builtin, \"native,builtin\", \"builtin,native\" or disabled."),
            .map("environment", "Environment variables for programs. ROSETTA_ADVERTISE_AVX = 1 is for a 64-bit game that says the processor isn't supported or lacks AVX or AVX2: Rosetta has both, but only says so if asked."),
            .text("wine_debug", "Which messages Wine logs, such as +loaddll or fixme-all."),
            .text("log_detail", "detailed logs much more, to find out why something fails, and can slow games down a lot.", choices: LogDetail.allCases.map(\.rawValue)),
            .text("launcher_browser", "Only for a launcher's bottle: how the launcher's built-in browser draws. If its window stays black, is empty or flickers, try the other one, then quit_launcher and open_launcher.",
                  choices: LauncherBrowser.allCases.map(\.rawValue)),
            .flag("fast_sync", "false if a program in the bottle hangs. true, the default, lets threads of Windows programs wait for each other without asking Wine's server each time. Only engines with the fast-sync feature have it. Counts from the bottle's next start."),
        ]
    ) { call in
        let bottle = try call.bottle()
        let method = call.text("method").flatMap(MethodChoice.init), overrides = call.map("dll_overrides"), variables = call.map("environment")
        let name = call.text("new_name"), debug = call.text("wine_debug")
        let detail = call.text("log_detail").flatMap(LogDetail.init)
        let browser = call.text("launcher_browser").flatMap(LauncherBrowser.init)
        let fastSync = call.flag("fast_sync")
        if fastSync != nil, try !call.workspace.engines.engine(bottle.settings.engine).hasFastSync { throw ToolError(Engine.noFastSync) }
        guard fastSync != nil || browser != nil || detail != nil || method != nil || overrides != nil || variables != nil || name != nil || debug != nil else {
            throw ToolError("Nothing to change. Pass at least one of: new_name, method, dll_overrides, environment, wine_debug, log_detail, launcher_browser, fast_sync.")
        }
        var parsed: [String: DLLOverride?] = [:]
        for (dll, text) in overrides ?? [:] {
            if let text {
                guard let value = DLLOverride(rawValue: text) else {
                    throw ToolError("\"\(PlainText.clean(text, limit: 50))\" isn't a DLL override. Use one of: \(DLLOverride.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                parsed[dll] = .some(value)
            } else {
                parsed[dll] = .some(nil)
            }
        }
        // Outside the full sandbox, any of these can make a program load code that gets at
        // the person's files, or sends away what's in the bottle. DYLD_ and LD_ load it into Wine itself, on the Mac.
        let level = bottle.settings.sandboxLevel, isOpen = level != .on
        let newVariables = (variables ?? [:]).filter { key, value in
            bottle.settings.environment[key] != value && (isOpen || value != nil && (key.hasPrefix("DYLD_") || key.hasPrefix("LD_")))
        }
        let newOverrides = parsed.filter { isOpen && bottle.settings.dllOverrides[$0.key] != $0.value }
        let lines = newVariables.sorted { $0.key < $1.key }.map { key, value in value.map { "\(key)=\($0)" } ?? "\(key): removed" }
            + newOverrides.sorted { $0.key < $1.key }.map { "\($0.key).dll: \($0.value?.rawValue ?? "removed")" }
        return try await call.job("Change the bottle \(bottle.name)") { [parsed] job in
            if !lines.isEmpty {
                try await call.ask(job, about: bottle, "Change what programs in \"\(bottle.name)\" start with?", message: (level == .off ? "The bottle has no sandbox, so a program that loads other code because of this can read, change and delete your files." : level == .withInternet ? "Programs in the bottle can use the internet, so one that loads other code because of this can send away what is in the bottle and its folders." : "This makes macOS load code into everything that runs in the bottle.")
                    + "\n\n" + lines.map { PlainText.visible($0) }.joined(separator: "\n"))
            }
            var changed = bottle
            // First, because it's the one that can be refused.
            if let browser { changed = try await call.workspace.bottles.setLauncherBrowser(browser, in: bottle.id) }
            if let name { changed = try await call.workspace.bottles.rename(bottle.id, to: name) }
            if method != nil || overrides != nil || variables != nil || debug != nil || detail != nil || fastSync != nil {
                changed = try await call.workspace.bottles.updateSettings(bottle.id) { settings in
                    if let method { settings.graphicsMethod = method }
                    if let debug { settings.wineDebug = debug }
                    if let detail { settings.logDetail = detail }
                    if let fastSync { settings.usesFastSync = fastSync }
                    for (dll, value) in parsed { settings.dllOverrides[dll] = value }
                    for (key, value) in variables ?? [:] { settings.environment[key] = value }
                }
            }
            let settings = changed.settings
            let dropped = settings.sandbox ? LaunchPlan.variablesTheSandboxDrops(settings.environment.keys) : []
            return .fields([
                "bottle": .string(changed.id.description), "name": .name(changed.name), "method": .string(settings.graphicsMethod.text),
                "environment": .object(settings.environment.mapValues(JSON.name)), "dll_overrides": .object(settings.dllOverrides.mapValues { .string($0.rawValue) }),
                "wine_debug": .name(settings.wineDebug), "log_detail": .string(settings.logDetail.rawValue),
                "launcher_browser": (settings.launcher?.browser.rawValue).map(JSON.string),
                "fast_sync": fastSync.map { _ in .bool(settings.usesFastSync) },
                "next_start": fastSync != nil && call.workspace.bottles.activity(bottle.id).isRunning ? .string(BottleSettings.fastSyncNextStart) : nil,
                "warning": dropped.isEmpty ? nil : .string(PlainText.clean("Programs in the sandbox don't get \(dropped.joined(separator: ", ")). Only WINE*, DXMT_*, DXVK_*, MTL_*, MVK_*, LC_*, LANG and ROSETTA_ADVERTISE_AVX reach them. set_sandbox with on false lets the others through; it asks the person itself, so just call it if the program needs them.", limit: 600)),
            ])
        }
    }

    private static let deleteBottle = Tool(
        "delete_bottle", title: "Delete a bottle", .destroys,
        "Deletes a bottle with its games and their saved games, for good. The person is asked first. It has to be stopped. Also cancels an installation.",
        parameters: [.bottle]
    ) { call in
        let bottle = try call.bottle()
        if call.workspace.bottles.activity(bottle.id).isRunning && bottle.settings.installation == nil {
            throw ToolError("\"\(bottle.name)\" is running. stop_bottle ends it first.")
        }
        return try await call.job("Delete the bottle \(bottle.name)") { job in
            try await call.ask(job, about: bottle, "Delete the bottle \"\(bottle.name)\"?", message: await call.deletionMessage(bottle))
            if bottle.settings.installation != nil { _ = try await call.workspace.runner.stop(bottle.id) }
            try await call.workspace.bottles.delete(bottle.id)
            return ["deleted": .name(bottle.name)]
        }
    }
}

extension ToolCall {
    /// What deleting a bottle takes with it.
    func deletionMessage(_ bottle: Bottle) async -> String {
        var message = "This deletes everything in it, including saved games. It can't be undone."
        if bottle.settings.launcher != nil, let status = try? await launcherStatus(bottle) {
            let games = status.library.games.map { PlainText.visible($0.name) }
            message += " \(status.recipe.name) is in it" + (games.isEmpty ? "." : ", with \(games.prefix(8).joined(separator: ", "))\(games.count > 8 ? " and \(games.count - 8) more games" : "").")
        }
        let snapshots = (try? workspace.bottles.snapshots(of: bottle.id).count) ?? 0
        if snapshots > 0 { message += " Its \(snapshots) snapshot\(snapshots == 1 ? "" : "s") go\(snapshots == 1 ? "es" : "") with it." }
        let folders = bottle.settings.folders
        if !folders.isEmpty {
            message += " These folders on your Mac, and the files in them, stay: \(folders.map { "\($0.letter): \(PlainText.visible($0.path))" }.joined(separator: ", "))."
        }
        return message
    }
}
