import Foundation

/// Lets Wine create or update the Windows folders of a prefix.
struct WindowsSetup {
    enum Job { case create, update }

    let engine: Engine
    let paths: BottlePaths
    let runtime: WineRuntime
    /// Needed when programs we don't trust have run in the prefix.
    var sandboxTool: URL?
    /// The Wine server makes the connections and may outlive setup. Programs that
    /// join it have the internet only if it does.
    var sandbox = SandboxLevel.on
    /// For the same reason, these have to be the bottle's.
    var ports: LocalPorts?
    /// The bottle's setting.
    var usesFastSync = true
    /// How long the Wine server may outlive setup before it's told to end.
    var patience = Duration.seconds(10)

    private var sessions: SessionTracker { SessionTracker(servers: runtime.servers) }
    private var log: URL { paths.logs.appending(path: "0000 setup.log") }

    func run(_ job: Job) async throws {
        do {
            // An update without --init also starts the programs that start with
            // Windows. A launcher is one of them.
            let status = try await start(["wineboot", "--init"] + (job == .update ? ["--update"] : []))
            guard status == .exited(0) else { throw failure("Windows setup ended with an error") }
            // The server outlives wineboot by a few seconds and saves the registry
            // as it ends. It also mustn't be around when a sandboxed program starts.
            do {
                _ = try await wait(ProcessSpec(executable: engine.wineServer, arguments: ["-w"], environment: environment, workingDirectory: paths.data, log: log), patience)
            } catch is WineSupport.TimedOut {
                // It stays while a service that starts with Windows runs. When it's
                // told to end, it saves the registry too.
                await WineSupport.killServer(engine: engine, paths: paths, runtime: runtime)
            }
            guard try await sessions.waitUntilStopped(paths, timeout: .seconds(10)) else { throw failure("Windows setup didn't finish") }
            guard FileManager.default.fileExists(atPath: paths.prefix.appending(path: "system.reg").path) else {
                throw failure("Windows setup didn't create the registry")
            }
            // Even with a private HOME, Wine makes links. Real folders can't be
            // pointed anywhere else later.
            try DirectoryHandle.open(paths.directory.path).open("data").open("prefix").open("drive_c").open("users").forEachLink { folder, link, _ in
                try folder.removeFile(link)
                try folder.makeDirectory(link)
            }
        } catch {
            await WineSupport.killServer(engine: engine, paths: paths, runtime: runtime)
            _ = try? await sessions.waitUntilStopped(paths, timeout: .seconds(5))
            throw error is WineSupport.TimedOut ? failure("Windows setup took too long") : error
        }
    }

    /// Adds the values in a `.reg` file to the registry. Programs may be running.
    func importRegistry(_ file: URL) async throws {
        let status = try await start(["regedit", "/S", paths.windowsPath(file)])
        guard status == .exited(0) else { throw failure("Windows couldn't add the launcher's settings") }
    }

    private var environment: [String: String] {
        var environment = WineSupport.environment(paths: paths)
        var overrides = WineSupport.overrides(engine: engine)
        // The window that asks to install Mono or Gecko lives here. It would hold up
        // setup until someone answers, so make sure that it can't open.
        overrides["appwiz.cpl"] = .disabled
        environment["WINEDLLOVERRIDES"] = WineSupport.overrideString(overrides)
        // Also log each program that setup starts, which shows where it got stuck.
        environment["WINEDEBUG"] = BottleSettings.defaultWineDebug + ",+process"
        WineSupport.setFastSync(usesFastSync, engine: engine, in: &environment)
        return environment
    }

    private func start(_ command: [String]) async throws -> ExitStatus {
        let spec = if let sandboxTool {
            ProcessSpec(executable: sandboxTool, arguments: ["--engine", engine.directory.path, "--run-dir", paths.data.path] + sandbox.toolArguments + (ports?.toolArguments ?? []) + ["--"] + command,
                        environment: environment, workingDirectory: paths.data, log: log)
        } else {
            ProcessSpec(executable: engine.wine, arguments: command, environment: environment, workingDirectory: paths.data, log: log)
        }
        return try await wait(spec, .seconds(300))
    }

    private func wait(_ spec: ProcessSpec, _ timeout: Duration) async throws -> ExitStatus {
        try await WineSupport.wait(for: WineSupport.launch(spec, engine: engine, runtime: runtime), timeout: timeout)
    }

    private func failure(_ reason: String) -> CoreError { .bottleSetupFailed(reason: reason, logTail: LogStore.tail(log)) }
}
