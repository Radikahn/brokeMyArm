import BrokeMyArmCore
import SwiftUI

/// Where a game's files are, on its page, with a way to move them.
struct MoveRow: View {
    let entry: GameEntry
    let model: AppModel
    let isBusy: Bool

    var body: some View {
        LabeledContent("Location") {
            Button("Move…") { model.startMoving(entry.id) }.disabled(isBusy).help(isBusy ? "Quit the game first" : "Move it to another folder or disk")
        }
    }
}

/// Choose a place, see what happens, and move.
struct MoveSheet: View {
    let move: MoveModel
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Move \(move.name)").font(.title2.weight(.semibold))
            if let result = move.result {
                Text("It's now in \(result.folder.path).").textSelection(.enabled)
                if let old = result.old { FootNote(text: old.message, isWarning: true) }
                HStack {
                    Spacer()
                    Button("Done") { model.closeMove() }.keyboardShortcut(.defaultAction)
                }
            } else {
                Text("Saved games and settings stay in the bottle, unless the game keeps them in its own folder.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !move.isMoving { places }
                summary
                if let problem = move.problem { FootNote(text: problem, isWarning: true) }
                if let step = move.progress { MoveProgress(step: step) }
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { model.cancelMove() }.keyboardShortcut(.cancelAction)
                    Button("Move") { model.move() }.keyboardShortcut(.defaultAction)
                        .disabled(move.plan?.estimate.fits != true || move.isMoving)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled(move.isMoving)
    }

    private var places: some View {
        HStack {
            Button("Choose Folder…") { chooseFolder() }
            if !move.isInBottle { Button("Into Its Bottle") { model.chooseDestination(.bottle) } }
        }
    }

    @ViewBuilder private var summary: some View {
        if let plan = move.plan {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("From") { path(plan.from) }
                LabeledContent("To") { path(plan.to) }
                LabeledContent("Size") {
                    Text(plan.size.formatted(.byteCount(style: .file)) + (plan.isInstant ? ", takes no space on the same disk" : ", copied and then compared"))
                }
                if !plan.alsoMoves.isEmpty { FootNote(text: "In the same folder, so they move along: \(plan.alsoMoves.joined(separator: ", ")).") }
                FootNote(text: plan.deletesOriginal ? "The old folder is deleted after the new one was checked."
                         : "The old folder stays, because BrokeMyArm didn't make it or something else uses it.")
                ForEach(plan.notes, id: \.self) { FootNote(text: $0.message, isWarning: true) }
                if !plan.estimate.fits {
                    FootNote(text: CoreError.notEnoughSpace(needed: plan.estimate.needed, available: plan.estimate.available).description, isWarning: true)
                }
            }
        } else if move.isPlanning {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Looking at the game's files…").foregroundStyle(.secondary)
            }
        }
    }

    private func path(_ url: URL) -> some View {
        Text(url.path).lineLimit(2).truncationMode(.middle).textSelection(.enabled).help(url.path)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.message = "Choose a folder for games. The game gets a folder of its own in it."
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.begin { response in
            if response == .OK, let url = panel.url { model.chooseDestination(.folder(url)) }
        }
    }
}

private struct MoveProgress: View {
    let step: BottleProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch step {
            case .copying(let copy?): bar("Copying", copy)
            case .checking(let copy): bar("Checking the copy", copy)
            default:
                ProgressView().progressViewStyle(.linear)
                Text(step.message + "…")
            }
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func bar(_ title: String, _ copy: CopyProgress) -> some View {
        ProgressView(value: copy.fraction)
        Text("\(title): \(copy.copied.formatted(.byteCount(style: .file))) of \(copy.total.formatted(.byteCount(style: .file)))").monospacedDigit()
    }
}
