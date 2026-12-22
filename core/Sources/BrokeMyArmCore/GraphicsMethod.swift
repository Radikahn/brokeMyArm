import Foundation

/// A way to turn a game's DirectX calls into something the Mac can draw.
public struct GraphicsMethod: Identifiable, Hashable, Sendable {
    public enum ID: String, Codable, CaseIterable, Sendable {
        case dxmt, wine, dxvk, d3dmetal
    }

    public let id: ID
    public let name: String
    public let summary: String
    public let bitness: Set<Bitness>
    public let directX: ClosedRange<Int>
    /// Which DLLs Wine must load from the engine, and any it must not load.
    public let dllOverrides: [String: DLLOverride]
    public let environment: [String: String]
    /// Shown when no engine provides the method.
    public let installHint: String

    // DirectX 9 and older always go through Wine's own code, whichever method is
    // chosen, and only its OpenGL renderer passed the tests in docs/feasibility.md.
    private static let openGL = ["WINE_D3D_CONFIG": "renderer=gl"]

    public static let dxmt = GraphicsMethod(
        id: .dxmt, name: "DXMT",
        summary: "Translates DirectX 10 and 11 straight to Metal.",
        bitness: [.bits32, .bits64], directX: 10...11,
        dllOverrides: ["d3d10core": .builtin, "d3d11": .builtin, "dxgi": .builtin, "winemetal": .builtin],
        // Without this DXMT writes log files next to the game.
        environment: openGL.merging(["DXMT_LOG_PATH": "none"]) { $1 },
        installHint: "This engine doesn't include DXMT.")

    public static let wine = GraphicsMethod(
        id: .wine, name: "Wine built-in (OpenGL)",
        summary: "Handles DirectX 9 and older through OpenGL.",
        bitness: [.bits32, .bits64], directX: 1...9,
        dllOverrides: ["ddraw": .builtin, "d3d8": .builtin, "d3d9": .builtin, "wined3d": .builtin],
        environment: openGL,
        installHint: "This engine doesn't include it.")

    public static let dxvk = GraphicsMethod(
        id: .dxvk, name: "DXVK with MoltenVK",
        summary: "Translates DirectX 8 to 11 to Vulkan, then to Metal.",
        bitness: [.bits32, .bits64], directX: 8...11,
        dllOverrides: [:], environment: [:],
        installHint: "BrokeMyArm can't set up DXVK yet.")

    public static let d3dmetal = GraphicsMethod(
        id: .d3dmetal, name: "Apple D3DMetal",
        summary: "Apple's translation of DirectX 10 to 12, for 64-bit programs only.",
        bitness: [.bits64], directX: 10...12,
        dllOverrides: [:], environment: [:],
        installHint: "BrokeMyArm can't import D3DMetal from Apple's Game Porting Toolkit yet.")

    /// Every method, best first when several fit.
    public static let all: [GraphicsMethod] = [.dxmt, .wine, .d3dmetal, .dxvk]

    public static func with(id: ID) -> GraphicsMethod { all.first { $0.id == id }! }

    /// Turns on Metal's overlay. It counts what a program shows with Metal itself, so not
    /// what Wine draws with OpenGL.
    static let frameRateVariable = "MTL_HUD_ENABLED"
    var canShowFrameRate: Bool { id == .dxmt }
}

/// Where Wine takes a DLL from: its own copy ("builtin") or one that came with
/// the game or was added to the bottle ("native").
public enum DLLOverride: String, Codable, CaseIterable, Sendable {
    case native
    case builtin
    case nativeThenBuiltin = "native,builtin"
    case builtinThenNative = "builtin,native"
    case disabled

    var wineValue: String {
        switch self {
        case .native: "n"
        case .builtin: "b"
        case .nativeThenBuiltin: "n,b"
        case .builtinThenNative: "b,n"
        case .disabled: ""
        }
    }
}

/// A person's choice of method, as saved in a bottle.
public enum MethodChoice: Hashable, Sendable, Codable {
    /// Use whatever is recommended for each program.
    case automatic
    case method(GraphicsMethod.ID)

    public init?(_ text: String) {
        if text == "automatic" {
            self = .automatic
        } else if let id = GraphicsMethod.ID(rawValue: text) {
            self = .method(id)
        } else {
            return nil
        }
    }

    public var text: String {
        switch self {
        case .automatic: "automatic"
        case .method(let id): id.rawValue
        }
    }

    public static let allTexts = ["automatic"] + GraphicsMethod.ID.allCases.map(\.rawValue)

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let choice = MethodChoice(text) else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "\"\(text)\" isn't one of \(Self.allTexts.joined(separator: ", "))")
        }
        self = choice
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }
}

// MARK: - Choosing a method

/// How well one method suits one program on one engine.
public struct MethodAssessment: Identifiable, Hashable, Sendable {
    public enum Problem: Hashable, Sendable {
        case notInstalled(hint: String)
        /// The engine includes the method, but it doesn't work properly there.
        case broken(reason: String)
        case bitness(program: Bitness)
        case graphics(needs: [Int], supports: ClosedRange<Int>)

        public var message: String {
            switch self {
            case .notInstalled(let hint):
                "Not installed. \(hint)"
            case .broken(let reason):
                reason
            case .bitness(let program):
                "The program is \(program), which this method doesn't support."
            case .graphics(let needs, let supports):
                "The program uses \(needs.map { GraphicsAPI.directX($0).description }.joined(separator: " and ")), and this method supports \(supports.lowerBound) to \(supports.upperBound)."
            }
        }

        /// The DirectX version is a deduction that can be wrong, and a broken method
        /// may do for some programs. The other problems leave nothing to try.
        var isCertain: Bool {
            switch self {
            case .graphics, .broken: false
            case .notInstalled, .bitness: true
            }
        }
    }

    public let method: GraphicsMethod
    public let problems: [Problem]
    public let isRecommended: Bool

    public var id: GraphicsMethod.ID { method.id }
    public var isInstalled: Bool { !problems.contains { if case .notInstalled = $0 { true } else { false } } }
    public var isSuitable: Bool { problems.isEmpty }
    /// True when someone may insist on this method although it doesn't seem to fit.
    public var canBeForced: Bool { !problems.contains(where: \.isCertain) }
}

/// Which methods can run a program, which one to use, and why.
public struct MethodAdvice: Sendable, Hashable {
    /// One entry for every method, in the order of `GraphicsMethod.all`.
    public let assessments: [MethodAssessment]
    public let recommended: GraphicsMethod?
    /// One or two sentences on why `recommended` was chosen, or why nothing was.
    public let explanation: String

    public subscript(id: GraphicsMethod.ID) -> MethodAssessment { assessments.first { $0.id == id }! }

    /// Why `showsFrameRate` of a game does nothing, or nil if it works.
    public func frameRateProblem(_ game: Game, in bottle: BottleSettings) -> String? {
        let method: GraphicsMethod? = if case .method(let id) = game.graphicsMethod { self[id].method } else { recommended }
        if method?.canShowFrameRate != true { return "The frame rate only shows in games that DXMT draws." }
        if let own = bottle.environment[GraphicsMethod.frameRateVariable] {
            return "The bottle's settings have the variable \(GraphicsMethod.frameRateVariable)=\(own), and that counts."
        }
        return nil
    }

    /// - Parameter program: Nil to ask only what is installed.
    public init(program: WindowsProgram?, engine: Engine?) {
        var problems: [GraphicsMethod.ID: [MethodAssessment.Problem]] = [:]
        let versions = program?.directXVersions ?? []
        for method in GraphicsMethod.all {
            var found: [MethodAssessment.Problem] = []
            if let reason = engine?.limitation(of: method.id, for: program?.bitness)?.reason {
                found.append(.broken(reason: reason))
            } else if !(engine?.methods.contains(method.id) ?? false) {
                found.append(.notInstalled(hint: engine == nil && [.dxmt, .wine].contains(method.id) ? "It comes with an engine, and none is installed." : method.installHint))
            }
            if let program {
                if !method.bitness.contains(program.bitness) { found.append(.bitness(program: program.bitness)) }
                // Programs often import an old version only to query the hardware, so
                // supporting any one of the versions is enough.
                if !versions.isEmpty, !versions.contains(where: method.directX.contains) {
                    found.append(.graphics(needs: versions, supports: method.directX))
                }
            }
            problems[method.id] = found
        }

        let suitable = GraphicsMethod.all.filter { problems[$0.id]!.isEmpty }
        var choice: GraphicsMethod?
        var reason: String
        if let program {
            // Newest version first: that's the one a program with several most likely draws with.
            let match = versions.lazy.compactMap { version in
                suitable.first { $0.directX.contains(version) }.map { (version, $0) }
            }.first
            if let (version, method) = match {
                choice = method
                reason = "It uses \(GraphicsAPI.directX(version)), which \(method.name) supports."
            } else if !versions.isEmpty {
                let needed = versions.map { GraphicsAPI.directX($0).description }.joined(separator: " and ")
                let capable = GraphicsMethod.all.filter { m in m.bitness.contains(program.bitness) && versions.contains(where: m.directX.contains) }
                let limits = capable.flatMap { problems[$0.id]! }.filter { if case .broken = $0 { true } else { false } }.map(\.message)
                reason = "It's a \(program.bitness) program that uses \(needed). "
                    + (!limits.isEmpty ? limits.joined(separator: " ") : capable.isEmpty ? "No method supports that." : "\(capable.map(\.name).joined(separator: " or ")) could run it, but this engine can't use \(capable.count == 1 ? "it" : "them").")
            } else if let api = program.graphics?.first {
                choice = suitable.first { $0.id == .wine } ?? suitable.first
                reason = "It uses \(api), so the choice of DirectX method makes little difference."
            } else {
                choice = suitable.first
                reason = "Its header doesn't say which DirectX version it uses. That's common: games often decide when they start."
                if choice?.id == .dxmt && problems[.wine]!.isEmpty {
                    reason += " DXMT is the safest guess, because DirectX 9 and older still work through Wine while it's on."
                }
            }
            if suitable.isEmpty && versions.isEmpty { reason += " No installed method supports \(program.bitness) programs." }
        } else {
            reason = "Name a program to get a recommendation."
        }

        recommended = choice
        explanation = reason
        assessments = GraphicsMethod.all.map {
            MethodAssessment(method: $0, problems: problems[$0.id]!, isRecommended: $0.id == choice?.id)
        }
    }
}
