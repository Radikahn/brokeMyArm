import CryptoKit
import Foundation

/// A newer version of the app.
public struct AppUpdate: Codable, Hashable, Sendable {
    /// Such as "0.5". It can be the same as the installed one's.
    public let version: String
    public let commit: String
    /// What it brings, in sentences for people. Empty if there is nothing they'd notice.
    public let news: [String]
    /// Nil in files that BrokeMyArm 0.4 wrote.
    var download: Download?

    struct Download: Codable, Hashable, Sendable {
        let address: URL
        let size: Int64
        let sha256: String
    }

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
    /// From 0 to 1.
    case downloading(Double)
    case checking
    /// The app quits, is replaced and opens again.
    case installing

    public var message: String {
        switch self {
        case .downloading: "Downloading the new version"
        case .checking: "Checking it"
        case .installing: "Restarting BrokeMyArm"
        }
    }

    /// Of all the work, from 0 to 1.
    public var fraction: Double {
        switch self {
        case .downloading(let part): 0.02 + 0.68 * part
        case .checking: 0.75
        case .installing: 0.85
        }
    }
}

/// Where a new version comes from. `Updater` does the rest: it checks what it gets and
/// puts it in the place of the old one.
public protocol UpdateSource: Sendable {
    /// The newest version, or nil if the app is as new.
    /// - Parameter folder: For what the source needs. It can be deleted at any time.
    func newest(for app: InstalledApp, in folder: URL) async throws -> AppUpdate?

    /// Gets that version and returns the app, somewhere in the folder.
    func get(_ update: AppUpdate, for app: InstalledApp, in folder: URL, progress: @Sendable (UpdateProgress) -> Void) async throws -> URL
}

/// Downloads new versions from the project's releases on GitHub. `app/publish.sh` puts them
/// there and says how they're laid out. Nothing about this Mac or its person is sent.
struct ReleaseUpdates: UpdateSource {
    /// Tests bring their own.
    var session = URLSession(configuration: configuration)

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.httpAdditionalHeaders = ["User-Agent": "BrokeMyArm"]
        return configuration
    }

    /// `update.json`, which describes the newest version.
    private struct Description: Decodable {
        let version, build, commit, tag, macos, sha256, whatsNew: String
        let size: Int64
    }
    /// A higher number means that this version can't read the description or install the app.
    private struct Format: Decodable {
        static let known = 1
        let format: Int
    }

    func newest(for app: InstalledApp, in folder: URL) async throws -> AppUpdate? {
        guard let source = app.source, let releases = URL(string: source), ["https", "file"].contains(releases.scheme) else {
            throw CoreError.updateUnavailable(reason: "this copy doesn't say where new versions are")
        }
        // Until 0.4, new versions were built here, and that left 400 MB.
        for name in ["source", "source.new", "build", "build.log"] { try? FileManager.default.removeItem(at: folder.appending(path: name)) }

        var data = Data()
        try await read(releases.appending(path: "latest/download/update.json"), limit: 1_000_000) { data += $0 }
        let decoder = JSONDecoder()
        if let format = try? decoder.decode(Format.self, from: data).format, format > Format.known {
            throw CoreError.updateUnavailable(reason: "it's too old for the newest version. Get that from \(source), and put it in the place of this one")
        }
        guard let new = try? decoder.decode(Description.self, from: data), InstalledApp.isCommit(new.commit), new.tag.contains(/^[A-Za-z0-9.-]+$/) else {
            throw CoreError.updateFailed(reason: "what is written about the newest version can't be read")
        }
        // Somebody may have built this app from something newer, or with a higher version.
        guard new.commit != app.commit, new.build.compare(app.build, options: .numeric) == .orderedDescending,
              new.version.compare(app.version, options: .numeric) != .orderedAscending else { return nil }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        guard "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)".compare(new.macos, options: .numeric) != .orderedAscending else {
            throw CoreError.updateUnavailable(reason: "BrokeMyArm \(new.version) needs macOS \(new.macos)")
        }
        let known = Set(app.news)
        var update = AppUpdate(version: new.version, commit: new.commit, news: InstalledApp.news(new.whatsNew).filter { !known.contains($0) })
        update.download = .init(address: releases.appending(path: "download/\(new.tag)/BrokeMyArm.zip"), size: new.size, sha256: new.sha256)
        return update
    }

    func get(_ update: AppUpdate, for app: InstalledApp, in folder: URL, progress: @Sendable (UpdateProgress) -> Void) async throws -> URL {
        guard let download = update.download else { throw CoreError.updateFailed(reason: "it isn't known where the new version is") }
        progress(.downloading(0))
        // For the download, the app in it and a copy of that.
        let needed = 10 * download.size, free = CopyEstimate(from: folder, size: 0, to: folder).available
        guard free >= needed else { throw CoreError.notEnoughSpace(needed: needed, available: free) }
        let work = folder.appending(path: "new", directoryHint: .isDirectory), file = work.appending(path: "BrokeMyArm.zip")
        try? FileManager.default.removeItem(at: work)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: file) }

        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        var hash = SHA256(), size: Int64 = 0
        try await read(download.address, limit: download.size) { part in
            try handle.write(contentsOf: part)
            hash.update(data: part)
            size += Int64(part.count)
            progress(.downloading(Double(size) / Double(download.size)))
        }
        try handle.close()
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == download.sha256 else {
            throw CoreError.updateFailed(reason: "what was downloaded isn't what it should be, so it was thrown away. Try again, and if that doesn't help, try another network")
        }

        let new = try await unpack(file, in: work)
        // With the certificate of this Mac, macOS takes it for the version from before, and
        // doesn't ask for permissions again. Without one it does, and that's no reason to fail.
        let script = new.appending(path: "Contents/Resources/sign.sh").path
        let environment = ProcessInfo.processInfo.environment.filter { ["HOME", "TMPDIR", "BMA_SIGNING"].contains($0.key) }
        let status = try await LineReader.run(URL(filePath: "/bin/bash"), [script, new.path], environment: environment, endsChildren: true) { _ in }
        try Task.checkCancellation()
        return status == .exited(0) ? new : try await unpack(file, in: work)
    }

    private func unpack(_ file: URL, in folder: URL) async throws -> URL {
        let new = folder.appending(path: "BrokeMyArm.app", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: new)
        var said: [String] = []
        let status = try await LineReader.run(URL(filePath: "/usr/bin/ditto"), ["-x", "-k", file.path, folder.path], environment: [:]) { said.append($0) }
        try Task.checkCancellation()
        guard status == .exited(0) else { throw CoreError.updateFailed(reason: "the new version can't be unpacked (\(PlainText.clean(said.last ?? "no reason given", limit: 300)))") }
        return new
    }

    /// Passes on what is at that address, piece by piece, and stops if it's longer than expected.
    private func read(_ address: URL, limit: Int64, piece: (Data) throws -> Void) async throws {
        do {
            let (bytes, response) = try await session.bytes(from: address)
            if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
                if status == 404 { throw URLError(.fileDoesNotExist) }
                throw CoreError.updateFailed(reason: "the server with the new versions has a problem (error \(status)). Try again later")
            }
            var part = Data(), size: Int64 = 0
            for try await byte in bytes {
                part.append(byte)
                size += 1
                guard size <= limit else { break }
                if part.count == 1 << 16 {
                    try piece(part)
                    part.removeAll(keepingCapacity: true)
                }
            }
            try piece(part)
        } catch let error where error is URLError || (error as NSError).domain == NSPOSIXErrorDomain {
            // The second kind comes when a program on this Mac doesn't let us reach the internet.
            try Task.checkCancellation()
            if (error as? URLError)?.code == .fileDoesNotExist { throw CoreError.updateUnavailable(reason: "no version has been published at \(address.absoluteString)") }
            throw CoreError.updateOffline
        }
    }
}
