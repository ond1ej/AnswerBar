import AnswerBarKit
import Foundation

/// Builders for test data shared by the app-hosted tests.
enum Fixtures {
    /// A question with options labeled `labels`, suggesting the options whose labels are in `answers`.
    static func question(number: String = "5", text: String = "Which option is correct?",
                         type: QuestionType = .singleChoice, labels: [String] = ["A", "B", "C", "D", "E"],
                         answers: [String], completion: CompletionStatus = .complete) -> QuestionResult {
        let options = labels.enumerated().map { index, label in
            AnswerOption(id: "o\(index)", originalLabel: label, displayLabel: label, text: "Option \(label)")
        }
        let suggested = options.filter { answers.contains($0.displayLabel) }.map(\.id)
        return QuestionResult(originalNumber: number, displayNumber: number, text: text, type: type,
                              labelStyle: .alphabetic, options: options, suggestedOptionIDs: suggested,
                              explanation: "", sources: [],
                              verification: suggested.isEmpty ? .unresolved : .modelInference,
                              completion: completion)
    }

    static func readySession(_ questions: [QuestionResult], activeIndex: Int = 0, activePage: Int = 0) -> CaptureSession {
        CaptureSession(phase: .ready, questions: questions, activeIndex: activeIndex, activePage: activePage)
    }

    static func completed(id: UUID = UUID(), createdAt: Date = Date(), provider: String = "OpenAI",
                          model: String = "gpt-test", questions: [QuestionResult]) -> CompletedSession {
        CompletedSession(id: id, createdAt: createdAt, completedAt: createdAt, displayName: "Built-in Display",
                         provider: ProviderInfo(providerID: provider.lowercased(), providerName: provider,
                                                model: model, authMethod: "apiKey"),
                         questions: questions, verification: nil, unsupportedQuestionCount: 0)
    }

    /// A fresh empty directory under the (sandboxed) temporary directory.
    static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("AnswerBarTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
