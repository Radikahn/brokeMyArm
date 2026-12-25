import Foundation

/// The starting point: finds the standard directories and connects the parts.
public struct Workspace: Sendable {
    public let engines: EngineStore
    public let bottles: BottleStore
    public let runner: ProgramRunner
    public let engineInstaller: EngineInstaller
    public internal(set) var updater: Updater
    public var recipes: RecipeStore { runner.recipes }

    /// - Parameters:
    ///   - enginesDirectory: Has to be called `engines` for installing engines to work.
    ///   - engineTool: `tools/fetch-prebuilt-engine.sh`.
    ///   - app: The BrokeMyArm.app that updates replace.
    public init(enginesDirectory: URL, bottlesDirectory: URL, sandboxTool: URL?, recipesDirectory: URL? = nil, engineTool: URL? = nil,
                runtime: WineRuntime = WineRuntime(), app: URL? = nil, updates: (any UpdateSource)? = nil) {
        engines = EngineStore(directory: enginesDirectory)
        engineInstaller = EngineInstaller(engines: engines, tool: engineTool)
        bottles = BottleStore(directory: bottlesDirectory, engines: engines, runtime: runtime)
        updater = Updater(app: app, directory: enginesDirectory.deletingLastPathComponent().appending(path: "update", directoryHint: .isDirectory),
                          source: updates ?? ReleaseUpdates(), bottles: bottles)
        runner = ProgramRunner(store: bottles, sandboxTool: sandboxTool, recipes: RecipeStore(directory: recipesDirectory))
    }

    /// The standard directories, unless these variables say otherwise:
    /// `BMA_CACHE` (engines are in its `engines` folder), `BMA_BOTTLES`, `BMA_SANDBOX_TOOL`,
    /// `BMA_RECIPES`, `BMA_ENGINE_TOOL`, `BMA_APP` (what an update replaces).
    public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) -> Workspace {
        func directory(_ variable: String) -> URL? {
            environment[variable].flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) }
        }
        let cache = directory("BMA_CACHE") ?? .cachesDirectory.appending(path: "brokemyarm", directoryHint: .isDirectory)
        let bottles = directory("BMA_BOTTLES") ?? .applicationSupportDirectory.appending(path: "BrokeMyArm/Bottles", directoryHint: .isDirectory)
        return Workspace(
            enginesDirectory: cache.appending(path: "engines", directoryHint: .isDirectory),
            bottlesDirectory: bottles,
            sandboxTool: environment["BMA_SANDBOX_TOOL"].map { URL(filePath: $0) } ?? find("sandboxed-wine", inRepo: "tools/sandbox/sandboxed-wine"),
            recipesDirectory: directory("BMA_RECIPES") ?? find("recipes", inRepo: "recipes"),
            engineTool: environment["BMA_ENGINE_TOOL"].map { URL(filePath: $0) } ?? find("fetch-prebuilt-engine.sh", inRepo: "tools/fetch-prebuilt-engine.sh"),
            app: Updater.app(environment: environment))
    }

    /// Looks in the app's resources, then in the repo that contains this program.
    private static func find(_ resource: String, inRepo path: String) -> URL? {
        if let bundled = Bundle.main.url(forResource: resource, withExtension: nil) { return bundled }
        var folder = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        while let current = folder, current.pathComponents.count > 1 {
            // Only our own repo has both, so a folder that happens to be called "recipes" doesn't count.
            let tool = current.appending(path: "tools/sandbox/sandboxed-wine")
            if FileManager.default.isExecutableFile(atPath: tool.path) { return current.appending(path: path) }
            folder = current.deletingLastPathComponent()
        }
        return nil
    }
}
