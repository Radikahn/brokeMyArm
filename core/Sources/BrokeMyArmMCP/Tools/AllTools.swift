extension Tool {
    /// Every tool, in the order that clients list them. Each group has a file of its own.
    public static let all: [Tool] = [
        library,
        games,
        speed,
        bottles,
        bottleManagement,
        adding,
        launchers,
        app,
        folders,
        ports,
        storage,
        snapshots,
        logs,
        engines,
        updates,
        jobs,
        help,
    ].flatMap { $0 }
}
