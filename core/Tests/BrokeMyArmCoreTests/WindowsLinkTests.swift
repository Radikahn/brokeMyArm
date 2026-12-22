import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport

/// Links as Wine keeps them on the disk: an empty folder `NAME?` with an attribute.
struct WindowsLinkTests {
    let test: TestWorkspace
    private var c: URL { test.directory.path("c") }
    private var d: URL { test.directory.path("d") }

    init() throws {
        test = try TestWorkspace()
        for folder in ["c/Apps/13.0/Main", "d/More/Sub"] {
            try test.directory.file(folder + "/app.exe", PEBuilder().build())
        }
    }

    private func bytes(_ number: Int, _ size: Int) -> [UInt8] { (0..<size).map { UInt8(truncatingIfNeeded: number >> (8 * $0)) } }
    /// What Windows keeps for a link: the target for itself, and then the one it shows.
    private func data(_ target: String, junction: Bool = false) -> [UInt8] {
        let name = target.utf16.flatMap { bytes(Int($0), 2) }
        let names = bytes(0, 2) + bytes(name.count, 2) + bytes(name.count, 2) + bytes(name.count, 2)
        let rest = names + (junction ? [] : bytes(target.hasPrefix("\\") ? 0 : 1, 4)) + name + name
        return bytes(junction ? 0xA000_0003 : 0xA000_000C, 4) + bytes(rest.count, 2) + bytes(0, 2) + rest
    }
    private func link(_ path: String, to target: String, junction: Bool = false) throws {
        let place = test.directory.path(path + "?")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let data = data(target, junction: junction)
        #expect(setxattr(place.path, WindowsLink.attribute, data, data.count, 0, 0) == 0)
    }
    private func follow(_ path: String) -> String { WindowsLink.follow(path) { ["C": c.path, "D": d.path][$0] } }

    @Test func folderOfTheNewestVersion() throws {
        try link("c/Apps/Main", to: #"13.0\Main"#)
        #expect(follow(#"C:\Apps\Main\app.exe"#) == #"C:\Apps\13.0\Main\app.exe"#)
        #expect(follow(#"c:/Apps/Main"#) == #"C:\Apps\13.0\Main"#)
        // Nothing to follow, so the path stays as it was written.
        for path in [#"c:\Apps/13.0\Main\app.exe"#, #"C:\Apps\None\app.exe"#, #"E:\x"#, "relative", "/Users/me/x.exe", #"C:\"#] { #expect(follow(path) == path) }
    }

    @Test func linksToOtherPlaces() throws {
        try link("c/Apps/Disk", to: #"\??\d:\More\"#, junction: true)
        try link("c/Apps/Up", to: #"..\..\..\Apps\.\13.0"#)
        try link("c/Apps/Root", to: #"\Apps\Up"#)
        try link("d/More/Back", to: #"\??\C:\Apps\Root\Main"#)
        #expect(follow(#"C:\Apps\Disk\Sub\app.exe"#) == #"D:\More\Sub\app.exe"#)
        #expect(follow(#"C:\Apps\Up\Main\app.exe"#) == #"C:\Apps\13.0\Main\app.exe"#)
        #expect(follow(#"C:\Apps\Disk\Back\app.exe"#) == #"C:\Apps\13.0\Main\app.exe"#)
    }

    /// A program in the bottle can write anything there.
    @Test func linksThatLeadNowhere() throws {
        try link("c/Apps/Loop", to: "Loop")
        try link("c/Apps/Ping", to: #"Pong\a"#)
        try link("c/Apps/Pong", to: #"Ping\b"#)
        try link("c/Apps/Gone", to: #"\??\E:\Games"#)
        try link("c/Apps/Network", to: #"\??\UNC\server\share"#)
        for name in ["Loop", "Ping", "Gone", "Network"] { #expect(follow(#"C:\Apps\\#(name)\app.exe"#) == #"C:\Apps\\#(name)\app.exe"#) }
        let good = data(#"13.0\Main"#)
        #expect(WindowsLink.target(in: good) == #"13.0\Main"#)
        #expect(WindowsLink.target(in: data("a\nb")) == nil && WindowsLink.target(in: data("")) == nil)
        for size in 0..<(20 + 18) { #expect(WindowsLink.target(in: Array(good[..<size])) == nil) }
        #expect(WindowsLink.target(in: [0x1D, 0, 0, 0xA0] + good[4...]) == nil)
    }

    /// The EA app's programs are behind such a link, and Windows says where they really are.
    @Test func programsBehindALink() async throws {
        let paths = test.bottles.paths(try await test.bottles.create(name: "Links", sandbox: .off).id), folder = paths.driveC.appending(path: "Apps")
        try FileManager.default.copyItem(at: c.appending(path: "Apps"), to: folder)
        let place = folder.appending(path: "Main?"), data = data(#"13.0\Main"#), secret = try test.directory.file("secret/app.exe", PEBuilder().build())
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: false)
        #expect(setxattr(place.path, WindowsLink.attribute, data, data.count, 0, 0) == 0)
        let program = #"C:\Apps\Main\app.exe"#, real = folder.appending(path: "13.0/Main/app.exe")
        #expect(try LaunchPlan.locate(program, paths: paths, folders: []).path.hasSuffix("/Apps/13.0/Main/app.exe"))
        #expect(paths.macURL(windowsPath: program)?.path == real.path)
        let identity = try #require(paths.fileIdentity(windowsPath: program))
        #expect(identity == paths.fileIdentity(windowsPath: #"c:\Apps\13.0\Main\APP.exe"#))
        // As with any path, it mustn't lead out of the bottle by a link of the Mac's.
        try FileManager.default.removeItem(at: folder.appending(path: "13.0/Main"))
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "13.0/Main"), withDestinationURL: secret.deletingLastPathComponent())
        #expect(throws: CoreError.self) { try LaunchPlan.locate(program, paths: paths, folders: []) }
    }
}
