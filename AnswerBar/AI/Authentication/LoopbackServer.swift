import Foundation
import Network
import os

/// A one-shot HTTP listener on 127.0.0.1 that receives the OAuth redirect.
///
/// Binds to the IPv4 loopback address only (never `localhost`, never an external interface),
/// accepts the first `GET <path>?…` request whose `state` matches this sign-in attempt, answers
/// with a static page and stops. Requests with a missing or wrong `state` get a 400 and the
/// listener keeps waiting, so another local process cannot end the sign-in by calling first.
nonisolated final class LoopbackServer: @unchecked Sendable {
    enum Failure: LocalizedError {
        case couldNotStart(String)
        case timedOut

        var errorDescription: String? {
            switch self {
            case .couldNotStart(let reason): "The sign-in callback listener could not start: \(reason)"
            case .timedOut: "Sign-in timed out. Please try again."
            }
        }
    }

    let path: String
    private let expectedState: String
    private let listener: NWListener
    private let queue = DispatchQueue(label: "app.answerbar.oauth-loopback")
    private struct State {
        var continuation: CheckedContinuation<[String: String], Error>?
        var result: Result<[String: String], Error>?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    private init(listener: NWListener, path: String, expectedState: String) {
        self.listener = listener
        self.path = path
        self.expectedState = expectedState
    }

    /// Starts on `preferredPort`, falling back to a random free port. Returns once listening.
    /// `expectedState` must be non-empty: it is the OAuth `state` of this sign-in attempt.
    static func start(expectedState: String, preferredPort: UInt16 = 1455,
                      path: String = "/auth/callback") async throws -> LoopbackServer {
        precondition(!expectedState.isEmpty, "LoopbackServer needs the sign-in attempt's state.")
        do {
            return try await start(port: NWEndpoint.Port(rawValue: preferredPort) ?? .any, path: path, expectedState: expectedState)
        } catch {
            return try await start(port: .any, path: path, expectedState: expectedState)
        }
    }

    private static func start(port: NWEndpoint.Port, path: String, expectedState: String) async throws -> LoopbackServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: port)
        parameters.acceptLocalOnly = true
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw Failure.couldNotStart(error.localizedDescription)
        }
        let server = LoopbackServer(listener: listener, path: path, expectedState: expectedState)
        try await server.waitUntilReady()
        return server
    }

    var port: UInt16 { listener.port?.rawValue ?? 0 }
    var redirectURI: String { "http://127.0.0.1:\(port)\(path)" }

    private func waitUntilReady() async throws {
        let resumed = OSAllocatedUnfairLock(initialState: false)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            @Sendable func resume(_ result: Result<Void, Error>) {
                let first = resumed.withLock { done -> Bool in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume(with: result) }
            }
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    resume(.success(()))
                case .failed(let error), .waiting(let error):
                    self?.listener.cancel()
                    resume(.failure(Failure.couldNotStart(error.localizedDescription)))
                case .cancelled:
                    resume(.failure(CancellationError()))
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener.start(queue: queue)
        }
    }

    /// Waits for the redirect's query parameters. Cancelling the task stops the listener.
    func waitForCallback(timeout: Duration = .seconds(300)) async throws -> [String: String] {
        let timer = Task { [weak self] in
            try await Task.sleep(for: timeout)
            self?.finish(.failure(Failure.timedOut))
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let earlyResult = state.withLock { s -> Result<[String: String], Error>? in
                    if let result = s.result { return result }
                    s.continuation = continuation
                    return nil
                }
                if let earlyResult { continuation.resume(with: earlyResult) }
            }
        } onCancel: {
            finish(.failure(CancellationError()))
        }
    }

    func stop() {
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<[String: String], Error>) {
        let continuation = state.withLock { s -> CheckedContinuation<[String: String], Error>? in
            guard s.result == nil else { return nil }
            s.result = result
            defer { s.continuation = nil }
            return s.continuation
        }
        listener.cancel()
        continuation?.resume(with: result)
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, _ in
            guard let self else { connection.cancel(); return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let firstLine = request.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
            let parts = firstLine.split(separator: " ")
            guard parts.count >= 2, parts[0] == "GET",
                  let components = URLComponents(string: "http://127.0.0.1" + parts[1]),
                  components.path == self.path else {
                self.respond(connection, status: "404 Not Found", body: Self.page(title: "Not found", message: ""))
                return
            }
            var query: [String: String] = [:]
            for item in components.queryItems ?? [] where query[item.name] == nil {
                query[item.name] = item.value ?? ""
            }
            guard let returnedState = query["state"], PKCE.constantTimeEquals(returnedState, self.expectedState) else {
                // Not this attempt's redirect: refuse it and keep listening.
                self.respond(connection, status: "400 Bad Request",
                             body: Self.page(title: "Not this sign-in", message: "This link does not belong to the sign-in AnswerBar is waiting for."))
                return
            }
            let succeeded = query["code"] != nil && query["error"] == nil
            let body = succeeded
                ? Self.page(title: "Signed in", message: "You can close this tab and return to AnswerBar.")
                : Self.page(title: "Sign-in not completed", message: "You can close this tab and return to AnswerBar.")
            self.respond(connection, status: "200 OK", body: body)
            self.finish(.success(query))
        }
    }

    private func respond(_ connection: NWConnection, status: String, body: String) {
        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\n"
            + "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\n"
            + "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(header.utf8) + bodyData, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func page(title: String, message: String) -> String {
        """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><title>AnswerBar – \(title)</title>
        <style>body{font:16px -apple-system,system-ui,sans-serif;display:grid;place-items:center;height:90vh;\
        color:#222}@media(prefers-color-scheme:dark){body{background:#1e1e1e;color:#eee}}</style></head>
        <body><main><h1>\(title)</h1><p>\(message)</p></main></body></html>
        """
    }
}
