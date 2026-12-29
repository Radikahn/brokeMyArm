import Foundation

/// An installer that ran, or still runs, in a bottle that has no game yet. It stays
/// in the bottle's settings until someone picks the program to play, so it survives
/// the end of the app.
public struct Installation: Codable, Hashable, Sendable {
    /// The installer: a path on the Mac, or a Windows path if it was copied into the bottle.
    public var installer: String
    /// Programs that appeared after this were installed.
    public var started: Date
}

/// An installer to run in a bottle of its own.
public struct NewInstallation: Sendable {
    public var name: String
    /// A `.exe` or `.msi` file.
    public var installer: URL
    /// Nil for the best one we have.
    public var engine: String?
    /// What the installer and everything it installs can reach, which is the person's
    /// choice. Launchers need the internet.
    public var sandbox: SandboxLevel
    /// Set if the installer is a game launcher's.
    public var launcher: LauncherRecipe?
    /// A folder on the Mac that the new bottle sees as a drive, to install into.
    public var folder: URL?

    public init(name: String, installer: URL, engine: String? = nil, sandbox: SandboxLevel = .on, launcher: LauncherRecipe? = nil, folder: URL? = nil) {
        self.name = name
        self.installer = installer
        self.engine = engine
        self.sandbox = sandbox
        self.launcher = launcher
        self.folder = folder
    }

    public static func isPackage(_ file: URL) -> Bool { file.pathExtension.lowercased() == "msi" }

    /// A name for the game, from the installer's own details or its file name.
    public static func suggestedName(for installer: URL) -> String {
        var base = (installer.lastPathComponent as NSString).deletingPathExtension
        let product = (try? WindowsProgram(url: installer)).flatMap { ProgramResources(of: $0).productName }
        for name in [product, base].compactMap({ $0 }) {
            let words = ProgramNames.tidy(name).split(separator: " ").filter { word in
                let word = word.lowercased().trimmingCharacters(in: .punctuationCharacters)
                return !["setup", "install", "installer", "installation"].contains(word) && word.wholeMatch(of: /v?\d+(\.\d+)+/) == nil
            }
            let kept = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " -"))
            // "setup_tiny_orbit.exe" is about "Tiny Orbit".
            if !ProgramNames.isGeneric(kept) { return kept == kept.lowercased() ? kept.capitalized : kept }
        }
        // "setup.exe" says nothing, but its folder may.
        base = installer.deletingLastPathComponent().lastPathComponent
        return ProgramNames.isGeneric(base) || ["Downloads", "Desktop", "Documents"].contains(base) ? "New Game" : ProgramNames.tidy(base)
    }
}

/// A program that an installer put in a bottle.
public struct InstalledProgram: Identifiable, Hashable, Sendable {
    /// The name of its shortcut, or a guess.
    public let name: String
    /// Such as `C:\Program Files\Name\game.exe`.
    public let path: String
    /// From its shortcut.
    public let arguments: [String]
    /// Whether the installer made a shortcut to it.
    public let hasShortcut: Bool
    public let role: GameScan.Role
    public let program: WindowsProgram

    public var id: String { path }
}

extension ProgramRunner {
    /// Makes a bottle and starts an installer in it. Returns once it runs.
    /// If it can't be started, the bottle is deleted again.
    @concurrent
    public func install(_ new: NewInstallation, progress: @Sendable (BottleProgress) -> Void = { _ in }) async throws -> RunningProgram {
        try BottleSettings.validateName(new.name)
        if let launcher = new.launcher, new.sandbox < .withInternet { throw CoreError.invalidSetting(reason: "\(launcher.name) needs the internet, so it can't run in the sandbox without it") }
        let installer = try LaunchPlan.realPath(new.installer.path)
        let program = NewInstallation.isPackage(installer) ? nil : try WindowsProgram(url: installer)
        let engine = try store.engines.engine(new.engine ?? program.flatMap { store.engines.recommended(for: $0)?.id })

        // A sandboxed program sees the folder it's in, which mustn't be Downloads or
        // the like. So an installer that sits there is copied into the bottle.
        let files = new.sandbox.isSandboxed && PersonalFolders(home: personalHome).holdsPersonalFiles(installer.deletingLastPathComponent()) ? try Self.parts(of: installer) : []
        let size = files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        let estimate = CopyEstimate(from: installer, size: size, to: store.directory)
        guard estimate.fits else { throw CoreError.notEnoughSpace(needed: estimate.needed, available: estimate.available) }

        var settings = BottleSettings(name: try store.freeBottleName(for: new.name), engine: engine.id)
        settings.sandboxLevel = new.sandbox
        settings.launcher = new.launcher.map { BottleLauncher(recipe: $0.id) }
        // A launcher's games folder may be a new one that we suggested.
        if let folder = new.folder, new.launcher != nil { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        if let folder = new.folder { settings.folders = try store.drive(for: FolderRules.realFolder(folder), in: settings, except: nil).folders }
        settings.installation = Installation(installer: files.isEmpty ? installer.path : "C:\\\(Self.installerFolder)\\\(installer.lastPathComponent)", started: .now)
        let bottle = try await store.create(settings, engine: engine, progress: progress) { paths in
            guard !files.isEmpty else { return }
            // Nothing but Wine's own setup has run in here yet, so there are no links to fear.
            let folder = paths.driveC.appending(path: Self.installerFolder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            for file in files {
                progress(.copying())
                try FileCopy.copy(file.path, to: folder.appending(path: file.lastPathComponent).path, total: size) { progress(.copying($0)) }
            }
            FileCopy.makeWritable(folder.path)
        }
        do {
            try Task.checkCancellation()
            // Before the installer, because many start the launcher when they're done.
            try await setUpLauncher(in: bottle.id)
            _ = try await store.updateSettings(bottle.id) { $0.installation?.started = .now }
            return try await launchInstaller(in: bottle.id)
        } catch {
            _ = try? await stop(bottle.id)
            try? await store.delete(bottle.id)
            throw error
        }
    }

    /// Starts a bottle's installer again, for example after it failed.
    @concurrent
    public func launchInstaller(in id: Bottle.ID) async throws -> RunningProgram {
        let bottle = try store.bottle(id)
        guard let installation = bottle.settings.installation else { throw CoreError.invalidSetting(reason: "nothing is being installed in \"\(bottle.name)\"") }
        let file = try LaunchPlan.locate(installation.installer, paths: bottle.paths, folders: bottle.settings.folders)
        guard NewInstallation.isPackage(file) else { return try await launch(LaunchRequest(program: installation.installer, arguments: launcher(in: id)?.installer.arguments ?? []), in: id) }
        // Windows' own installer opens packages. Working in the package's folder also
        // lets the sandbox read it.
        return try await launch(LaunchRequest(program: #"C:\windows\system32\msiexec.exe"#, arguments: ["/i", bottle.windowsPath(file)],
                                              workingDirectory: file.deletingLastPathComponent()), in: id)
    }

    static let installerFolder = "BrokeMyArm Installer"

    /// An installer and the files that belong to it, such as `setup-1.bin` next to `setup.exe`.
    private static func parts(of installer: URL) throws -> [URL] {
        let base = (installer.lastPathComponent as NSString).deletingPathExtension.lowercased()
        let others = (try? FileManager.default.contentsOfDirectory(at: installer.deletingLastPathComponent(), includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])) ?? []
        let parts = others.filter { file in
            let name = file.lastPathComponent.lowercased()
            return name != installer.lastPathComponent.lowercased() && name.hasPrefix(base + "-") && ["bin", "cab", "dat"].contains(file.pathExtension.lowercased())
                && (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        return [installer] + parts
    }
}

extension BottleStore {
    /// The programs that an installer left in a bottle, the most likely game first.
    @concurrent
    public func installedPrograms(in id: Bottle.ID) async throws -> [InstalledProgram] {
        let bottle = try bottle(id)
        guard let installation = bottle.settings.installation else { return [] }
        try bottle.paths.checkFolders()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .attributeModificationDateKey, .fileSizeKey]
        var programs: [URL] = [], links: [URL] = [], count = 0
        // Only programs that are new, because a folder can be full of other games.
        let roots = [bottle.paths.driveC] + bottle.settings.folders.filter { $0.state.isUsable }.map(\.url)
        // This doesn't follow links, so it stays in the bottle and its folders.
        for root in roots {
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys))
            while let file = files?.nextObject() as? URL {
                count += 1
                if count % 256 == 0 { try Task.checkCancellation() }
                guard FolderRules.contains(root.path, file.path) else { continue }
                if root == roots[0], files?.level == 1, ["windows", Self.gamesFolder.lowercased(), ProgramRunner.installerFolder.lowercased()].contains(file.lastPathComponent.lowercased()) {
                    files?.skipDescendants()
                    continue
                }
                let type = file.pathExtension.lowercased()
                guard type == "exe" || type == "lnk", let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
                // Not the creation date: installers give files their old dates, and macOS
                // then moves the creation date back too. Nothing can set this one back.
                // Settings store whole seconds.
                guard let changed = values.attributeModificationDate, changed >= installation.started.addingTimeInterval(-1) else { continue }
                if type == "exe" { if programs.count < 500 { programs.append(file) } } else if links.count < 500 { links.append(file) }
            }
        }

        // Paths in Windows ignore case.
        var shortcuts: [String: (name: String, link: Shortcut)] = [:]
        for file in links.sorted(by: { $0.path < $1.path }) {
            guard let handle = try? FileHandle(forReadingFrom: file), let data = try? handle.read(upToCount: 1 << 16), let link = Shortcut(data) else { continue }
            let key = link.target.lowercased()
            if shortcuts[key] == nil { shortcuts[key] = ((file.lastPathComponent as NSString).deletingPathExtension, link) }
        }
        var found: [(program: InstalledProgram, score: Double)] = programs.compactMap { file in
            let root = roots.first { FolderRules.contains($0.path, file.path) } ?? roots[0]
            let folder = GameScan.gameFolder(of: file, personal: PersonalFolders(home: root))
            let relative = FolderRules.contains(root.path, folder.path) ? String(file.path.dropFirst(folder.path.count + 1)) : file.lastPathComponent
            guard let candidate = try? GameScan.candidate(file, relativePath: relative, folderName: folder.lastPathComponent) else { return nil }
            let path = bottle.windowsPath(file), shortcut = shortcuts[path.lowercased()]
            // A shortcut is how the game wants to be started, unless it's one to the uninstaller.
            let bonus = shortcut != nil && candidate.role != .support ? 60.0 : 0
            let program = InstalledProgram(name: shortcut.map { ProgramNames.tidy($0.name) } ?? GameScan.name(for: candidate, folder: folder), path: path,
                                           arguments: shortcut?.link.arguments ?? [], hasShortcut: shortcut != nil, role: candidate.role, program: candidate.program)
            return (program, candidate.score + bonus)
        }
        found.sort { ($0.score, $1.program.path) > ($1.score, $0.program.path) }
        return found.map(\.program)
    }

    /// Lists an installed program as the bottle's game, which ends the installation.
    @concurrent
    public func finishInstallation(_ id: Bottle.ID, with program: InstalledProgram, name: String? = nil) async throws -> GameRef {
        let (handle, lock) = try await lock(id)
        defer { lock.release() }
        let bottle = try bottle(id), file = program.program.url
        let root = bottle.settings.folders.first { $0.contains(file) }?.url ?? bottle.paths.driveC
        let folder = GameScan.gameFolder(of: file, personal: PersonalFolders(home: root))
        // A program at the top of a drive has no folder of its own.
        var game = Game(name: name ?? program.name, program: program.path, folder: folder.path == root.path ? nil : bottle.windowsPath(folder), arguments: program.arguments)
        game.installedFolder = game.folder
        try save(id) {
            $0.games.append(game)
            $0.installation = nil
        }
        // The copy of the installer isn't needed any more. It can be big.
        if !activity(id).isRunning, let driveC = try? handle.open("data").open("prefix").open("drive_c"), driveC.info(ProgramRunner.installerFolder) != nil {
            try? driveC.removeTree(ProgramRunner.installerFolder)
        }
        return GameRef(bottle: id, game: game.id)
    }
}

/// What a Windows shortcut (`.lnk`) starts. The format is in Microsoft's MS-SHLLINK.
struct Shortcut: Hashable {
    let target: String
    let arguments: [String]

    /// Nil if it doesn't lead to a file on a disk. The data can be anything.
    init?(_ data: Data) {
        let bytes = [UInt8](data)
        func number(_ offset: Int, _ size: Int) -> Int? {
            guard offset >= 0, offset + size <= bytes.count else { return nil }
            return (0..<size).reduce(0) { $0 | Int(bytes[offset + $1]) << (8 * $1) }
        }
        func text(_ offset: Int, end: Int, wide: Bool) -> String? {
            guard offset >= 0, offset < end, end <= bytes.count else { return nil }
            if wide {
                let units = stride(from: offset, to: end - 1, by: 2).lazy.map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }.prefix { $0 != 0 }
                return String(decoding: Array(units), as: UTF16.self)
            }
            return String(bytes: bytes[offset..<end].prefix { $0 != 0 }, encoding: .windowsCP1252)
        }
        guard number(0, 4) == 0x4C, let flags = number(0x14, 4) else { return nil }
        var position = 0x4C
        if flags & 1 != 0 {
            guard let size = number(position, 2) else { return nil }
            position += 2 + size
        }
        // Where the target is. Without this part it's a link to something else, such as a printer.
        guard flags & 2 != 0, let size = number(position, 4), size >= 0x1C, position + size <= bytes.count,
              let headerSize = number(position + 4, 4), let kind = number(position + 8, 4), kind & 1 != 0 else { return nil }
        let end = position + size
        var path: String?
        if headerSize >= 0x24, let offset = number(position + 0x1C, 4), offset > 0 { path = text(position + offset, end: end, wide: true) }
        if path?.isEmpty ?? true, let offset = number(position + 0x10, 4), offset > 0 { path = text(position + offset, end: end, wide: false) }
        guard let path, path.wholeMatch(of: /[A-Za-z]:\\.+/) != nil else { return nil }
        target = path
        position = end

        // Name, relative path, working folder and arguments follow, each if its flag is set.
        let isWide = flags & 0x80 != 0
        var found = ""
        for flag in [4, 8, 0x10, 0x20] where flags & flag != 0 {
            guard let length = number(position, 2) else { break }
            let size = length * (isWide ? 2 : 1)
            if flag == 0x20 { found = text(position + 2, end: min(position + 2 + size, bytes.count), wide: isWide) ?? "" }
            position += 2 + size
        }
        arguments = ArgumentText.split(found)
    }
}
