import Foundation

/// Fast sync (msync): the threads of Windows programs wait for and wake each other
/// without asking Wine's server each time. See engine/README.md.

extension Engine {
    public var hasFastSync: Bool { manifest?.features?.contains("fast-sync") == true }

    public static let noFastSync = "This engine doesn't have fast sync. Use a newer engine."
}

extension BottleSettings {
    /// Nil unless someone turned it off, so that other bottles stay readable by an app
    /// that doesn't know this setting. Counts only with an engine that has fast sync.
    public var usesFastSync: Bool {
        get { fastSync ?? true }
        set { fastSync = newValue ? nil : false }
    }

    /// Wine's server reads it when it starts.
    public static let fastSyncNextStart = "Something is running in this bottle. The change counts when everything in it has been quit and started again."
}

extension WineSupport {
    /// The setting decides, also over a WINEMSYNC among the bottle's variables. Every
    /// program of a bottle gets the same, because whichever starts Wine's server decides.
    static func setFastSync(_ isOn: Bool, engine: Engine, in environment: inout [String: String]) {
        guard engine.hasFastSync else { return }
        environment["WINEMSYNC"] = isOn ? nil : "0"
    }
}
