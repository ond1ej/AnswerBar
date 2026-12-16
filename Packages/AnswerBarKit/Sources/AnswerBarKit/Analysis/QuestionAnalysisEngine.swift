import Foundation

/// Everything one analysis needs. The image is already preprocessed and metadata-free.
public struct AnalysisInput: Sendable {
    public var image: ImagePayload
    public var ocrText: String?
    public var studyPassages: [StudyPassage]
    public var mode: PerformanceMode
    public var webSearchRequested: Bool
    /// Results AnswerBar itself retrieved from a standalone search API (for providers without native
    /// web search). In that case only these URLs can make an answer "web verified".
    public var webEvidence: [SourceReference]
    /// Name of the search service that produced `webEvidence`.
    public var webEvidenceSource: String?

    public init(image: ImagePayload, ocrText: String?, studyPassages: [StudyPassage], mode: PerformanceMode,
                webSearchRequested: Bool, webEvidence: [SourceReference] = [], webEvidenceSource: String? = nil) {
        self.image = image
        self.ocrText = ocrText
        self.studyPassages = studyPassages
        self.mode = mode
        self.webSearchRequested = webSearchRequested
        self.webEvidence = webEvidence.filter { $0.kind == .web && $0.url != nil }
        self.webEvidenceSource = webEvidenceSource
    }

    /// True when externally retrieved evidence replaces the provider's own search.
    var usesExternalEvidence: Bool { !webEvidence.isEmpty }
}

public struct AnalysisOutput: Sendable {
    public var questions: [QuestionResult]
    public var unsupportedCount: Int
    public var provider: ProviderInfo
    public var verification: VerificationSummary
    public var usage: TokenUsage?
    public var issues: [ValidationIssue]
    /// All web sources the provider returned for this capture.
    public var providerSources: [SourceReference]

    public init(questions: [QuestionResult], unsupportedCount: Int, provider: ProviderInfo,
                verification: VerificationSummary, usage: TokenUsage?, issues: [ValidationIssue],
                providerSources: [SourceReference]) {
        self.questions = questions
        self.unsupportedCount = unsupportedCount
        self.provider = provider
        self.verification = verification
        self.usage = usage
        self.issues = issues
        self.providerSources = providerSources
    }
}

/// Remembers, per provider and model, which optional features were rejected, so later
/// captures skip the failing attempt.
public actor CapabilityMemory {
    private var rejected: Set<String> = []
    public init() {}
    public func isRejected(_ capability: String, provider: ProviderKind, model: String) -> Bool {
        rejected.contains("\(provider.rawValue)|\(model)|\(capability)")
    }
    public func markRejected(_ capability: String, provider: ProviderKind, model: String) {
        rejected.insert("\(provider.rawValue)|\(model)|\(capability)")
    }
}

/// Runs one provider over a capture: builds prompts, calls the provider with bounded retries,
/// falls back when optional features are rejected, decodes and validates the result, and
/// re-asks with corrective feedback when the output is malformed or inconsistent.
public final class QuestionAnalysisEngine: Sendable {
    private let memory: CapabilityMemory
    private let transportRetry: RetryPolicy

    public init(memory: CapabilityMemory = CapabilityMemory(), transportRetry: RetryPolicy = RetryPolicy()) {
        self.memory = memory
        self.transportRetry = transportRetry
    }

    public func analyze(_ input: AnalysisInput, provider: any AIProvider, model: String) async throws -> AnalysisOutput {
        let kind = provider.kind
        let schemaRejected = await memory.isRejected("structured_output", provider: kind, model: model)
        let searchRejected = await memory.isRejected("web_search", provider: kind, model: model)
        var useSchema = provider.capabilities.nativeStructuredOutput && !schemaRejected
        var useSearch = input.webSearchRequested && provider.capabilities.nativeWebSearch && !searchRejected
            && !input.usesExternalEvidence
        var searchUnavailableReason: String? = nil
        if input.webSearchRequested && !provider.capabilities.nativeWebSearch {
            searchUnavailableReason = "\(provider.displayName) has no native web search."
        } else if input.webSearchRequested && !useSearch {
            searchUnavailableReason = "Web search was rejected earlier for \(model)."
        }

        var notes: [String] = []
        var correction: [String]? = nil
        var corrective = 0
        var totalUsage = TokenUsage()
        var best: (outcome: ValidationOutcome, response: ProviderResponse)? = nil

        while true {
            try Task.checkCancellation()
            let request = CompletionRequest(
                model: model, mode: input.mode,
                systemPrompt: PromptBuilder.systemPrompt(mode: input.mode, webSearch: useSearch, nativeSchema: useSchema,
                                                         hasStudyPassages: !input.studyPassages.isEmpty,
                                                         hasWebResults: input.usesExternalEvidence),
                userPrompt: PromptBuilder.userPrompt(ocrText: input.ocrText, passages: input.studyPassages,
                                                     webResults: input.webEvidence, correction: correction),
                image: input.image, webSearch: useSearch, useNativeSchema: useSchema)

            let response: ProviderResponse
            do {
                response = try await transportRetry.run { try await provider.complete(request) }
            } catch let error as ProviderError {
                if case .unsupportedCapability(let capability, let message) = error {
                    if capability == "web_search" && useSearch {
                        await memory.markRejected("web_search", provider: kind, model: model)
                        useSearch = false
                        searchUnavailableReason = "Rejected by provider: \(message)"
                        notes.append("Web search unavailable for \(model); analysed without it.")
                        continue
                    }
                    if capability == "structured_output" && useSchema {
                        await memory.markRejected("structured_output", provider: kind, model: model)
                        useSchema = false
                        notes.append("Native schema enforcement unavailable for \(model); used validated prompt-only JSON.")
                        continue
                    }
                }
                throw error
            }
            if let usage = response.usage { totalUsage = totalUsage + usage }

            // Decode.
            let raw: RawAnalysis
            do {
                raw = try JSONExtraction.decodeAnalysis(from: response.text)
            } catch {
                if corrective < input.mode.correctiveRetries {
                    corrective += 1
                    correction = ["The output was not a single valid JSON object matching the schema (\(error)). Return only the JSON object."]
                    continue
                }
                if let best { return finish(best, provider: provider, model: model, input: input, usage: totalUsage,
                                            searchUnavailableReason: searchUnavailableReason, useSearch: useSearch, notes: notes) }
                throw ProviderError.invalidResponse("The model did not return valid structured output after \(corrective + 1) attempts.")
            }

            // Validate.
            let context = ResultValidator.Context(webSearchPerformed: response.webSearchPerformed || input.usesExternalEvidence,
                                                  providerSources: response.sources + input.webEvidence,
                                                  studyPassages: input.studyPassages)
            let outcome = ResultValidator.validate(raw, context: context)
            if best == nil || outcome.issues.count < best!.outcome.issues.count {
                best = (outcome, response)
            }
            if !outcome.issues.isEmpty && corrective < input.mode.correctiveRetries {
                corrective += 1
                correction = outcome.issues.map { issue in
                    issue.questionIndex.map { "Question #\($0 + 1) in your list: \(issue.message)" } ?? issue.message
                }
                notes.append("Corrective retry \(corrective): \(outcome.issues.count) validation issue(s).")
                continue
            }
            return finish(best!, provider: provider, model: model, input: input, usage: totalUsage,
                          searchUnavailableReason: searchUnavailableReason, useSearch: useSearch, notes: notes)
        }
    }

    private func finish(_ best: (outcome: ValidationOutcome, response: ProviderResponse), provider: any AIProvider,
                        model: String, input: AnalysisInput, usage: TokenUsage, searchUnavailableReason: String?,
                        useSearch: Bool, notes: [String]) -> AnalysisOutput {
        var notes = notes
        if !best.outcome.issues.isEmpty {
            notes.append("\(best.outcome.issues.count) question(s) left unresolved after validation.")
        }
        if input.usesExternalEvidence {
            notes.append("Web evidence: \(input.webEvidence.count) result(s) retrieved from \(input.webEvidenceSource ?? "a search API").")
        }
        let searched = best.response.webSearchPerformed || input.usesExternalEvidence
        var reason = searchUnavailableReason
        if input.webSearchRequested && useSearch && !best.response.webSearchPerformed && reason == nil {
            reason = "The model chose not to search, or the search returned no results."
        }
        let summary = VerificationSummary(
            webSearchRequested: input.webSearchRequested,
            webSearchPerformed: searched,
            webSearchUnavailableReason: searched ? nil : reason,
            studyPassagesUsed: input.studyPassages.count,
            multiModelEnabled: false,
            modelsConsulted: ["\(provider.displayName): \(best.response.modelUsed)"],
            disagreements: 0,
            notes: notes)
        return AnalysisOutput(
            questions: best.outcome.questions,
            unsupportedCount: best.outcome.unsupportedCount,
            provider: ProviderInfo(providerID: provider.kind.rawValue, providerName: provider.displayName,
                                   model: best.response.modelUsed, authMethod: provider.capabilities.authMethod.rawValue),
            verification: summary,
            usage: usage,
            issues: best.outcome.issues,
            providerSources: best.response.sources + input.webEvidence)
    }
}
