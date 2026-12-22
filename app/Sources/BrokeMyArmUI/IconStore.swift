import AppKit
import BrokeMyArmCore

/// Icons from Windows programs. Views ask for one while they draw, and are drawn again
/// once it has been read: the disk may be slow, asleep or gone.
@MainActor @Observable
public final class IconStore {
    private var icons: [String: NSImage] = [:]
    @ObservationIgnored private var notes: [String: Note] = [:]
    // One at a time each, so that many games don't keep every thread waiting for a disk.
    @ObservationIgnored private let programs = IconReader()
    @ObservationIgnored private let games = IconReader()

    private struct Note {
        /// What the icon was read from: another version may have another icon.
        var version: String?
        var nextLook = ContinuousClock.now
        var isLooking = false
    }

    /// The icon of a program. Nil if it has none, or while it's being read.
    public func icon(for url: URL?) -> NSImage? {
        guard let url else { return nil }
        let reader = programs
        look(url.path) { try await reader.icon(of: url, unless: $0) }
        return icons[url.path]
    }

    /// The icon of a launcher's program.
    func icon(for status: LauncherStatus) -> NSImage? { icon(for: status.program.flatMap { status.bottle.macURL(windowsPath: $0) }) }

    /// The icon of a launcher's game, from the program in its folder that looks most
    /// like the game.
    func icon(for game: LauncherGame, in status: LauncherStatus) -> NSImage? {
        let key = "\(status.id) \(game.id)"
        // Half a game could give the wrong answer.
        if game.isInstalled && game.download == nil {
            let version = "\(game.folder) \(game.size ?? 0)", reader = games
            if notes[key]?.version != version {
                look(key) { _ in
                    let icon = try await reader.icon(of: game, in: status)
                    // Without one, look again later. The EA app lists games before they're complete.
                    return (icon, icon == nil ? "" : version)
                }
            }
        }
        return icons[key]
    }

    /// Reads an icon in the background, unless that was done a moment ago. If it can't
    /// be read, the one from before stays: its disk may only be disconnected.
    private func look(_ key: String, _ read: @escaping @Sendable (_ known: String?) async throws -> (icon: NSImage?, version: String)?) {
        var note = notes[key] ?? Note()
        guard !note.isLooking, note.nextLook <= .now else { return }
        note.isLooking = true
        notes[key] = note
        Task {
            var delay = Duration.seconds(60)
            do {
                if let found = try await read(note.version) {
                    note.version = found.version
                    if icons[key] !== found.icon { icons[key] = found.icon }
                }
            } catch {
                delay = .seconds(5)
            }
            note.isLooking = false
            note.nextLook = .now + delay
            notes[key] = note
        }
    }

    nonisolated static func icon(of program: WindowsProgram) -> NSImage? {
        if let data = ProgramResources(of: program).icon, let image = NSImage(data: data), image.isValid { return image }
        // Some old games keep it in a file of its own.
        let folder = program.url.deletingLastPathComponent()
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.lowercased().hasSuffix(".ico") }.sorted()
        guard let name = files.first else { return nil }
        let file = folder.appending(path: name)
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true, (values.fileSize ?? .max) < 4 << 20 else { return nil }
        return NSImage(contentsOf: file)
    }
}

/// Reads one icon after the other, away from the main thread.
private actor IconReader {
    /// Nil if the file hasn't changed since the known version.
    func icon(of url: URL, unless known: String?) throws -> (icon: NSImage?, version: String)? {
        let changed = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        let version = "\(changed?.timeIntervalSince1970 ?? 0)"
        return version == known ? nil : ((try? WindowsProgram(url: url)).flatMap(IconStore.icon), version)
    }

    func icon(of game: LauncherGame, in status: LauncherStatus) throws -> NSImage? {
        try status.likelyPrograms(of: game).lazy.compactMap(IconStore.icon).first
    }
}
