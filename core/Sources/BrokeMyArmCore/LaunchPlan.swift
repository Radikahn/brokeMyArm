import Foundation

/// What someone asked to run.
public struct LaunchRequest: Sendable, Hashable {
    /// A path on the Mac, or a Windows path on the bottle's C drive or in its folders.
    public var program: String
    public var arguments: [String]
    /// Nil for the program's own folder, which is what most games expect.
    public var workingDirectory: URL?
    /// Nil for the bottle's setting.
    public var method: MethodChoice?
    /// Accept a method that probably won't work. See `MethodAssessment.canBeForced`.
    public var forceMethod: Bool
    /// Run with no network and no access to personal files. False means the bottle's
    /// setting decides: it can't turn the sandbox off. Such a run makes the bottle
    /// stay that way.
    public var isSandboxed: Bool
    /// Run in a Windows desktop of this size, which is one Mac window. Nil lets the
    /// program make its own windows.
    public var desktop: DesktopSize?
    /// Start that window in full screen.
    public var isFullScreen: Bool
    /// Show Metal's overlay with the frame rate, if the method draws in a way that it can count.
    public var showsFrameRate: Bool
    /// Have Metal's overlay write how long each frame takes into the log, for
    /// `SpeedRecorder`. The overlay stays invisible unless `showsFrameRate` shows it.
    public var recordsSpeed: Bool
    /// Frames a second at most, if DXMT draws the program. Nil for no limit of ours.
    public var frameRateLimit: Int?
    /// What to call that window. Nil for the program's name.
    public var title: String?
    /// Nil for the bottle's setting.
    public var logDetail: LogDetail?

    public init(program: String, arguments: [String] = [], workingDirectory: URL? = nil, method: MethodChoice? = nil,
                forceMethod: Bool = false, isSandboxed: Bool = false, desktop: DesktopSize? = nil, isFullScreen: Bool = false,
                showsFrameRate: Bool = false, title: String? = nil, logDetail: LogDetail? = nil, recordsSpeed: Bool = false) {
        self.program = program
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.method = method
        self.forceMethod = forceMethod
        self.isSandboxed = isSandboxed
        self.desktop = desktop
        self.isFullScreen = isFullScreen
        self.showsFrameRate = showsFrameRate
        self.title = title
        self.logDetail = logDetail
        self.recordsSpeed = recordsSpeed
    }

    /// A game with its own settings. A method that someone picked is used even if it
    /// doesn't seem to fit: they chose it with the reasons in front of them.
    public init(_ game: Game) {
        self.init(program: game.program, arguments: game.arguments, method: game.graphicsMethod, forceMethod: true, desktop: game.desktop,
                  isFullScreen: game.startsInFullScreen, showsFrameRate: game.showsFrameRate, title: game.name)
        frameRateLimit = game.frameRateLimit
    }
}

/// Exactly what will be started. Making a plan starts nothing.
public struct LaunchPlan: Sendable, Hashable {
    public let program: WindowsProgram
    public let engine: Engine
    public let method: GraphicsMethod
    public let methodReason: String
    public let sandbox: SandboxLevel
    public var isSandboxed: Bool { sandbox.isSandboxed }
    public let desktop: DesktopSize?
    public let logDetail: LogDetail
    public let process: ProcessSpec
    /// Outside the bottle, what the sandbox lets the program open. Nil without the sandbox.
    let sandboxFolders: [String]?
    /// Of those, what this program can't do without: where it is and where it works.
    let neededFolders: [String]
    /// Things worth telling the person, such as settings the sandbox ignores.
    public let notes: [String]

    /// - Parameter helperProblem: Why the bottle's helper can't run, if it has one.
    init(request: LaunchRequest, bottle: Bottle, engine: Engine, sandboxTool: URL?, personalHome: URL, folderRules: FolderRules, helperProblem: String?) throws {
        let paths = bottle.paths
        let file = try Self.locate(request.program, paths: paths, folders: bottle.settings.folders)
        let program = try WindowsProgram(url: file)
        guard engine.bitness.contains(program.bitness) else {
            throw CoreError.engineCannotRun(engine: engine.id, program: program.name, bitness: program.bitness)
        }
        (method, methodReason) = try Self.chooseMethod(request: request, bottle: bottle, program: program, engine: engine)

        logDetail = request.logDetail ?? bottle.settings.logDetail
        var overrides = WineSupport.overrides(engine: engine).merging(method.dllOverrides) { $1 }
        for (name, value) in bottle.settings.dllOverrides { overrides[name.lowercased()] = value }
        var environment = WineSupport.environment(paths: paths)
            .merging(method.environment) { $1 }
            .merging(request.showsFrameRate && method.canShowFrameRate ? [GraphicsMethod.frameRateVariable: "1"] : [:]) { $1 }
            .merging(bottle.settings.environment) { $1 }
            .merging(method.id == .dxmt ? request.frameRateLimit.map { FrameRateLimit.environment($0, bottle: bottle.settings.environment) } ?? [:] : [:]) { $1 }
            // After the bottle's own, which mustn't stop a recording that was asked for.
            .merging(request.recordsSpeed ? FrameLog.recording(showsOverlay: request.showsFrameRate && method.canShowFrameRate) : [:]) { $1 }
            .merging(["WINEDLLOVERRIDES": WineSupport.overrideString(overrides), "WINEDEBUG": logDetail.wineDebug(custom: bottle.settings.wineDebug)]) { $1 }
        WineSupport.setFastSync(bottle.settings.usesFastSync, engine: engine, in: &environment)

        let folder = file.deletingLastPathComponent()
        let working = try request.workingDirectory.map { try Self.realPath($0.path) } ?? folder
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: working.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CoreError.fileProblem(action: "work in", path: working.path, reason: "it isn't a folder")
        }

        // The part of the command line that the engine gets.
        // Programs in a folder have to see themselves on its drive, not on Z:.
        let drives = bottle.settings.folders.map { (folder: $0, state: $0.state) }
        let isOnDrive = drives.contains { $0.folder.contains(file) }
        var command = [isOnDrive ? bottle.windowsPath(file) : file.path]
        if let desktop = request.desktop {
            guard desktop.isValid else { throw CoreError.invalidSetting(reason: "a window of \(desktop) isn't possible") }
            // Wine's explorer makes the desktop and starts the program in it. It only
            // understands Windows paths. The name is the window's title.
            let name = [request.title ?? "", String(program.name.prefix { $0 != "." })].lazy.map(Self.desktopName).first { !$0.isEmpty } ?? "Game"
            command = ["explorer", "/desktop=\(name),\(desktop)", bottle.windowsPath(file)]
            // Our Mac driver reads these. The name keeps the remembered window
            // sizes of a bottle's games apart.
            environment["WINE_PRESENTED_NAME"] = name
            if request.isFullScreen { environment["WINE_PRESENTED_FULLSCREEN"] = "y" }
        }
        command += request.arguments

        var notes = drives.compactMap { folder, state in state.problem.map { "Drive \(folder.letter): (\(folder.path)): \($0)." } }
        if engine.hasFastSync && bottle.settings.environment["WINEMSYNC"] != nil {
            notes.append("WINEMSYNC among the bottle's variables has no effect. Use the Fast sync setting.")
        }
        if request.desktop != nil && request.isFullScreen && !engine.showsDesktopsAtAnySize { notes.append(Engine.windowCaution) }
        let sandbox = request.isSandboxed ? .on : bottle.settings.sandboxLevel, ports = bottle.settings.ports
        var process: ProcessSpec
        if sandbox.isSandboxed {
            guard let sandboxTool, FileManager.default.isExecutableFile(atPath: sandboxTool.path) else { throw CoreError.sandboxToolMissing }
            notes.append(sandbox == bottle.settings.sandboxLevel
                ? "This bottle always uses the sandbox\(sandbox == .withInternet ? ", with internet" : "")."
                : "From now on, this bottle always uses the sandbox, without internet, because the program could change its Windows files.")
            if sandbox == .withInternet && !engine.checksCertificatesInSandbox { notes.append(Engine.certificateCaution) }
            var arguments = ["--engine", engine.directory.path, "--run-dir", paths.data.path] + sandbox.toolArguments + (ports?.toolArguments ?? [])
            for (drive, state) in drives where state.isUsable {
                // The settings can be edited by hand, so check again.
                try folderRules.check(drive.path)
                arguments += [state == .readOnly ? "--read" : "--write", drive.path]
            }
            let writable = drives.filter { $0.state == .ready }.map(\.folder.path)
            if !writable.isEmpty { notes.append("In the sandbox, the program can also change everything in \(writable.joined(separator: " and ")).") }
            var readable: [URL] = []
            for directory in [folder, working] where !Self.contains(paths.data, directory) && !readable.contains(directory) && !drives.contains(where: { $0.folder.contains(directory) }) {
                try Self.checkSandboxFolder(directory, personalHome: personalHome)
                arguments += ["--read", directory.path]
                readable.append(directory)
            }
            sandboxFolders = drives.filter(\.state.isUsable).map(\.folder.path) + readable.map(\.path)
            neededFolders = [folder, working].filter { !Self.contains(paths.data, $0) }.map(\.path)
            process = ProcessSpec(executable: sandboxTool, arguments: arguments + ["--"] + command,
                                  environment: environment, workingDirectory: working, log: nil)
            if !readable.isEmpty {
                notes.append("In the sandbox, the program can read but not change \(readable.map(\.path).joined(separator: " and ")).")
            }
            let dropped = Self.variablesTheSandboxDrops(bottle.settings.environment.keys)
            if !dropped.isEmpty { notes.append("The sandbox doesn't pass on these variables from the bottle's settings: \(dropped.joined(separator: ", ")).") }
        } else {
            (sandboxFolders, neededFolders) = (nil, [])
            process = ProcessSpec(executable: engine.wine, arguments: command,
                                  environment: environment, workingDirectory: working, log: nil)
        }
        if let ports, let helper = ports.helper {
            // A game is worth starting without it.
            if let tool = sandboxTool?.deletingLastPathComponent().appending(path: "sandboxed-helper"), helperProblem == nil {
                process.helper = .init(name: helper.name, command: [tool.path] + ports.toolArguments + ["--", helper.program] + helper.arguments)
            } else {
                notes.append("\(helper.program) doesn't run beside it: \(helperProblem ?? "the sandbox tool is missing").")
            }
        }
        self.process = process
        self.program = program
        self.engine = engine
        self.sandbox = sandbox
        self.desktop = request.desktop
        self.notes = notes
    }

    /// The variables among these that a program in the sandbox doesn't get.
    public static func variablesTheSandboxDrops(_ names: some Sequence<String>) -> [String] {
        let kept = ["WINE", "DXMT_", "DXVK_", "MTL_", "MVK_", "LC_"]
        return names.filter { name in !["LANG", "ROSETTA_ADVERTISE_AVX"].contains(name) && !kept.contains(where: name.hasPrefix) }.sorted()
    }

    /// Wine reads a desktop's name up to a comma or space, so keep plain letters and
    /// put hyphens for the rest: "Need for Speed™" becomes "Need-for-Speed".
    static func desktopName(_ title: String) -> String {
        title.folding(options: .diacriticInsensitive, locale: nil).prefix(80)
            .split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.joined(separator: "-")
    }

    private static func chooseMethod(request: LaunchRequest, bottle: Bottle, program: WindowsProgram, engine: Engine) throws -> (GraphicsMethod, String) {
        let advice = MethodAdvice(program: program, engine: engine)
        let choice = request.method ?? bottle.settings.graphicsMethod
        guard case .method(let id) = choice else {
            guard let method = advice.recommended else { throw CoreError.noSuitableMethod(program: program.name, explanation: advice.explanation) }
            return (method, "Recommended. \(advice.explanation)")
        }
        let assessment = advice[id]
        let source = request.method == nil ? "Set for this bottle." : "Chosen for this run."
        guard assessment.isSuitable || (request.forceMethod && assessment.canBeForced) else {
            throw CoreError.methodUnavailable(method: assessment.method.name, reasons: assessment.problems.map(\.message), canBeForced: assessment.canBeForced)
        }
        return (assessment.method, assessment.isSuitable ? source : "Forced. \(assessment.problems.map(\.message).joined(separator: " "))")
    }

    // MARK: Paths

    /// Finds the program and resolves links, so later checks see where it really is.
    static func locate(_ path: String, paths: BottlePaths, folders: [BottleFolder]) throws -> URL {
        if path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            throw CoreError.fileProblem(action: "open", path: path.filter { !$0.isNewline }, reason: "its path contains characters that can't be shown")
        }
        var macPath = path
        if let match = WindowsLink.follow(path, root: { paths.root($0, folders: folders) }).wholeMatch(of: /([A-Za-z]):[\\\/](.*)/) {
            var root = paths.driveC.path
            let letter = match.1.uppercased()
            if letter != "C" {
                guard let folder = folders.first(where: { $0.letter == letter }) else { throw CoreError.driveNotFound(letter: letter) }
                let state = folder.state
                guard state.isUsable else { throw CoreError.folderUnavailable(letter: letter, path: folder.path, reason: state.problem!) }
                root = folder.path
            }
            macPath = root + "/" + match.2.replacing("\\", with: "/")
        }
        let absolute = URL(filePath: macPath).standardized
        let real = try realPath(absolute.path)
        // Programs may change what's in the bottle and its folders, so a link in there
        // mustn't decide what we run.
        func isOurs(_ item: URL) -> Bool { contains(paths.data, item) || folders.contains { $0.contains(item) } }
        if !isOurs(real) {
            // Compare real paths, because the same folder can be written several ways.
            var folder = absolute.deletingLastPathComponent()
            while folder.pathComponents.count > 1 {
                if isOurs(try realPath(folder.path)) {
                    throw CoreError.bottleUnsafe(path: absolute.path, reason: "it's a link that leads out of the bottle and its folders")
                }
                folder.deleteLastPathComponent()
            }
        }
        return real
    }

    static func realPath(_ path: String) throws -> URL {
        guard let real = realpath(path, nil) else {
            if errno == ENOENT || errno == ENOTDIR { throw CoreError.fileNotFound(path: path) }
            throw CoreError.fileProblem(action: "open", path: path, reason: posixReason())
        }
        defer { free(real) }
        return URL(filePath: String(cString: real))
    }

    private static func contains(_ folder: URL, _ item: URL) -> Bool {
        let outer = folder.pathComponents.filter { $0 != "/" }, inner = item.pathComponents.filter { $0 != "/" }
        return inner.starts(with: outer)
    }

    /// The sandbox opens the program's whole folder for reading, so refuse folders
    /// that hold a person's other files.
    private static func checkSandboxFolder(_ folder: URL, personalHome: URL) throws {
        guard !PersonalFolders(home: personalHome).holdsPersonalFiles(folder) else { throw CoreError.sandboxFolderTooBroad(path: folder.path) }
    }
}
