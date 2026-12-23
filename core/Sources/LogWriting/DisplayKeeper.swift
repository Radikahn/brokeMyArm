import CoreGraphics
import Darwin
import Dispatch
import IOKit.pwr_mgt

/// Keeps the display on while a game is in front. macOS counts keys and the mouse as
/// activity, but not a game controller, so the display would go dark during a game.
///
/// A program counts as a game if a controller is connected or its window covers a whole
/// display. A settings window that someone leaves open doesn't keep the display on. Neither
/// does a game in a small window without a controller, but that one is played with keys.
/// Wireless controllers turn themselves off after a while, and then this ends too.
///
/// `bma-log` does this, because it runs beside every program, however it was started, and
/// outside the sandbox, where programs may not ask for it. It looks twice a minute, which
/// is enough: the shortest time that macOS offers is one minute.
public final class DisplayKeeper: @unchecked Sendable { // Only its own queue uses it.
    /// A window on the screen, as macOS lists them.
    struct Window: Equatable {
        var pid: Int32
        /// 0 for normal windows. The menu bar, the Dock and full screen are above.
        var layer: Int
        var bounds: CGRect
    }

    private static let interval = 30
    private let engine: String
    private let except: Set<String>
    private let timer: any DispatchSourceTimer
    private var assertion = IOPMAssertionID(kIOPMNullAssertionID)

    /// - Parameters:
    ///   - engine: The folder of the engine that runs the games.
    ///   - except: File names of programs that aren't games, such as a launcher's.
    public init(engine: String, except: [String]) {
        self.engine = engine.hasSuffix("/") ? engine : engine + "/"
        self.except = Set(except.map { $0.lowercased() })
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "display", qos: .utility))
    }

    public func start() {
        timer.schedule(deadline: .now() + .seconds(5), repeating: .seconds(Self.interval), leeway: .seconds(5))
        timer.setEventHandler { [self] in update(isGameInFront: !Self.isLocked && isGameInFront) }
        timer.resume()
    }

    private func update(isGameInFront: Bool) {
        let old = assertion
        assertion = IOPMAssertionID(kIOPMNullAssertionID)
        if isGameInFront {
            // Ends by itself, should this process hang. The new one starts before the old one ends.
            let made = IOPMAssertionCreateWithDescription(
                kIOPMAssertPreventUserIdleDisplaySleep as CFString, "BrokeMyArm: a game is in front" as CFString, nil, nil, nil,
                CFTimeInterval(Self.interval * 3), kIOPMAssertionTimeoutActionRelease as CFString, &assertion)
            if made != kIOReturnSuccess { assertion = IOPMAssertionID(kIOPMNullAssertionID) }
        }
        if old != kIOPMNullAssertionID { IOPMAssertionRelease(old) }
    }

    private var isGameInFront: Bool {
        guard let window = Self.gameInFront(Self.windows(), isGame: isGame) else { return false }
        return Self.covers(window, displays: Self.displays()) || Self.hasController
    }

    /// The window of the program in front, if that is one of ours and not a launcher's.
    /// - Parameter windows: From front to back.
    static func gameInFront(_ windows: [Window], isGame: (Int32) -> Bool?) -> Window? {
        for window in windows where window.bounds.width >= 200 && window.bounds.height >= 200 {
            // A game in full screen can be on any layer. Those of macOS itself don't count.
            if let answer = isGame(window.pid) { return answer ? window : nil }
            if window.layer == 0 { return nil }
        }
        return nil
    }

    static func covers(_ window: Window, displays: [CGRect]) -> Bool { displays.contains { window.bounds.contains($0) } }

    // MARK: Asking macOS

    /// Nil if it isn't a Windows program of ours.
    private func isGame(_ pid: Int32) -> Bool? {
        let path = withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4 * Int(MAXPATHLEN)) {
            proc_pidpath(pid, $0.baseAddress!, UInt32($0.count)) > 0 ? String(cString: $0.baseAddress!) : ""
        }
        guard path.hasPrefix(engine) else { return nil }
        return !Self.name(ofProgram: Self.arguments(pid)).map(except.contains, or: false)
    }

    /// The first argument that isn't Wine itself, such as `C:\Games\X\x.exe`.
    static func name(ofProgram arguments: [String]) -> String? {
        arguments.first { !["wine", "wine64", "wine-preloader", "wine64-preloader"].contains($0.split(separator: "/").last ?? "") }?
            .split { $0 == "\\" || $0 == "/" }.last?.lowercased()
    }

    /// The path of the executable and the first arguments.
    private static func arguments(_ pid: Int32) -> [String] {
        var name = [CTL_KERN, KERN_PROCARGS2, pid], length = 0
        guard sysctl(&name, 3, nil, &length, nil, 0) == 0, length > 4 else { return [] }
        var data = [UInt8](repeating: 0, count: length)
        guard sysctl(&name, 3, &data, &length, nil, 0) == 0, length > 4 else { return [] }
        return data[4..<length].split(separator: 0, maxSplits: 8).prefix(8).map { String(decoding: $0, as: UTF8.self) }
    }

    private static var isLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() else { return true }
        return number(session, "CGSSessionScreenIsLocked" as CFString) != 0
    }

    private static func windows() -> [Window] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) else { return [] }
        return (0..<CFArrayGetCount(list)).compactMap { index in
            let window = unsafeBitCast(CFArrayGetValueAtIndex(list, index), to: CFDictionary.self)
            var bounds = CGRect.zero
            guard let value = value(window, kCGWindowBounds), CGRectMakeWithDictionaryRepresentation(unsafeBitCast(value, to: CFDictionary.self), &bounds) else { return nil }
            return Window(pid: Int32(number(window, kCGWindowOwnerPID)), layer: number(window, kCGWindowLayer), bounds: bounds)
        }
    }

    private static func displays() -> [CGRect] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map(CGDisplayBounds)
    }

    /// A joystick (4) or gamepad (5). Wine finds them for the games in the same list.
    private static var hasController: Bool { hasDevice(usage: 4) || hasDevice(usage: 5) }

    /// Whether macOS lists an input device of this kind. This only reads the list. It doesn't
    /// open the device, which could need a permission.
    static func hasDevice(usage: Int) -> Bool {
        guard let wanted = IOServiceMatching("IOHIDDevice") else { return false }
        set(wanted, "PrimaryUsagePage" as CFString, 1)
        set(wanted, "PrimaryUsage" as CFString, usage)
        // This takes over the reference to `wanted`.
        let device = IOServiceGetMatchingService(kIOMainPortDefault, wanted)
        if device != 0 { IOObjectRelease(device) }
        return device != 0
    }

    private static func set(_ dictionary: CFMutableDictionary, _ key: CFString, _ value: Int) {
        var value = value
        guard let number = CFNumberCreate(nil, .sInt64Type, &value) else { return }
        withExtendedLifetime((key, number)) {
            CFDictionarySetValue(dictionary, Unmanaged.passUnretained(key).toOpaque(), Unmanaged.passUnretained(number).toOpaque())
        }
    }

    private static func value(_ dictionary: CFDictionary, _ key: CFString) -> UnsafeRawPointer? {
        CFDictionaryGetValue(dictionary, Unmanaged.passUnretained(key).toOpaque())
    }

    /// 0 if it isn't there. Works for true and false too.
    private static func number(_ dictionary: CFDictionary, _ key: CFString) -> Int {
        guard let value = value(dictionary, key) else { return 0 }
        let object = unsafeBitCast(value, to: CFTypeRef.self)
        if CFGetTypeID(object) == CFBooleanGetTypeID() { return CFBooleanGetValue(unsafeBitCast(value, to: CFBoolean.self)) ? 1 : 0 }
        var result = 0
        return CFGetTypeID(object) == CFNumberGetTypeID() && CFNumberGetValue(unsafeBitCast(value, to: CFNumber.self), .sInt64Type, &result) ? result : 0
    }
}

private extension Optional {
    func map<T>(_ body: (Wrapped) -> T, or other: T) -> T { map(body) ?? other }
}
