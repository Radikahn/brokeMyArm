import ArgumentParser
import BrokeMyArmCore
import Foundation

/// The software that runs Windows programs.
struct Engines: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "engine", abstract: "See, install and remove engines, the software that runs Windows programs.",
        subcommands: [List.self, Install.self, Remove.self], defaultSubcommand: List.self, aliases: ["engines"])

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the installed engines and the ready-made ones that can be installed.")

        func run() async throws {
            let installed = try await workspace.bottles.installedEngines()
            if installed.isEmpty { print("No engine is installed. Install one with: bma engine install\n") }
            for (index, item) in installed.enumerated() {
                let engine = item.engine
                print("\(engine.id)\(index == 0 ? "  (default)" : "")")
                if let purpose = engine.purpose { print("  \(purpose)") }
                print("  Runs:      \(engine.bitness.sorted().map(\.description).joined(separator: " and ")) programs")
                print("  Graphics:  \(GraphicsMethod.all.filter { engine.methods.contains($0.id) }.map(\.name).joined(separator: ", "))")
                if !engine.abilities.isEmpty { print("  Can:       \(engine.abilities.joined(separator: ", "))") }
                if let size = item.size { print("  Size:      \(size.formatted(.byteCount(style: .file)))") }
                print("  Used by:   \(item.bottles.isEmpty ? "no bottle" : item.bottles.joined(separator: ", "))")
                if let components = engine.manifest?.components, !components.isEmpty {
                    print("  Contains:  \(components.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
                }
                for limitation in engine.limitations { print("  Note:      \(limitation.reason)") }
                if let warning = engine.warning { print("  Warning:   \(warning)") }
            }
            guard let available = try? await workspace.engineInstaller.available() else { return }
            let missing = available.filter { ready in !installed.contains { $0.id == ready.id } }
            if missing.isEmpty { return }
            print("\nCan be installed with `bma engine install NAME`:")
            for ready in missing {
                print("\(ready.name)\(ready.isRecommended ? "  (recommended)" : "")")
                print("  \(ready.purpose)")
                print("  Downloads \(ready.downloadSize.formatted(.byteCount(style: .file))), takes \(ready.installedSize.formatted(.byteCount(style: .file))).")
            }
        }
    }

    struct Install: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Download and install a ready-made engine.")

        @Argument(help: "Its name, as `bma engine list` shows it. The default is the recommended one.") var name: String?

        func run() async throws {
            let wanted: String
            if let name {
                wanted = name
            } else {
                wanted = try await workspace.engineInstaller.available().first?.name ?? ""
            }
            let isTerminal = isatty(STDERR_FILENO) != 0
            let shown = Shown()
            let engine = try await workspace.engineInstaller.install(wanted) { step in
                var line = step.message
                if case .downloading(let progress) = step { line += " \(Int(progress.fraction * 100))%" }
                // On a terminal, one line that changes. Elsewhere, one line for each step.
                guard shown.changed(to: isTerminal ? line : step.message) else { return }
                let text = isTerminal ? "\r\u{1B}[K\(line)" : "\(step.message)\n"
                try? FileHandle.standardError.write(contentsOf: Data(text.utf8))
            }
            if isTerminal { printError("") }
            print("Installed \(engine.id)")
        }

        private final class Shown: @unchecked Sendable {
            private let lock = NSLock()
            private var last = ""
            func changed(to text: String) -> Bool {
                lock.withLock {
                    defer { last = text }
                    return last != text
                }
            }
        }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Delete an installed engine. Refused while a bottle uses it.")

        @Argument(help: "The engine, as `bma engine list` shows it.") var engine: String
        @Flag(help: "Don't ask for confirmation.") var yes = false

        func run() async throws {
            let wanted = try workspace.engines.engine(engine)
            if !yes {
                guard isatty(STDIN_FILENO) != 0 else { throw ValidationError("Add --yes to remove an engine without being asked.") }
                print("Remove \(wanted.displayName) (\(wanted.id))? Installing it again means downloading or building it again. [y/N] ", terminator: "")
                fflush(stdout)
                guard ["y", "yes"].contains(readLine()?.lowercased()) else {
                    print("Nothing was removed.")
                    return
                }
            }
            try await workspace.bottles.removeEngine(wanted.id)
            print("Removed \(wanted.id)")
        }
    }
}
