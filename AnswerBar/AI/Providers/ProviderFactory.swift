import AnswerBarKit
import Foundation

/// Builds configured provider instances. Credentials are read from the Keychain at request time.
struct ProviderFactory {
    let keychain: KeychainService
    let chatGPT: ChatGPTAuthService

    func provider(for kind: ProviderKind) -> any AIProvider {
        switch kind {
        case .openAIChatGPT:
            let auth = chatGPT
            return OpenAIResponsesProvider(authMode: .chatGPTPlan, credential: { try await auth.validAccessToken() })
        case .openAIAPI:
            return OpenAIResponsesProvider(authMode: .apiKey, credential: apiKey(kind))
        case .anthropic:
            return AnthropicProvider(credential: apiKey(kind))
        case .gemini:
            return GeminiProvider(credential: apiKey(kind))
        case .openRouter:
            return OpenRouterProvider(credential: apiKey(kind))
        }
    }

    func isConfigured(_ kind: ProviderKind) -> Bool {
        switch kind {
        case .openAIChatGPT: chatGPT.isSignedIn
        default: keychain.contains(.providerAPIKey(kind))
        }
    }

    /// Standalone web search for providers without native search, when the user added a key.
    var searchProvider: (any WebSearchProvider)? {
        guard keychain.contains(.braveSearchAPIKey) else { return nil }
        return BraveSearchProvider(credential: keychain.credential(
            for: .braveSearchAPIKey, missingMessage: "Add a Brave Search API key in Settings → Verification."))
    }

    private func apiKey(_ kind: ProviderKind) -> CredentialProvider {
        keychain.credential(for: .providerAPIKey(kind),
                            missingMessage: "Add your \(kind.displayName) API key in Settings → AI Providers.")
    }
}

extension ProviderKind {
    /// Where the user gets credentials for this provider.
    var credentialHelpURL: URL? {
        switch self {
        case .openAIChatGPT: URL(string: "https://help.openai.com/en/articles/20001542-using-your-chatgpt-plan-in-other-apps-and-sites")
        case .openAIAPI: URL(string: "https://platform.openai.com/api-keys")
        case .anthropic: URL(string: "https://platform.claude.com/settings/keys")
        case .gemini: URL(string: "https://aistudio.google.com/apikey")
        case .openRouter: URL(string: "https://openrouter.ai/settings/keys")
        }
    }

    var usesAPIKey: Bool { self != .openAIChatGPT }
}
