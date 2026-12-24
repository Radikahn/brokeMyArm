import BrokeMyArmCore

extension Tool {
    static let updates = [updateApp]

    private static let updateApp = Tool(
        "update_app", title: "Update BrokeMyArm", .changes,
        """
        Looks for a new version of BrokeMyArm itself and says what it brings. With install true it also puts it in: the person is asked first, \
        and BrokeMyArm quits and opens again. Games and launchers have to be closed for that. Building the new version takes a few minutes. \
        Call it without install to see what is new.
        """,
        parameters: [.flag("install", "true to install the new version. Leave it out to only look.")]
    ) { call in
        let updater = call.workspace.updater, install = call.flag("install") == true
        return try await call.job(install ? "Update BrokeMyArm" : "Look for a new version of BrokeMyArm") { job in
            job.report("Looking for a new version")
            let update = try await updater.check()
            var answer: [String: JSON] = ["installed": updater.installed.map { .string($0.version) } ?? .null]
            if updater.isOutdated { answer["note"] = .string(ToolCall.oldServer) }
            // What an earlier update left behind, such as a version that didn't start.
            if let last = updater.lastOutcome, last.result != .installed { answer["last_update"] = .name(last.message) }
            guard let update else {
                answer["up_to_date"] = true
                return .object(answer)
            }
            // Looking works also when nobody can tell what runs. Installing doesn't.
            let running = install ? try updater.whatRuns() : (try? updater.whatRuns()) ?? []
            guard install else {
                answer["available"] = ["version": .string(update.version), "brings": .array(update.whatItBrings.map(JSON.name))]
                if !running.isEmpty { answer["waits_for"] = .array(running.map(JSON.name)) }
                return .object(answer)
            }
            guard running.isEmpty else { throw CoreError.updateWaits(running: running) }
            try await job.ask("Update BrokeMyArm to \(update.version)?",
                              message: AppUpdate.whatHappens + " It's built on this Mac first, which takes a few minutes.\n\nIt brings:\n"
                                  + update.whatItBrings.map { "• " + PlainText.visible($0) }.joined(separator: "\n"))
            let outcome = try await updater.install(update, inFront: false) { job.report($0.message) }
            return ["installed": .string(update.version), "result": .string(outcome.message), "note": .string(ToolCall.oldServer)]
        }
    }
}

extension ToolCall {
    /// After an update this server still runs the version from before.
    static let oldServer = "BrokeMyArm was updated since this server started, and this server is still the version from before. "
        + "Tell the person to restart the assistant's program, so that you use the new one."
}
