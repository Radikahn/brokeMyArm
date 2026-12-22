extension Tool {
    static let jobs = [waitForJob, cancelJob]

    private static let job = Parameter.text("job", "The job's id from an earlier answer, such as job-1.").required

    private static let waitForJob = Tool(
        "wait_for_job", title: "Wait for a job", .reads,
        """
        Waits for slow work that another tool started, and returns its result. If "state" is still "working", tell the person what it's doing if that's new, \
        then call this again. For a job of play_game, it returns when the game ends, with a report of what happened.
        """,
        parameters: [job, .number("seconds", "How long to wait at most. Defaults to 20.", in: 0...30)]
    ) { call in
        try await call.server.jobs.job(call.required("job")).wait(call.number("seconds").map { .seconds($0) } ?? call.server.patience)
    }

    private static let cancelJob = Tool(
        "cancel_job", title: "Cancel a job", .changes,
        "Stops slow work that another tool started and removes what it had done so far. Doesn't end a game: stop_bottle does.",
        parameters: [job]
    ) { call in
        let job = try await call.server.jobs.job(call.required("job"))
        guard job.isWorking else { throw ToolError("\(job.id) has already ended. wait_for_job tells how.") }
        guard job.canCancel else { throw ToolError("\(job.id) can't be cancelled. If it's a running game, stop_bottle ends it.") }
        job.cancel()
        do {
            return try await job.wait(call.server.patience)
        } catch let error as ToolError {
            // How a cancelled job ends.
            return ["job": .string(job.id), "state": "cancelled", "message": .string(error.message)]
        }
    }
}
