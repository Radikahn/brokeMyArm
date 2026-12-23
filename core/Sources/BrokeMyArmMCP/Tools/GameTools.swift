import BrokeMyArmCore
import Foundation

extension Tool {
    static let games = [getGame, playGame, updateGame]

    private static let getGame = Tool(
        "get_game", title: "Show a game", .reads,
        """
        A game's settings, what kind of program it is, which graphics methods and engines suit it, other programs in its folder, and how its last run ended. \
        "speed" is how fast it ran when last measured, what held it back and what to try: start there if the game is slow or stutters. Use this before you \
        change something.
        """,
        parameters: Parameter.game
    ) { call in
        let found = try call.game(), game = found.game, bottle = found.bottle
        let engine = try? call.workspace.engines.engine(bottle.settings.engine)
        var answer: [String: JSON] = [
            "id": .string(game.id.uuidString), "name": .name(game.name), "state": call.isRunning(found) ? "running" : "stopped",
            "bottle": ["id": .string(bottle.id.description), "name": .name(bottle.name), "sandbox": .bool(bottle.settings.sandbox), "internet": .bool(bottle.settings.sandboxLevel.hasInternet)],
            "settings": [
                "program": .name(game.program), "arguments": .array(game.arguments.map(JSON.name)),
                "method": .string(game.graphicsMethod.text), "window": .string(game.desktop?.description ?? "game"),
                "full_screen": .bool(game.startsInFullScreen), "frame_rate": .bool(game.showsFrameRate),
                "frame_rate_limit": .string(game.frameRateLimit.map(String.init) ?? "game"),
            ],
            "engine": .string(engine?.id ?? bottle.settings.engine ?? "none installed"),
            "last_run": await call.lastRun(of: found) ?? "It hasn't been played yet.",
        ]
        answer["speed"] = call.workspace.bottles.speedReport(of: .game(game.id), in: bottle.id).map { .speed($0, game: game.name) }
            ?? "Not measured yet. measure_speed records it while the person plays."
        // With a window size set, the window is Wine's desktop, and the engine decides what it can do.
        if game.desktop != nil, let engine {
            answer["window_note"] = .string(engine.showsDesktopsAtAnySize ? "While it runs, the person can drag its window to any size or press the green button for full screen." : Engine.windowCaution)
        }
        do {
            guard let url = bottle.macURL(windowsPath: game.program) else { throw CoreError.fileNotFound(path: game.program) }
            let program = try WindowsProgram(url: url), advice = MethodAdvice(program: program, engine: engine)
            answer["program"] = .fields([
                "type": .string(program.bitness.description), "directx": .array(program.directXVersions.map(JSON.int)),
                "uses_opengl": program.graphics?.contains(.openGL) == true ? true : nil, "uses_vulkan": program.graphics?.contains(.vulkan) == true ? true : nil,
            ])
            answer["method_advice"] = .string(advice.explanation)
            if call.workspace.bottles.speedReport(of: .game(game.id), in: bottle.id) == nil, !advice.isDrawnByDXMT(game) {
                answer["speed"] = "It can't be measured: only the frames of a game that DXMT draws can be counted."
            }
            answer["methods"] = .array(advice.assessments.map { one in
                .fields([
                    "id": .string(one.id.rawValue), "name": .string(one.method.name),
                    "fit": one.isRecommended ? "recommended" : one.isSuitable ? "suitable" : one.isInstalled ? "unsuitable" : "not installed",
                    "problems": one.problems.isEmpty ? nil : .strings(one.problems.map(\.message)),
                ])
            })
            let best = call.workspace.engines.recommended(for: program)
            answer["engines"] = .array(call.workspace.engines.all().map { one in
                .fields([
                    "id": .string(one.id), "in_use": one.id == engine?.id ? true : nil, "recommended": one.id == best?.id ? true : nil,
                    "can_run_it": .bool(one.bitness.contains(program.bitness)), "caution": one.caution(for: program.bitness).map(JSON.string),
                ])
            })
        } catch {
            answer["problem"] = .string(ToolError(error).message)
        }
        if let recipe = call.workspace.recipes.recipe(for: game), !recipe.settings.isEmpty {
            do {
                let current = try call.workspace.bottles.gameSettings(recipe, in: bottle.id)
                answer["game_settings"] = .array(recipe.settings.map { setting in
                    .fields([
                        "setting": .string(setting.key), "label": .string(setting.label), "value": current.value(of: setting).map { .string(setting.label(of: $0)) },
                        "options": .strings(setting.values.map(\.label)), "recommended": setting.recommended.map { .string(setting.label(of: $0)) },
                        "about": .string(setting.explanation),
                    ])
                })
            } catch {
                answer["game_settings_problem"] = .string(ToolError(error).message)
            }
        }
        let others = await call.otherPrograms(of: found)
        if !others.isEmpty { answer["other_programs"] = .array(others.map(JSON.name)) }
        return .object(answer)
    }

    private static let playGame = Tool(
        "play_game", title: "Play a game", .changes,
        """
        Starts a game with its settings, also one that a launcher such as Steam installed, and watches it for a few seconds. It opens a window on the person's \
        screen. If "state" is then "working", it runs and probably started well. If it ended, the result says why and what to try.
        """,
        parameters: Parameter.game + [.number("watch_seconds", "How long to watch for a crash before answering. Defaults to 10.", in: 0...30), .flag("detailed_log", "true to log much more for this run, to find out why it fails. It can slow the game a lot.")]
    ) { call in
        let found: FoundGame
        do {
            found = try call.game()
        } catch {
            // A game in a launcher isn't on the library's own list.
            guard let launched = try await call.launcherGame() else { throw error }
            let patience = call.number("watch_seconds").map { Duration.seconds($0) } ?? min(.seconds(10), call.server.patience)
            return try await call.play(launched.game, of: launched.status, watching: patience)
        }
        let isOurs = await call.server.runs.isFollowing(found.ref)
        if !isOurs && call.isRunning(found) {
            throw ToolError("\(found.game.name) is already running. read_log shows its messages, and stop_bottle ends it.")
        }
        let isDetailed = call.flag("detailed_log") == true
        let patience = call.number("watch_seconds").map { Duration.seconds($0) } ?? min(.seconds(10), call.server.patience)
        // Whatever else it was called with, the same game is the same job.
        return try await call.job("Play \(found.game.name)", key: "play \(found.ref)", patience: patience, canCancel: false) { job in
            try await call.server.runs.play(found, call.workspace, job, ours: call.server.started, logDetail: isDetailed ? .detailed : nil)
        }
    }

    private static let updateGame = Tool(
        "update_game", title: "Change a game's settings", .changes,
        """
        Changes a game's settings, which count from its next start. It doesn't start the game: if the person wants that too, call play_game next. Pass only what should change. change_engine changes the engine. Without the full sandbox, the person \
        is asked before the arguments or the program change.
        """,
        parameters: Parameter.game + [
            .text("method", "The graphics method, which turns DirectX into Metal. get_game says which ones suit the game.", choices: MethodChoice.allTexts),
            .text("window", "The size of the window the game runs in, such as 1280x720, or \"game\" to let the game open its own windows."),
            .flag("full_screen", "Whether that window fills the screen. Only for a game with a window size. While it runs, the green button switches."),
            .flag("frame_rate", "Show Metal's overlay with the frame rate on the game's picture. Only for a game that DXMT draws. The person reads it: you can't."),
            .text("frame_rate_limit", "The most frames a second the game runs at, or \"game\" for no limit of ours. Only for a game that DXMT draws. A limit that the game can hold evens out its frames.",
                  choices: ["game"] + Game.frameRateLimits.map(String.init)),
            .texts("arguments", "All arguments for the program, one text each, such as [\"-windowed\"]. An empty list removes them."),
            .text("program", "Which program Play starts: a path from other_programs in get_game."),
            .text("new_name", "What to call the game."),
            .map("game_settings", "The game's own settings from game_settings in get_game, such as {\"Reverb\": \"Off\"}. The game has to be stopped."),
        ]
    ) { call in
        let found = try call.game()
        let method = call.text("method").flatMap(MethodChoice.init), window = call.text("window"), size = window.flatMap(DesktopSize.init)
        if let window, window != "game", size?.isValid != true { throw ToolError("\"window\" has to be a size such as 1280x720, or \"game\".") }
        let name = call.text("new_name"), arguments = call.texts("arguments")
        let fullScreen = call.flag("full_screen"), frameRate = call.flag("frame_rate"), limit = call.text("frame_rate_limit")
        if fullScreen == true && (window.map { $0 == "game" } ?? (found.game.desktop == nil)) {
            throw ToolError("\"full_screen\" needs a window size. Pass \"window\" too, such as 1280x720.")
        }
        if let name { try Game.validateName(name) }
        let program: String?
        if let wanted = call.text("program") {
            // Only what is in the game's folder, as in the app. Anything else is a new program, which a person has to allow.
            let choices = await call.otherPrograms(of: found) + [found.game.program]
            program = choices.first { $0.caseInsensitiveCompare(wanted) == .orderedSame }
            if program == nil { throw ToolError("\"program\" can be: \(choices.map { PlainText.clean($0, limit: 400) }.joined(separator: ", ")).") }
        } else {
            program = nil
        }
        var changes: [(GameRecipe, GameRecipe.Setting, String)] = []
        if let wanted = call.map("game_settings"), !wanted.isEmpty {
            guard let recipe = call.workspace.recipes.recipe(for: found.game), !recipe.settings.isEmpty else {
                throw ToolError("\(found.game.name) has no settings of its own that can be changed here.")
            }
            for (key, value) in wanted.sorted(by: { $0.key < $1.key }) {
                guard let setting = recipe.setting(named: key) else {
                    throw ToolError("There is no setting \"\(PlainText.clean(key, limit: 100))\". There are: \(recipe.settings.map(\.key).joined(separator: ", ")).")
                }
                guard let value, let option = setting.values.first(where: { $0.value == value || $0.label.caseInsensitiveCompare(value) == .orderedSame }) else {
                    throw ToolError("\(setting.key) can be: \(setting.values.map(\.label).joined(separator: ", ")).")
                }
                changes.append((recipe, setting, option.value))
            }
        }
        guard method != nil || window != nil || fullScreen != nil || frameRate != nil || limit != nil || name != nil || arguments != nil || program != nil || !changes.isEmpty else {
            throw ToolError("Nothing to change. Pass at least one of: method, window, full_screen, frame_rate, frame_rate_limit, arguments, program, new_name, game_settings.")
        }
        let update: @Sendable () async throws -> JSON = { [changes] in
            for (recipe, setting, value) in changes { try await call.workspace.bottles.setGameSetting(setting, of: recipe, to: value, in: found.bottle.id) }
            let game = try await call.workspace.bottles.updateGame(found.game.id, in: found.bottle.id) { game in
                if let method { game.graphicsMethod = method }
                if window != nil { game.desktop = size }
                if let fullScreen { game.startsInFullScreen = fullScreen }
                if let frameRate { game.showsFrameRate = frameRate }
                if let limit { game.frameRateLimit = Int(limit) }
                if let arguments { game.arguments = arguments }
                if let program { game.program = program }
                if let name { game.name = name }
            }
            var notes = [call.isRunning(found) ? "The game is running. The change counts from its next start." : "Saved. The game isn't running: play_game starts it."]
            if fullScreen == true, let engine = try? call.workspace.engines.engine(found.bottle.settings.engine), !engine.showsDesktopsAtAnySize {
                notes.append(Engine.windowCaution)
            }
            if frameRate == true, let program = found.bottle.macURL(windowsPath: game.program).flatMap({ try? WindowsProgram(url: $0) }) {
                if let problem = MethodAdvice(program: program, engine: try? call.workspace.engines.engine(found.bottle.settings.engine)).frameRateProblem(game, in: found.bottle.settings) {
                    notes.append(PlainText.clean(problem, limit: 300))
                } else if program.directXVersions.isEmpty {
                    // Common: many games only decide when they start.
                    notes.append("The program doesn't say that it uses DirectX, so the overlay may not appear. Tell the person: if there is none, the frame rate of this game can't be shown here.")
                }
            }
            if game.frameRateLimit != nil, limit != nil, let program = found.bottle.macURL(windowsPath: game.program).flatMap({ try? WindowsProgram(url: $0) }),
               let problem = MethodAdvice(program: program, engine: try? call.workspace.engines.engine(found.bottle.settings.engine)).frameRateLimitProblem(game, in: found.bottle.settings) {
                notes.append(PlainText.clean(problem, limit: 300))
            }
            return .fields([
                "name": .name(game.name), "program": .name(game.program), "arguments": .array(game.arguments.map(JSON.name)),
                "method": .string(game.graphicsMethod.text), "window": .string(game.desktop?.description ?? "game"),
                "full_screen": .bool(game.startsInFullScreen), "frame_rate": .bool(game.showsFrameRate),
                "frame_rate_limit": .string(game.frameRateLimit.map(String.init) ?? "game"),
                "note": .string(notes.joined(separator: " ")),
            ])
        }
        // Outside the full sandbox, these decide what gets at the person's files or the internet.
        var asked: [String] = []
        if let program, program != found.game.program { asked.append("Play will run:\n\(PlainText.visible(program))") }
        if let arguments, arguments != found.game.arguments {
            asked.append(arguments.isEmpty ? "It gets no arguments any more." : "It gets the arguments:\n\(PlainText.visible(ArgumentText.join(arguments)))")
        }
        let level = found.bottle.settings.sandboxLevel
        guard level != .on, !asked.isEmpty else { return try await update() }
        return try await call.job("Change \(found.game.name)") { [asked] job in
            try await call.ask(job, about: found.bottle, "Change what Play runs for \"\(found.game.name)\"?",
                               message: (level == .off ? "The bottle has no sandbox, so what runs in it can read, change and delete your files, and use the internet." : "What runs in the bottle can use the internet, and send away what is in the bottle and its folders.") + "\n\n" + asked.joined(separator: "\n\n"))
            return try await update()
        }
    }
}

extension ToolCall {
    /// Programs in the game's folder that Play could start instead, as Windows paths.
    func otherPrograms(of found: FoundGame) async -> [String] {
        let folder = found.game.folder ?? found.game.program.split(separator: "\\").dropLast().joined(separator: "\\")
        guard let url = found.bottle.macURL(windowsPath: folder), let scan = try? await GameScan.scan(url) else { return [] }
        return scan.candidates.filter { $0.role != .support && $0.role != .installer }
            .map { folder + "\\" + $0.relativePath.replacing("/", with: "\\") }
            .filter { $0.caseInsensitiveCompare(found.game.program) != .orderedSame }.prefix(20).map { $0 }
    }

    /// How a game's last run ended. We only know the details if this server started it.
    func lastRun(of found: FoundGame) async -> JSON? {
        guard let log = workspace.runner.logs(found.bottle.id).first(where: { $0.belongs(to: found.game.programName) }) else { return nil }
        if isRunning(found) { return ["state": "running", "started": .date(log.created), "log": .string(log.url.lastPathComponent)] }
        if let known = await server.runs.report(for: log) { return known }
        let report = RunReport(name: found.game.name, status: nil, duration: .infinity, log: log.text(), wasStopped: false, context: context(of: found))
        return RunReport.json(report, log: log, started: log.created, isGuess: true, losesOutput: found.game.desktop != nil && context(of: found).engine?.losesOutputInDesktop == true, text: log.text())
    }

    /// What a game runs with, so that a report can suggest something else.
    func context(of found: FoundGame) -> RunReport.Context {
        let program = found.bottle.macURL(windowsPath: found.game.program).flatMap { try? WindowsProgram(url: $0) }
        let engine = try? workspace.engines.engine(found.bottle.settings.engine)
        let method: GraphicsMethod.ID? = if case .method(let id) = found.game.graphicsMethod { id } else { MethodAdvice(program: program, engine: engine).recommended?.id }
        return RunReport.Context(program: program, engine: engine, method: method, engines: workspace.engines.all())
    }
}

extension RunReport {
    /// - Parameter isGuess: Something else started the program, so only the log can tell how it ended.
    static func json(_ report: RunReport, log: LogFile?, started: Date, isGuess: Bool = false, losesOutput: Bool = false, text: String = "") -> JSON {
        let outcome = switch report.outcome {
        case .ended: isGuess ? "ended, and its log shows no crash" : "ended normally"
        case .stopped: "stopped by someone"
        case .crashed: "crashed"
        case .missingFile: "a file is missing"
        case .noPicture: "no picture"
        case .endedEarly: "ended right after starting"
        case .notStarted: "not started"
        }
        let ideas = report.suggestions.map { suggestion in
            switch suggestion {
            case .playAgain: "play_game again"
            case .useMethod(let id): "update_game with method \"\(id.rawValue)\", then play_game"
            case .useEngine(let id): "change_engine to \"\(id)\", then play_game"
            case .readLog: "read_log"
            }
        }
        // In most engines, Wine's desktop, which gives a game its window size, loses what the program prints.
        let advice = losesOutput && report.isProblem
            ? ["update_game with window \"game\", then play_game: with a window size set, what the program itself prints, often why it failed, is not in the log."] : []
        let lastLines = text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.hasPrefix("# ") && !LogReader.isUsual($0) }.suffix(6)
        return .fields([
            "ended": .string(outcome), "is_problem": .bool(report.isProblem), "message": .name([report.title + ".", report.message].joined(separator: " ")),
            "log_line": report.evidence.map(JSON.name),
            // What the program said before it ended. Lines with "# " are ours.
            "last_lines": report.isProblem ? .array(lastLines.map(JSON.name)) : nil, "ideas": (advice + ideas).isEmpty ? nil : .strings(advice + ideas),
            "started": .date(started), "log": (log?.url.lastPathComponent).map(JSON.string),
        ])
    }
}

/// The games that this server started, and how they ended.
actor Runs {
    private var reports: [URL: JSON] = [:]
    private var following: Set<GameRef> = []
    private var stopped: Set<Bottle.ID> = []

    func isFollowing(_ ref: GameRef) -> Bool { following.contains(ref) }
    func report(for log: LogFile) -> JSON? { reports[log.url] }
    /// So that the end of a game that is about to be stopped isn't taken for a crash.
    func willStop(_ id: Bottle.ID) { stopped.insert(id) }

    /// Plays a game until it ends, and says how that went.
    func play(_ found: FoundGame, _ workspace: Workspace, _ job: Job, ours: Started, logDetail: LogDetail? = nil) async throws -> JSON {
        following.insert(found.ref)
        defer { following.remove(found.ref) }
        stopped.remove(found.bottle.id)
        let started = Date.now, id = found.bottle.id
        let running = try await ours.start(in: id, workspace.bottles) { try await workspace.runner.launch(game: found.game.id, in: id, logDetail: logDetail) }
        job.report("The game is running", advice: "read_log shows its messages, wait_for_job tells when and how it ends, and stop_bottle ends it.")
        var status: ExitStatus? = await running.waitUntilEnded()
        let duration = Date.now.timeIntervalSince(started)
        if status == .exited(0) && duration < 15 {
            // A launcher may have started the real game. Wine's server stays for a few seconds either way.
            for _ in 0..<10 where workspace.bottles.activity(id).isRunning { try await Task.sleep(for: .seconds(1)) }
            if workspace.bottles.activity(id).isRunning {
                job.report("The program ended, but something it started is still running, probably the game", advice: "read_log shows its messages, wait_for_job tells when it ends, and stop_bottle ends it.")
                status = nil
                while workspace.bottles.activity(id).isRunning { try await Task.sleep(for: .seconds(1)) }
            }
        }
        // Wine's server stays for a few seconds. Until it's gone, the game would count as still running.
        for _ in 0..<16 where status != nil && workspace.bottles.activity(id).isRunning { try await Task.sleep(for: .milliseconds(500)) }
        // The last lines may still be on their way through a pipe.
        try await Task.sleep(for: .milliseconds(200))
        let plan = running.plan
        let report = RunReport(name: found.game.name, status: status, duration: duration, log: running.log.text(), wasStopped: stopped.contains(id),
                               context: .init(program: plan.program, engine: plan.engine, method: plan.method.id, engines: workspace.engines.all()))
        let result = RunReport.json(report, log: running.log, started: started, isGuess: status == nil, losesOutput: plan.desktop != nil && plan.engine.losesOutputInDesktop, text: running.log.text())
        reports[running.log.url] = result
        return result
    }
}
