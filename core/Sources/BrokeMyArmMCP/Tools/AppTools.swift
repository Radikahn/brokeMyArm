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
        guard let url = isWindowsPath ? bottle.macURL(windowsPath: program) : try call.macPath("program") else { throw CoreError.fileNotFound(path: program) }
        let asked = try AskedFile(url), file = asked.url
        let path = isWindowsPath ? program : file.path
        return try await call.job("Run \(file.lastPathComponent) in \(bottle.name)", canCancel: false) { job in
            // What we have to say comes before what the assistant wrote.
            var message = switch bottle.settings.sandboxLevel {
            case .on, .withLocalConnections: ""
            case .withInternet: "The program can use the internet, and send away what is in the bottle and its folders.\n\n"
            case .off: "The bottle has no sandbox, so the program can read, change and delete your files, and use the internet.\n\n"
            }
            message += "BrokeMyArm will run:\n\(PlainText.visible(path))"
            if !arguments.isEmpty { message += "\n\nWith the arguments:\n\(PlainText.visible(ArgumentText.join(arguments)))" }
            try await call.ask(job, about: bottle, "Run \(file.lastPathComponent)?", message: message)
            try asked.requireSame()
            let running = try await call.server.started.start(in: bottle.id, call.workspace.bottles) {
                try await call.workspace.runner.launch(LaunchRequest(program: path, arguments: arguments), in: bottle.id)
            }
            job.report("The program is running", advice: "read_log shows its messages, wait_for_job tells when it ends, and stop_bottle ends it.")
            let status = await running.waitUntilEnded()
            try await Task.sleep(for: .milliseconds(200))
            let report = RunReport(name: file.lastPathComponent, status: status, duration: .infinity, log: running.log.text(), wasStopped: false)
            return RunReport.json(report, log: running.log, started: .now, text: running.log.text())
        }
    }

    private static let showInApp = Tool(
        "show_in_app", title: "Show something in the app", .reads,
        "Opens the BrokeMyArm app on the person's screen at the library, what takes space, a game or a bottle's logs. Only do this when they would want to look.",
        parameters: [
            .text("page", "What to show.", choices: ["library", "storage", "game", "logs"]).required,
            .text("game", "For page game: the game's name or id."),
            .text("bottle", "The bottle, for page logs, or for a game name that several bottles have."),
        ]
    ) { call in
        let page: AppPage = switch try call.required("page") {
        case "library": .library
        case "storage": .storage
        case "game": .game(try call.game().ref)
        default: .logs(try call.bottle().id)
        }
        try await call.server.app.open(page)
        return ["shown": .string(try call.required("page"))]
    }
}
