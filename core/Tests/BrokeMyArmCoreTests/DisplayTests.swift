import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport
@testable import LogWriting

struct DisplayTests {
    private func window(_ pid: Int32, layer: Int = 0, size: Double = 800) -> DisplayKeeper.Window {
        .init(pid: pid, layer: layer, width: size, height: size)
    }

    /// 1 is a game, 2 a launcher, and everything else belongs to other apps.
    private func isGameInFront(_ windows: DisplayKeeper.Window...) -> Bool {
        DisplayKeeper.isGameInFront(windows) { [1: true, 2: false][$0] }
    }

    @Test func onlyTheProgramInFrontCounts() {
        #expect(isGameInFront(window(1), window(3)))
        #expect(!isGameInFront(window(3), window(1)))
        #expect(!isGameInFront(window(2), window(1)))
        #expect(!isGameInFront())
    }

    @Test func whatMacOSShowsAboveDoesNotCount() {
        #expect(isGameInFront(window(9, layer: 25), window(8, size: 30), window(1), window(3)))
        #expect(isGameInFront(window(1, layer: 1000), window(3)))
    }

    @Test func findsTheProgramAmongTheArguments() {
        #expect(DisplayKeeper.name(ofProgram: ["/engine/bin/wine", "/engine/lib/wine/x86_64-unix/wine", #"C:\Program Files\Moon\MoonBase.exe"#, "-x"]) == "moonbase.exe")
        #expect(DisplayKeeper.name(ofProgram: ["/engine/bin/wine", "/Games/x.exe"]) == "x.exe")
        #expect(DisplayKeeper.name(ofProgram: []) == nil)
    }
}
