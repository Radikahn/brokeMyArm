import Foundation

/// Settings that every Wine process we start shares.
enum WineSupport {
    /// The environment for a bottle, built from nothing so that tokens and paths
    /// in ours never reach a Windows program.
    static func environment(paths: BottlePaths) -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        var result = [
            "PATH": "/usr/bin:/bin",
            "USER": NSUserName(),
            "LOGNAME": NSUserName(),
            // Wine links Documents, Desktop and so on to folders under HOME.
            "HOME": paths.home.path,
            "TMPDIR": paths.temporary.path,
            "WINEPREFIX": paths.prefix.path,
            "DXMT_SHADER_CACHE_PATH": paths.temporary.path,
            // Errors only. Otherwise it prints 150 lines each time a program starts.
            "MVK_CONFIG_LOG_LEVEL": "1",
            "LANG": inherited["LANG"] ?? "en_US.UTF-8",
        ]
        for (key, value) in inherited where key.hasPrefix("LC_") { result[key] = value }
        return result
    }

    static func overrides(engine: Engine) -> [String: DLLOverride] {
        // The menu builder would add file types and shortcuts to the Mac itself.
        // Wine's debugger answers a crash with a window, and the crashed program
        // counts as running until someone closes it. The log says what happened.
        var result: [String: DLLOverride] = ["winemenubuilder.exe": .disabled, "winedbg.exe": .disabled]
        if !engine.bundlesMono { result["mscoree"] = .disabled }
        if !engine.bundlesGecko { result["mshtml"] = .disabled }
        return result
    }

    static func overrideString(_ overrides: [String: DLLOverride]) -> String {
        overrides.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.wineValue)" }.joined(separator: ";")
    }

    static func launch(_ spec: ProcessSpec, engine: Engine, runtime: WineRuntime) throws -> any LaunchedProcess {
        do {
            return try runtime.processes.launch(spec)
        } catch let error as CoreError {
            throw error
        } catch {
            let cause = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError ?? error as NSError
            if cause.domain == NSPOSIXErrorDomain && cause.code == Int(EBADARCH) {
                throw CoreError.engineFailed(engine: engine.id, reason: "it needs Rosetta. Install it by running: softwareupdate --install-rosetta")
            }
            throw CoreError.engineFailed(engine: engine.id, reason: error.localizedDescription)
        }
    }

    struct TimedOut: Error {}

    /// Waits for a helper process. Kills it if the task is cancelled or time runs out.
    static func wait(for process: any LaunchedProcess, timeout: Duration) async throws -> ExitStatus {
        try await withTaskCancellationHandler {
            let timer = Task {
                try await Task.sleep(for: timeout)
                process.send(signal: SIGKILL)
            }
            let status = await process.waitForExit()
            timer.cancel()
            try Task.checkCancellation()
            if case .success = await timer.result { throw TimedOut() }
            return status
        } onCancel: {
            process.send(signal: SIGKILL)
        }
    }

    /// Ends everything in a prefix. Doesn't throw if nothing was running.
    static func killServer(engine: Engine, paths: BottlePaths, runtime: WineRuntime) async {
        // Its own task, so that this still happens while the caller is being cancelled.
        await Task.detached {
            let spec = ProcessSpec(executable: engine.wineServer, arguments: ["-k"], environment: environment(paths: paths),
                                   workingDirectory: paths.data, log: nil)
            guard let process = try? runtime.processes.launch(spec) else { return }
            _ = try? await wait(for: process, timeout: .seconds(15))
        }.value
    }
}
