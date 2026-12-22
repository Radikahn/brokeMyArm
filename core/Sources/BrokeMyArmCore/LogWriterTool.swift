import Foundation

/// Finds `bma-log`, which writes logs in a process of its own. See `LogWriter`.
enum LogWriterTool {
    /// Next to the program that this code is in: `bma`, the app, or a package's tests.
    static let url: URL? = {
        var info = Dl_info()
        guard dladdr(#dsohandle, &info) != 0, let name = info.dli_fname, let real = realpath(name, nil) else { return nil }
        defer { free(real) }
        var folder = URL(filePath: String(cString: real)).deletingLastPathComponent()
        // Tests are in X.xctest/Contents/MacOS.
        if let bundle = folder.pathComponents.lastIndex(where: { $0.hasSuffix(".xctest") }) {
            for _ in bundle..<folder.pathComponents.count { folder.deleteLastPathComponent() }
        }
        let tool = folder.appending(path: "bma-log")
        return FileManager.default.isExecutableFile(atPath: tool.path) ? tool : nil
    }()

    /// What `WINEDEBUG` has to include so that the log can say which program a line is from.
    static func addChannels(to wineDebug: String) -> String { "+pid,+loaddll," + wineDebug }
}
