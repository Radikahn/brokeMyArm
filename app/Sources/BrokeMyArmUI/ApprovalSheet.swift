import BrokeMyArmCore
import SwiftUI

/// An assistant's question. Only the person answers, and doing nothing means no.
public struct ApprovalSheet: View {
    let question: Approval
    let model: AppModel

    public init(question: Approval, model: AppModel) {
        self.question = question
        self.model = model
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label {
                Text(verbatim: question.title).font(.headline)
            } icon: {
                Image(systemName: "exclamationmark.shield.fill").font(.largeTitle).foregroundStyle(.orange)
            }
            Text(verbatim: question.message).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Text("Asked by \(question.client), an assistant. Only allow this if it's what you asked for.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Allow") { model.answer(question, isAllowed: true) }
                Button("Don't Allow") { model.answer(question, isAllowed: false) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onExitCommand { model.answer(question, isAllowed: false) }
        .interactiveDismissDisabled()
    }
}

extension View {
    /// Shows the oldest question that waits for an answer.
    func assistantQuestions(_ model: AppModel) -> some View {
        sheet(item: Binding { model.questions.first } set: { _ in }) { ApprovalSheet(question: $0, model: model) }
    }
}
