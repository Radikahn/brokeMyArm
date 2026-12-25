import Foundation
import Security

/// A copy of BrokeMyArm.app on the disk, as it is now.
public struct InstalledApp: Hashable, Sendable {
    public static let bundleID = "org.brokemyarm.BrokeMyArm"

    public let url: URL
    public let version: String
    /// When what it was built from was committed, such as "20261225.223148". So of two
    /// builds, the one with the higher number is newer. Until 0.4 it was only "4".
    let build: String
    /// What it was built from. Nil if somebody built it with changes that aren't in the
    /// repo, or before the app noted this.
    public let commit: String?
    /// Where new versions are, such as "https://github.com/…/releases". `app/build.sh`
    /// notes it. Until 0.4 it was the address of the repo.
    public let source: String?

    /// Nil if this isn't BrokeMyArm. Reads the files each time: `Bundle` would still say
    /// what was there when this program started.
    public init?(url: URL) {
        guard let info = Self.information(Self.contents(url).appending(path: "Info.plist")),
              info["CFBundleIdentifier"] as? String == Self.bundleID, let version = info["CFBundleShortVersionString"] as? String else { return nil }
        self.url = url
        self.version = version
        build = info["CFBundleVersion"] as? String ?? "0"
        commit = (info["BMACommit"] as? String).flatMap { Self.isCommit($0) ? $0 : nil }
        source = (info["BMASource"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    static func isCommit(_ text: String) -> Bool { text.count == 40 && text.allSatisfy { $0.isASCII && $0.isHexDigit } }
    static func contents(_ app: URL) -> URL { app.appending(path: "Contents", directoryHint: .isDirectory) }
    static func information(_ file: URL) -> [String: Any]? { (try? Data(contentsOf: file)).flatMap(information) }
    static func information(_ data: Data) -> [String: Any]? { (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] }

    var program: URL { Self.contents(url).appending(path: "MacOS/BrokeMyArm") }
    var tool: URL { Self.contents(url).appending(path: "MacOS/bma") }
    /// What this version says about itself and the ones before it.
    var news: [String] {
        (try? String(contentsOf: Self.contents(url).appending(path: "Resources/WhatsNew.md"), encoding: .utf8)).map(Self.news) ?? []
    }

    /// The lines that start with a dash in a `WhatsNew.md`.
    static func news(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("- ") }.map { $0.dropFirst(2).trimmingCharacters(in: .whitespaces) }
    }

    /// The app that the running program belongs to.
    static func containing(_ program: URL?) -> URL? {
        var folder = program?.resolvingSymlinksInPath()
        while let current = folder, current.pathComponents.count > 1 {
            if current.pathExtension == "app" { return current }
            folder = current.deletingLastPathComponent()
        }
        return nil
    }

    // MARK: The signature

    /// `SecStaticCodeCheckValidity` blocks its thread until other threads have done some
    /// work for it. So it must never run on one of Swift's: with as many checks at once as
    /// there are processor cores, none would be left to do that work, and all would wait
    /// for ever.
    private static let signatures = DispatchQueue(label: "org.brokemyarm.signatures", qos: .userInitiated)

    private static func onItsOwnThread<Result: Sendable>(_ work: @escaping @Sendable () -> Result) async -> Result {
        await withCheckedContinuation { continuation in
            signatures.async { continuation.resume(returning: work()) }
        }
    }

    /// What's wrong with the files, compared with when they were signed. Nil if nothing is.
    func damage() async -> String? {
        let url = url
        return await Self.onItsOwnThread {
            guard let code = Self.signedCode(url) else { return "it isn't signed" }
            let everything = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
            let status = SecStaticCodeCheckValidity(code, everything, nil)
            return status == errSecSuccess ? nil : (SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")
        }
    }

    /// Whether macOS takes the other app for this one, and so keeps the permissions that
    /// the person gave this one.
    func isSameToMacOS(as other: InstalledApp) async -> Bool {
        let mine = url, theirs = other.url
        return await Self.onItsOwnThread {
            var requirement: SecRequirement?
            guard let code = Self.signedCode(mine), let others = Self.signedCode(theirs),
                  SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess else { return false }
            return SecStaticCodeCheckValidity(others, [], requirement) == errSecSuccess
        }
    }

    private static func signedCode(_ url: URL) -> SecStaticCode? {
        var code: SecStaticCode?
        return SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess ? code : nil
    }
}

/// The version of the program that is running. After an update, that's older than what is
/// on the disk until the program starts again.
public enum AppVersion {
    private static let started = InstalledApp.containing(Bundle.main.executableURL).flatMap(InstalledApp.init)
    /// Such as "0.4". A program that isn't in an app has no version.
    public static let running = started?.version ?? "development"
    static let commit = started?.commit

    /// Call it when a program starts. Reading it later could find a newer app already.
    public static func note() { _ = running }
}
