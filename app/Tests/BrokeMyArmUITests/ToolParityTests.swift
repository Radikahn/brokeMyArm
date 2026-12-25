import BrokeMyArmMCP
import Foundation
import Testing

/// Everything a person can do in the app, an assistant can do with a tool. These
/// tests read the app's source, so a new feature without a tool fails them.
///
/// If one fails: add a tool (see core/README.md, "Tools for assistants") and name it
/// here, or say why no tool is needed.
struct ToolParityTests {
    enum Reach {
        case tool(String)
        case none(String)
    }

    /// The public functions of `AppModel`, which is how the app changes anything.
    static let model: [String: Reach] = [
        "add": .tool("add_game"), "advice": .tool("get_game"), "cancel": .tool("cancel_job"), "cancelInstallation": .tool("delete_bottle"),
        "changeEngine": .tool("change_engine"), "create": .tool("create_bottle"), "deleteBottle": .tool("delete_bottle"),
        "duplicate": .tool("duplicate_bottle"), "engine": .tool("get_game"), "findInstalled": .tool("get_bottle"),
        "finishInstallation": .tool("finish_installation"), "follow": .tool("get_game"), "install": .tool("install_game"),
        "installation": .tool("get_bottle"), "isBottleRunning": .tool("list_library"),
        "isInstalling": .tool("list_library"), "loadDetails": .tool("get_game"), "play": .tool("play_game"), "recipe": .tool("get_game"),
        "reloadEngines": .tool("list_library"), "remove": .tool("remove_game"), "rename": .tool("update_bottle"),
        "repeatInstaller": .tool("run_installer"), "run": .tool("run_program"), "setGameSetting": .tool("update_game"),
        "setSandbox": .tool("set_sandbox"), "show": .tool("show_in_app"), "startAdding": .tool("add_game"), "state": .tool("list_library"),
        "stop": .tool("stop_bottle"), "update": .tool("update_game"), "updateBottle": .tool("update_bottle"),
        "loadEngineList": .tool("list_engines"), "installEngine": .tool("install_engine"), "cancelEngineInstall": .tool("cancel_job"),
        "removeEngine": .tool("remove_engine"),
        "startMoving": .tool("move_game"), "chooseDestination": .tool("move_game"), "move": .tool("move_game"), "cancelMove": .tool("cancel_job"),
        "closeMove": .none("Closes the sheet."), "explainMoving": .tool("move_game"), "loadStorage": .tool("get_storage"),
        "finishMoves": .none("The core does this before any change to a bottle."),
        "addFolder": .tool("add_folder"), "files": .tool("remove_game"), "folderNotes": .tool("add_folder"), "folderStatus": .tool("get_bottle"),
        "moveFolder": .tool("move_folder"), "removeFolder": .tool("remove_folder"),
        "closePorts": .tool("set_ports"), "helperProblem": .tool("get_bottle"),
        "launcher": .tool("list_library"), "launcherCaution": .tool("list_library"),
        "speed": .tool("get_game"), "loadSpeed": .tool("get_game"), "measureSpeed": .tool("measure_speed"),
        "cancelSpeedMeasurement": .none("Only takes back that the next play is measured. measure_speed starts the game at once."),
        "openDownloadPage": .none("list_library gives the assistant the page, for the person to open."),
        "openLauncher": .tool("open_launcher"), "setLauncherBrowser": .tool("update_bottle"), "playLauncherGame": .tool("play_game"), "setGameWindow": .tool("set_launcher_game_window"), "quitLauncher": .tool("quit_launcher"),
        "quitLauncherGame": .tool("quit_launcher"), "removeLauncher": .tool("delete_bottle"), "startInstallingLauncher": .tool("install_launcher"),
        "adoptRunningGames": .none("The app's own bookkeeping when it starts."),
        "answer": .none("Only the person answers an assistant's question."),
        "cancelAdditions": .none("For quitting the app."), "cancelMoves": .none("For quitting the app."),
        "showSnapshots": .tool("get_bottle"), "takeSnapshot": .tool("take_snapshot"), "goBack": .tool("go_back_to_snapshot"),
        "askToGoBack": .tool("go_back_to_snapshot"), "deleteSnapshot": .tool("delete_snapshot"), "closeSnapshots": .none("Closes the sheet."),
        "isMoving": .none("Tells a view what to turn off."),
        "dismissReport": .none("Closes a message in the window."),
        "entry": .none("Looks up a game for a view."),
        "finishSaving": .none("Waits for the app's own saves."),
        "freeName": .none("Suggests a name in a sheet. The tools refuse a taken one."),
        "nameProblem": .none("Checks a name as it's typed. The tools give the same error."),
        "refresh": .none("Tools read the disk each time."),
        "retry": .none("The same tool can be called again."),
        "setAssistants": .none("Only the person decides what assistants may do."),
        "start": .none("The app's own refreshing."), "launch": .none("What the app does when it starts."),
        "lookForUpdate": .tool("update_app"), "checkForUpdates": .tool("update_app"), "installUpdate": .tool("update_app"),
        "cancelUpdate": .tool("cancel_job"),
        "showUpdate": .none("Opens the window about an update."), "closeUpdate": .none("Closes that window."),
    ]

    /// What views and models call in `core/` themselves, without `AppModel`.
    static let core: [String: Reach] = [
        "files": .tool("remove_game"), "folderNotes": .tool("add_folder"), "removeGame": .tool("remove_game"),
        "bottle": .tool("get_bottle"),
        "planMove": .tool("move_game"),
        "snapshots": .tool("get_bottle"), "takeSnapshot": .tool("take_snapshot"), "goBack": .tool("go_back_to_snapshot"),
        "notesForGoingBack": .tool("go_back_to_snapshot"), "deleteSnapshot": .tool("delete_snapshot"), "moveGame": .tool("move_game"), "storage": .tool("get_storage"),
        "finishMoves": .none("The core does this before any change to a bottle."),
        "activity": .tool("list_library"), "addGame": .tool("add_game"), "all": .tool("list_library"), "changeEngine": .tool("change_engine"),
        "create": .tool("create_bottle"), "delete": .tool("delete_bottle"), "duplicate": .tool("duplicate_bottle"), "estimate": .tool("add_game"),
        "finishInstallation": .tool("finish_installation"), "gameSettings": .tool("get_game"),
        "install": .tool("install_game"), "installedPrograms": .tool("get_bottle"),
        "launch": .tool("play_game"), "launchInstaller": .tool("run_installer"), "list": .tool("list_library"), "logs": .tool("read_log"), "processes": .tool("get_bottle"), "quit": .tool("quit_program"),
        "speedReport": .tool("get_game"),
        "recipe": .tool("get_game"), "rename": .tool("update_bottle"), "setSandbox": .tool("set_sandbox"), "size": .tool("get_bottle"),
        "stop": .tool("stop_bottle"),
        "installedEngines": .tool("list_engines"), "removeEngine": .tool("remove_engine"),
        "launcherStatuses": .tool("list_library"), "openLauncher": .tool("open_launcher"), "setLauncherBrowser": .tool("update_bottle"),
        "setGameWindow": .tool("set_launcher_game_window"),
        "quitGame": .tool("quit_launcher"), "quitLauncher": .tool("quit_launcher"), "launcher": .tool("install_launcher"), "play": .tool("play_game"),
        "answer": .none("Only the person answers."), "pending": .none("The questions that the person answers."),
        "save": .none("Only the person decides what assistants may do."), "settings": .none("The app's settings for assistants."),
        // The updater. `install` is listed above, with the engines.
        "check": .tool("update_app"), "whatRuns": .tool("update_app"),
        "markSeen": .none("Remembers that the person has seen how an update ended."),
        "reportStart": .none("The new version tells the last step of the update that it started."),
    ]

    @Test func everythingTheModelDoes() throws {
        var found: Set<String> = []
        for source in try sources() {
            // Only what is inside `AppModel` or an extension of it.
            var depth = 0, inside = false
            for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
                if !inside && line.contains(/^(public )?(final class|extension) AppModel\b/) { inside = true }
                guard inside else { continue }
                if depth == 1, let match = line.firstMatch(of: /^\s*public (?:nonisolated )?func (\w+)/) { found.insert(String(match.1)) }
                depth += line.count { $0 == "{" } - line.count { $0 == "}" }
                if depth == 0 && line.contains("}") { inside = false }
            }
        }
        check(found, against: Self.model, "AppModel")
    }

    @Test func everythingTheViewsAskTheCore() throws {
        var found: Set<String> = []
        for source in try sources() {
            let calls = /\b(?:store|runner|assistants|updater|workspace\.(?:bottles|runner|engines|recipes|updater))\.(\w+)\(/.wordBoundaryKind(.simple)
            for match in source.matches(of: calls) { found.insert(String(match.1)) }
        }
        check(found, against: Self.core, "the core")
    }

    private func check(_ found: Set<String>, against known: [String: Reach], _ place: String) {
        #expect(found.count > 10, "The source wasn't read")
        for name in found.sorted() where known[name] == nil {
            Issue.record("\"\(name)\" of \(place) has no tool. Add one and name it in ToolParityTests, or say there why none is needed.")
        }
        let tools = Set(Tool.all.map(\.name))
        for (name, reach) in known {
            if !found.contains(name) { Issue.record("\"\(name)\" of \(place) is gone. Remove it from ToolParityTests.") }
            if case .tool(let tool) = reach, !tools.contains(tool) { Issue.record("There is no tool \"\(tool)\", which \"\(name)\" needs.") }
        }
    }

    private func sources() throws -> [String] {
        let folder = URL(filePath: #filePath).appending(path: "../../../Sources/BrokeMyArmUI").standardizedFileURL
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        return try files.map { try String(contentsOf: $0, encoding: .utf8) }
    }
}
