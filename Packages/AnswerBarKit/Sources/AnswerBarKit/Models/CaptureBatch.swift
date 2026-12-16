import Foundation

/// One screenshot in a batch and what came out of it.
public struct BatchItem: Identifiable, Sendable, Hashable {
    public enum Status: Sendable, Hashable {
        case capturing
        /// Captured; waiting for a free analysis slot.
        case waiting
        case analyzing
        case ready
        case noQuestions
        case failed(AppErrorInfo)
        case cancelled

        public var isBusy: Bool { self == .capturing || self == .waiting || self == .analyzing }
    }

    public let id: UUID
    /// Position in the batch, from 1, in the order the screenshots were taken.
    public let number: Int
    public let capturedAt: Date
    public var status: Status
    public var displayName: String?
    public var provider: ProviderInfo?
    public var questions: [QuestionResult]
    public var verification: VerificationSummary?
    public var unsupportedQuestionCount: Int

    public init(id: UUID = UUID(), number: Int, capturedAt: Date, status: Status = .capturing,
                displayName: String? = nil, provider: ProviderInfo? = nil, questions: [QuestionResult] = [],
                verification: VerificationSummary? = nil, unsupportedQuestionCount: Int = 0) {
        self.id = id
        self.number = number
        self.capturedAt = capturedAt
        self.status = status
        self.displayName = displayName
        self.provider = provider
        self.questions = questions
        self.verification = verification
        self.unsupportedQuestionCount = unsupportedQuestionCount
    }
}

/// One place in a batch's answer list: a question, or a screenshot that has no question to show
/// (still being analyzed, failed, or nothing found).
public struct BatchEntry: Sendable, Hashable {
    public var itemID: UUID
    public var itemNumber: Int
    /// Index of the question within its screenshot (0 for a screenshot without questions).
    public var questionIndex: Int
    /// Position in the answer list, from 1.
    public var ordinal: Int
    /// The number printed on screen; otherwise the position in the list, as "#n" when other
    /// questions in the batch show printed numbers, so an assigned number never looks printed.
    public var displayNumber: String
    public var question: QuestionResult?
    public var status: BatchItem.Status
}

/// Screenshots taken in batch mode. They are analyzed in the background while the user keeps
/// capturing; once the batch is finished, the answers are shown one at a time in capture order.
public struct CaptureBatch: Identifiable, Sendable, Hashable {
    /// The shown answer: a screenshot, a question in it, and the page of a very large answer set.
    public struct Position: Sendable, Hashable {
        public var itemID: UUID
        public var questionIndex: Int
        public var page: Int

        public init(entry: BatchEntry) {
            itemID = entry.itemID
            questionIndex = entry.questionIndex
            page = 0
        }
    }

    public let id: UUID
    public let startedAt: Date
    /// True while the user is still taking screenshots.
    public var isCollecting: Bool
    public var items: [BatchItem]
    /// Nil while collecting. A position names a screenshot, so it stays put when results arrive.
    public var position: Position?

    public init(id: UUID = UUID(), startedAt: Date, isCollecting: Bool = true, items: [BatchItem] = [],
                position: Position? = nil) {
        self.id = id
        self.startedAt = startedAt
        self.isCollecting = isCollecting
        self.items = items
        self.position = position
    }

    /// The answer list in capture order, one entry per question (or per screenshot without one).
    public var entries: [BatchEntry] {
        let anyPrinted = items.contains { $0.questions.contains { $0.originalNumber != nil } }
        var result: [BatchEntry] = []
        for item in items {
            let questions: [QuestionResult?] = item.questions.isEmpty ? [nil] : item.questions
            for (index, question) in questions.enumerated() {
                let ordinal = result.count + 1
                let number = question?.originalNumber ?? (anyPrinted ? "#\(ordinal)" : "\(ordinal)")
                result.append(BatchEntry(itemID: item.id, itemNumber: item.number, questionIndex: index,
                                         ordinal: ordinal, displayNumber: number, question: question,
                                         status: item.status))
            }
        }
        return result
    }

    public var activeEntryIndex: Int? {
        guard let position else { return nil }
        return entries.firstIndex { $0.itemID == position.itemID && $0.questionIndex == position.questionIndex }
    }

    public var activeEntry: BatchEntry? {
        guard let index = activeEntryIndex else { return nil }
        return entries[index]
    }

    public var capturedCount: Int { items.count }
    public var analyzedCount: Int { items.filter { !$0.status.isBusy }.count }
}
