import AnswerBarKit
import SwiftUI

/// Details of a batch: every screenshot in capture order, with its answers or the reason it has none.
struct BatchResultsView: View {
    let batch: CaptureBatch

    var body: some View {
        if batch.items.isEmpty {
            ContentUnavailableView("Batch mode is on", systemImage: "rectangle.stack",
                                   description: Text("Capture each question, then finish the batch to see the answers in order."))
        } else {
            let entries = batch.entries
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    Text(summary)
                        .font(.headline)
                    ForEach(batch.items) { item in
                        BatchItemView(item: item,
                                      numbers: entries.filter { $0.itemID == item.id }.map(\.displayNumber),
                                      activeQuestionIndex: activeQuestionIndex(in: item))
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var summary: String {
        let count = batch.capturedCount
        let screenshots = "\(count) screenshot\(count == 1 ? "" : "s")"
        if batch.isCollecting { return "Batch mode: \(screenshots) so far" }
        return batch.analyzedCount < count ? "\(batch.analyzedCount) of \(screenshots) analyzed" : "Batch of \(screenshots)"
    }

    private func activeQuestionIndex(in item: BatchItem) -> Int? {
        guard !batch.isCollecting, let position = batch.position, position.itemID == item.id else { return nil }
        return position.questionIndex
    }
}
