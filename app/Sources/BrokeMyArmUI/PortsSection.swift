import BrokeMyArmCore
import SwiftUI

/// What a bottle's programs reach on this Mac itself, and the program that runs beside
/// them. It's only there while something is set. That takes `bma` or an assistant, for
/// example for a mod. Here a person sees it and can turn it off.
struct PortsSection: View {
    let bottle: Bottle
    let model: AppModel
    let isBusy: Bool
    @State private var problem: String?

    var body: some View {
        if let ports = bottle.settings.ports {
            Section("On This Mac") {
                LabeledContent {
                    Button("Turn Off") { Task { await model.closePorts(of: bottle.id) } }
                        .disabled(isBusy)
                        .help(isBusy ? "Stop what runs in the bottle first" : "Close \(name(ports)), and don't run anything beside the game any more")
                } label: {
                    Text(ports.helper?.name ?? name(ports))
                    if let helper = ports.helper {
                        Text((helper.program as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                            .help(ArgumentText.join([helper.program] + helper.arguments))
                    }
                }
                FootNote(text: explanation(ports))
                if let problem, let helper = ports.helper { FootNote(text: "\(helper.name) can't run: \(problem).", isWarning: true) }
            }
            .task(id: "\(ports) \(isBusy)") { problem = await model.helperProblem(bottle) }
        }
    }

    private func name(_ ports: LocalPorts) -> String { "UDP \(ports.udp.count == 1 ? "port" : "ports") \(ports.text)" }

    private func explanation(_ ports: LocalPorts) -> String {
        guard let helper = ports.helper else { return "Programs in the bottle can talk to whatever waits at \(name(ports)) on this Mac." }
        return "This program runs for as long as something runs in the bottle. What the game sends to \(name(ports)) on this Mac reaches it, "
            + "and \(helper.name) can pass that on to the internet and your home network."
    }
}
