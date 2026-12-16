import Foundation

/// AnswerBar's deterministic answer-labelling rules.
///
/// 1. Every option has a usable, unique printed label → preserve it
///    (alphabetic stays alphabetic, numeric stays numeric).
/// 2. Otherwise the options are treated as unlabeled and get A, B, C … Z, AA, AB …
///    in visual reading order.
/// 3. An unlabeled binary question whose two options mean True/False
///    (True/False, Pravda/Nepravda, Ano/Ne, Yes/No, Správně/Nesprávně …) gets T and F.
///    Labelled true/false options keep their printed labels (rule 1 wins).
public enum LabelMapper {
    public struct Mapping: Equatable, Sendable {
        public var style: LabelStyle
        public var labels: [String]
    }

    public static func map(options: [RawOption], questionType: String) -> Mapping {
        let normalized = options.map { normalizeLabel($0.visibleLabel) }
        let allUsable = !normalized.isEmpty && normalized.allSatisfy { isUsableLabel($0) }
        let unique = Set(normalized.map { $0.lowercased() }).count == normalized.count

        if allUsable && unique {
            let numeric = normalized.allSatisfy { $0.allSatisfy(\.isNumber) }
            return Mapping(style: numeric ? .numeric : .alphabetic, labels: normalized)
        }

        if options.count == 2, let tf = trueFalseLabels(for: options, questionType: questionType) {
            return Mapping(style: .trueFalse, labels: tf)
        }

        return Mapping(style: .assignedAlphabetic, labels: options.indices.map(alphabeticLabel(forIndex:)))
    }

    /// Bijective base-26: 0 → A, 25 → Z, 26 → AA, 27 → AB, 701 → ZZ, 702 → AAA.
    public static func alphabeticLabel(forIndex index: Int) -> String {
        precondition(index >= 0)
        var n = index + 1
        var scalars: [Character] = []
        while n > 0 {
            let remainder = (n - 1) % 26
            scalars.append(Character(UnicodeScalar(UInt8(65 + remainder))))
            n = (n - 1) / 26
        }
        return String(scalars.reversed())
    }

    /// Strips wrapping punctuation from a printed label: "a)" → "a", "(B)" → "B", "3." → "3".
    public static func normalizeLabel(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let leading: Set<Character> = ["(", "[", "{"]
        let trailing: Set<Character> = [")", "]", "}", ".", ":", "-", "–", "—", ","]
        while let first = s.first, leading.contains(first) { s.removeFirst() }
        while let last = s.last, trailing.contains(last) { s.removeLast() }
        return s.trimmingCharacters(in: .whitespaces)
    }

    private static let romanNumerals: Set<String> = [
        "i", "ii", "iii", "iv", "v", "vi", "vii", "viii", "ix", "x", "xi", "xii"
    ]

    /// A usable label is 1–2 ASCII letters, a lowercase/uppercase roman numeral up to xii,
    /// or 1–3 digits. Anything else (checkbox glyphs, whole words) is not a label.
    static func isUsableLabel(_ label: String) -> Bool {
        guard !label.isEmpty else { return false }
        if label.count <= 3, label.allSatisfy({ $0.isASCII && $0.isNumber }) { return true }
        if label.count <= 2, label.allSatisfy({ $0.isASCII && $0.isLetter }) { return true }
        return romanNumerals.contains(label.lowercased())
    }

    private static let trueWords: Set<String> = [
        "true", "t", "yes", "y", "pravda", "ano", "spravne", "spravny", "spravna", "pravdive",
        "pravdivy", "pravdiva", "plati", "correct", "right", "richtig", "wahr", "ja"
    ]
    private static let falseWords: Set<String> = [
        "false", "f", "no", "n", "nepravda", "ne", "nespravne", "nespravny", "nespravna", "nepravdive",
        "nepravdivy", "nepravdiva", "neplati", "incorrect", "wrong", "falsch", "nein"
    ]

    /// Returns ["T","F"] / ["F","T"] when the two options are a true/false pair.
    static func trueFalseLabels(for options: [RawOption], questionType: String) -> [String]? {
        func truth(_ option: RawOption) -> Bool? {
            switch option.truthValue.lowercased() {
            case "true": return true
            case "false": return false
            default: break
            }
            let word = foldText(option.text)
            if trueWords.contains(word) { return true }
            if falseWords.contains(word) { return false }
            return nil
        }
        // The model's truth_value is only trusted for questions it typed as true/false;
        // for other types we require the lexicon to recognise the option text itself.
        let values: [Bool?]
        if questionType == "true_false" {
            values = options.map(truth)
        } else {
            values = options.map { option in
                let word = foldText(option.text)
                if trueWords.contains(word) { return true }
                if falseWords.contains(word) { return false }
                return nil
            }
        }
        guard values.count == 2, let a = values[0], let b = values[1], a != b else { return nil }
        return values.map { $0 == true ? "T" : "F" }
    }

    /// Lowercases, removes diacritics and surrounding punctuation: "Nepravdivé." → "nepravdive".
    static func foldText(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return folded.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    }
}
