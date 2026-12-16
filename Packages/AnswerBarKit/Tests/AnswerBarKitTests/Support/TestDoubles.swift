import Foundation
@testable import AnswerBarKit

/// Scripted provider: returns queued results in order and records every request.
final class ScriptedProvider: AIProvider, @unchecked Sendable {
    let kind: ProviderKind
    let capabilities: ProviderCapabilities
    private let lock = NSLock()
    private var queue: [Result<ProviderResponse, ProviderError>]
    private(set) var requests: [CompletionRequest] = []

    init(kind: ProviderKind = .anthropic, nativeSchema: Bool = true, nativeSearch: Bool = true,
         responses: [Result<ProviderResponse, ProviderError>]) {
        self.kind = kind
        self.capabilities = ProviderCapabilities(visionInput: true, nativeStructuredOutput: nativeSchema,
                                                 nativeWebSearch: nativeSearch, streaming: false,
                                                 reasoningConfiguration: true, usageReporting: true,
                                                 modelListing: true, authMethod: .apiKey)
        self.queue = responses
    }

    var callCount: Int { lock.withLock { requests.count } }

    func listModels() async throws -> [ModelInfo] { [ModelInfo(id: "mock-model", displayName: "Mock")] }

    func complete(_ request: CompletionRequest) async throws -> ProviderResponse {
        let next: Result<ProviderResponse, ProviderError> = lock.withLock {
            requests.append(request)
            return queue.isEmpty ? .failure(.invalidResponse("script exhausted")) : queue.removeFirst()
        }
        return try next.get()
    }
}

enum Fixture {
    static let image = ImagePayload(data: Data([0xFF, 0xD8, 0xFF]), mimeType: "image/jpeg", pixelWidth: 10, pixelHeight: 10)

    static func input(mode: PerformanceMode = .balanced, web: Bool = false, ocr: String? = nil,
                      passages: [StudyPassage] = []) -> AnalysisInput {
        AnalysisInput(image: image, ocrText: ocr, studyPassages: passages, mode: mode, webSearchRequested: web)
    }

    static func question(_ number: String, labels: [String] = ["A", "B", "C", "D"], texts: [String]? = nil,
                         type: String = "single_choice", positions: [Int], status: String = "answered",
                         evidence: String = "model_knowledge", urls: [String] = []) -> [String: Any] {
        let optionTexts = texts ?? labels.map { "Text \($0)" }
        return [
            "visible_number": number, "question_text": "Question \(number)?", "question_type": type,
            "is_complete": true, "incomplete_reason": "",
            "options": zip(labels, optionTexts).map { ["visible_label": $0, "text": $1, "truth_value": "none"] },
            "correct_option_positions": positions,
            "correct_option_texts": positions.compactMap { optionTexts.indices.contains($0 - 1) ? optionTexts[$0 - 1] : nil },
            "answer_status": status, "explanation": "Because.", "evidence_type": evidence,
            "source_urls": urls, "used_study_passage_ids": [String]()
        ]
    }

    static func json(_ questions: [[String: Any]]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: ["questions": questions], options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    static func response(_ questions: [[String: Any]], searched: Bool = false,
                         sources: [SourceReference] = [], model: String = "mock-model") -> Result<ProviderResponse, ProviderError> {
        .success(ProviderResponse(text: json(questions), sources: sources, webSearchPerformed: searched,
                                  usage: TokenUsage(inputTokens: 100, outputTokens: 50), modelUsed: model))
    }
}

/// Pipeline whose runs complete only when the test resolves them.
final class ControlledPipeline: CapturePipeline, @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [UUID: CheckedContinuation<PipelineResult, Error>] = [:]
    private var started: [UUID] = []
    private var captureFailure: Error?
    private var holdsCaptures = false
    private var heldCaptures: [UUID: CheckedContinuation<Void, Never>] = [:]

    /// When set, every capture step fails with this error (e.g. a missing permission).
    func failCaptures(with error: Error?) { lock.withLock { captureFailure = error } }

    /// From now on each capture step waits until the test calls `releaseCapture(_:)` for it.
    func holdCaptures() { lock.withLock { holdsCaptures = true } }
    func isCaptureHeld(_ id: UUID) -> Bool { lock.withLock { heldCaptures[id] != nil } }
    func releaseCapture(_ id: UUID) {
        let continuation = lock.withLock { heldCaptures.removeValue(forKey: id) }
        continuation?.resume()
    }

    /// The capture step returns at once (unless held); `analyze()` waits until the test resolves or fails it.
    func capture(sessionID: UUID) async throws -> any CapturedScreen {
        if lock.withLock({ holdsCaptures }) {
            await withCheckedContinuation { continuation in
                lock.withLock { heldCaptures[sessionID] = continuation }
            }
        }
        if let error = lock.withLock({ captureFailure }) { throw error }
        return ControlledCapture(id: sessionID, pipeline: self)
    }

    fileprivate func waitForResolution(_ id: UUID) async throws -> PipelineResult {
        // Deliberately ignores cancellation, so a superseded analysis can still "return late".
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock {
                pending[id] = continuation
                started.append(id)
            }
        }
    }

    func isPending(_ id: UUID) -> Bool { lock.withLock { pending[id] != nil } }

    func resolve(_ id: UUID, questions: [QuestionResult]) {
        let continuation = lock.withLock { pending.removeValue(forKey: id) }
        let output = AnalysisOutput(questions: questions, unsupportedCount: 0,
                                    provider: ProviderInfo(providerID: "mock", providerName: "Mock", model: "m", authMethod: "api_key"),
                                    verification: VerificationSummary(), usage: nil, issues: [], providerSources: [])
        continuation?.resume(returning: PipelineResult(displayName: "Built-in Display", displayID: 1, output: output))
    }

    func fail(_ id: UUID, with error: Error) {
        let continuation = lock.withLock { pending.removeValue(forKey: id) }
        continuation?.resume(throwing: error)
    }
}

private struct ControlledCapture: CapturedScreen {
    let id: UUID
    let pipeline: ControlledPipeline
    var displayName: String? { "Built-in Display" }
    var displayID: UInt32? { 1 }
    func analyze() async throws -> PipelineResult { try await pipeline.waitForResolution(id) }
}

actor RecordingHistory: HistorySink {
    private(set) var stored: [CompletedSession] = []
    func store(_ session: CompletedSession) async throws { stored.append(session) }
}

/// `printed: false` models a question that shows no number on screen.
func makeQuestion(_ number: String, labels: [String], answers: [String], printed: Bool = true) -> QuestionResult {
    let options = labels.enumerated().map { AnswerOption(id: "o\($0 + 1)", originalLabel: $1, displayLabel: $1, text: "Text \($1)") }
    return QuestionResult(originalNumber: printed ? number : nil, displayNumber: number, text: "Q\(number)", type: answers.count > 1 ? .multipleChoice : .singleChoice,
                          labelStyle: .alphabetic, options: options,
                          suggestedOptionIDs: options.filter { answers.contains($0.displayLabel) }.map(\.id),
                          explanation: "", sources: [], verification: .modelInference, completion: .complete)
}

/// Polls until `condition` holds (max ~2 s).
@MainActor
func eventually(_ condition: @MainActor () -> Bool) async {
    for _ in 0..<200 {
        if condition() { return }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
}
