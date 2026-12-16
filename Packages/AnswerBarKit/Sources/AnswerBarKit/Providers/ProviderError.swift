import Foundation

/// Normalised provider failures. Messages never contain secrets.
public enum ProviderError: Error, Sendable, Equatable {
    case notConfigured(String)
    case invalidCredentials(String)
    case authExpired(String)
    case notEligible(String)
    /// ChatGPT plan / subscription usage limit reached. Never silently replaced by paid API use.
    case usageLimitReached(String)
    /// API billing quota or credits exhausted.
    case quotaExceeded(String)
    case rateLimited(retryAfter: Double?, message: String)
    case network(String)
    case timeout
    case serverError(status: Int, message: String)
    case unsupportedModel(String)
    /// capability: "web_search" | "structured_output" | "vision" | other
    case unsupportedCapability(capability: String, message: String)
    case invalidResponse(String)
    case refusal(String)
    case badRequest(String)
    case cancelled

    public var isRetryable: Bool {
        switch self {
        case .rateLimited, .network, .timeout: return true
        case .serverError(let status, _): return status >= 500 || status == 408
        default: return false
        }
    }

    public var retryAfter: Double? {
        if case .rateLimited(let after, _) = self { return after }
        return nil
    }

    /// The account behind the request cannot be used right now (not connected, rejected, expired,
    /// not eligible, plan limit or billing quota reached). Other models must not quietly stand in.
    public var isAccountProblem: Bool {
        switch self {
        case .notConfigured, .invalidCredentials, .authExpired, .notEligible, .usageLimitReached, .quotaExceeded:
            return true
        default:
            return false
        }
    }

    public var errorInfo: AppErrorInfo {
        switch self {
        case .notConfigured(let m):
            return .init(kind: .providerNotConfigured, message: m, recovery: "Open Settings → AI Providers and connect a provider.")
        case .invalidCredentials(let m):
            return .init(kind: .invalidCredentials, message: m, recovery: "Check the API key in Settings → AI Providers and run the connection test.")
        case .authExpired(let m):
            return .init(kind: .authExpired, message: m, recovery: "Sign in again in Settings → AI Providers.")
        case .notEligible(let m):
            return .init(kind: .notEligible, message: m, recovery: "This account cannot use this feature. Choose another provider in Settings → AI Providers.")
        case .usageLimitReached(let m):
            return .init(kind: .usageLimit, message: m, recovery: "Wait for your ChatGPT plan limit to reset, or explicitly switch to another provider. AnswerBar never switches to paid API billing on its own.")
        case .quotaExceeded(let m):
            return .init(kind: .usageLimit, message: m, recovery: "Check billing or credits with the provider.")
        case .rateLimited(let after, let m):
            let wait = after.flatMap(HTTPErrorMapper.boundedDelay).map { " Try again in about \(Int($0.rounded(.up))) s." } ?? ""
            return .init(kind: .rateLimited, message: m, recovery: "The provider is rate limiting requests.\(wait)")
        case .network(let m):
            return .init(kind: .network, message: m, recovery: "Check the internet connection and try again.")
        case .timeout:
            return .init(kind: .timeout, message: "The provider did not answer in time.", recovery: "Try again, or use Balanced or Fast mode.")
        case .serverError(let status, let m):
            return .init(kind: .server, message: "Provider error \(status): \(m)", recovery: "The provider had a problem. Try again shortly.")
        case .unsupportedModel(let m):
            return .init(kind: .unsupportedModel, message: m, recovery: "Pick another model in Settings → AI Providers.")
        case .unsupportedCapability(let cap, let m):
            return .init(kind: .unsupportedCapability, message: "\(cap): \(m)", recovery: "Choose a model that supports this, or turn the feature off.")
        case .invalidResponse(let m):
            return .init(kind: .invalidOutput, message: m, recovery: "Try again or choose a more capable model.")
        case .refusal(let m):
            return .init(kind: .refusal, message: m, recovery: "The model declined this request.")
        case .badRequest(let m):
            return .init(kind: .unknown, message: m, recovery: nil)
        case .cancelled:
            return .init(kind: .unknown, message: "Cancelled.", recovery: nil)
        }
    }
}

extension ProviderError: LocalizedError {
    public var errorDescription: String? { errorInfo.message }
    public var recoverySuggestion: String? { errorInfo.recovery }
}

/// Maps common HTTP status codes to ProviderError. Providers refine vendor-specific codes first.
public enum HTTPErrorMapper {
    public static func map(status: Int, message: String, retryAfter: Double?) -> ProviderError {
        let lower = message.lowercased()
        switch status {
        case 400:
            if lower.contains("model") && (lower.contains("not found") || lower.contains("does not exist") || lower.contains("not supported")) {
                return .unsupportedModel(message)
            }
            return .badRequest(message)
        case 401:
            return .invalidCredentials(message.isEmpty ? "The credentials were rejected." : message)
        case 402:
            return .quotaExceeded(message.isEmpty ? "Payment required / insufficient credits." : message)
        case 403:
            return .notEligible(message.isEmpty ? "Access denied." : message)
        case 404:
            return lower.contains("model") ? .unsupportedModel(message) : .badRequest(message)
        case 408, 504:
            return .timeout
        case 413:
            return .badRequest("The request was too large. \(message)")
        case 429:
            if lower.contains("quota") || lower.contains("credit") || lower.contains("billing") || lower.contains("insufficient") {
                return .quotaExceeded(message)
            }
            return .rateLimited(retryAfter: retryAfter, message: message.isEmpty ? "Rate limited." : message)
        case 500...599:
            return .serverError(status: status, message: message)
        default:
            return .serverError(status: status, message: message)
        }
    }

    /// Parses a Retry-After header (seconds or HTTP date). The result is finite and within
    /// 0…86,400 seconds; infinite or NaN values are ignored, since they would trap when converted.
    public static func retryAfter(from response: HTTPURLResponse) -> Double? {
        if let value = response.value(forHTTPHeaderField: "Retry-After") {
            if let seconds = Double(value.trimmingCharacters(in: .whitespaces)) { return boundedDelay(seconds) }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let date = formatter.date(from: value) { return boundedDelay(date.timeIntervalSinceNow) }
        }
        if let ms = response.value(forHTTPHeaderField: "retry-after-ms"), let v = Double(ms) { return boundedDelay(v / 1000) }
        return nil
    }

    /// `seconds` clamped to 0…86,400, or nil when it is not a finite number.
    static func boundedDelay(_ seconds: Double) -> Double? {
        guard seconds.isFinite else { return nil }
        return min(max(0, seconds), 86_400)
    }
}

/// Removes credential-like strings before anything is logged or shown.
public enum Redactor {
    private static let secretFields = "refresh_token|access_token|id_token|id_token_hint|code_verifier|client_secret|api_key|x-api-key|x-goog-api-key|x-subscription-token"

    /// (pattern, replacement template). Field patterns keep the field name so logs stay readable.
    private static let rules: [(pattern: String, template: String)] = [
        (#"sk-ant-[A-Za-z0-9_\-]{8,}"#, "[REDACTED]"),
        (#"sk-or-[A-Za-z0-9_\-]{8,}"#, "[REDACTED]"),
        (#"sk-[A-Za-z0-9_\-]{16,}"#, "[REDACTED]"),
        (#"AIza[0-9A-Za-z_\-]{20,}"#, "[REDACTED]"),
        (#"BSA[A-Za-z0-9_\-]{20,}"#, "[REDACTED]"),
        (#"(?i)bearer\s+[A-Za-z0-9._\-~+/=]{12,}"#, "[REDACTED]"),
        (#"eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{4,}"#, "[REDACTED]"),
        // JSON: "refresh_token": "…"
        (#"(?i)("(?:\#(secretFields))"\s*:\s*)"(?:[^"\\]|\\.)*""#, #"$1"[REDACTED]""#),
        // Form or query: code=…&refresh_token=…
        (#"(?i)\b(code|\#(secretFields))=[^&\s"]+"#, "$1=[REDACTED]"),
        // Header style: x-api-key: …
        (#"(?i)\b(x-api-key|x-goog-api-key|x-subscription-token)\s*:\s*[^\s"]+"#, "$1: [REDACTED]")
    ]

    public static func redact(_ text: String) -> String {
        var result = text
        for rule in rules {
            result = result.replacingOccurrences(of: rule.pattern, with: rule.template, options: .regularExpression)
        }
        return result
    }
}
