import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport

struct RecipeTests {
    static let recipe = """
        {"version": 1, "programs": ["orbit.exe"], "settingsFile": "Documents/Tiny Orbit/orbit.cfg", "settings": [
          {"section": "Sound", "key": "Echo", "label": "Echo", "explanation": "Sounds repeat.", "recommended": "0",
           "values": [{"value": "0", "label": "Off"}, {"value": "1", "label": "On"}]},
          {"section": "Video", "key": "Detail", "label": "Detail", "explanation": "How much there is to see.",
           "values": [{"value": "1", "label": "Low"}, {"value": "2", "label": "High"}]}]}
        """
    let test: TestWorkspace
    var store: BottleStore { test.bottles }

    init() throws { test = try TestWorkspace(recipe: Self.recipe) }

    private func addGame() async throws -> GameRef {
        try test.directory.file("installed/Tiny Orbit/Orbit.exe", PEBuilder(imports: ["d3d11.dll"]).build())
        return try await store.addGame(NewGame(try await GameScan.scan(test.directory.path("installed/Tiny Orbit"))))
    }
    private func file(_ ref: GameRef) -> URL { store.paths(ref.bottle).driveC.appending(path: "users/me/Documents/Tiny Orbit/orbit.cfg") }
    private func recipe(_ ref: GameRef) throws -> GameRecipe { try #require(test.runner.recipes.recipe(for: store.game(ref.game, in: ref.bottle))) }

    // MARK: The file format

    private func change(_ text: String, _ section: String = "Sound", _ key: String = "Reverb", _ value: String = "0") throws -> String {
        var file = try IniFile(Data(text.utf8), path: "x")
        file[section, key] = value
        #expect(file[section, key] == value)
        return String(decoding: file.data, as: UTF8.self)
    }

    @Test func changesOnlyTheValue() throws {
        #expect(try change("[Display]\r\nReverb=9\r\n[Sound]\r\nMusic=8\r\nReverb=1\r\n[Game]\r\nX=\r\n") == "[Display]\r\nReverb=9\r\n[Sound]\r\nMusic=8\r\nReverb=0\r\n[Game]\r\nX=\r\n")
        #expect(try change("[ sound ]\n; Reverb=7\n  reverb = 1  \nlast=2") == "[ sound ]\n; Reverb=7\n  reverb = 0  \nlast=2")
        #expect(try change("[Sound]\r\nReverb=\r\n") == "[Sound]\r\nReverb=0\r\n")
        #expect(try change("[Sound]\r\nReverb=1") == "[Sound]\r\nReverb=0")
    }

    @Test func addsWhatIsMissing() throws {
        #expect(try change("") == "[Sound]\r\nReverb=0\r\n")
        #expect(try change("[Sound]\r\nMusic=8\r\n\r\n[Game]\r\nX=1\r\n") == "[Sound]\r\nMusic=8\r\nReverb=0\r\n\r\n[Game]\r\nX=1\r\n")
        #expect(try change("[Game]\nX=1") == "[Game]\nX=1\n[Sound]\nReverb=0\n")
        #expect(try change("[Sound]\nMusic=8") == "[Sound]\nMusic=8\nReverb=0\n")
    }

    @Test func keepsBytesItDoesntUnderstand() throws {
        let odd = Data([0xEF, 0xBB, 0xBF, 0x5B, 0x41, 0x5D, 0x0A, 0xFF, 0xFE, 0x80, 0x3D, 0xE9, 0x0A])
        var file = try IniFile(odd, path: "x")
        #expect(file.data == odd)
        file["Sound", "Reverb"] = "0"
        #expect(file.data == odd + Data("[Sound]\nReverb=0\n".utf8))
        #expect(throws: CoreError.self) { try IniFile(Data([0x5B, 0, 0x41, 0]), path: "x") }
    }

    // MARK: In a bottle

    @Test func aNewGameGetsTheRecommendedSettings() async throws {
        let ref = try await addGame()
        #expect(try store.gameSettings(recipe(ref), in: ref.bottle) == GameSettingValues(fileExists: false, values: [:]))
        _ = try await test.runner.launch(game: ref.game, in: ref.bottle)
        #expect(try String(contentsOf: file(ref), encoding: .utf8) == "[Sound]\r\nEcho=0\r\n")
        try await test.runner.stop(ref.bottle)

        // From now on it's the person's file.
        try Data("[Sound]\r\nEcho=1\r\n".utf8).write(to: file(ref))
        _ = try await test.runner.launch(game: ref.game, in: ref.bottle)
        #expect(try store.gameSettings(recipe(ref), in: ref.bottle).values == ["Sound/Echo": "1"])
        try await test.runner.stop(ref.bottle)
    }

    /// Wine's server stays for a few seconds after a program ends, so someone who runs
    /// a settings tool and then plays would otherwise get the game's own defaults.
    @Test func recommendedSettingsWhileSomethingElseRuns() async throws {
        let ref = try await addGame()
        _ = try await test.runner.launch(LaunchRequest(program: test.program("tools/tool.exe")), in: ref.bottle)
        _ = try await test.runner.launch(game: ref.game, in: ref.bottle)
        #expect(try store.gameSettings(recipe(ref), in: ref.bottle).values == ["Sound/Echo": "0"])
        // The game runs now and may be about to write the file itself.
        try FileManager.default.removeItem(at: file(ref))
        _ = try await test.runner.launch(game: ref.game, in: ref.bottle)
        #expect(try !store.gameSettings(recipe(ref), in: ref.bottle).fileExists)
        try await test.runner.stop(ref.bottle)
    }

    @Test func changeASetting() async throws {
        let ref = try await addGame(), recipe = try recipe(ref)
        let echo = try #require(recipe.setting(named: "echo")), detail = try #require(recipe.setting(named: "video/detail"))
        #expect(echo.isSwitch && !detail.isSwitch && recipe.setting(named: "nothing") == nil)
        try await store.setGameSetting(detail, of: recipe, to: "2", in: ref.bottle)
        try await store.setGameSetting(echo, of: recipe, to: "1", in: ref.bottle)
        #expect(try store.gameSettings(recipe, in: ref.bottle) == GameSettingValues(fileExists: true, values: ["Sound/Echo": "1", "Video/Detail": "2"]))
        await #expect(throws: CoreError.self) { try await store.setGameSetting(echo, of: recipe, to: "1\r\n[X]", in: ref.bottle) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: file(ref).deletingLastPathComponent().path) == ["orbit.cfg"])

        _ = try await test.runner.launch(LaunchRequest(store.game(ref.game, in: ref.bottle)), in: ref.bottle)
        await #expect(throws: CoreError.self) { try await store.setGameSetting(echo, of: recipe, to: "0", in: ref.bottle) }
        try await test.runner.stop(ref.bottle)
        #expect(try store.gameSettings(recipe, in: ref.bottle).values["Sound/Echo"] == "1")
    }

    /// A program in the bottle can put anything where the file should be.
    @Test func linksAreNotFollowed() async throws {
        let ref = try await addGame(), recipe = try recipe(ref), echo = recipe.settings[0], files = FileManager.default
        let mine = try test.directory.file("mine/orbit.cfg", Data("[Sound]\nEcho=1\n".utf8))
        let folder = file(ref).deletingLastPathComponent()

        // The folder is a link.
        try files.createSymbolicLink(at: folder, withDestinationURL: mine.deletingLastPathComponent())
        #expect(throws: CoreError.self) { try store.gameSettings(recipe, in: ref.bottle) }
        await #expect(throws: CoreError.self) { try await store.setGameSetting(echo, of: recipe, to: "0", in: ref.bottle) }
        // The game still starts.
        _ = try await test.runner.launch(game: ref.game, in: ref.bottle)
        try await test.runner.stop(ref.bottle)
        try files.removeItem(at: folder)

        // The file is a link.
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try files.createSymbolicLink(at: file(ref), withDestinationURL: mine)
        #expect(throws: CoreError.self) { try store.gameSettings(recipe, in: ref.bottle) }
        await #expect(throws: CoreError.self) { try await store.setGameSetting(echo, of: recipe, to: "0", in: ref.bottle) }
        try files.removeItem(at: file(ref))

        // A pipe would make a careless reader wait forever.
        #expect(mkfifo(file(ref).path, 0o600) == 0)
        #expect(throws: CoreError.self) { try store.gameSettings(recipe, in: ref.bottle) }
        #expect(try String(contentsOf: mine, encoding: .utf8) == "[Sound]\nEcho=1\n")
    }

    // MARK: Recipes

    @Test func wrongRecipes() throws {
        _ = try GameRecipe(data: Data(Self.recipe.utf8))
        for (good, bad) in [("Documents/Tiny Orbit/", "../"), ("Documents/Tiny Orbit/", "/"), ("Documents/", "Documents//"), (#""version": 1"#, #""version": 2"#),
                            (#""recommended": "0""#, #""recommended": "5""#), (#""value": "1", "label": "On""#, #""value": "1\n[X]", "label": "On""#), (#"["orbit.exe"]"#, "[]")] {
            #expect(Self.recipe.contains(good))
            #expect(throws: CoreError.self, "\(bad)") { try GameRecipe(data: Data(Self.recipe.replacing(good, with: bad).utf8)) }
        }
    }

    /// The ones in the repo.
    @Test func ourRecipes() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../recipes").standardizedFileURL
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).map { $0.appending(path: "game.json") }.filter { FileManager.default.fileExists(atPath: $0.path) }
        for file in files { _ = try GameRecipe(data: Data(contentsOf: file)) }
        let mostWanted = try #require(RecipeStore(directory: folder).recipe(for: Game(name: "Most Wanted", program: #"C:\Games\MW\nfs13.exe"#)))
        #expect(mostWanted.setting(named: "Reverb")?.recommended == "0")
        #expect(mostWanted.setting(named: "FrameLatency")?.recommended == "3")
    }
}
