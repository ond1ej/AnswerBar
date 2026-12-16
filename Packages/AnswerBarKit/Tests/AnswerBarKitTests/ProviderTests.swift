import Foundation
import Testing
@testable import AnswerBarKit

// MARK: - Shared helpers (no network, no real keys)

private let testKey = "TEST-KEY-NOT-REAL"
private let credential: CredentialProvider = { testKey }
private let png = ImagePayload(data: Data([1, 2, 3]), mimeType: "image/png", pixelWidth: 1, pixelHeight: 1)
/// JSON the model "returns", once raw and once escaped for embedding inside another JSON string.
private let answerJSON = #"{"questions":[]}"#
private let answerJSONEscaped = #"{\"questions\":[]}"#

private func makeRequest(model: String, mode: PerformanceMode = .accuracy, webSearch: Bool = false,
                         schema: Bool = false, image: ImagePayload? = png) -> CompletionRequest {
    CompletionRequest(model: model, mode: mode, systemPrompt: "SYSTEM PROMPT", userPrompt: "USER PROMPT",
                      image: image, webSearch: webSearch, useNativeSchema: schema,
                      schemaName: "test_schema", schema: ["type": "object", "properties": ["a": ["type": "string"]]],
                      maxOutputTokens: 1234)
}

private func providerError(_ operation: () async throws -> Void) async -> ProviderError? {
    do { try await operation() } catch let error as ProviderError { return error } catch { return nil }
    return nil
}

private func sse(_ events: [(String, String)]) -> String {
    events.map { "event: \($0.0)\ndata: \($0.1)\n" }.joined(separator: "\n") + "\n"
}

private func header(_ request: URLRequest, _ name: String) -> String? { request.value(forHTTPHeaderField: name) }

// MARK: - OpenAI Responses (API key)

@Suite("OpenAI Responses provider: API key")
struct OpenAIAPIKeyTests {
    private func provider(_ http: MockHTTPClient) -> OpenAIResponsesProvider {
        OpenAIResponsesProvider(authMode: .apiKey, credential: credential, http: http)
    }

    private let fullResponse = """
    {"id":"resp_1","model":"gpt-6.2-sol-2026","status":"completed","output":[
     {"type":"reasoning","id":"rs_1","summary":[]},
     {"type":"web_search_call","id":"ws_1","status":"completed","action":{"type":"search","query":"q","sources":[
        {"type":"url","url":"https://a.example/x","title":"Source A"},
        {"type":"url","url":"javascript:alert(1)","title":"bad scheme"}]}},
     {"type":"message","role":"assistant","content":[
        {"type":"output_text","text":"\(answerJSONEscaped)","annotations":[
           {"type":"url_citation","url":"https://b.example/y","title":"Source B","start_index":0,"end_index":2},
           {"type":"url_citation","url":"https://a.example/x/","title":"A again"}]}]}],
     "usage":{"input_tokens":100,"output_tokens":20}}
    """

    @Test func kindFollowsAuthMode() {
        #expect(OpenAIResponsesProvider(authMode: .apiKey, credential: credential).kind == .openAIAPI)
        #expect(OpenAIResponsesProvider(authMode: .chatGPTPlan, credential: credential).kind == .openAIChatGPT)
    }

    @Test func requestShapeWithEverythingOn() async throws {
        let http = MockHTTPClient().enqueue(body: fullResponse)
        _ = try await provider(http).complete(makeRequest(model: "gpt-6.2-sol", webSearch: true, schema: true))
        let req = http.requests[0]
        #expect(req.url?.absoluteString == "https://api.openai.com/v1/responses")
        #expect(req.httpMethod == "POST")
        #expect(header(req, "Authorization") == "Bearer \(testKey)")
        let body = try http.jsonBody()
        #expect(body["model"]?.stringValue == "gpt-6.2-sol")
        #expect(body["instructions"]?.stringValue == "SYSTEM PROMPT")
        #expect(body["store"]?.boolValue == false)
        #expect(body["stream"] == nil)
        #expect(body["max_output_tokens"]?.intValue == 1234)
        // No system role message: the system prompt travels only in `instructions`.
        let input = try #require(body["input"]?.arrayValue)
        #expect(input.count == 1)
        #expect(input[0]["role"]?.stringValue == "user")
        let content = try #require(input[0]["content"]?.arrayValue)
        #expect(content[0]["type"]?.stringValue == "input_text")
        #expect(content[0]["text"]?.stringValue == "USER PROMPT")
        #expect(content[1]["type"]?.stringValue == "input_image")
        #expect(content[1]["image_url"]?.stringValue == "data:image/png;base64,AQID")
        #expect(content[1]["detail"]?.stringValue == "high")
        // Schema
        let format = try #require(body["text"]?["format"])
        #expect(format["type"]?.stringValue == "json_schema")
        #expect(format["name"]?.stringValue == "test_schema")
        #expect(format["strict"]?.boolValue == true)
        #expect(format["schema"]?["type"]?.stringValue == "object")
        // Web search + reasoning
        #expect(body["tools"]?[0]?["type"]?.stringValue == "web_search")
        #expect(body["tools"]?[0]?["search_context_size"]?.stringValue == "high")
        #expect(body["include"]?[0]?.stringValue == "web_search_call.action.sources")
        #expect(body["reasoning"]?["effort"]?.stringValue == "high")
    }

    @Test func requestShapeWithEverythingOff() async throws {
        let http = MockHTTPClient().enqueue(body: fullResponse)
        _ = try await provider(http).complete(makeRequest(model: "gpt-4.1", mode: .fast, image: nil))
        let body = try http.jsonBody()
        #expect(body["text"] == nil)
        #expect(body["tools"] == nil)
        #expect(body["include"] == nil)
        #expect(body["reasoning"] == nil)   // gpt-4.1 is not a reasoning family
        let content = try #require(body["input"]?[0]?["content"]?.arrayValue)
        #expect(content.count == 1)
    }

    @Test func modeMapsToEffortAndSearchDepth() async throws {
        for (mode, expected) in [(PerformanceMode.accuracy, "high"), (.balanced, "medium"), (.fast, "low")] {
            let http = MockHTTPClient().enqueue(body: fullResponse)
            _ = try await provider(http).complete(makeRequest(model: "gpt-5-mini", mode: mode, webSearch: true))
            let body = try http.jsonBody()
            #expect(body["reasoning"]?["effort"]?.stringValue == expected)
            #expect(body["tools"]?[0]?["search_context_size"]?.stringValue == expected)
        }
    }

    @Test func parsesTextSourcesUsageAndSearch() async throws {
        let http = MockHTTPClient().enqueue(headers: ["x-request-id": "req_abc"], body: fullResponse)
        let response = try await provider(http).complete(makeRequest(model: "gpt-6.2-sol", webSearch: true))
        #expect(response.text == answerJSON)
        #expect(response.webSearchPerformed)
        #expect(response.sources.map(\.url) == ["https://a.example/x", "https://b.example/y"])   // deduped, unsafe dropped
        #expect(response.sources[0].title == "Source A")
        #expect(response.usage?.inputTokens == 100)
        #expect(response.usage?.outputTokens == 20)
        #expect(response.usage?.webSearchRequests == 1)
        #expect(response.modelUsed == "gpt-6.2-sol-2026")
        #expect(response.requestID == "req_abc")
    }

    @Test func noSearchClaimWithoutEvidence() async throws {
        let body = """
        {"model":"gpt-5","status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"\(answerJSONEscaped)","annotations":[]}]}],"usage":{"input_tokens":1,"output_tokens":2}}
        """
        let http = MockHTTPClient().enqueue(body: body)
        let response = try await provider(http).complete(makeRequest(model: "gpt-5", webSearch: true))
        #expect(!response.webSearchPerformed)
        #expect(response.sources.isEmpty)
    }

    @Test func refusalIsThrown() async {
        let body = #"{"status":"completed","output":[{"type":"message","content":[{"type":"refusal","refusal":"I can't help with that."}]}]}"#
        let http = MockHTTPClient().enqueue(body: body)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gpt-5")) }
        #expect(error == .refusal("I can't help with that."))
    }

    @Test func incompleteIsInvalidResponse() async {
        let body = #"{"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},"output":[]}"#
        let http = MockHTTPClient().enqueue(body: body)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gpt-5")) }
        #expect(error == .invalidResponse("incomplete: max_output_tokens"))
    }

    @Test func reasoningRejectedRetriesOnceWithoutIt() async throws {
        let http = MockHTTPClient()
            .enqueue(400, body: #"{"error":{"message":"Unsupported parameter: 'reasoning.effort' is not supported with this model.","type":"invalid_request_error"}}"#)
            .enqueue(body: fullResponse)
        let response = try await provider(http).complete(makeRequest(model: "o3-mini"))
        #expect(http.requests.count == 2)
        #expect(try http.jsonBody(0)["reasoning"] != nil)
        #expect(try http.jsonBody(1)["reasoning"] == nil)
        #expect(response.text == answerJSON)
    }

    @Test func unauthorizedMapsToInvalidCredentials() async {
        let http = MockHTTPClient().enqueue(401, body: #"{"error":{"message":"Incorrect API key provided: sk-proj-abcdefghijklmnopqrstuvwxyz123456.","type":"invalid_request_error","code":"invalid_api_key"}}"#)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gpt-5")) }
        guard case .invalidCredentials(let message)? = error else { Issue.record("got \(String(describing: error))"); return }
        #expect(!message.contains("abcdefghijklmnop"))   // secret redacted
    }

    @Test func rateLimitCarriesRetryAfter() async {
        let http = MockHTTPClient().enqueue(429, headers: ["Retry-After": "17"], body: #"{"error":{"message":"Rate limit reached for requests","type":"requests","code":"rate_limit_exceeded"}}"#)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gpt-5")) }
        guard case .rateLimited(let after, _)? = error else { Issue.record("got \(String(describing: error))"); return }
        #expect(after == 17)
        #expect(error?.isRetryable == true)
    }

    @Test func insufficientQuotaIsQuotaExceeded() async {
        let http = MockHTTPClient().enqueue(429, body: #"{"error":{"message":"You exceeded your current quota, please check your plan and billing details.","code":"insufficient_quota"}}"#)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gpt-5")) }
        guard case .quotaExceeded? = error else { Issue.record("got \(String(describing: error))"); return }
    }

    @Test func capabilityRejectionsLetCallerFallBack() async {
        let cases: [(String, String)] = [
            ("Tool 'web_search' is not supported with gpt-4.1-nano.", "web_search"),
            ("Invalid parameter: 'text.format' of type 'json_schema' is not supported with this model.", "structured_output"),
            ("This model does not support image inputs, image is not supported.", "vision")
        ]
        for (message, capability) in cases {
            let http = MockHTTPClient().enqueue(400, body: #"{"error":{"message":"\#(message)"}}"#)
            let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gpt-4.1")) }
            guard case .unsupportedCapability(let cap, _)? = error else { Issue.record("got \(String(describing: error))"); continue }
            #expect(cap == capability)
        }
    }

    @Test func modelListFiltersToChatFamilies() async throws {
        let list = #"""
        {"object":"list","data":[
         {"id":"gpt-6.2-sol"},{"id":"gpt-4o"},{"id":"o3-mini"},{"id":"chatgpt-4o-latest"},{"id":"gpt-4.1"},
         {"id":"gpt-4o-audio-preview"},{"id":"gpt-4o-realtime-preview"},{"id":"gpt-4o-mini-tts"},
         {"id":"gpt-4o-transcribe"},{"id":"text-embedding-3-large"},{"id":"gpt-image-1"},{"id":"dall-e-3"},
         {"id":"whisper-1"},{"id":"omni-moderation-latest"},{"id":"gpt-4o-search-preview"},
         {"id":"computer-use-preview"},{"id":"davinci-002"},{"id":"o1"}]}
        """#
        let http = MockHTTPClient().enqueue(body: list)
        let models = try await provider(http).listModels()
        #expect(models.map(\.id) == ["chatgpt-4o-latest", "gpt-4.1", "gpt-4o", "gpt-6.2-sol", "o1", "o3-mini"])
        #expect(http.requests[0].url?.absoluteString == "https://api.openai.com/v1/models")
        #expect(models.first { $0.id == "gpt-4o" }?.supportsVision == true)
        #expect(models.first { $0.id == "chatgpt-4o-latest" }?.supportsVision == nil)   // unknown, not guessed
        #expect(models.first { $0.id == "o1" }?.supportsVision == nil)
    }

    @Test func suggestedModelsOnlyFromTheListedIDs() {
        let ids = ["gpt-6.2-astra", "gpt-6.2-sol", "gpt-6-luna", "gpt-4o"]
        #expect(OpenAIResponsesProvider.suggestedModel(for: .accuracy, among: ids) == "gpt-6.2-astra")
        #expect(OpenAIResponsesProvider.suggestedModel(for: .balanced, among: ids) == "gpt-6.2-sol")
        #expect(OpenAIResponsesProvider.suggestedModel(for: .fast, among: ids) == "gpt-6-luna")
        #expect(OpenAIResponsesProvider.suggestedModel(for: .accuracy, among: ["gpt-4o"]) == nil)
        #expect(OpenAIResponsesProvider.suggestedModel(for: .fast, among: []) == nil)
    }

    @Test func capabilitiesAreHonest() {
        let caps = provider(MockHTTPClient()).capabilities
        #expect(!caps.streaming)
        #expect(caps.authMethod == .apiKey)
        #expect(caps.notes.contains { $0.contains("per-call fee") })
    }
}

// MARK: - OpenAI Responses (ChatGPT plan)

@Suite("OpenAI Responses provider: ChatGPT plan")
struct OpenAIChatGPTPlanTests {
    private func provider(_ http: MockHTTPClient) -> OpenAIResponsesProvider {
        OpenAIResponsesProvider(authMode: .chatGPTPlan, credential: credential, http: http)
    }

    private let completedResponse = """
    {"id":"resp_p","model":"gpt-6.2-sol","status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"\(answerJSONEscaped)","annotations":[{"type":"url_citation","url":"https://c.example/z","title":"C"}]}]}],"usage":{"input_tokens":50,"output_tokens":9}}
    """

    private func successStream() -> String {
        sse([
            ("response.created", #"{"type":"response.created","response":{"id":"resp_p"}}"#),
            ("response.output_text.delta", #"{"type":"response.output_text.delta","delta":"{\"que"}"#),
            ("response.output_text.delta", #"{"type":"response.output_text.delta","delta":"stions\":[]}"}"#),
            ("response.completed", #"{"type":"response.completed","response":\#(completedResponse)}"#)
        ])
    }

    @Test func requestIsStreamedStoreFalseAndOmitsForbiddenFields() async throws {
        let http = MockHTTPClient().enqueue(headers: ["x-request-id": "req_plan"], body: successStream())
        _ = try await provider(http).complete(makeRequest(model: "gpt-6.2-sol", webSearch: true, schema: true))
        let req = http.requests[0]
        #expect(req.url?.absoluteString == "https://api.openai.com/v1/responses")
        #expect(header(req, "Authorization") == "Bearer \(testKey)")
        let body = try http.jsonBody()
        #expect(body["stream"]?.boolValue == true)
        #expect(body["store"]?.boolValue == false)
        for forbidden in ["max_output_tokens", "temperature", "top_p", "metadata", "user", "truncation",
                          "background", "previous_response_id"] {
            #expect(body[forbidden] == nil, "\(forbidden) must not be sent on the plan route")
        }
        #expect(body["instructions"]?.stringValue == "SYSTEM PROMPT")
        #expect(body["input"]?[0]?["role"]?.stringValue == "user")
        #expect(body["text"]?["format"]?["type"]?.stringValue == "json_schema")
        #expect(body["tools"]?[0]?["type"]?.stringValue == "web_search")
        #expect(body["reasoning"]?["effort"]?.stringValue == "high")
    }

    @Test func successOnlyOnResponseCompleted() async throws {
        let http = MockHTTPClient().enqueue(headers: ["x-request-id": "req_plan"], body: successStream())
        let response = try await provider(http).complete(makeRequest(model: "gpt-6.2-sol", webSearch: true))
        #expect(response.text == answerJSON)
        #expect(response.sources.map(\.url) == ["https://c.example/z"])
        #expect(response.webSearchPerformed)   // a url_citation proves a search
        #expect(response.usage?.inputTokens == 50)
        #expect(response.modelUsed == "gpt-6.2-sol")
        #expect(response.requestID == "req_plan")
    }

    @Test func midStreamFailureIsMapped() async {
        let stream = sse([
            ("response.created", #"{"type":"response.created","response":{"id":"r"}}"#),
            ("response.output_text.delta", #"{"type":"response.output_text.delta","delta":"{"}"#),
            ("response.failed", #"{"type":"response.failed","response":{"id":"r","status":"failed","error":{"code":"server_error","message":"The model hit an internal error."}}}"#)
        ])
        let http = MockHTTPClient().enqueue(body: stream)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gpt-6.2-sol")) }
        guard case .serverError(_, let message)? = error else { Issue.record("got \(String(describing: error))"); return }
        #expect(message.contains("internal error"))
    }

    @Test func midStreamUsageLimitIsNotRateLimited() async {
        let stream = sse([
            ("response.created", #"{"type":"response.created","response":{"id":"r"}}"#),
            ("error", #"{"type":"error","error":{"code":"subscription_sharing_usage_limit_exceeded","message":"You have hit your ChatGPT usage limit."}}"#)
        ])
        let http = MockHTTPClient().enqueue(body: stream)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gpt-6.2-sol")) }
        guard case .usageLimitReached? = error else { Issue.record("got \(String(describing: error))"); return }
        #expect(error?.isRetryable == false)
    }

    @Test func streamEndingWithoutCompletedIsInvalid() async {
        let stream = sse([
            ("response.created", #"{"type":"response.created","response":{"id":"r"}}"#),
            ("response.output_text.delta", #"{"type":"response.output_text.delta","delta":"{\"questions\":[]}"}"#)
        ])
        let http = MockHTTPClient().enqueue(body: stream)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gpt-6.2-sol")) }
        guard case .invalidResponse? = error else { Issue.record("got \(String(describing: error))"); return }
    }

    @Test func incompleteEventIsInvalidResponse() async {
        let stream = sse([("response.incomplete", #"{"type":"response.incomplete","response":{"incomplete_details":{"reason":"content_filter"}}}"#)])
        let http = MockHTTPClient().enqueue(body: stream)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gpt-6.2-sol")) }
        #expect(error == .invalidResponse("incomplete: content_filter"))
    }

    @Test func completedWithEmptyOutputFallsBackToStreamedDeltas() async throws {
        let stream = sse([
            ("response.output_text.delta", #"{"type":"response.output_text.delta","delta":"{\"questions\":[]}"}"#),
            ("response.completed", #"{"type":"response.completed","response":{"model":"gpt-6.2-sol","status":"completed","output":[]}}"#)
        ])
        let http = MockHTTPClient().enqueue(body: stream)
        let response = try await provider(http).complete(makeRequest(model: "gpt-6.2-sol"))
        #expect(response.text == answerJSON)
        #expect(!response.webSearchPerformed)
    }

    @Test func planErrorCodesMapToTheirSpecifiedErrors() async {
        func check(_ status: Int, _ code: String, param: String? = nil,
                   _ expect: (ProviderError?) -> Bool, sourceLine: UInt = #line) async {
            let paramJSON = param.map { #","param":"\#($0)""# } ?? ""
            let http = MockHTTPClient().enqueue(status, body: #"{"error":{"code":"\#(code)","message":"msg"\#(paramJSON)}}"#)
            let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gpt-6.2-sol")) }
            #expect(expect(error), "\(code) -> \(String(describing: error)) (line \(sourceLine))")
        }
        await check(403, "subscription_sharing_user_not_eligible") { if case .notEligible? = $0 { true } else { false } }
        await check(429, "subscription_sharing_usage_limit_exceeded") { if case .usageLimitReached? = $0 { true } else { false } }
        await check(503, "subscription_sharing_usage_unavailable") { if case .serverError(503, _)? = $0 { true } else { false } }
        await check(403, "subscription_sharing_route_not_supported") { if case .notEligible? = $0 { true } else { false } }
        await check(401, "subscription_sharing_invalid_user") { if case .authExpired? = $0 { true } else { false } }
        await check(403, "chatpass_v2_scope_not_authorized") { if case .notEligible(let m)? = $0 { m.contains("not authorized") } else { false } }
        await check(403, "chatpass_v2_invalid_authorization_context") { if case .notEligible? = $0 { true } else { false } }
        await check(400, "subscription_sharing_unsupported_capability", param: "tools") {
            if case .unsupportedCapability("web_search", _)? = $0 { true } else { false } }
        await check(400, "subscription_sharing_unsupported_capability", param: "text.format") {
            if case .unsupportedCapability("structured_output", _)? = $0 { true } else { false } }
        await check(400, "subscription_sharing_unsupported_capability", param: "temperature") {
            if case .badRequest? = $0 { true } else { false } }
    }

    @Test func usageLimitIsNeverRetryable() async {
        let http = MockHTTPClient().enqueue(429, headers: ["Retry-After": "30"],
                                            body: #"{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"limit"}}"#)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gpt-6.2-sol")) }
        #expect(error?.isRetryable == false)
        #expect(http.requests.count == 1)
    }

    @Test func plainUnauthorizedIsAuthExpiredAndDetailBodiesAreRead() async {
        let http = MockHTTPClient().enqueue(401, body: #"{"detail":"Token expired"}"#)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gpt-6.2-sol")) }
        #expect(error == .authExpired("Token expired"))

        let http2 = MockHTTPClient().enqueue(503, body: #"{"detail":"Service temporarily unavailable"}"#)
        let error2 = await providerError { _ = try await provider(http2).complete(makeRequest(model: "gpt-6.2-sol")) }
        #expect(error2 == .serverError(status: 503, message: "Service temporarily unavailable"))

        let http3 = MockHTTPClient().enqueue(403, body: #"{"detail":"Forbidden"}"#)
        let error3 = await providerError { _ = try await provider(http3).complete(makeRequest(model: "gpt-6.2-sol")) }
        #expect(error3 == .notEligible("Forbidden"))
    }

    @Test func reasoningRejectedPreStreamRetriesOnce() async throws {
        let http = MockHTTPClient()
            .enqueue(400, body: #"{"error":{"message":"reasoning.effort is not supported"}}"#)
            .enqueue(body: successStream())
        let response = try await provider(http).complete(makeRequest(model: "gpt-6.2-sol"))
        #expect(http.requests.count == 2)
        #expect(try http.jsonBody(1)["reasoning"] == nil)
        #expect(response.text == answerJSON)
    }

    @Test func planModelListKeepsOnlyListedVisibility() async throws {
        let list = #"""
        {"models":[
         {"slug":"gpt-6.2-sol","display_name":"GPT-6.2 Sol","visibility":"list"},
         {"slug":"gpt-6.2-astra","display_name":"GPT-6.2 Astra","visibility":"list"},
         {"slug":"internal-hidden","display_name":"Hidden","visibility":"hide"},
         {"slug":"gpt-5-old","display_name":"Old","visibility":"none"}]}
        """#
        let http = MockHTTPClient().enqueue(body: list)
        let models = try await provider(http).listModels()
        #expect(models.map(\.id) == ["gpt-6.2-astra", "gpt-6.2-sol"])
        #expect(models.first?.displayName == "GPT-6.2 Astra")
        #expect(models.allSatisfy { $0.supportsVision == true })
    }

    @Test func capabilitiesStateThePlanRules() {
        let caps = provider(MockHTTPClient()).capabilities
        #expect(caps.streaming)
        #expect(caps.authMethod == .chatGPTSignIn)
        #expect(caps.notes.contains { $0.contains("never falls back to paid API billing") })
        #expect(caps.notes.contains { $0.contains("Structured output on the plan route is not documented") })
    }
}

// MARK: - Gemini

@Suite("Gemini provider")
struct GeminiTests {
    private func provider(_ http: MockHTTPClient) -> GeminiProvider { GeminiProvider(credential: credential, http: http) }

    private let fullResponse = """
    {"candidates":[{"content":{"role":"model","parts":[
       {"text":"internal reasoning summary","thought":true},
       {"text":"{\\"questions\\""},{"text":":[]}"}]},
      "finishReason":"STOP",
      "groundingMetadata":{"webSearchQueries":["capital of france"],"groundingChunks":[
        {"web":{"uri":"https://vertexaisearch.example/redirect/1","title":"Wikipedia"}},
        {"web":{"uri":"https://vertexaisearch.example/redirect/1","title":"duplicate"}},
        {"web":{"uri":"ftp://bad.example/file","title":"bad"}}]}}],
     "usageMetadata":{"promptTokenCount":321,"candidatesTokenCount":45},"modelVersion":"gemini-2.5-pro-002","responseId":"gen_1"}
    """

    @Test func requestShapeKeyInHeaderNeverInURL() async throws {
        let http = MockHTTPClient().enqueue(body: fullResponse)
        _ = try await provider(http).complete(makeRequest(model: "gemini-2.5-pro", webSearch: true, schema: true))
        let req = http.requests[0]
        #expect(req.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:generateContent")
        #expect(header(req, "x-goog-api-key") == testKey)
        #expect(!(req.url?.absoluteString.contains(testKey) ?? true))
        #expect(req.url?.query == nil)
        let body = try http.jsonBody()
        #expect(body["systemInstruction"]?["parts"]?[0]?["text"]?.stringValue == "SYSTEM PROMPT")
        let parts = try #require(body["contents"]?[0]?["parts"]?.arrayValue)
        #expect(body["contents"]?[0]?["role"]?.stringValue == "user")
        #expect(parts[0]["inline_data"]?["mime_type"]?.stringValue == "image/png")
        #expect(parts[0]["inline_data"]?["data"]?.stringValue == "AQID")
        #expect(parts[1]["text"]?.stringValue == "USER PROMPT")
        let config = try #require(body["generationConfig"])
        #expect(config["maxOutputTokens"]?.intValue == 1234)
        #expect(config["responseMimeType"]?.stringValue == "application/json")
        #expect(config["responseJsonSchema"]?["type"]?.stringValue == "object")
        #expect(config["thinkingConfig"]?["thinkingBudget"]?.intValue == 8192)
        #expect(body["tools"]?[0]?["google_search"] != nil)
    }

    @Test func promptOnlyRequestHasNoSchemaOrTools() async throws {
        let http = MockHTTPClient().enqueue(body: fullResponse)
        _ = try await provider(http).complete(makeRequest(model: "gemini-2.0-flash", image: nil))
        let body = try http.jsonBody()
        #expect(body["generationConfig"]?["responseMimeType"] == nil)
        #expect(body["generationConfig"]?["responseJsonSchema"] == nil)
        #expect(body["generationConfig"]?["thinkingConfig"] == nil)   // not a 2.5 / 3 model
        #expect(body["tools"] == nil)
        #expect(body["contents"]?[0]?["parts"]?.arrayValue?.count == 1)
    }

    @Test func thinkingMapsPerModelFamilyAndMode() {
        #expect(GeminiProvider.thinkingConfig(for: "gemini-3-pro-preview", mode: .accuracy)?["thinkingLevel"]?.stringValue == "high")
        #expect(GeminiProvider.thinkingConfig(for: "gemini-3-pro-preview", mode: .balanced)?["thinkingLevel"]?.stringValue == "low")
        #expect(GeminiProvider.thinkingConfig(for: "gemini-3-flash", mode: .fast)?["thinkingLevel"]?.stringValue == "low")
        #expect(GeminiProvider.thinkingConfig(for: "gemini-2.5-flash", mode: .accuracy)?["thinkingBudget"]?.intValue == 8192)
        #expect(GeminiProvider.thinkingConfig(for: "gemini-2.5-flash", mode: .balanced)?["thinkingBudget"]?.intValue == 2048)
        #expect(GeminiProvider.thinkingConfig(for: "gemini-2.5-flash", mode: .fast)?["thinkingBudget"]?.intValue == 512)
        #expect(GeminiProvider.thinkingConfig(for: "gemini-2.0-flash", mode: .accuracy) == nil)
    }

    @Test func parsesTextSkipsThoughtsAndReadsGrounding() async throws {
        let http = MockHTTPClient().enqueue(body: fullResponse)
        let response = try await provider(http).complete(makeRequest(model: "gemini-2.5-pro", webSearch: true))
        #expect(response.text == answerJSON)   // thought part excluded, text parts concatenated
        #expect(response.webSearchPerformed)
        #expect(response.sources.map(\.url) == ["https://vertexaisearch.example/redirect/1"])
        #expect(response.sources[0].title == "Wikipedia")
        #expect(response.usage?.inputTokens == 321)
        #expect(response.usage?.outputTokens == 45)
        #expect(response.usage?.webSearchRequests == 1)
        #expect(response.modelUsed == "gemini-2.5-pro-002")
    }

    @Test func modelUsedFallsBackToRequestModelAndNoGroundingMeansNoSearch() async throws {
        let body = #"{"candidates":[{"content":{"parts":[{"text":"hello"}]},"finishReason":"STOP"}]}"#
        let http = MockHTTPClient().enqueue(body: body)
        let response = try await provider(http).complete(makeRequest(model: "gemini-2.5-flash", webSearch: true))
        #expect(response.modelUsed == "gemini-2.5-flash")
        #expect(!response.webSearchPerformed)
        #expect(response.sources.isEmpty)
        #expect(response.usage?.inputTokens == nil)
    }

    @Test func groundingChunksAloneProveSearch() async throws {
        let body = #"{"candidates":[{"content":{"parts":[{"text":"x"}]},"groundingMetadata":{"groundingChunks":[{"web":{"uri":"https://e.example/a","title":"E"}}]}}]}"#
        let http = MockHTTPClient().enqueue(body: body)
        let response = try await provider(http).complete(makeRequest(model: "gemini-2.5-flash", webSearch: true))
        #expect(response.webSearchPerformed)
    }

    @Test func safetyFinishAndPromptBlockAreRefusals() async {
        for finish in ["SAFETY", "PROHIBITED_CONTENT", "BLOCKLIST", "SPII", "RECITATION"] {
            let http = MockHTTPClient().enqueue(body: #"{"candidates":[{"content":{"parts":[{"text":"partial"}]},"finishReason":"\#(finish)"}]}"#)
            let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gemini-2.5-pro")) }
            guard case .refusal? = error else { Issue.record("\(finish): got \(String(describing: error))"); continue }
        }
        let blocked = MockHTTPClient().enqueue(body: #"{"promptFeedback":{"blockReason":"OTHER"}}"#)
        let error = await providerError { _ = try await provider(blocked).complete(makeRequest(model: "gemini-2.5-pro")) }
        guard case .refusal? = error else { Issue.record("got \(String(describing: error))"); return }
    }

    @Test func maxTokensIsTruncation() async {
        let http = MockHTTPClient().enqueue(body: #"{"candidates":[{"content":{"parts":[{"text":"{\"q"}]},"finishReason":"MAX_TOKENS"}]}"#)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gemini-2.5-pro")) }
        guard case .invalidResponse(let message)? = error else { Issue.record("got \(String(describing: error))"); return }
        #expect(message.contains("truncated"))
    }

    @Test func thinkingRejectedRetriesOnceWithoutIt() async throws {
        let http = MockHTTPClient()
            .enqueue(400, body: #"{"error":{"code":400,"message":"Thinking budget is not supported for this model.","status":"INVALID_ARGUMENT"}}"#)
            .enqueue(body: fullResponse)
        _ = try await provider(http).complete(makeRequest(model: "gemini-2.5-flash-lite"))
        #expect(http.requests.count == 2)
        #expect(try http.jsonBody(0)["generationConfig"]?["thinkingConfig"] != nil)
        #expect(try http.jsonBody(1)["generationConfig"]?["thinkingConfig"] == nil)
    }

    @Test func invalidKeyComesAsBadRequestButMapsToInvalidCredentials() async {
        let http = MockHTTPClient().enqueue(400, body: #"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}"#)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gemini-2.5-pro")) }
        guard case .invalidCredentials? = error else { Issue.record("got \(String(describing: error))"); return }
    }

    @Test func unauthenticatedMapsToInvalidCredentials() async {
        let http = MockHTTPClient().enqueue(401, body: #"{"error":{"code":401,"message":"Request had invalid authentication credentials.","status":"UNAUTHENTICATED"}}"#)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gemini-2.5-pro")) }
        guard case .invalidCredentials? = error else { Issue.record("got \(String(describing: error))"); return }
    }

    @Test func toolsPlusJSONModeRejectionIsStructuredOutputUnsupported() async {
        for message in ["Tool use with a response mime type: 'application/json' is unsupported",
                        "Invalid JSON payload received. Unknown name \\\"responseJsonSchema\\\" at 'generation_config'",
                        "response_schema is not supported with this model"] {
            let http = MockHTTPClient().enqueue(400, body: #"{"error":{"code":400,"message":"\#(message)","status":"INVALID_ARGUMENT"}}"#)
            let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gemini-2.0-flash", webSearch: true, schema: true)) }
            guard case .unsupportedCapability("structured_output", _)? = error else { Issue.record("\(message): got \(String(describing: error))"); continue }
        }
    }

    @Test func searchRejectionIsWebSearchUnsupported() async {
        let http = MockHTTPClient().enqueue(400, body: #"{"error":{"code":400,"message":"Search as a tool is not supported for this model.","status":"INVALID_ARGUMENT"}}"#)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gemini-1.5-flash", webSearch: true)) }
        guard case .unsupportedCapability("web_search", _)? = error else { Issue.record("got \(String(describing: error))"); return }
    }

    @Test func resourceExhaustedIsRateLimitedWithRetryAfter() async {
        let http = MockHTTPClient().enqueue(429, headers: ["Retry-After": "9"], body: #"{"error":{"code":429,"message":"Resource has been exhausted (e.g. check quota).","status":"RESOURCE_EXHAUSTED"}}"#)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gemini-2.5-pro")) }
        guard case .rateLimited(let after, _)? = error else { Issue.record("got \(String(describing: error))"); return }
        #expect(after == 9)
    }

    @Test func billingMessageIsQuotaExceeded() async {
        let http = MockHTTPClient().enqueue(429, body: #"{"error":{"code":429,"message":"You exceeded your current quota, please check your plan and billing details.","status":"RESOURCE_EXHAUSTED"}}"#)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gemini-2.5-pro")) }
        guard case .quotaExceeded? = error else { Issue.record("got \(String(describing: error))"); return }
    }

    @Test func permissionDeniedIsNotEligible() async {
        let http = MockHTTPClient().enqueue(403, body: #"{"error":{"code":403,"message":"Method doesn't allow unregistered callers.","status":"PERMISSION_DENIED"}}"#)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "gemini-2.5-pro")) }
        guard case .notEligible? = error else { Issue.record("got \(String(describing: error))"); return }
    }

    @Test func unsafeModelIDIsRejectedBeforeAnyRequest() async {
        let http = MockHTTPClient()
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "../v1/other")) }
        guard case .unsupportedModel? = error else { Issue.record("got \(String(describing: error))"); return }
        #expect(http.requests.isEmpty)
    }

    @Test func modelsPrefixIsStrippedFromRequestedID() async throws {
        let http = MockHTTPClient().enqueue(body: fullResponse)
        _ = try await provider(http).complete(makeRequest(model: "models/gemini-2.5-pro"))
        #expect(http.requests[0].url?.path == "/v1beta/models/gemini-2.5-pro:generateContent")
    }

    @Test func modelListFiltersAndPaginates() async throws {
        let page1 = #"""
        {"models":[
         {"name":"models/gemini-2.5-pro","displayName":"Gemini 2.5 Pro","inputTokenLimit":1048576,"thinking":true,"supportedGenerationMethods":["generateContent","countTokens"]},
         {"name":"models/gemini-2.5-flash","displayName":"Gemini 2.5 Flash","inputTokenLimit":1048576,"thinking":true,"supportedGenerationMethods":["generateContent"]},
         {"name":"models/gemini-embedding-001","supportedGenerationMethods":["embedContent"]},
         {"name":"models/gemini-2.5-flash-preview-tts","supportedGenerationMethods":["generateContent"]},
         {"name":"models/gemini-2.5-flash-image","supportedGenerationMethods":["generateContent"]},
         {"name":"models/gemini-2.0-flash-live-001","supportedGenerationMethods":["bidiGenerateContent"]}],
         "nextPageToken":"PAGE2"}
        """#
        let page2 = #"""
        {"models":[
         {"name":"models/gemini-2.0-flash","displayName":"Gemini 2.0 Flash","inputTokenLimit":1000000,"supportedGenerationMethods":["generateContent"]},
         {"name":"models/gemini-2.5-flash-native-audio-preview","supportedGenerationMethods":["generateContent"]},
         {"name":"models/gemini-robotics-er-1.5","supportedGenerationMethods":["generateContent"]},
         {"name":"models/gemini-2.5-computer-use-preview","supportedGenerationMethods":["generateContent"]},
         {"name":"models/aqa","supportedGenerationMethods":["generateAnswer"]},
         {"name":"models/imagen-4.0-generate","supportedGenerationMethods":["predict"]},
         {"name":"models/gemma-3-27b-it","supportedGenerationMethods":["generateContent"]}]}
        """#
        let http = MockHTTPClient().enqueue(body: page1).enqueue(body: page2)
        let models = try await provider(http).listModels()
        #expect(models.map(\.id) == ["gemini-2.0-flash", "gemini-2.5-flash", "gemini-2.5-pro"])
        let pro = try #require(models.first { $0.id == "gemini-2.5-pro" })
        #expect(pro.displayName == "Gemini 2.5 Pro")
        #expect(pro.contextWindow == 1_048_576)
        #expect(pro.supportsReasoning == true)
        #expect(pro.supportsVision == true)
        #expect(models.first { $0.id == "gemini-2.0-flash" }?.supportsReasoning == nil)
        // Pagination: second request carries the token; key stays in the header.
        #expect(http.requests.count == 2)
        #expect(http.requests[0].url?.query?.contains("pageSize=1000") == true)
        #expect(http.requests[1].url?.query?.contains("pageToken=PAGE2") == true)
        #expect(http.requests.allSatisfy { header($0, "x-goog-api-key") == testKey && !($0.url?.absoluteString.contains(testKey) ?? true) })
    }

    @Test func capabilitiesAdmitUnverifiedShapes() {
        let caps = provider(MockHTTPClient()).capabilities
        #expect(caps.notes.contains { $0.contains("not verified against live docs") })
        #expect(caps.authMethod == .apiKey)
    }
}

// MARK: - OpenRouter

@Suite("OpenRouter provider")
struct OpenRouterTests {
    private func provider(_ http: MockHTTPClient) -> OpenRouterProvider { OpenRouterProvider(credential: credential, http: http) }

    private let fullResponse = """
    {"id":"gen-123","model":"anthropic/claude-sonnet-5","choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"\(answerJSONEscaped)","annotations":[
       {"type":"url_citation","url_citation":{"url":"https://a.example/1","title":"One","content":"snippet one","start_index":0,"end_index":3}},
       {"type":"url_citation","url_citation":{"url":"https://a.example/1/","title":"One again"}},
       {"type":"url_citation","url_citation":{"url":"file:///etc/passwd","title":"bad"}}]}}],
     "usage":{"prompt_tokens":210,"completion_tokens":33}}
    """

    @Test func requestShape() async throws {
        let http = MockHTTPClient().enqueue(body: fullResponse)
        _ = try await provider(http).complete(makeRequest(model: "anthropic/claude-sonnet-5", webSearch: true, schema: true))
        let req = http.requests[0]
        #expect(req.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
        #expect(header(req, "Authorization") == "Bearer \(testKey)")
        #expect(header(req, "X-Title") == "AnswerBar")
        #expect(header(req, "HTTP-Referer") == nil)
        let body = try http.jsonBody()
        #expect(body["model"]?.stringValue == "anthropic/claude-sonnet-5")
        #expect(body["max_tokens"]?.intValue == 1234)
        let messages = try #require(body["messages"]?.arrayValue)
        #expect(messages[0]["role"]?.stringValue == "system")
        #expect(messages[0]["content"]?.stringValue == "SYSTEM PROMPT")
        #expect(messages[1]["role"]?.stringValue == "user")
        let content = try #require(messages[1]["content"]?.arrayValue)
        #expect(content[0]["type"]?.stringValue == "text")
        #expect(content[0]["text"]?.stringValue == "USER PROMPT")
        #expect(content[1]["type"]?.stringValue == "image_url")
        #expect(content[1]["image_url"]?["url"]?.stringValue == "data:image/png;base64,AQID")
        #expect(body["reasoning"]?["effort"]?.stringValue == "high")
        let format = try #require(body["response_format"])
        #expect(format["type"]?.stringValue == "json_schema")
        #expect(format["json_schema"]?["name"]?.stringValue == "test_schema")
        #expect(format["json_schema"]?["strict"]?.boolValue == true)
        #expect(format["json_schema"]?["schema"]?["type"]?.stringValue == "object")
        #expect(body["provider"]?["require_parameters"]?.boolValue == true)
        #expect(body["plugins"]?[0]?["id"]?.stringValue == "web")
        #expect(body["plugins"]?[0]?["max_results"]?.intValue == 5)
    }

    @Test func promptOnlyRequestHasNoSchemaNoRoutingNoPlugin() async throws {
        let http = MockHTTPClient().enqueue(body: fullResponse)
        _ = try await provider(http).complete(makeRequest(model: "openai/gpt-5-mini", mode: .fast, image: nil))
        let body = try http.jsonBody()
        #expect(body["response_format"] == nil)
        #expect(body["provider"] == nil)
        #expect(body["plugins"] == nil)
        #expect(body["reasoning"]?["effort"]?.stringValue == "low")
        #expect(body["messages"]?[1]?["content"]?.arrayValue?.count == 1)
    }

    @Test func searchDepthByMode() async throws {
        for (mode, expected) in [(PerformanceMode.accuracy, 5), (.balanced, 3), (.fast, 2)] {
            let http = MockHTTPClient().enqueue(body: fullResponse)
            _ = try await provider(http).complete(makeRequest(model: "x/y", mode: mode, webSearch: true))
            #expect(try http.jsonBody()["plugins"]?[0]?["max_results"]?.intValue == expected)
        }
    }

    @Test func parsesTextCitationsUsageAndSearch() async throws {
        let http = MockHTTPClient().enqueue(body: fullResponse)
        let response = try await provider(http).complete(makeRequest(model: "anthropic/claude-sonnet-5", webSearch: true))
        #expect(response.text == answerJSON)
        #expect(response.webSearchPerformed)
        #expect(response.sources.map(\.url) == ["https://a.example/1"])
        #expect(response.sources[0].title == "One")
        #expect(response.sources[0].snippet == "snippet one")
        #expect(response.usage?.inputTokens == 210)
        #expect(response.usage?.outputTokens == 33)
        #expect(response.modelUsed == "anthropic/claude-sonnet-5")
        #expect(response.requestID == "gen-123")
    }

    @Test func citationsWithoutASearchRequestDoNotClaimSearch() async throws {
        let http = MockHTTPClient().enqueue(body: fullResponse)
        let response = try await provider(http).complete(makeRequest(model: "x/y", webSearch: false))
        #expect(!response.webSearchPerformed)
    }

    @Test func requestedSearchWithoutCitationsIsNotClaimed() async throws {
        let body = #"{"model":"x/y","choices":[{"finish_reason":"stop","message":{"content":"hi"}}]}"#
        let http = MockHTTPClient().enqueue(body: body)
        let response = try await provider(http).complete(makeRequest(model: "x/y", webSearch: true))
        #expect(!response.webSearchPerformed)
        #expect(response.modelUsed == "x/y")
    }

    @Test func lengthFinishIsTruncation() async {
        let http = MockHTTPClient().enqueue(body: #"{"choices":[{"finish_reason":"length","message":{"content":"{\"q"}}]}"#)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "x/y")) }
        guard case .invalidResponse(let message)? = error else { Issue.record("got \(String(describing: error))"); return }
        #expect(message.contains("truncated"))
    }

    @Test func refusalFieldAndContentFilterAreRefusals() async {
        let a = MockHTTPClient().enqueue(body: #"{"choices":[{"finish_reason":"stop","message":{"content":null,"refusal":"No."}}]}"#)
        let errA = await providerError { _ = try await provider(a).complete(makeRequest(model: "x/y")) }
        #expect(errA == .refusal("No."))
        let b = MockHTTPClient().enqueue(body: #"{"choices":[{"finish_reason":"content_filter","message":{"content":""}}]}"#)
        let errB = await providerError { _ = try await provider(b).complete(makeRequest(model: "x/y")) }
        guard case .refusal? = errB else { Issue.record("got \(String(describing: errB))"); return }
    }

    @Test func errorInsideHTTP200IsAnError() async {
        let http = MockHTTPClient().enqueue(200, body: #"{"error":{"code":429,"message":"Rate limit exceeded: upstream provider is busy"}}"#)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "x/y")) }
        guard case .rateLimited? = error else { Issue.record("got \(String(describing: error))"); return }

        let http2 = MockHTTPClient().enqueue(200, body: #"{"error":{"code":502,"message":"Provider returned error"}}"#)
        let error2 = await providerError { _ = try await provider(http2).complete(makeRequest(model: "x/y")) }
        guard case .serverError(502, _)? = error2 else { Issue.record("got \(String(describing: error2))"); return }
    }

    @Test func paymentRequiredIsQuotaExceeded() async {
        let http = MockHTTPClient().enqueue(402, body: #"{"error":{"code":402,"message":"Insufficient credits. Add more using https://openrouter.ai/credits"}}"#)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "x/y")) }
        guard case .quotaExceeded? = error else { Issue.record("got \(String(describing: error))"); return }
    }

    @Test func unauthorizedAndRateLimit() async {
        let a = MockHTTPClient().enqueue(401, body: #"{"error":{"code":401,"message":"No auth credentials found"}}"#)
        let errA = await providerError { _ = try await provider(a).complete(makeRequest(model: "x/y")) }
        guard case .invalidCredentials? = errA else { Issue.record("got \(String(describing: errA))"); return }

        let b = MockHTTPClient().enqueue(429, headers: ["Retry-After": "4"], body: #"{"error":{"code":429,"message":"Too many requests, slow down"}}"#)
        let errB = await providerError { _ = try await provider(b).complete(makeRequest(model: "x/y")) }
        guard case .rateLimited(let after, _)? = errB else { Issue.record("got \(String(describing: errB))"); return }
        #expect(after == 4)
    }

    @Test func noEndpointsErrorsMapToTheMissingCapability() async {
        let cases: [(Int, String, String)] = [
            (404, "No endpoints found that support the requested response_format", "structured_output"),
            (400, "No endpoints found that support structured outputs for this model", "structured_output"),
            (404, "No endpoints found that support image input", "vision"),
            (400, "Plugin 'web' is not available for this model", "web_search")
        ]
        for (status, message, capability) in cases {
            let http = MockHTTPClient().enqueue(status, body: #"{"error":{"code":\#(status),"message":"\#(message)"}}"#)
            let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "x/y", webSearch: true, schema: true)) }
            guard case .unsupportedCapability(let cap, _)? = error else { Issue.record("\(message): got \(String(describing: error))"); continue }
            #expect(cap == capability, "\(message)")
        }
    }

    @Test func unspecifiedNoEndpointsRetriesWithoutReasoningThenReportsSchemaUnsupported() async throws {
        let message = "No endpoints found that can handle the requested parameters."
        let body = #"{"error":{"code":404,"message":"\#(message)"}}"#
        // 1st: drop reasoning and succeed.
        let ok = MockHTTPClient().enqueue(404, body: body).enqueue(body: fullResponse)
        _ = try await provider(ok).complete(makeRequest(model: "x/y", schema: true))
        #expect(ok.requests.count == 2)
        #expect(try ok.jsonBody(1)["reasoning"] == nil)
        #expect(try ok.jsonBody(1)["provider"]?["require_parameters"]?.boolValue == true)
        // 2nd: still no endpoint -> the schema is the remaining suspect.
        let fail = MockHTTPClient().enqueue(404, body: body).enqueue(404, body: body)
        let error = await providerError { _ = try await provider(fail).complete(makeRequest(model: "x/y", schema: true)) }
        guard case .unsupportedCapability("structured_output", _)? = error else { Issue.record("got \(String(describing: error))"); return }
    }

    @Test func modelListKeepsImageModelsAndReadsCapabilities() async throws {
        let list = #"""
        {"data":[
         {"id":"anthropic/claude-sonnet-5","name":"Claude Sonnet 5","context_length":1000000,
          "architecture":{"input_modalities":["text","image"]},
          "supported_parameters":["max_tokens","structured_outputs","reasoning","tools"],
          "pricing":{"prompt":"0.000003","completion":"0.000015"}},
         {"id":"meta/text-only","name":"Text Only","context_length":8000,
          "architecture":{"input_modalities":["text"]},"supported_parameters":["max_tokens"],
          "pricing":{"prompt":"0.000001","completion":"0.000002"}},
         {"id":"openrouter/auto","name":"Auto Router","context_length":2000000,
          "architecture":{"input_modalities":["text","image"]},"supported_parameters":["response_format"],
          "pricing":{"prompt":"-1","completion":"-1"}},
         {"id":"x/free","name":"Free Vision","architecture":{"input_modalities":["image","text"]},
          "supported_parameters":[],"pricing":{"prompt":"0","completion":"0"}}]}
        """#
        let http = MockHTTPClient().enqueue(body: list)
        let models = try await provider(http).listModels()
        #expect(models.map(\.id) == ["anthropic/claude-sonnet-5", "openrouter/auto", "x/free"])
        #expect(http.requests[0].url?.absoluteString == "https://openrouter.ai/api/v1/models")
        let sonnet = models[0]
        #expect(sonnet.displayName == "Claude Sonnet 5")
        #expect(sonnet.contextWindow == 1_000_000)
        #expect(sonnet.supportsStructuredOutput == true)
        #expect(sonnet.supportsReasoning == true)
        #expect(sonnet.supportsVision == true)
        #expect(sonnet.pricingNote == "$3.00 / $15.00 per 1M tokens")
        #expect(models[1].supportsStructuredOutput == true)   // response_format counts
        #expect(models[1].supportsReasoning == false)
        #expect(models[1].pricingNote == nil)                 // negative price = dynamic, not shown
        #expect(models[2].pricingNote == "$0.00 / $0.00 per 1M tokens")
    }

    @Test func capabilitiesMentionSearchCost() {
        let caps = provider(MockHTTPClient()).capabilities
        #expect(caps.notes.contains { $0.contains("$0.007") })
        #expect(caps.notes.contains { $0.contains("require_parameters") })
    }
}

// MARK: - Anthropic (reference implementation)

@Suite("Anthropic provider")
struct AnthropicTests {
    private func provider(_ http: MockHTTPClient) -> AnthropicProvider { AnthropicProvider(credential: credential, http: http) }

    private let searchResponse = """
    {"id":"msg_1","model":"claude-opus-4-6","stop_reason":"end_turn","content":[
      {"type":"text","text":"Let me check."},
      {"type":"server_tool_use","id":"srv_1","name":"web_search","input":{"query":"q"}},
      {"type":"web_search_tool_result","tool_use_id":"srv_1","content":[
         {"type":"web_search_result","url":"https://r.example/1","title":"R1"},
         {"type":"web_search_result","url":"javascript:alert(1)","title":"bad"}]},
      {"type":"text","text":"\(answerJSONEscaped)","citations":[
         {"type":"web_search_result_location","url":"https://r.example/2","title":"R2","cited_text":"quoted"},
         {"type":"web_search_result_location","url":"https://r.example/1/","title":"R1 dup"}]}],
     "usage":{"input_tokens":400,"output_tokens":60,"server_tool_use":{"web_search_requests":1}}}
    """

    @Test func requestShape() async throws {
        let http = MockHTTPClient().enqueue(headers: ["request-id": "req_ant"], body: searchResponse)
        _ = try await provider(http).complete(makeRequest(model: "claude-opus-4-6", webSearch: true, schema: true))
        let req = http.requests[0]
        #expect(req.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(header(req, "x-api-key") == testKey)
        #expect(header(req, "anthropic-version") == AnthropicProvider.apiVersion)
        let body = try http.jsonBody()
        #expect(body["model"]?.stringValue == "claude-opus-4-6")
        #expect(body["max_tokens"]?.intValue == 1234)
        #expect(body["system"]?.stringValue == "SYSTEM PROMPT")
        let content = try #require(body["messages"]?[0]?["content"]?.arrayValue)
        #expect(content[0]["type"]?.stringValue == "image")
        #expect(content[0]["source"]?["type"]?.stringValue == "base64")
        #expect(content[0]["source"]?["media_type"]?.stringValue == "image/png")
        #expect(content[0]["source"]?["data"]?.stringValue == "AQID")
        #expect(content[1]["text"]?.stringValue == "USER PROMPT")
        #expect(body["output_config"]?["format"]?["type"]?.stringValue == "json_schema")
        #expect(body["output_config"]?["format"]?["schema"]?["type"]?.stringValue == "object")
        #expect(body["output_config"]?["effort"]?.stringValue == "high")
        #expect(body["tools"]?[0]?["type"]?.stringValue == "web_search_20260209")
        #expect(body["tools"]?[0]?["name"]?.stringValue == "web_search")
        #expect(body["tools"]?[0]?["max_uses"]?.intValue == 5)
        #expect(body["fallbacks"] == nil)   // claude-opus-4-6 is not in the fallback list
    }

    @Test func promptOnlyAndFastRequest() async throws {
        let http = MockHTTPClient().enqueue(body: searchResponse)
        _ = try await provider(http).complete(makeRequest(model: "claude-haiku-4-5", mode: .fast, image: nil))
        let body = try http.jsonBody()
        #expect(body["output_config"] == nil)   // no schema, and Haiku 4.x gets no effort
        #expect(body["tools"] == nil)
        #expect(body["messages"]?[0]?["content"]?.arrayValue?.count == 1)
    }

    @Test func effortMapsFromMode() async throws {
        for (mode, expected) in [(PerformanceMode.accuracy, "high"), (.balanced, "medium"), (.fast, "low")] {
            let http = MockHTTPClient().enqueue(body: searchResponse)
            _ = try await provider(http).complete(makeRequest(model: "claude-opus-4-6", mode: mode))
            #expect(try http.jsonBody()["output_config"]?["effort"]?.stringValue == expected)
        }
    }

    @Test func parsesTextCitationsUsageAndSearch() async throws {
        let http = MockHTTPClient().enqueue(headers: ["request-id": "req_ant"], body: searchResponse)
        let response = try await provider(http).complete(makeRequest(model: "claude-opus-4-6", webSearch: true))
        #expect(response.text == answerJSON)   // the JSON block, not the narration
        #expect(response.webSearchPerformed)
        #expect(response.sources.map(\.url) == ["https://r.example/1", "https://r.example/2"])   // result order, deduped
        #expect(response.sources[1].snippet == "quoted")
        #expect(response.usage?.inputTokens == 400)
        #expect(response.usage?.outputTokens == 60)
        #expect(response.usage?.webSearchRequests == 1)
        #expect(response.modelUsed == "claude-opus-4-6")
        #expect(response.requestID == "req_ant")
    }

    @Test func plainAnswerClaimsNoSearch() async throws {
        let body = #"{"model":"claude-opus-4-6","stop_reason":"end_turn","content":[{"type":"text","text":"{\"questions\":[]}"}],"usage":{"input_tokens":1,"output_tokens":1}}"#
        let http = MockHTTPClient().enqueue(body: body)
        let response = try await provider(http).complete(makeRequest(model: "claude-opus-4-6", webSearch: true))
        #expect(!response.webSearchPerformed)
        #expect(response.sources.isEmpty)
    }

    @Test func refusalStopReasonIsThrown() async {
        let body = #"{"stop_reason":"refusal","stop_details":{"explanation":"Declined for safety."},"content":[]}"#
        let http = MockHTTPClient().enqueue(body: body)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "claude-opus-4-6")) }
        #expect(error == .refusal("Declined for safety."))
    }

    @Test func maxTokensIsTruncation() async {
        let body = #"{"stop_reason":"max_tokens","content":[{"type":"text","text":"{\"q"}]}"#
        let http = MockHTTPClient().enqueue(body: body)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "claude-opus-4-6")) }
        guard case .invalidResponse(let message)? = error else { Issue.record("got \(String(describing: error))"); return }
        #expect(message.contains("cut off"))
    }

    @Test func effortRejectedRetriesOnceWithoutIt() async throws {
        let http = MockHTTPClient()
            .enqueue(400, body: #"{"type":"error","error":{"type":"invalid_request_error","message":"This model does not support output_config.effort."}}"#)
            .enqueue(body: searchResponse)
        _ = try await provider(http).complete(makeRequest(model: "claude-opus-4-6"))
        #expect(http.requests.count == 2)
        #expect(try http.jsonBody(0)["output_config"]?["effort"] != nil)
        #expect(try http.jsonBody(1)["output_config"]?["effort"] == nil)
    }

    @Test func unauthorizedAndRateLimit() async {
        let a = MockHTTPClient().enqueue(401, body: #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#)
        let errA = await providerError { _ = try await provider(a).complete(makeRequest(model: "claude-opus-4-6")) }
        guard case .invalidCredentials? = errA else { Issue.record("got \(String(describing: errA))"); return }

        let b = MockHTTPClient().enqueue(429, headers: ["Retry-After": "21"], body: #"{"type":"error","error":{"type":"rate_limit_error","message":"Number of request tokens has exceeded your per-minute rate limit"}}"#)
        let errB = await providerError { _ = try await provider(b).complete(makeRequest(model: "claude-opus-4-6")) }
        guard case .rateLimited(let after, _)? = errB else { Issue.record("got \(String(describing: errB))"); return }
        #expect(after == 21)
    }

    @Test func overloadedIs529ServerError() async {
        let http = MockHTTPClient().enqueue(529, body: #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#)
        let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "claude-opus-4-6")) }
        guard case .serverError(529, _)? = error else { Issue.record("got \(String(describing: error))"); return }
        #expect(error?.isRetryable == true)
    }

    @Test func capabilityRejectionsLetCallerFallBack() async {
        let cases: [(String, String)] = [
            ("The web_search tool is not available for this model.", "web_search"),
            ("output_config.format: json_schema is not supported by this model", "structured_output"),
            ("This model does not support image input; image is not supported.", "vision")
        ]
        for (message, capability) in cases {
            let http = MockHTTPClient().enqueue(400, body: #"{"type":"error","error":{"type":"invalid_request_error","message":"\#(message)"}}"#)
            let error = await providerError { _ = try await provider(http).complete(makeRequest(model: "claude-opus-4-6")) }
            guard case .unsupportedCapability(let cap, _)? = error else { Issue.record("\(message): got \(String(describing: error))"); continue }
            #expect(cap == capability)
        }
    }

    @Test func modelListDropsModelsWithoutImageInput() async throws {
        let list = #"""
        {"data":[
         {"id":"claude-opus-4-6","display_name":"Opus 4.6","max_input_tokens":1000000,
          "capabilities":{"image_input":{"supported":true},"structured_outputs":{"supported":true},"effort":{"supported":true}}},
         {"id":"claude-text-only","display_name":"Text only","capabilities":{"image_input":{"supported":false}}},
         {"id":"claude-unknown","display_name":"Unknown caps"}],
         "has_more":false}
        """#
        let http = MockHTTPClient().enqueue(body: list)
        let models = try await provider(http).listModels()
        #expect(models.map(\.id) == ["claude-opus-4-6", "claude-unknown"])
        #expect(models[0].supportsStructuredOutput == true)
        #expect(models[0].supportsReasoning == true)
        #expect(models[0].contextWindow == 1_000_000)
        #expect(models[1].supportsVision == nil)
        #expect(header(http.requests[0], "x-api-key") == testKey)
    }
}
