import Foundation

/// How the OpenAI Responses API is authenticated.
public enum OpenAIAuthMode: Sendable {
    /// Pay-as-you-go API key. Non-streaming.
    case apiKey
    /// "Sign in with ChatGPT" token sharing: uses the user's ChatGPT plan allowance.
    /// The route requires `stream: true`, `store: false` and rejects several parameters.
    case chatGPTPlan
}

/// OpenAI Responses API (`POST /v1/responses`) over raw HTTPS, in two auth modes.
///
/// * Vision: `input_image` content part with a base64 data URL.
/// * Structured output: `text.format` with `type: json_schema`.
/// * Reasoning: `reasoning.effort` on reasoning-capable model families only.
/// * Web search: `web_search` tool plus `include: web_search_call.action.sources`.
/// * ChatGPT-plan mode: streamed (SSE); success only on `response.completed`.
public struct OpenAIResponsesProvider: AIProvider {
    public let authMode: OpenAIAuthMode
    public var kind: ProviderKind { authMode == .apiKey ? .openAIAPI : .openAIChatGPT }

    private let baseURL: URL
    private let http: any HTTPClient
    private let credential: CredentialProvider

    public init(authMode: OpenAIAuthMode, credential: @escaping CredentialProvider,
                http: any HTTPClient = URLSessionHTTPClient(),
                baseURL: URL = URL(string: "https://api.openai.com/v1")!) {
        self.authMode = authMode
        self.credential = credential
        self.http = http
        self.baseURL = baseURL
    }

    public var capabilities: ProviderCapabilities {
        switch authMode {
        case .apiKey:
            return ProviderCapabilities(
                visionInput: true, nativeStructuredOutput: true, nativeWebSearch: true, streaming: false,
                reasoningConfiguration: true, usageReporting: true, modelListing: true, authMethod: .apiKey,
                notes: ["Billed per token by OpenAI; web search has an additional per-call fee."])
        case .chatGPTPlan:
            return ProviderCapabilities(
                visionInput: true, nativeStructuredOutput: true, nativeWebSearch: true, streaming: true,
                reasoningConfiguration: true, usageReporting: true, modelListing: true, authMethod: .chatGPTSignIn,
                notes: [
                    "Uses your ChatGPT plan allowance (Plus has a shared 5-hour limit). AnswerBar never falls back to paid API billing.",
                    "Structured output on the plan route is not documented; AnswerBar falls back to validated prompt-only JSON if rejected.",
                    "Web search is subject to model and workspace policy."
                ])
        }
    }

    // MARK: Models

    public func listModels() async throws -> [ModelInfo] {
        let token = try await credential()
        let request = URLRequest.get(baseURL.appendingPathComponent("models"), headers: headers(token: token, stream: false))
        let (data, response) = try await http.data(for: request)
        if !(200..<300).contains(response.statusCode) {
            throw mapHTTPError(status: response.statusCode, data: data, retryAfter: HTTPErrorMapper.retryAfter(from: response))
        }
        let value = try JSONValue.decode(data)
        var models: [ModelInfo] = []

        if let planModels = value["models"]?.arrayValue {
            // ChatGPT-plan shape: {"models":[{"slug","display_name","visibility"}]}
            for item in planModels {
                guard let slug = item["slug"]?.stringValue ?? item["id"]?.stringValue,
                      item["visibility"]?.stringValue == "list" else { continue }
                models.append(ModelInfo(id: slug, displayName: item["display_name"]?.stringValue ?? slug,
                                        supportsVision: Self.knownVision(slug),
                                        supportsReasoning: Self.supportsReasoning(slug) ? true : nil))
            }
        } else {
            for item in value["data"]?.arrayValue ?? [] {
                guard let id = item["id"]?.stringValue, Self.isChatFamily(id) else { continue }
                models.append(ModelInfo(id: id, displayName: id, supportsVision: Self.knownVision(id),
                                        supportsReasoning: Self.supportsReasoning(id) ? true : nil))
            }
        }
        var seen = Set<String>()
        return models.filter { seen.insert($0.id).inserted }.sorted { $0.id < $1.id }
    }

    // MARK: Completion

    public func complete(_ request: CompletionRequest) async throws -> ProviderResponse {
        let token = try await credential()
        var useReasoning = Self.supportsReasoning(request.model)
        while true {
            try Task.checkCancellation()
            let body = makeBody(request, reasoning: useReasoning)
            let urlRequest = try URLRequest.jsonPOST(baseURL.appendingPathComponent("responses"), body: body,
                                                     headers: headers(token: token, stream: authMode == .chatGPTPlan))
            let outcome: ProviderResponse?
            switch authMode {
            case .apiKey: outcome = try await runNonStreaming(urlRequest, request: request, useReasoning: useReasoning)
            case .chatGPTPlan: outcome = try await runStreaming(urlRequest, request: request, useReasoning: useReasoning)
            }
            if let outcome { return outcome }
            useReasoning = false   // the vendor rejected `reasoning`: retry once without it
        }
    }

    /// Returns nil when the call must be repeated without `reasoning`.
    private func runNonStreaming(_ urlRequest: URLRequest, request: CompletionRequest, useReasoning: Bool) async throws -> ProviderResponse? {
        let (data, response) = try await http.data(for: urlRequest)
        if !(200..<300).contains(response.statusCode) {
            if response.statusCode == 400, useReasoning, Self.rejectsReasoning(data) { return nil }
            throw mapHTTPError(status: response.statusCode, data: data, retryAfter: HTTPErrorMapper.retryAfter(from: response))
        }
        let value = try JSONValue.decode(data)
        return try finish(value, request: request, requestID: response.value(forHTTPHeaderField: "x-request-id"))
    }

    private func runStreaming(_ urlRequest: URLRequest, request: CompletionRequest, useReasoning: Bool) async throws -> ProviderResponse? {
        let (response, stream) = try await http.lines(for: urlRequest)
        let requestID = response.value(forHTTPHeaderField: "x-request-id")
        guard (200..<300).contains(response.statusCode) else {
            var collected: [String] = []
            for try await line in stream { collected.append(line) }
            let data = Data(collected.joined(separator: "\n").utf8)
            if response.statusCode == 400, useReasoning, Self.rejectsReasoning(data) { return nil }
            throw mapHTTPError(status: response.statusCode, data: data, retryAfter: HTTPErrorMapper.retryAfter(from: response))
        }
        var parser = SSEParser()
        var deltas = ""
        for try await line in stream {
            if let event = parser.consume(line),
               let result = try handle(event, deltas: &deltas, request: request, requestID: requestID) {
                return result
            }
        }
        if let event = parser.finish(),
           let result = try handle(event, deltas: &deltas, request: request, requestID: requestID) {
            return result
        }
        throw ProviderError.invalidResponse("The stream ended before the response completed.")
    }

    /// Handles one SSE event. Returns a response only for `response.completed`.
    private func handle(_ event: SSEParser.Event, deltas: inout String, request: CompletionRequest,
                        requestID: String?) throws -> ProviderResponse? {
        guard let data = try? JSONValue.decode(Data(event.data.utf8)) else { return nil }   // e.g. "[DONE]"
        let type = data["type"]?.stringValue ?? event.event ?? ""
        switch type {
        case "response.output_text.delta":
            if let delta = data["delta"]?.stringValue { deltas += delta }
            return nil
        case "response.completed":
            guard let value = data["response"] else {
                throw ProviderError.invalidResponse("response.completed carried no response object.")
            }
            return try finish(value, request: request, requestID: requestID, streamedText: deltas)
        case "response.failed":
            let error = data["response"]?["error"] ?? data["error"]
            throw embeddedError(error)
        case "error":
            throw embeddedError(data["error"] ?? data)
        case "response.incomplete":
            let reason = data["response"]?["incomplete_details"]?["reason"]?.stringValue ?? "unknown"
            throw ProviderError.invalidResponse("incomplete: \(reason)")
        default:
            return nil
        }
    }

    /// Turns a full response object into a `ProviderResponse`.
    private func finish(_ value: JSONValue, request: CompletionRequest, requestID: String?,
                        streamedText: String = "") throws -> ProviderResponse {
        if value["status"]?.stringValue == "failed" {
            throw embeddedError(value["error"])
        }
        var parsed = try Self.parse(value)
        if parsed.text.isEmpty, !streamedText.isEmpty { parsed.text = streamedText }
        guard !parsed.text.isEmpty else {
            throw ProviderError.invalidResponse("The model returned no text.")
        }
        return ProviderResponse(text: parsed.text, sources: parsed.sources, webSearchPerformed: parsed.searched,
                                usage: parsed.usage, modelUsed: value["model"]?.stringValue ?? request.model,
                                requestID: requestID)
    }

    // MARK: Request

    func makeBody(_ request: CompletionRequest, reasoning: Bool) -> JSONValue {
        var content: [JSONValue] = [["type": "input_text", "text": .string(request.userPrompt)]]
        if let image = request.image {
            content.append(["type": "input_image", "image_url": .string(image.dataURL), "detail": "high"])
        }
        var body: [String: JSONValue] = [
            "model": .string(request.model),
            "instructions": .string(request.systemPrompt),
            "input": [["role": "user", "content": .array(content)]],
            "store": false
        ]
        switch authMode {
        case .apiKey:
            body["max_output_tokens"] = .number(Double(request.maxOutputTokens))
        case .chatGPTPlan:
            // The plan route requires streaming and rejects max_output_tokens, temperature, top_p,
            // metadata, user, truncation, background and previous_response_id: none are sent.
            body["stream"] = true
        }
        if request.useNativeSchema {
            body["text"] = ["format": [
                "type": "json_schema", "name": .string(request.schemaName),
                "schema": request.schema, "strict": true
            ]]
        }
        if request.webSearch {
            body["tools"] = [["type": "web_search", "search_context_size": .string(Self.searchContextSize(for: request.mode))]]
            body["include"] = ["web_search_call.action.sources"]
        }
        if reasoning {
            body["reasoning"] = ["effort": .string(Self.effort(for: request.mode))]
        }
        return .object(body)
    }

    private func headers(token: String, stream: Bool) -> [String: String] {
        var h = ["Authorization": "Bearer \(token)"]
        if stream { h["Accept"] = "text/event-stream" }
        return h
    }

    // MARK: Parsing

    struct Parsed {
        var text: String
        var sources: [SourceReference]
        var searched: Bool
        var usage: TokenUsage
    }

    static func parse(_ value: JSONValue) throws -> Parsed {
        if value["status"]?.stringValue == "incomplete" {
            let reason = value["incomplete_details"]?["reason"]?.stringValue ?? "unknown"
            throw ProviderError.invalidResponse("incomplete: \(reason)")
        }
        var texts: [String] = []
        var sources: [SourceReference] = []
        var searchCalls = 0
        var citations = 0
        for item in value["output"]?.arrayValue ?? [] {
            switch item["type"]?.stringValue {
            case "web_search_call":
                if item["status"]?.stringValue != "failed" { searchCalls += 1 }
                for source in item["action"]?["sources"]?.arrayValue ?? [] {
                    if let url = source["url"]?.stringValue.flatMap(TextUtil.safeWebURL) {
                        sources.append(SourceReference(kind: .web, title: source["title"]?.stringValue ?? url, url: url))
                    }
                }
            case "message":
                for part in item["content"]?.arrayValue ?? [] {
                    switch part["type"]?.stringValue {
                    case "refusal":
                        throw ProviderError.refusal(part["refusal"]?.stringValue ?? "The model declined to answer.")
                    case "output_text":
                        if let t = part["text"]?.stringValue { texts.append(t) }
                        for annotation in part["annotations"]?.arrayValue ?? [] where annotation["type"]?.stringValue == "url_citation" {
                            citations += 1
                            // The Responses API puts url/title directly on the annotation.
                            let node = annotation["url_citation"] ?? annotation
                            if let url = node["url"]?.stringValue.flatMap(TextUtil.safeWebURL) {
                                sources.append(SourceReference(kind: .web, title: node["title"]?.stringValue ?? url, url: url))
                            }
                        }
                    default:
                        break
                    }
                }
            default:
                break
            }
        }
        let usageValue = value["usage"]
        let usage = TokenUsage(inputTokens: usageValue?["input_tokens"]?.intValue,
                               outputTokens: usageValue?["output_tokens"]?.intValue,
                               webSearchRequests: searchCalls > 0 ? searchCalls : nil)
        let text = texts.last(where: { JSONExtraction.firstJSONObject(in: $0) != nil }) ?? texts.joined(separator: "\n")
        return Parsed(text: text, sources: dedupe(sources), searched: searchCalls > 0 || citations > 0, usage: usage)
    }

    private static func dedupe(_ refs: [SourceReference]) -> [SourceReference] {
        var seen = Set<String>()
        return refs.filter { seen.insert($0.url.flatMap(TextUtil.urlKey) ?? $0.title).inserted }
    }

    // MARK: Errors

    private static func rejectsReasoning(_ data: Data) -> Bool {
        ErrorBody.message(from: data).message.lowercased().contains("reasoning")
    }

    private func mapHTTPError(status: Int, data: Data, retryAfter: Double?) -> ProviderError {
        let (message, code, param) = ErrorBody.message(from: data)
        if authMode == .chatGPTPlan, let planError = Self.planError(code: code, param: param, message: message) {
            return planError
        }
        let lower = message.lowercased()
        if status == 400, let refined = Self.refineBadRequest(lower: lower, message: message) { return refined }
        if authMode == .chatGPTPlan {
            if status == 401 {
                return .authExpired(message.isEmpty ? "Your ChatGPT sign-in has expired." : message)
            }
            if status == 429, lower.contains("usage limit") { return .usageLimitReached(message) }
        }
        return HTTPErrorMapper.map(status: status, message: message, retryAfter: retryAfter)
    }

    /// Error object embedded in a stream event or a failed response.
    private func embeddedError(_ error: JSONValue?) -> ProviderError {
        let message = Redactor.redact(error?["message"]?.stringValue ?? "The request failed.")
        let code = error?["code"]?.stringValue
        let param = error?["param"]?.stringValue
        if authMode == .chatGPTPlan, let planError = Self.planError(code: code, param: param, message: message) {
            return planError
        }
        let lower = message.lowercased()
        if let refined = Self.refineBadRequest(lower: lower, message: message) { return refined }
        switch code {
        case "rate_limit_exceeded":
            return .rateLimited(retryAfter: nil, message: message)
        case "insufficient_quota":
            return authMode == .chatGPTPlan ? .usageLimitReached(message) : .quotaExceeded(message)
        case "server_error", "overloaded":
            return .serverError(status: 500, message: message)
        default:
            return .invalidResponse(code.map { "\($0): \(message)" } ?? message)
        }
    }

    /// Message-based refinement of a 400: lets the caller retry without the feature.
    private static func refineBadRequest(lower: String, message: String) -> ProviderError? {
        if lower.contains("web_search") {
            return .unsupportedCapability(capability: "web_search", message: message)
        }
        if lower.contains("json_schema") || lower.contains("text.format") || lower.contains("response_format") {
            return .unsupportedCapability(capability: "structured_output", message: message)
        }
        if lower.contains("image") && lower.contains("not support") {
            return .unsupportedCapability(capability: "vision", message: message)
        }
        return nil
    }

    /// ChatGPT-plan token-sharing error codes.
    private static func planError(code: String?, param: String?, message: String) -> ProviderError? {
        switch code {
        case "subscription_sharing_user_not_eligible", "subscription_sharing_route_not_supported":
            return .notEligible(message.isEmpty ? "This ChatGPT account cannot use plan sharing." : message)
        case "subscription_sharing_usage_limit_exceeded":
            return .usageLimitReached(message.isEmpty ? "Your ChatGPT plan usage limit has been reached." : message)
        case "subscription_sharing_usage_unavailable":
            return .serverError(status: 503, message: message.isEmpty ? "Plan usage is temporarily unavailable." : message)
        case "subscription_sharing_unsupported_capability":
            let p = (param ?? "").lowercased()
            if p.contains("tools") || p.contains("web_search") {
                return .unsupportedCapability(capability: "web_search", message: message)
            }
            if p.contains("text") || p.contains("format") {
                return .unsupportedCapability(capability: "structured_output", message: message)
            }
            return .badRequest(message)
        case "subscription_sharing_invalid_user":
            return .authExpired(message.isEmpty ? "Your ChatGPT sign-in has expired." : message)
        case "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context":
            return .notEligible("ChatGPT plan usage was not authorized for this sign-in. Sign in again, or choose another provider.")
        default:
            return nil
        }
    }

    // MARK: Model helpers

    static func effort(for mode: PerformanceMode) -> String {
        switch mode {
        case .accuracy: "high"
        case .balanced: "medium"
        case .fast: "low"
        }
    }

    static func searchContextSize(for mode: PerformanceMode) -> String { effort(for: mode) }

    /// Reasoning-capable families accept `reasoning.effort`.
    static func supportsReasoning(_ model: String) -> Bool {
        ["gpt-5", "gpt-6", "o1", "o3", "o4"].contains(where: { model.hasPrefix($0) })
    }

    private static func knownVision(_ id: String) -> Bool? {
        ["gpt-4o", "gpt-4.1", "gpt-5", "gpt-6", "o3", "o4"].contains(where: { id.hasPrefix($0) }) ? true : nil
    }

    private static func isChatFamily(_ id: String) -> Bool {
        let lower = id.lowercased()
        guard ["gpt-", "o1", "o3", "o4", "chatgpt-"].contains(where: { lower.hasPrefix($0) }) else { return false }
        let excluded = ["audio", "realtime", "tts", "transcribe", "embedding", "image", "dall-e", "whisper",
                        "moderation", "search-preview", "computer-use"]
        return !excluded.contains(where: { lower.contains($0) })
    }

    /// The models OpenAI's current models page recommends per mode; nil when not offered.
    public static func suggestedModel(for mode: PerformanceMode, among ids: [String]) -> String? {
        let wanted: String
        switch mode {
        case .accuracy: wanted = "gpt-6.2-astra"
        case .balanced: wanted = "gpt-6.2-sol"
        case .fast: wanted = "gpt-6-luna"
        }
        return ids.contains(wanted) ? wanted : nil
    }
}
