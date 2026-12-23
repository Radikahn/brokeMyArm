import Foundation

/// The last measurement of each game, so that the app and assistants can say how it
/// ran. It's kept beside the bottle's settings, out of a sandboxed program's reach.
extension BottleStore {
    private static let speedFile = "speed.json"
    private static let speedLimit = 1 << 20

    /// Nil if the game was never measured, or the file can't be read.
    public func speedReport(of target: SpeedRecorder.Target, in id: Bottle.ID) -> SpeedReport? {
        speedReports(in: paths(id))[target.key]
    }

    /// Replaces what was kept of this game.
    public func saveSpeedReport(_ report: SpeedReport, of target: SpeedRecorder.Target, in id: Bottle.ID) async throws {
        let (handle, lock) = try await lock(id)
        defer { lock.release() }
        var reports = speedReports(in: paths(id))
        reports[target.key] = report
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try handle.replaceFile(Self.speedFile, with: encoder.encode(reports))
    }

    private func speedReports(in paths: BottlePaths) -> [String: SpeedReport] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let folder = try? DirectoryHandle.open(paths.directory.path), let data = try? folder.read(Self.speedFile, limit: Self.speedLimit),
              let reports = try? decoder.decode([String: SpeedReport].self, from: data) else { return [:] }
        return reports
    }
}

extension SpeedRecorder.Target {
    var key: String {
        switch self {
        case .game(let id): id.uuidString
        case .launcherGame(let id): "launcher:\(id)"
        }
    }
}
