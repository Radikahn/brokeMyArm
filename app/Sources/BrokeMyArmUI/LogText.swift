import AppKit
import BrokeMyArmCore
import SwiftUI

/// The lines in AppKit's text view. It only adds and removes lines, and keeps the
/// place that someone reads at.
struct LogText: NSViewRepresentable {
    let model: LogModel
    let lines: [LogLine]
    let generation: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        // TextKit 1, which can say how high a range is.
        let view = NSTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.textContainerInset = NSSize(width: 8, height: 8)
        view.isVerticallyResizable = true
        view.autoresizingMask = .width
        view.textContainer?.widthTracksTextView = true
        view.layoutManager?.allowsNonContiguousLayout = true
        view.setAccessibilityLabel("Log")
        scroll.hasVerticalScroller = true
        scroll.documentView = view
        scroll.contentView.postsBoundsChangedNotifications = true
        context.coordinator.watch(scroll, model)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.show(lines, generation: generation, in: scroll)
    }

    @MainActor final class Coordinator {
        private var positions: [Int64] = []
        private var lengths: [Int] = []
        private var generation = -1
        private var observer: (any NSObjectProtocol)?
        private var isEditing = false

        func watch(_ scroll: NSScrollView, _ model: LogModel) {
            observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self, weak scroll, weak model] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.isEditing, let scroll, let model, let view = scroll.documentView else { return }
                    let visible = scroll.contentView.bounds
                    model.isViewAtEnd = visible.maxY >= view.frame.height - 20
                    if visible.minY < 200 && view.frame.height > visible.height { model.wantEarlier() }
                }
            }
        }

        private static func styled(_ line: LogLine) -> NSAttributedString {
            let color: NSColor = switch line.severity {
            case .error: .systemRed
            case .warning: .systemOrange
            case .detail: .secondaryLabelColor
            case .info: .textColor
            }
            return NSAttributedString(string: LogModel.text(of: line) + "\n", attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular),
                .foregroundColor: line.isGap ? .secondaryLabelColor : color,
            ])
        }

        func show(_ lines: [LogLine], generation newGeneration: Int, in scroll: NSScrollView) {
            guard let view = scroll.documentView as? NSTextView, let storage = view.textStorage else { return }
            let clip = scroll.contentView
            let isAtEnd = generation != newGeneration || clip.bounds.maxY >= view.frame.height - 20
            isEditing = true
            defer { isEditing = false }
            var added = 0.0
            storage.beginEditing()
            if generation != newGeneration || positions.isEmpty || lines.isEmpty
                || lines[lines.count - 1].position < positions[0] || lines[0].position > positions[positions.count - 1] {
                generation = newGeneration
                storage.setAttributedString(NSAttributedString())
                positions = []
                lengths = []
                append(lines[...], to: storage)
                storage.endEditing()
            } else {
                // Lines that have gone from the front and the back.
                let first = lines[0].position, last = lines[lines.count - 1].position
                let front = positions.firstIndex { $0 >= first } ?? positions.count
                let removedFront = lengths[..<front].reduce(0, +)
                let removedHeight = isAtEnd || front == 0 ? 0 : height(of: NSRange(location: 0, length: removedFront), in: view)
                if front > 0 {
                    storage.deleteCharacters(in: NSRange(location: 0, length: removedFront))
                    positions.removeFirst(front)
                    lengths.removeFirst(front)
                    added -= removedHeight
                }
                while let position = positions.last, position > last {
                    let length = lengths.removeLast()
                    positions.removeLast()
                    storage.deleteCharacters(in: NSRange(location: storage.length - length, length: length))
                }
                // New ones at the front and the back.
                let oldFirst = positions.first ?? .max
                let older = lines.prefix { $0.position < oldFirst }
                var olderLength = 0
                if !older.isEmpty {
                    let text = NSMutableAttributedString()
                    var sizes: [Int] = []
                    for line in older {
                        let styled = Self.styled(line)
                        sizes.append(styled.length)
                        text.append(styled)
                    }
                    storage.insert(text, at: 0)
                    positions.insert(contentsOf: older.map(\.position), at: 0)
                    lengths.insert(contentsOf: sizes, at: 0)
                    olderLength = text.length
                }
                let newest = positions.last ?? -1
                if let next = lines.firstIndex(where: { $0.position > newest }) { append(lines[next...], to: storage) }
                storage.endEditing()
                if olderLength > 0 && !isAtEnd { added += height(of: NSRange(location: 0, length: olderLength), in: view) }
            }
            if isAtEnd {
                view.scrollToEndOfDocument(nil)
            } else if added != 0 {
                view.layoutManager?.ensureLayout(for: view.textContainer!)
                view.sizeToFit()
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(0, clip.bounds.minY + added)))
                scroll.reflectScrolledClipView(clip)
            }
        }

        private func append(_ lines: ArraySlice<LogLine>, to storage: NSTextStorage) {
            for line in lines {
                let styled = Self.styled(line)
                storage.append(styled)
                positions.append(line.position)
                lengths.append(styled.length)
            }
        }

        private func height(of characters: NSRange, in view: NSTextView) -> CGFloat {
            guard let layout = view.layoutManager, let container = view.textContainer else { return 0 }
            let glyphs = layout.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
            layout.ensureLayout(forCharacterRange: characters)
            return layout.boundingRect(forGlyphRange: glyphs, in: container).height
        }
    }
}
