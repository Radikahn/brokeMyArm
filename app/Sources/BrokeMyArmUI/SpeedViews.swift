import BrokeMyArmCore
import SwiftUI

/// How fast a game ran last, and whether the next play is measured. Rows of a form,
/// none when there is nothing to say.
struct SpeedRows: View {
    let key: SpeedKey
    let title: String
    let name: String
    let model: AppModel
    /// What has to be true when the person presses Play, for a game that a launcher starts.
    var condition: String?
    @State private var isExpanded: Bool

    init(key: SpeedKey, title: String, name: String, model: AppModel, condition: String? = nil, isExpanded: Bool = false) {
        self.key = key
        self.title = title
        self.name = name
        self.model = model
        self.condition = condition
        _isExpanded = State(initialValue: isExpanded)
    }

    var body: some View {
        let status = model.speed(key)
        if let report = status.report { results(report) }
        switch status.step {
        case .idle: EmptyView()
        case .waiting:
            LabeledContent {
                Button("Don't Measure") { model.cancelSpeedMeasurement(key) }.accessibilityLabel("Don't measure \(name)")
            } label: {
                Text("\(name) is measured the next time you press Play")
                Text([condition, "It counts from \(Int(model.speedSkip.components.seconds)) seconds after the first picture until you quit the game, with menus and loading screens."]
                    .compactMap { $0 }.joined(separator: " "))
            }
        case .recording(let step):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("\(step). Quit the game to see how it ran.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        if let problem = status.problem { FootNote(text: problem, isWarning: true) }
    }

    @ViewBuilder private func results(_ report: SpeedReport) -> some View {
        let verdict = SpeedVerdict(report)
        DisclosureRow(title: title, detail: verdict.summary, isWarning: !report.isQuiet, isExpanded: $isExpanded)
        if isExpanded {
            ForEach(verdict.findings, id: \.self) { finding in
                VStack(alignment: .leading, spacing: 2) {
                    Text(finding.what)
                    if !finding.advice.isEmpty { Text(finding.advice).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            FootNote(text: Self.facts(report))
        }
    }

    /// When and what was measured.
    static func facts(_ report: SpeedReport) -> String {
        let length = Duration.seconds(report.seconds.rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide, maximumUnitCount: 1))
        let size = report.width.flatMap { width in report.height.map { " in a window of \(width) × \($0)" } } ?? ""
        return "Measured \(report.started.formatted(date: .abbreviated, time: .shortened))\(size), over \(length)."
    }
}
