import Foundation

/// An engine that somebody else built and that we can download.
public struct ReadyMadeEngine: Identifiable, Hashable, Sendable {
    /// What `tools/fetch-prebuilt-engine.sh` calls it, such as `wine-8.16-3shain`.
    public let name: String
    /// The `Engine.id` it has once it's installed.
    public let id: String
    /// Without what is on this Mac already.
    public let downloadSize: Int64
    /// The room that installing takes, which is more than the engine keeps.
    public let neededSpace: Int64
    public let installedSize: Int64

    /// Such as "Wine 8.16 with DXMT 0.81".
    public var displayName: String { Engine.displayName(id: id, manifest: nil) }
    /// One sentence or two on what it's good for.
    public var purpose: String { Engine.purpose(id: id, manifest: nil) ?? "" }
    /// The one to install when there is none.
    public var isRecommended: Bool { id == Engine.provenID }

    /// A line of `fetch-prebuilt-engine.sh --list`.
    init?(line: some StringProtocol) {
        let fields = line.split(separator: "\t")
        guard fields.count >= 5, let download = Int64(fields[2]), let needed = Int64(fields[3]), let installed = Int64(fields[4]) else { return nil }
        name = String(fields[0])
        id = String(fields[1])
        downloadSize = download
        neededSpace = needed
        installedSize = installed
    }
}

public enum EngineProgress: Hashable, Sendable {
    /// Another window or command is installing an engine.
    case waiting
    case preparing
    case downloading(CopyProgress)
    case unpacking

    public var message: String {
        switch self {
        case .waiting: "Waiting for another installation"
        case .preparing: "Preparing"
        case .downloading: "Downloading"
        case .unpacking: "Unpacking"
        }
    }
}

/// Installs ready-made engines, by running `tools/fetch-prebuilt-engine.sh`. Only the
/// script knows where they come from and how the pieces fit together.
public struct EngineInstaller: Sendable {
    let engines: EngineStore
    /// The script. Nil when it's missing.
    let tool: URL?

    /// What can be installed, the recommended one first. Includes the ones that are
    /// installed already.
    @concurrent
    public func available() async throws -> [ReadyMadeEngine] {
        var list: [ReadyMadeEngine] = [], other: [String] = []
        let status = try await run(["--list"]) { line in
            if let engine = ReadyMadeEngine(line: line) { list.append(engine) } else { other.append(line) }
        }
        try Task.checkCancellation()
        guard status == .exited(0), !list.isEmpty else {
            throw CoreError.engineInstallFailed(engine: "The engine", reason: other.last ?? "the list of engines can't be read")
        }
        return list.filter(\.isRecommended) + list.filter { !$0.isRecommended }
    }

    /// Downloads and unpacks an engine. Takes minutes, and does nothing if it's
    /// installed already. It appears in one step at the end: after a failure, after
    /// cancelling the task or when this program ends, nothing is left of it.
    /// - Parameter id: The engine's `id` or `name`.
    @concurrent
    public func install(_ id: String, progress: @Sendable (EngineProgress) -> Void = { _ in }) async throws -> Engine {
        progress(.preparing)
        let list = try await available()
        guard let wanted = list.first(where: { $0.id == id || $0.name == id }) else {
            throw CoreError.engineNotReadyMade(name: id, available: list.map(\.name))
        }
        engines.removeLeftovers()
        let isInstalled = engines.all().contains { $0.id == wanted.id }
        if !isInstalled {
            let free = freeSpace
            guard free >= wanted.neededSpace else { throw CoreError.notEnoughSpace(needed: wanted.neededSpace, available: free) }
        }

        var failure: (reason: String, details: String)?, isDone = false, other: [String] = []
        let status = try await run(["--engine-only", "--progress", wanted.name]) { line in
            let fields = line.split(separator: "\t", maxSplits: 2).map(String.init)
            switch (fields.first, fields.count) {
            case ("waiting", 1): progress(.waiting)
            case ("downloading", 3):
                if let done = Int64(fields[1]), let total = Int64(fields[2]) { progress(.downloading(CopyProgress(copied: done, total: total))) }
            case ("unpacking", 1): progress(.unpacking)
            case ("done", _): isDone = true
            case ("failed", 2...): failure = (fields[1], fields.count > 2 ? fields[2] : "")
            default: other.append(line)
            }
        }
        // It may have finished just before it was cancelled.
        if status == .exited(0), isDone, let engine = engines.all().first(where: { $0.id == wanted.id }) { return engine }
        try Task.checkCancellation()
        let details = [failure?.details ?? "", other.last ?? ""].first { !$0.isEmpty } ?? "it stopped without saying why"
        func failed(_ reason: String) -> CoreError { .engineInstallFailed(engine: wanted.displayName, reason: reason) }
        switch failure?.reason {
        case "space": throw CoreError.notEnoughSpace(needed: wanted.neededSpace, available: freeSpace)
        case "offline": throw failed("the download stopped, or its server can't be reached. Check the internet connection and try again")
        case "download": throw failed("its server didn't send it (\(details))")
        case "checksum": throw failed("what was downloaded isn't what it should be, so it was thrown away. Try again, and if that doesn't help, try another network")
        default: throw failed(details)
        }
    }

    private var freeSpace: Int64 { CopyEstimate(from: engines.directory, size: 0, to: engines.directory).available }

    /// Runs the script and passes on every line it prints. Cancelling the task ends
    /// the script, and this waits until it has cleaned up.
    ///
    /// The script notices when nobody reads its output any more, so it also ends when
    /// this program does.
    private func run(_ arguments: [String], line: (String) -> Void) async throws -> ExitStatus {
        // The script always uses a folder with this name.
        guard let tool, engines.directory.lastPathComponent == "engines" else { throw CoreError.engineToolMissing }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(filePath: "/bin/bash")
        process.arguments = [tool.path] + arguments
        let inherited = ProcessInfo.processInfo.environment
        let passedOn = ["HOME", "TMPDIR", "http_proxy", "https_proxy", "HTTPS_PROXY", "all_proxy", "ALL_PROXY", "no_proxy", "NO_PROXY"]
        process.environment = inherited.filter { passedOn.contains($0.key) }.merging([
            "BMA_CACHE": engines.directory.deletingLastPathComponent().path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            // An app has no language set, and then `tar` can't unpack every name.
            "LC_ALL": "en_US.UTF-8",
        ]) { $1 }
        process.currentDirectoryURL = URL(filePath: "/")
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
            throw CoreError.engineInstallFailed(engine: "The engine", reason: error.localizedDescription)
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
            launched.send(signal: SIGTERM)
        }
    }
}
