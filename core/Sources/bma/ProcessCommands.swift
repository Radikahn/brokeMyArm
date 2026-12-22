import ArgumentParser
import BrokeMyArmCore
import Foundation

struct Processes: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "ps", abstract: "List the Windows programs that are running, whatever started them.")
    @Argument(help: "The bottle's name. Leave it out for all bottles.") var bottle: String?
    @Flag(help: "Also list the parts of Windows that run in the background.") var all = false

    func run() async throws {
        let bottles = try bottle.map { [try workspace.bottles.bottle(named: $0)] } ?? workspace.bottles.list().bottles
        let found = workspace.bottles.processes(in: bottles.map(\.id))
        let rows = bottles.flatMap { bottle in
            (found[bottle.id] ?? []).filter { all || !$0.isPartOfWindows }.map { process in
                [String(process.pid), process.started.formatted(date: .omitted, time: .standard), bottle.name, process.program]
            }
        }
        if rows.isEmpty { printError("No Windows programs are running.") } else { printTable(rows) }
    }
}

struct Quit: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "End one program and leave the rest of its bottle running. Unsaved progress is lost.")
    @Argument(help: "The bottle's name.") var bottle: String
    @Argument(help: "The program's number in `bma ps`, or its name, such as game.exe.") var program: String

    func run() async throws {
        let bottle = try workspace.bottles.bottle(named: bottle)
        let processes = workspace.bottles.processes(in: bottle.id).filter {
            String($0.pid) == program || $0.name.compare(program, options: .caseInsensitive) == .orderedSame
        }
        guard !processes.isEmpty else { throw ValidationError("\(program) isn't running in \"\(bottle.name)\". `bma ps` lists what is.") }
        for process in processes {
            try await workspace.runner.quit(process, in: bottle.id)
            print("Ended \(process.name)")
        }
    }
}
