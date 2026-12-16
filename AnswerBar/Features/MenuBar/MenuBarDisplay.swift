import AnswerBarKit
import Foundation

/// One answer marker in the menu bar.
nonisolated enum AnswerMark: Equatable, Sendable {
    case label(String)
    /// The model could not determine an answer reliably.
    case unresolved
    /// The question was cut off or unreadable on screen.
    case incomplete
    /// Batch mode: this screenshot is still being taken or analyzed.
    case pending
    /// Batch mode: capturing or analyzing this screenshot failed, or was cancelled.
    case failed
    /// Batch mode: no supported question was found on this screenshot.
    case noQuestion
}

/// What the answer status item shows.
nonisolated enum MenuBarDisplay: Equatable, Sendable {
    case hidden
    case status(symbol: String, text: String, accessibility: String)
    case answer(number: String, marks: [AnswerMark], page: Int, pageCount: Int, accessibility: String)

    /// Maps the session manager's state to the menu bar.
    static func make(session: CaptureSession?, answersPerPage: Int) -> MenuBarDisplay {
        guard let session else { return .hidden }
        switch session.phase {
        case .idle, .cancelled:
            return .hidden
        case .capturing:
            return .status(symbol: "camera.viewfinder", text: "Capturing", accessibility: "AnswerBar is capturing the screen")
        case .analyzing:
            return .status(symbol: "text.viewfinder", text: "Analyzing", accessibility: "AnswerBar is analyzing the questions")
        case .noQuestionsFound:
            return .status(symbol: "questionmark.square.dashed", text: "No questions",
                           accessibility: "No supported questions were found")
        case .permissionRequired:
            return .status(symbol: "lock.shield", text: "Permission needed",
                           accessibility: "AnswerBar needs Screen Recording permission")
        case .error(let info):
            return .status(symbol: "exclamationmark.triangle", text: shortErrorText(info.kind),
                           accessibility: "AnswerBar error: \(info.message)")
        case .ready:
            guard let question = session.activeQuestion else {
                return .status(symbol: "questionmark.square.dashed", text: "No questions",
                               accessibility: "No supported questions were found")
            }
            return answer(for: question, page: session.activePage, perPage: answersPerPage,
                          position: session.activeIndex + 1, total: session.questions.count)
        }
    }

    /// Batch mode: a screenshot counter while collecting, then the shown answer in capture order.
    /// Answers that are still on their way show a placeholder that fills in where it stands.
    static func make(batch: CaptureBatch, answersPerPage: Int) -> MenuBarDisplay {
        if batch.isCollecting {
            let count = batch.capturedCount
            let anyFailed = batch.items.contains { if case .failed = $0.status { true } else { false } }
            return .status(symbol: anyFailed ? "exclamationmark.triangle" : "rectangle.stack",
                           text: count == 0 ? "Batch" : "Batch \(count)",
                           accessibility: "Batch mode is on: \(count) screenshot\(count == 1 ? "" : "s") taken, "
                               + "\(batch.analyzedCount) analyzed\(anyFailed ? ", some failed" : "")")
        }
        let entries = batch.entries
        guard let index = batch.activeEntryIndex, let page = batch.position?.page else { return .hidden }
        let entry = entries[index]
        if let question = entry.question {
            return answer(for: question, page: page, perPage: answersPerPage, position: entry.ordinal, total: entries.count)
        }
        let mark: AnswerMark
        let reason: String
        switch entry.status {
        case .capturing, .waiting, .analyzing:
            (mark, reason) = (.pending, "still being analyzed")
        case .noQuestions, .ready:
            (mark, reason) = (.noQuestion, "no question found")
        case .failed(let info):
            (mark, reason) = (.failed, "failed: \(info.message)")
        case .cancelled:
            (mark, reason) = (.failed, "cancelled")
        }
        return .answer(number: formattedNumber(entry.displayNumber), marks: [mark], page: 0, pageCount: 1,
                       accessibility: "Screenshot \(entry.itemNumber): \(reason), \(entry.ordinal) of \(entries.count)")
    }

    static func answer(for question: QuestionResult, page: Int, perPage: Int, position: Int, total: Int) -> MenuBarDisplay {
        let number = formattedNumber(question.displayNumber)
        let spokenNumber = question.displayNumber
        let position = total > 1 ? ", \(position) of \(total)" : ""
        if question.completion == .incomplete {
            return .answer(number: number, marks: [.incomplete], page: 0, pageCount: 1,
                           accessibility: "Question \(spokenNumber): incomplete on screen, no answer\(position)")
        }
        let labels = question.displayAnswerLabels
        guard question.isResolved, !labels.isEmpty else {
            return .answer(number: number, marks: [.unresolved], page: 0, pageCount: 1,
                           accessibility: "Question \(spokenNumber): unresolved\(position)")
        }
        let perPage = max(1, perPage)
        let pageCount = Int((Double(labels.count) / Double(perPage)).rounded(.up))
        let safePage = min(max(page, 0), pageCount - 1)
        let visible = Array(labels[(safePage * perPage)..<min(labels.count, (safePage + 1) * perPage)])
        let spokenLabels = labels.map(spoken).joined(separator: ", ")
        let pageText = pageCount > 1 ? ", page \(safePage + 1) of \(pageCount)" : ""
        return .answer(number: number, marks: visible.map(AnswerMark.label), page: safePage, pageCount: pageCount,
                       accessibility: "Question \(spokenNumber): answer\(labels.count > 1 ? "s" : "") \(spokenLabels)\(pageText)\(position)")
    }

    /// "5" → "5."; keeps "3a)" or "Q4." as printed; long markers are shortened.
    static func formattedNumber(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let short = trimmed.count > 10 ? String(trimmed.prefix(9)) + "…" : trimmed
        guard let last = short.last else { return "" }
        return [".", ")", ":", "…"].contains(last) ? short : short + "."
    }

    private static func spoken(_ label: String) -> String {
        switch label {
        case "T": "True"
        case "F": "False"
        default: label
        }
    }

    private static func shortErrorText(_ kind: AppErrorInfo.Kind) -> String {
        switch kind {
        case .usageLimit: "Limit reached"
        case .rateLimited: "Rate limited"
        case .network, .timeout: "Offline"
        case .providerNotConfigured: "Setup needed"
        case .invalidCredentials, .authExpired: "Sign-in needed"
        default: "Error"
        }
    }
}
