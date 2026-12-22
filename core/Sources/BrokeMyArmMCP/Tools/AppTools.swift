import BrokeMyArmCore
import Foundation

extension Tool {
    static let app = [runProgram, showInApp]

    private static let runProgram = Tool(
        "run_program", title: "Run another program", .changes,
        """
        Runs a program other than the game in a bottle, such as a settings tool, a mod manager or an installer of a library it needs. \
        The person is asked first. Use play_game for the game itself.
        """,
        parameters: [
            .bottle,
            .text("program", "A path in the bottle, such as C:\\\\Games\\\\X\\\\setup.exe, or a full path on the Mac.").required,
            .texts("arguments", "Arguments, one text each."),
        ]
    ) { call in
        let bottle = try call.bottle(), program = try call.required("program"), arguments = call.texts("arguments") ?? []
        let isWindowsPath = program.wholeMatch(of: /[A-Za-z]:\\.+/) != nil
        let path = isWindowsPath ? program : try call.macPath("program").path
        let file = isWindowsPath ? bottle.macURL(windowsPath: path) : URL(filePath: path)
        guard let file, FileManager.default.fileExists(atPath: file.path) else { throw CoreError.fileNotFound(path: path) }
        return try await call.job("Run \(file.lastPathComponent) in \(bottle.name)", canCancel: false) { job in
            var message = "BrokeMyArm will run \(path)\(arguments.isEmpty ? "" : " with the arguments \(ArgumentText.join(arguments))") in the bottle \"\(bottle.name)\"."
            if !bottle.settings.sandbox { message += " The bottle has no sandbox, so it can read, change and delete your files, and use the internet." }
            try await job.ask("Run \(file.lastPathComponent)?", message: message)
            let running = try await call.workspace.runner.launch(LaunchRequest(program: path, arguments: arguments), in: bottle.id)
            job.report("The program is running", advice: "read_log shows its messages, wait_for_job tells when it ends, and stop_bottle ends it.")
            let status = await running.waitUntilEnded()
            try await Task.sleep(for: .milliseconds(200))
            let report = RunReport(name: file.lastPathComponent, status: status, duration: .infinity, log: running.log.text(), wasStopped: false)
            return RunReport.json(report, log: running.log, started: .now, text: running.log.text())
        }
    }

    private static let showInApp = Tool(
        "show_in_app", title: "Show something in the app", .reads,
        "Opens the BrokeMyArm app on the person's screen at the library, a game or a bottle's logs. Only do this when they would want to look.",
        parameters: [
            .text("page", "What to show.", choices: ["library", "game", "logs"]).required,
            .text("game", "For page game: the game's name or id."),
            .text("bottle", "The bottle, for page logs, or for a game name that several bottles have."),
        ]
    ) { call in
        let page: AppPage = switch try call.required("page") {
        case "library": .library
        case "game": .game(try call.game().ref)
        default: .logs(try call.bottle().id)
        }
        try await call.server.app.open(page)
        return ["shown": .string(try call.required("page"))]
    }
}
