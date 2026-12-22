import AppKit
import BrokeMyArmCore

/// Icons from Windows programs, read once for each version of a file.
@MainActor
public final class IconStore {
    private struct Key: Hashable { let path: String, modified: Date }
    private var icons: [Key: NSImage?] = [:]

    public func icon(for url: URL?) -> NSImage? {
        guard let url else { return nil }
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast
        let key = Key(path: url.path, modified: modified)
        if let known = icons[key] { return known }
        let icon = (try? WindowsProgram(url: url)).flatMap(Self.icon)
        icons[key] = .some(icon)
        return icon
    }

    static func icon(of program: WindowsProgram) -> NSImage? {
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
