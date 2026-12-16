import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Minimal HTTP abstraction so providers can be tested with recorded fixtures.
public protocol HTTPClient: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// Streams the response body line by line (for Server-Sent Events).
    /// For non-2xx statuses the body is collected and returned as the single line.
    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>)
}

/// URLSession-backed client: ephemeral (no cookies, no disk cache), HTTPS only.
public final class URLSessionHTTPClient: HTTPClient {
    private let session: URLSession

    public convenience init(timeout: TimeInterval = 180) {
        self.init(timeout: timeout, protocolClasses: nil)
    }

    /// `protocolClasses` lets tests serve responses through the real URLSession stack without a network.
    init(timeout: TimeInterval, protocolClasses: [AnyClass]?) {
        let config = URLSessionConfiguration.ephemeral
        if let protocolClasses { config.protocolClasses = protocolClasses + (config.protocolClasses ?? []) }
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = 360
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.httpAdditionalHeaders = ["User-Agent": "AnswerBar/1.0 (macOS)"]
        self.session = URLSession(configuration: config)
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try Self.requireHTTPS(request)
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ProviderError.network("Not an HTTP response.") }
            return (data, http)
        } catch {
            throw Self.mapTransport(error)
        }
    }

    public func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        try Self.requireHTTPS(request)
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            throw Self.mapTransport(error)
        }
        guard let http = response as? HTTPURLResponse else { throw ProviderError.network("Not an HTTP response.") }
        let stream = AsyncThrowingStream<String, Error> { continuation in
            let task = Task {
                do {
                    // Not `bytes.lines`: it drops empty lines, and empty lines are what end an SSE event.
                    var splitter = LineSplitter()
                    for try await byte in bytes {
                        if let line = splitter.push(byte) { continuation.yield(line) }
                    }
                    if let line = splitter.finish() { continuation.yield(line) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.mapTransport(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (http, stream)
    }

    static func requireHTTPS(_ request: URLRequest) throws {
        guard request.url?.scheme?.lowercased() == "https" else {
            throw ProviderError.network("Refusing to send a request over a non-HTTPS connection.")
        }
    }

    static func mapTransport(_ error: Error) -> Error {
        if error is ProviderError || error is CancellationError { return error }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorCancelled: return CancellationError()
            case NSURLErrorTimedOut: return ProviderError.timeout
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost,
                 NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed:
                return ProviderError.network(ns.localizedDescription)
            default:
                return ProviderError.network(ns.localizedDescription)
            }
        }
        return ProviderError.network(Redactor.redact(String(describing: error)))
    }
}

/// Parses `data:` payloads of a Server-Sent Events stream.
/// Splits a byte stream into lines the way Server-Sent Events require: CRLF, LF or CR ends a line,
/// and empty lines are kept. Bytes are decoded as UTF-8 per line, so a character split across
/// network chunks stays intact.
struct LineSplitter: Sendable {
    private var buffer: [UInt8] = []
    private var afterCarriageReturn = false

    /// Feed one byte; returns a line when this byte ends one.
    mutating func push(_ byte: UInt8) -> String? {
        if afterCarriageReturn {
            afterCarriageReturn = false
            if byte == 0x0A { return nil }   // the LF of a CRLF pair
        }
        switch byte {
        case 0x0A:
            return flush()
        case 0x0D:
            afterCarriageReturn = true
            return flush()
        default:
            buffer.append(byte)
            return nil
        }
    }

    /// The last line when the stream ended without a line ending.
    mutating func finish() -> String? {
        buffer.isEmpty ? nil : flush()
    }

    private mutating func flush() -> String {
        defer { buffer.removeAll(keepingCapacity: true) }
        return String(decoding: buffer, as: UTF8.self)
    }
}

public struct SSEParser: Sendable {
    public struct Event: Sendable, Equatable {
        public var event: String?
        public var data: String
    }

    private var currentEvent: String?
    private var dataLines: [String] = []

    public init() {}

    /// Feed one line; returns an event when a blank line terminates it.
    public mutating func consume(_ line: String) -> Event? {
        if line.isEmpty {
            defer { currentEvent = nil; dataLines = [] }
            guard !dataLines.isEmpty else { return nil }
            return Event(event: currentEvent, data: dataLines.joined(separator: "\n"))
        }
        if line.hasPrefix(":") { return nil }
        if line.hasPrefix("event:") {
            currentEvent = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
        } else if line.hasPrefix("data:") {
            var value = String(line.dropFirst(5))
            if value.hasPrefix(" ") { value.removeFirst() }
            dataLines.append(value)
        }
        return nil
    }

    /// Flushes a trailing event if the stream ended without a blank line.
    public mutating func finish() -> Event? {
        consume("")
    }
}

/// Bounded retries with exponential backoff that honour Retry-After guidance.
public struct RetryPolicy: Sendable {
    public var maxRetries: Int
    public var baseDelay: Double
    public var maxDelay: Double

    public init(maxRetries: Int = 2, baseDelay: Double = 1.5, maxDelay: Double = 20) {
        self.maxRetries = maxRetries
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
    }

    public static let none = RetryPolicy(maxRetries: 0)

    public func run<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                return try await operation()
            } catch let error as ProviderError where error.isRetryable && attempt < maxRetries {
                let backoff = min(maxDelay, baseDelay * pow(2, Double(attempt)))
                let jitter = Double.random(in: 0...0.4) * backoff
                let delay = min(maxDelay, error.retryAfter ?? (backoff + jitter))
                // Retry-After guidance longer than our cap means "not now": surface it.
                if let after = error.retryAfter, after > maxDelay { throw error }
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
    }
}

extension URLRequest {
    /// Builds a JSON POST request.
    public static func jsonPOST(_ url: URL, body: JSONValue, headers: [String: String], timeout: TimeInterval = 180) throws -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.httpBody = try body.encoded()
        return request
    }

    public static func get(_ url: URL, headers: [String: String], timeout: TimeInterval = 30) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "GET"
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        return request
    }
}

/// Extracts a human-readable error message from common vendor error bodies.
public enum ErrorBody {
    public static func message(from data: Data) -> (message: String, code: String?, param: String?) {
        guard let value = try? JSONValue.decode(data) else {
            let text = String(decoding: data.prefix(400), as: UTF8.self)
            return (Redactor.redact(text), nil, nil)
        }
        let err = value["error"]
        let message = err?["message"]?.stringValue
            ?? err?.stringValue
            ?? value["detail"]?.stringValue
            ?? value["message"]?.stringValue
            ?? ""
        let code = err?["code"]?.stringValue ?? err?["type"]?.stringValue ?? err?["status"]?.stringValue
            ?? err?["code"]?.intValue.map(String.init)
        let param = err?["param"]?.stringValue
        return (Redactor.redact(message), code, param)
    }
}
