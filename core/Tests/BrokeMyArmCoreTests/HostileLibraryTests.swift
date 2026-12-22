@testable import BrokeMyArmCore
import BrokeMyArmTestSupport
import Foundation
import Testing

/// Programs in a bottle can write whatever they like in a launcher's files, and the app
/// reads them once a second. So nothing in them may take long, or come out as it is.
struct HostileLibraryTests {
    private let directory = TemporaryDirectory()
    private static let steam = LauncherRecipe.Library(format: .steam, folder: #"C:\Steam"#)
    private static let registry = LauncherRecipe.Library(format: .registry, registry: .init(
        key: #"HKEY_LOCAL_MACHINE\Software\X"#, folder: "path", name: "name", id: nil, partOf: nil, state: nil))

    private func read(_ library: LauncherRecipe.Library, _ file: String, _ text: String) throws -> LauncherLibrary {
        try FileManager.default.createDirectory(at: directory.path("p/drive_c"), withIntermediateDirectories: true)
        try directory.file("p/" + file, Data(text.utf8))
        return try LauncherLibraryReader(library: library, driveC: directory.path("p/drive_c")).read()
    }
    private func folders(_ paths: some Sequence<String>) throws -> LauncherLibrary {
        try read(Self.steam, "drive_c/Steam/steamapps/libraryfolders.vdf", "\"libraryfolders\" {" + paths.enumerated().map { "\"\($0)\" \"\($1)\"\n" }.joined() + "}")
    }

    // Each of these took minutes, or didn't end.
    @Test(.timeLimit(.minutes(1))) func manyFolders() throws {
        #expect(try folders((0..<100_000).lazy.map { #"C:\\\#($0)"# }).folders.count == 1000)
    }

    @Test(.timeLimit(.minutes(1))) func manyFoldersInTheRegistry() throws {
        let text = (0..<5000).map { "[Software\\\\X\\\\\($0)] 1\n\"path\"=\"Q:\\\\\($0)\\\\game\"\n\n" }.joined()
        #expect(try read(Self.registry, "system.reg", text).missingFolders.count == 1000)
    }

    @Test(.timeLimit(.minutes(1))) func manyBackslashes() throws {
        let path = "C:" + String(repeating: #"\\"#, count: 1_000_000) + "x"
        #expect(try folders([path]).folders == [#"C:\Steam"#])
        #expect(try read(Self.registry, "system.reg", "[Software\\\\X\\\\1] 1\n\"path\"=\"\(path)\"\n") == LauncherLibrary())
    }

    /// They are shown in the app and printed by `bma`, in a terminal.
    @Test func oddPaths() throws {
        #expect(try folders(["Q:\\\\\u{1B}[2J", "Q:\\\\" + String(repeating: "x", count: 2000), #"q:\\Games\\"#, "Q:/games"]).folders == [#"C:\Steam"#, #"q:\Games\"#])
    }

    @Test func oddNames() throws {
        for (id, name) in [("1", "se\u{202E}cr\u{200B}et"), ("2", "a" + String(repeating: "\u{301}", count: 100_000)), ("3", String(repeating: "\u{1100}", count: 100_000))] {
            try directory.file("p/drive_c/Steam/steamapps/appmanifest_\(id).acf", Data(#""AppState" { "appid" "\#(id)" "name" "\#(name)" "installdir" "g" "StateFlags" "4" }"#.utf8))
        }
        let names = Dictionary(uniqueKeysWithValues: try folders([]).games.map { ($0.id, $0.name) })
        #expect(names["1"] == "secret" && names.count == 3)
        #expect(names.values.allSatisfy { $0.unicodeScalars.count < 1000 })
    }

    @Test func accentsCantFillAQuestion() {
        let marks = String(repeating: "\u{301}", count: 5000)
        #expect(!Approval.fits(title: "Run a" + marks + "?", message: ""))
        #expect(!Approval.fits(title: "", message: "a" + marks))
        // A pile of them would cover the lines above.
        #expect(PlainText.visible("a" + marks.prefix(50)).contains("<U+301>"))
        #expect(PlainText.visible("Pokémon e\u{301}") == "Pokémon e\u{301}")
        #expect(PlainText.clean("a" + marks, limit: 10).unicodeScalars.count < 100)
    }
}
