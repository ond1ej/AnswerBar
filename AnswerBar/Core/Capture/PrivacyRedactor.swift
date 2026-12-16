import Foundation

/// Finds personal data in recognized text so it can be masked before anything leaves the Mac.
/// Detects e-mail addresses, phone numbers, payment card numbers (Luhn-checked), IBANs and
/// Czech/Slovak birth numbers (rodné číslo). Deliberately conservative: question content
/// (numbers in answer options, years, formulas) must not be destroyed.
nonisolated enum PrivacyRedactor {
    private static let patterns: [NSRegularExpression] = [
        // E-mail
        #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#,
        // IBAN (2 letters, 2 digits, 11–30 alphanumerics, optional spaces in groups of 4)
        #"\b[A-Z]{2}\d{2}(?:[ ]?[A-Z0-9]{4}){2,7}(?:[ ]?[A-Z0-9]{1,4})?\b"#,
        // Czech/Slovak birth number: YYMMDD/XXXX or YYMMDD/XXX
        #"\b\d{6}/\d{3,4}\b"#,
        // International or 9-digit Czech phone numbers with typical separators
        #"(?:\+|00)\d{3}[ \-]?\d{3}[ \-]?\d{3}[ \-]?\d{3}\b|\b\d{3} \d{3} \d{3}\b"#
    ].map { try! NSRegularExpression(pattern: $0) }

    private static let cardPattern = try! NSRegularExpression(pattern: #"\b(?:\d[ \-]?){13,19}\b"#)

    /// Ranges of sensitive data in `text`.
    static func sensitiveRanges(in text: String) -> [Range<String.Index>] {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        var ranges: [NSRange] = []
        for regex in patterns {
            ranges += regex.matches(in: text, range: full).map(\.range)
        }
        for match in cardPattern.matches(in: text, range: full) {
            let digits = ns.substring(with: match.range).filter(\.isNumber)
            if (13...19).contains(digits.count) && luhnValid(digits) { ranges.append(match.range) }
        }
        return ranges.compactMap { Range($0, in: text) }
    }

    /// `text` with every sensitive range replaced by "[redacted]". Overlapping matches are merged,
    /// so no part of a longer match survives next to a shorter one.
    static func redact(_ text: String) -> (text: String, count: Int) {
        var merged: [Range<String.Index>] = []
        for range in sensitiveRanges(in: text).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        var result = text
        for range in merged.reversed() {
            result.replaceSubrange(range, with: "[redacted]")
        }
        return (result, merged.count)
    }

    static func luhnValid(_ digits: String) -> Bool {
        var sum = 0
        for (i, ch) in digits.reversed().enumerated() {
            guard var d = ch.wholeNumberValue else { return false }
            if i % 2 == 1 { d *= 2; if d > 9 { d -= 9 } }
            sum += d
        }
        return sum % 10 == 0
    }
}
