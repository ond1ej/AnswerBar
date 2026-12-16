import AnswerBarKit
import Foundation
import Security

/// Every secret AnswerBar stores. Secrets live only in the macOS Keychain, never in
/// UserDefaults, SwiftData, logs or exported history.
nonisolated enum SecretKey: Sendable, Hashable {
    case providerAPIKey(ProviderKind)
    case braveSearchAPIKey
    case chatGPTSession

    var account: String {
        switch self {
        case .providerAPIKey(let kind): "provider.\(kind.rawValue).apiKey"
        case .braveSearchAPIKey: "search.brave.apiKey"
        case .chatGPTSession: "chatgpt.session"
        }
    }

    var label: String {
        switch self {
        case .providerAPIKey(let kind): "AnswerBar – \(kind.displayName) API key"
        case .braveSearchAPIKey: "AnswerBar – Brave Search API key"
        case .chatGPTSession: "AnswerBar – ChatGPT sign-in"
        }
    }

    /// An API key that may be sent to its service. The ChatGPT session (refresh token and all)
    /// is not one and is only ever read by `ChatGPTAuthService`.
    var isAPIKey: Bool {
        switch self {
        case .providerAPIKey, .braveSearchAPIKey: true
        case .chatGPTSession: false
        }
    }
}

nonisolated enum KeychainError: LocalizedError, Equatable {
    case unexpectedStatus(OSStatus)

    var errorDescription: String? {
        switch self {
        case .unexpectedStatus(let status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            return "Keychain error: \(message)"
        }
    }
}

/// Thin wrapper around generic-password items. Thread-safe (Security framework calls are).
nonisolated struct KeychainService: Sendable {
    let service: String

    init(service: String = (Bundle.main.bundleIdentifier ?? "app.answerbar.mac") + ".secrets") {
        self.service = service
    }

    private func baseQuery(_ key: SecretKey) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key.account]
    }

    func data(for key: SecretKey) throws -> Data? {
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess: return result as? Data
        case errSecItemNotFound: return nil
        default: throw KeychainError.unexpectedStatus(status)
        }
    }

    func setData(_ data: Data, for key: SecretKey) throws {
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(baseQuery(key) as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery(key)
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = key.label
            add[kSecAttrSynchronizable as String] = false
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError.unexpectedStatus(addStatus) }
        } else if status != errSecSuccess {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    func delete(_ key: SecretKey) throws {
        let status = SecItemDelete(baseQuery(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    func string(for key: SecretKey) throws -> String? {
        try data(for: key).flatMap { String(data: $0, encoding: .utf8) }
    }

    func setString(_ value: String, for key: SecretKey) throws {
        try setData(Data(value.utf8), for: key)
    }

    func contains(_ key: SecretKey) -> Bool {
        ((try? data(for: key)) ?? nil)?.isEmpty == false
    }

    /// A credential closure for a provider: reads the key at call time, never caches it.
    /// Only API keys qualify; asking for the ChatGPT session yields a closure that always fails.
    func credential(for key: SecretKey, missingMessage: String) -> CredentialProvider {
        let keychain = self
        guard key.isAPIKey else {
            return { throw ProviderError.notConfigured("This stored item is not an API key.") }
        }
        return {
            guard let value = try keychain.string(for: key)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else {
                throw ProviderError.notConfigured(missingMessage)
            }
            return value
        }
    }
}
