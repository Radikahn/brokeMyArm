import BrokeMyArmCore
import SwiftUI

/// Play or Quit, for a launcher's game. Quitting leaves the launcher running.
private struct LauncherPlayButton: View {
    let game: LauncherGame
    let status: LauncherStatus
    let model: AppModel
    @State private var asksToQuit = false

    var body: some View {
        PlayControl(name: game.name, state: model.state(of: game, in: status.id), size: .regular, canPlay: game.isInstalled) {
            Task { await model.playLauncherGame(game, in: status.id) }
        } quit: {
            asksToQuit = true
        }
        .confirmationDialog("Quit \(game.name)?", isPresented: $asksToQuit) {
            Button("Quit Game", role: .destructive) { Task { await model.quitLauncherGame(game, in: status.id) } }
        } message: {
            Text(Self.question(status))
        }
    }

    static func question(_ status: LauncherStatus) -> String {
        "This force quits the game. Progress you haven't saved is lost. It's safer to quit from the game's own menu. \(status.recipe.name) and its downloads keep running."
    }
}

/// What can be done with a launcher's game, for its context menu.
private struct LauncherGameCommands: View {
    let game: LauncherGame
    let status: LauncherStatus
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        switch model.state(of: game, in: status.id) {
        case .stopped: Button("Play") { Task { await model.playLauncherGame(game, in: status.id) } }.disabled(!game.isInstalled)
        case .running, .bottleBusy:
            Button("Quit…") {
                StopAlert.ask("Quit \(game.name)?", LauncherPlayButton.question(status), button: "Quit Game") { await model.quitLauncherGame(game, in: status.id) }
            }
        case .starting, .stopping: EmptyView()
        }
        Divider()
        Button("Measure Speed Next Time") {
            model.measureSpeed(SpeedKey(bottle: status.id, target: .launcherGame(game.id)))
            model.selection = .launcher(status.id)
        }
        .disabled(!game.isInstalled)
        Button("Show \(status.recipe.name)") { model.selection = .launcher(status.id) }
        // Only shows it. See `Finder`.
        Button("Show in Finder") { if let folder = status.bottle.macURL(windowsPath: game.folder) { Finder.reveal(folder) } }.disabled(!game.isInstalled)
        Button("Show Logs") { model.openLogs(LogTarget(status.bottle), openWindow) }
        Button("How to Move It…") { model.explainMoving(status.recipe) }.disabled(!game.isInstalled)
    }
}

extension LauncherGame {
    @MainActor func label(in status: LauncherStatus, _ model: AppModel) -> StatusLabel {
        if model.state(of: self, in: status.id) == .running { return .running }
        if let download {
            let amount = download.total > 0 ? " \(download.fraction.formatted(.percent.precision(.fractionLength(0))))" : ""
            return .plain((download.isPaused ? "Download paused" : isInstalled ? "Updating" : "Downloading") + amount)
        }
        if !isInstalled { return .plain("Not installed") }
        return .plain(lastPlayed.map { LastPlayed.text($0) } ?? "Ready to play")
    }
}

/// A launcher's game on the launcher's page.
struct LauncherGameRow: View {
    let game: LauncherGame
    let status: LauncherStatus
    let model: AppModel

    var body: some View {
        HStack(spacing: 12) {
            GameIcon(image: model.icons.icon(for: game, in: status), size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(game.name).lineLimit(1).help(game.name)
                HStack(spacing: 4) {
                    game.label(in: status, model)
                    if let place { Text("· \(place)").foregroundStyle(.secondary) }
                }
                .font(.callout).lineLimit(1)
            }
            .help(game.folder)
            Spacer(minLength: 12)
            if canMeasure {
                Button("Measure Speed of \(game.name)", systemImage: "gauge.with.needle") { model.measureSpeed(key) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .disabled(model.speed(key).step != .idle)
                    .help("Measure how fast it runs the next time you press Play")
            }
            GameWindowMenu(game: game, status: status, model: model)
            LauncherPlayButton(game: game, status: status, model: model)
        }
        .contentShape(Rectangle())
        .contextMenu { LauncherGameCommands(game: game, status: status, model: model) }
    }

    private var key: SpeedKey { SpeedKey(bottle: status.id, target: .launcherGame(game.id)) }
    /// Only what DXMT draws can be counted, and a launcher passes its method on.
    private var canMeasure: Bool {
        guard game.isInstalled, let engine = model.engine(for: status.bottle) else { return false }
        return engine.methods.contains(.dxmt) && [.automatic, .method(.dxmt)].contains(status.bottle.settings.graphicsMethod)
    }

    /// How big it is, and on which drive if that isn't the usual one.
    private var place: String? {
        let drive = game.folder.prefix(2).uppercased(), size = game.size.map { $0.formatted(.byteCount(style: .file)) }
        let parts = [size, drive == "C:" ? nil : "on drive \(drive)"].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

/// The window a launcher's game runs in.
private struct GameWindowMenu: View {
    let game: LauncherGame
    let status: LauncherStatus
    let model: AppModel
    /// The menu shows the old window until then.
    @State private var isSaving = false

    private static let sizes = [DesktopSize(width: 1024, height: 768), .standard, DesktopSize(width: 1920, height: 1080), DesktopSize(width: 2560, height: 1440)]
    private var window: GameWindow? { status.bottle.settings.launcher?.gameWindows?[game.id] }

    var body: some View {
        Menu {
            Picker("Window", selection: Binding { window?.size } set: { size in set(size.map { GameWindow(size: $0, startsInFullScreen: window?.startsInFullScreen ?? false) }) }) {
                Text("As the Launcher Wants").tag(DesktopSize?.none)
                ForEach(Self.sizes, id: \.self) { Text("\(String($0.width)) × \(String($0.height))").tag(DesktopSize?.some($0)) }
                if let size = window?.size, !Self.sizes.contains(size) { Text("\(String(size.width)) × \(String(size.height))").tag(DesktopSize?.some(size)) }
            }
            .pickerStyle(.inline)
            Toggle("Start in Full Screen", isOn: Binding { window?.startsInFullScreen ?? false } set: { on in
                if var new = window { new.startsInFullScreen = on; set(new) }
            })
            .disabled(window == nil || model.engine(for: status.bottle)?.showsDesktopsAtAnySize != true)
            if model.engine(for: status.bottle)?.showsDesktopsAtAnySize != true { Text(Engine.windowCaution) }
        } label: {
            Label("Window of \(game.name)", systemImage: window == nil ? "macwindow" : "macwindow.badge.plus").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton).fixedSize()
        .disabled(isSaving)
        .help(window.map { "Its window: \($0.size.description)\($0.startsInFullScreen ? ", full screen" : "")" } ?? "Its window: as the launcher wants")
    }

    private func set(_ new: GameWindow?) {
        isSaving = true
        Task {
            await model.setGameWindow(new, for: game.id, in: status.id)
            isSaving = false
        }
    }
}

/// A launcher's games, under the other games in the library.
struct LauncherShelf: View {
    let status: LauncherStatus
    let games: [LauncherGame]
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { model.selection = .launcher(status.id) } label: {
                HStack(spacing: 5) {
                    Text("From \(status.recipe.name)").font(.title3.weight(.semibold))
                    Image(systemName: "chevron.right").font(.callout.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the launcher's page")
            TileGrid {
                ForEach(games) { game in
                    LibraryTile(name: game.name, icon: model.icons.icon(for: game, in: status), hint: "Shows \(status.recipe.name)'s page") {
                        model.selection = .launcher(status.id)
                    } status: {
                        game.label(in: status, model)
                    } action: {
                        LauncherPlayButton(game: game, status: status, model: model)
                    } commands: {
                        LauncherGameCommands(game: game, status: status, model: model)
                    }
                }
            }
        }
    }
}
