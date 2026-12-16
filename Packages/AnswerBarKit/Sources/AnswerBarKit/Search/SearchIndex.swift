import Foundation

/// A retrievable piece of an imported study document.
public struct TextChunk: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var documentID: UUID
    public var documentTitle: String
    public var ordinal: Int
    public var text: String

    public init(id: String, documentID: UUID, documentTitle: String, ordinal: Int, text: String) {
        self.id = id
        self.documentID = documentID
        self.documentTitle = documentTitle
        self.ordinal = ordinal
        self.text = text
    }
}

public enum TextChunker {
    /// Splits text into ~`targetWords`-word chunks with `overlap` words of overlap, preferring
    /// paragraph boundaries.
    public static func chunk(text: String, documentID: UUID, title: String,
                             targetWords: Int = 160, overlap: Int = 40) -> [TextChunk] {
        let paragraphs = text.components(separatedBy: CharacterSet.newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var chunks: [TextChunk] = []
        var buffer: [String] = []

        func flush() {
            guard !buffer.isEmpty else { return }
            let body = buffer.joined(separator: " ")
            chunks.append(TextChunk(id: "\(documentID.uuidString)#\(chunks.count)", documentID: documentID,
                                    documentTitle: title, ordinal: chunks.count, text: body))
            buffer = Array(buffer.suffix(overlap))
        }

        for paragraph in paragraphs {
            let words = paragraph.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            for word in words {
                buffer.append(word)
                if buffer.count >= targetWords { flush() }
            }
            // Prefer to end a chunk at a paragraph boundary once it is reasonably full.
            if buffer.count >= targetWords * 3 / 4 { flush() }
        }
        if buffer.count > overlap || chunks.isEmpty { flush() }
        return chunks
    }
}

/// Local BM25 full-text index over study chunks. Works offline, needs no embedding API, and
/// handles Czech inflection with diacritic folding and prefix stemming.
public struct SearchIndex: Sendable {
    public struct Hit: Sendable {
        public var chunk: TextChunk
        public var score: Double
    }

    private let chunks: [TextChunk]
    private let postings: [String: [(Int, Int)]]
    private let lengths: [Int]
    private let averageLength: Double
    private let k1 = 1.4
    private let b = 0.75

    public init(chunks: [TextChunk]) {
        self.chunks = chunks
        var postings: [String: [(Int, Int)]] = [:]
        var lengths: [Int] = []
        for (index, chunk) in chunks.enumerated() {
            let terms = Self.terms(chunk.text)
            lengths.append(terms.count)
            var tf: [String: Int] = [:]
            for term in terms { tf[term, default: 0] += 1 }
            for (term, count) in tf { postings[term, default: []].append((index, count)) }
        }
        self.postings = postings
        self.lengths = lengths
        self.averageLength = lengths.isEmpty ? 1 : Double(lengths.reduce(0, +)) / Double(lengths.count)
    }

    public var isEmpty: Bool { chunks.isEmpty }
    public var chunkCount: Int { chunks.count }

    public func search(_ query: String, limit: Int = 5, allowedDocuments: Set<UUID>? = nil) -> [Hit] {
        let queryTerms = Array(Set(Self.terms(query))).prefix(400)
        guard !queryTerms.isEmpty, !chunks.isEmpty else { return [] }
        let n = Double(chunks.count)
        var scores: [Int: Double] = [:]
        for term in queryTerms {
            guard let list = postings[term] else { continue }
            let df = Double(list.count)
            let idf = log(1 + (n - df + 0.5) / (df + 0.5))
            for (index, tf) in list {
                if let allowed = allowedDocuments, !allowed.contains(chunks[index].documentID) { continue }
                let len = Double(lengths[index])
                let tfw = Double(tf) * (k1 + 1) / (Double(tf) + k1 * (1 - b + b * len / averageLength))
                scores[index, default: 0] += idf * tfw
            }
        }
        return scores.sorted { $0.value > $1.value }.prefix(limit).map { Hit(chunk: chunks[$0.key], score: $0.value) }
    }

    /// Picks the most relevant passages for a capture. Returns nothing when matches are weak, so
    /// unrelated material is never sent to a provider.
    public func passages(for query: String, allowedDocuments: Set<UUID>?, limit: Int = 4,
                         maxCharacters: Int = 6000, minimumScore: Double = 2.0) -> [StudyPassage] {
        let hits = search(query, limit: limit * 2, allowedDocuments: allowedDocuments)
        guard let top = hits.first?.score, top >= minimumScore else { return [] }
        var total = 0
        var result: [StudyPassage] = []
        for hit in hits where hit.score >= top * 0.35 {
            let text = String(hit.chunk.text.prefix(1800))
            if total + text.count > maxCharacters { break }
            total += text.count
            result.append(StudyPassage(id: "P\(result.count + 1)", documentID: hit.chunk.documentID,
                                       documentTitle: hit.chunk.documentTitle, text: text, score: hit.score))
            if result.count == limit { break }
        }
        return result
    }

    // MARK: Analysis

    static let stopwords: Set<String> = [
        // English
        "the", "a", "an", "and", "or", "of", "to", "in", "on", "for", "is", "are", "was", "were", "be", "by", "with",
        "as", "at", "it", "this", "that", "from", "which", "what", "who", "how", "not", "no", "yes", "true", "false",
        "following", "select", "all", "apply", "answer", "question", "correct", "statement",
        // Czech (diacritics folded)
        "a", "i", "k", "o", "s", "u", "v", "z", "je", "jsou", "byl", "byla", "bylo", "se", "si", "na", "do", "od",
        "po", "pro", "pri", "ze", "za", "ktery", "ktera", "ktere", "kteri", "co", "jak", "jaky", "jaka", "jake",
        "tento", "tato", "toto", "to", "ten", "ta", "ne", "ano", "nebo", "ale", "jako", "aby", "otazka", "odpoved",
        "spravne", "spravna", "spravny", "vyberte", "plati", "pravda", "nepravda"
    ]

    /// Folded tokens without stopwords, stemmed to a 6-character prefix (handles Czech cases:
    /// "buňka", "buňky", "buňce" → "bunka"/"bunky"/"bunce"… prefix "bunk"/"bunc" differ, but most
    /// longer inflected forms share their first six letters).
    static func terms(_ text: String) -> [String] {
        TextUtil.tokens(text).compactMap { token in
            guard token.count >= 2, !stopwords.contains(token) else { return nil }
            return token.count > 6 ? String(token.prefix(6)) : token
        }
    }
}
