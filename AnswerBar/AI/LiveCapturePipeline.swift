import AnswerBarKit
import Foundation
import OSLog

/// Immutable snapshot of everything one capture needs, taken on the main actor.
nonisolated struct CapturePlan: Sendable {
    var target: CaptureTarget
    var mode: PerformanceMode
    var runOCR: Bool
    var sendOCRText: Bool
    var redactPersonalData: Bool
    var maskMenuBar: Bool
    var webVerification: Bool
    var primary: ModelTarget
    var verifiers: [ModelTarget]
    var adjudicator: ModelTarget?
    var studyIndex: SearchIndex?
    var studyDocuments: Set<UUID>
    var searchProvider: (any WebSearchProvider)?
}

/// Produces a plan for each capture (implemented by `AppServices` on the main actor).
protocol CapturePlanning: AnyObject, Sendable {
    func makePlan() async throws -> CapturePlan
}

/// The real capture → preprocess → retrieve → analyze → verify pipeline.
/// Runs off the main actor; each step checks for cancellation so a newer capture wins at once.
nonisolated struct LiveCapturePipeline: CapturePipeline {
    let planner: any CapturePlanning
    let engine: QuestionAnalysisEngine
    private let capturer = ScreenCaptureService()
    private let preprocessor = ImagePreprocessor()
    private static let log = Logger(subsystem: "app.answerbar.mac", category: "pipeline")

    init(planner: any CapturePlanning, engine: QuestionAnalysisEngine) {
        self.planner = planner
        self.engine = engine
    }

    /// Screenshot plus preprocessing (downscaling, OCR, masking, metadata-free JPEG). Only the small
    /// prepared image is kept, so a long batch does not hold full-resolution screenshots in memory.
    @concurrent
    func capture(sessionID: UUID) async throws -> any CapturedScreen {
        let plan = try await planner.makePlan()
        try Task.checkCancellation()

        let captured = try await capturer.capture(plan.target)
        try Task.checkCancellation()

        let prepared = try preprocessor.prepare(captured.image, options: .init(
            maxEdge: plan.mode.maxImageEdge,
            runOCR: plan.runOCR,
            redactPersonalData: plan.redactPersonalData,
            maskTopPoints: plan.maskMenuBar ? plan.target.menuBarHeight(forCaptured: captured.displayID) : 0,
            scale: captured.scale))
        Self.log.info("Capture prepared: \(prepared.image.pixelWidth, privacy: .public)×\(prepared.image.pixelHeight, privacy: .public), \(prepared.image.data.count, privacy: .public) bytes, redactions: \(prepared.redactionCount, privacy: .public)")
        return LiveCapturedScreen(plan: plan, image: prepared.image, ocrText: prepared.ocrText,
                                   displayName: captured.displayName, displayID: captured.displayID, engine: engine)
    }

    /// The error kind and the provider's own message, for remote troubleshooting. A refusal can quote
    /// screen content, and other error types are not vetted, so for those only the kind is given.
    nonisolated static func diagnostic(for error: Error) -> String {
        guard let providerError = error as? ProviderError else { return String(describing: type(of: error)) }
        let info = providerError.errorInfo
        if case .refusal = providerError { return "\(info.kind)" }
        return "\(info.kind): \(Redactor.redact(String(info.message.prefix(300))))"
    }

    static func gatherEvidence(for questions: [QuestionResult], using search: any WebSearchProvider) async -> [SourceReference] {
        let queries = questions.prefix(8).map { SearchQueryBuilder.query(for: $0) }.filter { !$0.isEmpty }
        let batches = await withTaskGroup(of: [SourceReference].self) { group in
            for query in queries {
                group.addTask { (try? await search.search(query, count: 3)) ?? [] }
            }
            var all: [[SourceReference]] = []
            for await batch in group { all.append(batch) }
            return all
        }
        var seen = Set<String>()
        return batches.flatMap { $0 }.filter { ref in
            guard let key = ref.url.flatMap(TextUtil.urlKey) else { return false }
            return seen.insert(key).inserted
        }
    }
}

/// A prepared screenshot plus the plan it was taken with; `analyze()` runs retrieval, the AI
/// analysis and verification. Each step checks for cancellation so a newer capture wins at once.
nonisolated struct LiveCapturedScreen: CapturedScreen {
    let plan: CapturePlan
    let image: ImagePayload
    let ocrText: String?
    let displayName: String?
    let displayID: UInt32?
    let engine: QuestionAnalysisEngine
    private static let log = Logger(subsystem: "app.answerbar.mac", category: "pipeline")

    @concurrent
    func analyze() async throws -> PipelineResult {
        try Task.checkCancellation()
        var passages: [StudyPassage] = []
        if let index = plan.studyIndex, !index.isEmpty, let ocr = ocrText, !ocr.isEmpty {
            passages = index.passages(for: ocr, allowedDocuments: plan.studyDocuments)
        }

        var input = AnalysisInput(image: image, ocrText: plan.sendOCRText ? ocrText : nil,
                                  studyPassages: passages, mode: plan.mode, webSearchRequested: plan.webVerification)
        var output = try await analyze(input)

        // Standalone search fallback: only when verification is on, the provider did not search,
        // and the user configured a search API. Only short question text is sent to it.
        if plan.webVerification, !output.verification.webSearchPerformed, let search = plan.searchProvider,
           !output.questions.isEmpty {
            try Task.checkCancellation()
            let evidence = await LiveCapturePipeline.gatherEvidence(for: output.questions, using: search)
            if !evidence.isEmpty {
                input = AnalysisInput(image: input.image, ocrText: input.ocrText, studyPassages: input.studyPassages,
                                      mode: input.mode, webSearchRequested: true, webEvidence: evidence,
                                      webEvidenceSource: search.name)
                output = try await analyze(input)
            }
        }
        return PipelineResult(displayName: displayName, displayID: displayID, output: output)
    }

    private func analyze(_ input: AnalysisInput) async throws -> AnalysisOutput {
        do {
            if plan.verifiers.isEmpty {
                return try await engine.analyze(input, provider: plan.primary.provider, model: plan.primary.model)
            }
            return try await MultiModelVerificationEngine(engine: engine)
                .analyze(input, primary: plan.primary, others: plan.verifiers, adjudicator: plan.adjudicator)
        } catch {
            Self.log.error("Analysis failed with \(plan.primary.model, privacy: .public): \(LiveCapturePipeline.diagnostic(for: error), privacy: .public)")
            throw error
        }
    }
}
