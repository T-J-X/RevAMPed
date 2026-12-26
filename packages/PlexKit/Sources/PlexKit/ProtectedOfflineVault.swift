import CryptoKit
import Foundation
import LocalAuthentication
import os
import RevAMPedDomain
import Security

/// Sanitized local authorization failures. Native presence is never a Plex PIN verdict.
public enum ProtectedOfflineError: Error, Sendable, Equatable {
    case unavailable, presenceUnavailable, invalidEnvelope, invalidBinding, expired, clockRollback
    case revoked, sessionRetired, concurrentChange, capacity, downloadedOnly
    case unsealedListing, noUsableMembers
    case librarySealFailed(ProtectedOfflineLibrarySealFailure)
    /// The tombstone was not saved. Deletion is a separate emergency denial outcome.
    case durableRevocationFailed(emergencyKeyInvalidated: Bool)
    case durableAccountRevocationFailed([ProtectedOfflineRevocationFailure])
}

/// Exact affected local scope and separate emergency outcome; no URL or credential.
public struct ProtectedOfflineRevocationFailure: Sendable, Equatable {
    public let principal: PlexListeningPrincipal
    public let storeID: UUID
    public let emergencyKeyInvalidated: Bool
}

/// Passive syntax only. The Store broker must compare its actual retained Original with
/// the issuing Client's delivery; constructing this value grants no offline permission.
public struct ProtectedOfflineStoredArtifact: Codable, Hashable, Sendable {
    public let storeID: UUID
    public let artifactID: UUID
    public let recording: PlexListeningRecording
    public let partID: String
    public let content: VerifiedOriginalContentID
    public init(storeID: UUID, artifactID: UUID, recording: PlexListeningRecording,
                partID: String, content: VerifiedOriginalContentID) throws {
        guard !partID.isEmpty, partID.utf8.count <= 256,
              partID.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                  || (97...122).contains($0) || [45, 46, 95].contains($0) }) else {
            throw ProtectedOfflineError.invalidBinding
        }
        self.storeID = storeID; self.artifactID = artifactID; self.recording = recording
        self.partID = partID; self.content = content
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(storeID: c.decode(UUID.self, forKey: .storeID), artifactID: c.decode(UUID.self, forKey: .artifactID),
            recording: c.decode(PlexListeningRecording.self, forKey: .recording),
            partID: c.decode(String.self, forKey: .partID), content: c.decode(VerifiedOriginalContentID.self, forKey: .content))
    }
    private enum CodingKeys: String, CodingKey { case storeID, artifactID, recording, partID, content }
}

/// Untrusted persisted bytes, never a capability. Parsing checks a bounded canonical
/// frame; only the private device key and independent current anchor authenticate it.
public struct ProtectedOfflineEnvelope: Sendable, CustomStringConvertible, CustomReflectable {
    public let data: Data
    public var grantID: UUID { claims.grantID }
    public var storedArtifact: ProtectedOfflineStoredArtifact { claims.artifact }
    public var expiresAt: Date { Date(timeIntervalSince1970: Double(claims.expiresAt) / 1_000) }
    fileprivate let claims: ProtectedOfflineClaims
    fileprivate let authentication: Data
    public init(untrustedData: Data) throws {
        guard !untrustedData.isEmpty, untrustedData.count <= 65_536 else { throw ProtectedOfflineError.invalidEnvelope }
        do {
            let frame = try JSONDecoder().decode(ProtectedOfflineFrame.self, from: untrustedData)
            guard frame.version == 1, frame.authentication.count == 32,
                  try ProtectedOfflineWire.encode(frame) == untrustedData else { throw ProtectedOfflineError.invalidEnvelope }
            try frame.claims.validate()
            data = untrustedData; claims = frame.claims; authentication = frame.authentication
        } catch { throw ProtectedOfflineError.invalidEnvelope }
    }
    fileprivate init(claims: ProtectedOfflineClaims, key: Data) throws {
        let material = try ProtectedOfflineWire.encode(claims)
        let authentication = Data(HMAC<SHA256>.authenticationCode(for: material, using: SymmetricKey(data: key)))
        self.data = try ProtectedOfflineWire.encode(ProtectedOfflineFrame(version: 1, claims: claims, authentication: authentication))
        self.claims = claims; self.authentication = authentication
    }
    public var description: String { "ProtectedOfflineEnvelope(untrusted; details redacted)" }
    public var customMirror: Mirror { Mirror(self, children: ["state": description]) }
}

/// One native-presence-unlocked, device-local artifact. There is no public constructor,
/// encoding, URL or token. This app chooses a 24-hour policy; Plex guarantees no offline
/// TTL and remote revocation cannot be observed while disconnected.
public struct PlexDownloadedOnlySession: Sendable, Identifiable,
    CustomStringConvertible, CustomReflectable {
    public let id: UUID
    public let storedArtifact: ProtectedOfflineStoredArtifact
    public let expiresAt: Date
    public var principal: PlexListeningPrincipal { storedArtifact.recording.principal }
    let issuer: UUID
    let fence: PlexDownloadedOnlyFence
    let epoch: UUID
    var protectedEnvelope: ProtectedOfflineEnvelope { access.envelope }
    fileprivate let vault: ProtectedOfflineVault
    fileprivate let access: ProtectedOfflineAccess
    init(issuer: UUID, fence: PlexDownloadedOnlyFence, epoch: UUID,
         vault: ProtectedOfflineVault, access: ProtectedOfflineAccess) {
        id = UUID(); self.issuer = issuer; self.fence = fence; self.epoch = epoch
        self.vault = vault; self.access = access; storedArtifact = access.envelope.storedArtifact
        expiresAt = access.envelope.expiresAt
    }
    /// Keep the exact artifact's synchronous validation and existing Store pin together.
    /// Never await, reenter the Client/vault/session or retain this closure inside it.
    public func withCurrentAccess<Result>(_ operation: () throws -> Result) throws -> Result {
        try fence.withAccess(id, epoch: epoch) { try vault.withCurrentAccess(access, operation: operation) }
    }
    public var description: String { "PlexDownloadedOnlySession(process-local; details redacted)" }
    public var customMirror: Mirror { Mirror(self, children: ["state": description]) }
}

/// Caller-executor synchronous lifetime fence, using the SDK's nonescaping unchecked
/// closure overload. No closure/result is sent, stored or suspended while locked.
final class PlexDownloadedOnlyFence: Sendable {
    private struct State: Sendable {
        var epoch = UUID()
        var session: UUID?
        var library: ProtectedOfflineLibraryMembership?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    func retire() { state.withLock { $0.epoch = UUID(); $0.session = nil; $0.library = nil } }
    func snapshot() -> UUID { state.withLock { $0.epoch } }
    func publish(_ id: UUID, epoch: UUID) throws {
        try state.withLock {
            guard $0.epoch == epoch, !Task.isCancelled else { throw ProtectedOfflineError.sessionRetired }
            $0.session = id; $0.library = nil
        }
    }
    func withAccess<Result>(_ id: UUID, epoch: UUID, operation: () throws -> Result) throws -> Result {
        try state.withLockUnchecked {
            guard $0.epoch == epoch, $0.session == id, !Task.isCancelled else { throw ProtectedOfflineError.sessionRetired }
            return try operation()
        }
    }

    /// Library membership is protected by the existing Client lifetime lock. The
    /// callback immediately enters the vault and Store in that order; never await.
    func withLibraryAccess<Result>(_ id: UUID, epoch: UUID,
        operation: (inout ProtectedOfflineLibraryMembership) throws -> Result) throws -> Result {
        try state.withLockUnchecked {
            guard $0.epoch == epoch, $0.session == id, !Task.isCancelled,
                  var membership = $0.library else { throw ProtectedOfflineError.sessionRetired }
            defer { $0.library = membership }
            return try operation(&membership)
        }
    }

    func publishLibrary<Result>(_ id: UUID, epoch: UUID, membership: ProtectedOfflineLibraryMembership,
        operation: () throws -> Result) throws -> Result {
        try state.withLockUnchecked {
            guard $0.epoch == epoch, !Task.isCancelled else { throw ProtectedOfflineError.sessionRetired }
            // No current public session exists until the Store callback succeeds.
            let value = try operation()
            $0.session = id; $0.library = membership
            return value
        }
    }
}

struct ProtectedOfflineScope: Codable, Hashable, Sendable {
    let principal: PlexListeningPrincipal
    let storeID: UUID
    init(_ artifact: ProtectedOfflineStoredArtifact) { principal = artifact.recording.principal; storeID = artifact.storeID }
    init(_ locator: ProtectedOfflineLibraryLocator) { principal = locator.principal; storeID = locator.storeID }
    var account: String {
        // Delimited canonical structured encoding, not concatenated arbitrary identifiers.
        let bytes = (try? ProtectedOfflineWire.encode(self)) ?? Data()
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}
struct ProtectedOfflineKey: Codable, Sendable {
    let version: Int
    let keyID: UUID
    let deviceID: UUID
    let bytes: Data
    func validate() throws {
        guard version == 1, bytes.count == 32 else { throw ProtectedOfflineError.unavailable }
    }
}
struct ProtectedOfflineKeyRead: Sendable { let key: ProtectedOfflineKey; let created: Bool }
struct ProtectedOfflineAnchor: Codable, Sendable {
    var version = 1
    var revision = UUID()
    var generation = UUID()
    let scope: ProtectedOfflineScope
    let keyID: UUID
    let deviceID: UUID
    var highWater: Int64
    var grants: [ProtectedOfflineGrant]
    var heads: [ProtectedOfflineLibraryHead] = []

    init(version: Int = 1, revision: UUID = UUID(), generation: UUID = UUID(),
         scope: ProtectedOfflineScope, keyID: UUID, deviceID: UUID, highWater: Int64,
         grants: [ProtectedOfflineGrant], heads: [ProtectedOfflineLibraryHead] = []) {
        self.version = version; self.revision = revision; self.generation = generation
        self.scope = scope; self.keyID = keyID; self.deviceID = deviceID
        self.highWater = highWater; self.grants = grants; self.heads = heads
    }

    private enum CodingKeys: String, CodingKey {
        case version, revision, generation, scope, keyID, deviceID, highWater, grants, heads
    }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        revision = try c.decode(UUID.self, forKey: .revision)
        generation = try c.decode(UUID.self, forKey: .generation)
        scope = try c.decode(ProtectedOfflineScope.self, forKey: .scope)
        keyID = try c.decode(UUID.self, forKey: .keyID); deviceID = try c.decode(UUID.self, forKey: .deviceID)
        highWater = try c.decode(Int64.self, forKey: .highWater)
        grants = try c.decode([ProtectedOfflineGrant].self, forKey: .grants)
        heads = try c.decodeIfPresent([ProtectedOfflineLibraryHead].self, forKey: .heads) ?? []
        try validate()
    }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version); try c.encode(revision, forKey: .revision)
        try c.encode(generation, forKey: .generation); try c.encode(scope, forKey: .scope)
        try c.encode(keyID, forKey: .keyID); try c.encode(deviceID, forKey: .deviceID)
        try c.encode(highWater, forKey: .highWater); try c.encode(grants, forKey: .grants)
        // Preserve the original v1 anchor encoding; only online promotion adds heads.
        if version == 2 { try c.encode(heads, forKey: .heads) }
    }
    func validate() throws {
        guard [1, 2].contains(version), highWater >= 0, grants.count <= 1_024,
              Set(grants.map(\.id)).count == grants.count,
              grants.allSatisfy({ $0.digest.count == 64 && $0.expiresAt > 0 }) else { throw ProtectedOfflineError.unavailable }
        guard heads.count <= 32, version == 2 || heads.isEmpty,
              Set(heads.map(\.sourceKey)).count == heads.count,
              Set(heads.map(\.projectionID)).count == heads.count else { throw ProtectedOfflineError.unavailable }
        var grantIDs = Set<UUID>(), artIDs = Set<UUID>()
        for head in heads {
            try head.validate()
            for id in head.grantIDs {
                guard grants.contains(where: { $0.id == id }), grantIDs.insert(id).inserted else { throw ProtectedOfflineError.unavailable }
            }
            for ref in head.artwork {
                guard artIDs.insert(ref.id).inserted else { throw ProtectedOfflineError.unavailable }
            }
        }
        guard grantIDs.count <= 1_024, artIDs.count <= 512 else { throw ProtectedOfflineError.capacity }
    }
}
struct ProtectedOfflineGrant: Codable, Sendable {
    let id: UUID
    let digest: String
    let expiresAt: Int64
    var revoked: Bool
}
fileprivate struct ProtectedOfflineClaims: Codable, Sendable {
    let version: Int
    let grantID: UUID
    let generation: UUID
    let keyID: UUID
    let deviceID: UUID
    let issuedAt: Int64
    let expiresAt: Int64
    let artifact: ProtectedOfflineStoredArtifact
    func validate() throws {
        guard version == 1, issuedAt >= 0, expiresAt > issuedAt,
              expiresAt - issuedAt == ProtectedOfflineVault.validityMilliseconds else { throw ProtectedOfflineError.invalidEnvelope }
    }
}
private struct ProtectedOfflineFrame: Codable { let version: Int; let claims: ProtectedOfflineClaims; let authentication: Data }
private enum ProtectedOfflineWire {
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
    static func milliseconds(_ date: Date) throws -> Int64 {
        let value = date.timeIntervalSince1970 * 1_000
        guard value.isFinite, value >= 0, value < Double(Int64.max - ProtectedOfflineVault.validityMilliseconds) else {
            throw ProtectedOfflineError.clockRollback
        }
        return Int64(value.rounded(.down))
    }
    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

/// Only the secret operation may suspend. Anchor CAS and explicit exact-scope secret
/// invalidation are synchronous so the final receipt/session fence contains no await.
protocol ProtectedOfflineBackend: Sendable {
    func accessKey(scope: ProtectedOfflineScope, create: Bool) async throws -> ProtectedOfflineKeyRead
    func readAnchor(scope: ProtectedOfflineScope) throws -> ProtectedOfflineAnchor?
    func writeAnchor(_ anchor: ProtectedOfflineAnchor, scope: ProtectedOfflineScope, expectedRevision: UUID?) throws
    func removeSecret(scope: ProtectedOfflineScope) throws
    func enumerateAnchors(bootstrapAccountID: String) throws -> [ProtectedOfflineAnchor]
}
struct ProtectedOfflinePrepared: Sendable {
    let envelope: ProtectedOfflineEnvelope
    fileprivate let expectedRevision: UUID?
    fileprivate let anchor: ProtectedOfflineAnchor
    fileprivate let scopeEpoch: UUID
}
struct ProtectedOfflineAccess: Sendable {
    let envelope: ProtectedOfflineEnvelope
    fileprivate let scopeEpoch: UUID
}

/// Separate from browser/device signing credentials. The shared production authority
/// serializes in-process anchor changes; native CAS is still independently checked.
final class ProtectedOfflineVault: Sendable {
    static let shared = ProtectedOfflineVault(backend: NativeProtectedOfflineBackend())
    static let validityMilliseconds: Int64 = 24 * 60 * 60 * 1_000
    private struct State: Sendable { var epochs: [ProtectedOfflineScope: UUID] = [:] }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let backend: any ProtectedOfflineBackend
    private let now: @Sendable () -> Date
    init(backend: any ProtectedOfflineBackend, now: @escaping @Sendable () -> Date = Date.init) {
        self.backend = backend; self.now = now
    }

    /// Call only after the Client checked its actual current online delivery.
    func prepare(_ artifact: ProtectedOfflineStoredArtifact) async throws -> ProtectedOfflinePrepared {
        try Task.checkCancellation()
        let scope = ProtectedOfflineScope(artifact)
        let expectedEpoch = epoch(scope)
        let read = try await backend.accessKey(scope: scope, create: true)
        try Task.checkCancellation(); try read.key.validate()
        return try state.withLock {
            guard $0.epochs[scope] == expectedEpoch else { throw ProtectedOfflineError.sessionRetired }
            let timestamp = try ProtectedOfflineWire.milliseconds(now())
            let old = try backend.readAnchor(scope: scope)
            try old?.validate()
            if let old, timestamp < old.highWater { throw ProtectedOfflineError.clockRollback }
            let reset = old.map { $0.keyID != read.key.keyID || $0.deviceID != read.key.deviceID } ?? true
            guard !reset || old == nil || read.created else { throw ProtectedOfflineError.revoked }
            var anchor = reset ? ProtectedOfflineAnchor(scope: scope, keyID: read.key.keyID, deviceID: read.key.deviceID,
                highWater: timestamp, grants: []) : old!
            guard anchor.grants.count < 1_024 else { throw ProtectedOfflineError.capacity }
            let claims = ProtectedOfflineClaims(version: 1, grantID: UUID(), generation: anchor.generation,
                keyID: read.key.keyID, deviceID: read.key.deviceID, issuedAt: timestamp,
                expiresAt: timestamp + Self.validityMilliseconds, artifact: artifact)
            let envelope = try ProtectedOfflineEnvelope(claims: claims, key: read.key.bytes)
            anchor.highWater = timestamp; anchor.revision = UUID()
            anchor.grants.append(.init(id: envelope.grantID, digest: ProtectedOfflineWire.digest(envelope.data),
                expiresAt: claims.expiresAt, revoked: false))
            return ProtectedOfflinePrepared(envelope: envelope, expectedRevision: old?.revision, anchor: anchor, scopeEpoch: expectedEpoch)
        }
    }

    /// NEW file is already durable. Called inside the actual completion's current
    /// enrollment fence; one anchor activation is the local authorization point.
    func activate(_ prepared: ProtectedOfflinePrepared) throws {
        try Task.checkCancellation()
        let scope = ProtectedOfflineScope(prepared.envelope.storedArtifact)
        try state.withLock {
            guard $0.epochs[scope] == prepared.scopeEpoch else { throw ProtectedOfflineError.sessionRetired }
            let current = try backend.readAnchor(scope: scope)
            guard current?.revision == prepared.expectedRevision else { throw ProtectedOfflineError.concurrentChange }
            let timestamp = try ProtectedOfflineWire.milliseconds(now())
            guard timestamp >= prepared.anchor.highWater else { throw ProtectedOfflineError.clockRollback }
            guard timestamp < prepared.envelope.claims.expiresAt else { throw ProtectedOfflineError.expired }
            var next = prepared.anchor; next.highWater = timestamp
            try Task.checkCancellation()
            try backend.writeAnchor(next, scope: scope, expectedRevision: prepared.expectedRevision)
            if current?.generation != next.generation { $0.epochs[scope] = UUID() }
        }
    }

    func unlock(_ envelope: ProtectedOfflineEnvelope) async throws -> ProtectedOfflineAccess {
        try Task.checkCancellation()
        let scope = ProtectedOfflineScope(envelope.storedArtifact)
        let expectedEpoch = epoch(scope)
        let read = try await backend.accessKey(scope: scope, create: false)
        try Task.checkCancellation(); try read.key.validate()
        guard read.key.keyID == envelope.claims.keyID, read.key.deviceID == envelope.claims.deviceID,
              HMAC<SHA256>.isValidAuthenticationCode(envelope.authentication,
                authenticating: try ProtectedOfflineWire.encode(envelope.claims), using: SymmetricKey(data: read.key.bytes)) else {
            throw ProtectedOfflineError.invalidEnvelope
        }
        return try state.withLock {
            guard $0.epochs[scope] == expectedEpoch else { throw ProtectedOfflineError.sessionRetired }
            var anchor = try currentAnchor(envelope)
            try advanceClock(&anchor, envelope: envelope, scope: scope)
            return ProtectedOfflineAccess(envelope: envelope, scopeEpoch: expectedEpoch)
        }
    }

    func withCurrentAccess<Result>(_ access: ProtectedOfflineAccess, operation: () throws -> Result) throws -> Result {
        let scope = ProtectedOfflineScope(access.envelope.storedArtifact)
        return try state.withLockUnchecked {
            guard !Task.isCancelled, $0.epochs[scope] == access.scopeEpoch else { throw ProtectedOfflineError.sessionRetired }
            var anchor = try currentAnchor(access.envelope)
            try advanceClock(&anchor, envelope: access.envelope, scope: scope)
            return try operation()
        }
    }

    /// Retire every in-memory session in this exact person/Store scope before attempting
    /// persistence. Failed tombstones never become a claimed successful revocation.
    func revoke(_ envelope: ProtectedOfflineEnvelope) throws {
        let scope = ProtectedOfflineScope(envelope.storedArtifact)
        try state.withLock {
            // A passive forged descriptor must not retire or delete another scope.
            var anchor = try currentAnchor(envelope, allowRevoked: true)
            $0.epochs[scope] = UUID()
            do {
                if let index = anchor.grants.firstIndex(where: { $0.id == envelope.grantID }) {
                    anchor.grants[index].revoked = true
                }
                let revision = anchor.revision; anchor.revision = UUID()
                // Revocation is allowed even after expiry or a clock rollback; it never grants access.
                try backend.writeAnchor(anchor, scope: scope, expectedRevision: revision)
            } catch {
                let deleted: Bool
                do { try backend.removeSecret(scope: scope); deleted = true } catch { deleted = false }
                throw ProtectedOfflineError.durableRevocationFailed(emergencyKeyInvalidated: deleted)
            }
        }
    }

    /// Explicit account sign-out only. Enumeration is restricted to the separate new
    /// anchor service and verified token-free account scopes, never older Keychain items.
    /// No guarantee covers an anchor the backend could not enumerate and verify.
    func revokeAccount(_ bootstrapAccountID: String) throws {
        try state.withLock {
            for scope in Array($0.epochs.keys) where scope.principal.bootstrapAccountID == bootstrapAccountID {
                $0.epochs[scope] = UUID()
            }
            let anchors = try backend.enumerateAnchors(bootstrapAccountID: bootstrapAccountID)
            var failures: [ProtectedOfflineRevocationFailure] = []
            for old in anchors {
                try old.validate()
                guard old.scope.principal.bootstrapAccountID == bootstrapAccountID else { throw ProtectedOfflineError.invalidBinding }
                $0.epochs[old.scope] = UUID()
                var next = old; next.generation = UUID(); next.revision = UUID()
                for index in next.grants.indices { next.grants[index].revoked = true }
                do { try backend.writeAnchor(next, scope: old.scope, expectedRevision: old.revision) }
                catch {
                    let deleted: Bool
                    do { try backend.removeSecret(scope: old.scope); deleted = true } catch { deleted = false }
                    failures.append(.init(principal: old.scope.principal, storeID: old.scope.storeID, emergencyKeyInvalidated: deleted))
                }
            }
            if !failures.isEmpty { throw ProtectedOfflineError.durableAccountRevocationFailed(failures) }
        }
    }

    private func epoch(_ scope: ProtectedOfflineScope) -> UUID {
        state.withLock {
            let epoch = $0.epochs[scope] ?? UUID(); $0.epochs[scope] = epoch; return epoch
        }
    }

    private func currentAnchor(_ envelope: ProtectedOfflineEnvelope, allowRevoked: Bool = false) throws -> ProtectedOfflineAnchor {
        let scope = ProtectedOfflineScope(envelope.storedArtifact)
        guard let anchor = try backend.readAnchor(scope: scope) else { throw ProtectedOfflineError.revoked }
        try anchor.validate()
        guard anchor.scope == scope, anchor.generation == envelope.claims.generation, anchor.keyID == envelope.claims.keyID,
              anchor.deviceID == envelope.claims.deviceID,
              let grant = anchor.grants.first(where: { $0.id == envelope.grantID }),
              grant.digest == ProtectedOfflineWire.digest(envelope.data), grant.expiresAt == envelope.claims.expiresAt,
              allowRevoked || !grant.revoked else { throw ProtectedOfflineError.revoked }
        return anchor
    }
    private func advanceClock(_ anchor: inout ProtectedOfflineAnchor, envelope: ProtectedOfflineEnvelope,
                              scope: ProtectedOfflineScope) throws {
        let timestamp = try ProtectedOfflineWire.milliseconds(now())
        guard timestamp >= anchor.highWater, timestamp >= envelope.claims.issuedAt else { throw ProtectedOfflineError.clockRollback }
        guard timestamp < envelope.claims.expiresAt else { throw ProtectedOfflineError.expired }
        if timestamp > anchor.highWater {
            let revision = anchor.revision; anchor.revision = UUID(); anchor.highWater = timestamp
            try backend.writeAnchor(anchor, scope: scope, expectedRevision: revision)
        }
    }
}

/// DP Keychain is selected explicitly on macOS. Secret and anchor use different
/// services; neither touches the existing Plex credential/signing key namespace.
private struct NativeProtectedOfflineBackend: ProtectedOfflineBackend {
    private static let secretService = "app.revamped.protected-original.secret.v1"
    private static let anchorService = "app.revamped.protected-original.anchor.v1"

    @concurrent func accessKey(scope: ProtectedOfflineScope, create: Bool) async throws -> ProtectedOfflineKeyRead {
        #if os(iOS)
        guard let reason = Bundle.main.object(forInfoDictionaryKey: "NSFaceIDUsageDescription") as? String,
              !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ProtectedOfflineError.presenceUnavailable }
        #endif
        let cancellation = NativePresenceCancellation()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let context = LAContext()
            context.localizedReason = "Unlock downloaded music for this person."
            context.touchIDAuthenticationAllowableReuseDuration = 0
            try cancellation.install(context)
            defer { cancellation.finish() }
            var query = Self.query(service: Self.secretService, scope: scope)
            query[kSecUseAuthenticationContext as String] = context
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            var status = SecItemCopyMatching(query as CFDictionary, &result)
            try Task.checkCancellation()
            var created = false
            if status == errSecItemNotFound, create {
                try Task.checkCancellation()
                var failure: Unmanaged<CFError>?
                guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                    .userPresence, &failure) else {
                    _ = failure?.takeRetainedValue(); throw ProtectedOfflineError.unavailable
                }
                let secret = SymmetricKey(size: .bits256)
                let key = ProtectedOfflineKey(version: 1, keyID: UUID(), deviceID: UUID(), bytes: secret.withUnsafeBytes { Data($0) })
                var addition = Self.query(service: Self.secretService, scope: scope)
                addition[kSecAttrAccessControl as String] = access
                addition[kSecValueData as String] = try ProtectedOfflineWire.encode(key)
                status = SecItemAdd(addition as CFDictionary, nil)
                try Task.checkCancellation()
                if status == errSecSuccess { created = true }
                else if status != errSecDuplicateItem { try Self.check(status) }
                try Task.checkCancellation()
                // Add is not presence proof: an actual protected read is mandatory.
                result = nil; status = SecItemCopyMatching(query as CFDictionary, &result)
                try Task.checkCancellation()
            }
            try Self.check(status); try Task.checkCancellation()
            guard let bytes = result as? Data, bytes.count <= 4_096,
                  let key = try? JSONDecoder().decode(ProtectedOfflineKey.self, from: bytes) else { throw ProtectedOfflineError.unavailable }
            try key.validate()
            return ProtectedOfflineKeyRead(key: key, created: created)
        } onCancel: { cancellation.cancel() }
    }

    func readAnchor(scope: ProtectedOfflineScope) throws -> ProtectedOfflineAnchor? {
        let context = LAContext(); context.interactionNotAllowed = true; defer { context.invalidate() }
        var query = Self.query(service: Self.anchorService, scope: scope)
        query[kSecUseAuthenticationContext as String] = context
        query[kSecReturnData as String] = true; query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try Self.check(status)
        guard let fields = result as? [String: Any], let bytes = fields[kSecValueData as String] as? Data,
              bytes.count <= 262_144, let revision = fields[kSecAttrGeneric as String] as? Data,
              let anchor = try? JSONDecoder().decode(ProtectedOfflineAnchor.self, from: bytes),
              revision == Self.revision(anchor.revision), anchor.scope == scope else { throw ProtectedOfflineError.unavailable }
        try anchor.validate(); return anchor
    }
    func writeAnchor(_ anchor: ProtectedOfflineAnchor, scope: ProtectedOfflineScope, expectedRevision: UUID?) throws {
        try anchor.validate()
        let context = LAContext(); context.interactionNotAllowed = true; defer { context.invalidate() }
        let bytes = try ProtectedOfflineWire.encode(anchor)
        guard bytes.count <= 262_144 else { throw ProtectedOfflineError.capacity }
        var query = Self.query(service: Self.anchorService, scope: scope)
        query[kSecUseAuthenticationContext as String] = context
        let status: OSStatus
        if let expectedRevision {
            // kSecValueData is NOT a query attribute. Revision and payload change together.
            query[kSecAttrGeneric as String] = Self.revision(expectedRevision)
            status = SecItemUpdate(query as CFDictionary, [kSecAttrGeneric as String: Self.revision(anchor.revision),
                kSecValueData as String: bytes] as CFDictionary)
        } else {
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            query[kSecAttrGeneric as String] = Self.revision(anchor.revision)
            query[kSecValueData as String] = bytes
            status = SecItemAdd(query as CFDictionary, nil)
        }
        if status == errSecDuplicateItem || status == errSecItemNotFound { throw ProtectedOfflineError.concurrentChange }
        try Self.check(status)
    }
    func removeSecret(scope: ProtectedOfflineScope) throws {
        let context = LAContext(); context.interactionNotAllowed = true; defer { context.invalidate() }
        var query = Self.query(service: Self.secretService, scope: scope)
        query[kSecUseAuthenticationContext as String] = context
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try Self.check(status) }
    }
    func enumerateAnchors(bootstrapAccountID: String) throws -> [ProtectedOfflineAnchor] {
        let context = LAContext(); context.interactionNotAllowed = true; defer { context.invalidate() }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.anchorService, kSecAttrSynchronizable as String: false,
            kSecUseDataProtectionKeychain as String: true, kSecUseAuthenticationContext as String: context,
            kSecReturnData as String: true, kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        try Self.check(status)
        guard let items = result as? [[String: Any]], items.count <= 1_024 else { throw ProtectedOfflineError.capacity }
        var anchors: [ProtectedOfflineAnchor] = []
        for fields in items {
            guard let bytes = fields[kSecValueData as String] as? Data, bytes.count <= 262_144,
                  let revision = fields[kSecAttrGeneric as String] as? Data,
                  let account = fields[kSecAttrAccount as String] as? String,
                  let anchor = try? JSONDecoder().decode(ProtectedOfflineAnchor.self, from: bytes),
                  revision == Self.revision(anchor.revision), account == anchor.scope.account else { throw ProtectedOfflineError.unavailable }
            try anchor.validate()
            if anchor.scope.principal.bootstrapAccountID == bootstrapAccountID { anchors.append(anchor) }
        }
        return anchors
    }
    private static func query(service: String, scope: ProtectedOfflineScope) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: scope.account, kSecAttrSynchronizable as String: false,
         kSecUseDataProtectionKeychain as String: true]
    }
    private static func revision(_ id: UUID) -> Data { Data(id.uuidString.utf8) }
    private static func check(_ status: OSStatus) throws {
        switch status {
        case errSecSuccess: return
        case errSecUserCanceled: throw CancellationError()
        case errSecInteractionNotAllowed, errSecAuthFailed: throw ProtectedOfflineError.presenceUnavailable
        case errSecItemNotFound: throw ProtectedOfflineError.revoked
        default: throw ProtectedOfflineError.unavailable
        }
    }
}

/// LAContext has no SDK Sendable declaration. The unchecked-state lock confines its
/// reference to registration/invalidation; Keychain access stays on the native worker.
/// No mutex is held across authentication, so cancellation can invalidate that read.
private final class NativePresenceCancellation: Sendable {
    private struct State { var context: LAContext?; var cancelled = false }
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    func install(_ context: LAContext) throws {
        let installed = state.withLockUnchecked {
            guard !$0.cancelled else { return false }
            $0.context = context; return true
        }
        if !installed { context.invalidate(); throw CancellationError() }
    }
    func cancel() {
        let context = state.withLockUnchecked { $0.cancelled = true; let context = $0.context; $0.context = nil; return context }
        context?.invalidate()
    }
    func finish() {
        let context = state.withLockUnchecked { let context = $0.context; $0.context = nil; return context }
        context?.invalidate()
    }
}

// MARK: - Authenticated aggregate library values (passive syntax, never capabilities)

public enum ProtectedOfflineArtworkTargetKind: String, Codable, Hashable, Sendable { case recording, album, artist }
public enum ProtectedOfflineArtworkMediaKind: String, Codable, Hashable, Sendable { case png, jpeg, uninspected }
public enum ProtectedOfflineArtworkProvenance: String, Codable, Hashable, Sendable { case plexCached, localSupplied, unknown }
public enum ProtectedOfflineCollectionKind: String, Codable, Hashable, Sendable { case album, artist, playlist, manual }
public enum ProtectedOfflineQueueRestoreDisposition: String, Codable, Hashable, Sendable { case paused }
public enum ProtectedOfflineLibraryAvailability: String, Codable, Hashable, Sendable {
    case ready, missing, corrupt, expired, revoked, unsealed, foreignSource, ambiguousRepresentation, localStateChanged
}
public enum ProtectedOfflineLibraryIssueKind: String, Codable, Hashable, Sendable {
    case missing, corrupt, expired, revoked, unsealed, foreignSource, ambiguousRepresentation
    case ambiguousMetadata, invalidMetadata, artUnavailable, localStateChanged
}
public enum ProtectedOfflineLibraryCollectionOrigin: Codable, Hashable, Sendable {
    case plex(MediaID)
    case localPlaylist(source: ProtectedOfflineLibraryLocator, id: UUID)
    case downloadCollection(source: ProtectedOfflineLibraryLocator, id: String)
    func matches(_ source: ProtectedOfflineLibraryLocator) -> Bool {
        switch self {
        case .plex(let id): return ProtectedOfflineLibrarySyntax.mediaID(id, source: source)
        case .localPlaylist(let value, _), .downloadCollection(let value, _): return value == source
        }
    }
}

/// Bounded descriptive data. Decoding or constructing this value grants no access.
public struct ProtectedOfflineLibraryLocator: Codable, Hashable, Sendable {
    public let principal: PlexListeningPrincipal
    public let storeID: UUID
    public let serverMachineID: String
    public let libraryID: String
    public init(principal: PlexListeningPrincipal,
                storeID: UUID,
                serverMachineID: String,
                libraryID: String) throws {
        self.principal = principal
        self.storeID = storeID
        self.serverMachineID = serverMachineID
        self.libraryID = libraryID
        try validate()
    }
    func validate() throws {
        _ = try PlexListeningRecording(principal: principal, serverMachineID: serverMachineID, libraryID: libraryID, recordingKey: "syntax")
    }
    private enum CodingKeys: String, CodingKey { case principal, storeID, serverMachineID, libraryID }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(principal: c.decode(PlexListeningPrincipal.self, forKey: .principal),
                      storeID: c.decode(UUID.self, forKey: .storeID),
                      serverMachineID: c.decode(String.self, forKey: .serverMachineID),
                      libraryID: c.decode(String.self, forKey: .libraryID))
    }
}

/// Bounded descriptive data. Decoding or constructing this value grants no access.
public struct ProtectedOfflineQualityFacts: Codable, Hashable, Sendable {
    public let sourceReported: AudioQuality
    public let storedInspected: AudioQuality
    public init(sourceReported: AudioQuality = .init(),
                storedInspected: AudioQuality = .init()) throws {
        self.sourceReported = sourceReported
        self.storedInspected = storedInspected
        try validate()
    }
    func validate() throws {
        try ProtectedOfflineLibrarySyntax.quality(sourceReported); try ProtectedOfflineLibrarySyntax.quality(storedInspected)
    }
    private enum CodingKeys: String, CodingKey { case sourceReported, storedInspected }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(sourceReported: c.decode(AudioQuality.self, forKey: .sourceReported),
                      storedInspected: c.decode(AudioQuality.self, forKey: .storedInspected))
    }
}

/// Bounded descriptive data. Decoding or constructing this value grants no access.
public struct ProtectedOfflinePresentation: Codable, Hashable, Sendable {
    public let title: String
    public let artist: String
    public let album: String
    public let albumID: MediaID?
    public let artistID: MediaID?
    public let durationSeconds: Double?
    public let discNumber: Int?
    public let trackNumber: Int?
    public let year: Int?
    public let genres: [String]
    public init(title: String,
                artist: String,
                album: String,
                albumID: MediaID? = nil,
                artistID: MediaID? = nil,
                durationSeconds: Double? = nil,
                discNumber: Int? = nil,
                trackNumber: Int? = nil,
                year: Int? = nil,
                genres: [String] = []) throws {
        self.title = title
        self.artist = artist
        self.album = album
        self.albumID = albumID
        self.artistID = artistID
        self.durationSeconds = durationSeconds
        self.discNumber = discNumber
        self.trackNumber = trackNumber
        self.year = year
        self.genres = genres
        try validate()
    }
    func validate() throws {
        try [title, artist, album].forEach { try ProtectedOfflineLibrarySyntax.text($0, maximum: 2_048) }
        if let durationSeconds { guard durationSeconds.isFinite, (0...604_800).contains(durationSeconds) else { throw ProtectedOfflineError.invalidEnvelope } }
        for value in [discNumber, trackNumber].compactMap({ $0 }) { guard (1...65_535).contains(value) else { throw ProtectedOfflineError.invalidEnvelope } }
        if let year { guard (0...9_999).contains(year) else { throw ProtectedOfflineError.invalidEnvelope } }
        guard genres.count <= 64 else { throw ProtectedOfflineError.capacity }
        try genres.forEach { try ProtectedOfflineLibrarySyntax.text($0, maximum: 256) }
    }
    private enum CodingKeys: String, CodingKey { case title, artist, album, albumID, artistID, durationSeconds, discNumber, trackNumber, year, genres }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(title: c.decode(String.self, forKey: .title),
                      artist: c.decode(String.self, forKey: .artist),
                      album: c.decode(String.self, forKey: .album),
                      albumID: c.decodeIfPresent(MediaID.self, forKey: .albumID),
                      artistID: c.decodeIfPresent(MediaID.self, forKey: .artistID),
                      durationSeconds: c.decodeIfPresent(Double.self, forKey: .durationSeconds),
                      discNumber: c.decodeIfPresent(Int.self, forKey: .discNumber),
                      trackNumber: c.decodeIfPresent(Int.self, forKey: .trackNumber),
                      year: c.decodeIfPresent(Int.self, forKey: .year),
                      genres: c.decode([String].self, forKey: .genres))
    }
}

/// Bounded descriptive data. Decoding or constructing this value grants no access.
public struct ProtectedOfflineArtworkTarget: Codable, Hashable, Sendable {
    public let source: ProtectedOfflineLibraryLocator
    public let kind: ProtectedOfflineArtworkTargetKind
    public let key: String
    public init(source: ProtectedOfflineLibraryLocator,
                kind: ProtectedOfflineArtworkTargetKind,
                key: String) throws {
        self.source = source
        self.kind = kind
        self.key = key
        try validate()
    }
    func validate() throws {
        _ = try PlexListeningRecording(principal: source.principal, serverMachineID: source.serverMachineID, libraryID: source.libraryID, recordingKey: key)
    }
    private enum CodingKeys: String, CodingKey { case source, kind, key }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(source: c.decode(ProtectedOfflineLibraryLocator.self, forKey: .source),
                      kind: c.decode(ProtectedOfflineArtworkTargetKind.self, forKey: .kind),
                      key: c.decode(String.self, forKey: .key))
    }
}

/// Bounded descriptive data. Decoding or constructing this value grants no access.
public struct ProtectedOfflineArtworkReference: Codable, Hashable, Sendable {
    public let id: UUID
    public let target: ProtectedOfflineArtworkTarget
    public let bytes: Int64
    public let sha256: String
    public let mediaKind: ProtectedOfflineArtworkMediaKind
    public let provenance: ProtectedOfflineArtworkProvenance
    public let capturedAtMillis: Int64?
    public init(id: UUID,
                target: ProtectedOfflineArtworkTarget,
                bytes: Int64,
                sha256: String,
                mediaKind: ProtectedOfflineArtworkMediaKind,
                provenance: ProtectedOfflineArtworkProvenance,
                capturedAtMillis: Int64? = nil) throws {
        self.id = id
        self.target = target
        self.bytes = bytes
        self.sha256 = sha256
        self.mediaKind = mediaKind
        self.provenance = provenance
        self.capturedAtMillis = capturedAtMillis
        try validate()
    }
    func validate() throws {
        guard bytes > 0, bytes <= 4_194_304, ProtectedOfflineLibrarySyntax.digest(sha256), capturedAtMillis.map({ $0 >= 0 }) ?? true else { throw ProtectedOfflineError.invalidEnvelope }
    }
    private enum CodingKeys: String, CodingKey { case id, target, bytes, sha256, mediaKind, provenance, capturedAtMillis }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: c.decode(UUID.self, forKey: .id),
                      target: c.decode(ProtectedOfflineArtworkTarget.self, forKey: .target),
                      bytes: c.decode(Int64.self, forKey: .bytes),
                      sha256: c.decode(String.self, forKey: .sha256),
                      mediaKind: c.decode(ProtectedOfflineArtworkMediaKind.self, forKey: .mediaKind),
                      provenance: c.decode(ProtectedOfflineArtworkProvenance.self, forKey: .provenance),
                      capturedAtMillis: c.decodeIfPresent(Int64.self, forKey: .capturedAtMillis))
    }
}

/// Bounded descriptive data. Decoding or constructing this value grants no access.
public struct ProtectedOfflineLibraryOccurrence: Codable, Hashable, Sendable {
    public let id: UUID
    public let ordinal: Int
    public let selectedArtifactID: UUID?
    public let capturedSourceIntent: QueueEntryPlaybackPolicy
    public let availability: ProtectedOfflineLibraryAvailability
    public init(id: UUID,
                ordinal: Int,
                selectedArtifactID: UUID? = nil,
                capturedSourceIntent: QueueEntryPlaybackPolicy = .downloadedOnly,
                availability: ProtectedOfflineLibraryAvailability = .unsealed) throws {
        self.id = id
        self.ordinal = ordinal
        self.selectedArtifactID = selectedArtifactID
        self.capturedSourceIntent = capturedSourceIntent
        self.availability = availability
        try validate()
    }
    func validate() throws {
        guard ordinal >= 0, ordinal < 4_096, (availability == .ready) == (selectedArtifactID != nil) else { throw ProtectedOfflineError.invalidEnvelope }
    }
    private enum CodingKeys: String, CodingKey { case id, ordinal, selectedArtifactID, capturedSourceIntent, availability }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: c.decode(UUID.self, forKey: .id),
                      ordinal: c.decode(Int.self, forKey: .ordinal),
                      selectedArtifactID: c.decodeIfPresent(UUID.self, forKey: .selectedArtifactID),
                      capturedSourceIntent: c.decode(QueueEntryPlaybackPolicy.self, forKey: .capturedSourceIntent),
                      availability: c.decode(ProtectedOfflineLibraryAvailability.self, forKey: .availability))
    }
}

/// Bounded descriptive data. Decoding or constructing this value grants no access.
public struct ProtectedOfflineLibraryQueue: Codable, Hashable, Sendable {
    public let occurrences: [ProtectedOfflineLibraryOccurrence]
    public let capturedCurrentOccurrenceID: UUID?
    public let capturedPositionSeconds: Double
    public let restoreDisposition: ProtectedOfflineQueueRestoreDisposition
    public init(occurrences: [ProtectedOfflineLibraryOccurrence] = [],
                capturedCurrentOccurrenceID: UUID? = nil,
                capturedPositionSeconds: Double = 0,
                restoreDisposition: ProtectedOfflineQueueRestoreDisposition = .paused) throws {
        self.occurrences = occurrences
        self.capturedCurrentOccurrenceID = capturedCurrentOccurrenceID
        self.capturedPositionSeconds = capturedPositionSeconds
        self.restoreDisposition = restoreDisposition
        try validate()
    }
    func validate() throws {
        guard occurrences.count <= 4_096, Set(occurrences.map(\.id)).count == occurrences.count,
              occurrences.enumerated().allSatisfy({ $0.offset == $0.element.ordinal }),
              capturedCurrentOccurrenceID == nil || occurrences.contains(where: { $0.id == capturedCurrentOccurrenceID }),
              capturedPositionSeconds.isFinite, (0...604_800).contains(capturedPositionSeconds) else { throw ProtectedOfflineError.invalidEnvelope }
    }
    private enum CodingKeys: String, CodingKey { case occurrences, capturedCurrentOccurrenceID, capturedPositionSeconds, restoreDisposition }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(occurrences: c.decode([ProtectedOfflineLibraryOccurrence].self, forKey: .occurrences),
                      capturedCurrentOccurrenceID: c.decodeIfPresent(UUID.self, forKey: .capturedCurrentOccurrenceID),
                      capturedPositionSeconds: c.decode(Double.self, forKey: .capturedPositionSeconds),
                      restoreDisposition: c.decode(ProtectedOfflineQueueRestoreDisposition.self, forKey: .restoreDisposition))
    }
}

/// Bounded descriptive data. Decoding or constructing this value grants no access.
public struct ProtectedOfflineLibraryCollection: Codable, Hashable, Sendable {
    public let id: String
    public let kind: ProtectedOfflineCollectionKind
    public let savedAtMillis: Int64
    public let title: String
    public let origin: ProtectedOfflineLibraryCollectionOrigin?
    public let target: ProtectedOfflineArtworkTarget?
    public let occurrences: [ProtectedOfflineLibraryOccurrence]
    public init(id: String,
                kind: ProtectedOfflineCollectionKind,
                savedAtMillis: Int64,
                title: String,
                origin: ProtectedOfflineLibraryCollectionOrigin? = nil,
                target: ProtectedOfflineArtworkTarget? = nil,
                occurrences: [ProtectedOfflineLibraryOccurrence] = []) throws {
        self.id = id
        self.kind = kind
        self.savedAtMillis = savedAtMillis
        self.title = title
        self.origin = origin
        self.target = target
        self.occurrences = occurrences
        try validate()
    }
    func validate() throws {
        try ProtectedOfflineLibrarySyntax.text(id, maximum: 1_024); try ProtectedOfflineLibrarySyntax.text(title, maximum: 2_048)
        guard !id.isEmpty, savedAtMillis >= 0, occurrences.count <= 4_096,
              Set(occurrences.map(\.id)).count == occurrences.count,
              occurrences.enumerated().allSatisfy({ $0.offset == $0.element.ordinal }),
              origin != nil || title.isEmpty else { throw ProtectedOfflineError.invalidEnvelope }
    }
    private enum CodingKeys: String, CodingKey { case id, kind, savedAtMillis, title, origin, target, occurrences }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: c.decode(String.self, forKey: .id),
                      kind: c.decode(ProtectedOfflineCollectionKind.self, forKey: .kind),
                      savedAtMillis: c.decode(Int64.self, forKey: .savedAtMillis),
                      title: c.decode(String.self, forKey: .title),
                      origin: c.decodeIfPresent(ProtectedOfflineLibraryCollectionOrigin.self, forKey: .origin),
                      target: c.decodeIfPresent(ProtectedOfflineArtworkTarget.self, forKey: .target),
                      occurrences: c.decode([ProtectedOfflineLibraryOccurrence].self, forKey: .occurrences))
    }
}

/// Bounded descriptive data. Decoding or constructing this value grants no access.
public struct ProtectedOfflineLibraryIssue: Codable, Hashable, Sendable {
    public let kind: ProtectedOfflineLibraryIssueKind
    public let referenceID: UUID?
    public init(kind: ProtectedOfflineLibraryIssueKind,
                referenceID: UUID? = nil) throws {
        self.kind = kind
        self.referenceID = referenceID
        try validate()
    }
    func validate() throws {
        // This enum and optional UUID have no unbounded or secret fields.
    }
    private enum CodingKeys: String, CodingKey { case kind, referenceID }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(kind: c.decode(ProtectedOfflineLibraryIssueKind.self, forKey: .kind),
                      referenceID: c.decodeIfPresent(UUID.self, forKey: .referenceID))
    }
}

/// Bounded descriptive data. Decoding or constructing this value grants no access.
public struct ProtectedOfflineLibraryMember: Codable, Hashable, Sendable {
    public let grantID: UUID
    public let storedArtifact: ProtectedOfflineStoredArtifact
    public let grantFrameSHA256: String
    public let issuedAtMillis: Int64
    public let expiresAtMillis: Int64
    public let selectedPartPathSHA256: String
    public let presentation: ProtectedOfflinePresentation
    public let quality: ProtectedOfflineQualityFacts
    public init(grantID: UUID,
                storedArtifact: ProtectedOfflineStoredArtifact,
                grantFrameSHA256: String,
                issuedAtMillis: Int64,
                expiresAtMillis: Int64,
                selectedPartPathSHA256: String,
                presentation: ProtectedOfflinePresentation,
                quality: ProtectedOfflineQualityFacts) throws {
        self.grantID = grantID
        self.storedArtifact = storedArtifact
        self.grantFrameSHA256 = grantFrameSHA256
        self.issuedAtMillis = issuedAtMillis
        self.expiresAtMillis = expiresAtMillis
        self.selectedPartPathSHA256 = selectedPartPathSHA256
        self.presentation = presentation
        self.quality = quality
        try validate()
    }
    func validate() throws {
        guard ProtectedOfflineLibrarySyntax.digest(grantFrameSHA256), ProtectedOfflineLibrarySyntax.digest(selectedPartPathSHA256),
              issuedAtMillis >= 0, expiresAtMillis > issuedAtMillis,
              expiresAtMillis - issuedAtMillis == ProtectedOfflineVault.validityMilliseconds else { throw ProtectedOfflineError.invalidEnvelope }
    }
    private enum CodingKeys: String, CodingKey { case grantID, storedArtifact, grantFrameSHA256, issuedAtMillis, expiresAtMillis, selectedPartPathSHA256, presentation, quality }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(grantID: c.decode(UUID.self, forKey: .grantID),
                      storedArtifact: c.decode(ProtectedOfflineStoredArtifact.self, forKey: .storedArtifact),
                      grantFrameSHA256: c.decode(String.self, forKey: .grantFrameSHA256),
                      issuedAtMillis: c.decode(Int64.self, forKey: .issuedAtMillis),
                      expiresAtMillis: c.decode(Int64.self, forKey: .expiresAtMillis),
                      selectedPartPathSHA256: c.decode(String.self, forKey: .selectedPartPathSHA256),
                      presentation: c.decode(ProtectedOfflinePresentation.self, forKey: .presentation),
                      quality: c.decode(ProtectedOfflineQualityFacts.self, forKey: .quality))
    }
}

/// Bounded descriptive data. Decoding or constructing this value grants no access.
public struct ProtectedOfflineLibraryTargetRow: Codable, Hashable, Sendable {
    public let target: ProtectedOfflineArtworkTarget
    public let label: String
    public let artifactIDs: [UUID]
    public let artworkID: UUID?
    public init(target: ProtectedOfflineArtworkTarget,
                label: String,
                artifactIDs: [UUID],
                artworkID: UUID? = nil) throws {
        self.target = target
        self.label = label
        self.artifactIDs = artifactIDs
        self.artworkID = artworkID
        try validate()
    }
    func validate() throws {
        try ProtectedOfflineLibrarySyntax.text(label, maximum: 2_048)
        guard !artifactIDs.isEmpty, artifactIDs.count <= 1_024, Set(artifactIDs).count == artifactIDs.count else { throw ProtectedOfflineError.invalidEnvelope }
    }
    private enum CodingKeys: String, CodingKey { case target, label, artifactIDs, artworkID }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(target: c.decode(ProtectedOfflineArtworkTarget.self, forKey: .target),
                      label: c.decode(String.self, forKey: .label),
                      artifactIDs: c.decode([UUID].self, forKey: .artifactIDs),
                      artworkID: c.decodeIfPresent(UUID.self, forKey: .artworkID))
    }
}

/// Bounded descriptive data. Decoding or constructing this value grants no access.
public struct ProtectedOfflineLibrarySnapshot: Codable, Hashable, Sendable {
    public let source: ProtectedOfflineLibraryLocator
    public let projectionID: UUID
    public let capturedAtMillis: Int64
    public let members: [ProtectedOfflineLibraryMember]
    public let albums: [ProtectedOfflineLibraryTargetRow]
    public let artists: [ProtectedOfflineLibraryTargetRow]
    public let artwork: [ProtectedOfflineArtworkReference]
    public let collections: [ProtectedOfflineLibraryCollection]
    public let queue: ProtectedOfflineLibraryQueue
    public let issues: [ProtectedOfflineLibraryIssue]
    public init(source: ProtectedOfflineLibraryLocator,
                projectionID: UUID,
                capturedAtMillis: Int64,
                members: [ProtectedOfflineLibraryMember],
                albums: [ProtectedOfflineLibraryTargetRow] = [],
                artists: [ProtectedOfflineLibraryTargetRow] = [],
                artwork: [ProtectedOfflineArtworkReference] = [],
                collections: [ProtectedOfflineLibraryCollection] = [],
                queue: ProtectedOfflineLibraryQueue,
                issues: [ProtectedOfflineLibraryIssue] = []) throws {
        self.source = source
        self.projectionID = projectionID
        self.capturedAtMillis = capturedAtMillis
        self.members = members
        self.albums = albums
        self.artists = artists
        self.artwork = artwork
        self.collections = collections
        self.queue = queue
        self.issues = issues
        try validate()
    }
    func validate() throws {
        try validateSnapshot()
    }
    private enum CodingKeys: String, CodingKey { case source, projectionID, capturedAtMillis, members, albums, artists, artwork, collections, queue, issues }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(source: c.decode(ProtectedOfflineLibraryLocator.self, forKey: .source),
                      projectionID: c.decode(UUID.self, forKey: .projectionID),
                      capturedAtMillis: c.decode(Int64.self, forKey: .capturedAtMillis),
                      members: c.decode([ProtectedOfflineLibraryMember].self, forKey: .members),
                      albums: c.decode([ProtectedOfflineLibraryTargetRow].self, forKey: .albums),
                      artists: c.decode([ProtectedOfflineLibraryTargetRow].self, forKey: .artists),
                      artwork: c.decode([ProtectedOfflineArtworkReference].self, forKey: .artwork),
                      collections: c.decode([ProtectedOfflineLibraryCollection].self, forKey: .collections),
                      queue: c.decode(ProtectedOfflineLibraryQueue.self, forKey: .queue),
                      issues: c.decode([ProtectedOfflineLibraryIssue].self, forKey: .issues))
    }
}

public struct ProtectedOfflineArtworkCandidate: Sendable {
    public let target: ProtectedOfflineArtworkTarget
    public let data: Data
    public let mediaKind: ProtectedOfflineArtworkMediaKind
    public let provenance: ProtectedOfflineArtworkProvenance
    public init(target: ProtectedOfflineArtworkTarget, data: Data,
                mediaKind: ProtectedOfflineArtworkMediaKind = .uninspected,
                provenance: ProtectedOfflineArtworkProvenance = .unknown) throws {
        guard !data.isEmpty, data.count <= 4_194_304 else { throw ProtectedOfflineError.capacity }
        self.target = target; self.data = data; self.mediaKind = mediaKind; self.provenance = provenance
    }
}

enum ProtectedOfflineLibrarySyntax {
    static func digest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
    }
    static func text(_ value: String, maximum: Int) throws {
        guard value.utf8.count <= maximum, !value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
            throw ProtectedOfflineError.capacity
        }
    }
    static func mediaID(_ id: MediaID, source: ProtectedOfflineLibraryLocator) -> Bool {
        id.account == source.principal.personID && id.server == source.serverMachineID &&
            id.library == source.libraryID && !id.key.isEmpty && id.key.utf8.count <= 1_024
    }
    static func quality(_ value: AudioQuality) throws {
        for text in [value.codec, value.container].compactMap({ $0 }) { try self.text(text, maximum: 128) }
        if let rate = value.sampleRate { guard rate.isFinite, rate > 0, rate <= 100_000_000 else { throw ProtectedOfflineError.invalidEnvelope } }
        for number in [value.bitDepth, value.channels].compactMap({ $0 }) {
            guard (1...65_535).contains(number) else { throw ProtectedOfflineError.invalidEnvelope }
        }
        if let bitrate = value.bitrateKbps { guard bitrate > 0, bitrate <= Int(Int32.max) else { throw ProtectedOfflineError.invalidEnvelope } }
    }
}

extension ProtectedOfflineArtworkTarget {
    func matches(_ member: ProtectedOfflineLibraryMember) -> Bool {
        guard source.principal == member.storedArtifact.recording.principal,
              source.storeID == member.storedArtifact.storeID,
              source.serverMachineID == member.storedArtifact.recording.serverMachineID,
              source.libraryID == member.storedArtifact.recording.libraryID else { return false }
        switch kind {
        case .recording: return key == member.storedArtifact.recording.recordingKey
        case .album: return member.presentation.albumID.map({ ProtectedOfflineLibrarySyntax.mediaID($0, source: source) && $0.key == key }) ?? false
        case .artist: return member.presentation.artistID.map({ ProtectedOfflineLibrarySyntax.mediaID($0, source: source) && $0.key == key }) ?? false
        }
    }
}
extension ProtectedOfflineLibraryQueue {
    public var currentOccurrenceID: UUID? {
        occurrences.first(where: { $0.id == capturedCurrentOccurrenceID && $0.availability == .ready })?.id
    }
    public var positionSeconds: Double { currentOccurrenceID == nil ? 0 : capturedPositionSeconds }
}
extension ProtectedOfflineLibrarySnapshot {
    public var retainedByteTotal: Int64 { members.reduce(0) { $0 + $1.storedArtifact.content.bytes } }
    func validateSnapshot() throws {
        guard capturedAtMillis >= 0, !members.isEmpty, members.count <= 1_024, collections.count <= 256,
              artwork.count <= 64, issues.count <= 4_096, albums.count <= 1_024, artists.count <= 1_024,
              Set(members.map(\.grantID)).count == members.count,
              Set(members.map({ $0.storedArtifact.artifactID })).count == members.count,
              Set(artwork.map(\.id)).count == artwork.count, Set(collections.map(\.id)).count == collections.count,
              queue.occurrences.count + collections.reduce(0, { $0 + $1.occurrences.count }) <= 4_096 else {
            throw ProtectedOfflineError.capacity
        }
        var total: Int64 = 0
        for member in members {
            try member.validate()
            let value = member.storedArtifact
            guard value.storeID == source.storeID, value.recording.principal == source.principal,
                  value.recording.serverMachineID == source.serverMachineID, value.recording.libraryID == source.libraryID,
                  member.presentation.albumID.map({ ProtectedOfflineLibrarySyntax.mediaID($0, source: source) }) ?? true,
                  member.presentation.artistID.map({ ProtectedOfflineLibrarySyntax.mediaID($0, source: source) }) ?? true else {
                throw ProtectedOfflineError.invalidBinding
            }
            let sum = total.addingReportingOverflow(value.content.bytes)
            guard !sum.overflow else { throw ProtectedOfflineError.capacity }; total = sum.partialValue
        }
        let ids = Set(members.map({ $0.storedArtifact.artifactID }))
        for row in queue.occurrences + collections.flatMap(\.occurrences) {
            if let id = row.selectedArtifactID { guard ids.contains(id) else { throw ProtectedOfflineError.invalidEnvelope } }
        }
        var artBytes: Int64 = 0
        for ref in artwork {
            try ref.validate()
            guard ref.target.source == source, members.contains(where: { ref.target.matches($0) }) else { throw ProtectedOfflineError.invalidBinding }
            artBytes += ref.bytes
        }
        guard artBytes <= 16_777_216 else { throw ProtectedOfflineError.capacity }
        for row in albums + artists {
            guard row.target.source == source, row.artifactIDs.allSatisfy({ ids.contains($0) }),
                  row.artifactIDs.allSatisfy({ id in members.contains(where: { $0.storedArtifact.artifactID == id && row.target.matches($0) }) }),
                  row.artworkID.map({ id in artwork.contains(where: { $0.id == id && $0.target == row.target }) }) ?? true else { throw ProtectedOfflineError.invalidBinding }
        }
        for collection in collections {
            guard collection.origin?.matches(source) ?? collection.title.isEmpty,
                  collection.target.map({ target in target.source == source && members.contains(where: { member in target.matches(member) }) }) ?? true else {
                throw ProtectedOfflineError.invalidBinding
            }
        }
    }
}

public enum ProtectedOfflineLibrarySealDisposition: String, Sendable, Equatable {
    case activationNotPublished, compensatedPriorHead, compensatedHeadRemoved, foreignHeadPreserved, unresolved
}
public enum ProtectedOfflineLibrarySealPrimary: String, Sendable, Equatable {
    case cancelled, invalidBinding, authentication, capacity, storage, concurrentChange, unavailable
}
public enum ProtectedOfflineLibraryCleanupDisposition: String, Sendable, Equatable { case removed, preserved, partial }
public struct ProtectedOfflineLibrarySealFailure: Sendable, Equatable {
    public let primary: ProtectedOfflineLibrarySealPrimary
    public let disposition: ProtectedOfflineLibrarySealDisposition
    public let compensationFailed: Bool
    public let cleanup: ProtectedOfflineLibraryCleanupDisposition
    public init(primary: ProtectedOfflineLibrarySealPrimary, disposition: ProtectedOfflineLibrarySealDisposition,
                compensationFailed: Bool, cleanup: ProtectedOfflineLibraryCleanupDisposition) {
        self.primary = primary; self.disposition = disposition; self.compensationFailed = compensationFailed; self.cleanup = cleanup
    }
}

struct ProtectedOfflineLibraryHeadArtwork: Codable, Hashable, Sendable {
    let id: UUID
    let digest: String
    let bytes: Int64
}
struct ProtectedOfflineLibraryHead: Codable, Hashable, Sendable {
    let serverMachineID: String
    let libraryID: String
    let projectionID: UUID
    let frameVersion: Int
    let digest: String
    let grantIDs: [UUID]
    let artwork: [ProtectedOfflineLibraryHeadArtwork]
    var sourceKey: String { serverMachineID + "\u{0}" + libraryID }
    func matches(_ source: ProtectedOfflineLibraryLocator) -> Bool {
        serverMachineID == source.serverMachineID && libraryID == source.libraryID
    }
    func validate() throws {
        try ProtectedOfflineLibrarySyntax.text(serverMachineID, maximum: 1_024)
        try ProtectedOfflineLibrarySyntax.text(libraryID, maximum: 1_024)
        guard !serverMachineID.isEmpty, !libraryID.isEmpty, frameVersion == 1,
              ProtectedOfflineLibrarySyntax.digest(digest), grantIDs.count <= 1_024,
              artwork.count <= 64, Set(grantIDs).count == grantIDs.count,
              Set(artwork.map(\.id)).count == artwork.count,
              artwork.allSatisfy({ ProtectedOfflineLibrarySyntax.digest($0.digest) && $0.bytes > 0 && $0.bytes <= 4_194_304 }),
              artwork.reduce(Int64(0), { $0 + $1.bytes }) <= 16_777_216,
              grantIDs == grantIDs.sorted(by: { $0.uuidString < $1.uuidString }),
              artwork.map(\.id) == artwork.map(\.id).sorted(by: { $0.uuidString < $1.uuidString }) else {
            throw ProtectedOfflineError.invalidEnvelope
        }
    }
}

/// Passive candidate files, read from the independent current ledger; not authority.
@_spi(ProtectedOfflineStore) public struct ProtectedOfflineLibraryInventory: Sendable {
    public let grantIDs: [UUID]
    public let projectionID: UUID?
    public let projectionDigest: String?
}
@_spi(ProtectedOfflineStore) public struct ProtectedOfflineLibraryCapturedItem: Sendable {
    public let artifact: ProtectedOfflineStoredArtifact
    public let selectedPartPathSHA256: String
    public let presentation: ProtectedOfflinePresentation
    public let quality: ProtectedOfflineQualityFacts
    public init(artifact: ProtectedOfflineStoredArtifact, selectedPartPathSHA256: String,
                presentation: ProtectedOfflinePresentation, quality: ProtectedOfflineQualityFacts) {
        self.artifact = artifact; self.selectedPartPathSHA256 = selectedPartPathSHA256
        self.presentation = presentation; self.quality = quality
    }
}
@_spi(ProtectedOfflineStore) public struct ProtectedOfflineLibraryCapture: Sendable {
    public let source: ProtectedOfflineLibraryLocator
    public let storeOwnerID: UUID
    public let items: [ProtectedOfflineLibraryCapturedItem]
    public let collections: [ProtectedOfflineLibraryCollection]
    public let queue: ProtectedOfflineLibraryQueue
    public let artwork: [ProtectedOfflineArtworkReference]
    public let issues: [ProtectedOfflineLibraryIssue]
    public init(source: ProtectedOfflineLibraryLocator, storeOwnerID: UUID,
                items: [ProtectedOfflineLibraryCapturedItem], collections: [ProtectedOfflineLibraryCollection],
                queue: ProtectedOfflineLibraryQueue, artwork: [ProtectedOfflineArtworkReference],
                issues: [ProtectedOfflineLibraryIssue]) {
        self.source = source; self.storeOwnerID = storeOwnerID; self.items = items
        self.collections = collections; self.queue = queue; self.artwork = artwork; self.issues = issues
    }
}
@_spi(ProtectedOfflineStore) public struct ProtectedOfflineLibraryOwnedArtwork: Sendable {
    public let reference: ProtectedOfflineArtworkReference
    public let data: Data
}
fileprivate struct ProtectedOfflineLibraryClaims: Codable, Sendable {
    let domain: String
    let version: Int
    let keyID: UUID
    let deviceID: UUID
    let generation: UUID
    let snapshot: ProtectedOfflineLibrarySnapshot
}
fileprivate struct ProtectedOfflineLibraryFrame: Codable, Sendable {
    let version: Int
    let claims: ProtectedOfflineLibraryClaims
    let authentication: Data
    func validate() throws {
        guard version == 1, claims.version == 1, claims.domain == "protected-original-library-projection",
              authentication.count == 32 else { throw ProtectedOfflineError.invalidEnvelope }
        try claims.snapshot.validateSnapshot()
        guard claims.snapshot.members.map(\.grantID) == claims.snapshot.members.map(\.grantID).sorted(by: { $0.uuidString < $1.uuidString }),
              claims.snapshot.artwork.map(\.id) == claims.snapshot.artwork.map(\.id).sorted(by: { $0.uuidString < $1.uuidString }) else {
            throw ProtectedOfflineError.invalidEnvelope
        }
    }
    static func decode(_ data: Data) throws -> Self {
        guard !data.isEmpty, data.count <= 1_048_576 else { throw ProtectedOfflineError.capacity }
        let value = try JSONDecoder().decode(Self.self, from: data)
        try value.validate()
        guard try ProtectedOfflineWire.encode(value) == data else { throw ProtectedOfflineError.invalidEnvelope }
        return value
    }
}

/// Private issuance ownership exists before persistence or CAS. It contains no key.
@_spi(ProtectedOfflineStore) public struct ProtectedOfflineLibrarySealOperation: Sendable {
    public let id: UUID
    public let source: ProtectedOfflineLibraryLocator
    public let storeOwnerID: UUID
    public let envelope: ProtectedOfflineEnvelope
    public let projectionID: UUID
    public let projectionData: Data
    public let newArtwork: [ProtectedOfflineLibraryOwnedArtwork]
    fileprivate let issuer: UUID
    fileprivate let expectedRevision: UUID?
    fileprivate let scopeEpoch: UUID
    fileprivate let priorHead: ProtectedOfflineLibraryHead?
    fileprivate let priorProjectionData: Data?
    fileprivate let nextAnchor: ProtectedOfflineAnchor
    fileprivate let nextHead: ProtectedOfflineLibraryHead
}
@_spi(ProtectedOfflineStore) public struct ProtectedOfflineLibraryReconciliation: Sendable {
    public let disposition: ProtectedOfflineLibrarySealDisposition
    public let compensationFailed: Bool
    public let mayRemoveGrant: Bool
    public let mayRemoveProjection: Bool
    public let removableArtworkIDs: Set<UUID>
}
struct ProtectedOfflineLibraryAccess: Sendable {
    fileprivate let frame: ProtectedOfflineLibraryFrame
    fileprivate let head: ProtectedOfflineLibraryHead
    fileprivate let envelopes: [UUID: ProtectedOfflineEnvelope]
    fileprivate let scopeEpoch: UUID
}
struct ProtectedOfflineLibraryMembership: Sendable {
    var memberIDs: Set<UUID>
    var artworkIDs: Set<UUID>
    var revision: UInt64 = 0
    mutating func intersect(members: Set<UUID>, artwork: Set<UUID>) throws {
        let next = memberIDs.intersection(members), nextArt = artworkIDs.intersection(artwork)
        if next != memberIDs || nextArt != artworkIDs {
            let increment = revision.addingReportingOverflow(1)
            guard !increment.overflow else { throw ProtectedOfflineError.capacity }
            revision = increment.partialValue; memberIDs = next; artworkIDs = nextArt
        }
    }
}

/// Issuer-controlled permission for a fixed authenticated universe, never a blanket
/// library claim. Actual files and presentation require the Store broker's fence.
public struct PlexDownloadedOnlyLibrarySession: Sendable, Identifiable,
    CustomStringConvertible, CustomReflectable {
    public let id: UUID
    public let source: ProtectedOfflineLibraryLocator
    public let maximumExpiresAt: Date
    let issuer: UUID
    let fence: PlexDownloadedOnlyFence
    let epoch: UUID
    let storeOwnerID: UUID
    fileprivate let vault: ProtectedOfflineVault
    fileprivate let access: ProtectedOfflineLibraryAccess
    init(issuer: UUID, fence: PlexDownloadedOnlyFence, epoch: UUID, storeOwnerID: UUID,
         vault: ProtectedOfflineVault, access: ProtectedOfflineLibraryAccess) {
        id = UUID(); self.issuer = issuer; self.fence = fence; self.epoch = epoch; self.storeOwnerID = storeOwnerID
        self.vault = vault; self.access = access; source = access.frame.claims.snapshot.source
        maximumExpiresAt = Date(timeIntervalSince1970: Double(access.frame.claims.snapshot.members.map(\.expiresAtMillis).max() ?? 0) / 1_000)
    }
    /// Synchronous/non-escaping: never await, reenter any fence, decode or retain this operation.
    public func withCurrentAccess<Result>(for artifactID: UUID, _ operation: () throws -> Result) throws -> Result {
        try withCurrentAccess(for: Set([artifactID]), operation)
    }
    public func withCurrentAccess<Result>(for artifactIDs: Set<UUID>, _ operation: () throws -> Result) throws -> Result {
        guard !artifactIDs.isEmpty, artifactIDs.count <= 1_024 else { throw ProtectedOfflineError.invalidBinding }
        return try withVerifiedAccess(members: nil, artwork: nil, expectedRevision: nil) { _, membership in
            guard artifactIDs.isSubset(of: membership.memberIDs) else { throw ProtectedOfflineError.invalidBinding }
            return try operation()
        }
    }
    func withAnyCurrentAccess<Result>(_ operation: () throws -> Result) throws -> Result {
        try withVerifiedAccess(members: nil, artwork: nil, expectedRevision: nil) { _, _ in try operation() }
    }
    /// Trusted Store-only subset publication. These passive candidates can only shrink
    /// the already authenticated set; they cannot introduce an artifact or renew TTL.
    @_spi(ProtectedOfflineStore) public func withVerifiedStoreAccess<Result>(
        memberIDs: Set<UUID>, artworkIDs: Set<UUID>, expectedRevision: UInt64? = nil,
        _ operation: (ProtectedOfflineLibrarySnapshot, UInt64) throws -> Result) throws -> Result {
        try withVerifiedAccess(members: memberIDs, artwork: artworkIDs, expectedRevision: expectedRevision) {
            snapshot, membership in try operation(snapshot, membership.revision)
        }
    }
    private func withVerifiedAccess<Result>(members: Set<UUID>?, artwork: Set<UUID>?, expectedRevision: UInt64?,
        operation: (ProtectedOfflineLibrarySnapshot, ProtectedOfflineLibraryMembership) throws -> Result) throws -> Result {
        try fence.withLibraryAccess(id, epoch: epoch) { membership in
            try vault.withCurrentLibraryAccess(access, members: membership.memberIDs, artwork: membership.artworkIDs) {
                surviving, survivingArt in
                try membership.intersect(members: surviving.intersection(members ?? surviving),
                                         artwork: survivingArt.intersection(artwork ?? survivingArt))
                guard !membership.memberIDs.isEmpty else { throw ProtectedOfflineError.noUsableMembers }
                if let expectedRevision, expectedRevision != membership.revision { throw ProtectedOfflineError.sessionRetired }
                let snapshot = try access.frame.claims.snapshot.restricted(to: membership.memberIDs, artwork: membership.artworkIDs)
                return try operation(snapshot, membership)
            }
        }
    }
    @_spi(ProtectedOfflineStore) public var issuingStoreOwnerID: UUID { storeOwnerID }
    public var description: String { "PlexDownloadedOnlyLibrarySession(process-local; details redacted)" }
    public var customMirror: Mirror { Mirror(self, children: ["state": description]) }
}

@_spi(ProtectedOfflineStore) public struct ProtectedOfflineLibraryUnlockCandidate: Sendable {
    public var snapshot: ProtectedOfflineLibrarySnapshot { access.frame.claims.snapshot }
    public let storeOwnerID: UUID
    let issuer: UUID
    let epoch: UUID
    fileprivate let access: ProtectedOfflineLibraryAccess
    fileprivate init(issuer: UUID, epoch: UUID, storeOwnerID: UUID, access: ProtectedOfflineLibraryAccess) {
        self.issuer = issuer; self.epoch = epoch; self.storeOwnerID = storeOwnerID; self.access = access
    }
}

extension ProtectedOfflineLibrarySnapshot {
    fileprivate func restricted(to ids: Set<UUID>, artwork artIDs: Set<UUID>) throws -> Self {
        let visible = members.filter { ids.contains($0.storedArtifact.artifactID) }
        guard !visible.isEmpty else { throw ProtectedOfflineError.noUsableMembers }
        let refs = artwork.filter { artIDs.contains($0.id) && visible.contains(where: { $0.target.matches($1) }) }
        func occurrences(_ rows: [ProtectedOfflineLibraryOccurrence]) throws -> [ProtectedOfflineLibraryOccurrence] {
            try rows.map { row in
                guard let id = row.selectedArtifactID, !ids.contains(id) else { return row }
                return try .init(id: row.id, ordinal: row.ordinal, selectedArtifactID: nil,
                    capturedSourceIntent: row.capturedSourceIntent, availability: .unsealed)
            }
        }
        let rows = try occurrences(queue.occurrences)
        let current = rows.first(where: { $0.id == queue.capturedCurrentOccurrenceID && $0.availability == .ready })?.id
        let nextQueue = try ProtectedOfflineLibraryQueue(occurrences: rows, capturedCurrentOccurrenceID: current,
            capturedPositionSeconds: current == nil ? 0 : queue.capturedPositionSeconds)
        let nextCollections = try collections.map { collection in
            let rows = try occurrences(collection.occurrences)
            let ready = rows.contains(where: { $0.availability == .ready })
            return try ProtectedOfflineLibraryCollection(id: collection.id, kind: collection.kind,
                savedAtMillis: collection.savedAtMillis, title: ready ? collection.title : "",
                origin: ready ? collection.origin : nil, target: ready ? collection.target : nil, occurrences: rows)
        }
        func targets(_ rows: [ProtectedOfflineLibraryTargetRow]) throws -> [ProtectedOfflineLibraryTargetRow] {
            try rows.compactMap { row in
                let members = row.artifactIDs.filter { ids.contains($0) }
                guard !members.isEmpty else { return nil }
                return try .init(target: row.target, label: row.label, artifactIDs: members,
                    artworkID: row.artworkID.flatMap { id in refs.contains(where: { $0.id == id }) ? id : nil })
            }
        }
        return try .init(source: source, projectionID: projectionID, capturedAtMillis: capturedAtMillis,
            members: visible, albums: targets(albums), artists: targets(artists), artwork: refs,
            collections: nextCollections, queue: nextQueue, issues: issues)
    }
}

