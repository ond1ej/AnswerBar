import AnswerBarKit
import SwiftUI

/// One batch screenshot: its answers, or its progress or problem.
struct BatchItemView: View {
    let item: BatchItem
    /// The numbers the menu bar shows for this screenshot's questions, in order.
    let numbers: [String]
    /// The question shown in the menu bar, when it belongs to this screenshot.
    let activeQuestionIndex: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Screenshot \(item.number)")
                .font(.title3.weight(.semibold))
            switch item.status {
            case .capturing, .waiting, .analyzing:
                Label {
                    Text(progressText)
                } icon: {
                    ProgressView().controlSize(.small)
                }
                .foregroundStyle(.secondary)
            case .noQuestions:
                Label("No supported question was found.", systemImage: "questionmark.square.dashed")
                    .foregroundStyle(.secondary)
            case .failed(let info):
                Label(info.message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            case .cancelled:
                Label("Cancelled", systemImage: "xmark.circle")
                    .foregroundStyle(.secondary)
            case .ready:
                VerificationSummaryView(provider: item.provider, summary: item.verification,
                                        date: item.capturedAt, unsupportedCount: item.unsupportedQuestionCount)
                ForEach(Array(item.questions.enumerated()), id: \.element.id) { index, question in
                    QuestionResultView(question: numbered(question, at: index), isActive: index == activeQuestionIndex)
                }
            }
        }
    }

    private var progressText: String {
        switch item.status {
        case .capturing: "Capturing…"
        case .waiting: "Waiting for a free analysis slot…"
        default: "Analyzing…"
        }
    }

    /// Shows the question under the same number as the menu bar.
    private func numbered(_ question: QuestionResult, at index: Int) -> QuestionResult {
        guard numbers.indices.contains(index) else { return question }
        var shown = question
        shown.displayNumber = numbers[index]
        return shown
    }
}
