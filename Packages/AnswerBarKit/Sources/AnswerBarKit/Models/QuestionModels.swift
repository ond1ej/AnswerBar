import Foundation

/// The kind of question AnswerBar can answer. Open-ended questions are detected
/// but never answered in version 1.
public enum QuestionType: String, Codable, Sendable, CaseIterable {
    case singleChoice = "single_choice"
    case multipleChoice = "multiple_choice"
    case trueFalse = "true_false"
}

/// How the answer labels shown in the menu bar were derived.
public enum LabelStyle: String, Codable, Sendable {
    /// Original alphabetic labels preserved (A, B, C… or a, b, c…).
    case alphabetic
    /// Original numeric labels preserved (1, 2, 3…).
    case numeric
    /// No usable visible labels; letters assigned in visual reading order.
    case assignedAlphabetic
    /// Binary true/false question mapped to T / F.
    case trueFalse
}

/// One answer option of a detected question, in visual reading order.
public struct AnswerOption: Codable, Sendable, Hashable, Identifiable {
    /// Stable identifier inside its question: "o1", "o2", … in visual order.
    public var id: String
    /// The label exactly as the model reported it on screen ("a)", "2.", "" when none).
    public var originalLabel: String
    /// The deterministic label AnswerBar displays.
    public var displayLabel: String
    public var text: String

    public init(id: String, originalLabel: String, displayLabel: String, text: String) {
        self.id = id
        self.originalLabel = originalLabel
        self.displayLabel = displayLabel
        self.text = text
    }
}

/// Where the evidence for an answer came from. Never claims more than happened.
public enum VerificationStatus: String, Codable, Sendable, CaseIterable {
    /// A web search ran for this capture and returned the exact page this answer cites.
    case webVerified = "web_verified"
    /// Supported by passages from the user's Study Library.
    case studyMaterial = "study_material"
    /// Several models agreed independently.
    case multiModelAgreement = "multi_model_agreement"
    /// Models disagreed; an adjudicator decided using the evidence.
    case adjudicated = "adjudicated"
    /// The answer rests on the model's own knowledge or reasoning only.
    case modelInference = "model_inference"
    /// No answer could be determined.
    case unresolved = "unresolved"

    public var displayName: String {
        switch self {
        case .webVerified: "Web verified"
        case .studyMaterial: "Study material"
        case .multiModelAgreement: "Models agree"
        case .adjudicated: "Adjudicated disagreement"
        case .modelInference: "Model inference"
        case .unresolved: "Unresolved"
        }
    }
}

public enum CompletionStatus: String, Codable, Sendable {
    case complete
    /// Cut off or unreadable: answers are never shown for it.
    case incomplete
}

public enum SourceKind: String, Codable, Sendable {
    case web
    case studyMaterial = "study_material"
}

/// A source that was actually returned by a provider or the local library.
public struct SourceReference: Codable, Sendable, Hashable {
    public var kind: SourceKind
    public var title: String
    /// Only http(s) URLs are kept.
    public var url: String?
    public var snippet: String?

    public init(kind: SourceKind, title: String, url: String? = nil, snippet: String? = nil) {
        self.kind = kind
        self.title = title
        self.url = url
        self.snippet = snippet
    }
}

/// One model's verdict, retained when multi-model verification runs.
public struct ModelVerdict: Codable, Sendable, Hashable {
    public var providerName: String
    public var model: String
    /// Display labels this model chose (empty when it failed or was unresolved).
    public var answerLabels: [String]
    public var explanation: String
    public var failed: Bool
    public var failureReason: String?

    public init(providerName: String, model: String, answerLabels: [String], explanation: String,
                failed: Bool = false, failureReason: String? = nil) {
        self.providerName = providerName
        self.model = model
        self.answerLabels = answerLabels
        self.explanation = explanation
        self.failed = failed
        self.failureReason = failureReason
    }
}

/// A validated, display-ready question result.
public struct QuestionResult: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    /// The question number visible on screen, if any. Never invented.
    public var originalNumber: String?
    /// What the menu bar shows: the original number, or a session-local one.
    public var displayNumber: String
    public var text: String
    public var type: QuestionType
    public var labelStyle: LabelStyle
    public var options: [AnswerOption]
    /// Suggested option IDs, sorted by the original option order.
    public var suggestedOptionIDs: [String]
    public var explanation: String
    public var sources: [SourceReference]
    public var verification: VerificationStatus
    public var completion: CompletionStatus
    /// Per-model verdicts when multi-model verification ran.
    public var verdicts: [ModelVerdict]
    /// Present when the model reported the question as cut off.
    public var incompleteReason: String?

    public init(id: UUID = UUID(), originalNumber: String?, displayNumber: String, text: String,
                type: QuestionType, labelStyle: LabelStyle, options: [AnswerOption],
                suggestedOptionIDs: [String], explanation: String, sources: [SourceReference],
                verification: VerificationStatus, completion: CompletionStatus,
                verdicts: [ModelVerdict] = [], incompleteReason: String? = nil) {
        self.id = id
        self.originalNumber = originalNumber
        self.displayNumber = displayNumber
        self.text = text
        self.type = type
        self.labelStyle = labelStyle
        self.options = options
        self.suggestedOptionIDs = suggestedOptionIDs
        self.explanation = explanation
        self.sources = sources
        self.verification = verification
        self.completion = completion
        self.verdicts = verdicts
        self.incompleteReason = incompleteReason
    }

    /// Display labels of the suggested answers, in original option order.
    public var displayAnswerLabels: [String] {
        options.filter { suggestedOptionIDs.contains($0.id) }.map(\.displayLabel)
    }

    /// True when the question is complete and has at least one suggested answer.
    public var isResolved: Bool {
        completion == .complete && !suggestedOptionIDs.isEmpty
    }
}
