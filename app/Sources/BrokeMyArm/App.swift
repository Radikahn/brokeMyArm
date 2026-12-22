import BrokeMyArmUI
import SwiftUI

@main
struct BrokeMyArmApp: App {
    @NSApplicationDelegateAdaptor private var delegate: Delegate

    var body: some Scene { AppScenes(model: delegate.model) }
}

final class Delegate: AppDelegate {
    override class func makeModel() -> AppModel { AppModel(workspace: .standard()) }
}
