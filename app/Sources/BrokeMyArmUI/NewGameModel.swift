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
    public var bottle: Bottle.ID? { didSet { updateEngine() } }
    public private(set) var engine: Engine?
    public private(set) var icon: NSImage?
    public private(set) var estimate: CopyEstimate?
    public let bottles: [Bottle]

    private let workspace: Workspace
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
        task = Task {
            do {
                let result = try await GameScan.scan(url)
                found = result
                name = result.suggestedName
                suggestedName = name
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

    /// Programs that could be the game, and the ones that are probably something else.
    public var likely: [GameScan.Candidate] { found?.candidates.filter { $0.role == .game || $0.role == .tool || $0.id == found?.best.id } ?? [] }
    public var unlikely: [GameScan.Candidate] { found?.candidates.filter { candidate in !likely.contains { $0.id == candidate.id } } ?? [] }

    public var advice: MethodAdvice? { program.map { MethodAdvice(program: $0.program, engine: engine) } }

    /// Why the game can't be added as things are.
    public var obstacle: String? {
        guard let found, let estimate else { return nil }
        if engines.isEmpty { return CoreError.noEngines(directory: workspace.engines.directory.path).description }
        if program?.role == .installer {
            return "This looks like an installer, not an installed game. BrokeMyArm can't run installers from here yet. "
                + (found.candidates.contains { $0.role == .game } ? "Pick the game's own program instead." : "Choose the folder of a game that is already installed.")
        }
        if !estimate.fits { return CoreError.notEnoughSpace(needed: estimate.needed, available: estimate.available).description }
        do { try Game.validateName(name) } catch { return (error as? CoreError)?.description }
        return nil
    }

    public var canAdd: Bool { phase == .ready && obstacle == nil }

    public var result: NewGame? {
        guard canAdd, let found, let program else { return nil }
        var new = NewGame(found, program: program)
        new.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        new.method = method
        new.desktop = desktop
        new.engine = engine?.id
        new.bottle = bottle
        return new
    }

    private func programChanged() {
        icon = program.flatMap { IconStore.icon(of: $0.program) }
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
