import Foundation
import Testing
@testable import AnswerBarKit

@Suite("Result validation")
struct ValidatorTests {
    let noEvidence = ResultValidator.Context(webSearchPerformed: false, providerSources: [], studyPassages: [])

    func q(_ number: String = "", type: String = "single_choice", labels: [String] = ["A", "B", "C", "D"],
           texts: [String]? = nil, positions: [Int], answerTexts: [String] = [], status: String = "answered",
           complete: Bool = true, evidence: String = "model_knowledge", urls: [String] = [],
           passages: [String] = []) -> RawQuestion {
        let optionTexts = texts ?? labels.indices.map { "Option text \($0 + 1)" }
        return RawQuestion(visibleNumber: number, questionText: "Question?", questionType: type, isComplete: complete,
                           options: zip(labels, optionTexts).map { RawOption(visibleLabel: $0, text: $1) },
                           correctOptionPositions: positions, correctOptionTexts: answerTexts, answerStatus: status,
                           explanation: "Because.", evidenceType: evidence, sourceURLs: urls, usedStudyPassageIDs: passages)
    }

    @Test func singleAnswer() {
        let out = ResultValidator.validate(RawAnalysis(questions: [q("5", labels: ["A", "B", "C", "D", "E"], positions: [5])]), context: noEvidence)
        #expect(out.questions.count == 1)
        #expect(out.questions[0].displayNumber == "5")
        #expect(out.questions[0].displayAnswerLabels == ["E"])
        #expect(out.questions[0].verification == .modelInference)
        #expect(out.issues.isEmpty)
    }

    @Test func multipleAnswersAreSortedInOptionOrder() {
        let out = ResultValidator.validate(RawAnalysis(questions: [q("6", type: "multiple_choice", positions: [4, 2, 4])]), context: noEvidence)
        #expect(out.questions[0].displayAnswerLabels == ["B", "D"])
        #expect(out.questions[0].suggestedOptionIDs == ["o2", "o4"])
    }

    @Test func numericLabelsPreserved() {
        let out = ResultValidator.validate(RawAnalysis(questions: [q("10", type: "multiple_choice", labels: ["1", "2", "3", "4"], positions: [2, 4])]), context: noEvidence)
        #expect(out.questions[0].displayAnswerLabels == ["2", "4"])
    }

    @Test func trueFalseQuestion() {
        let out = ResultValidator.validate(RawAnalysis(questions: [
            q("7", type: "true_false", labels: ["", ""], texts: ["Pravda", "Nepravda"], positions: [1])
        ]), context: noEvidence)
        #expect(out.questions[0].type == .trueFalse)
        #expect(out.questions[0].displayAnswerLabels == ["T"])
    }

    @Test func outOfRangePositionIsRejected() {
        let out = ResultValidator.validate(RawAnalysis(questions: [q(positions: [9])]), context: noEvidence)
        #expect(out.questions[0].suggestedOptionIDs.isEmpty)
        #expect(out.questions[0].verification == .unresolved)
        #expect(!out.issues.isEmpty)
    }

    @Test func textsRescueOutOfRangePositions() {
        let out = ResultValidator.validate(RawAnalysis(questions: [
            q(texts: ["Paris", "Rome", "Berlin", "Madrid"], positions: [5], answerTexts: ["Berlin"])
        ]), context: noEvidence)
        #expect(out.questions[0].displayAnswerLabels == ["C"])
    }

    @Test func positionTextDisagreementIsUnresolved() {
        let out = ResultValidator.validate(RawAnalysis(questions: [
            q(texts: ["Paris", "Rome", "Berlin", "Madrid"], positions: [2], answerTexts: ["Berlin"])
        ]), context: noEvidence)
        #expect(out.questions[0].suggestedOptionIDs.isEmpty)
        #expect(out.issues.count == 1)
    }

    @Test func singleChoiceWithTwoAnswersIsUnresolved() {
        let out = ResultValidator.validate(RawAnalysis(questions: [q(positions: [1, 2])]), context: noEvidence)
        #expect(out.questions[0].suggestedOptionIDs.isEmpty)
        #expect(!out.issues.isEmpty)
    }

    @Test func incompleteQuestionsNeverShowAnswers() {
        let out = ResultValidator.validate(RawAnalysis(questions: [q("8", positions: [1], complete: false)]), context: noEvidence)
        #expect(out.questions[0].completion == .incomplete)
        #expect(out.questions[0].suggestedOptionIDs.isEmpty)
        #expect(!out.questions[0].isResolved)
    }

    @Test func unresolvedStaysUnresolved() {
        let out = ResultValidator.validate(RawAnalysis(questions: [q(positions: [], status: "unresolved")]), context: noEvidence)
        #expect(out.questions[0].verification == .unresolved)
        #expect(out.issues.isEmpty)
    }

    @Test func openEndedQuestionsAreCountedNotShown() {
        let open = RawQuestion(visibleNumber: "3", questionText: "Explain.", questionType: "open_ended", isComplete: true,
                               options: [], correctOptionPositions: [], correctOptionTexts: [], answerStatus: "unresolved")
        let out = ResultValidator.validate(RawAnalysis(questions: [open, q("4", positions: [1])]), context: noEvidence)
        #expect(out.unsupportedCount == 1)
        #expect(out.questions.map(\.displayNumber) == ["4"])
    }

    @Test func fabricatedURLsAreDroppedAndNotVerified() {
        let ctx = ResultValidator.Context(webSearchPerformed: true,
                                          providerSources: [SourceReference(kind: .web, title: "Real", url: "https://example.org/real")],
                                          studyPassages: [])
        let out = ResultValidator.validate(RawAnalysis(questions: [
            q(positions: [1], evidence: "web_search", urls: ["https://made-up.example.net/page"])
        ]), context: ctx)
        #expect(out.questions[0].sources.isEmpty)
        #expect(out.questions[0].verification == .modelInference)
    }

    @Test func sameSiteIsShownButDoesNotVerify() {
        // Gemini-style grounding: a redirect URL titled with the site's host.
        let ctx = ResultValidator.Context(webSearchPerformed: true,
                                          providerSources: [SourceReference(kind: .web, title: "example.org",
                                                                            url: "https://vertexaisearch.cloud.google.com/grounding-api-redirect/abc")],
                                          studyPassages: [])
        let out = ResultValidator.validate(RawAnalysis(questions: [
            q(positions: [1], evidence: "web_search", urls: ["https://example.org/some/other/page"])
        ]), context: ctx)
        #expect(out.questions[0].sources.count == 1)
        #expect(out.questions[0].verification == .modelInference)
    }

    @Test func returnedURLsVerify() {
        let ctx = ResultValidator.Context(webSearchPerformed: true,
                                          providerSources: [SourceReference(kind: .web, title: "Real", url: "https://www.example.org/real/")],
                                          studyPassages: [])
        let out = ResultValidator.validate(RawAnalysis(questions: [
            q(positions: [1], evidence: "web_search", urls: ["https://example.org/real"])
        ]), context: ctx)
        #expect(out.questions[0].verification == .webVerified)
        #expect(out.questions[0].sources.count == 1)
    }

    @Test func noWebClaimsWithoutSearch() {
        let out = ResultValidator.validate(RawAnalysis(questions: [
            q(positions: [1], evidence: "web_search", urls: ["https://example.org/real"])
        ]), context: noEvidence)
        #expect(out.questions[0].verification == .modelInference)
        #expect(out.questions[0].sources.isEmpty)
    }

    @Test func studyPassagesOnlyWhenSent() {
        let passage = StudyPassage(id: "P1", documentID: UUID(), documentTitle: "Biology.pdf", text: "Mitochondria…", score: 3)
        let ctx = ResultValidator.Context(webSearchPerformed: false, providerSources: [], studyPassages: [passage])
        let out = ResultValidator.validate(RawAnalysis(questions: [
            q(positions: [1], evidence: "study_material", passages: ["P1", "P9"])
        ]), context: ctx)
        #expect(out.questions[0].verification == .studyMaterial)
        #expect(out.questions[0].sources.map(\.title) == ["Biology.pdf"])
    }

    @Test func multipleQuestionsKeepVisualOrder() {
        let out = ResultValidator.validate(RawAnalysis(questions: [q("12", positions: [1]), q("13", positions: [2])]), context: noEvidence)
        #expect(out.questions.map(\.displayNumber) == ["12", "13"])
    }

    @Test func sanitizesControlCharacters() {
        var raw = q(positions: [1])
        raw.questionText = "Bad\u{202E}text\u{0007}"
        let out = ResultValidator.validate(RawAnalysis(questions: [raw]), context: noEvidence)
        #expect(out.questions[0].text == "Badtext")
    }
}

@Suite("JSON extraction")
struct JSONExtractionTests {
    @Test func extractsFromCodeFence() throws {
        let text = "Here you go:\n```json\n{\"questions\": []}\n```"
        let analysis = try JSONExtraction.decodeAnalysis(from: text)
        #expect(analysis.questions.isEmpty)
    }

    @Test func handlesBracesInsideStrings() {
        let text = #"{"a": "x } y", "b": {"c": 1}} trailing"#
        #expect(JSONExtraction.firstJSONObject(in: text) == #"{"a": "x } y", "b": {"c": 1}}"#)
    }

    @Test func malformedJSONThrows() {
        #expect(throws: AnalysisDecodingError.self) {
            try JSONExtraction.decodeAnalysis(from: "no json here")
        }
        #expect(throws: AnalysisDecodingError.self) {
            try JSONExtraction.decodeAnalysis(from: #"{"questions": [{"nope": 1}]}"#)
        }
    }
}
