import AppKit
import BrokeMyArmCore
import SwiftUI

/// The logs of everything: what runs now and earlier runs of all bottles.
public struct LogView: View {
    @Bindable var log: LogModel
    @State private var quitting: RunningEntry?
    @FocusState private var isSearching: Bool

    public init(log: LogModel) { self.log = log }

    private var bottles: [(id: Bottle.ID, name: String, runs: [LogRun])] {
        Dictionary(grouping: log.runs, by: \.bottle).map { ($0.key, $0.value[0].bottleName, $0.value) }
            .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
    }

    public var body: some View {
        NavigationSplitView {
            List(selection: Binding { log.selection } set: { log.select($0) }) {
                Section("Running now") {
                    if log.running.isEmpty { Text("Nothing is running.").foregroundStyle(.secondary) }
                    ForEach(log.running) { entry in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(entry.process.name)
                                Text(entry.bottleName).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Quit \(entry.process.name)", systemImage: "xmark.circle") { quitting = entry }
                                .labelStyle(.iconOnly).buttonStyle(.borderless).help("Quit this program")
                        }
                        .tag(LogSelection.program(entry.id))
                    }
                }
                ForEach(bottles, id: \.id) { bottle in
                    Section(bottle.name) {
                        ForEach(bottle.runs) { run in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(run.time).lineLimit(1)
                                    Text(run.program).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                                if run.isLive { Spacer(); Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(.green).accessibilityLabel("Running") }
                            }
                            .tag(LogSelection.run(run.id))
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 250)
        } detail: {
            if log.runs.isEmpty {
                ContentUnavailableView("No logs yet", systemImage: "doc.text", description: Text("They appear here after you play a game."))
            } else {
                VStack(spacing: 0) {
                    filters
                    Divider()
                    content
                }
            }
        }
        .frame(minWidth: 720, minHeight: 360)
        .navigationTitle(log.title)
        .onChange(of: log.wantsSearch, initial: true) {
            if log.wantsSearch { isSearching = true }
            log.wantsSearch = false
        }
        .toolbar {
            ToolbarItem { Button("Copy", systemImage: "doc.on.doc") { log.copy() }.help("Copy the lines that are shown").disabled(log.lines.isEmpty) }
            ToolbarItem { Button("Save…", systemImage: "square.and.arrow.down", action: save).help("Save all lines that pass the filters").disabled(log.selectedRun == nil) }
            ToolbarItem {
                Button("Show in Finder", systemImage: "folder") { if let file = log.selectedRun?.log { Finder.reveal(file.url) } }
                    .help("Show the log file in Finder").disabled(log.selectedRun == nil)
            }
        }
        .confirmationDialog("Quit \(quitting?.process.name ?? "")?", isPresented: Binding { quitting != nil } set: { if !$0 { quitting = nil } }, presenting: quitting) { entry in
            Button("Quit", role: .destructive) { Task { await log.quit(entry) } }
        } message: { _ in
            Text("The program isn't asked to save first, so progress you haven't saved is lost.")
        }
        .alert("That didn't work", isPresented: Binding { log.problem != nil } set: { if !$0 { log.dismissProblem() } }) {} message: { Text(log.problem ?? "") }
        .background(WindowWatcher { log.setSeen($0) }.accessibilityHidden(true))
        .onDisappear { log.setSeen(false) }
    }

    private var filters: some View {
        HStack {
            Picker("Lines to show", selection: $log.severity) {
                Text("All lines").tag(LogSeverity?.none)
                Text("Without details").tag(Optional(LogSeverity.info))
                Text("Warnings and errors").tag(Optional(LogSeverity.warning))
                Text("Errors").tag(Optional(LogSeverity.error))
            }
            .labelsHidden().fixedSize()
            Picker("Program", selection: $log.program) {
                Text("All programs").tag(String?.none)
                ForEach(Set(log.programs + [log.program].compactMap(\.self)).sorted(), id: \.self) { Text($0).tag(Optional($0)) }
            }
            .labelsHidden().fixedSize()
            TextField("Search", text: $log.search, prompt: Text("Search the log")).labelsHidden().textFieldStyle(.roundedBorder).accessibilityLabel("Search the log")
                .focused($isSearching)
            if !log.isAtEnd { Button("Newest") { log.jumpToEnd() } }
        }
        .padding(8)
    }

    private var content: some View {
        LogText(model: log, lines: log.lines, generation: log.generation)
            .overlay { if log.lines.isEmpty { Text("No lines to show").foregroundStyle(.secondary) } }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.message = "Save the log"
        panel.nameFieldStringValue = log.selectedRun.map { $0.log.url.lastPathComponent } ?? "log.txt"
        panel.begin { response in
            guard response == .OK, let file = panel.url else { return }
            Task { await log.save(to: file) }
        }
    }
}

/// Says whether its window can be seen: not closed, minimised or behind others.
private struct WindowWatcher: NSViewRepresentable {
    let change: @MainActor (Bool) -> Void

    final class View: NSView {
        var change: (@MainActor (Bool) -> Void)?
        private var observers: [any NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { report(); return }
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                         NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    let isClosing = note.name == NSWindow.willCloseNotification
                    MainActor.assumeIsolated { self?.report(isClosing: isClosing) }
                })
            }
            report()
        }

        func report(isClosing: Bool = false) {
            let isSeen = window.map { !isClosing && !$0.isMiniaturized && (LogModel.ignoresOcclusion || $0.occlusionState.contains(.visible)) } ?? false
            // After the view update that may be going on.
            Task { @MainActor [change] in change?(isSeen) }
        }
    }

    func makeNSView(context: Context) -> View {
        let view = View()
        view.change = change
        return view
    }

    func updateNSView(_ view: View, context: Context) {
        view.change = change
        view.report()
    }
}
