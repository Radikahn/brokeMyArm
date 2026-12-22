import Foundation

/// Something of ours that takes space on a disk.
public struct StorageItem: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case game(GameRef)
        /// Windows, saved games and everything else in a bottle that isn't listed on its own.
        case bottle(Bottle.ID)
        /// The same for a launcher's bottle, with the launcher.
        case launcher(Bottle.ID)
        case launcherGame(Bottle.ID, LauncherGame.ID)
        case engine(Engine.ID)
        case logs(Bottle.ID)
        /// All snapshots of a bottle.
        case snapshots(Bottle.ID)
    }
    public enum Size: Hashable, Sendable {
        case measuring
        /// What it takes on the disk.
        case known(Int64)
        /// Why it can't be measured, without a period at the end.
        case unknown(String)
    }

    public let kind: Kind
    public let name: String
    /// The names of the bottles that it belongs to. Several can share a game's folder.
    public internal(set) var bottles: [String]
    public let folder: URL
    public internal(set) var size = Size.measuring

    public var id: Kind { kind }
    public var bytes: Int64? { if case .known(let bytes) = size { bytes } else { nil } }

    /// What it is, in a word or two.
    public var type: String {
        switch kind {
        case .game: "Game"
        case .bottle: "Windows and saved games"
        case .launcher: "Launcher"
        case .launcherGame: "Launcher's game"
        case .engine: "Engine"
        case .logs: "Logs"
        case .snapshots: "Snapshots"
        }
    }
}

/// A disk with things of ours on it.
public struct StorageDisk: Identifiable, Hashable, Sendable {
    /// Where the disk is mounted, or would be.
    public let path: String
    public let name: String
    /// Nil if it isn't connected.
    public let free: Int64?
    public let total: Int64?
    /// The largest first. Those without a size are at the end.
    public internal(set) var items: [StorageItem] = []

    public var id: String { path }
    public var isConnected: Bool { total != nil }
    /// What was measured so far.
    public var used: Int64 { items.reduce(0) { $0 + ($1.bytes ?? 0) } }
    public var isMeasured: Bool { !items.contains { $0.size == .measuring } }
}

extension BottleStore {
    /// What takes space, for each disk, the one with the bottles first. Everything counts once.
    ///
    /// Looks at every file of ours. That can take minutes on a slow disk, and wakes one that
    /// sleeps, so only do it when someone wants to know.
    ///
    /// Files that a disk shares between copies, such as those of a duplicated bottle, count
    /// in full for each, so deleting one can free less than its size.
    /// - Parameter update: Called with what's known so far, each time there's more.
    @concurrent
    public func storage(_ recipes: RecipeStore, update: @Sendable ([StorageDisk]) -> Void = { _ in }) async throws -> [StorageDisk] {
        await finishMoves()
        var disks: [StorageDisk] = [], places: [FileIdentity: StorageItem.Kind] = [:]

        func add(_ kind: StorageItem.Kind, _ name: String, _ bottle: String? = nil, at folder: URL, problem: String? = nil, unmeasured: String? = nil) {
            var item = StorageItem(kind: kind, name: name, bottles: bottle.map { [$0] } ?? [], folder: folder)
            var disk = StorageDisk(missing: folder)
            if let problem {
                item.size = .unknown(problem)
            } else if let place = FileIdentity(path: folder.path), let connected = StorageDisk(of: folder) {
                disk = connected
                if let known = places[place] {
                    guard let bottle, let a = disks.firstIndex(where: { $0.id == disk.id }), let b = disks[a].items.firstIndex(where: { $0.kind == known }),
                          !disks[a].items[b].bottles.contains(bottle) else { return }
                    return disks[a].items[b].bottles.append(bottle)
                }
                places[place] = kind
                if let unmeasured { item.size = .unknown(unmeasured) }
            } else {
                item.size = .unknown("the folder isn't there")
                if let parent = StorageDisk(of: folder.deletingLastPathComponent()) { disk = parent }
            }
            if let index = disks.firstIndex(where: { $0.id == disk.id }) { disks[index].items.append(item) } else { disks.append(disk.with(item)) }
        }

        let listing = try list()
        for bottle in listing.bottles {
            let launcher = bottle.settings.launcher.flatMap { recipes.launcher($0.recipe) }
            add(launcher == nil ? .bottle(bottle.id) : .launcher(bottle.id), bottle.name, bottle.name, at: bottle.paths.directory)
            add(.logs(bottle.id), bottle.name, bottle.name, at: bottle.paths.logs)
            if (try? snapshots(of: bottle.id))?.isEmpty == false {
                add(.snapshots(bottle.id), bottle.name, bottle.name, at: bottle.paths.snapshots,
                    unmeasured: "they share their files with the bottle, so a size would mislead")
            }
            let problems = Dictionary(uniqueKeysWithValues: bottle.settings.folders.map { ($0.letter, $0.state) }).compactMapValues { $0.isUsable ? nil : $0.problem }
            func addPart(_ kind: StorageItem.Kind, _ name: String, windows: String) {
                let letter = windows.prefix(1).uppercased()
                let folder = windows.count == 2 ? bottle.settings.folders.first { $0.letter == letter }?.url : bottle.macURL(windowsPath: windows)
                guard let folder else { return }
                let place = problems[letter] == nil ? (try? Self.realFolderPath(folder)).map { URL(filePath: $0, directoryHint: .isDirectory) } : nil
                add(kind, name, bottle.name, at: place ?? folder, problem: problems[letter])
            }
            for game in bottle.settings.games {
                // One without a folder of its own counts with its bottle.
                if let windows = try? wholeFolder(of: game, in: bottle) { addPart(.game(GameRef(bottle: bottle.id, game: game.id)), game.name, windows: windows) }
            }
            if let launcher, let library = try? await launcherLibrary(launcher, in: bottle.id) {
                for game in library.games { addPart(.launcherGame(bottle.id, game.id), game.name, windows: game.folder) }
            }
        }
        for bottle in listing.damaged { add(.bottle(bottle.id), bottle.id.description, at: bottle.paths.directory) }
        for engine in engines.all() { add(.engine(engine.id), engine.displayName, at: engine.directory) }
        update(disks)

        for a in disks.indices {
            for b in disks[a].items.indices where disks[a].items[b].size == .measuring {
                try Task.checkCancellation()
                do {
                    let folder = disks[a].items[b].folder, own = FileIdentity(path: folder.path)
                    let bytes = try DirectoryHandle.open(folder.path).sizeOfContents(except: Set(places.keys.filter { $0 != own }))
                    disks[a].items[b].size = .known(bytes)
                } catch let error as CancellationError {
                    throw error
                } catch {
                    disks[a].items[b].size = .unknown("it can't be read")
                }
                update(disks.map(\.sorted))
            }
        }
        return disks.map(\.sorted)
    }
}

extension StorageDisk {
    fileprivate init?(of folder: URL) {
        var disk = statfs()
        guard statfs(folder.path, &disk) == 0 else { return nil }
        path = withUnsafeBytes(of: disk.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        // macOS shows the two volumes that it starts from as one.
        let shown = URL(filePath: path == "/System/Volumes/Data" ? "/" : path)
        name = (try? shown.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? shown.lastPathComponent
        free = CopyEstimate(from: folder, size: 0, to: folder).available
        total = Int64(disk.f_blocks) * Int64(disk.f_bsize)
    }

    /// For a folder that can't be reached.
    fileprivate init(missing folder: URL) {
        let parts = folder.pathComponents
        let isExternal = parts.count > 2 && parts[1] == "Volumes"
        path = isExternal ? "/Volumes/" + parts[2] : folder.path
        name = isExternal ? parts[2] : folder.lastPathComponent
        (free, total) = (nil, nil)
    }

    fileprivate func with(_ item: StorageItem) -> StorageDisk {
        var copy = self
        copy.items.append(item)
        return copy
    }

    fileprivate var sorted: StorageDisk {
        var copy = self
        copy.items.sort { ($0.bytes ?? -1, $1.name) > ($1.bytes ?? -1, $0.name) }
        return copy
    }
}
