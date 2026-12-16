import Foundation

/// Question numbering rules.
///
/// * A number visible on screen is preserved (normalised: "Question 12" → "12", "5)" → "5").
/// * When no question in the capture shows a number, questions are numbered 1…n in visual order.
/// * When only some show a number, the unnumbered ones get "#k" (k = their position in visual
///   order), so an assigned number can never be mistaken for a printed one.
/// The original number is never invented: `originalNumber` stays nil when nothing was printed.
public enum QuestionNumbering {
    public struct Assignment: Equatable, Sendable {
        public var original: String?
        public var display: String
    }

    public static func assign(visibleNumbers: [String]) -> [Assignment] {
        let originals = visibleNumbers.map(normalize)
        let anyVisible = originals.contains { $0 != nil }
        return originals.enumerated().map { index, original in
            if let original {
                return Assignment(original: original, display: original)
            }
            let position = String(index + 1)
            return Assignment(original: nil, display: anyVisible ? "#" + position : position)
        }
    }

    /// Extracts the question number from printed text. Returns nil when nothing usable is printed.
    public static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // First run of digits, optionally with sub-numbering (3.1) and a letter suffix (5a).
        if let range = trimmed.range(of: #"\d+(?:\.\d+)*[a-zA-Z]?(?![a-zA-Z])"#, options: .regularExpression) {
            return String(trimmed[range])
        }
        // Short alphabetic or roman markers such as "IV" or "B".
        let cleaned = LabelMapper.normalizeLabel(trimmed)
        if !cleaned.isEmpty, cleaned.count <= 4, cleaned.allSatisfy({ $0.isASCII && $0.isLetter }) {
            return cleaned
        }
        return nil
    }
}
