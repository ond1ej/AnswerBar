import Foundation

/// A passage from the Study Library that was sent with a request.
public struct StudyPassage: Codable, Sendable, Hashable, Identifiable {
    /// Short opaque ID such as "P1"; the model cites passages by this ID.
    public var id: String
    public var documentID: UUID
    public var documentTitle: String
    public var text: String
    public var score: Double

    public init(id: String, documentID: UUID, documentTitle: String, text: String, score: Double) {
        self.id = id
        self.documentID = documentID
        self.documentTitle = documentTitle
        self.text = text
        self.score = score
    }
}

public struct ValidationIssue: Sendable, Hashable {
    /// Index into the raw question list, or nil for capture-wide problems.
    public var questionIndex: Int?
    public var message: String

    public init(questionIndex: Int?, message: String) {
        self.questionIndex = questionIndex
        self.message = message
    }
}

public struct ValidationOutcome: Sendable {
    public var questions: [QuestionResult]
    public var unsupportedCount: Int
    public var issues: [ValidationIssue]
}

/// Turns raw model output into validated, display-ready results.
///
/// Guarantees: every suggested answer refers to a detected option; answers are sorted
/// in original option order; incomplete questions carry no answers; single-choice and
/// true/false questions never show more than one answer; verification is only claimed
/// when a source that the provider actually returned backs it.
public enum ResultValidator {
    public struct Context: Sendable {
        public var webSearchPerformed: Bool
        /// Sources the provider itself returned (search results / citations).
        public var providerSources: [SourceReference]
        public var studyPassages: [StudyPassage]

        public init(webSearchPerformed: Bool, providerSources: [SourceReference], studyPassages: [StudyPassage]) {
            self.webSearchPerformed = webSearchPerformed
            self.providerSources = providerSources
            self.studyPassages = studyPassages
        }
    }

    public static func validate(_ raw: RawAnalysis, context: Context) -> ValidationOutcome {
        var issues: [ValidationIssue] = []
        var unsupported = 0
        var accepted: [(index: Int, raw: RawQuestion, type: QuestionType)] = []

        for (index, question) in raw.questions.enumerated() {
            guard let type = QuestionType(rawValue: question.questionType) else {
                if ["open_ended", "other"].contains(question.questionType) {
                    unsupported += 1
                } else {
                    issues.append(.init(questionIndex: index, message: "Unknown question_type '\(question.questionType)'."))
                    unsupported += 1
                }
                continue
            }
            accepted.append((index, question, type))
        }

        let numbering = QuestionNumbering.assign(visibleNumbers: accepted.map(\.raw.visibleNumber))
        var results: [QuestionResult] = []

        for (slot, item) in accepted.enumerated() {
            let (index, question, declaredType) = item
            let mapping = LabelMapper.map(options: question.options, questionType: question.questionType)
            let options = question.options.enumerated().map { i, option in
                AnswerOption(id: "o\(i + 1)",
                             originalLabel: TextUtil.sanitize(option.visibleLabel, maxLength: 12),
                             displayLabel: mapping.labels[i],
                             text: TextUtil.sanitize(option.text, maxLength: 600))
            }
            let type: QuestionType = mapping.style == .trueFalse ? .trueFalse : declaredType

            var completion: CompletionStatus = question.isComplete ? .complete : .incomplete
            var incompleteReason: String? = question.isComplete ? nil
                : TextUtil.sanitize(question.incompleteReason.isEmpty ? "Cut off or unreadable." : question.incompleteReason, maxLength: 200)
            if completion == .complete && options.count < 2 {
                completion = .incomplete
                incompleteReason = "Fewer than two answer options were detected."
                issues.append(.init(questionIndex: index, message: "Question marked complete but has fewer than two options."))
            }

            var suggested: [String] = []
            if completion == .complete && question.answerStatus == "answered" {
                switch resolvePositions(question, optionCount: options.count) {
                case .success(let positions):
                    suggested = positions.map { "o\($0)" }
                case .failure(let problem):
                    issues.append(.init(questionIndex: index, message: problem.message))
                }
                if suggested.count > 1 && (type == .singleChoice || type == .trueFalse) {
                    issues.append(.init(questionIndex: index,
                                        message: "A \(type.rawValue) question returned \(suggested.count) answers."))
                    suggested = []
                }
            }

            let (sources, verification) = evidence(for: question, resolved: !suggested.isEmpty, context: context)

            results.append(QuestionResult(
                originalNumber: numbering[slot].original,
                displayNumber: numbering[slot].display,
                text: TextUtil.sanitize(question.questionText, maxLength: 2000),
                type: type,
                labelStyle: mapping.style,
                options: options,
                suggestedOptionIDs: suggested,
                explanation: TextUtil.sanitize(question.explanation, maxLength: 1200),
                sources: sources,
                verification: verification,
                completion: completion,
                incompleteReason: incompleteReason))
        }

        return ValidationOutcome(questions: results, unsupportedCount: unsupported, issues: issues)
    }

    struct PositionProblem: Error { var message: String }

    /// Positions (1-based, sorted, unique) checked against the option texts the model repeated.
    static func resolvePositions(_ q: RawQuestion, optionCount: Int) -> Result<[Int], PositionProblem> {
        let positions = Array(Set(q.correctOptionPositions)).sorted()
        guard !positions.isEmpty else {
            return .failure(.init(message: "answer_status is 'answered' but no positions were given."))
        }
        let inRange = positions.allSatisfy { (1...max(optionCount, 1)).contains($0) }

        // Map the repeated texts to positions when they identify options unambiguously.
        var textPositions: [Int]? = nil
        if !q.correctOptionTexts.isEmpty {
            var mapped: [Int] = []
            for text in q.correctOptionTexts {
                let matches = q.options.indices.filter { TextUtil.sameOption(q.options[$0].text, text) }
                if matches.count == 1 { mapped.append(matches[0] + 1) } else { mapped = []; break }
            }
            if !mapped.isEmpty { textPositions = Array(Set(mapped)).sorted() }
        }

        if inRange {
            if let textPositions, textPositions != positions {
                return .failure(.init(message: "correct_option_positions \(positions) disagree with correct_option_texts (which match \(textPositions))."))
            }
            return .success(positions)
        }
        if let textPositions {
            return .success(textPositions)
        }
        return .failure(.init(message: "Answer position out of range 1…\(optionCount): \(positions)."))
    }

    static func evidence(for q: RawQuestion, resolved: Bool,
                         context: Context) -> ([SourceReference], VerificationStatus) {
        var sources: [SourceReference] = []
        // "Web verified" needs the exact page the answer cites among the pages the provider returned.
        // A same-site match (Gemini grounding returns redirect URLs titled with the site) is shown
        // as a source but does not verify the answer.
        var exactPageReturned = false

        // Web: keep only URLs that match something the provider actually returned.
        if context.webSearchPerformed {
            let returned = context.providerSources.filter { $0.kind == .web }
            for raw in q.sourceURLs {
                guard let key = TextUtil.urlKey(raw) else { continue }
                if let exact = returned.first(where: { $0.url.flatMap(TextUtil.urlKey) == key }) {
                    sources.append(exact)
                    exactPageReturned = true
                } else if let host = TextUtil.host(of: raw),
                          let sameHost = returned.first(where: { ref in
                              ref.url.flatMap(TextUtil.host(of:)) == host || TextUtil.fold(ref.title) == host
                          }) {
                    sources.append(SourceReference(kind: .web, title: sameHost.title, url: TextUtil.safeWebURL(raw) ?? sameHost.url,
                                                   snippet: sameHost.snippet))
                }
            }
        }

        // Study material: only passage IDs that were really sent.
        let passageByID = Dictionary(context.studyPassages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var studySources: [SourceReference] = []
        for id in q.usedStudyPassageIDs {
            if let passage = passageByID[id] {
                studySources.append(SourceReference(kind: .studyMaterial, title: passage.documentTitle,
                                                    snippet: String(passage.text.prefix(240))))
            }
        }

        sources = dedupe(sources + studySources)

        guard resolved else { return (sources, .unresolved) }
        if exactPageReturned { return (sources, .webVerified) }
        if !studySources.isEmpty { return (sources, .studyMaterial) }
        return (sources, .modelInference)
    }

    private static func dedupe(_ refs: [SourceReference]) -> [SourceReference] {
        var seen = Set<String>()
        return refs.filter { ref in
            let key = "\(ref.kind.rawValue)|\(ref.url.flatMap(TextUtil.urlKey) ?? ref.title)"
            return seen.insert(key).inserted
        }
    }
}
