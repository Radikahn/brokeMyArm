import BrokeMyArmCore
import SwiftUI

/// The window about new versions. It isn't a sheet, which would keep the app from
/// quitting when the update asks it to.
public struct UpdateView: View {
    let model: AppModel
    public init(model: AppModel) { self.model = model }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .padding(20)
            .frame(width: 440, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var content: some View {
        switch model.appUpdates.screen {
        case .looking:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Looking for a new version…")
            }
        case .upToDate(let version):
            heading("BrokeMyArm \(version) is up to date.")
            buttons { close("OK").keyboardShortcut(.defaultAction) }
        case .offer(let update):
            offer(update)
        case .installing(let update, let step):
            heading("Updating to BrokeMyArm \(update.version)")
            ProgressView(value: step.fraction) { Text(step.message) }
            Text("This can take a few minutes. BrokeMyArm then quits and opens again.").font(.callout).foregroundStyle(.secondary)
            buttons { if step != .installing { Button("Stop") { model.cancelUpdate() } } }
        case .failed(let title, let message, let update):
            heading(title)
            Text(message).textSelection(.enabled)
            buttons {
                close("Close")
                Button("Try Again") {
                    if let update { model.installUpdate(update) } else { model.checkForUpdates() }
                }.keyboardShortcut(.defaultAction)
            }
        case .finished(let outcome):
            finished(outcome)
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder private func offer(_ update: AppUpdate) -> some View {
        heading(update.title(installed: model.appUpdates.version))
        news(update)
        Text(AppUpdate.whatHappens).font(.callout).foregroundStyle(.secondary)
        let blocker = model.updateBlocker
        if let blocker { Label(blocker, systemImage: "pause.circle").font(.callout).foregroundStyle(.orange) }
        buttons {
            close("Not Now")
            Button("Update") { model.installUpdate(update) }.keyboardShortcut(.defaultAction).disabled(blocker != nil)
        }
    }

    @ViewBuilder private func finished(_ outcome: UpdateOutcome) -> some View {
        if outcome.result == .installed {
            heading("BrokeMyArm \(outcome.update.version) is installed.")
            news(outcome.update)
            if outcome.asksForPermissions { Text(UpdateOutcome.asksAgain).font(.callout).foregroundStyle(.secondary) }
        } else {
            heading("BrokeMyArm wasn't updated")
            Text(outcome.message).textSelection(.enabled)
        }
        buttons { close("OK").keyboardShortcut(.defaultAction) }
    }

    private func heading(_ text: String) -> some View { Text(text).font(.title3.bold()).accessibilityAddTraits(.isHeader) }

    private func news(_ update: AppUpdate) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(update.whatItBrings, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("•").accessibilityHidden(true)
                    Text(line)
                }
            }
        }
    }

    private func buttons(@ViewBuilder _ content: () -> some View) -> some View {
        HStack {
            Spacer()
            content()
        }
    }

    private func close(_ title: String) -> some View { Button(title) { model.closeUpdate() }.keyboardShortcut(.cancelAction) }
}

/// The quiet line at the bottom of the library when there is something new.
struct UpdateLine: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let text {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle").foregroundStyle(.tint).accessibilityHidden(true)
                Text(text).font(.callout)
                Spacer()
                Button(model.appUpdates.installation == nil ? "What's New…" : "Show") {
                    model.showUpdate()
                    openWindow(id: "update")
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 8)
            .background(.bar)
        }
    }

    private var text: String? {
        if case .installing(let update, _) = model.appUpdates.screen { return "Updating to BrokeMyArm \(update.version)…" }
        guard let update = model.offeredUpdate else { return nil }
        let title = update.title(installed: model.appUpdates.version)
        let running = model.appUpdates.running
        return running.isEmpty ? title : "\(title) You can install it after you quit \(running.formatted(.list(type: .and)))."
    }
}
