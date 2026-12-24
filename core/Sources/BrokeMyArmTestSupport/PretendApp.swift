import BrokeMyArmCore
import Foundation

/// A repo with a small BrokeMyArm in it that takes no time to build, and an app that was
/// built from it.
public final class PretendRepo: Sendable {
    private let directory = TemporaryDirectory()
    public var url: URL { directory.path("repo") }

    public init() throws {
        try git("init", "-q", "-b", "main", url.path, in: directory.url)
        try write("app/build.sh", Self.buildScript)
        try write("docs/PLAN.md", "A plan")
        for folder in ["core", "recipes", "tools"] { try write("\(folder)/README.md", "") }
        try release("0.4", news: ["It can update itself."])
    }

    private func write(_ path: String, _ text: String) throws { try directory.file("repo/" + path, Data(text.utf8)) }

    /// A new version on `main`, with these lines in front of the ones it had.
    public func release(_ version: String, news: [String]) throws {
        try write("app/bundle/Info.plist", """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict>
            <key>CFBundleIdentifier</key><string>org.brokemyarm.BrokeMyArm</string>
            <key>CFBundleExecutable</key><string>BrokeMyArm</string>
            <key>CFBundlePackageType</key><string>APPL</string>
            <key>CFBundleShortVersionString</key><string>\(version)</string>
            </dict></plist>
            """)
        let old = (try? String(contentsOf: url.appending(path: "app/bundle/WhatsNew.md"), encoding: .utf8)) ?? ""
        try write("app/bundle/WhatsNew.md", "## \(version)\n\n" + news.map { "- \($0)\n" }.joined() + "\n" + old)
        try commit()
    }

    /// Changes one file on `main`.
    public func change(_ path: String, _ text: String) throws {
        try write(path, text)
        try commit()
    }

    private func commit() throws {
        try git("add", "-A")
        try git("-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "Change")
    }

    public var newest: String { get throws { try git("rev-parse", "main") } }

    /// Builds what is on `main` now and puts it in a folder, as someone does by hand the first time.
    public func install(in folder: URL) throws -> URL {
        _ = try Self.run("/bin/bash", ["app/build.sh", folder.path], in: url, environment: ["BMA_SOURCE": url.path])
        return folder.appending(path: "BrokeMyArm.app", directoryHint: .isDirectory)
    }

    @discardableResult
    public func git(_ arguments: String..., in folder: URL? = nil) throws -> String {
        try Self.run("/usr/bin/git", ["-c", "core.hooksPath=/dev/null"] + arguments, in: folder ?? url)
    }

    /// Forgets all but the newest commit, as `git clone --depth 1` does.
    public func forgetHistory() throws {
        try change("docs/PLAN.md", "The last plan")
        try Data((newest + "\n").utf8).write(to: url.appending(path: ".git/shallow"))
        try git("reflog", "expire", "--expire=now", "--all")
        try git("gc", "-q", "--prune=now")
    }

    private struct Failed: Error { let output: String }

    private static func run(_ tool: String, _ arguments: [String], in folder: URL, environment: [String: String] = [:]) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": folder.path].merging(environment) { $1 }
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failed(output: output) }
        return output
    }

    /// Does what the real one does, without a compiler.
    private static let buildScript = """
        #!/bin/bash
        set -euo pipefail
        cd "$(dirname "$0")/.."
        if [ -f app/mistake ]; then echo "[1/2] Compiling"; echo "error: SwiftCompile failed"; printf '%s/app/Main.swift:1:1: \\033[1;31merror: \\033[1;39m%s\\033[0;0m\\n' "$PWD" "$(cat app/mistake)"; exit 1; fi
        app=$1/BrokeMyArm.app
        rm -rf "${app:?}"
        mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
        cp app/bundle/Info.plist "$app/Contents/"
        cp app/bundle/WhatsNew.md "$app/Contents/Resources/"
        plutil -insert BMACommit -string "$(git rev-parse HEAD)" "$app/Contents/Info.plist"
        plutil -insert BMASource -string "$BMA_SOURCE" "$app/Contents/Info.plist"
        version=$(plutil -extract CFBundleShortVersionString raw app/bundle/Info.plist)
        [ ! -f app/lies ] || version=0.0
        printf '#!/bin/sh\\necho %s\\n' "$version" > "$app/Contents/MacOS/bma"
        printf '#!/bin/sh\\nexit 0\\n' > "$app/Contents/MacOS/BrokeMyArm"
        chmod 755 "$app/Contents/MacOS/"*
        echo "[1/2] Compiling"
        echo "[2 / 2] Linking"
        echo "Build complete! (0.10 sec)"
        codesign --force --sign - --identifier org.brokemyarm.bma "$app/Contents/MacOS/bma"
        codesign --force --sign - "$app"
        """
}
