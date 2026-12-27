#if os(Linux)
import Crypto
#else
import CryptoKit
#endif
import Foundation

/// Remote playlist identity excludes the library from which it was opened.
public struct PlaylistMutationScope: Codable, Hashable, Sendable {
    public enum Target: Codable, Hashable, Sendable { case playlist(String), draft(UUID) }
    public let account: String
    public let server: String
    public let target: Target
    public init(account: String, server: String, target: Target) {
        self.account = account; self.server = server; self.target = target
    }
    public func validate() throws {
        guard Self.safeID(account), Self.safeID(server) else { throw PlaylistMutationError.invalidScope }
        if case .playlist(let key) = target, !Self.safeID(key) { throw PlaylistMutationError.invalidScope }
    }
    public static func safeID(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 512 && !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }
}

/// An ephemeral authorization identity. It contains no credential and is never persisted.
public struct PlaylistMutationLease: Equatable, Sendable {
    public let account: String
    public let server: String
    public let sessionID: UUID
    public init(account: String, server: String, sessionID: UUID = UUID()) {
        self.account = account; self.server = server; self.sessionID = sessionID
    }
    public func authorizes(_ scope: PlaylistMutationScope) -> Bool { account == scope.account && server == scope.server }
}

/// Completeness is supplied by a bounded, consistent read adapter, never inferred from counts.
public enum PlaylistSnapshotEvidence: String, Codable, Sendable { case stableComplete, incomplete, unstable }

/// Authoritative ordered server occurrences and mutation capabilities from one consistent read.
public struct PlaylistServerSnapshot: Codable, Equatable, Sendable {
    public let scope: PlaylistMutationScope
    public let title: String
    public let isSmart: Bool
    public let canEdit: Bool
    public let entries: [PlaylistEntry]
    public let evidence: PlaylistSnapshotEvidence
    public init(scope: PlaylistMutationScope, title: String, isSmart: Bool = false, canEdit: Bool = true,
                entries: [PlaylistEntry], evidence: PlaylistSnapshotEvidence) {
        self.scope = scope; self.title = title; self.isSmart = isSmart; self.canEdit = canEdit
        self.entries = entries; self.evidence = evidence
    }
    public func validate() throws {
        try scope.validate()
        guard case .playlist = scope.target, evidence == .stableComplete else { throw PlaylistMutationError.incompleteSnapshot }
        guard PlaylistMutationScope.safeID(title), entries.count <= 10_000,
              Set(entries.map(\.id)).count == entries.count,
              entries.allSatisfy({ PlaylistMutationScope.safeID($0.id) && $0.track.id.account == scope.account && $0.track.id.server == scope.server }) else {
            throw PlaylistMutationError.invalidSnapshot
        }
    }
    /// Deterministic content/capability fingerprint, not an ETag or remote precondition.
    public func fingerprint() throws -> String {
        try validate()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return SHA256.hash(data: try encoder.encode(self)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Persistent local occurrence identity survives optimistic edits and server-ID mapping.
public struct PlaylistMutationOccurrence: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public var serverID: String?
    public let track: Track
    public init(id: UUID = UUID(), serverID: String? = nil, track: Track) {
        self.id = id; self.serverID = serverID; self.track = track
    }
}

/// Optimistic local content is stored separately from the acknowledged server snapshot.
public struct PlaylistMutationProjection: Codable, Equatable, Sendable {
    public var title: String
    public var entries: [PlaylistMutationOccurrence]
    public var isDeleted: Bool
    public init(title: String, entries: [PlaylistMutationOccurrence], isDeleted: Bool = false) {
        self.title = title; self.entries = entries; self.isDeleted = isDeleted
    }
    public func validate(scope: PlaylistMutationScope) throws {
        try scope.validate()
        guard PlaylistMutationScope.safeID(title), entries.count <= 10_000,
              Set(entries.map(\.id)).count == entries.count,
              entries.allSatisfy({ $0.track.id.account == scope.account && $0.track.id.server == scope.server && ($0.serverID.map(PlaylistMutationScope.safeID) ?? true) }),
              Set(entries.compactMap(\.serverID)).count == entries.compactMap(\.serverID).count else { throw PlaylistMutationError.invalidIntent }
    }
    /// Moves preserve canonical selection order; nil means the beginning.
    public func applying(_ intent: PlaylistMutationIntent, scope: PlaylistMutationScope) throws -> Self {
        var result = self
        switch intent {
        case .create: throw PlaylistMutationError.invalidIntent
        case .append(let entries):
            guard !isDeleted, !entries.isEmpty, entries.allSatisfy({ $0.serverID == nil }) else { throw PlaylistMutationError.invalidIntent }
            result.entries.append(contentsOf: entries)
        case .remove(let ids):
            try validateSelection(ids, after: nil)
            result.entries.removeAll { ids.contains($0.id) }
        case .move(let ids, let anchor):
            try validateSelection(ids, after: anchor)
            let selected = Set(ids)
            let moved = entries.filter { selected.contains($0.id) }
            result.entries.removeAll { selected.contains($0.id) }
            let index = anchor.flatMap { value in result.entries.firstIndex(where: { $0.id == value }).map { $0 + 1 } } ?? 0
            result.entries.insert(contentsOf: moved, at: index)
        case .rename(let title):
            guard !isDeleted else { throw PlaylistMutationError.invalidIntent }
            result.title = title
        case .delete:
            guard !isDeleted else { throw PlaylistMutationError.invalidIntent }
            result.isDeleted = true
        }
        try result.validate(scope: scope)
        return result
    }
    private func validateSelection(_ ids: [UUID], after anchor: UUID?) throws {
        guard !isDeleted, !ids.isEmpty, Set(ids).count == ids.count,
              Set(ids).isSubset(of: Set(entries.map(\.id))),
              anchor == nil || (!ids.contains(anchor!) && entries.contains(where: { $0.id == anchor })) else {
            throw PlaylistMutationError.missingOccurrence
        }
    }
}

/// Semantic edits use occurrence IDs and relative anchors, never filtered indices.
public enum PlaylistMutationIntent: Codable, Equatable, Sendable {
    case create(title: String, entries: [PlaylistMutationOccurrence])
    case append([PlaylistMutationOccurrence]), remove([UUID]), move([UUID], after: UUID?)
    case rename(String), delete
}

/// Durable operation lifecycle; uncertain writes cannot be blindly replayed.
public enum PlaylistMutationStatus: String, Codable, Sendable {
    case pending, dispatching, uncertain, verifying, applied, retryable, conflicted, failed, cancelled
}

/// Safe reasons carry no remote URLs, response bodies or transport diagnostics.
public enum PlaylistMutationIssue: String, Codable, Sendable {
    case unavailable, authorization, readOnly, missingPlaylist, missingOccurrence, ambiguousApplication, externalChange, invalidResponse, undoNeedsResolution
}

/// One bounded, single-attempt gateway command. Local UUIDs are not remote idempotency keys.
public struct PlaylistMutationRequest: Codable, Equatable, Sendable {
    public enum Command: Codable, Equatable, Sendable {
        case create(title: String), append(localID: UUID, track: Track), remove(serverID: String)
        case move(serverID: String, after: String?), rename(String), delete
    }
    public let scope: PlaylistMutationScope
    public let operationID: UUID
    public let attemptID: UUID
    public let command: Command
    /// The fresh complete baseline admitted for this attempt, not a remote precondition.
    public let preDispatchFingerprint: String?
    public init(scope: PlaylistMutationScope, operationID: UUID, attemptID: UUID, command: Command,
                preDispatchFingerprint: String? = nil) {
        self.scope = scope; self.operationID = operationID; self.attemptID = attemptID; self.command = command
        self.preDispatchFingerprint = preDispatchFingerprint
    }
}

/// Successful response metadata permits bounded reconciliation, not proof of writer provenance.
public enum PlaylistMutationAcknowledgement: Codable, Equatable, Sendable {
    case append(playlistKey: String, leafCount: Int, baselineFingerprint: String)
    case delete(playlistKey: String)

    static func validFingerprint(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// Only unambiguous response evidence may supply occurrence/create mappings.
/// Metadata acknowledgement supplies no mapping; the coordinator separately validates a complete delta.
public struct PlaylistMutationReceipt: Codable, Equatable, Sendable {
    public let createdPlaylistKey: String?
    public let occurrenceMappings: [UUID: String]
    public let acknowledgement: PlaylistMutationAcknowledgement?
    public init(createdPlaylistKey: String? = nil, occurrenceMappings: [UUID: String] = [:],
                acknowledgement: PlaylistMutationAcknowledgement? = nil) {
        self.createdPlaylistKey = createdPlaylistKey; self.occurrenceMappings = occurrenceMappings
        self.acknowledgement = acknowledgement
    }
    /// Rejects metadata evidence for a different command, target or admitted baseline.
    public func validateAcknowledgement(for request: PlaylistMutationRequest) throws {
        if let fingerprint = request.preDispatchFingerprint,
           !PlaylistMutationAcknowledgement.validFingerprint(fingerprint) { throw PlaylistMutationError.invalidIntent }
        guard let acknowledgement else { return }
        guard createdPlaylistKey == nil, occurrenceMappings.isEmpty,
              case .playlist(let target) = request.scope.target else { throw PlaylistMutationError.invalidIntent }
        switch (acknowledgement, request.command) {
        case (.append(let key, let count, let fingerprint), .append):
            guard key == target, PlaylistMutationScope.safeID(key), (1...10_000).contains(count),
                  PlaylistMutationAcknowledgement.validFingerprint(fingerprint),
                  request.preDispatchFingerprint == fingerprint else { throw PlaylistMutationError.invalidIntent }
        case (.delete(let key), .delete):
            guard key == target, PlaylistMutationScope.safeID(key) else { throw PlaylistMutationError.invalidIntent }
        default: throw PlaylistMutationError.invalidIntent
        }
    }
}

/// A refusal is valid only when the gateway knows no mutation was dispatched.
public enum PlaylistMutationDelivery: Sendable {
    case notSent(PlaylistMutationIssue), responded(PlaylistMutationReceipt), possiblyApplied
}

/// Missing playlists and read failures are distinct from a complete empty playlist.
public enum PlaylistMutationRead: Sendable {
    case snapshot(PlaylistServerSnapshot), missing, notVisible, unavailable(PlaylistMutationIssue)
}

/// Authorization/HTTP remain owned by the adapter. It must recheck the exact lease before dispatch.
public protocol PlaylistMutationGateway: Sendable {
    func read(_ scope: PlaylistMutationScope, lease: PlaylistMutationLease) async throws -> PlaylistMutationRead
    func send(_ request: PlaylistMutationRequest, lease: PlaylistMutationLease) async throws -> PlaylistMutationDelivery
}

/// A persisted attempt precedes gateway dispatch and retains safe receipt evidence across restart.
public struct PlaylistMutationAttempt: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable { case dispatching, uncertain, verifying, confirmed, notSent }
    public let id: UUID
    public let step: Int
    public let request: PlaylistMutationRequest
    public var state: State
    public var receipt: PlaylistMutationReceipt?
    /// Persisted before dispatch so later rebases or batch steps cannot substitute a baseline.
    public let preDispatchSnapshot: PlaylistServerSnapshot?
    public init(id: UUID, step: Int, request: PlaylistMutationRequest, state: State = .dispatching,
                receipt: PlaylistMutationReceipt? = nil, preDispatchSnapshot: PlaylistServerSnapshot? = nil) {
        self.id = id; self.step = step; self.request = request; self.state = state; self.receipt = receipt
        self.preDispatchSnapshot = preDispatchSnapshot
    }
}

/// Durable ordered intent, base, step progress and recovery information.
public struct PlaylistMutationRecord: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let scope: PlaylistMutationScope
    public let base: PlaylistServerSnapshot?
    public let baseProjection: PlaylistMutationProjection
    public let intent: PlaylistMutationIntent
    public var status: PlaylistMutationStatus
    public var issue: PlaylistMutationIssue?
    public var attempts: [PlaylistMutationAttempt]
    public var confirmedSteps: Int
    public var undoRequested: Bool
    public var compensationIDs: [UUID]
    public init(id: UUID = UUID(), scope: PlaylistMutationScope, base: PlaylistServerSnapshot?, baseProjection: PlaylistMutationProjection, intent: PlaylistMutationIntent) {
        self.id = id; self.scope = scope; self.base = base; self.baseProjection = baseProjection; self.intent = intent
        status = .pending; issue = nil; attempts = []; confirmedSteps = 0; undoRequested = false; compensationIDs = []
    }
    /// Canonical batch order is captured when intent is enqueued, independent of later UI order.
    public var steps: [PlaylistMutationIntent] {
        switch intent {
        case .create(let title, let entries): return [.create(title: title, entries: [])] + entries.map { PlaylistMutationIntent.append([$0]) }
        case .append(let entries): return entries.map { .append([$0]) }
        case .remove(let ids): return baseProjection.entries.filter { ids.contains($0.id) }.map { .remove([$0.id]) }
        case .move(let ids, let anchor):
            let ordered = baseProjection.entries.filter { ids.contains($0.id) }.map(\.id)
            return ordered.enumerated().map { index, id in .move([id], after: index == 0 ? anchor : ordered[index - 1]) }
        default: return [intent]
        }
    }
    public func validate() throws {
        try scope.validate(); try baseProjection.validate(scope: scope)
        let plannedSteps = steps
        if let base { try base.validate(); guard base.scope.account == scope.account && base.scope.server == scope.server else { throw PlaylistMutationError.invalidScope } }
        if case .create(let title, let entries) = intent {
            guard case .draft = scope.target, base == nil, entries.allSatisfy({ $0.serverID == nil }) else { throw PlaylistMutationError.invalidIntent }
            try PlaylistMutationProjection(title: title, entries: entries).validate(scope: scope)
        } else { _ = try baseProjection.applying(intent, scope: scope) }
        guard confirmedSteps >= 0, confirmedSteps <= plannedSteps.count, Set(attempts.map(\.id)).count == attempts.count,
              attempts.allSatisfy({ $0.step >= 0 && $0.step < plannedSteps.count && $0.request.operationID == id && $0.request.attemptID == $0.id && $0.request.scope.account == scope.account && $0.request.scope.server == scope.server }) else { throw PlaylistMutationError.invalidIntent }
        for attempt in attempts {
            if let fingerprint = attempt.request.preDispatchFingerprint {
                guard PlaylistMutationAcknowledgement.validFingerprint(fingerprint),
                      let snapshot = attempt.preDispatchSnapshot, snapshot.scope == attempt.request.scope,
                      try snapshot.fingerprint() == fingerprint else { throw PlaylistMutationError.invalidIntent }
            } else if attempt.preDispatchSnapshot != nil { throw PlaylistMutationError.invalidIntent }
            try attempt.receipt?.validateAcknowledgement(for: attempt.request)
        }
        guard status != .applied || confirmedSteps == plannedSteps.count else { throw PlaylistMutationError.invalidIntent }
        let unresolved = attempts.filter { [.dispatching, .verifying, .uncertain].contains($0.state) }
        guard unresolved.count <= 1, unresolved.allSatisfy({ $0.step == confirmedSteps }),
              attempts.allSatisfy({ $0.state != .notSent || $0.receipt == nil }) else { throw PlaylistMutationError.invalidIntent }
        switch status {
        case .pending, .retryable, .failed:
            guard confirmedSteps < plannedSteps.count, unresolved.isEmpty else { throw PlaylistMutationError.invalidIntent }
        case .applied, .cancelled:
            guard unresolved.isEmpty else { throw PlaylistMutationError.invalidIntent }
        case .dispatching, .verifying, .uncertain:
            guard confirmedSteps < plannedSteps.count, let last = attempts.last, unresolved.count == 1,
                  last.id == unresolved[0].id,
                  (status == .dispatching && last.state == .dispatching && last.receipt == nil) ||
                  (status == .verifying && last.state == .verifying && last.receipt != nil) ||
                  (status == .uncertain && last.state == .uncertain) else { throw PlaylistMutationError.invalidIntent }
        case .conflicted: break
        }
    }
}

/// Public safe validation failures; recovery statuses supply more specific durable reasons.
public enum PlaylistMutationError: Error, Equatable, Sendable {
    case invalidScope, incompleteSnapshot, invalidSnapshot, invalidIntent, missingOccurrence, missingPlaylist, readOnly, sessionChanged, busy, undoNeedsResolution
}
