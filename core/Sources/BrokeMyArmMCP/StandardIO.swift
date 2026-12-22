import BrokeMyArmCore
import Foundation

extension MCPServer {
    /// Serves a client that started this process: messages on standard input and
    /// output, one per line. Returns when the client closes the input, or when we're told
    /// to quit.
    public func serveStandardIO() async {
        // Only messages may reach the client, so anything else that prints goes to
        // standard error instead.
        let output = dup(STDOUT_FILENO)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        for fd in [output, STDIN_FILENO] { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        // A client that's gone is an error of write(), not a signal that ends us.
        _ = fcntl(output, F_SETNOSIGPIPE, 1)

        let (lines, input) = AsyncStream.makeStream(of: Data.self)
        // A thread, because read() blocks. Foundation's `lines` also splits at
        // characters that JSON allows inside of a text.
        Thread.detachNewThread {
            var splitter = LineSplitter()
            var buffer = [UInt8](repeating: 0, count: 1 << 16)
            while true {
                let count = read(STDIN_FILENO, &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { break }
                for line in splitter.add(buffer[..<count]) { input.yield(line) }
            }
            input.finish()
        }
        let signals = [SIGTERM, SIGINT, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { input.finish() }
            source.resume()
            return source
        }
        await serve(lines) { message in
            // Requests are answered at the same time, but messages must not mix.
            Self.writing.withLock {
                (message + Data("\n".utf8)).withUnsafeBytes { bytes in
                    var rest = bytes[...]
                    while !rest.isEmpty {
                        let count = write(output, UnsafeRawBufferPointer(rebasing: rest).baseAddress, rest.count)
                        if count < 0 && errno == EINTR { continue }
                        guard count > 0 else { return }
                        rest = rest.dropFirst(count)
                    }
                }
            }
        }
        for source in signals { source.cancel() }
    }

    private static let writing = NSLock()
}

/// Puts lines together from pieces of any size.
struct LineSplitter {
    private var rest = Data()

    mutating func add(_ bytes: some Sequence<UInt8>) -> [Data] {
        var lines: [Data] = []
        for part in Data(bytes).split(separator: 0x0A, omittingEmptySubsequences: false).enumerated() {
            if part.offset > 0 {
                lines.append(rest)
                rest = Data()
            }
            rest.append(part.element)
        }
        return lines
    }
}
