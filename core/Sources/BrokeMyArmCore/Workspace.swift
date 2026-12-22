import Foundation

/// The starting point: finds the standard directories and connects the parts.
public struct Workspace: Sendable {
    public let engines: EngineStore
    public let bottles: BottleStore
    public let runner: ProgramRunner

    public init(enginesDirectory: URL, bottlesDirectory: URL, sandboxTool: URL?, runtime: WineRuntime = WineRuntime()) {
        engines = EngineStore(directory: enginesDirectory)
        bottles = BottleStore(directory: bottlesDirectory, engines: engines, runtime: runtime)
        runner = ProgramRunner(store: bottles, sandboxTool: sandboxTool)
    }

    /// The standard directories, unless these variables say otherwise:
    /// `BMA_CACHE` (engines are in its `engines` folder), `BMA_BOTTLES`, `BMA_SANDBOX_TOOL`.
    public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) -> Workspace {
        func directory(_ variable: String) -> URL? {
            environment[variable].flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) }
        }
        let cache = directory("BMA_CACHE") ?? .cachesDirectory.appending(path: "brokemyarm", directoryHint: .isDirectory)
        let bottles = directory("BMA_BOTTLES") ?? .applicationSupportDirectory.appending(path: "BrokeMyArm/Bottles", directoryHint: .isDirectory)
        return Workspace(
            enginesDirectory: cache.appending(path: "engines", directoryHint: .isDirectory),
            bottlesDirectory: bottles,
            sandboxTool: environment["BMA_SANDBOX_TOOL"].map { URL(filePath: $0) } ?? findSandboxTool())
    }

    /// Looks in the app's resources, then in the repo that contains this program.
    private static func findSandboxTool() -> URL? {
        if let bundled = Bundle.main.url(forResource: "sandboxed-wine", withExtension: nil) { return bundled }
        var folder = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        while let current = folder, current.pathComponents.count > 1 {
            let tool = current.appending(path: "tools/sandbox/sandboxed-wine")
            if FileManager.default.isExecutableFile(atPath: tool.path) { return tool }
            folder = current.deletingLastPathComponent()
        }
        return nil
    }
}
