import Foundation

public enum TextUtil {
    /// Lowercase, diacritic-free, whitespace-collapsed text for comparisons.
    public static func fold(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
                                  locale: Locale(identifier: "en_US_POSIX"))
        let parts = folded.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        return parts.joined(separator: " ").trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    }

    /// Word tokens (letters/digits), folded. Used for similarity and search.
    public static func tokens(_ text: String) -> [String] {
        fold(text).split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    /// Jaccard similarity of token sets, 0…1.
    public static func similarity(_ a: String, _ b: String) -> Double {
        let ta = Set(tokens(a)), tb = Set(tokens(b))
        if ta.isEmpty && tb.isEmpty { return 1 }
        let union = ta.union(tb).count
        return union == 0 ? 0 : Double(ta.intersection(tb).count) / Double(union)
    }

    /// True when two option texts denote the same option.
    public static func sameOption(_ a: String, _ b: String) -> Bool {
        let fa = fold(a), fb = fold(b)
        if fa.isEmpty || fb.isEmpty { return false }
        if fa == fb { return true }
        if fa.count >= 6 && fb.count >= 6 && (fa.contains(fb) || fb.contains(fa)) { return true }
        return similarity(fa, fb) >= 0.8
    }

    /// Removes control characters (except newlines/tabs) and caps length.
    public static func sanitize(_ text: String, maxLength: Int) -> String {
        let scalars = text.unicodeScalars.filter { scalar in
            if scalar == "\n" || scalar == "\t" { return true }
            return !CharacterSet.controlCharacters.contains(scalar)
                && !(0x202A...0x202E).contains(scalar.value)   // bidi embedding/override
                && !(0x2066...0x2069).contains(scalar.value)   // bidi isolates
        }
        var cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count > maxLength {
            cleaned = String(cleaned.prefix(maxLength)) + "…"
        }
        return cleaned
    }

    /// Returns the URL only if it is an absolute http(s) URL with a host.
    public static func safeWebURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 2048, let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else { return nil }
        return trimmed
    }

    /// Normalised URL for matching: no scheme, no www., no fragment, no trailing slash.
    public static func urlKey(_ raw: String) -> String? {
        guard let safe = safeWebURL(raw), var comps = URLComponents(string: safe) else { return nil }
        comps.fragment = nil
        comps.scheme = nil
        var s = (comps.string ?? safe).lowercased()
        if s.hasPrefix("//") { s.removeFirst(2) }
        if s.hasPrefix("www.") { s.removeFirst(4) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// Lowercased host without "www.".
    public static func host(of raw: String) -> String? {
        guard let safe = safeWebURL(raw), let host = URL(string: safe)?.host?.lowercased() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

public enum JSONExtraction {
    /// Extracts the first top-level JSON object from model text that may be wrapped in
    /// Markdown code fences or surrounded by prose.
    public static func firstJSONObject(in text: String) -> String? {
        let chars = Array(text)
        var start: Int?
        var depth = 0
        var inString = false
        var escaped = false
        for (i, ch) in chars.enumerated() {
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
                continue
            }
            switch ch {
            case "\"":
                if start != nil { inString = true }
            case "{":
                if start == nil { start = i }
                depth += 1
            case "}":
                if start != nil {
                    depth -= 1
                    if depth == 0, let s = start {
                        return String(chars[s...i])
                    }
                }
            default:
                break
            }
        }
        return nil
    }

    /// Decodes a RawAnalysis from model output text.
    public static func decodeAnalysis(from text: String) throws -> RawAnalysis {
        guard let json = firstJSONObject(in: text), let data = json.data(using: .utf8) else {
            throw AnalysisDecodingError.noJSONObject
        }
        do {
            return try JSONDecoder().decode(RawAnalysis.self, from: data)
        } catch {
            throw AnalysisDecodingError.schemaMismatch(String(describing: error).prefix(300).description)
        }
    }
}

public enum AnalysisDecodingError: Error, Equatable, Sendable {
    case noJSONObject
    case schemaMismatch(String)
}
