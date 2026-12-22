extension Tool {
    /// Every tool, in the order that clients list them. Each group has a file of its own.
    public static let all: [Tool] = [
        library,
        games,
        bottles,
        bottleManagement,
        adding,
        launchers,
        app,
        folders,
        logs,
        jobs,
    ].flatMap { $0 }
}
