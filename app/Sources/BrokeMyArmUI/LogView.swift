import AppKit
import BrokeMyArmCore
import SwiftUI

/// Whose logs a log window shows.
public struct LogTarget: Hashable, Codable, Sendable {
    public let bottle: Bottle.ID
    public let name: String
    public init(_ entry: GameEntry) {
        bottle = entry.bottle.id
        name = entry.name
    }
    init(_ bottle: Bottle) {
        self.bottle = bottle.id
        name = bottle.name
    }
}

@MainActor @Observable
public final class LogModel {
    public private(set) var logs: [LogFile] = []
    public var selection: LogFile.ID? { didSet { if selection != oldValue { follow() } } }
    public private(set) var text = ""
    public let target: LogTarget

    private let workspace: Workspace
    @ObservationIgnored private var task: Task<Void, Never>?
    private static let limit = 2 << 20

    public init(target: LogTarget, workspace: Workspace) {
        self.target = target
        self.workspace = workspace
        reload()
    }

    public var selected: LogFile? { logs.first { $0.id == selection } }

    /// Looks for new logs. Moves on to the newest one if that's what was shown.
    public func reload() {
        let showedNewest = selection == logs.first?.id
        let found = workspace.runner.logs(target.bottle)
        if found != logs { logs = found }
        if selected == nil || showedNewest { selection = logs.first?.id }
    }

    public func title(of log: LogFile) -> String {
        guard let program = log.programName else { return "Setting up Windows" }
        return "\(program), \(log.created.formatted(date: .abbreviated, time: .standard))"
    }

    public func stop() { task?.cancel() }

    private func follow() {
        task?.cancel()
        text = ""
        guard let log = selected else { return }
        let size = (try? FileManager.default.attributesOfItem(atPath: log.url.path)[.size] as? Int) ?? 0
        let start = max(0, size - Self.limit)
        // It can still be growing, and following costs little, so carry on until another is chosen.
        task = Task { [weak self] in
            for await chunk in log.follow(from: start, until: { false }) {
                guard let self, !Task.isCancelled else { return }
                text += String(decoding: chunk, as: UTF8.self)
                if text.utf8.count > 2 * Self.limit { text = String(text.suffix(Self.limit)) }
            }
        }
    }
}

public struct LogView: View {
    @State private var log: LogModel

    public init(log: LogModel) { _log = State(initialValue: log) }

    public var body: some View {
        Group {
            if log.logs.isEmpty {
                ContentUnavailableView("No logs yet", systemImage: "doc.text", description: Text("They appear here after you play the game."))
            } else {
                LogText(text: log.text)
            }
        }
        .frame(minWidth: 520, minHeight: 320)
        .navigationTitle("Logs of \(log.target.name)")
        .toolbar {
            ToolbarItem {
                Picker("Log", selection: $log.selection) {
                    ForEach(log.logs) { Text(log.title(of: $0)).tag(Optional($0.id)) }
                }
                .disabled(log.logs.isEmpty)
                .accessibilityLabel("Log to show")
            }
            ToolbarItem {
                Button("Copy", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(log.text, forType: .string)
                }
                .help("Copy the whole log").disabled(log.text.isEmpty)
            }
            ToolbarItem {
                Button("Show in Finder", systemImage: "folder") { if let file = log.selected { Finder.reveal(file.url) } }.help("Show the log file in Finder").disabled(log.selected == nil)
            }
        }
        .task {
            while !Task.isCancelled {
                log.reload()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onDisappear { log.stop() }
    }
}

/// AppKit's text view, which stays quick with long logs.
private struct LogText: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = false
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        view.textColor = .textColor
        view.textContainerInset = NSSize(width: 8, height: 8)
        view.setAccessibilityLabel("Log")
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        // Stay at the end if that's where the person was.
        let isAtEnd = scroll.contentView.bounds.maxY >= view.frame.height - 20
        view.string = text
        if isAtEnd { view.scrollToEndOfDocument(nil) }
    }
}
