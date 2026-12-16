import Foundation

/// A standalone search API used when an AI provider has no native web search.
/// Only minimal text queries are sent — never the screenshot.
public protocol WebSearchProvider: Sendable {
    var name: String { get }
    func search(_ query: String, count: Int) async throws -> [SourceReference]
}

/// Brave Search API (https://api.search.brave.com). Requires the user's own subscription token.
public struct BraveSearchProvider: WebSearchProvider {
    public let name = "Brave Search"
    private let credential: CredentialProvider
    private let http: any HTTPClient

    public init(credential: @escaping CredentialProvider, http: any HTTPClient = URLSessionHTTPClient(timeout: 20)) {
        self.credential = credential
        self.http = http
    }

    public func search(_ query: String, count: Int) async throws -> [SourceReference] {
        let token = try await credential()
        var comps = URLComponents(string: "https://api.search.brave.com/res/v1/web/search")!
        comps.queryItems = [URLQueryItem(name: "q", value: String(query.prefix(380))),
                            URLQueryItem(name: "count", value: String(min(max(count, 1), 10))),
                            URLQueryItem(name: "safesearch", value: "moderate")]
        let request = URLRequest.get(comps.url!, headers: ["X-Subscription-Token": token, "Accept": "application/json"], timeout: 20)
        let (data, response) = try await http.data(for: request)
        guard (200..<300).contains(response.statusCode) else {
            let (message, _, _) = ErrorBody.message(from: data)
            throw HTTPErrorMapper.map(status: response.statusCode, message: message,
                                      retryAfter: HTTPErrorMapper.retryAfter(from: response))
        }
        let value = try JSONValue.decode(data)
        return (value["web"]?["results"]?.arrayValue ?? []).compactMap { item in
            guard let url = item["url"]?.stringValue.flatMap(TextUtil.safeWebURL) else { return nil }
            return SourceReference(kind: .web, title: item["title"]?.stringValue ?? url, url: url,
                                   snippet: item["description"]?.stringValue.map { String($0.prefix(400)) })
        }
    }
}

/// Builds minimal search queries from a question: its text plus option texts, without
/// anything else from the screen.
public enum SearchQueryBuilder {
    public static func query(for question: QuestionResult) -> String {
        let stem = TextUtil.sanitize(question.text, maxLength: 220)
        let suggested = question.options.filter { question.suggestedOptionIDs.contains($0.id) }.map(\.text)
        let extra = suggested.prefix(2).joined(separator: " ")
        return String((stem + " " + extra).prefix(380))
    }
}
