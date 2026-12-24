import Foundation
import Synchronization

/// A Windows program that is running, whatever started it.
public struct BottleProcess: Identifiable, Hashable, Sendable {
    /// Its ID on the Mac.
    public let pid: Int32
    public let started: Date
    /// Its Windows path, such as `C:\Games\X\x.exe`. It comes from the program, so
    /// don't trust it. Only a name when the path isn't known yet.
    public let program: String
    /// Whether it came with the engine: services.exe, explorer.exe and so on.
    public let isPartOfWindows: Bool

    public init(pid: Int32, started: Date, program: String, isPartOfWindows: Bool = false) {
        self.pid = pid
        self.started = started
        self.program = program
        self.isPartOfWindows = isPartOfWindows
    }

    /// macOS reuses process IDs, so this has the start time as well.
    public var id: String { "\(pid)-\(Int64((started.timeIntervalSince1970 * 1_000_000).rounded()))" }
    /// The file's name, such as `x.exe`.
    public var name: String { String(program.split(separator: "\\").last ?? Substring(program)) }
}

/// Finds and signals the Windows programs in bottles. Tests replace this.
public protocol BottleProcessTable: Sendable {
    /// Oldest first. Bottles in which nothing runs are left out.
    func processes(in bottles: [BottlePaths]) -> [BottlePaths: [BottleProcess]]
    func send(signal: Int32, to process: BottleProcess)
}

extension BottleStore {
    /// What runs in a bottle, oldest first, however it was started. Starts nothing
    /// and takes a few milliseconds, so it's fine to ask every second, though not
    /// on the main thread.
    public func processes(in id: Bottle.ID) -> [BottleProcess] {
        let paths = paths(id)
        return withDrives(runtime.table.processes(in: [paths])[paths] ?? [], in: id)
    }

    /// The same for several bottles, for the price of one.
    public func processes(in ids: some Sequence<Bottle.ID>) -> [Bottle.ID: [BottleProcess]] {
        let bottles = Dictionary(ids.map { (paths($0), $0) }) { first, _ in first }
        guard !bottles.isEmpty else { return [:] }
        return Dictionary(uniqueKeysWithValues: runtime.table.processes(in: Array(bottles.keys)).map { (bottles[$0]!, withDrives($1, in: bottles[$0]!)) })
    }

    /// Names programs in the bottle's folders by their drive, such as `D:`. The table
    /// doesn't know those, so it puts them on `Z:`, which is the whole Mac.
    private func withDrives(_ processes: [BottleProcess], in id: Bottle.ID) -> [BottleProcess] {
        func isOnZ(_ process: BottleProcess) -> Bool { process.program.hasPrefix("Z:\\") }
        guard processes.contains(where: isOnZ), let bottle = try? bottle(id), !bottle.settings.folders.isEmpty else { return processes }
        return processes.map { process in
            guard isOnZ(process) else { return process }
            let file = URL(filePath: String(process.program.dropFirst(2)).replacing("\\", with: "/"))
            return BottleProcess(pid: process.pid, started: process.started, program: bottle.windowsPath(file), isPartOfWindows: process.isPartOfWindows)
        }
    }
}

extension BottleStore {
    /// Which of a bottle's games run, as opposed to something else in it. A program
    /// that has ended still counts while others run that aren't games themselves,
    /// because it may have started them.
    ///
    /// Looks at the games' files, which can take long on a disk that sleeps, so don't
    /// call it on the main thread. `ActivityMonitor.games` has the result.
    /// - Parameter processes: What runs in the bottle, or nil to look.
    public func runningGames(in bottle: Bottle, activity: BottleActivity, processes: [BottleProcess]? = nil) -> Set<Game.ID> {
        running(bottle.settings.games, in: bottle, activity: activity, processes: processes)
    }

    /// - Parameter countsHandOver: Whether a program that has ended counts too, because it
    ///   may have started what runs now.
    func running(_ games: [Game], in bottle: Bottle, activity: BottleActivity, processes: [BottleProcess]?, countsHandOver: Bool = true) -> Set<Game.ID> {
        guard case .running(let session) = activity, !games.isEmpty else { return [] }
        let paths = bottle.paths
        let programs = (processes ?? self.processes(in: bottle.id)).filter { !$0.isPartOfWindows }
        let running = Set(programs.compactMap { paths.fileIdentity(windowsPath: $0.program) })
        let files = Dictionary(uniqueKeysWithValues: games.map { ($0.id, paths.fileIdentity(windowsPath: $0.program)) })
        let isOnlyGames = running.isSubset(of: files.values.compactMap(\.self))
        return Set(games.filter { game in
            if let file = files[game.id] ?? nil, running.contains(file) { return true }
            guard let session, let file = try? LaunchPlan.locate(game.program, paths: paths, folders: bottle.settings.folders) else { return false }
            return switch session.state(of: file.path) {
            case .running: true
            case .notStarted: false
            // While a bottle starts or winds down, only parts of Windows run.
            case .ended: countsHandOver && (programs.isEmpty || !isOnlyGames)
            }
        }.map(\.id))
    }
}

extension ProgramRunner {
    /// Ends one program and leaves the rest of the bottle running, by force if it
    /// doesn't react within five seconds. Unsaved progress is lost. Does nothing if
    /// the program has already ended.
    @concurrent
    public func quit(_ process: BottleProcess, in id: Bottle.ID) async throws {
        for signal in [SIGTERM, SIGKILL] {
            // Looks again each time: the ID may belong to something else by now.
            guard isRunning(process, in: id) else { return }
            store.runtime.table.send(signal: signal, to: process)
            let deadline = ContinuousClock.now + .seconds(5)
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
                if !isRunning(process, in: id) { return }
            }
        }
        throw CoreError.programWouldNotQuit(name: process.name)
    }

    private func isRunning(_ process: BottleProcess, in id: Bottle.ID) -> Bool {
        store.processes(in: id).contains { $0.id == process.id }
    }
}

extension BottlePaths {
    /// The device and number of a program's file, which say whether two paths, on
    /// any drive and in any case, are the same file. Only compare the result: a
    /// program in the bottle can point a drive anywhere.
    func fileIdentity(windowsPath: String) -> FileIdentity? {
        func drive(_ letter: String) -> String { prefix.appending(path: "dosdevices/\(letter.lowercased()):").path }
        guard let match = WindowsLink.follow(windowsPath, root: drive).wholeMatch(of: /([A-Za-z]):[\\\/](.*)/) else { return nil }
        return FileIdentity(path: drive(String(match.1)) + "/" + match.2.replacing("\\", with: "/"))
    }
}

struct FileIdentity: Hashable, Sendable {
    let device: dev_t
    let number: ino_t

    init?(path: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        self.init(info)
    }

    init(_ info: stat) {
        device = info.st_dev
        number = info.st_ino
    }
}

// MARK: - The real thing

/// Reads the list of processes from macOS, which shows people the arguments and
/// environment of their own programs. `WINEPREFIX` in there names the bottle, for
/// sandboxed programs too.
public struct SystemProcessTable: BottleProcessTable {
    public init() {}

    public func processes(in bottles: [BottlePaths]) -> [BottlePaths: [BottleProcess]] {
        let prefixes = Dictionary(bottles.map { ($0.prefix.path, $0) }) { first, _ in first }
        var result: [BottlePaths: [BottleProcess]] = [:]
        var seen: Set<ProcessIdentity> = []
        Self.withArgumentBuffer { buffer in
            for pid in Self.ownProcesses() {
                guard let loader = Self.executable(pid), Self.isWine(loader), let identity = ProcessIdentity(pid: pid, afterExec: true),
                    let arguments = Self.arguments(pid, buffer), let prefix = arguments.prefix, let paths = Self.bottle(prefix, prefixes)
                else { continue }
                seen.insert(identity)
                let found = Self.program(identity, arguments: arguments, loader: loader, paths: paths)
                result[paths, default: []].append(BottleProcess(pid: pid, started: identity.startDate, program: found.path, isPartOfWindows: found.isPartOfWindows))
            }
        }
        Self.known.withLock { known in known = known.filter { seen.contains($0.key) || $0.key.isAlive } }
        return result.mapValues { $0.sorted { ($0.started, $0.pid) < ($1.started, $1.pid) } }
    }

    public func send(signal: Int32, to process: BottleProcess) {
        guard let now = ProcessIdentity(pid: process.pid), now.startDate == process.started else { return }
        kill(process.pid, signal)
    }

    // MARK: Which program it is

    private struct Program { var path: String, isPartOfWindows: Bool }

    /// What was worked out from the files that a process has mapped. A process
    /// keeps its program for life, and looking costs about 5 milliseconds.
    private static let known = Mutex<[ProcessIdentity: Program]>([:])

    private static func program(_ identity: ProcessIdentity, arguments: Arguments, loader: String, paths: BottlePaths) -> Program {
        if let program = known.withLock({ $0[identity] }) { return program }
        let command = printable(arguments.program)
        let isWindowsPath = command.wholeMatch(of: /[A-Za-z]:\\.*/) != nil
        let commandName = command.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map { $0.lowercased() } ?? ""

        // The command line can say anything, even the path of another program, so the
        // file has the last word. Programs don't always end in .exe: installers often
        // run a .tmp. So prefer the name on the command line, then any other .exe.
        var exact: String?, other: String?
        forEachMappedFile(identity.pid) { path in
            let name = (path as NSString).lastPathComponent.lowercased()
            if name == commandName || name == commandName + ".exe" {
                exact = path
                return false
            }
            if other == nil && name.hasSuffix(".exe") { other = path }
            return true
        }

        let engine = engineFolder(loader: loader)
        var program: Program
        if let file = exact ?? other {
            let name = (file as NSString).lastPathComponent
            if let engine, file.hasPrefix(engine + "/lib/wine/") {
                let folder = file.contains("/i386-windows/") ? "syswow64" : "system32"
                program = Program(path: exact != nil && isWindowsPath ? command : "C:\\windows\\\(folder)\\\(name)", isPartOfWindows: true)
            } else {
                program = Program(path: printable(paths.windowsPath(URL(filePath: file))), isPartOfWindows: false)
            }
        } else {
            program = Program(path: command.hasPrefix("/") ? paths.windowsPath(URL(filePath: command)) : command, isPartOfWindows: false)
        }
        // Wine puts copies of its own programs in the bottle, and starts some by name.
        if let engine, !program.isPartOfWindows, program.path.lowercased().hasPrefix("c:\\windows\\") || !program.path.contains("\\") {
            let name = program.path.split(separator: "\\").last.map { $0.lowercased() } ?? ""
            program.isPartOfWindows = ["x86_64", "i386"].contains { access("\(engine)/lib/wine/\($0)-windows/\(name)", F_OK) == 0 }
        }
        // While it's still starting, its file isn't there yet, so look again next time.
        if exact != nil || other != nil || identity.startDate.timeIntervalSinceNow < -10 {
            known.withLock { $0[identity] = program }
        }
        return program
    }

    /// The program chose its name, and it ends up in terminals and windows.
    private static func printable(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { ![.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }).prefix(1024))
    }

    /// The names of the program that Wine runs every Windows program with.
    static func isWine(_ path: String) -> Bool {
        ["/wine", "/wine64", "/wine-preloader", "/wine64-preloader"].contains { path.hasSuffix($0) }
    }

    /// From `ENGINE/bin/wine` or `ENGINE/lib/wine/x86_64-unix/wine`.
    private static func engineFolder(loader: String) -> String? {
        for part in ["/lib/wine/", "/bin/"] {
            if let range = loader.range(of: part, options: .backwards) { return String(loader[..<range.lowerBound]) }
        }
        return nil
    }

    private static func bottle(_ prefix: String, _ prefixes: [String: BottlePaths]) -> BottlePaths? {
        if let paths = prefixes[prefix] { return paths }
        // Something else may have started it, with another way to write the path.
        guard let identity = FileIdentity(path: prefix) else { return nil }
        return prefixes.first { FileIdentity(path: $0.key) == identity }?.value
    }

    // MARK: Asking macOS

    /// Whether any program in a folder runs, whoever started it.
    static func isRunning(from folder: URL) -> Bool {
        guard let real = realpath(folder.path, nil) else { return false }
        defer { free(real) }
        let prefix = String(cString: real) + "/"
        return ownProcesses().contains { executable($0)?.hasPrefix(prefix) == true }
    }

    private static func ownProcesses() -> [Int32] {
        var pids = [Int32](repeating: 0, count: 4096)
        while true {
            let size = Int32(pids.count * MemoryLayout<Int32>.size)
            let used = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &pids, size)
            guard used > 0 else { return [] }
            // A full list may have been cut off.
            if used < size { return pids.prefix(Int(used) / MemoryLayout<Int32>.size).filter { $0 > 0 } }
            pids = [Int32](repeating: 0, count: pids.count * 2)
        }
    }

    private static func executable(_ pid: Int32) -> String? {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4 * Int(MAXPATHLEN)) { path in
            proc_pidpath(pid, path.baseAddress!, UInt32(path.count)) > 0 ? String(cString: path.baseAddress!) : nil
        }
    }

    struct Arguments {
        /// The Windows program, as whoever started it wrote it.
        var program: String
        var prefix: String?
    }

    private static func withArgumentBuffer(_ body: (UnsafeMutableRawBufferPointer) -> Void) {
        var size: Int32 = 0, length = MemoryLayout<Int32>.size
        if sysctlbyname("kern.argmax", &size, &length, nil, 0) != 0 { size = 1 << 20 }
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(size), alignment: 8)
        defer { buffer.deallocate() }
        body(buffer)
    }

    private static func arguments(_ pid: Int32, _ buffer: UnsafeMutableRawBufferPointer) -> Arguments? {
        var name = [CTL_KERN, KERN_PROCARGS2, pid], length = buffer.count
        guard sysctl(&name, 3, buffer.baseAddress, &length, nil, 0) == 0 else { return nil }
        return parse(UnsafeRawBufferPointer(rebasing: buffer[..<length]))
    }

    /// The number of arguments, the path of the executable, the arguments and then
    /// the environment, each ending with a zero. Wine takes itself out of the
    /// arguments, but the number stays, so it doesn't say where they end.
    static func parse(_ data: UnsafeRawBufferPointer) -> Arguments? {
        guard data.count > 4 else { return nil }
        let strings = data[4...].split(separator: 0).lazy.map { String(decoding: $0, as: UTF8.self) }
        guard let program = strings.dropFirst().first(where: { !isWine($0) }) else { return nil }
        // An argument could look like the variable, but the environment comes last.
        let key = "WINEPREFIX="
        return Arguments(program: program, prefix: strings.last { $0.hasPrefix(key) }.map { String($0.dropFirst(key.count)) })
    }

    /// Goes through the files that a process has mapped from their start, until
    /// `body` returns false.
    private static func forEachMappedFile(_ pid: Int32, _ body: (String) -> Bool) {
        var region = proc_regionwithpathinfo(), address: UInt64 = 0
        let size = Int32(MemoryLayout<proc_regionwithpathinfo>.size)
        var last = ""
        while proc_pidinfo(pid, PROC_PIDREGIONPATHINFO, address, &region, size) > 0 {
            let next = region.prp_prinfo.pri_address + region.prp_prinfo.pri_size
            guard next > address else { return }
            address = next
            guard region.prp_vip.vip_vi.vi_stat.vst_ino != 0, region.prp_prinfo.pri_offset == 0 else { continue }
            let path = withUnsafeBytes(of: &region.prp_vip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if path.isEmpty || path == last { continue }
            last = path
            if !body(path) { return }
        }
    }
}
