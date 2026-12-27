#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
#if canImport(Security)
import Security
#endif
import RevAMPedDomain

protocol CredentialStore: Sendable {
    func read() throws -> Data?
    func write(_ data: Data) throws
    func remove() throws
}

#if canImport(Security)
struct KeychainCredentialStore: CredentialStore {
    private let service = "app.revamped.plex.credentials.v1"
    private let account = "device-and-session"

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    func read() throws -> Data? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw PlexError.credentialStorage }
        return data
    }

    func write(_ data: Data) throws {
        let updated = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, updated as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else { throw PlexError.credentialStorage }
        } else if status != errSecSuccess { throw PlexError.credentialStorage }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw PlexError.credentialStorage }
    }
}

#endif

struct DeviceCredentials: Codable, Sendable {
    let clientID: String
    let keyID: String
    let privateKey: Data
    var accountID: String?
    var accountToken: String?
    var tokenExpiresAt: Date?
    var serverTokens: [String: String] = [:]
    /// Migration-safe lock intent. Effective Home credentials are never persisted here.
    var requiresHomeSelection: Bool?

    static func make() -> Self {
        Self(clientID: UUID().uuidString, keyID: UUID().uuidString,
             privateKey: Curve25519.Signing.PrivateKey().rawRepresentation)
    }
}

enum DeviceJWT {
    static func publicJWK(credentials: DeviceCredentials) throws -> [String: String] {
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: credentials.privateKey)
        return ["kty": "OKP", "crv": "Ed25519", "x": encode(key.publicKey.rawRepresentation),
                "kid": credentials.keyID, "alg": "EdDSA"]
    }

    static func sign(credentials: DeviceCredentials, now: Date, nonce: String? = nil) throws -> String {
        let header = ["kid": credentials.keyID, "alg": "EdDSA", "typ": "JWT"]
        var payload: [String: JSONValue] = ["aud": .string("plex.tv"), "iss": .string(credentials.clientID),
            "iat": .integer(Int64(now.timeIntervalSince1970)), "exp": .integer(Int64(now.timeIntervalSince1970 + 300))]
        if let nonce { payload["nonce"] = .string(nonce); payload["scope"] = .string("username") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let signingInput = encode(try encoder.encode(header)) + "." + encode(try encoder.encode(payload))
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: credentials.privateKey)
        let signature = try key.signature(for: Data(signingInput.utf8))
        return signingInput + "." + encode(signature)
    }

    /// Reads an expiry hint only. Account identity is verified by the HTTPS user endpoint.
    static func expiryHint(_ token: String) -> Date? {
        let pieces = token.split(separator: ".")
        guard pieces.count == 3, let data = decode(String(pieces[1])),
              let payload = try? JSONDecoder().decode([String: JSONValue].self, from: data),
              let seconds = payload["exp"]?.double, seconds.isFinite else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ string: String) -> Data? {
        guard string.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        var padded = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        padded += String(repeating: "=", count: (4 - padded.count % 4) % 4)
        return Data(base64Encoded: padded)
    }
}
