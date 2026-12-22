import BrokeMyArmCore
import Foundation

extension Tool {
    static let bottleManagement = [createBottle, duplicateBottle, updateBottle, deleteBottle]

    private static let createBottle = Tool(
        "create_bottle", title: "Make a new bottle", .changes,
        "Makes an empty bottle. add_game and install_game make their own, so only use this to prepare one for something else.",
        parameters: [
            .text("name", "The bottle's name.").required,
            .text("engine", "An engine id from list_library. Defaults to the best one."),
            .flag("sandbox", "true by default. false lets programs in it reach the internet and the person's files, so they are asked."),
        ]
    ) { call in
        let name = try call.required("name"), isSandboxed = call.flag("sandbox") ?? true, engine = call.text("engine")
        try BottleSettings.validateName(name)
        return try await call.job("Create the bottle \(name)") { job in
            if !isSandboxed {
                try await job.ask("Make the bottle \"\(name)\" without a sandbox?", message: "Programs in it will be able to read, change and delete your files, and use the internet.")
            }
            let bottle = try await call.workspace.bottles.create(name: name, engine: engine, isSandboxed: isSandboxed) { job.report($0) }
            return ["bottle": .string(bottle.id.description), "name": .name(bottle.name), "sandbox": .bool(isSandboxed)]
        }
    }

    private static let duplicateBottle = Tool(
        "duplicate_bottle", title: "Copy a bottle", .changes,
        "Copies a bottle with everything in it, for example to try a change without risk. It has to be stopped.",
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
        Renames a bottle, or changes the settings that all programs in it start with: graphics method, DLL overrides, environment variables. \
        get_bottle shows them. A null value in a map removes that name. It counts from the next start.
        """,
        parameters: [
            .bottle,
            .text("new_name", "A new name for the bottle."),
            .text("method", "The graphics method for programs that don't choose one.", choices: MethodChoice.allTexts),
            .map("dll_overrides", "DLL names without .dll, such as d3d9, with native, builtin, \"native,builtin\", \"builtin,native\" or disabled."),
            .map("environment", "Environment variables for programs."),
            .text("wine_debug", "Which messages Wine logs, such as +loaddll or fixme-all."),
            .text("log_detail", "detailed logs much more, to find out why something fails, and can slow games down a lot.", choices: LogDetail.allCases.map(\.rawValue)),
            .text("launcher_browser", "Only for a launcher's bottle: how the launcher's built-in browser draws. If its window stays black, is empty or flickers, try the other one, then quit_launcher and open_launcher.",
                  choices: LauncherBrowser.allCases.map(\.rawValue)),
        ]
    ) { call in
        let bottle = try call.bottle()
        let method = call.text("method").flatMap(MethodChoice.init), overrides = call.map("dll_overrides"), variables = call.map("environment")
        let name = call.text("new_name"), debug = call.text("wine_debug")
        let detail = call.text("log_detail").flatMap(LogDetail.init)
        let browser = call.text("launcher_browser").flatMap(LauncherBrowser.init)
        guard browser != nil || detail != nil || method != nil || overrides != nil || variables != nil || name != nil || debug != nil else {
            throw ToolError("Nothing to change. Pass at least one of: new_name, method, dll_overrides, environment, wine_debug, log_detail, launcher_browser.")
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
        // These load code into Wine's own process on the Mac, which no sandbox setting of ours covers.
        let loaders = (variables ?? [:]).filter { $0.value != nil && ($0.key.hasPrefix("DYLD_") || $0.key.hasPrefix("LD_")) }.keys.sorted()
        return try await call.job("Change the bottle \(bottle.name)") { [parsed] job in
            if !loaders.isEmpty {
                let lines = loaders.map { "\($0)=\(variables?[$0].flatMap { $0 } ?? "")" }.joined(separator: "\n")
                try await job.ask("Let programs in \"\(bottle.name)\" load extra code?", message: "These variables make macOS load code into everything that runs in the bottle:\n\(lines)")
            }
            var changed = bottle
            // First, because it's the one that can be refused.
            if let browser { changed = try await call.workspace.bottles.setLauncherBrowser(browser, in: bottle.id) }
            if let name { changed = try await call.workspace.bottles.rename(bottle.id, to: name) }
            if method != nil || overrides != nil || variables != nil || debug != nil || detail != nil {
                changed = try await call.workspace.bottles.updateSettings(bottle.id) { settings in
                    if let method { settings.graphicsMethod = method }
                    if let debug { settings.wineDebug = debug }
                    if let detail { settings.logDetail = detail }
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
                "warning": dropped.isEmpty ? nil : .string(PlainText.clean("Programs in the sandbox don't get \(dropped.joined(separator: ", ")). Only WINE*, DXMT_*, DXVK_*, MTL_*, MVK_*, LC_* and LANG reach them. set_sandbox with on false lets the others through; it asks the person itself, so just call it if the program needs them.", limit: 600)),
            ])
        }
    }

    private static let deleteBottle = Tool(
        "delete_bottle", title: "Delete a bottle", .destroys,
        """
        Deletes a bottle with everything in it, including its games and their saved games. It can't be undone, and the person is asked first. \
        It has to be stopped. Also cancels an installation.
        """,
        parameters: [.bottle]
    ) { call in
        let bottle = try call.bottle()
        if call.workspace.bottles.activity(bottle.id).isRunning && bottle.settings.installation == nil {
            throw ToolError("\"\(bottle.name)\" is running. stop_bottle ends it first.")
        }
        return try await call.job("Delete the bottle \(bottle.name)") { job in
            try await job.ask("Delete the bottle \"\(bottle.name)\"?", message: call.deletionMessage(bottle))
            if bottle.settings.installation != nil { _ = try await call.workspace.runner.stop(bottle.id) }
            try await call.workspace.bottles.delete(bottle.id)
            return ["deleted": .name(bottle.name)]
        }
    }
}

extension ToolCall {
    /// What deleting a bottle takes with it.
    func deletionMessage(_ bottle: Bottle) -> String {
        let games = bottle.settings.games.map(\.name)
        var message = "This deletes everything in it" + (games.isEmpty ? "" : ", including \(games.joined(separator: ", ")) and saved games") + ". It can't be undone."
        let folders = bottle.settings.folders
        if !folders.isEmpty {
            message += " These folders on your Mac, and the files in them, stay: \(folders.map { "\($0.letter): \($0.path)" }.joined(separator: ", "))."
        }
        return message
    }
}
