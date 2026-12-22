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
            """,
        subcommands: [Engines.self, Methods.self, Inspect.self, BottleCommand.self, Run.self, Stop.self, Logs.self])
}

let workspace = Workspace.standard()

extension MethodChoice: ExpressibleByArgument {
    public init?(argument: String) { self.init(argument) }
    public static var allValueStrings: [String] { allTexts }
    public var defaultValueDescription: String { text }
}

private func fileURL(_ path: String) -> URL { URL(filePath: path) }

// MARK: - Looking around

struct Engines: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List installed engines, the software that runs Windows programs.")

    func run() async throws {
        let engines = workspace.engines.all()
        guard !engines.isEmpty else { throw CoreError.noEngines(directory: workspace.engines.directory.path) }
        for (index, engine) in engines.enumerated() {
            print("\(engine.id)\(index == 0 ? "  (default)" : "")")
            print("  Runs:      \(engine.bitness.sorted().map(\.description).joined(separator: " and ")) programs")
            print("  Graphics:  \(GraphicsMethod.all.filter { engine.methods.contains($0.id) }.map(\.name).joined(separator: ", "))")
            if let components = engine.manifest?.components, !components.isEmpty {
                print("  Contains:  \(components.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
            }
            for limitation in engine.limitations { print("  Note:      \(limitation.reason)") }
            if let warning = engine.warning { print("  Warning:   \(warning)") }
        }
    }
}

struct Methods: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List graphics methods, or show which ones suit a program.")

    @Option(name: .customLong("for"), help: ArgumentHelp("Show which methods can run this program.", valueName: "file.exe"))
    var program: String?
    @Option(help: "The engine to check. Defaults to the first one that `bma engines` lists.")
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

struct BottleCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bottle", abstract: "Create and manage bottles, the separate Windows environments that programs run in.",
        subcommands: [Create.self, List.self, Rename.self, Duplicate.self, Sandbox.self, Delete.self])

    struct Create: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Create a bottle.")
        @Argument(help: "A name for the bottle.") var name: String
        @Option(help: "The engine to use. See `bma engines`.") var engine: String?
        @Option(help: "The graphics method for programs in this bottle.") var method: MethodChoice = .automatic

        func run() async throws {
            let work = Task {
                try await workspace.bottles.create(name: name, engine: engine, method: method) { printError("\($0.message)...") }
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
                    case .running(let session): session?.isSandboxed == true ? "running (sandbox)" : "running"
                    }
                    return [bottle.name, state, bottle.settings.sandbox ? "on" : "off", bottle.settings.graphicsMethod.text, bottle.settings.engine ?? "default", bottle.paths.directory.path]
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
        }
    }

    struct Sandbox: AsyncParsableCommand {
        enum Setting: String, ExpressibleByArgument, CaseIterable { case on, off }

        static let configuration = CommandConfiguration(
            abstract: "Turn the sandbox on or off for everything in a bottle.",
            discussion: """
                A bottle stays sandboxed after its first run with --sandbox, because that program could have \
                changed the bottle's Windows files. Only turn the sandbox off if you trust everything that has run in it.
                """)
        @Argument(help: "The bottle's name.") var bottle: String
        @Argument(help: "on or off.") var setting: Setting

        func run() async throws {
            let bottle = try workspace.bottles.bottle(named: bottle)
            _ = try await workspace.bottles.setSandboxed(bottle.id, setting == .on)
            print(setting == .on
                ? "Programs in \"\(bottle.name)\" now always run in the sandbox."
                : "Programs in \"\(bottle.name)\" now run without the sandbox. They can reach your files and the network, and so can anything that earlier programs left in the bottle.")
        }
    }

    struct Delete: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Delete a bottle and everything in it, including installed programs and saved games.")
        @Argument(help: "The bottle's name, or its ID if its settings are damaged.") var bottle: String
        @Flag(help: "Don't ask for confirmation.") var yes = false

        func run() async throws {
            // A damaged bottle has no readable name, so accept its ID directly.
            let id = try Bottle.ID(bottle) ?? workspace.bottles.bottle(named: bottle).id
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

// MARK: - Running

struct Run: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Run a Windows program in a bottle.",
        discussion: """
            Waits for the program and exits with its exit code. macOS keeps only the lowest 8 bits \
            of a Windows exit code. If the program couldn't be started, the exit code is 125.
            """)

    @Argument(help: "The bottle's name.") var bottle: String
    @Argument(help: ArgumentHelp("The program, as a Mac path or a path in the bottle such as 'C:\\Game\\game.exe'.", valueName: "file.exe")) var program: String
    @Option(help: "The graphics method. Defaults to the bottle's setting.") var method: MethodChoice?
    @Flag(help: "Use the chosen method even if it probably won't work.") var force = false
    @Flag(help: "Block the network and personal files, now and for every later run in this bottle. Use this for programs you don't trust.") var sandbox = false
    @Argument(parsing: .postTerminator, help: "Arguments for the program, after --.") var arguments: [String] = []

    func run() async throws {
        let running: RunningProgram
        do {
            let bottle = try workspace.bottles.bottle(named: bottle)
            running = try await workspace.runner.launch(
                LaunchRequest(program: program, arguments: arguments, method: method, forceMethod: force, isSandboxed: sandbox), in: bottle.id)
        } catch {
            printError("Error: \(error)")
            throw ExitCode(125)
        }
        let plan = running.plan
        printError("Running \(plan.program.name) with \(plan.method.name)\(plan.isSandboxed ? " in the sandbox" : ""). \(plan.methodReason)")
        for note in plan.notes { printError(note) }
        if plan.isSandboxed { printError("To turn the sandbox off, see: bma help bottle sandbox") }
        printError("Log: \(running.log.url.path)\n")

        let signals = onInterrupt { Task { await running.terminate() } }
        defer { signals.forEach { $0.cancel() } }
        for await chunk in running.output() { echo(chunk) }
        switch await running.waitUntilEnded() {
        case .exited(let code): throw ExitCode(code)
        case .killed(let signal): throw ExitCode(128 + signal)
        }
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
    static let configuration = CommandConfiguration(abstract: "Show the log of the last program that ran in a bottle.")
    @Argument(help: "The bottle's name.") var bottle: String
    @Flag(help: "List all of the bottle's logs instead of showing the last one.") var list = false
    @Flag(help: "Keep showing new messages until you press Control-C.") var follow = false

    func run() async throws {
        let bottle = try workspace.bottles.bottle(named: bottle)
        let logs = workspace.runner.logs(bottle.id)
        if list {
            for log in logs { print(log.url.path) }
            return
        }
        guard let last = logs.first else { throw CoreError.noLogs(bottle: bottle.name) }
        let once = !follow
        for await chunk in last.follow(until: { once }) { echo(chunk) }
    }
}

/// Calls `action` on Control-C, a request to quit or a closed Terminal window,
/// instead of ending at once.
private func onInterrupt(_ action: @escaping @Sendable () -> Void) -> [any DispatchSourceSignal] {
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
