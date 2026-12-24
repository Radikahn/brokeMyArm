import Foundation

/// Runs a script or another tool and reads what it prints, line by line.
enum LineReader {
    /// What a tool may need from our own environment: where the user's files are, and how
    /// to get to the internet.
    static let passedOn: Set = ["HOME", "TMPDIR", "http_proxy", "https_proxy", "HTTPS_PROXY", "all_proxy", "ALL_PROXY", "no_proxy", "NO_PROXY"]

    /// Passes on every line of the output and the errors. Cancelling the task ends the
    /// tool, and this waits until it has cleaned up.
    /// - Parameters:
    ///   - environment: The complete environment. Nothing is inherited.
    ///   - endsChildren: When cancelled, also end what the tool started. For a script that
    ///     doesn't do so itself.
    static func run(_ tool: URL, _ arguments: [String], environment: [String: String], directory: URL = URL(filePath: "/"),
                    priority: QualityOfService = .default, endsChildren: Bool = false, line: (String) -> Void) async throws -> ExitStatus {
        let process = Process(), pipe = Pipe()
        process.executableURL = tool
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = directory
        process.qualityOfService = priority
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe

        let (output, continuation) = AsyncStream<Data>.makeStream()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                continuation.finish()
            } else {
                continuation.yield(data)
            }
        }
        let launched = SystemProcess(process)
        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            throw error
        }
        return await withTaskCancellationHandler {
            var rest = Data()
            for await data in output {
                rest += data
                while let end = rest.firstIndex(of: 10) {
                    line(String(decoding: rest[..<end], as: UTF8.self))
                    rest = Data(rest[(end + 1)...])
                }
            }
            if !rest.isEmpty { line(String(decoding: rest, as: UTF8.self)) }
            return await launched.waitForExit()
        } onCancel: {
            let children = endsChildren ? descendants(of: launched.processIdentifier) : []
            launched.send(signal: SIGTERM)
            for child in children { kill(child, SIGTERM) }
        }
    }

    private static func descendants(of parent: Int32) -> [Int32] {
        guard parent > 0 else { return [] }
        var children = [Int32](repeating: 0, count: 512)
        let count = Int(proc_listchildpids(parent, &children, Int32(children.count * MemoryLayout<Int32>.size)))
        return children.prefix(max(0, min(count, children.count))).filter { $0 > 0 }.flatMap { [$0] + descendants(of: $0) }
    }
}
