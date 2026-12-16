import Foundation

/// Anthropic Messages API (`POST /v1/messages`) over raw HTTPS — there is no official Swift SDK.
///
/// * Vision: base64 `image` content block.
/// * Structured output: `output_config.format` with `type: json_schema`.
/// * Reasoning: `output_config.effort` (current models think adaptively by default).
/// * Web search: server tool `web_search_20260209` (`web_search_20250305` on older models).
/// * Refusal fallback: `fallbacks: "default"` with beta `server-side-fallback-2026-07-01`
///   on models that support it, so a policy decline is retried server-side.
public struct AnthropicProvider: AIProvider {
    public let kind: ProviderKind = .anthropic
    public static let apiVersion = "2026-10-21"
    public static let fallbackBeta = "server-side-fallback-2026-07-01"

    private let baseURL: URL
    private let http: any HTTPClient
    private let credential: CredentialProvider

    public init(credential: @escaping CredentialProvider, http: any HTTPClient = URLSessionHTTPClient(),
                baseURL: URL = URL(string: "https://api.anthropic.com")!) {
        self.credential = credential
        self.http = http
        self.baseURL = baseURL
    }

    public var capabilities: ProviderCapabilities {
        ProviderCapabilities(
            visionInput: true, nativeStructuredOutput: true, nativeWebSearch: true, streaming: true,
            reasoningConfiguration: true, usageReporting: true, modelListing: true, authMethod: .apiKey,
            notes: [
                "Web search is billed per search by Anthropic in addition to tokens.",
                "Server-side refusal fallback is enabled on models that support it."
            ])
    }

    // MARK: Models

    public func listModels() async throws -> [ModelInfo] {
        let key = try await credential()
        var models: [ModelInfo] = []
        var afterID: String?
        repeat {
            var comps = URLComponents(url: baseURL.appendingPathComponent("v1/models"), resolvingAgainstBaseURL: false)!
            var items = [URLQueryItem(name: "limit", value: "1000")]
            if let afterID { items.append(URLQueryItem(name: "after_id", value: afterID)) }
            comps.queryItems = items
            let request = URLRequest.get(comps.url!, headers: headers(key: key, beta: nil))
            let (data, response) = try await http.data(for: request)
            try check(response, data)
            let value = try JSONValue.decode(data)
            for item in value["data"]?.arrayValue ?? [] {
                guard let id = item["id"]?.stringValue else { continue }
                let caps = item["capabilities"]
                models.append(ModelInfo(
                    id: id,
                    displayName: item["display_name"]?.stringValue ?? id,
                    supportsVision: caps?["image_input"]?["supported"]?.boolValue,
                    supportsStructuredOutput: caps?["structured_outputs"]?["supported"]?.boolValue,
                    supportsWebSearch: nil,
                    supportsReasoning: caps?["effort"]?["supported"]?.boolValue,
                    contextWindow: item["max_input_tokens"]?.intValue))
            }
            afterID = value["has_more"]?.boolValue == true ? value["last_id"]?.stringValue : nil
        } while afterID != nil
        return models.filter { $0.supportsVision != false }
    }

    // MARK: Completion

    public func complete(_ request: CompletionRequest) async throws -> ProviderResponse {
        let key = try await credential()
        var useFallback = Self.supportsServerFallback(request.model)
        var useEffort = Self.supportsEffort(request.model)

        var userContent: [JSONValue] = []
        if let image = request.image {
            userContent.append([
                "type": "image",
                "source": ["type": "base64", "media_type": .string(image.mimeType), "data": .string(image.base64)]
            ])
        }
        userContent.append(["type": "text", "text": .string(request.userPrompt)])
        var messages: [JSONValue] = [["role": "user", "content": .array(userContent)]]

        var allSources: [SourceReference] = []
        var searched = false
        var usage = TokenUsage()
        var continuations = 0

        while true {
            try Task.checkCancellation()
            let body = makeBody(request, messages: messages, fallback: useFallback, effort: useEffort)
            let urlRequest = try URLRequest.jsonPOST(baseURL.appendingPathComponent("v1/messages"), body: body,
                                                     headers: headers(key: key, beta: useFallback ? Self.fallbackBeta : nil))
            let (data, response) = try await http.data(for: urlRequest)
            if response.statusCode == 400 {
                let (message, _, _) = ErrorBody.message(from: data)
                let lower = message.lowercased()
                if useFallback && lower.contains("fallback") { useFallback = false; continue }
                if useEffort && lower.contains("effort") { useEffort = false; continue }
            }
            try check(response, data)
            let value = try JSONValue.decode(data)
            let parsed = Self.parse(value)
            allSources += parsed.sources
            searched = searched || parsed.searched
            usage = usage + parsed.usage

            switch value["stop_reason"]?.stringValue {
            case "refusal":
                let explanation = value["stop_details"]?["explanation"]?.stringValue ?? "The model declined to answer."
                throw ProviderError.refusal(explanation)
            case "pause_turn" where continuations < 3:
                // A long server-tool turn was paused: send the content back unchanged to continue.
                continuations += 1
                messages.append(["role": "assistant", "content": value["content"] ?? .array([])])
                continue
            case "max_tokens":
                throw ProviderError.invalidResponse("The response was cut off at the output limit.")
            default:
                break
            }
            guard !parsed.text.isEmpty else {
                throw ProviderError.invalidResponse("The model returned no text.")
            }
            return ProviderResponse(text: parsed.text, sources: dedupe(allSources), webSearchPerformed: searched,
                                    usage: usage, modelUsed: value["model"]?.stringValue ?? request.model,
                                    requestID: response.value(forHTTPHeaderField: "request-id"))
        }
    }

    func makeBody(_ request: CompletionRequest, messages: [JSONValue], fallback: Bool, effort: Bool) -> JSONValue {
        var body: [String: JSONValue] = [
            "model": .string(request.model),
            "max_tokens": .number(Double(request.maxOutputTokens)),
            "system": .string(request.systemPrompt),
            "messages": .array(messages)
        ]
        var outputConfig: [String: JSONValue] = [:]
        if request.useNativeSchema {
            outputConfig["format"] = ["type": "json_schema", "schema": request.schema]
        }
        if effort {
            outputConfig["effort"] = .string(Self.effort(for: request.mode))
        }
        if !outputConfig.isEmpty { body["output_config"] = .object(outputConfig) }
        if request.webSearch {
            body["tools"] = [[
                "type": .string(Self.webSearchToolType(for: request.model)),
                "name": "web_search",
                "max_uses": .number(Double(Self.maxSearches(for: request.mode)))
            ]]
        }
        if fallback { body["fallbacks"] = "default" }
        return .object(body)
    }

    struct Parsed {
        var text: String
        var sources: [SourceReference]
        var searched: Bool
        var usage: TokenUsage
    }

    static func parse(_ value: JSONValue) -> Parsed {
        var texts: [String] = []
        var sources: [SourceReference] = []
        var searched = false
        for block in value["content"]?.arrayValue ?? [] {
            switch block["type"]?.stringValue {
            case "text":
                if let t = block["text"]?.stringValue { texts.append(t) }
                for citation in block["citations"]?.arrayValue ?? [] {
                    if let url = citation["url"]?.stringValue.flatMap(TextUtil.safeWebURL) {
                        sources.append(SourceReference(kind: .web, title: citation["title"]?.stringValue ?? url, url: url,
                                                       snippet: citation["cited_text"]?.stringValue.map { String($0.prefix(300)) }))
                    }
                }
            case "server_tool_use":
                if block["name"]?.stringValue == "web_search" { searched = true }
            case "web_search_tool_result":
                // Success: content is a list of results. Error: content is a single object.
                if let results = block["content"]?.arrayValue {
                    for result in results where result["type"]?.stringValue == "web_search_result" {
                        if let url = result["url"]?.stringValue.flatMap(TextUtil.safeWebURL) {
                            sources.append(SourceReference(kind: .web, title: result["title"]?.stringValue ?? url, url: url))
                        }
                    }
                }
            default:
                break
            }
        }
        let usageValue = value["usage"]
        let usage = TokenUsage(inputTokens: usageValue?["input_tokens"]?.intValue,
                               outputTokens: usageValue?["output_tokens"]?.intValue,
                               webSearchRequests: usageValue?["server_tool_use"]?["web_search_requests"]?.intValue)
        if (usage.webSearchRequests ?? 0) > 0 { searched = true }
        // With structured output the JSON is the last text block; earlier blocks may be narration.
        let text = texts.last(where: { JSONExtraction.firstJSONObject(in: $0) != nil }) ?? texts.joined(separator: "\n")
        return Parsed(text: text, sources: sources, searched: searched && !sources.isEmpty, usage: usage)
    }

    // MARK: Helpers

    private func headers(key: String, beta: String?) -> [String: String] {
        var h = ["x-api-key": key, "anthropic-version": Self.apiVersion]
        if let beta { h["anthropic-beta"] = beta }
        return h
    }

    private func check(_ response: HTTPURLResponse, _ data: Data) throws {
        guard !(200..<300).contains(response.statusCode) else { return }
        let (message, type, _) = ErrorBody.message(from: data)
        let lower = message.lowercased()
        if response.statusCode == 400 {
            if lower.contains("web_search") || lower.contains("web search") {
                throw ProviderError.unsupportedCapability(capability: "web_search", message: message)
            }
            if lower.contains("output_config") || lower.contains("json_schema") || lower.contains("structured output") {
                throw ProviderError.unsupportedCapability(capability: "structured_output", message: message)
            }
            if lower.contains("image") && lower.contains("not support") {
                throw ProviderError.unsupportedCapability(capability: "vision", message: message)
            }
        }
        if response.statusCode == 529 || type == "overloaded_error" {
            throw ProviderError.serverError(status: 529, message: message.isEmpty ? "Overloaded." : message)
        }
        throw HTTPErrorMapper.map(status: response.statusCode, message: message,
                                  retryAfter: HTTPErrorMapper.retryAfter(from: response))
    }

    private func dedupe(_ refs: [SourceReference]) -> [SourceReference] {
        var seen = Set<String>()
        return refs.filter { seen.insert($0.url.flatMap(TextUtil.urlKey) ?? $0.title).inserted }
    }

    static func effort(for mode: PerformanceMode) -> String {
        switch mode {
        case .accuracy: "high"
        case .balanced: "medium"
        case .fast: "low"
        }
    }

    static func maxSearches(for mode: PerformanceMode) -> Int {
        switch mode {
        case .accuracy: 5
        case .balanced: 3
        case .fast: 2
        }
    }

    /// Models documented to take the dynamic-filtering web search tool.
    static func webSearchToolType(for model: String) -> String {
        let newer = ["claude-fable", "claude-mythos", "claude-opus-5", "claude-opus-4-8", "claude-opus-4-7",
                     "claude-opus-4-6", "claude-sonnet-5", "claude-sonnet-4-6"]
        return newer.contains(where: { model.hasPrefix($0) }) ? "web_search_20260209" : "web_search_20250305"
    }

    /// Models documented to accept `fallbacks: "default"`.
    static func supportsServerFallback(_ model: String) -> Bool {
        ["claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5", "claude-fable-5-2", "claude-fable-5-1"].contains(model)
    }

    /// `output_config.effort` errors on Sonnet 4.5 / Haiku 4.5 and older models.
    static func supportsEffort(_ model: String) -> Bool {
        let unsupported = ["claude-haiku-4", "claude-sonnet-4-5", "claude-sonnet-4-2", "claude-sonnet-4-0",
                           "claude-opus-4-1", "claude-opus-4-0", "claude-3"]
        return !unsupported.contains(where: { model.hasPrefix($0) })
    }
}
