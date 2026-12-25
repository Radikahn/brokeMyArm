import Foundation

/// Everything that can go wrong in the core, worded for someone who doesn't know Wine.
public enum CoreError: Error, Equatable, Sendable {
    // Files
    case fileNotFound(path: String)
    case fileProblem(action: String, path: String, reason: String)

    // Programs
    case notAWindowsProgram(file: String, reason: String)
    case unsupportedProgram(file: String, reason: String)
    case damagedProgram(file: String, reason: String)

    // Games
    case folderTooBroad(path: String)
    case noPrograms(folder: String)
    case notEnoughSpace(needed: Int64, available: Int64)
    case gameNotFound(bottle: String)
    case gameRunning(name: String)
    case gameNotMovable(name: String, reason: String)
    case snapshotNotFound
    /// Without a period at the end.
    case snapshotProblem(reason: String)

    // Engines and methods
    case noEngines(directory: String)
    case engineNotFound(name: String, available: [String])
    case engineCannotRun(engine: String, program: String, bitness: Bitness)
    case engineFailed(engine: String, reason: String)
    case engineNotReadyMade(name: String, available: [String])
    case engineInstallFailed(engine: String, reason: String)
    case engineToolMissing
    case engineInUse(engine: String, bottles: [String])
    case engineRunning(engine: String)
    case methodUnavailable(method: String, reasons: [String], canBeForced: Bool)
    case noSuitableMethod(program: String, explanation: String)

    // Bottles
    case invalidBottleName(reason: String)
    case bottleNameTaken(name: String)
    /// `damaged` lists settings files that couldn't be read. One may be the bottle in question.
    case bottleNotFound(name: String, damaged: [String] = [])
    case bottleRunning(name: String, action: String)
    case bottleModeConflict(name: String, running: SandboxLevel?)
    case bottleEngineConflict(name: String, runningEngine: String)
    /// Something runs there in a sandbox that was started without this folder.
    case folderOutOfReach(path: String, bottle: String, isDrive: Bool)
    case bottleBusy
    case bottleUnsafe(path: String, reason: String)
    case settingsDamaged(path: String, reason: String)
    case settingsTooNew(path: String, version: Int, supported: Int)
    case invalidSetting(reason: String)
    /// Why no report on a game's speed could be made.
    case speedNotRecorded(reason: String)
    case bottleSetupFailed(reason: String, logTail: String)
    case bottleWouldNotStop(name: String)
    case programWouldNotQuit(name: String)

    // Folders as drives
    case folderNotAllowed(path: String, reason: String)
    case folderUnavailable(letter: String, path: String, reason: String)
    case folderInUse(letter: String, games: [String])
    /// `sandbox` is about the other bottle, the one that's named.
    case folderSharedAcrossSandbox(path: String, bottle: String, sandbox: SandboxLevel)
    case driveNotFound(letter: String)

    // Launching
    case sandboxToolMissing
    case sandboxFolderTooBroad(path: String)
    case noLogs(bottle: String)
    /// Without a period at the end.
    case helperNotAllowed(path: String, reason: String)

    // The app
    case appNotOpened(reason: String)
    /// This copy can't update itself at all.
    case updateUnavailable(reason: String)
    case updateOffline
    /// Names of what still runs.
    case updateWaits(running: [String])
    case updateFailed(reason: String)
    /// The new version was in place already, and the old one is back.
    case updateUndone(version: String, reason: String)
}

extension CoreError: LocalizedError, CustomStringConvertible {
    public var errorDescription: String? { description }

    public var description: String {
        switch self {
        case .fileNotFound(let path):
            "There is no file at \(path)."
        case .fileProblem(let action, let path, let reason):
            "Couldn't \(action) \(path): \(reason)."
        case .notAWindowsProgram(let file, let reason):
            "\(file) isn't a Windows program: \(reason)."
        case .unsupportedProgram(let file, let reason):
            "\(file) can't run here: \(reason)."
        case .damagedProgram(let file, let reason):
            "\(file) is damaged or incomplete: \(reason). Try copying or downloading it again."
        case .folderTooBroad(let path):
            "\(path) holds more than one game or program. Choose the game's own folder."
        case .noPrograms(let folder):
            "There are no Windows programs in \(folder). Choose the folder that has the game's .exe file in it."
        case .notEnoughSpace(let needed, let available):
            "There isn't enough free space. This needs \(needed.formatted(.byteCount(style: .file))), and \(available.formatted(.byteCount(style: .file))) is free."
        case .gameNotFound(let bottle):
            "This game isn't in the bottle \"\(bottle)\" any more."
        case .gameRunning(let name):
            "\"\(name)\" is already running, and two at once could spoil its saved games. Quit it first, or stop its bottle."
        case .gameNotMovable(let name, let reason):
            "\"\(name)\" can't be moved: \(reason)."
        case .snapshotNotFound:
            "This snapshot isn't there any more."
        case .snapshotProblem(let reason):
            "That doesn't work with snapshots: \(reason)."
        case .noEngines(let directory):
            "No engine is installed. An engine is what runs Windows programs. Install a ready-made one in the app, with `bma engine install` or with the install_engine tool, or build our own with engine/build.sh. BrokeMyArm looks in \(directory)."
        case .engineNotFound(let name, let available):
            "The engine \"\(name)\" isn't installed. "
                + (available.isEmpty ? "No other engines are installed either." : "Installed engines: \(available.joined(separator: ", ")).")
        case .engineCannotRun(let engine, let program, let bitness):
            "\(program) is a \(bitness) program, and the engine \"\(engine)\" can't run those."
        case .engineFailed(let engine, let reason):
            "The engine \"\(engine)\" couldn't start: \(reason)."
        case .engineNotReadyMade(let name, let available):
            "There is no ready-made engine \"\(name)\" to install. These can be installed: \(available.joined(separator: ", "))."
        case .engineInstallFailed(let engine, let reason):
            "\(engine) couldn't be installed: \(reason)."
        case .engineToolMissing:
            "The script that installs engines (tools/fetch-prebuilt-engine.sh) is missing. Set BMA_ENGINE_TOOL to its path."
        case .engineInUse(let engine, let bottles):
            "\(engine) can't be removed, because \(bottles.count == 1 ? "a bottle uses" : "\(bottles.count) bottles use") it: \(bottles.map { "\"\($0)\"" }.joined(separator: ", ")). Change \(bottles.count == 1 ? "its" : "their") engine first, or delete \(bottles.count == 1 ? "it" : "them")."
        case .engineRunning(let engine):
            "\(engine) can't be removed while a program runs with it. Something other than BrokeMyArm started that program."
        case .methodUnavailable(let method, let reasons, let canBeForced):
            "\(method) can't be used for this program. \(reasons.joined(separator: " "))"
                + (canBeForced ? " You can try it anyway with --force." : "")
        case .noSuitableMethod(let program, let explanation):
            "There is no graphics method that can run \(program). \(explanation)"
        case .invalidBottleName(let reason):
            "That bottle name can't be used: \(reason)."
        case .bottleNameTaken(let name):
            "There is already a bottle called \"\(name)\". Choose another name."
        case .bottleNotFound(let name, let damaged):
            "There is no bottle called \"\(name)\"."
                + (damaged.isEmpty ? "" : " It may be one whose settings can't be read: \(damaged.joined(separator: ", ")). `bma bottle list` says what's wrong.")
        case .bottleRunning(let name, let action):
            "Programs are still running in \"\(name)\". Stop the bottle before you \(action) it."
        case .bottleModeConflict(let name, let running):
            running.map { "\"\(name)\" is already running \($0.phrase). All programs in a bottle have to run the same way, or one could reach more through another, so stop the bottle first." }
                ?? "\"\(name)\" is being used by something other than BrokeMyArm. Stop the bottle first."
        case .bottleEngineConflict(let name, let engine):
            "\"\(name)\" is already running with a different engine (\(engine)). Stop the bottle first."
        case .folderOutOfReach(let path, let name, let isDrive):
            "What runs in \"\(name)\" now was started in a sandbox that can't open \(path), and all programs in a bottle share one sandbox. "
                + (isDrive ? "That drive wasn't available then. Stop the bottle first." : "Stop the bottle first, or put the program in the bottle or in one of its folders.")
        case .bottleBusy:
            "Another BrokeMyArm window or command is changing this right now. Try again in a moment."
        case .bottleUnsafe(let path, let reason):
            "Refusing to use \(path): \(reason)."
        case .settingsDamaged(let path, let reason):
            "The settings file \(path) has a problem: \(reason). Nothing was changed. Fix the file, or restore it from a backup."
        case .settingsTooNew(let path, let version, let supported):
            "The settings file \(path) was made by a newer BrokeMyArm (format \(version); this one understands up to \(supported)). Nothing was changed. Update BrokeMyArm to use this bottle."
        case .invalidSetting(let reason):
            "That setting can't be used: \(reason)."
        case .speedNotRecorded(let reason):
            "There is no report on the game's speed: \(reason)"
        case .bottleSetupFailed(let reason, let logTail):
            "The bottle couldn't be set up: \(reason)." + (logTail.isEmpty ? "" : "\n\nThe last messages were:\n\(logTail)")
        case .bottleWouldNotStop(let name):
            "\"\(name)\" is still running after being told to stop. Try again, or restart the Mac if it stays stuck."
        case .programWouldNotQuit(let name):
            "\(name) is still running after being told to quit. Stop its bottle instead."
        case .folderNotAllowed(let path, let reason):
            "\(path) can't be a drive for Windows programs: \(reason)."
        case .folderUnavailable(let letter, let path, let reason):
            "Drive \(letter): (\(path)) can't be used: \(reason)."
        case .folderInUse(let letter, let games):
            "Drive \(letter): is still needed for \(games.map { "\"\($0)\"" }.joined(separator: ", ")). Take \(games.count == 1 ? "it" : "them") off the list of games first, or point the drive at another folder."
        case .folderSharedAcrossSandbox(let path, let bottle, let sandbox):
            "\(path) is also used by \"\(bottle)\", which runs \(sandbox.phrase). "
                + "A program could reach more than its bottle allows through a game or file there. Use a folder of its own for each, or the same sandbox setting for both bottles."
        case .driveNotFound(let letter):
            "This bottle has no drive \(letter):. Its drives are C: and the folders you add to it."
        case .sandboxToolMissing:
            "The sandbox tool (tools/sandbox/sandboxed-wine) is missing, so nothing was started. Set BMA_SANDBOX_TOOL to its path."
        case .sandboxFolderTooBroad(let path):
            "A sandboxed program can read everything in its own folder, and this one is directly in \(path). Move it to a folder of its own and try again."
        case .noLogs(let bottle):
            "\"\(bottle)\" has no logs yet. They appear after you run a program."
        case .helperNotAllowed(let path, let reason):
            "\(path) can't run beside a game: \(reason)."
        case .appNotOpened(let reason):
            "The BrokeMyArm app couldn't be opened: \(reason)."
        case .updateUnavailable(let reason):
            "BrokeMyArm can't update itself: \(reason)."
        case .updateOffline:
            "The place where the new versions are can't be reached. Check the internet connection and try again. Nothing was changed."
        case .updateWaits(let running):
            "BrokeMyArm can't be replaced while something runs in it: \(running.joined(separator: ", ")). Quit \(running.count == 1 ? "it" : "them") first, then update."
        case .updateFailed(let reason):
            "BrokeMyArm wasn't updated: \(reason). You still have the version from before, and nothing was changed."
        case .updateUndone(let version, let reason):
            "BrokeMyArm \(version) didn't start: \(reason). So the version from before is back, and your games weren't touched."
        }
    }
}
