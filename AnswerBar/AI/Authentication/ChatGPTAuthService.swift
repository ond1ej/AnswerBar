import AnswerBarKit
import AppKit
import Foundation
import OSLog

/// Tokens from "Sign in with ChatGPT". Stored only in the Keychain.
nonisolated struct ChatGPTSession: Codable, Sendable {
    var clientID: String
    var accessToken: String
    var refreshToken: String
    var idToken: String?
    var expiresAt: Date
    var scopes: [String]
    var subject: String
    var email: String?
    var name: String?

    static let planScope = "chatgpt.tokens.use.direct"
    var canUsePlan: Bool { scopes.contains(Self.planScope) && scopes.contains("resource.invoke") }
}

/// Endpoints from the issuer's OpenID configuration.
nonisolated struct OIDCConfiguration: Codable, Sendable {
    var issuer: String
    var authorizationEndpoint: URL
    var tokenEndpoint: URL
    var revocationEndpoint: URL?
    var jwksURI: URL

    enum CodingKeys: String, CodingKey {
        case issuer
        case authorizationEndpoint = "authorization_endpoint"
        case tokenEndpoint = "token_endpoint"
        case revocationEndpoint = "revocation_endpoint"
        case jwksURI = "jwks_uri"
    }
}

/// "Sign in with ChatGPT" for open-source/local apps: OAuth 2.0 authorization code flow with
/// PKCE (S256), state and nonce, a 127.0.0.1 loopback redirect and dynamic client registration.
///
/// The app never sees the user's password and never uses cookies, session tokens, borrowed
/// client IDs or private endpoints. Inference uses the public Responses API with the user's
/// access token, which draws on their ChatGPT plan allowance — never on API billing.
@Observable
final class ChatGPTAuthService {
    enum Status: Equatable {
        case signedOut
        case signingIn
        case signedIn(email: String?, planAccess: Bool)
        case reauthenticationRequired(String)
        case failed(String)
    }

    static let issuer = "https://auth.openai.com"
    static let scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    static let resource = "https://api.openai.com/v1"
    static let agentName = "AnswerBar"
    static let dynamicClientID = "dynamic_agent_client"

    private(set) var status: Status = .signedOut
    /// The last sign-in error while an earlier session is still stored (so Sign Out stays available).
    private(set) var lastError: String?

    @ObservationIgnored private let keychain: KeychainService
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let http: any HTTPClient
    @ObservationIgnored private var cachedSession: ChatGPTSession?
    @ObservationIgnored private var refreshTask: Task<ChatGPTSession, Error>?
    @ObservationIgnored private var signInTask: Task<Void, Never>?
    @ObservationIgnored private var server: LoopbackServer?
    @ObservationIgnored private var configuration: OIDCConfiguration?
    @ObservationIgnored private let log = Logger(subsystem: "app.answerbar.mac", category: "chatgpt-auth")

    init(keychain: KeychainService, defaults: UserDefaults = .standard,
         http: any HTTPClient = URLSessionHTTPClient(timeout: 30)) {
        self.keychain = keychain
        self.defaults = defaults
        self.http = http
        if let session = loadSession() {
            status = .signedIn(email: session.email, planAccess: session.canUsePlan)
        }
    }

    var isSignedIn: Bool {
        if case .signedIn = status { return true }
        return false
    }

    var accountEmail: String? { loadSession()?.email }

    /// Persisted per installation, sent as `ext_agent_host_id`.
    private var hostID: String {
        if let existing = defaults.string(forKey: "chatgpt.hostID") { return existing }
        let id = "urn:uuid:\(UUID().uuidString.lowercased())"
        defaults.set(id, forKey: "chatgpt.hostID")
        return id
    }

    /// The client ID issued by dynamic registration on first sign-in (public; not a secret).
    private var issuedClientID: String? {
        get { defaults.string(forKey: "chatgpt.clientID") }
        set { defaults.set(newValue, forKey: "chatgpt.clientID") }
    }

    // MARK: Sign in

    func signIn() {
        guard signInTask == nil else { return }
        status = .signingIn
        lastError = nil
        signInTask = Task {
            do {
                try await performSignIn()
            } catch is CancellationError {
                status = loadSession().map { .signedIn(email: $0.email, planAccess: $0.canUsePlan) } ?? .signedOut
            } catch {
                let message = error.localizedDescription
                log.error("ChatGPT sign-in failed: \(Redactor.redact(message), privacy: .public)")
                if let existing = loadSession() {
                    // A failed re-sign-in leaves the earlier session usable and signed out-able.
                    status = .signedIn(email: existing.email, planAccess: existing.canUsePlan)
                    lastError = message
                } else {
                    status = .failed(message)
                }
            }
            server?.stop()
            server = nil
            signInTask = nil
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
        server?.stop()
    }

    private func performSignIn() async throws {
        let config = try await discover()
        let verifier = PKCE.randomURLSafeString(bytes: 48)
        let state = PKCE.randomURLSafeString()
        let nonce = PKCE.randomURLSafeString()
        // The listener only accepts a redirect that carries this attempt's state; anything else
        // gets a 400 and the listener keeps waiting.
        let listener = try await LoopbackServer.start(expectedState: state)
        server = listener
        let registeredClient = issuedClientID

        var components = URLComponents(url: config.authorizationEndpoint, resolvingAgainstBaseURL: false)!
        var items: [URLQueryItem] = [
            URLQueryItem(name: "client_id", value: registeredClient ?? Self.dynamicClientID),
            URLQueryItem(name: "redirect_uri", value: listener.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: Self.scope),
            URLQueryItem(name: "resource", value: Self.resource),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
            URLQueryItem(name: "code_challenge", value: PKCE.challenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "ext_agent_host_id", value: hostID)
        ]
        if registeredClient == nil {
            items.append(URLQueryItem(name: "agent_name_hint", value: Self.agentName))
        }
        components.queryItems = items
        guard let authorizeURL = components.url else { throw ProviderError.invalidResponse("Invalid authorization URL.") }

        // The listener is already running before the browser opens.
        NSWorkspace.shared.open(authorizeURL)
        let callback = try await listener.waitForCallback()

        guard let returnedState = callback["state"], PKCE.constantTimeEquals(returnedState, state) else {
            throw ProviderError.invalidResponse("The sign-in response did not match this request (state mismatch).")
        }
        if let error = callback["error"] {
            if error == "access_denied" { throw ProviderError.invalidCredentials("Sign-in was cancelled or access was denied.") }
            let description = callback["error_description"].map { ": \($0)" } ?? ""
            throw ProviderError.invalidResponse("Sign-in failed (\(error))\(description)")
        }
        guard let code = callback["code"], !code.isEmpty else {
            throw ProviderError.invalidResponse("The sign-in response contained no authorization code.")
        }
        guard let clientID = callback["client_id"] ?? registeredClient, clientID != Self.dynamicClientID else {
            throw ProviderError.invalidResponse("OpenAI did not return a client ID for this app.")
        }

        let token = try await tokenRequest(config.tokenEndpoint, form: [
            "grant_type": "authorization_code",
            "client_id": clientID,
            "code": code,
            "code_verifier": verifier,
            "redirect_uri": listener.redirectURI,
            "resource": Self.resource
        ])
        guard let idToken = token.idToken else {
            throw ProviderError.invalidResponse("The sign-in response contained no ID token.")
        }
        let jwks = try await fetchJWKS(config.jwksURI)
        let claims = try JWTVerifier.verify(idToken, jwks: jwks, issuer: config.issuer, audience: clientID, nonce: nonce)

        let scopes = (token.scope ?? callback["scope"] ?? "").split(separator: " ").map(String.init)
        let session = ChatGPTSession(
            clientID: clientID, accessToken: token.accessToken, refreshToken: token.refreshToken ?? "",
            idToken: idToken, expiresAt: Date().addingTimeInterval(TimeInterval(token.expiresIn ?? 3600)),
            scopes: scopes, subject: claims.subject, email: claims.email, name: claims.name)
        guard !session.refreshToken.isEmpty else {
            throw ProviderError.invalidResponse("The sign-in response contained no refresh token.")
        }
        issuedClientID = clientID
        try save(session)
        status = .signedIn(email: session.email, planAccess: session.canUsePlan)
        lastError = nil
        NSApp.activate()
    }

    // MARK: Tokens

    /// A valid access token for the Responses API, refreshed when it is about to expire.
    func validAccessToken() async throws -> String {
        guard let session = loadSession() else {
            throw ProviderError.notConfigured("Sign in with ChatGPT in Settings → AI Providers.")
        }
        guard session.canUsePlan else {
            throw ProviderError.notEligible("ChatGPT did not grant plan usage (\(ChatGPTSession.planScope)) to AnswerBar. "
                                            + "Check that your plan is eligible, then sign in again.")
        }
        if session.expiresAt.timeIntervalSinceNow > 120 { return session.accessToken }
        return try await refreshed(session).accessToken
    }

    /// Refreshes are serialized: concurrent callers share one in-flight refresh.
    private func refreshed(_ session: ChatGPTSession) async throws -> ChatGPTSession {
        if let refreshTask { return try await refreshTask.value }
        let task = Task { try await performRefresh(session) }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    private func performRefresh(_ session: ChatGPTSession) async throws -> ChatGPTSession {
        let config = try await discover()
        let token: TokenResponse
        do {
            token = try await tokenRequest(config.tokenEndpoint, form: [
                "grant_type": "refresh_token",
                "client_id": session.clientID,
                "refresh_token": session.refreshToken,
                "resource": Self.resource
            ])
        } catch let error as TokenError where error.requiresReauthentication {
            try? keychain.delete(.chatGPTSession)
            cachedSession = nil
            status = .reauthenticationRequired("Your ChatGPT sign-in expired. Sign in again.")
            throw ProviderError.authExpired("Your ChatGPT sign-in expired or was revoked. Sign in again in Settings → AI Providers.")
        }
        var updated = session
        updated.accessToken = token.accessToken
        if let rotated = token.refreshToken, !rotated.isEmpty { updated.refreshToken = rotated }
        // A refreshed id_token is not verified here, so it is not stored; identity comes from sign-in.
        if let scope = token.scope { updated.scopes = scope.split(separator: " ").map(String.init) }
        updated.expiresAt = Date().addingTimeInterval(TimeInterval(token.expiresIn ?? 3600))
        // The server has already rotated the refresh token: keep it in memory first, so a failed
        // Keychain write cannot make the next refresh reuse the old (now invalid) token.
        cachedSession = updated
        do {
            try save(updated)
        } catch {
            log.error("Could not store the refreshed ChatGPT session: \(error.localizedDescription, privacy: .public)")
            try? save(updated)
        }
        status = .signedIn(email: updated.email, planAccess: updated.canUsePlan)
        return updated
    }

    // MARK: Sign out

    /// Revokes the refresh token (best effort) and deletes all tokens from the Keychain.
    func signOut() async {
        cancelSignIn()
        if let session = loadSession(), let revoke = (try? await discover())?.revocationEndpoint {
            var request = URLRequest(url: revoke, timeoutInterval: 15)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formBody(["token": session.refreshToken, "token_type_hint": "refresh_token",
                                              "client_id": session.clientID])
            _ = try? await http.data(for: request)
        }
        try? keychain.delete(.chatGPTSession)
        cachedSession = nil
        status = .signedOut
        lastError = nil
    }

    // MARK: Helpers

    private func loadSession() -> ChatGPTSession? {
        if let cachedSession { return cachedSession }
        guard let data = try? keychain.data(for: .chatGPTSession),
              let session = try? JSONDecoder().decode(ChatGPTSession.self, from: data) else { return nil }
        cachedSession = session
        return session
    }

    private func save(_ session: ChatGPTSession) throws {
        try keychain.setData(JSONEncoder().encode(session), for: .chatGPTSession)
        cachedSession = session
    }

    private func discover() async throws -> OIDCConfiguration {
        if let configuration { return configuration }
        let url = URL(string: "\(Self.issuer)/.well-known/openid-configuration")!
        let (data, response) = try await http.data(for: URLRequest.get(url, headers: ["Accept": "application/json"], timeout: 20))
        guard (200..<300).contains(response.statusCode),
              let config = try? JSONDecoder().decode(OIDCConfiguration.self, from: data) else {
            throw ProviderError.network("OpenAI's sign-in configuration could not be loaded (HTTP \(response.statusCode)).")
        }
        // Defense in depth: every endpoint must be HTTPS on the expected issuer host.
        let endpoints = [config.authorizationEndpoint, config.tokenEndpoint, config.jwksURI] + [config.revocationEndpoint].compactMap { $0 }
        guard config.issuer == Self.issuer,
              endpoints.allSatisfy({ $0.scheme == "https" && $0.host == "auth.openai.com" }) else {
            throw ProviderError.invalidResponse("OpenAI's sign-in configuration is not trusted.")
        }
        configuration = config
        return config
    }

    private func fetchJWKS(_ url: URL) async throws -> JWKSet {
        let (data, response) = try await http.data(for: URLRequest.get(url, headers: ["Accept": "application/json"], timeout: 20))
        guard (200..<300).contains(response.statusCode), let set = try? JSONDecoder().decode(JWKSet.self, from: data) else {
            throw ProviderError.network("OpenAI's signing keys could not be loaded.")
        }
        return set
    }

    private struct TokenResponse: Decodable {
        var accessToken: String
        var refreshToken: String?
        var idToken: String?
        var expiresIn: Int?
        var scope: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token", refreshToken = "refresh_token", idToken = "id_token"
            case expiresIn = "expires_in", scope
        }
    }

    private struct TokenError: LocalizedError {
        var code: String
        var description: String?
        var errorDescription: String? { "Sign-in token request failed (\(code))" + (description.map { ": \($0)" } ?? ".") }
        var requiresReauthentication: Bool {
            ["invalid_grant", "invalid_refresh_token", "refresh_token_expired", "refresh_token_reused",
             "refresh_token_invalidated", "invalid_client", "unauthorized_client"].contains(code)
        }
    }

    private func tokenRequest(_ url: URL, form: [String: String]) async throws -> TokenResponse {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Self.formBody(form)
        let (data, response) = try await http.data(for: request)
        guard (200..<300).contains(response.statusCode) else {
            let body = (try? JSONValue.decode(data))
            let code = body?["error"]?.stringValue ?? "http_\(response.statusCode)"
            let description = body?["error_description"]?.stringValue
            log.error("Token endpoint error \(code, privacy: .public)")
            if [400, 401].contains(response.statusCode), body?["error"] != nil {
                throw TokenError(code: code, description: description)
            }
            throw HTTPErrorMapper.map(status: response.statusCode, message: description ?? code, retryAfter: nil)
        }
        do {
            return try JSONDecoder().decode(TokenResponse.self, from: data)
        } catch {
            throw ProviderError.invalidResponse("The token response could not be read.")
        }
    }

    static func formBody(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = fields.sorted { $0.key < $1.key }.map { key, value in
            "\(key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key)="
                + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&")
        return Data(body.utf8)
    }
}
