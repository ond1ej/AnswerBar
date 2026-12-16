import Foundation

/// Google Gemini API (`generateContent`, v1beta REST) over raw HTTPS with an API key.
///
/// * Vision: `inline_data` part with base64 data.
/// * Structured output: `generationConfig.responseMimeType` + `responseJsonSchema`.
/// * Reasoning: `thinkingConfig` (`thinkingLevel` on Gemini 3, `thinkingBudget` on Gemini 2.5).
/// * Web search: the `google_search` grounding tool.
///
/// The request shapes were written from the stable v1beta REST contract without access to the live docs.
public struct GeminiProvider: AIProvider {
    public let kind: ProviderKind = .gemini

    private let baseURL: URL
    private let http: any HTTPClient
    private let credential: CredentialProvider

    public init(credential: @escaping CredentialProvider, http: any HTTPClient = URLSessionHTTPClient(),
                baseURL: URL = URL(string: "https://generativelanguage.googleapis.com/v1beta")!) {
        self.credential = credential
        self.http = http
        self.baseURL = baseURL
    }

    public var capabilities: ProviderCapabilities {
        ProviderCapabilities(
            visionInput: true, nativeStructuredOutput: true, nativeWebSearch: true, streaming: false,
            reasoningConfiguration: true, usageReporting: true, modelListing: true, authMethod: .apiKey,
            notes: [
                "Request shapes not verified against live docs; run the connection test after adding a key.",
                "Google Search grounding may be billed per search on top of tokens, depending on model and tier (unverified).",
                "Gemini 2.x models reject Google Search combined with JSON output mode; AnswerBar falls back to prompt-only JSON."
            ])
    }

    // MARK: Models

    public func listModels() async throws -> [ModelInfo] {
        let key = try await credential()
        var models: [ModelInfo] = []
        var pageToken: String?
        repeat {
            var comps = URLComponents(url: baseURL.appendingPathComponent("models"), resolvingAgainstBaseURL: false)!
            var items = [URLQueryItem(name: "pageSize", value: "1000")]
            if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            comps.queryItems = items
            let (data, response) = try await http.data(for: URLRequest.get(comps.url!, headers: headers(key: key)))
            try check(response, data)
            let value = try JSONValue.decode(data)
            for item in value["models"]?.arrayValue ?? [] {
                guard let name = item["name"]?.stringValue, Self.isUsableModel(name: name, item: item) else { continue }
                let id = Self.stripModelsPrefix(name)
                models.append(ModelInfo(id: id, displayName: item["displayName"]?.stringValue ?? id,
                                        supportsVision: true, supportsStructuredOutput: nil, supportsWebSearch: nil,
                                        supportsReasoning: item["thinking"]?.boolValue,
                                        contextWindow: item["inputTokenLimit"]?.intValue))
            }
            let next = value["nextPageToken"]?.stringValue
            pageToken = (next?.isEmpty == false) ? next : nil
        } while pageToken != nil
        var seen = Set<String>()
        return models.filter { seen.insert($0.id).inserted }.sorted { $0.id < $1.id }
    }

    // MARK: Completion

    public func complete(_ request: CompletionRequest) async throws -> ProviderResponse {
        let key = try await credential()
        let url = try endpoint(for: request.model)
        var useThinking = Self.thinkingConfig(for: request.model, mode: request.mode) != nil
        while true {
            try Task.checkCancellation()
            let body = makeBody(request, thinking: useThinking)
            let urlRequest = try URLRequest.jsonPOST(url, body: body, headers: headers(key: key))
            let (data, response) = try await http.data(for: urlRequest)
            if response.statusCode == 400, useThinking,
               ErrorBody.message(from: data).message.lowercased().contains("thinking") {
                useThinking = false
                continue
            }
            try check(response, data)
            let value = try JSONValue.decode(data)
            let parsed = try Self.parse(value)
            return ProviderResponse(text: parsed.text, sources: parsed.sources, webSearchPerformed: parsed.searched,
                                    usage: parsed.usage, modelUsed: value["modelVersion"]?.stringValue ?? request.model,
                                    requestID: value["responseId"]?.stringValue)
        }
    }

    func makeBody(_ request: CompletionRequest, thinking: Bool) -> JSONValue {
        var parts: [JSONValue] = []
        if let image = request.image {
            parts.append(["inline_data": ["mime_type": .string(image.mimeType), "data": .string(image.base64)]])
        }
        parts.append(["text": .string(request.userPrompt)])

        var generation: [String: JSONValue] = ["maxOutputTokens": .number(Double(request.maxOutputTokens))]
        if request.useNativeSchema {
            generation["responseMimeType"] = "application/json"
            generation["responseJsonSchema"] = request.schema
        }
        if thinking, let config = Self.thinkingConfig(for: request.model, mode: request.mode) {
            generation["thinkingConfig"] = config
        }
        var body: [String: JSONValue] = [
            "systemInstruction": ["parts": [["text": .string(request.systemPrompt)]]],
            "contents": [["role": "user", "parts": .array(parts)]],
            "generationConfig": .object(generation)
        ]
        if request.webSearch {
            body["tools"] = [["google_search": [:]]]
        }
        return .object(body)
    }

    /// `thinkingLevel` for Gemini 3, `thinkingBudget` for Gemini 2.5, nothing otherwise.
    static func thinkingConfig(for model: String, mode: PerformanceMode) -> JSONValue? {
        let id = stripModelsPrefix(model).lowercased()
        if id.contains("gemini-3") {
            return ["thinkingLevel": .string(mode == .accuracy ? "high" : "low")]
        }
        if id.contains("gemini-2.5") {
            let budget: Double
            switch mode {
            case .accuracy: budget = 8192
            case .balanced: budget = 2048
            case .fast: budget = 512
            }
            return ["thinkingBudget": .number(budget)]
        }
        return nil
    }

    // MARK: Parsing

    struct Parsed {
        var text: String
        var sources: [SourceReference]
        var searched: Bool
        var usage: TokenUsage
    }

    static func parse(_ value: JSONValue) throws -> Parsed {
        if let block = value["promptFeedback"]?["blockReason"]?.stringValue {
            let detail = value["promptFeedback"]?["blockReasonMessage"]?.stringValue
            throw ProviderError.refusal("The prompt was blocked (\(block))." + (detail.map { " \($0)" } ?? ""))
        }
        guard let candidate = value["candidates"]?[0] else {
            throw ProviderError.invalidResponse("The model returned no candidates.")
        }
        let finish = candidate["finishReason"]?.stringValue
        switch finish {
        case "SAFETY", "PROHIBITED_CONTENT", "BLOCKLIST", "SPII", "RECITATION":
            throw ProviderError.refusal("The response was blocked (\(finish ?? "")).")
        case "MAX_TOKENS":
            throw ProviderError.invalidResponse("The response was truncated at the output limit.")
        default:
            break
        }
        var text = ""
        for part in candidate["content"]?["parts"]?.arrayValue ?? [] {
            if part["thought"]?.boolValue == true { continue }
            if let t = part["text"]?.stringValue { text += t }
        }
        guard !text.isEmpty else {
            throw ProviderError.invalidResponse("The model returned no text.")
        }

        let grounding = candidate["groundingMetadata"]
        var sources: [SourceReference] = []
        let chunks = grounding?["groundingChunks"]?.arrayValue ?? []
        for chunk in chunks {
            if let url = chunk["web"]?["uri"]?.stringValue.flatMap(TextUtil.safeWebURL) {
                sources.append(SourceReference(kind: .web, title: chunk["web"]?["title"]?.stringValue ?? url, url: url))
            }
        }
        let queries = grounding?["webSearchQueries"]?.arrayValue ?? []
        let searched = !queries.isEmpty || !chunks.isEmpty
        let usageValue = value["usageMetadata"]
        let usage = TokenUsage(inputTokens: usageValue?["promptTokenCount"]?.intValue,
                               outputTokens: usageValue?["candidatesTokenCount"]?.intValue,
                               webSearchRequests: queries.isEmpty ? nil : queries.count)
        return Parsed(text: text, sources: dedupe(sources), searched: searched, usage: usage)
    }

    private static func dedupe(_ refs: [SourceReference]) -> [SourceReference] {
        var seen = Set<String>()
        return refs.filter { seen.insert($0.url.flatMap(TextUtil.urlKey) ?? $0.title).inserted }
    }

    // MARK: Helpers

    private func headers(key: String) -> [String: String] {
        ["x-goog-api-key": key]
    }

    private func endpoint(for model: String) throws -> URL {
        let id = Self.stripModelsPrefix(model)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._")
        // Model ids are plain tokens; anything else (slashes, "..", queries) could redirect the request path.
        guard !id.isEmpty, id.unicodeScalars.allSatisfy(allowed.contains),
              !id.hasPrefix("."), let url = URL(string: baseURL.absoluteString + "/models/\(id):generateContent") else {
            throw ProviderError.unsupportedModel("\"\(model)\" is not a valid Gemini model id.")
        }
        return url
    }

    static func stripModelsPrefix(_ name: String) -> String {
        name.hasPrefix("models/") ? String(name.dropFirst("models/".count)) : name
    }

    private static func isUsableModel(name: String, item: JSONValue) -> Bool {
        let lower = name.lowercased()
        guard lower.contains("gemini") else { return false }
        let methods = item["supportedGenerationMethods"]?.arrayValue?.compactMap(\.stringValue) ?? []
        guard methods.contains("generateContent") else { return false }
        let excluded = ["embedding", "tts", "image-generation", "-image", "live", "native-audio", "aqa",
                        "robotics", "computer-use"]
        return !excluded.contains(where: { lower.contains($0) })
    }

    private func check(_ response: HTTPURLResponse, _ data: Data) throws {
        guard !(200..<300).contains(response.statusCode) else { return }
        let (message, status, _) = ErrorBody.message(from: data)
        let lower = message.lowercased()
        if response.statusCode == 400 {
            if lower.contains("api key not valid") || lower.contains("api_key_invalid") {
                throw ProviderError.invalidCredentials(message)
            }
            if lower.contains("response mime type") || lower.contains("responsejsonschema") || lower.contains("response_json_schema")
                || lower.contains("response_schema") || lower.contains("responseschema") {
                throw ProviderError.unsupportedCapability(capability: "structured_output", message: message)
            }
            if lower.contains("google_search") || (lower.contains("search") && lower.contains("not supported")) {
                throw ProviderError.unsupportedCapability(capability: "web_search", message: message)
            }
            if (lower.contains("image") || lower.contains("inline_data")) && lower.contains("not support") {
                throw ProviderError.unsupportedCapability(capability: "vision", message: message)
            }
        }
        let retryAfter = HTTPErrorMapper.retryAfter(from: response)
        if response.statusCode == 429 || status == "RESOURCE_EXHAUSTED" {
            // "Resource has been exhausted (e.g. check quota)" is a transient rate limit;
            // only an explicit billing/plan message is a hard quota stop.
            if lower.contains("billing") || lower.contains("plan") {
                throw ProviderError.quotaExceeded(message)
            }
            throw ProviderError.rateLimited(retryAfter: retryAfter, message: message.isEmpty ? "Rate limited." : message)
        }
        if status == "UNAUTHENTICATED" {
            throw ProviderError.invalidCredentials(message.isEmpty ? "The API key was rejected." : message)
        }
        throw HTTPErrorMapper.map(status: response.statusCode, message: message, retryAfter: retryAfter)
    }
}
