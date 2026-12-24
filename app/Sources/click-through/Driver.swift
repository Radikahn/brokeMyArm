import AppKit
import AppSamples
import BrokeMyArmCore
import BrokeMyArmUI
import Synchronization

struct Failure: Error, CustomStringConvertible {
    let description: String
}

/// One control, text or group, as VoiceOver gets it. Only for the main thread.
@MainActor
struct Element {
    let object: NSObject

    private func ask(_ name: String) -> Any? {
        let selector = Selector((name))
        return object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
    }
    /// Rows of a list still speak the older protocol.
    private func ask(_ name: String, _ attribute: String) -> Any? {
        if let answer = ask(name) { return answer }
        let old = NSSelectorFromString("accessibilityAttributeValue:")
        return object.responds(to: old) ? object.perform(old, with: attribute)?.takeUnretainedValue() : nil
    }
    private func text(_ name: String, _ attribute: String) -> String? { (ask(name, attribute) as? String).flatMap { $0.isEmpty ? nil : $0 } }

    var role: String { text("accessibilityRole", "AXRole") ?? "" }
    var subrole: String { text("accessibilitySubrole", "AXSubrole") ?? "" }
    var value: String? { ask("accessibilityValue", "AXValue").map { String(describing: $0) } }
    var help: String? { text("accessibilityHelp", "AXHelp") }
    var children: [Element] { ((ask("accessibilityChildren", "AXChildren") as? [Any]) ?? []).compactMap { $0 as? NSObject }.map(Element.init) }
    /// What VoiceOver calls it.
    var name: String? {
        if let own = text("accessibilityLabel", "AXDescription") ?? text("accessibilityTitle", "AXTitle") { return own }
        guard let title = ask("accessibilityTitleUIElement", "AXTitleUIElement") as? NSObject else {
            // The search field of a toolbar has nothing else, and VoiceOver reads this.
            return subrole == "AXSearchField" ? text("accessibilityPlaceholderValue", "AXPlaceholderValue") : nil
        }
        let element = Element(object: title)
        return element.text("accessibilityLabel", "AXDescription") ?? element.value
    }
    var isEnabled: Bool {
        let selector = NSSelectorFromString("isAccessibilityEnabled")
        guard object.responds(to: selector) else { return true }
        typealias Get = @convention(c) (NSObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Get.self)(object, selector)
    }
    var frame: NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Get = @convention(c) (NSObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Get.self)(object, selector)
    }
    var view: NSView? { object as? NSView ?? (object as? NSCell)?.controlView }

    func press() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Do = @convention(c) (NSObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Do.self)(object, selector)
    }

    /// This element and everything inside it, in reading order.
    func all(_ depth: Int = 0) -> [(depth: Int, element: Element)] {
        // A list's columns repeat its rows, and a scroll bar's parts are the system's.
        if depth > 60 || ["AXColumn", "AXScrollBar"].contains(role) || object is NSTableColumn { return [] }
        return [(depth, self)] + children.flatMap { $0.all(depth + 1) }
    }

    var summary: String {
        [role, subrole, name.map { "\"\($0)\"" } ?? "", value.map { "= \($0.prefix(80))" } ?? "", isEnabled ? "" : "(disabled)"].filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// Uses the app as a person with VoiceOver and a keyboard would.
///
/// A check runs on a thread of its own, because an alert keeps the main thread busy
/// until someone answers it.
final class Driver: Sendable {
    let model: AppModel
    let samples: Samples

    @MainActor init(samples: Samples) {
        self.samples = samples
        model = samples.model
    }

    /// What was done so far, to tell where a check failed.
    private let steps = Mutex<[String]>([])
    private func did(_ step: String) { steps.withLock { $0.append(step) } }
    var history: String { "after: " + steps.withLock { $0.suffix(6).joined(separator: ", ") } }

    // MARK: Reaching the main thread

    /// Runs there between two events, even while an alert is open.
    @discardableResult
    func main<T: Sendable>(_ work: @escaping @MainActor @Sendable () throws -> T) throws -> T {
        nonisolated(unsafe) var result: Result<T, any Error>?
        let done = DispatchSemaphore(value: 0)
        later { result = Result { try work() }; done.signal() }
        guard done.wait(timeout: .now() + 20) == .success else { throw Failure(description: "the app hangs") }
        return try result!.get()
    }

    /// For what can open an alert, which would keep us waiting for the answer to it.
    func later(_ work: @escaping @MainActor @Sendable () -> Void) {
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { MainActor.assumeIsolated(work) }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    /// Prepares something with async functions.
    @discardableResult
    func prepare<T: Sendable>(_ work: @escaping @MainActor @Sendable () async throws -> T) throws -> T {
        nonisolated(unsafe) var result: Result<T, any Error>?
        let done = DispatchSemaphore(value: 0)
        Task { @MainActor in
            do { result = .success(try await work()) } catch { result = .failure(error) }
            done.signal()
        }
        guard done.wait(timeout: .now() + 20) == .success else { throw Failure(description: "preparing takes too long") }
        return try result!.get()
    }

    // MARK: Looking

    /// Waits until something is true, for at most 5 seconds.
    func expect(_ what: String, _ condition: @escaping @MainActor @Sendable () -> Bool) throws {
        for _ in 0..<100 {
            if try main(condition) { return try stayHidden() }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw Failure(description: "expected: \(what)")
    }

    func stayHidden() throws {
        if let problem = try main({ Stage.disturbance() }) { throw Failure(description: problem) }
    }

    /// Where a person can click now: an alert, else each window or the sheet on it.
    @MainActor static var windows: [NSWindow] {
        if let alert = NSApp.modalWindow { return [alert] }
        return NSApp.windows.filter { $0.isVisible && $0.sheetParent == nil }.map { window in
            var top = window
            while let sheet = top.attachedSheet { top = sheet }
            return top
        }
    }
    @MainActor static var elements: [Element] { windows.flatMap { Element(object: $0).all().map(\.element) } }

    /// Whether this text, or one that contains it, can be read somewhere.
    @MainActor static func shows(_ text: String) -> Bool {
        elements.contains { $0.name?.contains(text) == true || $0.value?.contains(text) == true || $0.help?.contains(text) == true }
    }
    func see(_ text: String) throws { try expect("the text \"\(text)\"") { Self.shows(text) } }
    func seeNo(_ text: String) throws { try expect("no text \"\(text)\"") { !Self.shows(text) } }
    func title(_ text: String) throws { try expect("a window called \"\(text)\"") { Self.windows.contains { $0.title == text } } }

    static let controls: Set = ["AXButton", "AXPopUpButton", "AXMenuButton", "AXCheckBox", "AXRadioButton", "AXTextField", "AXTextArea", "AXDisclosureTriangle", "AXSlider", "AXComboBox", "AXLink"]

    @MainActor static func control(_ name: String) -> Element? { elements.first { controls.contains($0.role) && $0.name == name } }

    func value(of name: String, is value: String) throws { try expect("\"\(name)\" to be \"\(value)\"") { Self.control(name)?.value == value } }
    func isDisabled(_ name: String) throws { try expect("\"\(name)\" to be turned off") { Self.control(name)?.isEnabled == false } }

    // MARK: Doing

    /// Presses a button, switch or anything else that takes a click.
    func press(_ name: String) throws {
        try expect("a button \"\(name)\" that can be pressed") { Self.control(name)?.isEnabled == true }
        did("press \(name)")
        later { _ = Self.control(name)?.press() }
        settle()
    }

    /// Lets the app deal with what just happened.
    func settle() { Thread.sleep(forTimeInterval: 0.15) }

    /// Picks from a pop-up button or a pull-down menu, without opening it, because an
    /// open menu shows on the screen and holds on to the mouse.
    func choose(_ path: String..., from name: String) throws {
        try expect("a menu \"\(name)\"") { Self.control(name)?.isEnabled == true && Self.control(name)?.view is NSPopUpButton }
        try pick(path) { Self.popUpMenu(name) }
    }

    /// SwiftUI fills these menus when they open, so tell it that this one does.
    @MainActor private static func popUpMenu(_ name: String) -> NSMenu? {
        guard let button = control(name)?.view as? NSPopUpButton, let menu = button.menu else { return nil }
        let opens = NSSelectorFromString("popUpButtonCell:willShowMenu:")
        if let owner = menu.delegate as? NSObject, owner.responds(to: opens) { owner.perform(opens, with: button.cell, with: menu) }
        return menu
    }

    /// Picks from the app's own menu, whose name is the program's. Expects it right after "About".
    func appMenu(_ item: String) throws {
        try expect("\"\(item)\" right after About in the app's menu") {
            let items = NSApp.mainMenu?.items.first?.submenu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
            return items.first?.hasPrefix("About") == true && items.dropFirst().first == item
        }
        try pick([item]) { NSApp.mainMenu?.items.first?.submenu }
    }

    /// Picks from the menu bar.
    func menu(_ title: String, _ path: String...) throws {
        try pick(path) { NSApp.mainMenu?.items.first { $0.title == title }?.submenu }
    }

    private func pick(_ path: [String], in menu: @escaping @MainActor @Sendable () -> NSMenu?) throws {
        try expect("a menu item \"\(path.joined(separator: " > "))\" that can be chosen") { Self.find(path, in: menu())?.isEnabled == true }
        did("choose \(path.joined(separator: " > "))")
        later { if let item = Self.find(path, in: menu()), let menu = item.menu { menu.performActionForItem(at: menu.index(of: item)) } }
        settle()
    }

    @MainActor static func find(_ path: [String], in menu: NSMenu?) -> NSMenuItem? {
        guard let menu, let first = path.first else { return nil }
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        let item = menu.items.first { $0.title == first }
        return path.count == 1 ? item : find(Array(path.dropFirst()), in: item?.submenu)
    }

    func menuIsDisabled(_ title: String, _ item: String) throws {
        try expect("the menu item \"\(item)\" to be turned off") { Self.find([item], in: NSApp.mainMenu?.items.first { $0.title == title }?.submenu)?.isEnabled == false }
    }

    /// The menu that a right click on an element opens.
    func rightClick(_ name: String, choose item: String) throws {
        try pick([item]) {
            for window in Self.windows {
                guard let element = Element(object: window).all().map(\.element).first(where: { $0.name == name && $0.frame != .zero }), let content = window.contentView else { continue }
                let place = window.convertPoint(fromScreen: NSPoint(x: element.frame.midX, y: element.frame.midY))
                guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: place, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                var view = content.hitTest(content.superview?.convert(place, from: nil) ?? place)
                while let current = view {
                    if let menu = current.menu(for: event) { return menu }
                    view = current.superview
                }
            }
            return nil
        }
    }

    /// Where keys are on a US keyboard.
    private static let keys: [String: CGKeyCode] = ["\r": 36, "\u{1b}": 53, "a": 0, "b": 11, "f": 3, "i": 34, "k": 40, "l": 37, "m": 46, "n": 45, "o": 31, "q": 12, "r": 15, "s": 1, "t": 17, "w": 13,
                                                     "0": 29, "1": 18, "2": 19, "3": 20, "4": 21, ".": 47, ",": 43]

    /// Presses a key as macOS passes it on: to the window, then the menu bar.
    func key(_ character: String, _ modifiers: NSEvent.ModifierFlags = .command) throws {
        did("press the key \(character.debugDescription)")
        guard let code = Self.keys[character] else { throw Failure(description: "add \"\(character)\" to Driver.keys") }
        later {
            // Made as the keyboard makes them, because macOS treats others differently.
            guard let key = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true) else { return }
            key.flags = CGEventFlags(rawValue: UInt64(modifiers.rawValue))
            guard let event = NSEvent(cgEvent: key) else { return }
            // The menu bar only knows what's possible after it has been looked at.
            for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] { _ = Self.find([""], in: menu) }
            if Self.windows.first?.performKeyEquivalent(with: event) != true { _ = NSApp.mainMenu?.performKeyEquivalent(with: event) }
        }
        settle()
    }

    /// Replaces a field's text by typing.
    func type(_ text: String, into name: String, thenReturn: Bool = false) throws {
        try expect("a text field \"\(name)\"") { Self.control(name)?.view is NSTextField }
        did("type \(text.debugDescription) into \(name)")
        try main {
            guard let field = Self.control(name)?.view as? NSTextField, let window = field.window else { return }
            window.makeFirstResponder(field)
            guard let editor = field.currentEditor() as? NSTextView else { throw Failure(description: "\"\(name)\" can't be typed in") }
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            if thenReturn { editor.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
        }
        settle()
    }

    /// Selects a row of the sidebar.
    func sidebar(_ name: String) throws {
        try expect("\"\(name)\" in the sidebar") { Self.row(name) != nil }
        did("select \(name)")
        try main { if let (list, row) = Self.row(name) { list.selectRowIndexes([row], byExtendingSelection: false) } }
        settle()
    }

    @MainActor private static func row(_ name: String) -> (NSOutlineView, Int)? {
        for case let list as NSOutlineView in elements.compactMap(\.view) {
            for (index, row) in Element(object: list).children.filter({ !($0.object is NSTableColumn) }).enumerated()
            where row.all().contains(where: { $0.element.name == name || $0.element.value == name }) { return (list, index) }
        }
        return nil
    }

    /// Answers the file dialog that the app has just asked for.
    func answerPanel(_ url: URL?, saying message: String) throws {
        try expect("a file dialog that says \"\(message)\"") { Stage.panels.withLock { $0.last?.message.contains(message) == true } }
        let panel = Stage.panels.withLock { $0.removeLast() }
        later { panel.answer(url) }
        settle()
    }

    func expectInFinder(_ name: String) throws {
        try expect("\(name) shown in Finder") { Stage.revealed.withLock { $0.last?.lastPathComponent == name } }
        Stage.revealed.withLock { $0 = [] }
    }

    /// Drops files on the main window.
    func drop(_ url: URL) throws {
        did("drop \(url.lastPathComponent)")
        try main {
            guard let window = Self.windows.first else { throw Failure(description: "no window") }
            let drag = Drag(url, window)
            // AppKit asks the deepest view that wants this kind of file.
            @MainActor func target(_ view: NSView) -> NSView? {
                for view in view.subviews.reversed() { if let found = target(view) { return found } }
                return view.registeredDraggedTypes.isEmpty ? nil : view.draggingEntered(drag).isEmpty ? nil : view
            }
            guard let frame = window.contentView?.superview, let view = target(frame) else { throw Failure(description: "nothing takes a dropped file") }
            _ = view.draggingUpdated(drag)
            guard view.prepareForDragOperation(drag), view.performDragOperation(drag) else { throw Failure(description: "the drop was refused") }
            view.concludeDragOperation(drag)
            view.draggingEnded(drag)
        }
        settle()
    }

    // MARK: VoiceOver

    /// Everything on the screen that can be used has to have a name, and pictures have
    /// to be described or left out.
    func checkLabels(_ page: String) throws {
        settle()
        let nameless = try main { () -> [String] in
            Self.windows.flatMap { window in
                Element(object: window).all().map(\.element).filter { element in
                    guard Self.controls.contains(element.role) || element.role == "AXImage", element.name == nil else { return false }
                    // The title bar's buttons are named by macOS, by their subrole.
                    return !["AXCloseButton", "AXZoomButton", "AXMinimizeButton", "AXFullScreenButton"].contains(element.subrole)
                }.map { "\"\(window.title)\": \($0.summary) at \($0.frame)" }
            }
        }
        if !nameless.isEmpty { throw Failure(description: "VoiceOver has no name on \(page) for\n    " + nameless.joined(separator: "\n    ")) }
        let count = try main { Self.elements.count { Self.controls.contains($0.role) } }
        if count == 0 { throw Failure(description: "\(page) shows no controls, so nothing was checked") }
        try stayHidden()
    }

    /// For a failed check.
    func describe() -> String {
        (try? main {
            Self.windows.map { window in Element(object: window).all().map { String(repeating: "  ", count: $0.depth) + $0.element.summary }.joined(separator: "\n") }.joined(separator: "\n")
        }) ?? "the app doesn't answer"
    }
}

/// A drag from Finder.
@MainActor
private final class Drag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let draggingDestinationWindow: NSWindow?
    let draggingLocation: NSPoint
    let draggingSourceOperationMask: NSDragOperation = [.copy, .generic, .link]
    let draggedImageLocation = NSPoint.zero
    let draggedImage: NSImage? = nil
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 1
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight = NSSpringLoadingHighlight.none

    init(_ url: URL, _ window: NSWindow) {
        draggingPasteboard.writeObjects([url as NSURL])
        draggingDestinationWindow = window
        draggingLocation = NSPoint(x: window.frame.width * 0.6, y: window.frame.height / 2)
    }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
