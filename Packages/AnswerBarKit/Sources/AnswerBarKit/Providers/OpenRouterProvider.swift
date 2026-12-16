import Foundation

/// OpenRouter (`POST /api/v1/chat/completions`), an OpenAI-compatible gateway, with an API key.
///
/// * Vision: `image_url` content part with a base64 data URL.
/// * Structured output: `response_format` json_schema plus `provider.require_parameters`.
/// * Reasoning: unified `reasoning.effort`.
/// * Web search: the `web` plugin (citations arrive as `url_citation` annotations).
public struct OpenRouterProvider: AIProvider {
    public let kind: ProviderKind = .openRouter

    private let baseURL: URL
    private let http: any HTTPClient
    private let credential: CredentialProvider

    public init(credential: @escaping CredentialProvider, http: any HTTPClient = URLSessionHTTPClient(),
                baseURL: URL = URL(string: "https://openrouter.ai/api/v1")!) {
        self.credential = credential
        self.http = http
        self.baseURL = baseURL
    }

    public var capabilities: ProviderCapabilities {
        ProviderCapabilities(
            visionInput: true, nativeStructuredOutput: true, nativeWebSearch: true, streaming: false,
            reasoningConfiguration: true, usageReporting: true, modelListing: true, authMethod: .apiKey,
            notes: [
                "OpenRouter web search (Exa) costs about $0.007 per request on top of model tokens; native engines pass through provider pricing.",
                "Structured output support varies by model; require_parameters routes only to endpoints that support it."
            ])
    }

    // MARK: Models

    public func listModels() async throws -> [ModelInfo] {
        let key = try await credential()
        let (data, response) = try await http.data(for: URLRequest.get(baseURL.appendingPathComponent("models"),
                                                                       headers: headers(key: key)))
        guard (200..<300).contains(response.statusCode) else {
            throw mapError(status: response.statusCode, message: ErrorBody.message(from: data).message,
                           retryAfter: HTTPErrorMapper.retryAfter(from: response), request: nil)
        }
        let value = try JSONValue.decode(data)
        var models: [ModelInfo] = []
        for item in value["data"]?.arrayValue ?? [] {
            guard let id = item["id"]?.stringValue else { continue }
            let modalities = item["architecture"]?["input_modalities"]?.arrayValue?.compactMap(\.stringValue) ?? []
            guard modalities.contains("image") else { continue }
            let params = item["supported_parameters"]?.arrayValue?.compactMap(\.stringValue) ?? []
            models.append(ModelInfo(
                id: id, displayName: item["name"]?.stringValue ?? id,
                supportsVision: true,
                supportsStructuredOutput: params.contains("structured_outputs") || params.contains("response_format"),
                supportsWebSearch: nil,
                supportsReasoning: params.contains("reasoning"),
                contextWindow: item["context_length"]?.intValue,
                pricingNote: Self.pricingNote(item["pricing"])))
        }
        return models
    }

    static func pricingNote(_ pricing: JSONValue?) -> String? {
        func perMillion(_ v: JSONValue?) -> Double? {
            let raw = v?.stringValue.flatMap(Double.init) ?? v?.doubleValue
            guard let raw, raw >= 0 else { return nil }
            return raw * 1_000_000
        }
        guard let prompt = perMillion(pricing?["prompt"]), let completion = perMillion(pricing?["completion"]) else { return nil }
        return String(format: "$%.2f / $%.2f per 1M tokens", prompt, completion)
    }

    // MARK: Completion

    public func complete(_ request: CompletionRequest) async throws -> ProviderResponse {
        let key = try await credential()
        var useReasoning = true
        while true {
            try Task.checkCancellation()
            let body = makeBody(request, reasoning: useReasoning)
            let urlRequest = try URLRequest.jsonPOST(baseURL.appendingPathComponent("chat/completions"), body: body,
                                                     headers: headers(key: key))
            let (data, response) = try await http.data(for: urlRequest)
            let retryAfter = HTTPErrorMapper.retryAfter(from: response)
            let status = response.statusCode

            if !(200..<300).contains(status) {
                let message = ErrorBody.message(from: data).message
                if useReasoning, request.useNativeSchema, Self.isUnspecifiedNoEndpoints(status: status, message: message) {
                    // require_parameters filters out endpoints without reasoning support; retry without it.
                    useReasoning = false
                    continue
                }
                throw mapError(status: status, message: message, retryAfter: retryAfter, request: request)
            }

            let value = try JSONValue.decode(data)
            // OpenRouter can report an upstream failure inside an HTTP 200 body.
            if let error = value["error"], !error.isNull {
                let code = error["code"]?.intValue ?? 502
                let message = Redactor.redact(error["message"]?.stringValue ?? "The provider returned an error.")
                throw mapError(status: (400...599).contains(code) ? code : 502, message: message,
                               retryAfter: retryAfter, request: request)
            }
            let parsed = try Self.parse(value, webSearchRequested: request.webSearch)
            return ProviderResponse(text: parsed.text, sources: parsed.sources, webSearchPerformed: parsed.searched,
                                    usage: parsed.usage, modelUsed: value["model"]?.stringValue ?? request.model,
                                    requestID: value["id"]?.stringValue)
        }
    }

    func makeBody(_ request: CompletionRequest, reasoning: Bool) -> JSONValue {
        var userContent: [JSONValue] = [["type": "text", "text": .string(request.userPrompt)]]
        if let image = request.image {
            userContent.append(["type": "image_url", "image_url": ["url": .string(image.dataURL)]])
        }
        var body: [String: JSONValue] = [
            "model": .string(request.model),
            "messages": [
                ["role": "system", "content": .string(request.systemPrompt)],
                ["role": "user", "content": .array(userContent)]
            ],
            "max_tokens": .number(Double(request.maxOutputTokens))
        ]
        if reasoning {
            body["reasoning"] = ["effort": .string(Self.effort(for: request.mode))]
        }
        if request.useNativeSchema {
            body["response_format"] = [
                "type": "json_schema",
                "json_schema": ["name": .string(request.schemaName), "strict": true, "schema": request.schema]
            ]
            body["provider"] = ["require_parameters": true]
        }
        if request.webSearch {
            body["plugins"] = [["id": "web", "max_results": .number(Double(Self.maxResults(for: request.mode)))]]
        }
        return .object(body)
    }

    // MARK: Parsing

    struct Parsed {
        var text: String
        var sources: [SourceReference]
        var searched: Bool
        var usage: TokenUsage
    }

    static func parse(_ value: JSONValue, webSearchRequested: Bool) throws -> Parsed {
        guard let choice = value["choices"]?[0] else {
            throw ProviderError.invalidResponse("The model returned no choices.")
        }
        if let error = choice["error"], !error.isNull {
            let code = error["code"]?.intValue ?? 502
            throw ProviderError.serverError(status: (400...599).contains(code) ? code : 502,
                                            message: Redactor.redact(error["message"]?.stringValue ?? "The provider returned an error."))
        }
        let message = choice["message"]
        if let refusal = message?["refusal"]?.stringValue, !refusal.isEmpty {
            throw ProviderError.refusal(refusal)
        }
        let finish = choice["finish_reason"]?.stringValue
        if finish == "content_filter" {
            throw ProviderError.refusal("The response was blocked by a content filter.")
        }
        if finish == "length" {
            throw ProviderError.invalidResponse("The response was truncated at the output limit.")
        }
        let text: String
        if let s = message?["content"]?.stringValue {
            text = s
        } else if let parts = message?["content"]?.arrayValue {
            text = parts.compactMap { $0["text"]?.stringValue }.joined()
        } else {
            text = ""
        }
        guard !text.isEmpty else { throw ProviderError.invalidResponse("The model returned no text.") }

        var sources: [SourceReference] = []
        var citations = 0
        for annotation in message?["annotations"]?.arrayValue ?? [] where annotation["type"]?.stringValue == "url_citation" {
            citations += 1
            let node = annotation["url_citation"]
            if let url = node?["url"]?.stringValue.flatMap(TextUtil.safeWebURL) {
                sources.append(SourceReference(kind: .web, title: node?["title"]?.stringValue ?? url, url: url,
                                               snippet: node?["content"]?.stringValue.map { String($0.prefix(300)) }))
            }
        }
        let usageValue = value["usage"]
        let usage = TokenUsage(inputTokens: usageValue?["prompt_tokens"]?.intValue,
                               outputTokens: usageValue?["completion_tokens"]?.intValue)
        return Parsed(text: text, sources: dedupe(sources), searched: webSearchRequested && citations > 0, usage: usage)
    }

    private static func dedupe(_ refs: [SourceReference]) -> [SourceReference] {
        var seen = Set<String>()
        return refs.filter { seen.insert($0.url.flatMap(TextUtil.urlKey) ?? $0.title).inserted }
    }

    // MARK: Helpers

    private func headers(key: String) -> [String: String] {
        ["Authorization": "Bearer \(key)", "X-Title": "AnswerBar"]
    }

    /// "No endpoints found" without a named parameter: the routing filter rejected the combination.
    private static func isUnspecifiedNoEndpoints(status: Int, message: String) -> Bool {
        guard status == 400 || status == 404 else { return false }
        let lower = message.lowercased()
        return lower.contains("no endpoints found") && !lower.contains("response_format") && !lower.contains("structured")
            && !lower.contains("image") && !lower.contains("plugin") && !lower.contains("web")
    }

    private func mapError(status: Int, message: String, retryAfter: Double?, request: CompletionRequest?) -> ProviderError {
        let lower = message.lowercased()
        if status == 400 || status == 404 {
            let noEndpoints = lower.contains("no endpoints found")
            if lower.contains("response_format") || lower.contains("json_schema") || lower.contains("structured") {
                if noEndpoints || lower.contains("not support") || lower.contains("unsupported") {
                    return .unsupportedCapability(capability: "structured_output", message: message)
                }
            }
            if lower.contains("image") && (noEndpoints || lower.contains("not support")) {
                return .unsupportedCapability(capability: "vision", message: message)
            }
            if lower.contains("plugin") || lower.contains("web search") || (noEndpoints && lower.contains("web")) {
                return .unsupportedCapability(capability: "web_search", message: message)
            }
            if noEndpoints, request?.useNativeSchema == true {
                // require_parameters left no endpoint for this model: let the caller retry with a prompt schema.
                return .unsupportedCapability(capability: "structured_output", message: message)
            }
        }
        return HTTPErrorMapper.map(status: status, message: message, retryAfter: retryAfter)
    }

    static func effort(for mode: PerformanceMode) -> String {
        switch mode {
        case .accuracy: "high"
        case .balanced: "medium"
        case .fast: "low"
        }
    }

    static func maxResults(for mode: PerformanceMode) -> Int {
        switch mode {
        case .accuracy: 5
        case .balanced: 3
        case .fast: 2
        }
    }
}
