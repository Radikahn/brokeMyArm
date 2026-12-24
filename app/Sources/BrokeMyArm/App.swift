import BrokeMyArmCore
import BrokeMyArmUI
import SwiftUI

/// The app, or the helper that puts a new version in its place.
@main
enum Main {
    static func main() {
        AppVersion.note()
        if CommandLine.arguments.contains(UpdateHelper.argument) { FinishingUpdate.run(.standard()) }
        BrokeMyArmApp.main()
    }
}

struct BrokeMyArmApp: App {
    @NSApplicationDelegateAdaptor private var delegate: Delegate

    var body: some Scene { AppScenes(model: delegate.model) }
}

final class Delegate: AppDelegate {
    override class func makeModel() -> AppModel { AppModel(workspace: .standard()) }
}
