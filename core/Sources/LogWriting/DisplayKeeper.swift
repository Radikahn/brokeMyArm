import CoreGraphics
import Darwin
import Dispatch
import IOKit.pwr_mgt

/// Keeps the display on while a game is in front. macOS counts keys and the mouse as
/// activity, but not a game controller, so the display would go dark during a game.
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
        var width: Double, height: Double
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
        timer.setEventHandler { [self] in update(isGameInFront: !Self.isLocked && Self.isGameInFront(Self.windows(), isGame: isGame)) }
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

    /// - Parameter windows: From front to back.
    static func isGameInFront(_ windows: [Window], isGame: (Int32) -> Bool?) -> Bool {
        for window in windows where window.width >= 200 && window.height >= 200 {
            // A game in full screen can be on any layer. Those of macOS itself don't count.
            if let answer = isGame(window.pid) { return answer }
            if window.layer == 0 { return false }
        }
        return false
    }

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
            return Window(pid: Int32(number(window, kCGWindowOwnerPID)), layer: number(window, kCGWindowLayer), width: bounds.width, height: bounds.height)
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
