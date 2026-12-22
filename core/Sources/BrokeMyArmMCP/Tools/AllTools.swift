extension Tool {
    /// Every tool, in the order that clients list them. Each group has a file of its own.
    public static let all: [Tool] = [
        library,
        games,
        bottles,
        logs,
        jobs,
    ].flatMap { $0 }
}
