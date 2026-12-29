import BrokeMyArmCore
import Foundation

extension Tool {
    static let bottles = [getBottle, stopBottle, changeEngine, setSandbox]

    private static let getBottle = Tool(
        "get_bottle", title: "Show a bottle", .reads,
        """
        A bottle's engine, sandbox, environment variables, DLL overrides, folders that it sees as drives, ports on this Mac, what runs in it, its snapshots and its logs, newest first. During \
        an installation, also what the installer left.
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
        if settings.launcher != nil { launcher = .launcher(try await call.launcherStatus(bottle), call.workspace.bottles) }
        let hasFastSync = (try? call.workspace.engines.engine(settings.engine).hasFastSync) == true
        return .fields([
            "launcher": launcher,
            "fast_sync": hasFastSync ? .bool(settings.usesFastSync) : nil,
            "snapshots": .array(try call.workspace.bottles.snapshots(of: bottle.id).prefix(30).map(JSON.snapshot)),
            "drives": .array(drives), "ports": .ports(of: bottle, call.workspace.bottles),
            "installer": settings.installation.map { .name($0.installer) }, "installed_programs": installed, "size_in_bytes": size,
            "id": .string(bottle.id.description), "name": .name(bottle.name), "now": running,
            "engine": .string((try? call.workspace.engines.engine(settings.engine).id) ?? settings.engine ?? "none installed"),
            "sandbox": .bool(settings.sandbox), "internet": .bool(settings.sandboxLevel.hasInternet), "local_connections": .bool(settings.sandboxLevel.hasLocalConnections),
            "method": .string(settings.graphicsMethod.text),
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
        Force quits everything in a bottle, including a game. Unsaved progress is lost, so ask the person first if they may be playing. If something runs that \
        you didn't start, the app asks them too.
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
        Moves a bottle with all its games to another engine, a build of Wine. get_game says which one is recommended. Games, saved games and settings stay. \
        Nothing may be running in the bottle.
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
        "set_sandbox", title: "Choose what a bottle's programs can reach", .changes,
        """
        Chooses what programs in a bottle can reach. The sandbox alone: no internet, and none of the person's files. With local connections: its programs also \
        connect to each other over TCP on this Mac, which a launcher such as the EA app needs to start games offline. With internet: also the internet and the \
        home network, which is enough for online games and most downloads. Without the sandbox: everything. Give no more than needed. The person is asked \
        before a bottle gets more, and nothing may be running in it.
        """,
        parameters: [.bottle, .flag("on", "true for the sandbox, false to turn it off.").required, .internet, .localConnections]
    ) { call in
        let bottle = try call.bottle(), now = bottle.settings.sandboxLevel, level = try call.sandboxLevel("on") ?? .on
        let result = JSON.fields([
            "bottle": .name(bottle.name), "sandbox": .bool(level.isSandboxed), "internet": .bool(level.hasInternet), "local_connections": .bool(level.hasLocalConnections),
            "note": now == level ? "It was already so." : nil,
        ])
        if now == level { return result }
        return try await call.job("Change \(bottle.name) to: \(level.name)") { job in
            if level > now {
                let title = switch level {
                case .off: "Turn off the sandbox for \"\(bottle.name)\"?"
                case .withInternet: "Let \"\(bottle.name)\" use the internet?"
                case .on, .withLocalConnections: "Let programs in \"\(bottle.name)\" connect to each other?"
                }
                try await call.ask(job, about: bottle, title, message: level.warning
                    + " Anything that programs left behind there earlier can do this too, so only allow it if you trust all of it."
                    + call.caution(level, engine: bottle.settings.engine) + ToolCall.startsWith(bottle))
            }
            _ = try await call.workspace.bottles.setSandbox(bottle.id, level)
            return result
        }
    }
}
