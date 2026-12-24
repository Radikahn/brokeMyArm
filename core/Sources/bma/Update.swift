import ArgumentParser
import BrokeMyArmCore
import Foundation

struct Update: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Look for a new version of BrokeMyArm, and install it.",
        discussion: """
            Shows what a new version brings and asks before it installs it. BrokeMyArm quits and opens again. \
            Games have to be closed for that, and nothing in the library changes.
            """)

    @Flag(help: "Only say whether there is something new.") var check = false
    @Flag(help: "Install it without asking.") var yes = false

    func run() async throws {
        let updater = workspace.updater
        guard let update = try await updater.check() else {
            print("BrokeMyArm \(updater.installed?.version ?? "") is up to date.")
            return
        }
        print(update.title(installed: updater.installed?.version))
        for line in update.whatItBrings { print("  - \(line)") }
        fflush(stdout)
        if check { return }
        if !yes {
            guard isatty(STDIN_FILENO) != 0 else { throw ValidationError("Add --yes to install it without being asked.") }
            print("\nInstall it? BrokeMyArm quits and opens again. [y/N] ", terminator: "")
            fflush(stdout)
            guard ["y", "yes"].contains(readLine()?.lowercased()) else {
                print("Nothing was changed.")
                return
            }
        }
        let shown = ProgressLine()
        let outcome = try await updater.install(update, inFront: false) { step in
            if case .building(let part) = step { shown.show(step.message, detail: " \(Int(part * 100))%") } else { shown.show(step.message) }
        }
        shown.end()
        print(outcome.message)
    }
}

/// Progress on standard error. On a terminal, one line that changes. Elsewhere, one line
/// for each step.
final class ProgressLine: @unchecked Sendable {
    private let isTerminal = isatty(STDERR_FILENO) != 0
    private let lock = NSLock()
    private var last = ""

    func show(_ message: String, detail: String = "") {
        let line = isTerminal ? message + detail : message
        let isNew = lock.withLock {
            defer { last = line }
            return last != line
        }
        guard isNew else { return }
        try? FileHandle.standardError.write(contentsOf: Data((isTerminal ? "\r\u{1B}[K\(line)" : "\(line)\n").utf8))
    }

    func end() { if isTerminal { printError("") } }
}
