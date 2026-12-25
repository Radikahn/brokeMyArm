import ArgumentParser
import BrokeMyArmCore
import Foundation

extension BottleCommand {
    struct Ports: AsyncParsableCommand {
        /// Such as `27510` or `27510,27511`.
        struct Numbers: ExpressibleByArgument {
            let all: [Int]
            init?(argument: String) {
                let numbers = argument.split(separator: ",", omittingEmptySubsequences: false).map { Int($0) }
                all = numbers.compactMap(\.self)
                if all.count < numbers.count { return nil }
            }
        }

        static let configuration = CommandConfiguration(
            abstract: "Let programs in a bottle talk to what waits at UDP ports on this Mac.",
            discussion: """
                The sandbox closes them otherwise. This is for mods with which people play together: the game stays \
                without internet, and a helper on this Mac passes on what it sends.

                With --helper, BrokeMyArm runs that program for as long as something runs in the bottle. It has a sandbox \
                of its own: it can read the folder that it's in, look up names, and send UDP packets to any address. What \
                it prints is in the game's log. It has to wait at 127.0.0.1, or the home network reaches it too.

                  bma bottle ports "My game" 27510 --helper ~/Relay/relay -- --port 27510

                This replaces what was set before, and the bottle has to be stopped. Without ports it only shows them.
                """)
        @Argument(help: "The bottle's name.") var bottle: String
        @Argument(help: "The port, from \(LocalPorts.range.lowerBound) to \(LocalPorts.range.upperBound), or several with commas between them.") var ports: Numbers?
        @Option(help: ArgumentHelp("A program for the Mac to run beside the bottle's programs. It needs a folder of its own.", valueName: "file")) var helper: String?
        @Flag(help: "Close all ports, and don't run the helper any more.") var none = false
        @Flag(help: "Show them as JSON.") var json = false
        @Argument(parsing: .postTerminator, help: "Arguments for the helper, after --.") var arguments: [String] = []

        func validate() throws {
            if none && (ports != nil || helper != nil) { throw ValidationError("--none closes all ports, so it can't be used with a port or --helper.") }
            if helper != nil && ports == nil { throw ValidationError("The helper needs a port to wait at.") }
            if helper == nil && !arguments.isEmpty { throw ValidationError("What comes after -- is for the helper. Add --helper too.") }
        }

        func run() async throws {
            var bottle = try workspace.bottles.bottle(named: bottle)
            if none || ports != nil {
                let helper = helper.map { PortHelper(program: fileURL($0).path, arguments: arguments) }
                bottle = try await workspace.bottles.setPorts(bottle.id, ports.map { LocalPorts(udp: $0.all, helper: helper) })
            }
            let now = Report(bottle)
            if json {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                return print(String(decoding: try encoder.encode(now), as: UTF8.self))
            }
            print("\"\(bottle.name)\" " + (bottle.settings.ports.map { "reaches UDP \($0.udp.count == 1 ? "port" : "ports") \($0.text) on this Mac" } ?? "has no ports on this Mac"))
            if let helper = now.helper { print("Beside it runs: \(ArgumentText.join([helper.program] + helper.arguments))") }
            if let problem = now.problem { printError("The helper can't run: \(problem).") }
        }

        private struct Report: Encodable {
            let udp: [Int]
            let helper: PortHelper?
            /// Why the helper can't run.
            let problem: String?

            init(_ bottle: Bottle) {
                udp = bottle.settings.ports?.udp ?? []
                helper = bottle.settings.ports?.helper
                problem = helper.flatMap(workspace.bottles.problem)
            }
        }
    }
}
