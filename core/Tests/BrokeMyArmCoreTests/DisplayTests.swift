import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport
@testable import LogWriting

struct DisplayTests {
    private func window(_ pid: Int32, layer: Int = 0, x: Double = 0, width: Double = 800, height: Double = 800) -> DisplayKeeper.Window {
        .init(pid: pid, layer: layer, bounds: CGRect(x: x, y: 0, width: width, height: height))
    }

    /// 1 is a game, 2 a launcher, and everything else belongs to other apps.
    private func gameInFront(_ windows: DisplayKeeper.Window...) -> Int32? {
        DisplayKeeper.gameInFront(windows) { [1: true, 2: false][$0] }?.pid
    }

    @Test func onlyTheProgramInFrontCounts() {
        #expect(gameInFront(window(1), window(3)) == 1)
        #expect(gameInFront(window(3), window(1)) == nil)
        #expect(gameInFront(window(2), window(1)) == nil)
        #expect(gameInFront() == nil)
    }

    @Test func whatMacOSShowsAboveDoesNotCount() {
        #expect(gameInFront(window(9, layer: 25), window(8, width: 30, height: 30), window(1), window(3)) == 1)
        #expect(gameInFront(window(1, layer: 1000), window(3)) == 1)
    }

    /// Without a controller, a window has to cover a whole display.
    @Test func fullScreenIsOnAnyDisplay() {
        let displays = [CGRect(x: 0, y: 0, width: 1920, height: 1080), CGRect(x: -1280, y: 0, width: 1280, height: 720)]
        #expect(DisplayKeeper.covers(window(1, width: 1920, height: 1080), displays: displays))
        #expect(DisplayKeeper.covers(window(1, x: -1280, width: 1280, height: 720), displays: displays))
        #expect(!DisplayKeeper.covers(window(1, width: 1920, height: 1050), displays: displays))
        #expect(!DisplayKeeper.covers(window(1, width: 1280, height: 720), displays: displays))
    }

    /// What is connected differs, so this only shows that macOS can be asked.
    @Test func asksForInputDevices() {
        #expect(!DisplayKeeper.hasDevice(usage: 0))
    }

    @Test func findsTheProgramAmongTheArguments() {
        #expect(DisplayKeeper.name(ofProgram: ["/engine/bin/wine", "/engine/lib/wine/x86_64-unix/wine", #"C:\Program Files\Moon\MoonBase.exe"#, "-x"]) == "moonbase.exe")
        #expect(DisplayKeeper.name(ofProgram: ["/engine/bin/wine", "/Games/x.exe"]) == "x.exe")
        #expect(DisplayKeeper.name(ofProgram: []) == nil)
    }
}
