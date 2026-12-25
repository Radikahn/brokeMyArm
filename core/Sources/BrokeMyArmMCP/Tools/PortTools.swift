import BrokeMyArmCore
import Foundation

extension Tool {
    static let ports = [setPorts]

    private static let setPorts = Tool(
        "set_ports", title: "Open ports on this Mac to a bottle", .changes,
        """
        Lets programs in a sandboxed bottle talk to what waits at UDP ports on this Mac, for example for a mod to play together. The internet and everything else \
        stay closed. With helper, BrokeMyArm also runs a program for the Mac for as long as something runs in the bottle, to wait at these ports and pass on what \
        the game sends. That has a sandbox of its own: it can read its folder, look up names and send UDP packets to any address, nothing else. It has to wait at \
        127.0.0.1. Each call states everything, and what it leaves out is closed. The person is asked before anything is added, and nothing may be running in the \
        bottle. get_bottle shows what is set, and the game's log what the helper prints.
        """,
        parameters: [
            .bottle, .numbers("ports", "The UDP ports. An empty list closes them all.", in: LocalPorts.range).required,
            .text("helper", "The full path of the helper. It has to be a program, not a script, in a folder of its own that no bottle has as a drive."),
            .texts("helper_arguments", "What the helper gets on its command line."),
        ]
    ) { call in
        let bottle = try call.bottle(), now = bottle.settings.ports, udp = call.numbers("ports") ?? []
        let file = try call.helper(), arguments = call.texts("helper_arguments") ?? []
        if udp.isEmpty && file != nil { throw ToolError("The helper needs a port to wait at. An empty list of ports closes them all.") }
        if file == nil && !arguments.isEmpty { throw ToolError("\"helper_arguments\" are for a helper, so pass \"helper\" too.") }
        let new = udp.isEmpty ? nil : LocalPorts(udp: udp, helper: file.map { PortHelper(program: $0.url.path, arguments: arguments) })
        if new == now { return ["bottle": .name(bottle.name), "ports": .ports(of: bottle, call.workspace.bottles) ?? "none", "note": "It was already so."] }
        // Before the person is asked, and again after it.
        if let helper = new?.helper, let problem = call.workspace.bottles.problem(with: helper) { throw CoreError.helperNotAllowed(path: helper.program, reason: problem) }
        return try await call.job("Change the ports of \(bottle.name)") { job in
            if let new, new.helper != nil && new.helper != now?.helper || !Set(new.udp).isSubset(of: now?.udp ?? []) {
                try await call.ask(job, about: bottle, "Let \"\(bottle.name)\" use ports on this Mac?", message: Tool.question(new))
                try file?.requireSame()
            }
            let changed = try await call.workspace.bottles.setPorts(bottle.id, new)
            return ["bottle": .name(changed.name), "ports": .ports(of: changed, call.workspace.bottles) ?? "none"]
        }
    }

    private static func question(_ ports: LocalPorts) -> String {
        let one = ports.udp.count == 1
        return "Programs in this bottle will be able to talk to whatever waits at UDP \(one ? "port" : "ports") \(ports.text) on this Mac."
            + (ports.helper.map { helper in
                "\n\nBeside them, this program for the Mac will run. It can read everything in the folder that it's in, and send that, and what they pass to it, to the "
                    + "internet and your home network:\n\n" + PlainText.visible(ArgumentText.join([helper.program] + helper.arguments))
            } ?? "")
    }
}

extension JSON {
    /// Nil if none are open.
    static func ports(of bottle: Bottle, _ store: BottleStore) -> JSON? {
        bottle.settings.ports.map { ports in
            .fields([
                "udp": .array(ports.udp.map(JSON.int)), "helper": ports.helper.map { .name($0.program) }, "helper_arguments": ports.helper.map { .array($0.arguments.map(JSON.name)) },
                "helper_problem": ports.helper.flatMap(store.problem).map(JSON.name),
            ])
        }
    }
}

extension ToolCall {
    /// Links are followed first, so that the person is asked about the program that runs.
    fileprivate func helper() throws -> AskedFile? {
        guard let path = text("helper").map({ ($0 as NSString).expandingTildeInPath }) else { return nil }
        guard path.hasPrefix("/") else { throw ToolError("\"helper\" has to be a full path, such as /Users/me/Relay/relay.") }
        return try AskedFile(URL(filePath: path))
    }
}
