// Adds a game and plays it through the app's own models, without anyone clicking.
// app/play-check.sh runs this from inside a copy of the app.
//
//   play-check start FOLDER SECONDS    adds and plays it, then exits while it runs
//   play-check finish                  does what the app does at its next start, then stops and removes it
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
func start(_ folder: URL, seconds: Int) async throws {
    let model = AppModel(workspace: .standard())
    check("the sandbox tool is the one in the app", model.workspace.runner.sandboxTool?.path == Bundle.main.url(forResource: "sandboxed-wine", withExtension: nil)?.path, model)
    await model.reloadEngines()
    await model.refresh()
    model.startAdding(folder)
    guard let sheet = model.newGame else { fail("there is no sheet") }
    await sheet.finishScanning()
    // The name is the window's title, and the owner of this Mac plays the same games.
    sheet.name = "TEST do not play"
    guard let new = sheet.result, let program = sheet.program else { fail("the game can't be added: \(sheet.obstacle ?? "\(sheet.phase)")") }
    print("      \(sheet.found?.suggestedName ?? ""), \(program.relativePath), \(program.program.bitness), icon: \(sheet.icon != nil)")
    print("      engine: \(sheet.engine?.id ?? "none"), method: \(sheet.advice?.recommended?.name ?? "none"), clone: \(sheet.estimate?.isClone == true)")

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
func finish() async throws {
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
    let logs = LogModel(target: LogTarget(entry), workspace: model.workspace)
    try await Task.sleep(for: .milliseconds(500))
    check("the log can be read, \(logs.text.utf8.count) bytes", !logs.text.isEmpty, model)
    print(logs.text.split(separator: "\n").suffix(12).map { "      | \($0.prefix(200))" }.joined(separator: "\n"))
    logs.stop()
    await model.remove(entry.id)
    check("it's removed with its bottle", model.games.isEmpty && !FileManager.default.fileExists(atPath: entry.bottle.paths.directory.path), model)
}

setlinebuf(stdout)
guard ProcessInfo.processInfo.environment["BMA_BOTTLES"] != nil else { fail("set BMA_BOTTLES to a scratch folder") }
let arguments = CommandLine.arguments
Task { @MainActor in
    do {
        switch (arguments.dropFirst().first, arguments.count) {
        case ("start", 4): try await start(URL(filePath: arguments[2]), seconds: Int(arguments[3]) ?? 10)
        case ("finish", 2): try await finish()
        default: fail("usage: play-check start FOLDER SECONDS | finish")
        }
        exit(0)
    } catch { fail("\(error)") }
}
RunLoop.main.run()
