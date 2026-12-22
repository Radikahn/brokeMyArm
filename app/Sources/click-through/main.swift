import AppKit
import AppSamples
import BrokeMyArmCore
import BrokeMyArmUI
import SwiftUI

final class Delegate: AppDelegate {
    static let samples = try! Samples()
    override class func makeModel() -> AppModel { samples.model }
}
struct TestApp: App {
    @NSApplicationDelegateAdaptor private var delegate: Delegate
    var body: some Scene { AppScenes(model: delegate.model) }
}
@MainActor func walk(_ e: Any, _ d: Int) {
    guard let o = e as? NSObject else { print("??", type(of: e)); return }
    func call(_ n: String) -> Any? { let s = Selector((n)); return o.responds(to: s) ? o.perform(s)?.takeUnretainedValue() : nil }
    let role = (call("accessibilityRole") as? String) ?? "-"
    let parts = ["accessibilityLabel","accessibilityTitle","accessibilityValue","accessibilityHelp","accessibilitySubrole","accessibilityTitleUIElement"].compactMap { n in call(n).map { "\(n.dropFirst(13))=\(String(describing: $0).prefix(50))" } }
    print(String(repeating: "  ", count: d) + role, parts.joined(separator: " "), type(of: o))
    for c in (call("accessibilityChildren") as? [Any]) ?? [] { walk(c, d+1) }
}
@MainActor func views(_ v: NSView, _ d: Int) {
    if v is NSControl || v is NSTextView { print(type(of: v), (v as? NSPopUpButton)?.itemTitles ?? [], (v as? NSControl)?.stringValue ?? "") }
    for s in v.subviews { views(s, d+1) }
}
setvbuf(stdout, nil, _IONBF, 0)
Stage.prepare()
Task { @MainActor in
    try await Task.sleep(for: .seconds(2))
    _ = NSApp.perform(Selector(("accessibilitySetValue:forAttribute:")), with: true, with: "AXEnhancedUserInterface")
    let s = Delegate.samples
    let g = try await s.addAll()
    s.model.selection = .game(g[1]); await s.model.loadDetails(g[1])
    s.model.updateBottle(g[1].bottle) { $0.dllOverrides = ["dinput8": .nativeThenBuiltin] }
    try await Task.sleep(for: .seconds(2))
    for w in NSApp.windows { walk(w, 0); views(w.contentView!.superview!, 0) }
    for m in NSApp.mainMenu!.items { m.submenu?.update(); print(m.title, m.submenu!.items.map { "\($0.title)|\($0.keyEquivalent)|\($0.isEnabled)" }) }
    print(Stage.disturbance() ?? "quiet")
    exit(0)
}
TestApp.main()
