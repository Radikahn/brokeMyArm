import AppKit
import AppSamples
import BrokeMyArmUI
import SwiftUI
import Synchronization

/// One thing that people do with the app, from its start.
struct Check: Sendable {
    let name: String
    var hasEngines = true
    /// Whether a new version of the app is on offer.
    var hasUpdate = false
    /// Runs before the app starts, to fill the library.
    var prepare: @MainActor @Sendable (Samples) async throws -> Void = { _ in }
    let steps: @Sendable (Driver) throws -> Void

    static let all = libraryChecks + playingChecks + settingsChecks + speedChecks + bottleChecks + assistantChecks + folderChecks + storageChecks + snapshotChecks + launcherChecks + engineChecks + helpChecks + updateChecks

    /// Becomes the app. Never returns.
    @MainActor func runInside() -> Never {
        Stage.prepare()
        TestDelegate.samples = try! Samples(hasEngines: hasEngines, hasUpdates: hasUpdate)
        Self.current = self
        TestApp.main()
        exit(1)
    }

    @MainActor static var current: Check?
    /// The invented library, to delete at the end.
    static let folder = Mutex<URL?>(nil)
    /// Set by a check that ends with the app quitting.
    static let quits = Mutex(false)

    @MainActor fileprivate func start(_ samples: Samples) {
        Task {
            do { try await prepare(samples) } catch { finish("preparing failed: \(error)") }
            // Without this, SwiftUI doesn't describe its views to anyone.
            _ = NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
            let driver = Driver(samples: samples)
            Thread.detachNewThread {
                do {
                    try driver.expect("a window") { !Driver.windows.isEmpty && samples.model.hasLoaded }
                    Thread.sleep(forTimeInterval: 0.5)
                    try steps(driver)
                    finish(nil)
                } catch {
                    finish("\(error)\n\(driver.history)\n\(driver.describe())")
                }
            }
        }
    }
}

private func finish(_ problem: String?) -> Never {
    print(problem ?? "passed")
    fflush(stdout)
    try? FileManager.default.removeItem(at: Check.folder.withLock { $0 }!)
    _exit(problem == nil ? 0 : 1)
}

final class TestDelegate: AppDelegate {
    static var samples: Samples!
    override class func makeModel() -> AppModel {
        Check.folder.withLock { $0 = samples.test.directory.url }
        return samples.model
    }

    override func applicationDidFinishLaunching(_ notification: Notification) {
        super.applicationDidFinishLaunching(notification)
        Check.current?.start(Self.samples)
    }

    func applicationWillTerminate(_ notification: Notification) {
        finish(Check.quits.withLock { $0 } ? nil : "the app quit")
    }
}

struct TestApp: App {
    @NSApplicationDelegateAdaptor private var delegate: TestDelegate
    var body: some Scene { AppScenes(model: delegate.model) }
}
