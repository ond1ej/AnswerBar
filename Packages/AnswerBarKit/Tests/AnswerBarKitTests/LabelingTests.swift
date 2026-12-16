import Testing
@testable import AnswerBarKit

@Suite("Deterministic answer labels")
struct LabelingTests {
    private func options(_ labels: [String], texts: [String]? = nil) -> [RawOption] {
        labels.enumerated().map { i, label in RawOption(visibleLabel: label, text: texts?[i] ?? "Option \(i + 1)") }
    }

    @Test func preservesAlphabeticLabels() {
        let m = LabelMapper.map(options: options(["A", "B", "C", "D"]), questionType: "multiple_choice")
        #expect(m.style == .alphabetic)
        #expect(m.labels == ["A", "B", "C", "D"])
    }

    @Test func stripsLabelPunctuationButKeepsCase() {
        let m = LabelMapper.map(options: options(["a)", "b)", "(c)", "d."]), questionType: "single_choice")
        #expect(m.style == .alphabetic)
        #expect(m.labels == ["a", "b", "c", "d"])
    }

    @Test func preservesNumericLabels() {
        let m = LabelMapper.map(options: options(["1.", "2.", "3.", "4."]), questionType: "multiple_choice")
        #expect(m.style == .numeric)
        #expect(m.labels == ["1", "2", "3", "4"])
    }

    @Test func unlabeledRadioButtonsGetLettersInReadingOrder() {
        let m = LabelMapper.map(options: options(["", "", "", "", ""]), questionType: "single_choice")
        #expect(m.style == .assignedAlphabetic)
        #expect(m.labels == ["A", "B", "C", "D", "E"])
    }

    @Test func checkboxGlyphsAreNotLabels() {
        let m = LabelMapper.map(options: options(["☐", "☐", "☐"]), questionType: "multiple_choice")
        #expect(m.style == .assignedAlphabetic)
        #expect(m.labels == ["A", "B", "C"])
    }

    @Test func partiallyLabeledFallsBackToAssigned() {
        let m = LabelMapper.map(options: options(["A", "", "C"]), questionType: "single_choice")
        #expect(m.style == .assignedAlphabetic)
        #expect(m.labels == ["A", "B", "C"])
    }

    @Test func duplicateLabelsFallBackToAssigned() {
        let m = LabelMapper.map(options: options(["A", "A", "B"]), questionType: "single_choice")
        #expect(m.labels == ["A", "B", "C"])
    }

    @Test func moreThan26OptionsContinueWithAA() {
        let m = LabelMapper.map(options: options(Array(repeating: "", count: 30)), questionType: "multiple_choice")
        #expect(m.labels[25] == "Z")
        #expect(m.labels[26] == "AA")
        #expect(m.labels[27] == "AB")
        #expect(m.labels[29] == "AD")
    }

    @Test func bijectiveBase26() {
        #expect(LabelMapper.alphabeticLabel(forIndex: 0) == "A")
        #expect(LabelMapper.alphabeticLabel(forIndex: 51) == "AZ")
        #expect(LabelMapper.alphabeticLabel(forIndex: 52) == "BA")
        #expect(LabelMapper.alphabeticLabel(forIndex: 701) == "ZZ")
        #expect(LabelMapper.alphabeticLabel(forIndex: 702) == "AAA")
    }

    @Test(arguments: [
        ("True", "False"), ("Pravda", "Nepravda"), ("Ano", "Ne"), ("Yes", "No"),
        ("Správně", "Nesprávně"), ("PRAVDA.", "NEPRAVDA.")
    ])
    func trueFalseEquivalentsMapToTF(pair: (String, String)) {
        let opts = [RawOption(visibleLabel: "", text: pair.0), RawOption(visibleLabel: "", text: pair.1)]
        let m = LabelMapper.map(options: opts, questionType: "single_choice")
        #expect(m.style == .trueFalse)
        #expect(m.labels == ["T", "F"])
    }

    @Test func falseFirstOrderIsRespected() {
        let opts = [RawOption(visibleLabel: "", text: "Nepravda"), RawOption(visibleLabel: "", text: "Pravda")]
        #expect(LabelMapper.map(options: opts, questionType: "true_false").labels == ["F", "T"])
    }

    @Test func modelTruthValueUsedOnlyForTrueFalseQuestions() {
        let opts = [RawOption(visibleLabel: "", text: "Tvrzení platí", truthValue: "true"),
                    RawOption(visibleLabel: "", text: "Tvrzení neplatí", truthValue: "false")]
        #expect(LabelMapper.map(options: opts, questionType: "true_false").labels == ["T", "F"])
        // The same options under another type need lexicon evidence, which these texts lack.
        #expect(LabelMapper.map(options: opts, questionType: "single_choice").labels == ["A", "B"])
    }

    @Test func labeledTrueFalseKeepsPrintedLabels() {
        let opts = [RawOption(visibleLabel: "a)", text: "True"), RawOption(visibleLabel: "b)", text: "False")]
        let m = LabelMapper.map(options: opts, questionType: "true_false")
        #expect(m.style == .alphabetic)
        #expect(m.labels == ["a", "b"])
    }

    @Test func romanNumeralsArePreserved() {
        let m = LabelMapper.map(options: options(["i.", "ii.", "iii.", "iv."]), questionType: "single_choice")
        #expect(m.labels == ["i", "ii", "iii", "iv"])
    }
}

@Suite("Question numbering")
struct NumberingTests {
    @Test func preservesVisibleNumbers() {
        let a = QuestionNumbering.assign(visibleNumbers: ["5", "Question 6", "7)"])
        #expect(a.map(\.display) == ["5", "6", "7"])
        #expect(a.map(\.original) == ["5", "6", "7"])
    }

    @Test func czechPrefixes() {
        #expect(QuestionNumbering.normalize("Otázka 12.") == "12")
        #expect(QuestionNumbering.normalize("Úloha 3a") == "3a")
        #expect(QuestionNumbering.normalize("3.1") == "3.1")
    }

    @Test func assignsSequentialNumbersWhenNoneVisible() {
        let a = QuestionNumbering.assign(visibleNumbers: ["", "", ""])
        #expect(a.map(\.display) == ["1", "2", "3"])
        #expect(a.allSatisfy { $0.original == nil })
    }

    @Test func mixedNumberingMarksAssignedNumbers() {
        let a = QuestionNumbering.assign(visibleNumbers: ["4", "", "6"])
        #expect(a.map(\.display) == ["4", "#2", "6"])
        #expect(a[1].original == nil)
    }

    @Test func neverInventsFromProse() {
        #expect(QuestionNumbering.normalize("") == nil)
        #expect(QuestionNumbering.normalize("Which statement is correct?") == nil)
    }
}
