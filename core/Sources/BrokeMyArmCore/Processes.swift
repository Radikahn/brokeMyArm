import Foundation
import Synchronization

/// How a Mac process ended.
public enum ExitStatus: Hashable, Sendable {
    /// Wine passes on only the lowest 8 bits of a Windows exit code.
    case exited(Int32)
    case killed(signal: Int32)
}

/// Everything needed to start a process.
public struct ProcessSpec: Hashable, Sendable {
    public var executable: URL
    public var arguments: [String]
    /// The complete environment. Nothing is inherited.
    public var environment: [String: String]
    public var workingDirectory: URL
    /// Receives standard output and standard error, added to the end.
    public var log: URL?
    /// Keeps the display on while a game is in front. Needs a log, because `bma-log` does it.
    public var display: DisplayUse?
    /// Runs beside this process until everything that it started has ended. Needs a log too.
    public var helper: Helper?

    public struct DisplayUse: Hashable, Sendable {
        public var engine: URL
        /// File names of programs that aren't games, such as a launcher's.
        public var except: [String]
    }

    public struct Helper: Hashable, Sendable {
        /// What the log calls it.
        public var name: String
        /// The path of what to start, and its arguments.
        public var command: [String]
    }

    public init(executable: URL, arguments: [String], environment: [String: String], workingDirectory: URL, log: URL?) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.log = log
    }
}

public protocol LaunchedProcess: Sendable {
    var processIdentifier: Int32 { get }
    /// May be called several times, before or after the process ends.
    func waitForExit() async -> ExitStatus
    func send(signal: Int32)
}

/// Starts processes. Tests replace this to run without Wine.
public protocol ProcessLauncher: Sendable {
    func launch(_ spec: ProcessSpec) throws -> any LaunchedProcess
}

/// Finds the Wine server of a prefix. While one exists, programs are running.
public protocol WineServerLocator: Sendable {
    func isServerRunning(prefix: URL) -> Bool
}

public struct WineRuntime: Sendable {
    public var processes: any ProcessLauncher
    public var servers: any WineServerLocator
    public var table: any BottleProcessTable

    public init(processes: any ProcessLauncher = SystemProcessLauncher(), servers: any WineServerLocator = SystemWineServerLocator(),
                table: any BottleProcessTable = SystemProcessTable()) {
        self.processes = processes
        self.servers = servers
        self.table = table
    }
}

// MARK: - The real thing

public struct SystemProcessLauncher: ProcessLauncher {
    public init() {}

    public func launch(_ spec: ProcessSpec) throws -> any LaunchedProcess {
        let process = Process()
        process.executableURL = spec.executable
        process.arguments = spec.arguments
        var environment = spec.environment
        process.currentDirectoryURL = spec.workingDirectory
        process.standardInput = FileHandle.nullDevice
        var output = FileHandle.nullDevice
        if let log = spec.log {
            let fd = open(log.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw CoreError.fileProblem(action: "write to", path: log.path, reason: posixReason()) }
            // A separate process rather than a task, so that the program can carry
            // on when ours ends. It ends when everything has closed the pipe. A
            // sandboxed program couldn't use the file itself anyway: macOS keeps it
            // from open files outside the folders it may write to.
            let pipe = Pipe()
            let writer = Process()
            if let tool = LogWriterTool.url {
                writer.executableURL = tool
                let wineDebug = environment["WINEDEBUG"]
                // Someone who asked for these messages wants to see them.
                let display = spec.display.map { ["--display-on", $0.engine.path] + $0.except.flatMap { ["--except", $0] } } ?? []
                writer.arguments = (wineDebug?.contains("loaddll") == false ? ["--hide-modules"] : []) + display + [log.path]
                    + (spec.helper.map { [$0.name] + $0.command } ?? [])
                if let wineDebug { environment["WINEDEBUG"] = LogWriterTool.addChannels(to: wineDebug) }
                close(fd)
            } else {
                // Only when someone built just a part of the package. Nothing limits the log then.
                writer.executableURL = URL(filePath: "/bin/cat")
                writer.standardOutput = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            }
            writer.environment = [:]
            writer.standardInput = pipe.fileHandleForReading
            writer.standardError = FileHandle.nullDevice
            try writer.run()
            output = pipe.fileHandleForWriting
        }
        process.environment = environment
        process.standardOutput = output
        process.standardError = output
        let launched = SystemProcess(process)
        try process.run()
        return launched
    }
}

final class SystemProcess: LaunchedProcess {
    private struct State {
        var status: ExitStatus?
        var waiters: [CheckedContinuation<ExitStatus, Never>] = []
    }

    // Foundation documents Process as unsafe to share, so all access is locked.
    private struct Box: @unchecked Sendable { let process: Process }
    private let box: Mutex<Box>
    private let state = Mutex(State())

    init(_ process: Process) {
        box = Mutex(Box(process: process))
        process.terminationHandler = { [weak self] process in
            let status: ExitStatus = process.terminationReason == .exit ? .exited(process.terminationStatus) : .killed(signal: process.terminationStatus)
            self?.finish(status)
        }
    }

    private func finish(_ status: ExitStatus) {
        let waiters = state.withLock { state in
            state.status = status
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume(returning: status) }
    }

    var processIdentifier: Int32 { box.withLock { $0.process.processIdentifier } }

    func waitForExit() async -> ExitStatus {
        await withCheckedContinuation { continuation in
            let status = state.withLock { state in
                if state.status == nil { state.waiters.append(continuation) }
                return state.status
            }
            if let status { continuation.resume(returning: status) }
        }
    }

    func send(signal: Int32) {
        box.withLock { if $0.process.isRunning { kill($0.process.processIdentifier, signal) } }
    }
}

/// Looks for the lock that a Wine server holds for as long as it runs. This is
/// how Wine itself finds the server, in `server/request.c`.
public struct SystemWineServerLocator: WineServerLocator {
    public init() {}

    public func isServerRunning(prefix: URL) -> Bool {
        var info = stat()
        guard stat(prefix.path, &info) == 0 else { return false }
        let device = String(UInt64(bitPattern: Int64(info.st_dev)), radix: 16)
        let lockFile = "/tmp/.wine-\(getuid())/server-\(device)-\(String(info.st_ino, radix: 16))/lock"
        let fd = open(lockFile, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var lock = flock(l_start: 0, l_len: 1, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
        guard fcntl(fd, F_GETLK, &lock) == 0 else { return false }
        return lock.l_type != Int16(F_UNLCK)
    }
}

/// A process ID together with its start time, so a reused ID isn't mistaken for
/// the original process.
struct ProcessIdentity: Codable, Hashable, Sendable {
    let pid: Int32
    let started: UInt64

    /// - Parameter afterExec: Only accept a process that has started its program. Until
    ///   then, a new process looks like a second copy of the one that made it.
    init?(pid: Int32, afterExec: Bool = false) {
        guard let info = Self.info(pid), !afterExec || info.pbi_flags & UInt32(PROC_FLAG_EXEC) != 0 else { return nil }
        self.pid = pid
        started = Self.startTime(info)
    }

    var isAlive: Bool { Self.info(pid).map(Self.startTime) == started }
    var startDate: Date { Date(timeIntervalSince1970: Double(started) / 1_000_000) }

    private static func startTime(_ info: proc_bsdinfo) -> UInt64 { info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec }

    private static func info(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != UInt32(SZOMB) else { return nil }
        return info
    }
}
