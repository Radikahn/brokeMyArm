/// `Game.frameRateLimit`, which DXMT holds a game to. See `d3d11.preferredMaxFrameRate`
/// in third_party/dxmt/dxmt.conf.
enum FrameRateLimit {
    static let variable = "DXMT_CONFIG", option = "d3d11.preferredMaxFrameRate"

    /// The bottle's own `DXMT_CONFIG` follows, so what a person wrote there counts.
    static func environment(_ limit: Int, bottle: [String: String]) -> [String: String] {
        [variable: "\(option)=\(limit);" + (bottle[variable] ?? "")]
    }
}

extension Game {
    /// What `frameRateLimit` can be, besides nil for the game's own.
    public static let frameRateLimits = [30, 60, 120]
}

extension MethodAdvice {
    /// Why `frameRateLimit` of a game does nothing, or nil if it works.
    public func frameRateLimitProblem(_ game: Game, in bottle: BottleSettings) -> String? {
        if !isDrawnByDXMT(game) { return "The limit only works in games that DXMT draws." }
        if bottle.environment[FrameRateLimit.variable]?.contains(FrameRateLimit.option) == true {
            return "The bottle's variable \(FrameRateLimit.variable) sets a limit of its own, and that counts."
        }
        return nil
    }
}
