import Darwin
import Dispatch
import Synchronization

/// Copies what programs print to a log. It runs in a process of its own, so that
/// programs can carry on when the app ends, and it ends when they all have.
///
/// Programs wait when a pipe is full, so one thread does nothing but empty it.
/// Another one writes to the disk, however long that takes. When programs print
/// faster than that for long, some of it is left out, and the log says so.
public enum LogWriter {
    public struct Options: Sendable {
        public var limits = LogOutput.Limits()
        public var hidesModules = false
        /// What waits for the disk, at most.
        public var queue = 8 << 20
        /// Bytes a second, once a log has used up its burst. A program that prints
        /// without end would otherwise keep the disk busy and wear it out.
        public var rate = 4 << 20
        public var burst = 16 << 20
        /// What to run beside the programs, and what the log calls it. See `Helper`.
        public var helper: (name: String, command: [String])?
        public init() {}
    }

    /// `bma-log [--hide-modules] [--display-on ENGINE [--except PROGRAM]...] LOG [NAME HELPER [ARGUMENT]...]`:
    /// writes standard input to LOG, and keeps the display on while a game of ENGINE is in
    /// front. HELPER runs beside it, and its messages have NAME in front.
    public static func main(_ arguments: [String]) -> Int32 {
        var options = Options(), engine: String?, except: [String] = [], arguments = arguments.dropFirst()
        while let option = arguments.first, arguments.count > 1 {
            if option == "--hide-modules" { options.hidesModules = true }
            else if option == "--display-on" { arguments = arguments.dropFirst(); engine = arguments.first }
            else if option == "--except" { arguments = arguments.dropFirst(); except += arguments.prefix(1) }
            else { break }
            arguments = arguments.dropFirst()
        }
        guard let path = arguments.popFirst(), arguments.count != 1 else {
            fputs("""
                usage: bma-log [--hide-modules] [--display-on ENGINE [--except PROGRAM]...] LOG [NAME HELPER [ARGUMENT]...]
                Writes standard input to a log for BrokeMyArm, and keeps the display on while a game is in front.
                HELPER runs until standard input ends.

                """, stderr)
            return 64
        }
        if let name = arguments.popFirst() { options.helper = (name, Array(arguments)) }
        let display = engine.map { DisplayKeeper(engine: $0, except: except) }
        display?.start()
        // Control-C in a Terminal reaches us too, but the program decides when it ends.
        signal(SIGINT, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        run(input: STDIN_FILENO, path: path, options: options)
        return 0
    }

    /// Returns when everything has closed the other end of `input`.
    public static func run(input: Int32, path: String, options: Options) {
        let queue = Queue(capacity: options.queue)
        let done = DispatchSemaphore(value: 0)
        let output = LogOutput(path: path, limits: options.limits)
        let helper = options.helper.map { Helper(name: $0.name, command: $0.command, folder: LogOutput.folder(of: path), queue: queue) }
        // The program could be on a disk that someone wants to eject.
        if input == STDIN_FILENO { chdir("/") }
        let writer = Writer(output: output, options: options)
        Thread.start("writer") {
            writer.run(queue)
            done.signal()
        }
        read(input, into: queue)
        helper?.end()
        queue.finish()
        done.wait()
    }

    private static func read(_ input: Int32, into queue: Queue) {
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 18, alignment: 16)
        defer { buffer.deallocate() }
        var line: [UInt8] = [], napped = false, busyReads = 0
        while true {
            if !line.isEmpty {
                // Give the rest of the line a moment, because its start decides whose it is.
                var descriptor = pollfd(fd: input, events: Int16(POLLIN), revents: 0)
                if poll(&descriptor, 1, 50) == 0 {
                    queue.add(line)
                    line = []
                }
            }
            let count = Darwin.read(input, buffer.baseAddress, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { break }
            let data = buffer[..<count]
            if let end = data.lastIndex(of: 0x0a) {
                queue.add(line + data[...end])
                line = Array(data[(end + 1)...])
            } else {
                line += data
                if line.count > LogFormatter.longestLine {
                    queue.add(line)
                    line = []
                }
            }
            // Wakes up less often while a program prints line by line. Not in a flood,
            // which fills the 64 KB that a pipe holds in less time than this.
            if napped && count >= 8192 { busyReads = 1000 }
            napped = count < 4096 && busyReads == 0
            if napped { usleep(2000) } else if busyReads > 0 { busyReads -= 1 }
        }
        if !line.isEmpty { queue.add(line) }
    }
}

/// What has been read but not written.
final class Queue: Sendable {
    struct Chunk {
        var data: [UInt8]
        var time: Int64
        /// The helper that wrote these lines, which are whole. Empty for a note of our own,
        /// and nil for everything else.
        var source: String?
        /// Lines that were left out before this.
        var lost = 0
    }

    private struct State {
        var chunks: [Chunk] = []
        /// Chunks before this one have been taken.
        var first = 0
        var size = 0
        var lost = 0
        var isFinished = false
    }

    private let state = Mutex(State())
    private let changed = DispatchSemaphore(value: 0)
    private let capacity: Int

    init(capacity: Int) { self.capacity = capacity }

    func note(_ text: String) { add(Array(text.utf8), from: "") }

    func add(_ data: [UInt8], from source: String? = nil) {
        var now = timespec()
        clock_gettime(CLOCK_REALTIME, &now)
        state.withLock { state in
            state.chunks.append(Chunk(data: data, time: Int64(now.tv_sec) * 1000 + Int64(now.tv_nsec) / 1_000_000, source: source))
            state.size += data.count
            while state.size > capacity && state.first < state.chunks.count - 1 {
                let old = Self.take(&state)
                state.lost += old.data.count { $0 == 0x0a }
            }
        }
        changed.signal()
    }

    func finish() {
        state.withLock { $0.isFinished = true }
        changed.signal()
    }

    var isFinished: Bool { state.withLock { $0.isFinished } }

    /// Waits for something to write. Nil at the end.
    func next() -> Chunk? {
        while true {
            let (chunk, isFinished) = state.withLock { state -> (Chunk?, Bool) in
                guard state.first < state.chunks.count else { return (nil, state.isFinished) }
                var chunk = Self.take(&state)
                chunk.lost = state.lost
                state.lost = 0
                return (chunk, false)
            }
            if let chunk { return chunk }
            if isFinished { return nil }
            changed.wait()
        }
    }

    private static func take(_ state: inout State) -> Chunk {
        let chunk = state.chunks[state.first]
        state.chunks[state.first].data = []
        state.first += 1
        state.size -= chunk.data.count
        // Moving the rest each time would be slow with many small ones.
        if state.first == state.chunks.count {
            state.chunks.removeAll(keepingCapacity: state.chunks.capacity < 1024)
            state.first = 0
        } else if state.first > 1024 {
            state.chunks.removeFirst(state.first)
            state.first = 0
        }
        return chunk
    }
}

private final class Writer: @unchecked Sendable { // Only its own thread uses it.
    private var output: LogOutput?
    private var formatter: LogFormatter
    private let options: LogWriter.Options

    init(output: consuming LogOutput?, options: LogWriter.Options) {
        self.output = output
        self.options = options
        formatter = LogFormatter(hidesModules: options.hidesModules)
    }

    func run(_ queue: Queue) {
        var allowance = Double(options.burst), last = DispatchTime.now().uptimeNanoseconds
        var text: [UInt8] = [], lost = 0
        while let chunk = queue.next() {
            text.removeAll(keepingCapacity: true)
            if output?.waitsTooLong == true {
                formatter.breakLine(into: &text)
                _ = output?.write(text, startsLine: false)
                text.removeAll(keepingCapacity: true)
            }
            let startsLine = formatter.isAtLineStart
            lost += chunk.lost
            if lost > 0 { formatter.note("(\(lost) lines were left out here, because they came too fast)", time: chunk.time, into: &text) }
            if let source = chunk.source {
                formatter.add(chunk.data, from: source, time: chunk.time, into: &text)
            } else {
                chunk.data.withUnsafeBytes { formatter.format($0, time: chunk.time, into: &text) }
            }
            // Without a file, or with a full disk, keep reading: the program mustn't notice.
            if output?.write(text, startsLine: startsLine) == true { lost = 0 } else { lost += chunk.data.count { $0 == 0x0a } }

            let now = DispatchTime.now().uptimeNanoseconds
            allowance = min(Double(options.burst), allowance + Double(now - last) / 1e9 * Double(options.rate)) - Double(text.count)
            last = now
            while allowance < 0 && !queue.isFinished {
                usleep(20_000)
                let now = DispatchTime.now().uptimeNanoseconds
                allowance += Double(now - last) / 1e9 * Double(options.rate)
                last = now
            }
        }
    }
}

enum Thread {
    static func start(_ name: String, _ body: @escaping @Sendable () -> Void) {
        DispatchQueue(label: "log." + name, qos: .utility).async(execute: body)
    }
}
