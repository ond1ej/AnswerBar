import Foundation
@testable import AnswerBarKit

/// Scripted `HTTPClient` for provider tests. Records every request and replays queued replies in order.
/// Never touches the network.
final class MockHTTPClient: HTTPClient, @unchecked Sendable {
    struct Reply: Sendable {
        var status: Int
        var headers: [String: String]
        var body: Data
    }

    private let lock = NSLock()
    private var queue: [Reply] = []
    private var recorded: [URLRequest] = []

    init() {}

    /// Queues one reply. The body is returned by `data(for:)`, or split on "\n" by `lines(for:)`.
    @discardableResult
    func enqueue(_ status: Int = 200, headers: [String: String] = [:], body: String) -> MockHTTPClient {
        lock.lock(); defer { lock.unlock() }
        queue.append(Reply(status: status, headers: headers, body: Data(body.utf8)))
        return self
    }

    /// Every request received so far, oldest first.
    var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    /// Replies still waiting in the queue.
    var pendingReplies: Int {
        lock.lock(); defer { lock.unlock() }
        return queue.count
    }

    /// The JSON body of the n-th recorded request.
    func jsonBody(_ index: Int = 0) throws -> JSONValue {
        let all = requests
        guard all.indices.contains(index), let body = all[index].httpBody else {
            throw ProviderError.invalidResponse("MockHTTPClient: no body recorded at index \(index)")
        }
        return try JSONValue.decode(body)
    }

    private func next(for request: URLRequest) throws -> (Reply, HTTPURLResponse) {
        lock.lock(); defer { lock.unlock() }
        recorded.append(request)
        guard !queue.isEmpty else {
            throw ProviderError.network("MockHTTPClient: no queued reply for \(request.url?.absoluteString ?? "?")")
        }
        let reply = queue.removeFirst()
        let response = HTTPURLResponse(url: request.url ?? URL(string: "https://mock.invalid")!,
                                       statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        return (reply, response)
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (reply, response) = try next(for: request)
        return (reply.body, response)
    }

    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        let (reply, response) = try next(for: request)
        let text = String(decoding: reply.body, as: UTF8.self)
        // Like the real client: a non-2xx body is returned whole as a single line.
        let lines: [String] = (200..<300).contains(reply.status)
            ? text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            : [text]
        let stream = AsyncThrowingStream<String, Error> { continuation in
            for line in lines { continuation.yield(line) }
            continuation.finish()
        }
        return (response, stream)
    }
}
