import Darwin
import Dispatch
import Synchronization

/// Runs a program beside the ones whose messages this writes: it starts when they do, and
/// ends when they all have. Its own messages go into the log too.
///
/// `bma-log` does this, because it lives as long as they do, even if the app ends first.
final class Helper: Sendable {
    private struct State {
        /// 0 while it doesn't run. It counts until it has been waited for, so this is never
        /// the number of another process.
        var pid: pid_t = 0
        /// Closing this asks it to end.
        var input: Int32 = -1
        var isEnding = false
    }

    private let name: String
    private let command: [String]
    private let queue: Queue
    private let state = Mutex(State())
    private let ended = DispatchSemaphore(value: 0)

    /// - Parameter folder: Only one helper at a time runs for the logs in a folder, which
    ///   are those of one bottle. The next one waits until it has ended.
    init(name: String, command: [String], folder: String, queue: Queue) {
        self.name = name
        self.command = command
        self.queue = queue
        // Opened now, so that it can move with its bottle.
        let lock = open(folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        Thread.start("helper") { [self] in
            while flock(lock, LOCK_EX) != 0 && errno == EINTR {}
            run()
            close(lock)
            ended.signal()
        }
    }

    /// Asks it to end, and makes sure that it does.
    func end() {
        let isRunning = state.withLock { state in
            state.isEnding = true
            if state.input >= 0 { close(state.input) }
            state.input = -1
            return state.pid != 0
        }
        guard isRunning, ended.wait(timeout: .now() + 2) == .timedOut else { return }
        queue.note("(\(name) is still running, so it's stopped now)")
        for signal in [SIGTERM, SIGKILL] {
            state.withLock { if $0.pid != 0 { kill($0.pid, signal) } }
            if ended.wait(timeout: .now() + 1) == .success { return }
        }
    }

    private func run() {
        guard let (pid, output) = start() else { return }
        copy(output)
        close(output)
        var info = siginfo_t(), status: Int32 = 0
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) != 0 && errno == EINTR {}
        let isEarly = state.withLock { state in
            waitpid(pid, &status, 0)
            state.pid = 0
            if state.input >= 0 { close(state.input) }
            state.input = -1
            return !state.isEnding
        }
        // As in the macros of <sys/wait.h>, which Swift doesn't have.
        let signal = status & 0x7f
        if isEarly { queue.note("(\(name) has ended, \(signal == 0 ? "with code \(status >> 8 & 0xff)" : "because of signal \(signal)"). What needs it won't work until the next start)") }
    }

    /// Nil if it couldn't start, or needn't any more.
    private func start() -> (pid: pid_t, output: Int32)? {
        state.withLock { state in
            guard !state.isEnding else { return nil }
            var input: [Int32] = [-1, -1], output: [Int32] = [-1, -1], pid: pid_t = 0
            var problem = pipe(&input) == 0 && pipe(&output) == 0 ? 0 : errno
            if problem == 0 { problem = spawn(&pid, input: input[0], output: output[1]) }
            for end in [input[0], output[1]] + (problem == 0 ? [] : [input[1], output[0]]) where end >= 0 { close(end) }
            guard problem == 0 else {
                queue.note("(\(name) couldn't start: \(String(cString: strerror(problem))))")
                return nil
            }
            (state.pid, state.input) = (pid, input[1])
            return (pid, output[0])
        }
    }

    private func spawn(_ pid: inout pid_t, input: Int32, output: Int32) -> Int32 {
        var files: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&files)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&files)
            posix_spawnattr_destroy(&attributes)
        }
        for (from, to) in [(input, STDIN_FILENO), (output, STDOUT_FILENO), (output, STDERR_FILENO)] { posix_spawn_file_actions_adddup2(&files, from, to) }
        // It gets no other open file of ours. And no Control-C from a Terminal: like us, it
        // stays as long as the programs do.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        // This thread blocks signals, and `main` ignores two. Both would pass on to it.
        var signals = sigset_t()
        sigemptyset(&signals)
        posix_spawnattr_setsigmask(&attributes, &signals)
        for signal in [SIGINT, SIGHUP] { sigaddset(&signals, signal) }
        posix_spawnattr_setsigdefault(&attributes, &signals)
        var arguments = command.map { strdup($0) } + [nil], environment: [UnsafeMutablePointer<CChar>?] = [nil]
        defer { arguments.forEach { free($0) } }
        return posix_spawn(&pid, command[0], &files, &attributes, &arguments, &environment)
    }

    /// Returns when it has closed its output, at the latest when it ends.
    private func copy(_ output: Int32) {
        var text: [UInt8] = []
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 14, alignment: 16)
        defer { buffer.deallocate() }
        while true {
            let count = read(output, buffer.baseAddress, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { break }
            text += buffer[..<count]
            // Whole lines only, because they go between those of other programs.
            guard let end = text.lastIndex(of: 0x0a) ?? (text.count > LogFormatter.longestLine ? text.count - 1 : nil) else { continue }
            queue.add(Array(text[...end]), from: name)
            text.removeSubrange(...end)
        }
        if !text.isEmpty { queue.add(text, from: name) }
    }
}
