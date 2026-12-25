import BrokeMyArmCore
import Foundation

/// A folder with published versions, as on GitHub, and an app that was installed from it.
/// The apps in it are tiny and take no time to make, but `app/publish.sh` packs them.
public final class PretendReleases: Sendable {
    /// What a version is like. The usual one works.
    public struct Version: Sendable {
        /// Goes in front of the lines that the version before had.
        public var news: [String]
        /// When it was made. Without it, a minute after the version before.
        public var build: String?
        public var macos = "15.0"
        /// What the app's `bma` says about itself, if that's a lie.
        public var says: String?
        /// The script that signs the app on the Mac where it's installed.
        public var signing = "codesign --force --sign - \"$1\""
        public init(news: [String] = []) { self.news = news }
    }

    private let directory = TemporaryDirectory()
    public var url: URL { directory.path("releases") }
    public var latest: URL { url.appending(path: "latest/download") }

    public init() throws { try publish("0.4", news: ["It can update itself."]) }

    /// Publishes a newer version.
    public func publish(_ number: String, news: [String] = [], _ change: (inout Version) -> Void = { _ in }) throws {
        var version = Version(news: news)
        change(&version)
        let count = ((try? FileManager.default.contentsOfDirectory(atPath: url.appending(path: "download").path)) ?? []).count
        let app = try make(number, version, build: version.build ?? "20261224." + String(100_000 + 100 * count))
        try Self.run("/bin/bash", [Self.repo.appending(path: "app/publish.sh").path, "pack", url.path, app.path])
    }

    /// Changes something in the description of the newest version.
    public func describe(_ key: String, _ type: String, _ value: String) throws {
        try Self.run("/usr/bin/plutil", ["-replace", key, type, value, latest.appending(path: "update.json").path])
    }

    /// Installs the newest version, as someone does by hand the first time.
    public func install(in folder: URL) throws -> URL {
        let app = folder.appending(path: "BrokeMyArm.app", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: app)
        try Self.run("/usr/bin/ditto", ["-x", "-k", latest.appending(path: "BrokeMyArm.zip").path, folder.path])
        return app
    }

    private func make(_ number: String, _ version: Version, build: String) throws -> URL {
        let app = directory.path("app/BrokeMyArm.app"), contents = "app/BrokeMyArm.app/Contents/"
        let notes = app.appending(path: "Contents/Resources/WhatsNew.md")
        let old = (try? String(contentsOf: notes, encoding: .utf8)) ?? ""
        try? FileManager.default.removeItem(at: app)
        let info: [String: Any] = [
            "CFBundleIdentifier": "org.brokemyarm.BrokeMyArm", "CFBundleExecutable": "BrokeMyArm", "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": number, "CFBundleVersion": build, "LSMinimumSystemVersion": version.macos,
            "BMACommit": UUID().uuidString.lowercased().filter(\.isHexDigit) + "01234567", "BMASource": url.absoluteString,
        ]
        try directory.file(contents + "Info.plist", PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0))
        try directory.file(contents + "Resources/WhatsNew.md", Data(("## \(number)\n\n" + version.news.map { "- \($0)\n" }.joined() + "\n" + old).utf8))
        try directory.file(contents + "Resources/sign.sh", Data(version.signing.utf8))
        for (name, script) in ["bma": "echo \(version.says ?? number)", "BrokeMyArm": "exit 0"] {
            let program = try directory.file(contents + "MacOS/" + name, Data("#!/bin/sh\n\(script)\n".utf8), executable: true)
            if name == "bma" { try Self.run("/usr/bin/codesign", ["--sign", "-", program.path]) }
        }
        try Self.run("/usr/bin/codesign", ["--sign", "-", app.path])
        return app
    }

    private static let repo = URL(filePath: #filePath).appending(path: "../../../..").standardizedFileURL
    private struct Failed: Error { let output: String }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failed(output: output) }
    }
}
