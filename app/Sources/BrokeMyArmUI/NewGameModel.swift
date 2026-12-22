import AppKit
import BrokeMyArmCore
import Observation

/// The sheet that adds a game: looks through what was chosen and collects the answers.
@MainActor @Observable
public final class NewGameModel: Identifiable {
    public enum Phase: Equatable {
        case scanning
        case ready
        case failed(String)
    }

    public nonisolated let id = UUID()
    public let url: URL
    public private(set) var phase = Phase.scanning
    public private(set) var found: GameScan?
    public var name = ""
    public var programID = "" { didSet { if programID != oldValue { programChanged() } } }
    public var method = MethodChoice.automatic
    public var desktop: DesktopSize? = .standard
    /// Nil for a new bottle.
    public var bottle: Bottle.ID? { didSet { updateEngine(); folderChanged() } }
    /// For a new bottle.
    public var isSandboxed = true
    /// Where the game's files go. For an installer, `.copy` means: install into a folder.
    public var location = Location.bottle { didSet { folderChanged() } }
    /// For `.copy`.
    public var chosenFolder: URL? { didSet { folderChanged() } }
    /// What to know about the folder that becomes a drive, before using it.
    public internal(set) var folderNotes: [FolderNote] = []
    public internal(set) var folderProblem: String?
    @ObservationIgnored var folderTask: Task<Void, Never>?
    public private(set) var engine: Engine?
    public private(set) var icon: NSImage?
    public private(set) var estimate: CopyEstimate?
    public let bottles: [Bottle]

    let workspace: Workspace
    private let engines: [Engine]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var suggestedName = ""

    init(url: URL, workspace: Workspace, engines: [Engine], bottles: [Bottle]) {
        self.url = url
        self.workspace = workspace
        self.engines = engines
        self.bottles = bottles
    }

    public func scan() {
        if NewInstallation.isPackage(url) {
            name = NewInstallation.suggestedName(for: url)
            engine = engines.first
            phase = .ready
            return
        }
        task = Task {
            do {
                let result = try await GameScan.scan(url)
                found = result
                programID = result.best.id
                estimate = workspace.bottles.estimate(NewGame(result))
                phase = .ready
            } catch is CancellationError {
            } catch {
                phase = .failed((error as? CoreError)?.description ?? error.localizedDescription)
            }
        }
    }

    public func finishScanning() async { await task?.value }
    public func cancel() { task?.cancel() }

    public var program: GameScan.Candidate? { found?.candidates.first { $0.id == programID } }

    /// Set when what was chosen has to be installed first.
    public var installer: URL? {
        if NewInstallation.isPackage(url) { return url }
        return program?.role == .installer ? program?.program.url : nil
    }

    /// Programs that could be the game, and the ones that are probably something else.
    public var likely: [GameScan.Candidate] { found?.candidates.filter { $0.role == .game || $0.role == .tool || $0.id == found?.best.id } ?? [] }
    public var unlikely: [GameScan.Candidate] { found?.candidates.filter { candidate in !likely.contains { $0.id == candidate.id } } ?? [] }

    public var advice: MethodAdvice? { program.map { MethodAdvice(program: $0.program, engine: engine) } }

    /// Why the game can't be added as things are.
    public var obstacle: String? {
        if engines.isEmpty { return CoreError.noEngines(directory: workspace.engines.directory.path).description }
        if let folderObstacle { return folderObstacle }
        if installer == nil, location == .bottle, let estimate, !estimate.fits { return CoreError.notEnoughSpace(needed: estimate.needed, available: estimate.available).description }
        do { try Game.validateName(name) } catch { return (error as? CoreError)?.description }
        return nil
    }

    public var canAdd: Bool { phase == .ready && obstacle == nil }

    public var installation: NewInstallation? {
        guard canAdd, let installer else { return nil }
        var new = NewInstallation(name: name.trimmingCharacters(in: .whitespacesAndNewlines), installer: installer, engine: engine?.id, isSandboxed: isSandboxed)
        if location == .copy { new.folder = chosenFolder }
        return new
    }

    public var result: NewGame? {
        guard canAdd, installer == nil, let found, let program else { return nil }
        var new = NewGame(found, program: program)
        new.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        new.method = method
        new.desktop = desktop
        new.engine = engine?.id
        new.bottle = bottle
        new.isSandboxed = isSandboxed
        new.destination = destination
        return new
    }

    private func programChanged() {
        folderChanged()
        icon = program.flatMap { IconStore.icon(of: $0.program) }
        // Keep a name that someone typed.
        if name == suggestedName, let found {
            suggestedName = installer.map(NewInstallation.suggestedName) ?? found.suggestedName
            name = suggestedName
        }
        updateEngine()
    }

    private func updateEngine() {
        if let joined = bottles.first(where: { $0.id == bottle }) {
            engine = joined.settings.engine.map { id in engines.first { $0.id == id } } ?? engines.first
        } else {
            engine = program.flatMap { EngineStore.recommended(for: $0.program, among: engines) } ?? engines.first
        }
    }
}
