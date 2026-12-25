import Foundation

/// A newer version of the app.
public struct AppUpdate: Codable, Hashable, Sendable {
    /// Such as "0.5". It can be the same as the installed one's.
    public let version: String
    public let commit: String
    /// What it brings, in sentences for people. Empty if there is nothing they'd notice.
    public let news: [String]

    public init(version: String, commit: String, news: [String]) {
        self.version = version
        self.commit = commit
        self.news = news
    }

    /// What the person has to know before they say yes.
    public static let whatHappens = "BrokeMyArm quits and opens again. Your games and saves stay as they are."

    /// Such as "BrokeMyArm 0.5 is available. You have 0.4."
    public func title(installed: String?) -> String {
        installed == nil || installed == version ? "A newer BrokeMyArm \(version) is available." : "BrokeMyArm \(version) is available. You have \(installed!)."
    }

    /// What to show as a list. Never empty, and never too long to read.
    public var whatItBrings: [String] {
        let limit = 8
        if news.isEmpty { return ["Small fixes and improvements."] }
        return news.count <= limit ? news : news.prefix(limit - 1) + ["And \(news.count - limit + 1) more."]
    }
}

public enum UpdateProgress: Hashable, Sendable {
    case getting
    /// From 0 to 1.
    case building(Double)
    case checking
    /// The app quits, is replaced and opens again.
    case installing

    public var message: String {
        switch self {
        case .getting: "Getting the new version"
        case .building: "Building the new version"
        case .checking: "Checking it"
        case .installing: "Restarting BrokeMyArm"
        }
    }

    /// Of all the work, from 0 to 1.
    public var fraction: Double {
        switch self {
        case .getting: 0.02
        case .building(let part): 0.05 + 0.85 * part
        case .checking: 0.92
        case .installing: 0.96
        }
    }
}

/// Where a new version comes from. `Updater` does the rest: it checks what it gets and
/// puts it in the place of the old one. There is one today, which builds it on this Mac.
/// One that downloads a finished app can take its place.
public protocol UpdateSource: Sendable {
    /// The newest version, or nil if the app has everything that's in it.
    /// - Parameter folder: Keeps what the source needs from one time to the next. It can
    ///   be deleted at any time.
    func newest(for app: InstalledApp, in folder: URL) async throws -> AppUpdate?

    /// Gets that version and returns the app, somewhere in the folder.
    func get(_ update: AppUpdate, for app: InstalledApp, in folder: URL, progress: @Sendable (UpdateProgress) -> Void) async throws -> URL
}

/// Builds the newest version from the repo, with the Xcode on this Mac. It has a small
/// clone of its own, so it never touches a checkout that somebody works in.
struct RepoUpdates: UpdateSource {
    /// What the app is made of. A change elsewhere, such as in a document or a test, is
    /// no update.
    static let ingredients = ["app/Package.swift", "app/Package.resolved", "app/Sources/BrokeMyArm", "app/Sources/BrokeMyArmUI", "app/bundle", "app/build.sh",
                              "core/Package.swift", "core/Package.resolved", "core/Sources", ":!core/Sources/BrokeMyArmTestSupport",
                              "recipes", ":!recipes/*.md", "tools/sandbox/sandboxed-wine", "tools/sandbox/sandboxed-helper", "tools/fetch-prebuilt-engine.sh"]
    /// What to have on the disk. The rest of the repo is a hundred times bigger.
    private static let folders = ["app", "core", "recipes", "tools"]
    private static let main = "refs/remotes/origin/main"
    /// A clone with everything that a build leaves in it takes 400 MB.
    private static let neededSpace: Int64 = 1_000_000_000

    func newest(for app: InstalledApp, in folder: URL) async throws -> AppUpdate? {
        guard let source = app.source else { throw CoreError.updateUnavailable(reason: "this copy doesn't say where it came from. Make one with app/build.sh") }
        guard await hasDeveloperTools() else { throw CoreError.updateUnavailable(reason: "a new version is built on this Mac, and Xcode isn't installed or was never opened") }
        let clone = try await refreshed(source, in: folder)
        let newest = try await git(["rev-parse", Self.main], in: clone).trimmingCharacters(in: .whitespacesAndNewlines)
        guard InstalledApp.isCommit(newest) else { throw CoreError.updateFailed(reason: "the newest version can't be read") }
        if let commit = app.commit {
            if commit == newest { return nil }
            // A commit that was never on GitHub isn't in the clone. Then main counts as newer.
            if try await succeeds(["cat-file", "-e", "\(commit)^{commit}"], in: clone) {
                if try await succeeds(["merge-base", "--is-ancestor", newest, commit], in: clone) { return nil }
                if try await git(["diff", "--no-renames", "--name-only", commit, newest, "--"] + Self.ingredients, in: clone).isEmpty { return nil }
            }
        }
        let info = InstalledApp.information(Data(try await git(["show", "\(newest):app/bundle/Info.plist"], in: clone).utf8))
        guard let version = info?["CFBundleShortVersionString"] as? String else { throw CoreError.updateFailed(reason: "the newest version doesn't say which one it is") }
        // Somebody built this app from a branch that isn't on main yet.
        if version.compare(app.version, options: .numeric) == .orderedAscending { return nil }
        let known = Set(app.news)
        let news = (try? await git(["show", "\(newest):app/bundle/WhatsNew.md"], in: clone)).map(InstalledApp.news) ?? []
        return AppUpdate(version: version, commit: newest, news: news.filter { !known.contains($0) })
    }

    func get(_ update: AppUpdate, for app: InstalledApp, in folder: URL, progress: @Sendable (UpdateProgress) -> Void) async throws -> URL {
        progress(.getting)
        let clone = folder.appending(path: "source"), output = folder.appending(path: "build")
        let free = CopyEstimate(from: folder, size: 0, to: folder).available
        guard free >= Self.neededSpace else { throw CoreError.notEnoughSpace(needed: Self.neededSpace, available: free) }
        _ = try await git(["checkout", "--quiet", "--force", "--detach", update.commit], in: clone)
        _ = try await git(["clean", "-fdq"], in: clone)

        progress(.building(0))
        let caches = ["app/.build", "core/.build"].map { clone.appending(path: $0) }
        let hadCaches = caches.contains { FileManager.default.fileExists(atPath: $0.path) }
        var problem = try await build(clone, output, source: app.source, progress: progress)
        if let found = problem, found != .offline, hadCaches {
            // What an earlier build left behind can be in the way, such as after an update of Xcode.
            for cache in caches { try? FileManager.default.removeItem(at: cache) }
            problem = try await build(clone, output, source: app.source, progress: progress)
        }
        switch problem {
        case .offline: throw CoreError.updateOffline
        case .code(let line): throw CoreError.updateFailed(reason: "the newest version can't be built. That's a mistake in it and not on this Mac, so try again when there's a newer one (\(line))")
        case .mac(let line): throw CoreError.updateFailed(reason: "the newest version couldn't be built on this Mac (\(line))")
        case nil: return output.appending(path: "BrokeMyArm.app", directoryHint: .isDirectory)
        }
    }

    // MARK: Building

    private enum BuildProblem: Equatable {
        case offline
        /// The compiler names a line of a file.
        case code(String)
        /// Anything else, such as a full disk.
        case mac(String)
    }

    private func build(_ clone: URL, _ output: URL, source: String?, progress: @Sendable (UpdateProgress) -> Void) async throws -> BuildProblem? {
        let log = output.deletingLastPathComponent().appending(path: "build.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let file = try? FileHandle(forWritingTo: log)
        defer { try? file?.close() }
        var lines: [String] = [], share = BuildShare()
        var environment = Self.environment
        environment["BMA_SOURCE"] = source
        let status = try await LineReader.run(URL(filePath: "/bin/bash"), ["app/build.sh", output.path], environment: environment, directory: clone,
                                              priority: .utility, endsChildren: true) { line in
            // Swift colors its messages and puts links in them, also when nobody asked.
            let line = line.replacing(/\u{1B}\[[0-9;]*m|\u{1B}\][^\u{1B}]*\u{1B}\\/, with: "")
            try? file?.write(contentsOf: Data((line + "\n").utf8))
            lines.append(line)
            if let part = share.read(line) { progress(.building(part)) }
        }
        try Task.checkCancellation()
        guard status != .exited(0) else { return nil }
        if lines.contains(where: Self.isAboutTheInternet) { return .offline }
        func shown(_ line: String) -> String { PlainText.clean(line.replacingOccurrences(of: clone.path + "/", with: ""), limit: 300) }
        // The mistake itself, rather than what failed because of it.
        if let mistake = lines.first(where: { $0.contains(/\.swift:\d+:\d+: error:/) }) { return .code(shown(mistake)) }
        return .mac(shown(lines.first { $0.contains("error:") } ?? lines.last { !$0.isEmpty } ?? "it stopped without saying why"))
    }

    /// How far a build is, from lines such as `[12/240] Compiling …`. There are two builds,
    /// first the app and then `bma`.
    private struct BuildShare {
        private var finished = 0, last = 0.0

        mutating func read(_ line: String) -> Double? {
            if line.hasPrefix("Build complete!") { finished += 1 }
            var part = 0.0
            if let match = line.prefixMatch(of: /\[(\d+) ?\/ ?(\d+)\]/), let done = Double(match.1), let all = Double(match.2), all > 0 { part = min(done / all, 1) }
            let now = switch finished {
            case 0: 0.65 * part
            case 1: 0.65 + 0.25 * part
            default: 0.95
            }
            guard now >= last + 0.01 else { return nil }
            last = now
            return now
        }
    }

    // MARK: Git

    private static var environment: [String: String] {
        ProcessInfo.processInfo.environment.filter { LineReader.passedOn.contains($0.key) || ["USER", "SSH_AUTH_SOCK", "DEVELOPER_DIR", "BMA_SIGNING"].contains($0.key) }.merging([
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "en_US.UTF-8",
            // Nobody could answer a question. So it fails instead.
            "GIT_TERMINAL_PROMPT": "0", "GIT_ASKPASS": "/usr/bin/false", "SSH_ASKPASS_REQUIRE": "never",
            "GIT_SSH_COMMAND": "ssh -o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=10 -o ServerAliveCountMax=3",
        ]) { $1 }
    }

    /// Without them, `/usr/bin/git` opens a window that offers to install them.
    private func hasDeveloperTools() async -> Bool {
        (try? await LineReader.run(URL(filePath: "/usr/bin/xcode-select"), ["-p"], environment: Self.environment) { _ in }) == .exited(0)
    }

    /// The clone with the newest `main`.
    private func refreshed(_ source: String, in folder: URL) async throws -> URL {
        let clone = folder.appending(path: "source", directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: clone.path) {
            if let address = try? await git(["config", "remote.origin.url"], in: clone), address.trimmingCharacters(in: .newlines) == source {
                do {
                    _ = try await git(["fetch", "--quiet", "--no-tags", "origin", "+refs/heads/main:\(Self.main)"], in: clone)
                    return clone
                } catch let error as CoreError {
                    // Anything else can be a clone that is damaged, and a new one costs little.
                    if error == .updateOffline { throw error }
                }
            }
            try Task.checkCancellation()
            try? FileManager.default.removeItem(at: clone)
        }
        let new = folder.appending(path: "source.new", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: new)
        defer { try? FileManager.default.removeItem(at: new) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try await git(["clone", "--quiet", "--filter=blob:none", "--no-checkout", "--no-tags", "--single-branch", "--branch", "main", "--", source, new.path], in: folder)
        _ = try await git(["sparse-checkout", "set"] + Self.folders, in: new)
        try FileManager.default.moveItem(at: new, to: clone)
        return clone
    }

    private func succeeds(_ arguments: [String], in folder: URL) async throws -> Bool { try await run(arguments, in: folder).status == .exited(0) }

    private func git(_ arguments: [String], in folder: URL) async throws -> String {
        let (status, lines) = try await run(arguments, in: folder)
        if status == .exited(0) { return lines.joined(separator: "\n") }
        if lines.contains(where: Self.isAboutTheInternet) { throw CoreError.updateOffline }
        let refusals = ["Permission denied", "Repository not found", "could not read Username", "Host key verification failed", "Authentication failed"]
        if lines.contains(where: { line in refusals.contains { line.contains($0) } }) {
            throw CoreError.updateUnavailable(reason: "Git on this Mac isn't allowed to read the place where the new versions are")
        }
        let reason = lines.first { $0.hasPrefix("fatal:") || $0.hasPrefix("error:") } ?? lines.last ?? "Git stopped without saying why"
        throw CoreError.updateFailed(reason: "the newest version can't be fetched (\(PlainText.clean(reason, limit: 300)))")
    }

    private func run(_ arguments: [String], in folder: URL) async throws -> (status: ExitStatus, lines: [String]) {
        // Without tidying up in the background, which would outlive this. And a slow
        // connection counts as none.
        let options = ["-c", "gc.auto=0", "-c", "maintenance.auto=false", "-c", "advice.detachedHead=false", "-c", "http.lowSpeedLimit=100", "-c", "http.lowSpeedTime=30"]
        var environment = Self.environment, lines: [String] = []
        // The clone has no contents of files, and Git fetches what it misses. Only these two
        // need that. Elsewhere, what is missing counts as unknown.
        if !["show", "checkout"].contains(arguments.first) { environment["GIT_NO_LAZY_FETCH"] = "1" }
        // A fetch can miss something too, and then it starts another one, without an end:
        // that once used up all the processes that this Mac allows. So Git gets a limit.
        let limit = Int(proc_listallpids(nil, 0)) + 200
        let status = try await LineReader.run(URL(filePath: "/bin/bash"), ["-c", "ulimit -u \(limit) 2>/dev/null; exec /usr/bin/git \"$@\"", "git"] + options + arguments,
                                              environment: environment, directory: folder, endsChildren: true) { lines.append($0) }
        try Task.checkCancellation()
        return (status, lines)
    }

    private static func isAboutTheInternet(_ line: String) -> Bool {
        ["Could not resolve host", "Network is unreachable", "No route to host", "Operation timed out", "Connection timed out", "Connection refused", "Network is down",
         "Couldn't connect to server", "Failed to connect to", "Internet connection appears to be offline", "Connection reset by", "Connection closed by", "Operation too slow"]
            .contains { line.localizedCaseInsensitiveContains($0) }
    }
}
