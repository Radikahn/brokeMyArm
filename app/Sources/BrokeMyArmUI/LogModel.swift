import AppKit
import BrokeMyArmCore
import Foundation
import Observation
import SwiftUI

/// Which part of the logs someone wants to see.
public struct LogTarget: Hashable, Codable, Sendable {
    /// Nil for no bottle in particular.
    public let bottle: Bottle.ID?
    /// The program's file name, such as `game.exe`, when it's about one game.
    public let program: String?
    public let name: String

    public init(_ entry: GameEntry) {
        bottle = entry.bottle.id
        program = entry.game.programName
        name = entry.name
    }
    init(_ bottle: Bottle) {
        self.bottle = bottle.id
        program = nil
        name = bottle.name
    }
}

/// One earlier or current run, as the list shows it.
public struct LogRun: Identifiable, Hashable, Sendable {
    public let bottle: Bottle.ID
    public let bottleName: String
    public let log: LogFile
    /// Still being added to.
    public let isLive: Bool
    public var id: URL { log.url }

    /// When it started, such as "Today at 4:06:12 AM".
    public var time: String {
        let format = DateFormatter()
        format.dateStyle = .medium
        format.timeStyle = .medium
        format.doesRelativeDateFormatting = true
        return format.string(from: log.created)
    }
    public var program: String { log.programName ?? "Setting up Windows"
    }
}

/// A Windows program that runs now.
public struct RunningEntry: Identifiable, Hashable, Sendable {
    public let bottle: Bottle.ID
    public let bottleName: String
    public let process: BottleProcess
    public var id: String { "\(bottle)/\(process.id)" }
}

public enum LogSelection: Hashable, Sendable {
    case run(URL)
    case program(String)
}

/// What the log window shows. It reads away from the main thread, and only while
/// the window can be seen. It holds no more than a few thousand lines.
@MainActor @Observable
public final class LogModel {
    public private(set) var running: [RunningEntry] = []
    public private(set) var runs: [LogRun] = []
    public private(set) var selection: LogSelection?
    /// Old to new.
    public private(set) var lines: [LogLine] = []
    /// Changes when `lines` belong to something else, so the view starts over.
    public private(set) var generation = 0
    public private(set) var isAtStart = true
    public private(set) var isAtEnd = true
    /// The programs that the shown log has lines of, for the filter.
    public private(set) var programs: [String] = []
    public var severity: LogSeverity? { didSet { if severity != oldValue { restart() } } }
    public var program: String? { didSet { if program != oldValue { restart() } } }
    public var search = "" { didSet { if search != oldValue { restart() } } }
    /// Puts the cursor in the search field, once.
    var wantsSearch = false
    public private(set) var problem: String?

    /// A test's windows are never on the screen, so it says that they are.
    public static var ignoresOcclusion = false
    static let limit = 4000
    private nonisolated static let batch = 1000

    private let workspace: Workspace
    @ObservationIgnored private var start: Int64 = 0
    @ObservationIgnored private var end: Int64 = 0
    @ObservationIgnored private var needsLoad = false
    @ObservationIgnored private var wanted: LogTarget?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The view says whether the person looks at the newest lines.
    @ObservationIgnored var isViewAtEnd = true
    @ObservationIgnored private var wantsEarlier = false
    @ObservationIgnored private var lastScan = ContinuousClock.now - .seconds(10)
    @ObservationIgnored private var lastFollow = ContinuousClock.now - .seconds(10)

    public init(workspace: Workspace) { self.workspace = workspace }

    public var selectedRun: LogRun? {
        switch selection {
        case .run(let url): runs.first { $0.id == url }
        case .program(let id):
            // The newest log that the program's bottle writes to.
            running.first { $0.id == id }.flatMap { entry in
                runs.first { $0.bottle == entry.bottle && $0.isLive } ?? runs.first { $0.bottle == entry.bottle }
            }
        case nil: nil
        }
    }

    public var title: String {
        if let wanted, wanted.bottle != nil { return "Logs of \(wanted.name)" }
        return selectedRun.map { "Logs of \($0.bottleName)" } ?? "Logs"
    }

    // MARK: Choosing

    /// Shows what someone asked for, or leaves things alone for nil.
    public func show(_ target: LogTarget?) {
        guard let target else { return }
        wanted = target
        selection = nil
        lastScan = .now - .seconds(10)
        restart()
    }

    public func select(_ new: LogSelection?) {
        guard new != selection else { return }
        wanted = nil
        selection = new
        if case .program(let id) = new { program = running.first { $0.id == id }?.process.name } else { program = nil }
        restart()
    }

    private func restart() {
        generation += 1
        lines = []
        programs = []
        isAtStart = true
        isAtEnd = true
        isViewAtEnd = true
        wantsEarlier = false
        needsLoad = true
    }

    /// The view asks for older lines when it's scrolled to the top.
    func wantEarlier() { if !isAtStart { wantsEarlier = true } }

    // MARK: Running

    /// Reads while the window can be seen, and does nothing while it can't.
    public func setSeen(_ isSeen: Bool) {
        if !isSeen {
            task?.cancel()
            task = nil
        } else if task == nil {
            lastScan = .now - .seconds(10)
            task = Task { [weak self] in
                while !Task.isCancelled, let self {
                    await self.step()
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
        }
    }

    public var isReading: Bool { task != nil }

    func step() async {
        if ContinuousClock.now - lastScan >= .seconds(1) {
            lastScan = .now
            await refresh()
        }
        guard let run = selectedRun else { return }
        if needsLoad {
            await load(run.log)
        } else if wantsEarlier {
            wantsEarlier = false
            await loadEarlier(run.log)
        } else if isViewAtEnd && ContinuousClock.now - lastFollow >= .milliseconds(500) {
            // Twice a second is enough to read along, and keeps a busy log cheap.
            lastFollow = .now
            await follow(run.log)
        }
    }

    /// Looks for what runs and which logs there are.
    public func refresh() async {
        let store = workspace.bottles, runner = workspace.runner
        let found = await Self.scan(store, runner)
        if found.running != running { running = found.running }
        if found.runs != runs { runs = found.runs }
        choose()
    }

    /// Picks what to show when nothing is, and moves on to the new log of a game
    /// that someone asked about.
    private func choose() {
        let previous = selectedRun?.id
        if let wanted, wanted.bottle != nil {
            let ofBottle = runs.filter { $0.bottle == wanted.bottle }
            let match = wanted.program.flatMap { program in ofBottle.first { $0.log.belongs(to: program) } } ?? ofBottle.first
            if let match, selection != .run(match.id) { selection = .run(match.id) }
        } else if selectedRun == nil {
            selection = (runs.first { $0.isLive } ?? runs.first).map { .run($0.id) }
        }
        if selectedRun?.id != previous { restart() }
    }

    @concurrent
    private nonisolated static func scan(_ store: BottleStore, _ runner: ProgramRunner) async -> (running: [RunningEntry], runs: [LogRun]) {
        guard let bottles = try? store.list().bottles else { return ([], []) }
        let processes = store.processes(in: bottles.map(\.id))
        var running: [RunningEntry] = [], runs: [LogRun] = []
        for bottle in bottles {
            running += (processes[bottle.id] ?? []).filter { !$0.isPartOfWindows }.map { RunningEntry(bottle: bottle.id, bottleName: bottle.name, process: $0) }
            runs += runner.logs(bottle.id).map { LogRun(bottle: bottle.id, bottleName: bottle.name, log: $0, isLive: $0.isBeingWritten) }
        }
        return (running, runs.sorted { $0.log.created > $1.log.created })
    }

    private var filter: LogFilter { LogFilter(severity: severity, program: program, text: search) }

    @concurrent
    private nonisolated static func read(_ log: LogFile, _ direction: LogReader.Direction, from: Int64?, filter: LogFilter) async -> LogPage {
        LogReader(log).read(direction, from: from, limit: batch, matching: filter)
    }

    /// The end of the log, with as much before it as fills a window.
    private func load(_ log: LogFile) async {
        let wantedGeneration = generation, filter = filter
        var page = await Self.read(log, .earlier, from: nil, filter: filter)
        var found = page.lines
        let newEnd = page.end, atEnd = page.isAtEnd
        while wantedGeneration == generation && !Task.isCancelled && found.count < 300 && !page.isAtStart {
            page = await Self.read(log, .earlier, from: page.start, filter: filter)
            found = page.lines + found
        }
        guard wantedGeneration == generation, !Task.isCancelled else { return }
        needsLoad = false
        (start, end, isAtStart, isAtEnd) = (page.start, newEnd, page.isAtStart, atEnd)
        lines = found
        note(found)
    }

    /// Adds what's new. When it comes faster than it can be shown, skips to the end.
    private func follow(_ log: LogFile) async {
        let wantedGeneration = generation, filter = filter
        var new: [LogLine] = [], from = end, atEnd = false
        for _ in 0..<4 {
            let page = await Self.read(log, .later, from: from, filter: filter)
            new += page.lines
            from = page.end
            atEnd = page.isAtEnd
            if atEnd { break }
        }
        guard wantedGeneration == generation, !Task.isCancelled else { return }
        if !atEnd {
            // Too fast to read along anyway, so once a second will do.
            lastFollow = .now + .milliseconds(500)
            generation += 1
            await load(log)
            return
        }
        (end, isAtEnd) = (from, true)
        guard !new.isEmpty else { return }
        lines += new
        note(new)
        let extra = lines.count - Self.limit
        if extra > 0 {
            lines.removeFirst(extra)
            (start, isAtStart) = (lines[0].position, false)
        }
    }

    private func loadEarlier(_ log: LogFile) async {
        let wantedGeneration = generation, filter = filter
        var page = await Self.read(log, .earlier, from: start, filter: filter)
        var found = page.lines
        while wantedGeneration == generation && !Task.isCancelled && found.isEmpty && !page.isAtStart {
            page = await Self.read(log, .earlier, from: page.start, filter: filter)
            found = page.lines
        }
        guard wantedGeneration == generation, !Task.isCancelled else { return }
        (start, isAtStart) = (page.start, page.isAtStart)
        lines = found + lines
        note(found)
        if lines.count > Self.limit {
            let cut = lines[Self.limit].position
            lines.removeLast(lines.count - Self.limit)
            (end, isAtEnd) = (cut, false)
        }
    }

    /// Back to the newest lines, after reading older ones.
    func jumpToEnd() { restart() }

    private func note(_ new: [LogLine]) {
        let names = Set(new.compactMap(\.program)).subtracting(programs)
        if !names.isEmpty { programs = (programs + names).sorted() }
    }

    // MARK: Doing

    public nonisolated static func text(of line: LogLine) -> String {
        let time = line.time.map { $0.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().second().secondFraction(.fractional(3))) + " " } ?? ""
        return time + (line.program.map { "[\($0)] " } ?? "") + line.text
    }

    public func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.map(Self.text).joined(separator: "\n"), forType: .string)
    }

    /// Writes every line that passes the filters, from all of the log, not only what's shown.
    public func save(to file: URL) async {
        guard let log = selectedRun?.log else { return }
        do { try await Self.write(log, filter, to: file) } catch { problem = error.localizedDescription }
    }

    @concurrent
    private nonisolated static func write(_ log: LogFile, _ filter: LogFilter, to file: URL) async throws {
        try Data().write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        let reader = LogReader(log)
        var page = reader.read(.later, limit: 2000, matching: filter)
        while true {
            if !page.lines.isEmpty {
                let text = page.lines.map(text).joined(separator: "\n") + "\n"
                try handle.write(contentsOf: Data(text.utf8))
            }
            if page.isAtEnd { return }
            page = reader.read(.later, from: page.end, limit: 2000, matching: filter)
        }
    }

    public func dismissProblem() { problem = nil }

    public func quit(_ entry: RunningEntry) async {
        do { try await workspace.runner.quit(entry.process, in: entry.bottle) } catch {
            problem = (error as? CoreError)?.description ?? error.localizedDescription
        }
        await refresh()
    }
}

extension AppModel {
    /// Opens the log window, with a game or bottle selected if there is a target.
    func openLogs(_ target: LogTarget?, _ openWindow: OpenWindowAction) {
        logWindow.show(target)
        openWindow(id: "logs")
    }
}
