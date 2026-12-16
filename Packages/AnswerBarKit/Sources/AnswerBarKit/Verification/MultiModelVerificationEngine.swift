import Foundation

/// A provider + model pair taking part in an analysis.
public struct ModelTarget: Sendable {
    public var provider: any AIProvider
    public var model: String

    public init(provider: any AIProvider, model: String) {
        self.provider = provider
        self.model = model
    }

    public var label: String { "\(provider.displayName): \(model)" }
}

/// Optional multi-model verification: independent analyses run concurrently, their answers are
/// normalised onto the primary result's options, disagreements are adjudicated on the evidence by a
/// configurable adjudicator, and every model's verdict is kept for History.
public final class MultiModelVerificationEngine: Sendable {
    private let engine: QuestionAnalysisEngine

    public init(engine: QuestionAnalysisEngine) {
        self.engine = engine
    }

    public func analyze(_ input: AnalysisInput, primary: ModelTarget, others: [ModelTarget],
                        adjudicator: ModelTarget?) async throws -> AnalysisOutput {
        let targets = [primary] + others
        // Independent analyses, concurrently. Each failure is kept, not fatal.
        let results: [(Int, Result<AnalysisOutput, Error>)] = await withTaskGroup(of: (Int, Result<AnalysisOutput, Error>).self) { group in
            for (i, target) in targets.enumerated() {
                group.addTask {
                    do { return (i, .success(try await self.engine.analyze(input, provider: target.provider, model: target.model))) }
                    catch { return (i, .failure(error)) }
                }
            }
            var collected: [(Int, Result<AnalysisOutput, Error>)] = []
            for await item in group {
                collected.append(item)
                // The primary's account cannot be used: stop the other requests instead of letting
                // them stand in (they may be billed differently from what the user chose).
                if item.0 == 0, case .failure(let error) = item.1, (error as? ProviderError)?.isAccountProblem == true {
                    group.cancelAll()
                }
            }
            return collected.sorted { $0.0 < $1.0 }
        }
        try Task.checkCancellation()
        if case .failure(let error) = results[0].1, let providerError = error as? ProviderError, providerError.isAccountProblem {
            throw providerError
        }

        let successes = results.compactMap { index, result -> (Int, AnalysisOutput)? in
            if case .success(let output) = result { return (index, output) }
            return nil
        }
        guard let base = successes.first else {
            // Every model failed: surface the primary's error.
            if case .failure(let error) = results[0].1 { throw error }
            throw ProviderError.invalidResponse("All verification models failed.")
        }

        var output = base.1
        var notes = output.verification.notes
        for (index, result) in results {
            if case .failure(let error) = result {
                notes.append("\(targets[index].label) failed: \((error as? ProviderError)?.errorInfo.message ?? String(describing: error))")
            }
        }
        if base.0 != 0 { notes.append("Primary model failed; results are based on \(targets[base.0].label).") }

        // Build per-question verdicts on the base result's option IDs.
        var disputes: [PromptBuilder.DisputedQuestion] = []
        var questions = output.questions
        for qi in questions.indices {
            var verdicts: [ModelVerdict] = []
            var answerSets: [Set<String>] = []
            for (index, result) in results {
                let target = targets[index]
                switch result {
                case .failure(let error):
                    verdicts.append(ModelVerdict(providerName: target.provider.displayName, model: target.model, answerLabels: [],
                                                 explanation: "", failed: true,
                                                 failureReason: (error as? ProviderError)?.errorInfo.message ?? "Failed"))
                case .success(let other):
                    let question = questions[qi]
                    guard let match = Self.match(question, in: other.questions) else {
                        verdicts.append(ModelVerdict(providerName: target.provider.displayName, model: other.provider.model,
                                                     answerLabels: [], explanation: "Question not detected by this model.",
                                                     failed: true, failureReason: "Not detected"))
                        continue
                    }
                    let mapped = Self.mapAnswers(of: match, onto: question)
                    let labels = question.options.filter { mapped.contains($0.id) }.map(\.displayLabel)
                    verdicts.append(ModelVerdict(providerName: target.provider.displayName, model: other.provider.model,
                                                 answerLabels: labels, explanation: match.explanation))
                    answerSets.append(mapped)
                }
            }
            questions[qi].verdicts = verdicts
            guard questions[qi].completion == .complete else { continue }

            let distinct = Set(answerSets)
            let allResolved = answerSets.allSatisfy { !$0.isEmpty }
            if answerSets.count >= 2 && distinct.count == 1 && allResolved {
                if questions[qi].verification != .webVerified { questions[qi].verification = .multiModelAgreement }
            } else if answerSets.count >= 2 {
                disputes.append(.init(ref: "Q\(qi + 1)", question: questions[qi], verdicts: verdicts))
            }
        }

        // Adjudicate disagreements on the evidence.
        var adjudicated = 0
        if !disputes.isEmpty {
            let judge = adjudicator ?? primary
            do {
                let decisions = try await adjudicate(disputes, input: input, judge: judge)
                for dispute in disputes {
                    guard let qi = Int(dispute.ref.dropFirst()).map({ $0 - 1 }), questions.indices.contains(qi) else { continue }
                    let decision = decisions[dispute.ref]
                    let valid = Set(questions[qi].options.map(\.displayLabel))
                    let chosen = (decision?.labels ?? []).filter { valid.contains($0) }
                    let singleAnswer = questions[qi].type != .multipleChoice
                    if decision?.answered == true, !chosen.isEmpty, !(singleAnswer && chosen.count > 1) {
                        let ids = questions[qi].options.filter { chosen.contains($0.displayLabel) }.map(\.id)
                        questions[qi].suggestedOptionIDs = ids
                        questions[qi].verification = .adjudicated
                        if let why = decision?.explanation, !why.isEmpty {
                            questions[qi].explanation = TextUtil.sanitize("Adjudicated: " + why, maxLength: 1200)
                        }
                        adjudicated += 1
                    } else {
                        questions[qi].suggestedOptionIDs = []
                        questions[qi].verification = .unresolved
                    }
                }
            } catch {
                notes.append("Adjudication failed (\((error as? ProviderError)?.errorInfo.message ?? "error")); disputed questions left unresolved.")
                for dispute in disputes {
                    if let qi = Int(dispute.ref.dropFirst()).map({ $0 - 1 }), questions.indices.contains(qi) {
                        questions[qi].suggestedOptionIDs = []
                        questions[qi].verification = .unresolved
                    }
                }
            }
        }

        output.questions = questions
        output.verification.multiModelEnabled = true
        output.verification.modelsConsulted = targets.map(\.label)
        output.verification.disagreements = disputes.count
        output.verification.notes = notes + (adjudicated > 0 ? ["\(adjudicated) disagreement(s) adjudicated by \((adjudicator ?? primary).label)."] : [])
        var usage = TokenUsage()
        for case (_, .success(let o)) in results { if let u = o.usage { usage = usage + u } }
        output.usage = usage
        return output
    }

    struct Decision { var answered: Bool; var labels: [String]; var explanation: String }

    private func adjudicate(_ disputes: [PromptBuilder.DisputedQuestion], input: AnalysisInput,
                            judge: ModelTarget) async throws -> [String: Decision] {
        let native = judge.provider.capabilities.nativeStructuredOutput
        let request = CompletionRequest(
            model: judge.model, mode: input.mode,
            systemPrompt: PromptBuilder.adjudicationSystemPrompt(nativeSchema: native),
            userPrompt: PromptBuilder.adjudicationUserPrompt(disputes),
            image: input.image, webSearch: false, useNativeSchema: native,
            schemaName: PromptBuilder.adjudicationSchemaName, schema: PromptBuilder.adjudicationSchema)
        let response = try await RetryPolicy().run { try await judge.provider.complete(request) }
        guard let json = JSONExtraction.firstJSONObject(in: response.text),
              let value = try? JSONValue.decode(Data(json.utf8)) else {
            throw ProviderError.invalidResponse("Adjudicator returned invalid JSON.")
        }
        var out: [String: Decision] = [:]
        for d in value["decisions"]?.arrayValue ?? [] {
            guard let ref = d["question_ref"]?.stringValue else { continue }
            out[ref] = Decision(answered: d["answer_status"]?.stringValue == "answered",
                                labels: (d["correct_labels"]?.arrayValue ?? []).compactMap(\.stringValue)
                                    .map(LabelMapper.normalizeLabel),
                                explanation: d["explanation"]?.stringValue ?? "")
        }
        return out
    }

    /// Finds the same question in another model's result: by printed number, else by text similarity.
    static func match(_ question: QuestionResult, in others: [QuestionResult]) -> QuestionResult? {
        if let number = question.originalNumber,
           let hit = others.first(where: { $0.originalNumber == number && TextUtil.similarity($0.text, question.text) >= 0.3 }) {
            return hit
        }
        let scored = others.map { ($0, TextUtil.similarity($0.text, question.text)) }.max { $0.1 < $1.1 }
        if let (hit, score) = scored, score >= 0.6 { return hit }
        return nil
    }

    /// Maps another result's suggested options onto `base`'s option IDs by option text.
    static func mapAnswers(of other: QuestionResult, onto base: QuestionResult) -> Set<String> {
        var ids = Set<String>()
        for optionID in other.suggestedOptionIDs {
            guard let option = other.options.first(where: { $0.id == optionID }) else { continue }
            let byText = base.options.filter { TextUtil.sameOption($0.text, option.text) }
            if byText.count == 1 {
                ids.insert(byText[0].id)
            } else if let byLabel = base.options.first(where: { $0.displayLabel == option.displayLabel }),
                      base.options.count == other.options.count {
                ids.insert(byLabel.id)
            }
        }
        return ids
    }
}
