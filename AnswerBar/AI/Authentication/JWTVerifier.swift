import AnswerBarKit
import CryptoKit
import Foundation
import Security

/// A JSON Web Key Set (RFC 7517).
nonisolated struct JWKSet: Codable, Sendable {
    var keys: [JWK]
}

nonisolated struct JWK: Codable, Sendable {
    var kty: String
    var kid: String?
    var alg: String?
    var use: String?
    // RSA
    var n: String?
    var e: String?
    // EC
    var crv: String?
    var x: String?
    var y: String?
}

/// Verifies OpenID Connect ID tokens: RS256 or ES256 signature against the issuer's JWKS,
/// then issuer, audience, expiry and nonce.
nonisolated enum JWTVerifier {
    struct Claims: Sendable {
        var subject: String
        var email: String?
        var name: String?
    }

    enum Failure: LocalizedError, Equatable {
        case malformed
        case unsupportedAlgorithm(String)
        case keyNotFound
        case badSignature
        case issuerMismatch
        case audienceMismatch
        case expired
        case notYetValid
        case nonceMismatch

        var errorDescription: String? {
            switch self {
            case .malformed: "The ID token is malformed."
            case .unsupportedAlgorithm(let alg): "The ID token uses an unsupported algorithm (\(alg))."
            case .keyNotFound: "The ID token's signing key was not found."
            case .badSignature: "The ID token signature is invalid."
            case .issuerMismatch: "The ID token was issued by an unexpected issuer."
            case .audienceMismatch: "The ID token was issued for a different client."
            case .expired: "The ID token has expired."
            case .notYetValid: "The ID token is not valid yet. Check the Mac's date and time."
            case .nonceMismatch: "The ID token does not match this sign-in attempt."
            }
        }
    }

    static func verify(_ token: String, jwks: JWKSet, issuer: String, audience: String, nonce: String,
                       now: Date = Date(), leeway: TimeInterval = 300) throws -> Claims {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3,
              let headerData = Data(base64URLEncoded: parts[0]),
              let payloadData = Data(base64URLEncoded: parts[1]),
              let signature = Data(base64URLEncoded: parts[2]),
              let header = try? JSONValue.decode(headerData),
              let payload = try? JSONValue.decode(payloadData),
              let alg = header["alg"]?.stringValue else {
            throw Failure.malformed
        }
        let kid = header["kid"]?.stringValue
        let signingInput = Data("\(parts[0]).\(parts[1])".utf8)

        let candidates = jwks.keys.filter { key in
            (kid == nil || key.kid == kid) && (key.use == nil || key.use == "sig")
        }
        guard !candidates.isEmpty else { throw Failure.keyNotFound }

        var verified = false
        switch alg {
        case "RS256":
            for key in candidates where key.kty == "RSA" {
                if try verifyRS256(signingInput: signingInput, signature: signature, key: key) { verified = true; break }
            }
        case "ES256":
            for key in candidates where key.kty == "EC" && key.crv == "P-256" {
                if try verifyES256(signingInput: signingInput, signature: signature, key: key) { verified = true; break }
            }
        default:
            throw Failure.unsupportedAlgorithm(alg)
        }
        guard verified else { throw Failure.badSignature }

        guard payload["iss"]?.stringValue == issuer else { throw Failure.issuerMismatch }
        let audiences: [String]
        if let single = payload["aud"]?.stringValue {
            audiences = [single]
        } else {
            audiences = payload["aud"]?.arrayValue?.compactMap(\.stringValue) ?? []
        }
        guard audiences.contains(audience) else { throw Failure.audienceMismatch }
        // OpenID Connect Core 3.1.3.7: with several audiences, the token must name this client as its
        // authorized party; a present `azp` must always be this client.
        let authorizedParty = payload["azp"]?.stringValue
        if audiences.count > 1 || authorizedParty != nil {
            guard authorizedParty == audience else { throw Failure.audienceMismatch }
        }
        guard let exp = payload["exp"]?.intValue,
              Date(timeIntervalSince1970: TimeInterval(exp)).addingTimeInterval(leeway) > now else {
            throw Failure.expired
        }
        if let nbf = payload["nbf"]?.intValue,
           Date(timeIntervalSince1970: TimeInterval(nbf)).addingTimeInterval(-leeway) > now {
            throw Failure.notYetValid
        }
        // The nonce is mandatory: an empty expected nonce or a token without one never verifies.
        guard !nonce.isEmpty, let tokenNonce = payload["nonce"]?.stringValue,
              PKCE.constantTimeEquals(tokenNonce, nonce) else {
            throw Failure.nonceMismatch
        }
        guard let sub = payload["sub"]?.stringValue, !sub.isEmpty else { throw Failure.malformed }
        return Claims(subject: sub, email: payload["email"]?.stringValue, name: payload["name"]?.stringValue)
    }

    static func verifyRS256(signingInput: Data, signature: Data, key: JWK) throws -> Bool {
        guard let n = key.n.flatMap(Data.init(base64URLEncoded:)),
              let e = key.e.flatMap(Data.init(base64URLEncoded:)) else { return false }
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        guard let secKey = SecKeyCreateWithData(rsaPublicKeyDER(modulus: n, exponent: e) as CFData,
                                                attributes as CFDictionary, nil) else { return false }
        return SecKeyVerifySignature(secKey, .rsaSignatureMessagePKCS1v15SHA256, signingInput as CFData,
                                     signature as CFData, nil)
    }

    static func verifyES256(signingInput: Data, signature: Data, key: JWK) throws -> Bool {
        guard let x = key.x.flatMap(Data.init(base64URLEncoded:)),
              let y = key.y.flatMap(Data.init(base64URLEncoded:)),
              let publicKey = try? P256.Signing.PublicKey(rawRepresentation: x + y),
              let ecdsa = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
        return publicKey.isValidSignature(ecdsa, for: signingInput)
    }

    /// PKCS#1 `RSAPublicKey ::= SEQUENCE { modulus INTEGER, publicExponent INTEGER }` in DER.
    static func rsaPublicKeyDER(modulus: Data, exponent: Data) -> Data {
        func integer(_ data: Data) -> Data {
            var bytes = [UInt8](data)
            while bytes.count > 1 && bytes[0] == 0 { bytes.removeFirst() }
            if let first = bytes.first, first & 0x80 != 0 { bytes.insert(0, at: 0) }
            return Data([0x02]) + length(bytes.count) + Data(bytes)
        }
        let body = integer(modulus) + integer(exponent)
        return Data([0x30]) + length(body.count) + body
    }

    static func length(_ count: Int) -> Data {
        if count < 0x80 { return Data([UInt8(count)]) }
        var bytes: [UInt8] = []
        var value = count
        while value > 0 {
            bytes.insert(UInt8(value & 0xFF), at: 0)
            value >>= 8
        }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }
}
