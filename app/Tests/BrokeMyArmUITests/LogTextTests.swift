import AppKit
import BrokeMyArmCore
@testable import BrokeMyArmUI
import Foundation
import Testing

/// The text view of the log window, in a scroll view that isn't in a window.
@MainActor
struct LogTextTests {
    @Test func theLineBeingReadStaysWhenOldLinesGo() throws {
        let lines = try Self.lines(5000), text = LogText.Coordinator(), scroll = Self.scrollView()
        let view = try #require(scroll.documentView as? NSTextView)
        text.show(Array(lines[0..<4000]), generation: 0, in: scroll)
        #expect(scroll.contentView.bounds.maxY >= view.frame.height - 20)
        // A little way up, with nothing above it laid out.
        Self.scroll(scroll, by: -600)
        let top = try Self.topLine(scroll)
        text.show(Array(lines[1000..<5000]), generation: 0, in: scroll)
        #expect(try Self.topLine(scroll) == top)
        #expect(view.string.hasPrefix("line 1000 "))
    }

    @Test func theLineBeingReadStaysWhenOlderLinesCome() throws {
        let lines = try Self.lines(5000), text = LogText.Coordinator(), scroll = Self.scrollView()
        let view = try #require(scroll.documentView as? NSTextView)
        text.show(Array(lines[1000..<5000]), generation: 0, in: scroll)
        // Near the top, which is when older lines are read.
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 100))
        scroll.reflectScrolledClipView(scroll.contentView)
        let top = try Self.topLine(scroll)
        text.show(Array(lines[0..<4000]), generation: 0, in: scroll)
        #expect(try Self.topLine(scroll) == top)
        #expect(view.string.hasPrefix("line 0 "))
    }

    /// Some of them are long enough to wrap, so they aren't all the same height.
    private static func lines(_ count: Int) throws -> [LogLine] {
        let url = FileManager.default.temporaryDirectory.appending(path: "bma-log-text-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: url) }
        let text = (0..<count).map { "line \($0) " + String(repeating: "word ", count: $0 % 7 == 0 ? 40 : 2) + "\n" }.joined()
        try text.write(to: url, atomically: false, encoding: .utf8)
        let lines = LogReader(LogFile(url: url, created: Date())).read(.later, limit: count).lines
        try #require(lines.count == count)
        return lines
    }

    private static func scrollView() -> NSScrollView {
        let scroll = LogText.scrollView()
        scroll.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        scroll.documentView?.frame = NSRect(origin: .zero, size: scroll.contentSize)
        scroll.layoutSubtreeIfNeeded()
        return scroll
    }

    private static func scroll(_ scroll: NSScrollView, by distance: CGFloat) {
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY + distance))
        scroll.reflectScrolledClipView(clip)
    }

    private static func topLine(_ scroll: NSScrollView) throws -> String {
        let view = try #require(scroll.documentView as? NSTextView), layout = try #require(view.layoutManager)
        let container = try #require(view.textContainer)
        // Lay out what's on the screen, which may move the view, and only then look.
        layout.ensureLayout(forBoundingRect: scroll.contentView.bounds, in: container)
        let point = NSPoint(x: 1, y: scroll.contentView.bounds.minY - view.textContainerOrigin.y)
        let character = layout.characterIndexForGlyph(at: layout.glyphIndex(for: point, in: container))
        let string = view.string as NSString
        return string.substring(with: string.lineRange(for: NSRange(location: character, length: 0)))
    }
}
