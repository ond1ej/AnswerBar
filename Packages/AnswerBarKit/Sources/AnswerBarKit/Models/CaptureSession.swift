import Foundation

/// User-facing error information. Contains no secrets.
public struct AppErrorInfo: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable {
        case permissionRequired
        case invalidCredentials
        case authExpired
        case notEligible
        case usageLimit
        case rateLimited
        case network
        case timeout
        case unsupportedModel
        case unsupportedCapability
        case invalidOutput
        case refusal
        case providerNotConfigured
        case displayUnavailable
        case captureFailed
        case storage
        case server
        case unknown
    }

    public var kind: Kind
    public var message: String
    public var recovery: String?

    public init(kind: Kind, message: String, recovery: String? = nil) {
        self.kind = kind
        self.message = message
        self.recovery = recovery
    }
}

/// The capture state machine:
/// idle → capturing → analyzing → ready | noQuestionsFound | permissionRequired | cancelled | error.
public enum CapturePhase: Sendable, Hashable {
    case idle
    case capturing
    case analyzing
    case ready
    case noQuestionsFound
    case permissionRequired
    case cancelled
    case error(AppErrorInfo)

    public var isBusy: Bool {
        self == .capturing || self == .analyzing
    }

    public var label: String {
        switch self {
        case .idle: "Idle"
        case .capturing: "Capturing"
        case .analyzing: "Analyzing"
        case .ready: "Ready"
        case .noQuestionsFound: "No questions found"
        case .permissionRequired: "Permission required"
        case .cancelled: "Cancelled"
        case .error: "Error"
        }
    }
}

/// Which provider and model produced a session's results.
public struct ProviderInfo: Codable, Sendable, Hashable {
    public var providerID: String
    public var providerName: String
    public var model: String
    public var authMethod: String

    public init(providerID: String, providerName: String, model: String, authMethod: String) {
        self.providerID = providerID
        self.providerName = providerName
        self.model = model
        self.authMethod = authMethod
    }
}

/// What verification actually happened for a capture.
public struct VerificationSummary: Codable, Sendable, Hashable {
    public var webSearchRequested: Bool
    public var webSearchPerformed: Bool
    public var webSearchUnavailableReason: String?
    public var studyPassagesUsed: Int
    public var multiModelEnabled: Bool
    public var modelsConsulted: [String]
    public var disagreements: Int
    public var notes: [String]

    public init(webSearchRequested: Bool = false, webSearchPerformed: Bool = false,
                webSearchUnavailableReason: String? = nil, studyPassagesUsed: Int = 0,
                multiModelEnabled: Bool = false, modelsConsulted: [String] = [],
                disagreements: Int = 0, notes: [String] = []) {
        self.webSearchRequested = webSearchRequested
        self.webSearchPerformed = webSearchPerformed
        self.webSearchUnavailableReason = webSearchUnavailableReason
        self.studyPassagesUsed = studyPassagesUsed
        self.multiModelEnabled = multiModelEnabled
        self.modelsConsulted = modelsConsulted
        self.disagreements = disagreements
        self.notes = notes
    }
}

/// One independent screen capture and everything derived from it.
public struct CaptureSession: Identifiable, Sendable, Hashable {
    public let id: UUID
    public let createdAt: Date
    public var displayName: String?
    public var displayID: UInt32?
    public var provider: ProviderInfo?
    public var phase: CapturePhase
    public var questions: [QuestionResult]
    public var activeIndex: Int
    /// Page of the active question's answers, for very large answer sets.
    public var activePage: Int
    public var verification: VerificationSummary?
    /// Questions the model saw but that are out of scope (open-ended).
    public var unsupportedQuestionCount: Int

    public init(id: UUID = UUID(), createdAt: Date = Date(), displayName: String? = nil,
                displayID: UInt32? = nil, provider: ProviderInfo? = nil, phase: CapturePhase = .capturing,
                questions: [QuestionResult] = [], activeIndex: Int = 0, activePage: Int = 0,
                verification: VerificationSummary? = nil, unsupportedQuestionCount: Int = 0) {
        self.id = id
        self.createdAt = createdAt
        self.displayName = displayName
        self.displayID = displayID
        self.provider = provider
        self.phase = phase
        self.questions = questions
        self.activeIndex = activeIndex
        self.activePage = activePage
        self.verification = verification
        self.unsupportedQuestionCount = unsupportedQuestionCount
    }

    public var activeQuestion: QuestionResult? {
        questions.indices.contains(activeIndex) ? questions[activeIndex] : nil
    }
}

/// A finished session handed to history. Built only from a session that reached a terminal
/// state with results; superseded sessions never produce one.
public struct CompletedSession: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var createdAt: Date
    public var completedAt: Date
    public var displayName: String?
    public var provider: ProviderInfo?
    public var questions: [QuestionResult]
    public var verification: VerificationSummary?
    public var unsupportedQuestionCount: Int

    public init(id: UUID, createdAt: Date, completedAt: Date, displayName: String?, provider: ProviderInfo?,
                questions: [QuestionResult], verification: VerificationSummary?, unsupportedQuestionCount: Int) {
        self.id = id
        self.createdAt = createdAt
        self.completedAt = completedAt
        self.displayName = displayName
        self.provider = provider
        self.questions = questions
        self.verification = verification
        self.unsupportedQuestionCount = unsupportedQuestionCount
    }
}
