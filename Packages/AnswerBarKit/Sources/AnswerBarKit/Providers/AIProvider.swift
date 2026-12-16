import Foundation

/// Every provider AnswerBar can talk to. Raw values are persisted in settings.
public enum ProviderKind: String, Codable, Sendable, CaseIterable, Identifiable {
    /// OpenAI via "Sign in with ChatGPT" (uses the user's ChatGPT plan allowance).
    case openAIChatGPT = "openai_chatgpt"
    /// OpenAI via an API key (pay-as-you-go API billing).
    case openAIAPI = "openai_api"
    case anthropic
    case gemini
    case openRouter = "openrouter"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openAIChatGPT: "ChatGPT (Sign in with ChatGPT)"
        case .openAIAPI: "OpenAI API"
        case .anthropic: "Anthropic"
        case .gemini: "Google Gemini"
        case .openRouter: "OpenRouter"
        }
    }

    public var authMethod: AuthMethod {
        self == .openAIChatGPT ? .chatGPTSignIn : .apiKey
    }

    /// Requests are billed per use (API key). The ChatGPT plan is a flat subscription allowance.
    public var isPayPerUse: Bool { authMethod == .apiKey }
}

public enum AuthMethod: String, Codable, Sendable {
    case apiKey = "api_key"
    case chatGPTSignIn = "chatgpt_sign_in"

    public var displayName: String {
        switch self {
        case .apiKey: "API key"
        case .chatGPTSignIn: "Sign in with ChatGPT (OAuth + PKCE)"
        }
    }
}

public enum PerformanceMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case accuracy
    case balanced
    case fast

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .accuracy: "Accuracy"
        case .balanced: "Balanced"
        case .fast: "Fast"
        }
    }

    public var summary: String {
        switch self {
        case .accuracy: "Most capable models, highest reasoning effort, deeper web verification and strict validation with up to two corrective retries. Slowest and most expensive."
        case .balanced: "Mid-tier models, medium reasoning effort, a light web check and one corrective retry."
        case .fast: "Small fast models, low reasoning effort, at most a quick web check and one corrective retry. Cheapest, least thorough."
        }
    }

    /// Longest edge of the image sent to the provider, in pixels.
    public var maxImageEdge: Int {
        switch self {
        case .accuracy: 2560
        case .balanced: 2048
        case .fast: 1600
        }
    }

    /// Corrective retries after malformed or inconsistent output.
    public var correctiveRetries: Int {
        switch self {
        case .accuracy: 2
        case .balanced: 1
        case .fast: 1
        }
    }
}

/// What a provider integration supports. "Native" means enforced or performed by the vendor.
public struct ProviderCapabilities: Codable, Sendable, Hashable {
    public var visionInput: Bool
    public var nativeStructuredOutput: Bool
    public var nativeWebSearch: Bool
    public var streaming: Bool
    public var reasoningConfiguration: Bool
    public var usageReporting: Bool
    public var modelListing: Bool
    public var authMethod: AuthMethod
    public var notes: [String]

    public init(visionInput: Bool, nativeStructuredOutput: Bool, nativeWebSearch: Bool, streaming: Bool,
                reasoningConfiguration: Bool, usageReporting: Bool, modelListing: Bool,
                authMethod: AuthMethod, notes: [String] = []) {
        self.visionInput = visionInput
        self.nativeStructuredOutput = nativeStructuredOutput
        self.nativeWebSearch = nativeWebSearch
        self.streaming = streaming
        self.reasoningConfiguration = reasoningConfiguration
        self.usageReporting = usageReporting
        self.modelListing = modelListing
        self.authMethod = authMethod
        self.notes = notes
    }
}

/// A model offered by a provider, with what is known about it.
/// `nil` capability flags mean "not reported by the provider".
public struct ModelInfo: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var displayName: String
    public var supportsVision: Bool?
    public var supportsStructuredOutput: Bool?
    public var supportsWebSearch: Bool?
    public var supportsReasoning: Bool?
    public var contextWindow: Int?
    /// e.g. "$2.00 / $10.00 per 1M tokens" when the provider publishes pricing.
    public var pricingNote: String?

    public init(id: String, displayName: String, supportsVision: Bool? = nil, supportsStructuredOutput: Bool? = nil,
                supportsWebSearch: Bool? = nil, supportsReasoning: Bool? = nil, contextWindow: Int? = nil,
                pricingNote: String? = nil) {
        self.id = id
        self.displayName = displayName
        self.supportsVision = supportsVision
        self.supportsStructuredOutput = supportsStructuredOutput
        self.supportsWebSearch = supportsWebSearch
        self.supportsReasoning = supportsReasoning
        self.contextWindow = contextWindow
        self.pricingNote = pricingNote
    }
}

/// An image ready to send: already downscaled, metadata-free, encoded.
public struct ImagePayload: Sendable, Hashable {
    public var data: Data
    public var mimeType: String
    public var pixelWidth: Int
    public var pixelHeight: Int

    public init(data: Data, mimeType: String, pixelWidth: Int, pixelHeight: Int) {
        self.data = data
        self.mimeType = mimeType
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    public var base64: String { data.base64EncodedString() }
    public var dataURL: String { "data:\(mimeType);base64,\(base64)" }
}

/// One provider call.
public struct CompletionRequest: Sendable {
    public var model: String
    public var mode: PerformanceMode
    public var systemPrompt: String
    public var userPrompt: String
    public var image: ImagePayload?
    /// Ask the provider to use its native web search tool.
    public var webSearch: Bool
    /// When true the provider must use vendor-enforced JSON-schema output.
    public var useNativeSchema: Bool
    public var schemaName: String
    public var schema: JSONValue
    /// Upper bound for the response length.
    public var maxOutputTokens: Int

    public init(model: String, mode: PerformanceMode, systemPrompt: String, userPrompt: String,
                image: ImagePayload?, webSearch: Bool, useNativeSchema: Bool,
                schemaName: String = AnalysisSchema.name, schema: JSONValue = AnalysisSchema.schema,
                maxOutputTokens: Int = 16000) {
        self.model = model
        self.mode = mode
        self.systemPrompt = systemPrompt
        self.userPrompt = userPrompt
        self.image = image
        self.webSearch = webSearch
        self.useNativeSchema = useNativeSchema
        self.schemaName = schemaName
        self.schema = schema
        self.maxOutputTokens = maxOutputTokens
    }
}

public struct TokenUsage: Codable, Sendable, Hashable {
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var webSearchRequests: Int?

    public init(inputTokens: Int? = nil, outputTokens: Int? = nil, webSearchRequests: Int? = nil) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.webSearchRequests = webSearchRequests
    }

    public static func + (lhs: TokenUsage, rhs: TokenUsage) -> TokenUsage {
        func add(_ a: Int?, _ b: Int?) -> Int? { (a == nil && b == nil) ? nil : (a ?? 0) + (b ?? 0) }
        return TokenUsage(inputTokens: add(lhs.inputTokens, rhs.inputTokens),
                          outputTokens: add(lhs.outputTokens, rhs.outputTokens),
                          webSearchRequests: add(lhs.webSearchRequests, rhs.webSearchRequests))
    }
}

/// What a provider returned.
public struct ProviderResponse: Sendable {
    /// The model's final text (expected to contain the JSON object).
    public var text: String
    /// Sources the provider itself returned (search results, citations, grounding chunks).
    public var sources: [SourceReference]
    /// True only if the provider's response shows a search actually ran.
    public var webSearchPerformed: Bool
    public var usage: TokenUsage?
    public var modelUsed: String
    public var requestID: String?

    public init(text: String, sources: [SourceReference] = [], webSearchPerformed: Bool = false,
                usage: TokenUsage? = nil, modelUsed: String, requestID: String? = nil) {
        self.text = text
        self.sources = sources
        self.webSearchPerformed = webSearchPerformed
        self.usage = usage
        self.modelUsed = modelUsed
        self.requestID = requestID
    }
}

public struct ConnectionTestReport: Sendable, Hashable {
    public var succeeded: Bool
    public var model: String
    public var visionVerified: Bool
    public var message: String

    public init(succeeded: Bool, model: String, visionVerified: Bool, message: String) {
        self.succeeded = succeeded
        self.model = model
        self.visionVerified = visionVerified
        self.message = message
    }
}

/// Returns the current secret (API key or OAuth access token) at call time.
/// Implementations read the macOS Keychain; secrets are never stored on the provider.
public typealias CredentialProvider = @Sendable () async throws -> String

/// The interface every AI provider implements. Adding a provider means adding one type
/// that conforms to this protocol and registering it in `ProviderRegistry`.
public protocol AIProvider: Sendable {
    var kind: ProviderKind { get }
    var capabilities: ProviderCapabilities { get }
    /// Models usable for vision analysis, from the provider's model-listing endpoint.
    func listModels() async throws -> [ModelInfo]
    func complete(_ request: CompletionRequest) async throws -> ProviderResponse
}

extension AIProvider {
    public var displayName: String { kind.displayName }

    /// Sends one small real request. With a probe image it also proves vision input works:
    /// the probe contains a known short code that the model must read back.
    public func testConnection(model: String, probeImage: ImagePayload?, expectedProbeText: String?) async throws -> ConnectionTestReport {
        let schema: JSONValue = [
            "type": "object", "additionalProperties": false,
            "required": ["ok", "image_text"],
            "properties": ["ok": ["type": "boolean"], "image_text": ["type": "string"]]
        ]
        let prompt = probeImage == nil
            ? "Connection test. Reply with JSON {\"ok\": true, \"image_text\": \"\"}."
            : "Connection test. Read the short code shown in the image and reply with JSON {\"ok\": true, \"image_text\": \"<the code>\"}."
        let request = CompletionRequest(
            model: model, mode: .fast,
            systemPrompt: "You are a connectivity probe. Reply only with the requested JSON object.",
            userPrompt: prompt, image: probeImage, webSearch: false,
            useNativeSchema: capabilities.nativeStructuredOutput,
            schemaName: "answerbar_connection_test", schema: schema, maxOutputTokens: 2000)
        let response = try await complete(request)
        guard let json = JSONExtraction.firstJSONObject(in: response.text),
              let value = try? JSONValue.decode(Data(json.utf8)) else {
            return ConnectionTestReport(succeeded: false, model: response.modelUsed, visionVerified: false,
                                        message: "Connected, but the model did not return valid JSON.")
        }
        let read = value["image_text"]?.stringValue ?? ""
        var vision = false
        if let expected = expectedProbeText, probeImage != nil {
            vision = TextUtil.fold(read).replacingOccurrences(of: " ", with: "")
                .contains(TextUtil.fold(expected).replacingOccurrences(of: " ", with: ""))
        }
        let message: String
        if probeImage == nil {
            message = "Connected to \(response.modelUsed)."
        } else if vision {
            message = "Connected to \(response.modelUsed). Vision input verified."
        } else {
            message = "Connected to \(response.modelUsed), but it could not read the test image (read: \"\(read.prefix(40))\")."
        }
        return ConnectionTestReport(succeeded: true, model: response.modelUsed, visionVerified: vision, message: message)
    }
}
