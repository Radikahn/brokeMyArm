import AppKit
import BrokeMyArmCore

/// Runs the app as the helper that replaces it with a new version. Shows no window and no
/// icon in the Dock. See `UpdateHelper`.
@MainActor
public enum FinishingUpdate {
    public static func run(_ workspace: Workspace) -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task {
            await UpdateHelper(workspace.updater, control: MacAppControl()).run()
            exit(0)
        }
        NSApplication.shared.run()
        exit(0)
    }
}

private struct MacAppControl: AppControl {
    func quit(_ process: Int32) { NSRunningApplication(processIdentifier: process)?.terminate() }
}
