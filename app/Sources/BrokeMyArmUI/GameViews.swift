import BrokeMyArmCore
import SwiftUI

// What games and launchers have in common on their pages and in the library, so that
// they look and work the same.

enum LastPlayed {
    static func text(_ date: Date?, now: Date = .now) -> String {
        guard let date else { return "Not played yet" }
        if now.timeIntervalSince(date) < 60 { return "Played just now" }
        return "Played " + date.formatted(.relative(presentation: .named))
    }
}

/// How a game or launcher is doing, in a few words.
enum StatusLabel: View {
    case running
    case problem(String)
    case plain(String)

    var body: some View {
        switch self {
        case .running: label("Running", "circle.fill").foregroundStyle(.green)
        case .problem(let text): label(text, "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .plain(let text): Text(text).foregroundStyle(.secondary)
        }
    }

    private func label(_ text: String, _ symbol: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).imageScale(.small).accessibilityHidden(true)
            Text(text)
        }
    }
}

/// The top of a page: icon, name, state and the most important button.
struct PageHeader<Details: View, Actions: View>: View {
    let name: String
    let icon: NSImage?
    var symbol = "gamecontroller.fill"
    @ViewBuilder let details: Details
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 18) {
            GameIcon(image: icon, size: 88, symbol: symbol)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.title2.weight(.semibold)).lineLimit(3).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                details
            }
            Spacer(minLength: 12)
            VStack(spacing: 8) { actions }.fixedSize()
        }
        .padding(.vertical, 6)
    }
}

struct TileGrid<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 16)], alignment: .leading, spacing: 16) { content }
    }
}

/// One game in the library. A click opens its page.
struct LibraryTile<Status: View, Action: View, Commands: View>: View {
    let name: String
    let icon: NSImage?
    let hint: String
    let open: () -> Void
    @ViewBuilder let status: Status
    @ViewBuilder let action: Action
    @ViewBuilder let commands: Commands
    @State private var isHovered = false

    var body: some View {
        VStack(spacing: 10) {
            Button(action: open) {
                VStack(spacing: 10) {
                    GameIcon(image: icon, size: 80)
                    VStack(spacing: 3) {
                        Text(name).font(.headline).lineLimit(2, reservesSpace: true).multilineTextAlignment(.center)
                        status.font(.subheadline).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(name)
            .accessibilityLabel(name)
            .accessibilityHint(hint)
            action
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(isHovered ? 0.08 : 0.04)))
        .onHover { isHovered = $0 }
        .contextMenu { commands }
    }
}

/// A row that opens the ones below it. Not a `DisclosureGroup`: VoiceOver can't open those.
struct DisclosureRow: View {
    let title: String
    var value = ""
    var detail: String?
    var isWarning = false
    @Binding var isExpanded: Bool

    var body: some View {
        Button { isExpanded.toggle() } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let detail {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            if isWarning { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                            Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.callout)
                    }
                }
                Spacer(minLength: 12)
                Text(value).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.right").foregroundStyle(.secondary).rotationEffect(.degrees(isExpanded ? 90 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue([value, isWarning ? "Warning" : "", detail ?? "", isExpanded ? "Expanded" : "Collapsed"].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

/// Play while a game is stopped, Quit while it runs, and what happens in between.
/// `quit` asks first.
struct PlayControl: View {
    enum Size { case regular, large }

    let name: String
    let state: GameState
    let size: Size
    var canPlay = true
    let play: () -> Void
    let quit: () -> Void

    var body: some View {
        Group {
            switch state {
            case .running:
                Button(action: quit) { ControlLabel("Quit", "stop.fill", size) }
                    .buttonStyle(.bordered).help("Force quit the game").accessibilityLabel("Quit \(name)")
            case .bottleBusy:
                Button(action: quit) { ControlLabel("Stop", "stop.fill", size) }
                    .buttonStyle(.bordered).help("Another program is running in this game's bottle").accessibilityLabel("Stop what runs in the bottle of \(name)")
            case .starting: BusyControl("Starting", name: name, size: size)
            case .stopping: BusyControl("Quitting", name: name, size: size)
            case .stopped:
                Button(action: play) { ControlLabel("Play", "play.fill", size) }
                    .buttonStyle(.borderedProminent).disabled(!canPlay).accessibilityLabel("Play \(name)")
            }
        }
        .controlSize(size == .large ? .extraLarge : .regular)
    }
}

/// A button's symbol and text, wide enough that a change of state moves nothing.
struct ControlLabel: View {
    let title: String
    let symbol: String
    let size: PlayControl.Size

    init(_ title: String, _ symbol: String, _ size: PlayControl.Size) {
        self.title = title
        self.symbol = symbol
        self.size = size
    }

    var body: some View { Label(title, systemImage: symbol).labelStyle(.titleAndIcon).frame(minWidth: size == .large ? 96 : 64) }
}

/// In place of a button, while something is under way.
struct BusyControl: View {
    let title: String
    let name: String
    let size: PlayControl.Size

    init(_ title: String, name: String, size: PlayControl.Size) {
        self.title = title
        self.name = name
        self.size = size
    }

    var body: some View {
        Button {} label: {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(title)
            }
            .frame(minWidth: size == .large ? 96 : 64)
        }
        .buttonStyle(.bordered)
        .disabled(true)
        .accessibilityLabel("\(name) is \(title.lowercased())")
    }
}

/// Play, or Quit while the game runs. Asks before quitting.
struct PlayButton: View {
    let entry: GameEntry
    let model: AppModel
    let size: PlayControl.Size
    @State private var asksToStop = false

    var body: some View {
        let state = model.state(of: entry)
        Group {
            if model.moves[entry.id] != nil {
                BusyControl("Moving", name: entry.name, size: size).controlSize(size == .large ? .extraLarge : .regular)
            } else {
                PlayControl(name: entry.name, state: state, size: size, canPlay: model.engineChanges[entry.bottle.id] == nil && !model.isMoving(in: entry.bottle.id)) {
                    Task { await model.play(entry.id) }
                } quit: {
                    asksToStop = true
                }
            }
        }
        .confirmationDialog(StopQuestion.title(entry, state), isPresented: $asksToStop) {
            Button(StopQuestion.button(state), role: .destructive) { Task { await model.stop(entry.bottle.id) } }
        } message: {
            Text(StopQuestion.message)
        }
    }
}

/// What to ask before a game is force quit, in a dialog or from a menu.
enum StopQuestion {
    static let message = "This force quits everything in the game's bottle. Progress you haven't saved is lost. It's safer to quit from the game's own menu."
    static func title(_ entry: GameEntry, _ state: GameState) -> String { state == .bottleBusy ? "Stop everything in \(entry.bottle.name)?" : "Quit \(entry.name)?" }
    static func button(_ state: GameState) -> String { state == .bottleBusy ? "Stop" : "Quit Game" }
}
