// Adds a game and plays it through the app's own models, without anyone clicking.
// app/play-check.sh runs this from inside a copy of the app.
//
//   play-check start FOLDER SECONDS [ENGINE]   adds and plays it, then exits while it runs
//   play-check finish [ENGINE]                 does what the app does at its next start, then stops and removes it.
//                                              With an engine, changes to that and plays once more before that.
//
// Needs BMA_BOTTLES, so that it never touches someone's own games.
import AppKit
import BrokeMyArmCore
import BrokeMyArmUI

func fail(_ message: String) -> Never {
    print("FAIL  \(message)")
    exit(1)
}

@MainActor
func check(_ what: String, _ condition: Bool, _ model: AppModel) {
    if condition { return print("PASS  \(what)") }
    if let notice = model.notice { print("      \(notice.title): \(notice.message)") }
    for report in model.reports.values { print("      \(report.title): \(report.message) \(report.evidence ?? "")") }
    fail(what)
}

@MainActor
func start(_ folder: URL, seconds: Int, engine: String?) async throws {
    let model = AppModel(workspace: .standard())
    check("the sandbox tool is the one in the app", model.workspace.runner.sandboxTool?.path == Bundle.main.url(forResource: "sandboxed-wine", withExtension: nil)?.path, model)
    await model.reloadEngines()
    await model.refresh()
    model.startAdding(folder)
    guard let sheet = model.newGame else { fail("there is no sheet") }
    await sheet.finishScanning()
    // The name is the window's title, and the owner of this Mac plays the same games.
    sheet.name = "TEST do not play"
    guard var new = sheet.result, let program = sheet.program else { fail("the game can't be added: \(sheet.obstacle ?? "\(sheet.phase)")") }
    print("      \(sheet.found?.suggestedName ?? ""), \(program.relativePath), \(program.program.bitness), icon: \(sheet.icon != nil)")
    print("      engine: \(sheet.engine?.id ?? "none"), method: \(sheet.advice?.recommended?.name ?? "none"), clone: \(sheet.estimate?.isClone == true)")

    if let engine {
        new.engine = engine
        print("      using \(engine) instead")
    }
    let began = Date.now
    model.add(new, icon: sheet.icon)
    while let addition = model.additions.first {
        if let error = addition.error { fail("adding: \(error)") }
        try await Task.sleep(for: .milliseconds(100))
    }
    check("added in \(Int(Date.now.timeIntervalSince(began))) seconds", model.games.count == 1, model)
    let ref = model.games[0].id
    // Someone may be working at this Mac. Wine 8.16 goes by the override, Wine 12 by the registry.
    model.updateBottle(ref.bottle) { $0.dllOverrides["winecoreaudio.drv"] = .disabled }
    await model.finishSaving()
    let mute = LaunchRequest(program: #"C:\windows\system32\reg.exe"#, arguments: ["add", #"HKCU\Software\Wine\Drivers"#, "/v", "Audio", "/d", "", "/f"])
    check("sound is off", try await model.workspace.runner.launch(mute, in: ref.bottle).waitUntilEnded() == .exited(0), model)
    await model.play(ref)
    check("it starts", model.entry(ref).map(model.state) == .running, model)
    for _ in 0..<seconds {
        try await Task.sleep(for: .seconds(1))
        await model.refresh()
        checkRunning(model, ref)
    }
    print("PASS  it still runs after \(seconds) seconds")
}

@MainActor
private func checkRunning(_ model: AppModel, _ ref: GameRef) {
    if model.entry(ref).map(model.state) != .running || !model.reports.isEmpty { check("it keeps running", false, model) }
}

@MainActor
func finish(changingTo engine: String?) async throws {
    let model = AppModel(workspace: .standard())
    await model.reloadEngines()
    await model.refresh()
    model.adoptRunningGames()
    guard let entry = model.games.first else { fail("the library is empty") }
    check("it carried on without the app, and shows as running", model.state(of: entry) == .running, model)
    await model.stop(entry.bottle.id)
    check("it stops", model.entry(entry.id).map(model.state) == .stopped, model)
    try await Task.sleep(for: .seconds(1))
    await model.refresh()
    check("a stop isn't reported as a problem", model.reports.isEmpty && model.notice == nil, model)
    let logs = model.logWindow
    logs.show(LogTarget(entry))
    logs.setSeen(true)
    try await Task.sleep(for: .seconds(2))
    check("the log can be read, \(logs.lines.count) lines", !logs.lines.isEmpty, model)
    print(logs.lines.suffix(12).map { "      | \(LogModel.text(of: $0).prefix(200))" }.joined(separator: "\n"))
    logs.setSeen(false)
    if let recipe = model.recipe(for: entry) { try await changeSettings(model, entry, recipe) }
    if let engine { try await change(model, entry, to: engine) }
    await model.remove(entry.id, deletingBottle: true)
    check("it's removed with its bottle", model.games.isEmpty && !FileManager.default.fileExists(atPath: entry.bottle.paths.directory.path), model)
}

/// The game's own settings, in the file that it has written by now.
@MainActor
func changeSettings(_ model: AppModel, _ entry: GameEntry, _ recipe: GameRecipe) async throws {
    func read() throws -> GameSettingValues { try model.workspace.bottles.gameSettings(recipe, in: entry.bottle.id) }
    for setting in recipe.settings {
        guard let recommended = setting.recommended, let other = setting.values.first(where: { $0.value != recommended }) else { continue }
        print("      the game's file says \(setting.key)=\(try read().values[setting.id] ?? "nothing")")
        check("\(setting.label) is \(setting.label(of: recommended)), as recommended", try read().values[setting.id] == recommended, model)
        model.setGameSetting(setting, to: other.value, for: entry.id)
        await model.finishSaving()
        check("it can be changed to \(other.label)", try read().values[setting.id] == other.value, model)
        model.setGameSetting(setting, to: recommended, for: entry.id)
        await model.finishSaving()
        check("and back", try read().values[setting.id] == recommended, model)
    }
}

@MainActor
func change(_ model: AppModel, _ entry: GameEntry, to engine: String) async throws {
    let save = entry.bottle.paths.driveC.appending(path: "users/play-check.sav")
    try Data("progress".utf8).write(to: save)
    let began = Date.now
    let hasChanged = await model.changeEngine(entry.bottle.id, to: engine)
    check("the engine changes to \(engine) in \(Int(Date.now.timeIntervalSince(began))) seconds", hasChanged && model.entry(entry.id)?.bottle.settings.engine == engine, model)
    check("saved files are still there", try Data(contentsOf: save) == Data("progress".utf8), model)
    await model.play(entry.id)
    for _ in 0..<20 {
        try await Task.sleep(for: .seconds(1))
        await model.refresh()
        checkRunning(model, entry.id)
    }
    print("PASS  it still runs after 20 seconds on the new engine")
    await model.stop(entry.bottle.id)
    check("it stops again", model.entry(entry.id).map(model.state) == .stopped, model)
}

setlinebuf(stdout)
guard ProcessInfo.processInfo.environment["BMA_BOTTLES"] != nil else { fail("set BMA_BOTTLES to a scratch folder") }
let arguments = CommandLine.arguments
Task { @MainActor in
    do {
        switch (arguments.dropFirst().first, arguments.count) {
        case ("start", 4), ("start", 5): try await start(URL(filePath: arguments[2]), seconds: Int(arguments[3]) ?? 10, engine: arguments.dropFirst(4).first)
        case ("finish", 2), ("finish", 3): try await finish(changingTo: arguments.dropFirst(2).first)
        default: fail("usage: play-check start FOLDER SECONDS [ENGINE] | finish [ENGINE]")
        }
        exit(0)
    } catch { fail("\(error)") }
}
RunLoop.main.run()
