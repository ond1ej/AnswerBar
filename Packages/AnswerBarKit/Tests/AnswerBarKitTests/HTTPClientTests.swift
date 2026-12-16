import Foundation
import Testing
@testable import AnswerBarKit

/// Serves fixed bodies for `https://stub.invalid/<path>` through the real URLSession stack, one byte per
/// chunk, so every line ending and every multi-byte character is split across a chunk boundary.
final class ByteStubProtocol: URLProtocol, @unchecked Sendable {
    static let bodies: [String: String] = [
        "/sse": "event: a\ndata: 1\n\nevent: b\ndata: 2\n\n",
        "/line-endings": "a\r\n\r\nb\rc\n\nlast",
        "/utf8": "data: Příliš žluťoučký kůň\n\n",
        "/plan/responses": [
            "event: response.created",
            #"data: {"type":"response.created","response":{"id":"resp_1"}}"#,
            "",
            "event: response.output_text.delta",
            #"data: {"type":"response.output_text.delta","delta":"{\"questions\":[]}"}"#,
            "",
            "event: response.completed",
            #"data: {"type":"response.completed","response":{"id":"resp_1","model":"gpt-6.2-astra","status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"{\"questions\":[]}","annotations":[]}]}],"usage":{"input_tokens":5,"output_tokens":3}}}"#,
            "",
            ""
        ].joined(separator: "\n")
    ]

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "stub.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let body = Self.bodies[url.path] else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for byte in Data(body.utf8) { client?.urlProtocol(self, didLoad: Data([byte])) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("URLSession streaming client")
struct HTTPClientTests {
    private let client = URLSessionHTTPClient(timeout: 10, protocolClasses: [ByteStubProtocol.self])

    private func lines(_ path: String) async throws -> [String] {
        let request = URLRequest(url: URL(string: "https://stub.invalid\(path)")!)
        let (_, stream) = try await client.lines(for: request)
        var result: [String] = []
        for try await line in stream { result.append(line) }
        return result
    }

    /// Server-Sent Events are separated by blank lines; dropping them merges every event into one.
    @Test func streamedLinesKeepTheBlankLinesThatSeparateEvents() async throws {
        #expect(try await lines("/sse") == ["event: a", "data: 1", "", "event: b", "data: 2", ""])
    }

    @Test func crlfCrAndLfAllEndALineAndATrailingLineIsKept() async throws {
        #expect(try await lines("/line-endings") == ["a", "", "b", "c", "", "last"])
    }

    @Test func multiByteCharactersSurviveChunkBoundaries() async throws {
        #expect(try await lines("/utf8") == ["data: Příliš žluťoučký kůň", ""])
    }

    /// The ChatGPT-plan route end to end over the real URLSession stack (the failure seen on the MacBook:
    /// "The stream ended before the response completed").
    @Test func chatGPTPlanStreamCompletesOverURLSession() async throws {
        let provider = OpenAIResponsesProvider(authMode: .chatGPTPlan, credential: { "TEST-TOKEN-NOT-REAL" },
                                               http: client, baseURL: URL(string: "https://stub.invalid/plan")!)
        let request = CompletionRequest(model: "gpt-6.2-astra", mode: .accuracy, systemPrompt: "S", userPrompt: "U",
                                        image: nil, webSearch: false, useNativeSchema: false, schemaName: "s",
                                        schema: ["type": "object"], maxOutputTokens: 100)
        let response = try await provider.complete(request)
        #expect(response.text == #"{"questions":[]}"#)
        #expect(response.modelUsed == "gpt-6.2-astra")
        #expect(response.usage?.outputTokens == 3)
    }
}
