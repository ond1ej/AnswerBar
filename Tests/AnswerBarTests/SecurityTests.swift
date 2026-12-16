import AnswerBarKit
import CryptoKit
import Foundation
import Security
import Testing
@testable import AnswerBar

@Suite("PKCE and OAuth parameters")
struct PKCETests {
    @Test func matchesRFC7636TestVector() {
        #expect(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
            == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func randomValuesAreURLSafeAndUnique() {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        let values = (0..<50).map { _ in PKCE.randomURLSafeString() }
        #expect(Set(values).count == values.count)
        for value in values {
            #expect(value.count == 43)
            #expect(value.unicodeScalars.allSatisfy(allowed.contains))
        }
    }

    @Test func constantTimeEquality() {
        #expect(PKCE.constantTimeEquals("abc", "abc"))
        #expect(!PKCE.constantTimeEquals("abc", "abd"))
        #expect(!PKCE.constantTimeEquals("abc", "abcd"))
    }

    @Test func formBodyPercentEncodesEverythingReserved() {
        let body = String(decoding: ChatGPTAuthService.formBody([
            "redirect_uri": "http://127.0.0.1:1455/auth/callback",
            "code": "a+b/c=d&e f"
        ]), as: UTF8.self)
        #expect(body == "code=a%2Bb%2Fc%3Dd%26e%20f&redirect_uri=http%3A%2F%2F127.0.0.1%3A1455%2Fauth%2Fcallback")
    }
}

@Suite("ID token verification")
struct JWTVerifierTests {
    private let issuer = "https://auth.openai.com"
    private let audience = "app_client"
    private let nonce = "n-0S6_WzA2Mj"

    private func encode(_ object: [String: Any]) -> String {
        try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).base64URLEncodedString()
    }

    private func payload(aud: Any? = nil, exp: Date = Date().addingTimeInterval(600),
                         nonce: String? = nil) -> [String: Any] {
        var claims: [String: Any] = ["iss": issuer, "aud": aud ?? audience, "sub": "user-123",
                                     "exp": Int(exp.timeIntervalSince1970), "email": "student@example.com"]
        claims["nonce"] = nonce ?? self.nonce
        return claims
    }

    // MARK: ES256

    private func es256Token(_ claims: [String: Any], key: P256.Signing.PrivateKey, kid: String = "ec1") -> String {
        let input = encode(["alg": "ES256", "kid": kid, "typ": "JWT"]) + "." + encode(claims)
        let signature = try! key.signature(for: Data(input.utf8)).rawRepresentation
        return input + "." + signature.base64URLEncodedString()
    }

    private func jwk(for key: P256.Signing.PrivateKey, kid: String = "ec1") -> JWK {
        let raw = key.publicKey.rawRepresentation
        return JWK(kty: "EC", kid: kid, alg: "ES256", use: "sig", crv: "P-256",
                   x: raw.prefix(32).base64URLEncodedString(), y: raw.suffix(32).base64URLEncodedString())
    }

    @Test func acceptsValidES256Token() throws {
        let key = P256.Signing.PrivateKey()
        let claims = try JWTVerifier.verify(es256Token(payload(), key: key), jwks: JWKSet(keys: [jwk(for: key)]),
                                            issuer: issuer, audience: audience, nonce: nonce)
        #expect(claims.subject == "user-123")
        #expect(claims.email == "student@example.com")
    }

    @Test func acceptsAudienceArraysThatNameThisClientAsAuthorizedParty() throws {
        let key = P256.Signing.PrivateKey()
        var claims = payload(aud: ["other", audience])
        claims["azp"] = audience
        _ = try JWTVerifier.verify(es256Token(claims, key: key), jwks: JWKSet(keys: [jwk(for: key)]), issuer: issuer,
                                   audience: audience, nonce: nonce)
    }

    @Test func authorizedPartyIsCheckedPerOpenIDConnect() {
        let key = P256.Signing.PrivateKey()
        let jwks = JWKSet(keys: [jwk(for: key)])
        // Several audiences and no azp.
        #expect(throws: JWTVerifier.Failure.audienceMismatch) {
            try JWTVerifier.verify(es256Token(payload(aud: ["other", audience]), key: key), jwks: jwks, issuer: issuer,
                                   audience: audience, nonce: nonce)
        }
        // A present azp that names another client, even with a single audience.
        var foreign = payload()
        foreign["azp"] = "other"
        #expect(throws: JWTVerifier.Failure.audienceMismatch) {
            try JWTVerifier.verify(es256Token(foreign, key: key), jwks: jwks, issuer: issuer,
                                   audience: audience, nonce: nonce)
        }
    }

    @Test func notBeforeIsHonouredWithLeeway() throws {
        let key = P256.Signing.PrivateKey()
        let jwks = JWKSet(keys: [jwk(for: key)])
        var future = payload()
        future["nbf"] = Int(Date().addingTimeInterval(3600).timeIntervalSince1970)
        #expect(throws: JWTVerifier.Failure.notYetValid) {
            try JWTVerifier.verify(es256Token(future, key: key), jwks: jwks, issuer: issuer, audience: audience, nonce: nonce)
        }
        var skewed = payload()
        skewed["nbf"] = Int(Date().addingTimeInterval(60).timeIntervalSince1970) // within the 5-minute leeway
        _ = try JWTVerifier.verify(es256Token(skewed, key: key), jwks: jwks, issuer: issuer, audience: audience, nonce: nonce)
    }

    @Test func rejectsWrongClaims() {
        let key = P256.Signing.PrivateKey()
        let jwks = JWKSet(keys: [jwk(for: key)])
        #expect(throws: JWTVerifier.Failure.nonceMismatch) {
            try JWTVerifier.verify(es256Token(payload(nonce: "replayed"), key: key), jwks: jwks, issuer: issuer,
                                   audience: audience, nonce: nonce)
        }
        #expect(throws: JWTVerifier.Failure.audienceMismatch) {
            try JWTVerifier.verify(es256Token(payload(aud: "someone-else"), key: key), jwks: jwks, issuer: issuer,
                                   audience: audience, nonce: nonce)
        }
        #expect(throws: JWTVerifier.Failure.expired) {
            try JWTVerifier.verify(es256Token(payload(exp: Date().addingTimeInterval(-3600)), key: key), jwks: jwks,
                                   issuer: issuer, audience: audience, nonce: nonce)
        }
        #expect(throws: JWTVerifier.Failure.issuerMismatch) {
            try JWTVerifier.verify(es256Token(payload(), key: key), jwks: jwks, issuer: "https://evil.example",
                                   audience: audience, nonce: nonce)
        }
    }

    @Test func nonceIsMandatory() {
        let key = P256.Signing.PrivateKey()
        let jwks = JWKSet(keys: [jwk(for: key)])
        var withoutNonce = payload()
        withoutNonce.removeValue(forKey: "nonce")
        #expect(throws: JWTVerifier.Failure.nonceMismatch) {
            try JWTVerifier.verify(es256Token(withoutNonce, key: key), jwks: jwks, issuer: issuer,
                                   audience: audience, nonce: nonce)
        }
        #expect(throws: JWTVerifier.Failure.nonceMismatch) {
            try JWTVerifier.verify(es256Token(payload(nonce: ""), key: key), jwks: jwks, issuer: issuer,
                                   audience: audience, nonce: "")
        }
    }

    @Test func rejectsForeignKeysTamperingAndAlgNone() {
        let key = P256.Signing.PrivateKey()
        let attacker = P256.Signing.PrivateKey()
        let jwks = JWKSet(keys: [jwk(for: key)])
        #expect(throws: JWTVerifier.Failure.badSignature) {
            try JWTVerifier.verify(es256Token(payload(), key: attacker), jwks: jwks, issuer: issuer,
                                   audience: audience, nonce: nonce)
        }
        let parts = es256Token(payload(), key: key).split(separator: ".").map(String.init)
        var forged = payload()
        forged["sub"] = "admin"
        #expect(throws: JWTVerifier.Failure.badSignature) {
            try JWTVerifier.verify("\(parts[0]).\(encode(forged)).\(parts[2])", jwks: jwks, issuer: issuer,
                                   audience: audience, nonce: nonce)
        }
        let none = encode(["alg": "none", "kid": "ec1"]) + "." + encode(payload()) + "."
        #expect(throws: (any Error).self) {
            try JWTVerifier.verify(none, jwks: jwks, issuer: issuer, audience: audience, nonce: nonce)
        }
        #expect(throws: JWTVerifier.Failure.malformed) {
            try JWTVerifier.verify("not-a-token", jwks: jwks, issuer: issuer, audience: audience, nonce: nonce)
        }
    }

    // MARK: RS256

    @Test func acceptsValidRS256Token() throws {
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048,
                                           kSecAttrIsPermanent: false]
        let privateKey = try #require(SecKeyCreateRandomKey(attributes as CFDictionary, nil))
        let publicKey = try #require(SecKeyCopyPublicKey(privateKey))
        let der = try #require(SecKeyCopyExternalRepresentation(publicKey, nil) as Data?)
        let (modulus, exponent) = try #require(Self.parseRSAPublicKey(der))
        // The verifier rebuilds the same DER from n and e.
        #expect(JWTVerifier.rsaPublicKeyDER(modulus: modulus, exponent: exponent) == der)

        let input = encode(["alg": "RS256", "kid": "rsa1"]) + "." + encode(payload())
        let signature = try #require(SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256,
                                                           Data(input.utf8) as CFData, nil) as Data?)
        let jwk = JWK(kty: "RSA", kid: "rsa1", alg: "RS256", use: "sig", n: modulus.base64URLEncodedString(),
                      e: exponent.base64URLEncodedString())
        let claims = try JWTVerifier.verify(input + "." + signature.base64URLEncodedString(),
                                            jwks: JWKSet(keys: [jwk]), issuer: issuer, audience: audience,
                                            nonce: nonce)
        #expect(claims.subject == "user-123")
    }

    /// Minimal PKCS#1 RSAPublicKey DER reader (SEQUENCE { INTEGER n, INTEGER e }).
    private static func parseRSAPublicKey(_ der: Data) -> (Data, Data)? {
        let bytes = [UInt8](der)
        var index = 0
        func readLength() -> Int? {
            guard index < bytes.count else { return nil }
            let first = Int(bytes[index]); index += 1
            if first < 0x80 { return first }
            let count = first & 0x7F
            var length = 0
            for _ in 0..<count {
                guard index < bytes.count else { return nil }
                length = (length << 8) | Int(bytes[index]); index += 1
            }
            return length
        }
        func readInteger() -> Data? {
            guard index < bytes.count, bytes[index] == 0x02 else { return nil }
            index += 1
            guard let length = readLength(), index + length <= bytes.count else { return nil }
            var value = Array(bytes[index..<(index + length)])
            index += length
            while value.count > 1 && value[0] == 0 { value.removeFirst() }
            return Data(value)
        }
        guard bytes.first == 0x30 else { return nil }
        index = 1
        guard readLength() != nil, let n = readInteger(), let e = readInteger() else { return nil }
        return (n, e)
    }
}

@Suite("Keychain storage")
struct KeychainTests {
    private let keychain = KeychainService(service: "app.answerbar.mac.tests.\(UUID().uuidString)")

    @Test func storesUpdatesAndDeletesSecrets() throws {
        let key = SecretKey.providerAPIKey(.anthropic)
        defer { try? keychain.delete(key) }
        #expect(try keychain.string(for: key) == nil)
        #expect(!keychain.contains(key))

        try keychain.setString("first-value", for: key)
        #expect(try keychain.string(for: key) == "first-value")
        try keychain.setString("second-value", for: key)
        #expect(try keychain.string(for: key) == "second-value")
        #expect(keychain.contains(key))

        try keychain.delete(key)
        #expect(try keychain.string(for: key) == nil)
        try keychain.delete(key) // deleting a missing item is not an error
    }

    @Test func secretsAreIsolatedByAccount() throws {
        defer {
            try? keychain.delete(.braveSearchAPIKey)
            try? keychain.delete(.providerAPIKey(.openAIAPI))
        }
        try keychain.setString("brave", for: .braveSearchAPIKey)
        #expect(try keychain.string(for: .providerAPIKey(.openAIAPI)) == nil)
    }

    @Test func credentialClosureReadsAtCallTimeAndFailsClearlyWhenMissing() async throws {
        let key = SecretKey.providerAPIKey(.openRouter)
        defer { try? keychain.delete(key) }
        let credential = keychain.credential(for: key, missingMessage: "Add an OpenRouter key")
        do {
            _ = try await credential()
            Issue.record("A missing key must throw")
        } catch let error as ProviderError {
            guard case .notConfigured(let message) = error else {
                Issue.record("Unexpected error \(error)"); return
            }
            #expect(message == "Add an OpenRouter key")
        }
        try keychain.setString("  key-with-spaces \n", for: key)
        #expect(try await credential() == "key-with-spaces")
    }

    @Test func theChatGPTSessionIsNeverHandedOutAsAnAPIKey() async throws {
        defer { try? keychain.delete(.chatGPTSession) }
        try keychain.setString(#"{"refresh_token":"rt-test-not-real"}"#, for: .chatGPTSession)
        let credential = keychain.credential(for: .chatGPTSession, missingMessage: "unused")
        await #expect(throws: ProviderError.notConfigured("This stored item is not an API key.")) {
            _ = try await credential()
        }
        #expect(!SecretKey.chatGPTSession.isAPIKey)
        #expect(SecretKey.braveSearchAPIKey.isAPIKey)
    }
}

@Suite("Personal data redaction")
struct PrivacyRedactorTests {
    @Test(arguments: [
        "Contact jan.novak@example.cz for help",
        "Card 4111 1111 1111 1111 expires soon",
        "IBAN CZ65 0800 0000 1920 0014 5399",
        "Rodné číslo 905512/1234",
        "Call +420 777 123 456 today",
        "Mobil 777 123 456"
    ])
    func redactsPersonalData(text: String) {
        let result = PrivacyRedactor.redact(text)
        #expect(result.count >= 1)
        #expect(result.text.contains("[redacted]"))
    }

    @Test(arguments: [
        "5. Which of 2, 9, 11, 15, 17 are prime numbers?",
        "4) 7 × 8 = ? 1) 54 2) 56 3) 58 4) 64",
        "In 1918 and 1993 Czechoslovakia changed. π ≈ 3.14159",
        "Pravda, nebo nepravda: Praha je hlavní město České republiky.",
        "Card-like but invalid 4111 1111 1111 1112"
    ])
    func leavesQuestionContentAlone(text: String) {
        let result = PrivacyRedactor.redact(text)
        #expect(result.count == 0)
        #expect(result.text == text)
    }

    @Test func luhn() {
        #expect(PrivacyRedactor.luhnValid("79927398713"))
        #expect(!PrivacyRedactor.luhnValid("79927398710"))
    }

    @Test func overlappingMatchesAreMergedSoNothingLeaks() {
        // The international pattern and the 9-digit pattern overlap here.
        let result = PrivacyRedactor.redact("Call +420 777 123 456 today")
        #expect(result.text == "Call [redacted] today")
        #expect(result.count == 1)
    }
}

@Suite("OAuth loopback listener")
struct LoopbackServerTests {
    private func get(_ url: String) async throws -> Int {
        var request = URLRequest(url: URL(string: url)!)
        request.timeoutInterval = 5
        let (_, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    @Test func onlyThisAttemptsStateEndsTheWait() async throws {
        let server = try await LoopbackServer.start(expectedState: "state-123", preferredPort: 0)
        defer { server.stop() }
        let base = "http://127.0.0.1:\(server.port)/auth/callback"
        let waiter = Task { try await server.waitForCallback(timeout: .seconds(10)) }

        #expect(try await get(base + "?code=attacker&state=wrong") == 400)
        #expect(try await get(base + "?code=attacker") == 400)
        #expect(try await get("http://127.0.0.1:\(server.port)/elsewhere?state=state-123") == 404)
        #expect(try await get(base + "?code=real-code&state=state-123") == 200)

        let callback = try await waiter.value
        #expect(callback["code"] == "real-code")
        #expect(callback["state"] == "state-123")
    }
}

@Suite("Remote diagnostics")
struct DiagnosticLogTests {
    @Test func analysisFailuresLogTheProviderMessageButNeverARefusalsText() {
        let failed = LiveCapturePipeline.diagnostic(for: ProviderError.invalidResponse("The stream ended early. key sk-abcdefghijklmnopqrstuv"))
        #expect(failed.contains("The stream ended early."))
        #expect(!failed.contains("sk-abcdefghijklmnopqrstuv"))
        let refused = LiveCapturePipeline.diagnostic(for: ProviderError.refusal("Question 5 on screen: what is the patient's name?"))
        #expect(!refused.contains("Question 5"))
        #expect(LiveCapturePipeline.diagnostic(for: CancellationError()) == "CancellationError")
    }
}
