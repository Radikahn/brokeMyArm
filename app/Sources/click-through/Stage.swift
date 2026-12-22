import AppKit
import BrokeMyArmUI
import CoreGraphics
import Synchronization

/// Keeps the app off the screen: its windows are transparent and ignore the mouse, it
/// never becomes the active app, and it can't open a file dialog or Finder. Those are
/// noted instead, so that a check can look at them.
enum Stage {
    struct Panel: Sendable {
        let message: String
        let folder: URL?
        let answer: @Sendable (URL?) -> Void
    }

    static let panels = Mutex<[Panel]>([])
    static let revealed = Mutex<[URL]>([])
    @MainActor static let pasteboard = NSPasteboard.withUniqueName()
    @MainActor private static var chosen: [ObjectIdentifier: URL] = [:]

    @MainActor static func prepare() {
        // With the display on, macOS lets a dialog grow out of a small picture of it. That is
        // a window of its own, which the change below doesn't reach. This turns it off.
        UserDefaults.standard.setVolatileDomain(["NSAutomaticWindowAnimationsEnabled": false], forName: UserDefaults.argumentDomain)
        typealias SetAlpha = @convention(c) (NSWindow, Selector, CGFloat) -> Void
        replace(NSWindow.self, #selector(setter: NSWindow.alphaValue)) { old, selector in
            let original = unsafeBitCast(old, to: SetAlpha.self)
            return { (window: NSWindow, _: CGFloat) in original(window, selector, 0) } as @convention(block) (NSWindow, CGFloat) -> Void
        }
        typealias Order = @convention(c) (NSWindow, Selector, Int, Int) -> Void
        replace(NSWindow.self, #selector(NSWindow.order(_:relativeTo:))) { old, selector in
            let original = unsafeBitCast(old, to: Order.self)
            return { (window: NSWindow, place: Int, other: Int) in
                window.alphaValue = 0
                window.ignoresMouseEvents = true
                window.animationBehavior = .none
                original(window, selector, place, other)
            } as @convention(block) (NSWindow, Int, Int) -> Void
        }
        replace(NSApplication.self, #selector(NSApplication.setActivationPolicy(_:))) { _, _ in
            { (_: NSApplication, _: Int) in true } as @convention(block) (NSApplication, Int) -> Bool
        }
        replace(NSApplication.self, #selector(NSApplication.activate as (NSApplication) -> () -> Void)) { _, _ in
            { (_: NSApplication) in } as @convention(block) (NSApplication) -> Void
        }
        replace(NSApplication.self, #selector(NSApplication.activate(ignoringOtherApps:))) { _, _ in
            { (_: NSApplication, _: Bool) in } as @convention(block) (NSApplication, Bool) -> Void
        }
        replace(NSApplication.self, #selector(NSApplication.requestUserAttention(_:))) { _, _ in
            { (_: NSApplication, _: Int) in 0 } as @convention(block) (NSApplication, Int) -> Int
        }
        replace(NSWorkspace.self, #selector(NSWorkspace.activateFileViewerSelecting(_:))) { _, _ in
            { (_: NSWorkspace, files: [URL]) in revealed.withLock { $0 += files } } as @convention(block) (NSWorkspace, [URL]) -> Void
        }
        for selector in [#selector(NSWorkspace.open(_:) as (NSWorkspace) -> (URL) -> Bool)] {
            replace(NSWorkspace.self, selector) { _, _ in
                { (_: NSWorkspace, url: URL) in fatalError("the app opened \(url)") } as @convention(block) (NSWorkspace, URL) -> Bool
            }
        }
        // Copying mustn't replace what the person at this Mac has copied.
        replace(object_getClass(NSPasteboard.self)!, NSSelectorFromString("generalPasteboard")) { _, _ in
            { (_: AnyObject) in pasteboard } as @convention(block) (AnyObject) -> NSPasteboard
        }
        // The dialog belongs to another process, so it can't be hidden like our own windows.
        // Saving has a class of its own, and both need the same two changes.
        for panel: AnyClass in [NSOpenPanel.self, NSSavePanel.self] {
        replace(panel, #selector(NSSavePanel.begin(completionHandler:))) { _, _ in
            { (panel: NSSavePanel, done: @escaping @convention(block) (Int) -> Void) in
                nonisolated(unsafe) let done = done
                let answer: @Sendable (URL?) -> Void = { url in
                    MainActor.assumeIsolated {
                        chosen[ObjectIdentifier(panel)] = url
                        done((url == nil ? NSApplication.ModalResponse.cancel : .OK).rawValue)
                    }
                }
                panels.withLock { $0.append(Panel(message: panel.message, folder: panel.directoryURL, answer: answer)) }
            } as @convention(block) (NSSavePanel, @escaping @convention(block) (Int) -> Void) -> Void
        }
        replace(panel, #selector(getter: NSSavePanel.url)) { _, _ in
            { (panel: NSSavePanel) in chosen[ObjectIdentifier(panel)] as NSURL? } as @convention(block) (NSSavePanel) -> NSURL?
        }
        }
        LogModel.ignoresOcclusion = true
        NSApplication.shared.setActivationPolicy(.prohibited)
    }

    /// What a person at the screen would notice, or nil.
    @MainActor static func disturbance() -> String? {
        if NSApp.isActive { return "the app became active" }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[CFString: Any]] ?? []
        for window in windows where window[kCGWindowOwnerPID] as? pid_t == getpid() {
            if let alpha = window[kCGWindowAlpha] as? Double, alpha > 0 { return "a window can be seen: \(window[kCGWindowName] ?? "") \(window[kCGWindowBounds] ?? "")" }
        }
        return nil
    }

    @MainActor private static func replace(_ type: AnyClass, _ selector: Selector, _ make: (IMP, Selector) -> Any) {
        guard let method = class_getInstanceMethod(type, selector) else { fatalError("macOS has no \(type).\(selector) any more") }
        let new = imp_implementationWithBlock(make(method_getImplementation(method), selector))
        // Add it to this very class first, so that a superclass keeps its own.
        if !class_addMethod(type, selector, new, method_getTypeEncoding(method)) { method_setImplementation(method, new) }
    }
}
