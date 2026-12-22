import BrokeMyArmCore
import SwiftUI

/// A bottle's snapshots, while their sheet is open.
@MainActor @Observable
public final class SnapshotsModel: Identifiable {
    public nonisolated let id: Bottle.ID
    public internal(set) var snapshots: [Snapshot] = []
    /// Set while something is being done with them.
    public internal(set) var isBusy = false
    /// Why the last thing didn't work, or what to know about how it went.
    public internal(set) var message: (text: String, isProblem: Bool)?
    /// The one that the person is being asked about, going back to it.
    public internal(set) var returning: (snapshot: Snapshot, notes: [String])?

    init(bottle: Bottle.ID) { id = bottle }
}

extension AppModel {
    public func showSnapshots(of bottle: Bottle.ID) {
        let shown = SnapshotsModel(bottle: bottle)
        snapshotSheet = shown
        reload(shown)
    }

    public func closeSnapshots() { snapshotSheet = nil }

    public func takeSnapshot(named name: String) async {
        await change { store, id in _ = try await store.takeSnapshot(of: id, name: name); return nil }
    }

    /// Looks at what going back would do, so that the person can be asked.
    public func askToGoBack(to snapshot: Snapshot) {
        guard let shown = snapshotSheet else { return }
        do {
            shown.returning = (snapshot, try workspace.bottles.notesForGoingBack(to: snapshot.id, in: shown.id))
        } catch {
            shown.message = (Self.describe(error), true)
        }
    }

    /// Ask the person first, with `askToGoBack`.
    public func goBack(to snapshot: Snapshot) async {
        await change { store, id in
            let result = try await store.goBack(to: snapshot.id, in: id)
            return (["It's back. How it was before is in “Before going back”."] + result.notes).joined(separator: " ")
        }
    }

    /// Ask the person first.
    public func deleteSnapshot(_ snapshot: Snapshot) async {
        await change { store, id in try await store.deleteSnapshot(snapshot.id, in: id); return nil }
    }

    /// Does one thing with the sheet's bottle, and shows how it went.
    private func change(_ work: @escaping @Sendable (BottleStore, Bottle.ID) async throws -> String?) async {
        guard let shown = snapshotSheet, !shown.isBusy, !isMoving(in: shown.id) else { return }
        shown.isBusy = true
        shown.message = nil
        defer { shown.isBusy = false }
        await finishSaving()
        do {
            if let done = try await work(workspace.bottles, shown.id) { shown.message = (done, false) }
        } catch {
            shown.message = (Self.describe(error), true)
        }
        reload(shown)
        await refresh()
        for entry in games where entry.bottle.id == shown.id { await loadDetails(entry.id) }
    }

    private func reload(_ shown: SnapshotsModel) {
        do {
            shown.snapshots = try workspace.bottles.snapshots(of: shown.id)
        } catch {
            shown.message = (Self.describe(error), true)
        }
    }

    private static func describe(_ error: any Error) -> String { (error as? CoreError)?.description ?? error.localizedDescription }
}

/// Keep how a bottle is now, and go back to it later.
public struct SnapshotSheet: View {
    let shown: SnapshotsModel
    let model: AppModel
    @State private var name = ""
    @State private var doomed: Snapshot?

    private var bottle: Bottle? { model.bottles.first { $0.id == shown.id } }
    private var isRunning: Bool { model.isBottleRunning(shown.id) }

    public init(shown: SnapshotsModel, model: AppModel) {
        self.shown = shown
        self.model = model
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Snapshots of \(bottle?.name ?? "the bottle")").font(.title2.weight(.semibold))
            Text("A snapshot keeps Windows, saved games, settings and the games inside the bottle as they are now, for example before a mod. It takes almost no space at first.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let outside = bottle?.settings.games.filter({ !$0.program.uppercased().hasPrefix("C:") }), !outside.isEmpty {
                FootNote(text: "Not in it, because they're outside the bottle: \(outside.map(\.name).joined(separator: ", ")). Copy what you change there yourself.", isWarning: true)
            }
            HStack {
                TextField("Name (optional)", text: $name).onSubmit(take).accessibilityLabel("Name of the snapshot")
                Button("Take Snapshot", action: take).disabled(shown.isBusy || isRunning)
            }
            if isRunning { FootNote(text: "Quit what runs in the bottle to take a snapshot or go back.") }
            list
            if let message = shown.message { FootNote(text: message.text, isWarning: message.isProblem) }
            HStack {
                if shown.isBusy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Done") { model.closeSnapshots() }.keyboardShortcut(.cancelAction).disabled(shown.isBusy)
            }
        }
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled(shown.isBusy)
        .confirmationDialog("Go back to “\(shown.returning?.snapshot.title ?? "")”?",
                            isPresented: Binding { shown.returning != nil } set: { if !$0 { shown.returning = nil } }, presenting: shown.returning) { asked in
            Button("Go Back") { Task { await model.goBack(to: asked.snapshot) } }
            Button("Cancel", role: .cancel) {}
        } message: { asked in
            Text((["Files, saved games and settings go back to \(Self.when(asked.snapshot)). How they are now is kept as a snapshot."] + asked.notes).joined(separator: "\n\n"))
        }
        .confirmationDialog("Delete “\(doomed?.title ?? "")”?", isPresented: Binding { doomed != nil } set: { if !$0 { doomed = nil } }, presenting: doomed) { snapshot in
            Button("Delete Snapshot", role: .destructive) { Task { await model.deleteSnapshot(snapshot) } }
            Button("Cancel", role: .cancel) {}
        } message: { snapshot in
            Text("It was taken \(Self.when(snapshot)). The bottle stays as it is, but you can't go back to this any more.")
        }
    }

    @ViewBuilder private var list: some View {
        if shown.snapshots.isEmpty {
            Text("There are none yet.").foregroundStyle(.secondary)
        } else {
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(shown.snapshots) { snapshot in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(snapshot.title).lineLimit(1)
                                Text(Self.when(snapshot)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Go Back…") { model.askToGoBack(to: snapshot) }.disabled(shown.isBusy || isRunning)
                                .accessibilityLabel("Go back to \(snapshot.title)")
                            Button("Delete…", role: .destructive) { doomed = snapshot }.disabled(shown.isBusy)
                                .accessibilityLabel("Delete \(snapshot.title)")
                        }
                    }
                }
            }
            .frame(height: min(CGFloat(shown.snapshots.count) * 44, 220))
        }
    }

    private func take() {
        guard !shown.isBusy, !isRunning else { return }
        let text = name
        name = ""
        Task { await model.takeSnapshot(named: text) }
    }

    private static func when(_ snapshot: Snapshot) -> String { snapshot.date.formatted(date: .abbreviated, time: .shortened) }
}
