import BrokeMyArmCore
import Foundation

extension Tool {
    static let bottles = [getBottle, stopBottle, changeEngine, setSandbox]

    private static let getBottle = Tool(
        "get_bottle", title: "Show a bottle", .reads,
        """
        Everything about one bottle: its engine, sandbox, environment variables and DLL overrides, its folder on the Mac, the other folders it sees as drives with their free space, what runs in it, and its logs, newest first. \
        While something is being installed, what the installer left.
        """,
        parameters: [.bottle, .flag("size", "true to also measure how much disk space it takes, which can take a few seconds.")]
    ) { call in
        let bottle = try call.bottle(), settings = bottle.settings
        let running: JSON = switch call.workspace.bottles.activity(bottle.id) {
        case .stopped: ["state": "stopped"]
        case .running(let session): .fields(["state": "running", "last_started_program": session.map { .name($0.program) }, "since": session.map { .date($0.started) }])
        }
        var installed: JSON?
        if settings.installation != nil && !call.workspace.bottles.activity(bottle.id).isRunning {
            installed = .array(try await call.workspace.bottles.installedPrograms(in: bottle.id).prefix(20).map(JSON.installed))
        }
        var size: JSON?
        if call.flag("size") == true { size = .int(Int(try await call.workspace.bottles.size(of: bottle.id))) }
        let drives: [JSON] = settings.folders.map { folder in
            let state = folder.state
            return .fields([
                "drive": .string(folder.windowsPath), "folder": .name(folder.path), "free_gb": folder.freeSpace.map { .int(Int($0 / 1_000_000_000)) },
                "problem": state.problem.map { .name($0) },
            ])
        }
        var launcher: JSON?
        if settings.launcher != nil { launcher = .launcher(try await call.launcherStatus(bottle)) }
        return .fields([
            "launcher": launcher,
            "drives": .array(drives),
            "installer": settings.installation.map { .name($0.installer) }, "installed_programs": installed, "size_in_bytes": size,
            "id": .string(bottle.id.description), "name": .name(bottle.name), "now": running,
            "engine": .string((try? call.workspace.engines.engine(settings.engine).id) ?? settings.engine ?? "none installed"),
            "sandbox": .bool(settings.sandbox), "method": .string(settings.graphicsMethod.text),
            "environment": .object(settings.environment.mapValues(JSON.name)), "dll_overrides": .object(settings.dllOverrides.mapValues { .string($0.rawValue) }),
            "wine_debug": .name(settings.wineDebug), "log_detail": .string(settings.logDetail.rawValue), "folder": .string(bottle.paths.directory.path),
            "games": .array(settings.games.map { ["id": .string($0.id.uuidString), "name": .name($0.name)] }),
            "programs": .array(call.workspace.bottles.processes(in: bottle.id).filter { !$0.isPartOfWindows }.map {
                ["pid": .int(Int($0.pid)), "name": .name($0.name), "path": .name($0.program), "since": .date($0.started)]
            }),
            "logs": .array(call.workspace.runner.logs(bottle.id).prefix(20).map { .string($0.url.lastPathComponent) }),
        ])
    }

    private static let stopBottle = Tool(
        "stop_bottle", title: "Stop everything in a bottle", .destroys,
        """
        Force quits every program in a bottle, including a running game. Unsaved progress in the game is lost, so ask the person first if they may be playing. \
        If something runs that you didn't start, the person is also asked in the app.
        """,
        parameters: [.bottle]
    ) { call in
        let bottle = try call.bottle()
        @Sendable func stop() async throws -> JSON {
            await call.server.runs.willStop(bottle.id)
            let wasRunning = try await call.workspace.runner.stop(bottle.id)
            return ["bottle": .name(bottle.name), "state": "stopped", "was_running": .bool(wasRunning)]
        }
        guard try await call.mayEndSomeonesGame(bottle) else { return try await stop() }
        return try await call.job("Stop \(bottle.name)") { job in
            try await call.ask(job, about: bottle, "Stop everything in \"\(bottle.name)\"?", message: "Programs aren't asked to save first, so progress that isn't saved is lost.")
            return try await stop()
        }
    }

    private static let changeEngine = Tool(
        "change_engine", title: "Change a bottle's engine", .changes,
        """
        Moves a bottle, with every game in it, to another engine, which is a build of Wine. get_game lists the engines and which one is recommended. \
        Games, saved games and settings stay. Takes about 15 seconds, and nothing may be running in the bottle.
        """,
        parameters: [.bottle, .text("engine", "The engine's id.").required]
    ) { call in
        let bottle = try call.bottle(), engine = try call.workspace.engines.engine(call.required("engine"))
        return try await call.job("Change the engine of \(bottle.name) to \(engine.id)") { job in
            _ = try await call.workspace.runner.changeEngine(bottle.id, to: engine.id) { job.report($0) }
            return ["bottle": .name(bottle.name), "engine": .string(engine.id)]
        }
    }

    private static let setSandbox = Tool(
        "set_sandbox", title: "Turn a bottle's sandbox on or off", .changes,
        """
        The sandbox keeps programs in a bottle away from the internet and from the person's files. Launchers and online games only work without it. \
        Turning it off needs a yes from the person, in the app, and nothing may be running in the bottle. Leave it on unless there is a reason.
        """,
        parameters: [.bottle, .flag("on", "true to turn the sandbox on, false to turn it off.").required]
    ) { call in
        let bottle = try call.bottle(), isOn = call.flag("on") == true
        if bottle.settings.sandbox == isOn { return ["bottle": .name(bottle.name), "sandbox": .bool(isOn), "note": "It was already so."] }
        return try await call.job("Turn \(isOn ? "on" : "off") the sandbox of \(bottle.name)") { job in
            if !isOn {
                try await call.ask(job, about: bottle, "Turn off the sandbox for \"\(bottle.name)\"?", message: """
                    Everything in this bottle will be able to read, change and delete your files, and use the internet. \
                    That includes anything that programs left behind there earlier. Only do this if you trust all of it.
                    """ + ToolCall.startsWith(bottle))
            }
            _ = try await call.workspace.bottles.setSandboxed(bottle.id, isOn)
            return ["bottle": .name(bottle.name), "sandbox": .bool(isOn)]
        }
    }
}
