import AnswerBarKit
import SwiftUI

/// Details of the active capture session or batch (live: updates when a new capture replaces it).
struct CurrentResultsView: View {
    @Environment(CaptureSessionManager.self) private var manager

    var body: some View {
        Group {
            if let batch = manager.activeBatch {
                BatchResultsView(batch: batch)
            } else if let session = manager.activeSession {
                switch session.phase {
                case .ready:
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            VerificationSummaryView(provider: session.provider, summary: session.verification,
                                                    date: session.createdAt, unsupportedCount: session.unsupportedQuestionCount)
                            ForEach(Array(session.questions.enumerated()), id: \.element.id) { index, question in
                                QuestionResultView(question: question, isActive: index == session.activeIndex)
                            }
                        }
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                case .error(let info):
                    ContentUnavailableView(info.message, systemImage: "exclamationmark.triangle",
                                           description: Text(info.recovery ?? ""))
                default:
                    ContentUnavailableView(session.phase.label, systemImage: "text.viewfinder")
                }
            } else {
                ContentUnavailableView("No results", systemImage: "text.viewfinder",
                                       description: Text("Press your Capture and Analyze shortcut."))
            }
        }
        .frame(minWidth: 480, minHeight: 360)
    }
}
