import ArgumentParser
import BrokeMyArmCore
import Foundation

@main
struct BMA: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bma",
        abstract: "Run Windows programs on this Mac.",
        discussion: """
            Each bottle is a separate Windows environment. Create one, then run programs in it:

              bma bottle create "My game"
              bma run "My game" ~/Games/MyGame/setup.exe

            Or add a game that's already installed. It gets a bottle of its own:

              bma game add ~/Games/MyGame
              bma game play "My game"
            """,
        version: AppVersion.running,
        subcommands: [Engines.self, Methods.self, Inspect.self, GameCommand.self, BottleCommand.self, FolderCommand.self, LauncherCommand.self, StorageCommand.self, Run.self, Processes.self, Quit.self, Stop.self, Logs.self, Speed.self, Update.self, MCP.self, SpeedReportCommand.self])
}

let workspace = Workspace.standard()

extension MethodChoice: ExpressibleByArgument {
    public init?(argument: String) { self.init(argument) }
    public static var allValueStrings: [String] { allTexts }
    public var defaultValueDescription: String { text }
}

func fileURL(_ path: String) -> URL { URL(filePath: path) }

// MARK: - Looking around

struct Methods: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List graphics methods, or show which ones suit a program.")

    @Option(name: .customLong("for"), help: ArgumentHelp("Show which methods can run this program.", valueName: "file.exe"))
    var program: String?
    @Option(help: "The engine to check. Defaults to the first one that `bma engine list` lists.")
    var engine: String?

    func run() async throws {
        let engine: Engine? = if let name = self.engine { try workspace.engines.engine(name) } else { workspace.engines.all().first }
        let windowsProgram = try program.map { try WindowsProgram(url: fileURL($0)) }
        let advice = MethodAdvice(program: windowsProgram, engine: engine)
        if let windowsProgram {
            print("\(windowsProgram.name) is a \(windowsProgram.bitness) program. \(advice.explanation)\n")
        }
        for assessment in advice.assessments {
            let method = assessment.method
            let state = assessment.isRecommended ? "recommended" : windowsProgram != nil ? (assessment.isSuitable ? "suitable" : "not suitable")
                : assessment.isSuitable ? "installed" : assessment.isInstalled ? "not working" : "not installed"
            print("\(method.id.rawValue): \(method.name) (\(state))")
            print("  \(method.summary)")
            let bits = method.bitness.sorted().map(\.description).joined(separator: " and ")
            print("  Supports \(bits) programs, DirectX \(method.directX.lowerBound) to \(method.directX.upperBound).")
            for problem in assessment.problems { print("  \(problem.message)") }
        }
    }
}

struct Inspect: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show what kind of program an .exe is, without running it.")

    @Argument(help: ArgumentHelp("The Windows program.", valueName: "file.exe")) var program: String

    func run() async throws {
        let program = try WindowsProgram(url: fileURL(program))
        let advice = MethodAdvice(program: program, engine: workspace.engines.all().first)
        let versions = program.graphics.map { found in
            program.directXVersions.map { GraphicsAPI.directX($0).description }.joined(separator: ", ")
                + (found.contains(.openGL) ? " OpenGL" : "") + (found.contains(.vulkan) ? " Vulkan" : "")
        }
        printTable([
            ["Program:", program.name],
            ["Type:", program.bitness.description + (program.header.isDotNet ? ", .NET" : "")],
            ["Graphics:", versions?.trimmingCharacters(in: .whitespaces) ?? "unknown"],
            ["Method:", advice.recommended.map { "\($0.id.rawValue) (\($0.name))" } ?? "none available"],
            ["Why:", advice.explanation],
            ["DLLs:", program.header.imports.joined(separator: ", ")],
        ])
        if !program.header.delayedImports.isEmpty { print("DLLs loaded later: \(program.header.delayedImports.joined(separator: ", "))") }
        if let problem = program.header.importProblem {
            print("The list of DLLs is incomplete: \(problem). Packed and copy-protected programs often look like this.")
        }
    }
}

// MARK: - Bottles

/// `--sandbox`, `--internet` and `--no-sandbox` for a new bottle.
struct SandboxOptions: ParsableArguments {
    @Flag(inversion: .prefixedNo, help: newBottleSandboxHelp) var sandbox: Bool?
    @Flag(help: "Let programs in the sandbox use the internet and reach your home network. They still can't reach your other files.") var internet = false

    var isGiven: Bool { sandbox != nil || internet }
    var level: SandboxLevel { sandbox == false ? .off : internet ? .withInternet : .on }

    func validate() throws {
        if sandbox == false && internet { throw ValidationError("Programs without the sandbox always reach the internet, so leave out --internet or --no-sandbox.") }
    }
}

/// For every command that makes a bottle.
private let newBottleSandboxHelp: ArgumentHelp = """
    Whether everything in the new bottle runs in the sandbox. Without it, programs can use the internet, and read, \
    change and delete every file you can, not only the game's. Only turn it off for programs you trust.
    """

struct BottleCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bottle", abstract: "Create and manage bottles, the separate Windows environments that programs run in.",
        subcommands: [Create.self, List.self, Rename.self, Duplicate.self, ChangeEngine.self, Sandbox.self, Ports.self, FastSync.self, SnapshotCommand.self, Delete.self])

    struct Create: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Create a bottle.")
        @Argument(help: "A name for the bottle.") var name: String
        @Option(help: "The engine to use. See `bma engine list`.") var engine: String?
        @Option(help: "The graphics method for programs in this bottle.") var method: MethodChoice = .automatic
        @OptionGroup var access: SandboxOptions

        func run() async throws {
            let work = Task {
                try await workspace.bottles.create(name: name, engine: engine, method: method, sandbox: access.level) { printError("\($0.message)...") }
            }
            let signals = onInterrupt { work.cancel() }
            defer { signals.forEach { $0.cancel() } }
            do {
                let bottle = try await work.value
                print("Created \"\(bottle.name)\" in \(bottle.paths.directory.path)")
            } catch is CancellationError {
                printError("Cancelled. Nothing was created.")
                throw ExitCode(130)
            }
        }
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List bottles.")

        func run() async throws {
            let listing = try workspace.bottles.list()
            if listing.bottles.isEmpty && listing.damaged.isEmpty {
                print("There are no bottles yet. Create one with: bma bottle create NAME")
            }
            if !listing.bottles.isEmpty {
                printTable([["NAME", "STATE", "SANDBOX", "METHOD", "ENGINE", "FOLDER"]] + listing.bottles.map { bottle in
                    let state = switch workspace.bottles.activity(bottle.id) {
                    case .stopped: "stopped"
                    case .running(let session): 
                        switch session?.sandbox {
                        case .on: "running (sandbox)"
                        case .withLocalConnections: "running (sandbox, local)"
                        case .withInternet: "running (sandbox, internet)"
                        case .off, nil: "running"
                        }
                    }
                    return [bottle.name, state, BottleCommand.Sandbox.Setting(bottle.settings.sandboxLevel).rawValue, bottle.settings.graphicsMethod.text, bottle.settings.engine ?? "default", bottle.paths.directory.path]
                })
            }
            for damaged in listing.damaged { printError("\nBottle \(damaged.id): \(damaged.error)") }
        }
    }

    struct Rename: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Give a bottle another name.")
        @Argument(help: "The bottle's current name.") var bottle: String
        @Argument(help: "The new name.") var name: String

        func run() async throws {
            let bottle = try workspace.bottles.bottle(named: bottle)
            print("Renamed \"\(bottle.name)\" to \"\(try await workspace.bottles.rename(bottle.id, to: name).name)\"")
        }
    }

    struct Duplicate: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Copy a bottle and everything in it.")
        @Argument(help: "The bottle to copy.") var bottle: String
        @Argument(help: "A name for the copy.") var name: String

        func run() async throws {
            let bottle = try workspace.bottles.bottle(named: bottle)
            let copy = try await workspace.bottles.duplicate(bottle.id, as: name)
            print("Copied \"\(bottle.name)\" to \"\(copy.name)\" in \(copy.paths.directory.path)")
            for folder in copy.settings.folders { print("Both use the same folder for drive \(folder.letter): \(folder.path)") }
        }
    }

    struct ChangeEngine: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "engine", abstract: "Change the engine that runs a bottle's programs.",
            discussion: "Games, saved games and settings stay, and you can change back. It works on a copy, so a failure changes nothing.")
        @Argument(help: "The bottle's name.") var bottle: String
        @Argument(help: "The engine to use. See `bma engine list`.") var engine: String

        func run() async throws {
            let bottle = try workspace.bottles.bottle(named: bottle), engine = try workspace.engines.engine(engine)
            if bottle.settings.engine == engine.id { return print("\"\(bottle.name)\" already uses \(engine.id)") }
            let work = Task { try await workspace.runner.changeEngine(bottle.id, to: engine.id) { printError("\($0.message)...") } }
            let signals = onInterrupt { work.cancel() }
            defer { signals.forEach { $0.cancel() } }
            do {
                _ = try await work.value
                print("\"\(bottle.name)\" uses \(engine.id) now")
            } catch is CancellationError {
                printError("Cancelled. Nothing was changed.")
                throw ExitCode(130)
            }
        }
    }

    struct Sandbox: AsyncParsableCommand {
        enum Setting: String, ExpressibleByArgument, CaseIterable {
            case on, local, internet, off

            init(_ level: SandboxLevel) {
                self = switch level { case .on: .on; case .withLocalConnections: .local; case .withInternet: .internet; case .off: .off }
            }

            var level: SandboxLevel { switch self { case .on: .on; case .local: .withLocalConnections; case .internet: .withInternet; case .off: .off } }
        }

        static let configuration = CommandConfiguration(
            abstract: "Choose what everything in a bottle can reach.",
            discussion: """
                A new bottle uses the sandbox, unless it was made with --no-sandbox. A program that ran in it could have \
                changed the bottle's Windows files. Only let it reach more if you trust everything that has run in it.

                  on        \(SandboxLevel.on.reach)
                  local     \(SandboxLevel.withLocalConnections.reach)
                  internet  \(SandboxLevel.withInternet.reach)
                  off       \(SandboxLevel.off.reach)
                """)
        @Argument(help: "The bottle's name.") var bottle: String
        @Argument(help: "on, local, internet or off.") var setting: Setting

        func run() async throws {
            let bottle = try workspace.bottles.bottle(named: bottle)
            _ = try await workspace.bottles.setSandbox(bottle.id, setting.level)
            print("\"\(bottle.name)\": \(setting.level.name). \(setting.level.reach)" + (setting == .on ? "" : " So can anything that earlier programs left in the bottle."))
            if let caution = try setting.level.caution(workspace.engines.engine(bottle.settings.engine)) { printError("Note: \(caution)") }
        }
    }

    struct Delete: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Delete a bottle and everything in it, including installed programs and saved games.")
        @Argument(help: "The bottle's name, or its ID if its settings are damaged.") var bottle: String
        @Flag(help: "Don't ask for confirmation.") var yes = false

        func run() async throws {
            // A damaged bottle has no readable name, so accept its ID directly.
            let id = try Bottle.ID(bottle) ?? workspace.bottles.bottle(named: bottle).id
            let folders = (try? workspace.bottles.bottle(id))?.settings.folders ?? []
            for folder in folders { print("Its drive \(folder.letter): stays on the Mac, with everything in it: \(folder.path)") }
            if !yes {
                guard isatty(STDIN_FILENO) != 0 else { throw ValidationError("Add --yes to delete a bottle without being asked.") }
                print("Delete \"\(bottle)\" with everything installed and saved in it? This can't be undone. [y/N] ", terminator: "")
                fflush(stdout)
                guard ["y", "yes"].contains(readLine()?.lowercased()) else {
                    print("Nothing was deleted.")
                    return
                }
            }
            try await workspace.bottles.delete(id)
            print("Deleted \"\(bottle)\"")
        }
    }
}

// MARK: - Games

struct GameCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "game", abstract: "Add games to the library that the app shows, and play them.",
        subcommands: [Add.self, Install.self, List.self, Play.self, Window.self, Rename.self, Move.self, Settings.self, Remove.self])

    struct Add: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Copy an installed game into a bottle and list it.",
            discussion: "The original isn't changed. A new bottle runs in the sandbox, without internet, unless you add --internet or --no-sandbox.")
        @Argument(help: "The game's folder, or its .exe file.") var path: String
        @Option(help: "What to call the game. Defaults to the name in its program.") var name: String?
        @Option(help: ArgumentHelp("The program to play, relative to the folder. Defaults to the most likely one.", valueName: "file.exe")) var program: String?
        @Option(help: "Add it to this bottle instead of a new one.") var bottle: String?
        @Option(help: "The engine for a new bottle. Defaults to the best one for the program. See `bma engine list`.") var engine: String?
        @OptionGroup var access: SandboxOptions
        @Option(help: ArgumentHelp("Copy the game into this folder instead of the bottle. The folder becomes a drive of the bottle.", valueName: "folder")) var copyTo: String?
        @Flag(help: "Play the game from its own folder without a copy. The folder becomes a drive of the bottle, and programs there can change it.") var inPlace = false
        @Option(help: "The graphics method.") var method: MethodChoice = .automatic
        @Option(help: "The window's size, such as 1280x720, or \"game\" to let the game decide.") var window = DesktopSize.standard.description
        @Flag(help: "Start that window in full screen.") var fullScreen = false
        @Argument(parsing: .postTerminator, help: "Arguments for the game, after --.") var arguments: [String] = []

        func validate() throws {
            if window != "game" && DesktopSize(window)?.isValid != true { throw ValidationError("\"\(window)\" isn't a size such as 1280x720, or \"game\".") }
            if fullScreen && window == "game" { throw ValidationError("--full-screen needs a window size. With --window game, the game decides.") }
            if inPlace && copyTo != nil { throw ValidationError("--in-place and --copy-to can't be used together.") }
            if bottle != nil && engine != nil { throw ValidationError("An existing bottle keeps its engine, so --engine and --bottle can't be used together.") }
            if bottle != nil && access.isGiven { throw ValidationError("An existing bottle keeps its sandbox setting, so --bottle can't be used with --sandbox, --internet or --no-sandbox. See: bma help bottle sandbox") }
        }

        func run() async throws {
            let scan = try await GameScan.scan(fileURL(path))
            let wanted = program?.replacing("\\", with: "/")
            let chosen = wanted.map { name in scan.candidates.first { $0.relativePath.caseInsensitiveCompare(name) == .orderedSame } } ?? scan.best
            guard let chosen else {
                throw ValidationError("There is no program \(program!) in \(scan.folder.path). Found: \(scan.candidates.map(\.relativePath).joined(separator: ", "))")
            }
            if program == nil && scan.isInstaller { throw ValidationError("\(chosen.relativePath) looks like an installer, not an installed game. If it is the game, name it with --program.") }
            var new = NewGame(scan, program: chosen)
            if let name { new.name = name }
            new.method = method
            if inPlace { new.destination = .inPlace }
            if let copyTo { new.destination = .copy(to: fileURL(copyTo)) }
            if inPlace || copyTo != nil {
                for note in try workspace.bottles.folderNotes(copyTo.map(fileURL) ?? new.source) { printError("Note: \(note.message)") }
            }
            new.desktop = DesktopSize(window)
            new.arguments = arguments
            new.bottle = try bottle.map { try workspace.bottles.bottle(named: $0).id }
            new.sandbox = access.level
            new.engine = engine ?? workspace.engines.recommended(for: chosen.program)?.id
            if bottle == nil, let id = new.engine { printError("Engine: \(id)") }

            let work = Task { [new] in
                try await workspace.bottles.addGame(new) { step in
                    // Copying reports often. Once is enough here.
                    if case .copying(let copy?) = step, copy.copied > 0 { return }
                    printError("\(step.message)...")
                }
            }
            let signals = onInterrupt { work.cancel() }
            defer { signals.forEach { $0.cancel() } }
            do {
                let ref = try await work.value
                if fullScreen { _ = try await workspace.bottles.updateGame(ref.game, in: ref.bottle) { $0.startsInFullScreen = true } }
                let bottle = try workspace.bottles.bottle(ref.bottle)
                print("Added \"\(new.name)\" to the bottle \"\(bottle.name)\" in \(bottle.paths.directory.path)")
            } catch is CancellationError {
                printError("Cancelled. Nothing was added.")
                throw ExitCode(130)
            }
        }
    }

    struct Install: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Run an installer in a new bottle and list the game it installs.",
            discussion: "The bottle uses the sandbox, which has no internet. An installer that downloads something needs --internet. If that isn't enough, --no-sandbox lets it reach all your files too.")
        @Argument(help: "The installer, a .exe or .msi file.") var installer: String
        @Option(help: "What to call the game. Defaults to a name from the installer.") var name: String?
        @Option(help: ArgumentHelp("The installed program to play. Defaults to the most likely one.", valueName: "file.exe")) var program: String?
        @Option(help: "The engine. Defaults to the best one for the installer. See `bma engine list`.") var engine: String?
        @Option(help: ArgumentHelp("A folder that the new bottle sees as drive D:, to install into.", valueName: "folder")) var folder: String?
        @OptionGroup var access: SandboxOptions

        func run() async throws {
            let file = fileURL(installer)
            var new = NewInstallation(name: name ?? NewInstallation.suggestedName(for: file), installer: file, engine: engine, sandbox: access.level)
            if let folder {
                for note in try workspace.bottles.folderNotes(fileURL(folder)) { printError("Note: \(note.message)") }
                new.folder = fileURL(folder)
                printError("The folder is drive D: in the installer. Install the program there.")
            }
            let work = Task { try await workspace.runner.install(new) { step in if case .copying(let copy?) = step, copy.copied > 0 { return } else { printError("\(step.message)...") } } }
            let signals = onInterrupt { work.cancel() }
            let running: RunningProgram
            do {
                running = try await work.value
            } catch is CancellationError {
                printError("Cancelled. Nothing was installed.")
                throw ExitCode(130)
            }
            signals.forEach { $0.cancel() }
            printError("The installer is running. Follow its steps in its window.")
            _ = await follow(running)
            // It may have handed over to another program.
            while workspace.bottles.activity(running.bottle).isRunning { try await Task.sleep(for: .milliseconds(500)) }

            let bottle = try workspace.bottles.bottle(running.bottle), found = try await workspace.bottles.installedPrograms(in: bottle.id)
            let chosen = program.map { name in found.first { $0.path.caseInsensitiveCompare(name) == .orderedSame || $0.program.name.caseInsensitiveCompare(name) == .orderedSame } } ?? found.first
            guard let chosen else {
                printError("\(program.map { "It didn't install \($0)." } ?? "It installed no programs.") Found: \(found.isEmpty ? "nothing" : found.map(\.path).joined(separator: ", "))")
                printError("The bottle \"\(bottle.name)\" is still there. Delete it with: bma bottle delete \"\(bottle.name)\"")
                throw ExitCode(1)
            }
            _ = try await workspace.bottles.finishInstallation(bottle.id, with: chosen, name: name)
            print("Installed \"\(name ?? chosen.name)\" in the bottle \"\(bottle.name)\": \(chosen.path)")
            for other in found where other != chosen && other.role != .support { print("Also installed: \(other.path)") }
        }
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List games.")

        func run() async throws {
            let games = try GameCommand.allGames()
            guard !games.isEmpty else {
                print("There are no games yet. Add one with: bma game add FOLDER")
                return
            }
            let bottles = Dictionary(games.map { ($0.bottle.id, $0.bottle) }) { first, _ in first }.values
            let running = bottles.reduce(into: Set<Game.ID>()) { $0.formUnion(workspace.bottles.runningGames(in: $1, activity: workspace.bottles.activity($1.id))) }
            printTable([["NAME", "STATE", "BOTTLE", "PROGRAM"]] + games.map { bottle, game in
                let isRunning = running.contains(game.id)
                return [game.name, isRunning ? "running" : "stopped", bottle.name, game.program]
            })
        }
    }

    struct Play: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Play a game with its settings.",
            discussion: """
                Waits until it ends and says what happened if it didn't go well. `bma stop BOTTLE` ends it. \
                If the game already runs, it isn't started again and the exit code is 125.
                """)
        @Argument(help: "The game's name.") var game: String
        @Option(help: "The bottle it's in, when several games have this name.") var bottle: String?
        @Flag(help: "Log more, to find out why something fails. This can slow the game down a lot.") var detailedLog = false

        func run() async throws {
            let match = try GameCommand.find(game, bottle: bottle)
            let started = Date.now
            let running = try await start { try await workspace.runner.launch(game: match.game.id, in: match.bottle.id, logDetail: detailedLog ? .detailed : nil) }
            let status = await follow(running)
            let plan = running.plan
            let report = RunReport(name: match.game.name, status: status, duration: Date.now.timeIntervalSince(started), log: running.log.text(), wasStopped: false,
                                   context: .init(program: plan.program, engine: plan.engine, method: plan.method.id, engines: workspace.engines.all()))
            if report.isProblem { printError("\n\(report.title). \(report.message)") }
            throw codeToPassOn(status, failed: report.isProblem)
        }
    }

    struct Window: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show or change the window a game runs in.",
            discussion: """
                With a size, the game runs in one Mac window. You can drag it to any size, and its picture is scaled. \
                The next start puts it back where you left it. With "game", the game opens its own windows.
                """)
        @Argument(help: "The game's name.") var game: String
        @Argument(help: "The size the game sees, such as 1280x720, or \"game\".") var size: String?
        @Flag(inversion: .prefixedNo, help: "Start in full screen, or in a window.") var fullScreen: Bool?
        @Flag(inversion: .prefixedNo, help: "Show Metal's overlay with the frame rate. Only for a game that DXMT draws.") var frameRate: Bool?
        @Option(help: "The most frames a second: 30, 60, 120, or \"game\" for no limit of ours. Only for a game that DXMT draws.") var limit: String?
        @Option(help: "The bottle it's in, when several games have this name.") var bottle: String?

        func validate() throws {
            if let size, size != "game", DesktopSize(size)?.isValid != true { throw ValidationError("\"\(size)\" isn't a size such as 1280x720, or \"game\".") }
            let limits = ["game"] + Game.frameRateLimits.map(String.init)
            if let limit, !limits.contains(limit) { throw ValidationError("--limit can be: \(limits.joined(separator: ", ")).") }
        }

        func run() async throws {
            let match = try GameCommand.find(game, bottle: bottle)
            var current = match.game
            if size != nil || fullScreen != nil || frameRate != nil || limit != nil {
                if fullScreen == true && (size.map { $0 == "game" } ?? (current.desktop == nil)) {
                    throw ValidationError("Full screen needs a window size, such as: bma game window \"\(current.name)\" 1280x720 --full-screen")
                }
                current = try await workspace.bottles.updateGame(current.id, in: match.bottle.id) { [size, fullScreen, frameRate, limit] game in
                    if let size { game.desktop = DesktopSize(size) }
                    if let fullScreen { game.startsInFullScreen = fullScreen }
                    if let frameRate { game.showsFrameRate = frameRate }
                    if let limit { game.frameRateLimit = Int(limit) }
                }
            }
            let engine = try? workspace.engines.engine(match.bottle.settings.engine)
            if current.showsFrameRate {
                print("Frame rate: shown")
                if let program = match.bottle.macURL(windowsPath: current.program).flatMap({ try? WindowsProgram(url: $0) }),
                   let problem = MethodAdvice(program: program, engine: engine).frameRateProblem(current, in: match.bottle.settings) { printError("Note: \(problem)") }
            }
            if let frameRateLimit = current.frameRateLimit {
                print("Frame rate limit: \(frameRateLimit)")
                if let program = match.bottle.macURL(windowsPath: current.program).flatMap({ try? WindowsProgram(url: $0) }),
                   let problem = MethodAdvice(program: program, engine: engine).frameRateLimitProblem(current, in: match.bottle.settings) { printError("Note: \(problem)") }
            }
            guard let desktop = current.desktop else {
                print("Window: decided by the game")
                return
            }
            print("Window: \(desktop), starts \(current.startsInFullScreen ? "in full screen" : "as a window")")
            if let engine, !engine.showsDesktopsAtAnySize {
                printError("Note: \(Engine.windowCaution)")
            }
        }
    }

    struct Rename: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Give a game another name in the library.", discussion: "Its bottle keeps its own name: `bma bottle rename` changes that.")
        @Argument(help: "The game's current name.") var game: String
        @Argument(help: "The new name.") var name: String
        @Option(help: "The bottle it's in, when several games have this name.") var bottle: String?

        func run() async throws {
            let match = try GameCommand.find(game, bottle: bottle)
            let renamed = try await workspace.bottles.updateGame(match.game.id, in: match.bottle.id) { [name] in $0.name = name }
            print("Renamed \"\(match.game.name)\" to \"\(renamed.name)\"")
        }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Take a game off the list.",
            discussion: "Its files stay where they are, unless you add --delete-files. That only works for a folder that BrokeMyArm made.")
        @Argument(help: "The game's name.") var game: String
        @Option(help: "The bottle it's in, when several games have this name.") var bottle: String?
        @Flag(help: "Also delete the game's folder, and saved games in it.") var deleteFiles = false

        func run() async throws {
            let match = try GameCommand.find(game, bottle: bottle)
            let files = try workspace.bottles.files(of: match.game.id, in: match.bottle.id)
            try await workspace.bottles.removeGame(match.game.id, in: match.bottle.id, deletingFiles: deleteFiles)
            let folder = files.folder?.path ?? match.game.program
            print("Removed \"\(match.game.name)\". \(deleteFiles ? "Deleted" : "Its files are still in") \(folder)")
        }
    }

    struct Settings: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show or change a game's own settings.",
            discussion: "Only for games with a recipe that lists some. The game has to be stopped to change them.")
        @Argument(help: "The game's name.") var game: String
        @Argument(help: "The setting to change.") var setting: String?
        @Argument(help: "Its new value.") var value: String?
        @Option(help: "The bottle it's in, when several games have this name.") var bottle: String?

        func validate() throws {
            if setting != nil && value == nil { throw ValidationError("Say what to set \"\(setting!)\" to.") }
        }

        func run() async throws {
            let match = try GameCommand.find(game, bottle: bottle)
            guard let recipe = workspace.recipes.recipe(for: match.game), !recipe.settings.isEmpty else {
                throw ValidationError("There is no recipe with settings for \"\(match.game.name)\".")
            }
            if let setting, let value {
                guard let wanted = recipe.setting(named: setting) else {
                    throw ValidationError("There is no setting \"\(setting)\". Known: \(recipe.settings.map(\.key).joined(separator: ", "))")
                }
                guard let new = wanted.values.first(where: { $0.value == value || $0.label.caseInsensitiveCompare(value) == .orderedSame }) else {
                    throw ValidationError("\(wanted.key) can be: \(wanted.values.map(\.label).joined(separator: ", "))")
                }
                try await workspace.bottles.setGameSetting(wanted, of: recipe, to: new.value, in: match.bottle.id)
                print("\(wanted.label): \(new.label)")
                return
            }
            let current = try workspace.bottles.gameSettings(recipe, in: match.bottle.id)
            printTable([["SETTING", "VALUE", "RECOMMENDED", "WHAT IT DOES"]] + recipe.settings.map { setting in
                [setting.key, current.value(of: setting).map(setting.label(of:)) ?? "not set", setting.recommended.map(setting.label(of:)) ?? "", setting.explanation]
            })
        }
    }

    static func find(_ name: String, bottle: String?) throws -> (bottle: Bottle, game: Game) {
        let matches = try allGames().filter { found in
            found.game.name.caseInsensitiveCompare(name) == .orderedSame && bottle.map { $0.caseInsensitiveCompare(found.bottle.name) == .orderedSame } ?? true
        }
        guard let match = matches.first else { throw ValidationError("There is no game called \"\(name)\". See: bma game list") }
        guard matches.count == 1 else {
            throw ValidationError("Several games are called \"\(name)\". Name the bottle with --bottle: \(matches.map(\.bottle.name).joined(separator: ", "))")
        }
        return match
    }

    fileprivate static func allGames() throws -> [(bottle: Bottle, game: Game)] {
        try workspace.bottles.list().bottles.flatMap { bottle in bottle.settings.games.map { (bottle, $0) } }
    }
}

// MARK: - Running

private func start(_ launch: () async throws -> RunningProgram) async throws -> RunningProgram {
    do {
        return try await launch()
    } catch {
        printError("Error: \(error)")
        throw ExitCode(125)
    }
}

/// Shows what a program prints until it ends. Control-C ends it.
private func follow(_ running: RunningProgram) async -> ExitStatus {
    let plan = running.plan
    printError("Running \(plan.program.name) with \(plan.method.name)\(plan.sandbox == .withInternet ? " in the sandbox with internet" : plan.isSandboxed ? " in the sandbox" : ""). \(plan.methodReason)")
    for note in plan.notes { printError(note) }
    if plan.isSandboxed { printError("To let its programs reach more, see: bma help bottle sandbox") }
    printError("Log: \(running.log.url.path)\n")

    let signals = onInterrupt { Task { await running.terminate() } }
    defer { signals.forEach { $0.cancel() } }
    for await chunk in running.output() { echo(chunk) }
    return await running.waitUntilEnded()
}

/// - Parameter failed: A program in a Windows desktop reports success even if it crashed.
private func codeToPassOn(_ status: ExitStatus, failed: Bool = false) -> ExitCode {
    switch status {
    case .exited(let code): ExitCode(code == 0 && failed ? 1 : code)
    case .killed(let signal): ExitCode(128 + signal)
    }
}

struct Run: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Run a Windows program in a bottle.",
        discussion: """
            Waits for the program and exits with its exit code. macOS keeps only the lowest 8 bits \
            of a Windows exit code. If the program couldn't be started, the exit code is 125.
            """)

    @Argument(help: "The bottle's name.") var bottle: String
    @Argument(help: ArgumentHelp("The program, as a Mac path or a path on one of the bottle's drives such as 'C:\\Game\\game.exe'.", valueName: "file.exe")) var program: String
    @Option(help: "The graphics method. Defaults to the bottle's setting.") var method: MethodChoice?
    @Flag(help: "Use the chosen method even if it probably won't work.") var force = false
    @Flag(help: "Log more, to find out why something fails. This can slow the program down a lot.") var detailedLog = false
    @Flag(help: "Block the network and personal files, now and for every later run in this bottle. Use this for programs you don't trust.") var sandbox = false
    @Argument(parsing: .postTerminator, help: "Arguments for the program, after --.") var arguments: [String] = []

    func run() async throws {
        let running = try await start {
            let bottle = try workspace.bottles.bottle(named: bottle)
            return try await workspace.runner.launch(
                LaunchRequest(program: program, arguments: arguments, method: method, forceMethod: force, isSandboxed: sandbox, logDetail: detailedLog ? .detailed : nil), in: bottle.id)
        }
        throw codeToPassOn(await follow(running))
    }
}

struct Stop: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Force quit every program in a bottle. Unsaved progress is lost.")
    @Argument(help: "The bottle's name.") var bottle: String

    func run() async throws {
        let bottle = try workspace.bottles.bottle(named: bottle)
        print(try await workspace.runner.stop(bottle.id) ? "Stopped \"\(bottle.name)\"" : "\"\(bottle.name)\" wasn't running")
    }
}

struct Logs: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show the log of a program that ran in a bottle, by default the last one.")
    @Argument(help: "The bottle's name.") var bottle: String
    @Flag(help: "List all of the bottle's logs instead of showing one.") var list = false
    @Flag(help: "Keep showing new messages until you press Control-C.") var follow = false
    @Option(help: "Which log, by its file name from --list.") var log: String?
    @Option(help: "Only lines with this text, ignoring case.") var search: String?
    @Option(help: "Only lines that matter at least this much: info, warning or error.") var severity: LogSeverity?
    @Option(help: "Only lines from this program, such as game.exe.") var program: String?
    @Flag(help: "Start each line with its time and program.") var times = false
    @Option(help: "Start at this position, which --positions shows.") var from: Int64?
    @Flag(help: "Start each line with its position.") var positions = false

    func run() async throws {
        let bottle = try workspace.bottles.bottle(named: bottle)
        let logs = workspace.runner.logs(bottle.id)
        if list {
            for log in logs { print(log.url.path) }
            return
        }
        guard let newest = logs.first else { throw CoreError.noLogs(bottle: bottle.name) }
        let chosen: LogFile
        if let log {
            guard let found = logs.first(where: { $0.url.lastPathComponent == log }) else { throw ValidationError("There is no log \"\(log)\". --list shows them.") }
            chosen = found
        } else {
            chosen = newest
        }
        let filter = LogFilter(severity: severity, program: program, text: search ?? "")
        // Without any of these, what the programs printed comes out as it was.
        if filter.isEmpty && !times && !positions && from == nil {
            let once = !follow
            for await chunk in chosen.follow(until: { once }) { echo(chunk) }
            return
        }
        let reader = LogReader(chosen)
        var position = from ?? 0
        while true {
            let page = reader.read(.later, from: position, limit: 1000, matching: filter)
            for line in page.lines {
                var text = positions ? "\(line.position)  " : ""
                if times, let time = line.time { text += time.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().second().secondFraction(.fractional(3))) + " " }
                if times, let program = line.program { text += "[\(program)] " }
                echo(Data((text + line.text + "\n").utf8))
            }
            position = page.end
            if page.isAtEnd {
                if !follow || !chosen.isBeingWritten { return }
                try await Task.sleep(for: .milliseconds(200))
            }
        }
    }
}

extension LogSeverity: ExpressibleByArgument {
    public init?(argument: String) {
        switch argument {
        case "info": self = .info
        case "warning": self = .warning
        case "error": self = .error
        default: return nil
        }
    }
    public static var allValueStrings: [String] { ["info", "warning", "error"] }
}

/// Calls `action` on Control-C, a request to quit or a closed Terminal window,
/// instead of ending at once.
func onInterrupt(_ action: @escaping @Sendable () -> Void) -> [any DispatchSourceSignal] {
    [SIGINT, SIGTERM, SIGHUP].compactMap { number in
        // Leave a signal alone if we were started with it ignored, as nohup does.
        var current = sigaction()
        sigaction(number, nil, &current)
        if unsafeBitCast(current.__sigaction_u.__sa_handler, to: Int.self) == unsafeBitCast(SIG_IGN, to: Int.self) { return nil }
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler(handler: action)
        source.resume()
        return source
    }
}
