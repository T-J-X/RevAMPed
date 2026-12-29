import Foundation
import RevAMPedDomain

/// Durable remote content and pending copy are independent of the existing local-only journal.
public struct PlaylistMutationDocument: Codable, Equatable, Sendable {
    public let scope: PlaylistMutationScope
    public var acknowledged: PlaylistServerSnapshot?
    public var projection: PlaylistMutationProjection
    public var occurrenceMappings: [UUID: String]
    public var conflictedCopy: PlaylistMutationProjection?
    /// A readback-proven deletion retains the last snapshot for recovery, with an explicit tombstone.
    public var acknowledgedMissing = false
    // Creation ownership is captured only at proven step acknowledgement, never at cache refresh.
    var ownedCreateSnapshots: [UUID: PlaylistServerSnapshot] = [:]
    /// Local review revision; it is not a remote version or compare-and-swap precondition.
    public var revision = UUID()
    public var recoveryHistory: [PlaylistRecoveryArchive] = []
    /// Archived intent retains its original unresolved states and is never replayed automatically.
    public var quarantinedOperationIDs: [UUID] = []
    var recoveryVersion = 1

    enum CodingKeys: String, CodingKey {
        case scope, acknowledged, projection, occurrenceMappings, conflictedCopy, acknowledgedMissing, ownedCreateSnapshots
        case revision, recoveryHistory, quarantinedOperationIDs, recoveryVersion
    }

    static func validate(documents: [Self], records: [PlaylistMutationRecord]) throws {
        guard Set(documents.map(\.scope)).count == documents.count, Set(records.map(\.id)).count == records.count else { throw LibraryStoreError.invalidManifest }
        var remoteScopes: Set<PlaylistMutationScope> = []
        for document in documents {
            guard document.recoveryVersion == 1, document.recoveryHistory.allSatisfy({ $0.version == 1 }) else {
                throw LibraryStoreError.unsupportedVersion
            }
            guard document.recoveryHistory.count <= 128,
                  Set(document.recoveryHistory.map(\.id)).count == document.recoveryHistory.count,
                  Set(document.quarantinedOperationIDs).count == document.quarantinedOperationIDs.count else {
                throw LibraryStoreError.invalidManifest
            }
            let scopedRecords = records.filter { $0.scope == document.scope }
            for archive in document.recoveryHistory {
                try archive.validate()
                guard archive.scope == document.scope,
                      archive.records.allSatisfy({ old in scopedRecords.contains { $0.id == old.id && $0.scope == old.scope && $0.intent == old.intent } }),
                      archive.affectedOperationIDs.allSatisfy(document.quarantinedOperationIDs.contains),
                      zip(archive.newOperationIDs, archive.replacementIntents).allSatisfy({ id, intent in
                          scopedRecords.contains { $0.id == id && $0.intent == intent && $0.base == archive.observed }
                      }) else { throw LibraryStoreError.invalidManifest }
            }
            guard document.quarantinedOperationIDs.allSatisfy({ id in
                scopedRecords.contains { $0.id == id } && document.recoveryHistory.contains { $0.affectedOperationIDs.contains(id) }
            }), try JSONEncoder().encode(document.recoveryHistory).count <= 8 * 1_024 * 1_024 else {
                throw LibraryStoreError.invalidManifest
            }
            try document.projection.validate(scope: document.scope)
            guard !document.acknowledgedMissing || (document.acknowledged != nil && document.projection.isDeleted) else { throw LibraryStoreError.invalidManifest }
            if let copy = document.conflictedCopy { try copy.validate(scope: document.scope) }
            if let snapshot = document.acknowledged {
                try snapshot.validate()
                guard snapshot.scope.account == document.scope.account, snapshot.scope.server == document.scope.server,
                      remoteScopes.insert(snapshot.scope).inserted else { throw LibraryStoreError.invalidManifest }
                if case .playlist = document.scope.target, snapshot.scope != document.scope { throw LibraryStoreError.invalidManifest }
            }
            guard Set(document.occurrenceMappings.values).count == document.occurrenceMappings.count,
                  document.occurrenceMappings.values.allSatisfy(PlaylistMutationScope.safeID),
                  document.acknowledged?.entries.allSatisfy({ document.occurrenceMappings.values.contains($0.id) }) ?? true,
                  document.projection.entries.allSatisfy({ $0.serverID == document.occurrenceMappings[$0.id] }) else { throw LibraryStoreError.invalidManifest }
            for (id, snapshot) in document.ownedCreateSnapshots {
                guard let record = records.first(where: { $0.id == id && $0.scope == document.scope }),
                      document.isOwnedCreateSnapshot(snapshot, operation: record) else { throw LibraryStoreError.invalidManifest }
                try snapshot.validate()
            }
        }
        for record in records {
            try record.validate()
            let plannedSteps = record.steps
            guard let document = documents.first(where: { $0.scope == record.scope }),
                  record.base == nil || record.base?.scope == document.acknowledged?.scope,
                  (0..<record.confirmedSteps).allSatisfy({ step in record.attempts.filter { $0.step == step && $0.state == .confirmed }.count == 1 }),
                  record.attempts.allSatisfy({ $0.state != .confirmed || $0.step < record.confirmedSteps }),
                  record.attempts.allSatisfy({ attempt in
                      if case .create = attempt.request.command { return attempt.request.scope == record.scope }
                      return attempt.request.scope == document.acknowledged?.scope
                  }), record.attempts.allSatisfy({ attempt in
                      switch (plannedSteps[attempt.step], attempt.request.command) {
                      case (.create(let title, _), .create(let requested)): return title == requested
                      case (.append(let entries), .append(let id, let track)): return entries.count == 1 && entries.first?.id == id && entries.first?.track == track
                      case (.remove(let ids), .remove(let id)): return ids.count == 1 && document.occurrenceMappings[ids[0]] == id
                      case (.move(let ids, let anchor), .move(let id, let after)):
                          return ids.count == 1 && document.occurrenceMappings[ids[0]] == id && (anchor == nil ? after == nil : anchor.flatMap { document.occurrenceMappings[$0] } == after && after != nil)
                      case (.rename(let title), .rename(let requested)): return title == requested
                      case (.delete, .delete): return true
                      default: return false
                      }
                  }) else { throw LibraryStoreError.invalidManifest }
            if [.dispatching, .verifying, .uncertain].contains(record.status) {
                guard let attempt = record.attempts.last, attempt.step == record.confirmedSteps,
                      [.dispatching, .verifying, .uncertain].contains(attempt.state) else { throw LibraryStoreError.invalidManifest }
            }
        }
    }
}

extension PlaylistMutationDocument {
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let recoveryKeys: [CodingKeys] = [.revision, .recoveryHistory, .quarantinedOperationIDs, .recoveryVersion]
        let hasRecoverySchema = recoveryKeys.contains(where: values.contains)
        // A recognized future marker must win over any dependent malformed body.
        if hasRecoverySchema {
            recoveryVersion = try values.decode(Int.self, forKey: .recoveryVersion)
            guard recoveryVersion == 1 else { throw LibraryStoreError.unsupportedVersion }
            // Scan archive markers before decoding this document's body or any archive body.
            let headers = try values.decode([PlaylistRecoveryArchiveVersion].self, forKey: .recoveryHistory)
            guard headers.allSatisfy({ $0.version == 1 }) else { throw LibraryStoreError.unsupportedVersion }
        }
        scope = try values.decode(PlaylistMutationScope.self, forKey: .scope)
        acknowledged = try values.decodeIfPresent(PlaylistServerSnapshot.self, forKey: .acknowledged)
        projection = try values.decode(PlaylistMutationProjection.self, forKey: .projection)
        occurrenceMappings = try values.decode([UUID: String].self, forKey: .occurrenceMappings)
        conflictedCopy = try values.decodeIfPresent(PlaylistMutationProjection.self, forKey: .conflictedCopy)
        acknowledgedMissing = try values.decodeIfPresent(Bool.self, forKey: .acknowledgedMissing) ?? false
        ownedCreateSnapshots = try values.decodeIfPresent([UUID: PlaylistServerSnapshot].self, forKey: .ownedCreateSnapshots) ?? [:]
        if hasRecoverySchema {
            revision = try values.decode(UUID.self, forKey: .revision)
            do { recoveryHistory = try values.decode([PlaylistRecoveryArchive].self, forKey: .recoveryHistory) }
            catch PlaylistRecoveryError.unsupportedVersion { throw LibraryStoreError.unsupportedVersion }
            guard recoveryHistory.allSatisfy({ $0.version == 1 }) else { throw LibraryStoreError.unsupportedVersion }
            quarantinedOperationIDs = try values.decode([UUID].self, forKey: .quarantinedOperationIDs)
        }
    }

    func isOwnedCreateSnapshot(_ snapshot: PlaylistServerSnapshot, operation: PlaylistMutationRecord) -> Bool {
        guard case .create(let title, let entries) = operation.intent, operation.confirmedSteps > 0,
              let key = operation.attempts.first(where: { $0.step == 0 && $0.state == .confirmed })?.receipt?.createdPlaylistKey,
              snapshot.scope == .init(account: scope.account, server: scope.server, target: .playlist(key)),
              snapshot.title == title, !snapshot.isSmart, snapshot.canEdit else { return false }
        let owned = Array(entries.prefix(operation.confirmedSteps - 1))
        guard snapshot.entries.count == owned.count else { return false }
        return zip(snapshot.entries, owned).allSatisfy { remote, local in
            occurrenceMappings[local.id] == remote.id && remote.track.id == local.track.id
        }
    }
}

/// One atomic local read includes drafts, aliases, retained copies and the ordered scoped journal.
public struct RemotePlaylistState: Equatable, Sendable {
    public let documents: [PlaylistMutationDocument]
    public let records: [PlaylistMutationRecord]
}

private struct PlaylistRecoveryArchiveVersion: Decodable { let version: Int }

struct PlaylistRecoveryStoreAdmission: Sendable {
    let gate: PlaylistRecoveryAdmissionGate
    let capability: PlaylistRecoveryCapability
    let revision: UUID
}

extension LibraryStore {
    /// Lists canonical saved documents once; this local inventory is not live Plex verification.
    public func remotePlaylistState(account: String, server: String) throws -> RemotePlaylistState {
        try PlaylistMutationScope(account: account, server: server, target: .draft(UUID())).validate()
        return .init(documents: manifest.playlistMutationDocuments.filter { $0.scope.account == account && $0.scope.server == server },
                     records: manifest.remotePlaylistMutations.filter { $0.scope.account == account && $0.scope.server == server })
    }
    /// Restores remote pending content only for an exact account/server/playlist or mapped draft.
    public func playlistMutationDocument(_ scope: PlaylistMutationScope) -> PlaylistMutationDocument? {
        manifest.playlistMutationDocuments.first { $0.scope == scope || $0.acknowledged?.scope == scope }
    }

    /// Historical/applied and recoverable pending operations are explicitly scoped.
    public func remotePlaylistJournal(account: String, server: String) -> [PlaylistMutationRecord] {
        manifest.remotePlaylistMutations.filter { $0.scope.account == account && $0.scope.server == server }
    }

    /// Installs a complete remote base without implying that a cached playlist index is complete.
    public func installPlaylistMutationSnapshot(_ snapshot: PlaylistServerSnapshot) throws {
        try snapshot.validate(); try snapshot.entries.forEach { try Self.validateMetadata($0.track) }
        var next = manifest
        if let index = next.playlistMutationDocuments.firstIndex(where: { $0.scope == snapshot.scope || $0.acknowledged?.scope == snapshot.scope }) {
            guard !next.remotePlaylistMutations.contains(where: { $0.scope == next.playlistMutationDocuments[index].scope &&
                !next.playlistMutationDocuments[index].quarantinedOperationIDs.contains($0.id) && ![.applied, .cancelled].contains($0.status) }) else { throw PlaylistMutationError.busy }
            try refreshDocument(&next.playlistMutationDocuments[index], snapshot: snapshot)
            try reproject(&next, documentIndex: index)
        } else {
            var document = PlaylistMutationDocument(scope: snapshot.scope, acknowledged: nil,
                projection: .init(title: snapshot.title, entries: []), occurrenceMappings: [:], conflictedCopy: nil)
            try refreshDocument(&document, snapshot: snapshot)
            next.playlistMutationDocuments.append(document)
            try reproject(&next, documentIndex: next.playlistMutationDocuments.count - 1)
        }
        try commitPlaylistMutation(next)
    }

    /// Creates a persistent remote draft; this does not publish a device-local playlist journal.
    @discardableResult public func createRemotePlaylistDraft(account: String, server: String, title: String, tracks: [Track] = []) throws -> PlaylistMutationScope {
        let scope = PlaylistMutationScope(account: account, server: server, target: .draft(UUID()))
        let entries = tracks.map { PlaylistMutationOccurrence(track: $0) }
        let base = PlaylistMutationProjection(title: title, entries: [])
        let projection = PlaylistMutationProjection(title: title, entries: entries)
        try projection.validate(scope: scope); try tracks.forEach(Self.validateMetadata)
        let operation = PlaylistMutationRecord(scope: scope, base: nil, baseProjection: base, intent: .create(title: title, entries: entries))
        try operation.validate()
        var next = manifest
        next.playlistMutationDocuments.append(.init(scope: scope, acknowledged: nil, projection: projection, occurrenceMappings: [:], conflictedCopy: nil))
        next.remotePlaylistMutations.append(operation)
        try commitPlaylistMutation(next)
        return scope
    }

    /// Persists semantic intent and immediate projection in the same atomic commit.
    @discardableResult public func enqueuePlaylistMutation(_ scope: PlaylistMutationScope, intent: PlaylistMutationIntent) throws -> PlaylistMutationRecord {
        guard let index = documentIndex(scope, in: manifest) else { throw PlaylistMutationError.missingPlaylist }
        let document = manifest.playlistMutationDocuments[index]
        guard !document.acknowledgedMissing else { throw PlaylistMutationError.missingPlaylist }
        if let acknowledged = document.acknowledged, acknowledged.isSmart || !acknowledged.canEdit { throw PlaylistMutationError.readOnly }
        guard document.conflictedCopy == nil else { throw PlaylistMutationError.busy }
        let projection = try document.projection.applying(intent, scope: document.scope)
        try projection.entries.forEach { try Self.validateMetadata($0.track) }
        let operation = PlaylistMutationRecord(scope: document.scope, base: document.acknowledged, baseProjection: document.projection, intent: intent)
        try operation.validate()
        var next = manifest; next.playlistMutationDocuments[index].projection = projection
        next.remotePlaylistMutations.append(operation); try commitPlaylistMutation(next)
        return operation
    }

    /// Pending unsent undo cancels intent atomically. Uncertain undo waits for recovery.
    /// Acknowledged undo creates compensating edits; removed content receives new identities.
    @discardableResult public func undoPlaylistMutation(_ id: UUID) throws -> [UUID] {
        guard let index = manifest.remotePlaylistMutations.firstIndex(where: { $0.id == id }),
              let docIndex = documentIndex(manifest.remotePlaylistMutations[index].scope, in: manifest) else { throw PlaylistMutationError.missingPlaylist }
        let operation = manifest.remotePlaylistMutations[index]
        guard !manifest.playlistMutationDocuments[docIndex].quarantinedOperationIDs.contains(id) else {
            throw PlaylistRecoveryError.archivedChange
        }
        guard operation.compensationIDs.allSatisfy({ !manifest.playlistMutationDocuments[docIndex].quarantinedOperationIDs.contains($0) }) else {
            throw PlaylistRecoveryError.archivedChange
        }
        guard operation.compensationIDs.isEmpty else { return operation.compensationIDs }
        guard !manifest.remotePlaylistMutations.dropFirst(index + 1).contains(where: { $0.scope == operation.scope && $0.status != .cancelled &&
            !manifest.playlistMutationDocuments[docIndex].quarantinedOperationIDs.contains($0.id) }) else { throw PlaylistMutationError.busy }
        var next = manifest
        if [.pending, .retryable].contains(operation.status), operation.confirmedSteps == 0, operation.attempts.allSatisfy({ $0.state == .notSent }) {
            next.remotePlaylistMutations[index].status = .cancelled
            if case .create = operation.intent { next.playlistMutationDocuments[docIndex].projection.isDeleted = true }
            else { try reproject(&next, documentIndex: docIndex) }
            try commitPlaylistMutation(next); return []
        }
        if [.dispatching, .uncertain, .verifying].contains(operation.status) {
            next.remotePlaylistMutations[index].undoRequested = true
            try commitPlaylistMutation(next); return []
        }
        let effectiveIntent: PlaylistMutationIntent
        if [.pending, .retryable].contains(operation.status), operation.confirmedSteps > 0 {
            // The proven prefix remains acknowledged; cancel only its never-dispatched suffix.
            next.remotePlaylistMutations[index].status = .cancelled
            try reproject(&next, documentIndex: docIndex)
            switch operation.intent {
            case .append(let entries): effectiveIntent = .append(Array(entries.prefix(operation.confirmedSteps)))
            case .remove(let ids):
                effectiveIntent = .remove(Array(operation.baseProjection.entries.filter { ids.contains($0.id) }.map(\.id).prefix(operation.confirmedSteps)))
            case .move(let ids, let anchor):
                effectiveIntent = .move(Array(operation.baseProjection.entries.filter { ids.contains($0.id) }.map(\.id).prefix(operation.confirmedSteps)), after: anchor)
            case .create: effectiveIntent = operation.intent
            default: throw PlaylistMutationError.undoNeedsResolution
            }
        } else {
            guard operation.status == .applied else { throw PlaylistMutationError.undoNeedsResolution }
            effectiveIntent = operation.intent
        }
        let intents: [PlaylistMutationIntent]
        switch effectiveIntent {
        case .append(let entries):
            // Do not resurrect an occurrence another client removed after our append.
            let present = Set(next.playlistMutationDocuments[docIndex].projection.entries.map(\.id))
            let ids = entries.map(\.id).filter { present.contains($0) }
            intents = ids.isEmpty ? [] : [.remove(ids)]
        case .rename(let expectedTitle):
            guard next.playlistMutationDocuments[docIndex].acknowledged?.title == expectedTitle else {
                next.remotePlaylistMutations[index].issue = .undoNeedsResolution
                next.playlistMutationDocuments[docIndex].conflictedCopy = operation.baseProjection
                try commitPlaylistMutation(next); throw PlaylistMutationError.undoNeedsResolution
            }
            intents = [.rename(operation.baseProjection.title)]
        case .move(let ids, _):
            intents = operation.baseProjection.entries.enumerated().filter { ids.contains($0.element.id) }.map { offset, entry in
                .move([entry.id], after: offset == 0 ? nil : operation.baseProjection.entries[offset - 1].id)
            }
        case .remove(let ids):
            // Restored content gets new identities; a removed server occurrence is never reused.
            let removed = operation.baseProjection.entries.enumerated().filter { ids.contains($0.element.id) }
            let restored = removed.map { PlaylistMutationOccurrence(track: $0.element.track) }
            let replacements = Dictionary(uniqueKeysWithValues: zip(removed.map { $0.element.id }, restored.map(\.id)))
            intents = [.append(restored)] + zip(removed, restored).map { old, new in
                let anchor = old.offset == 0 ? nil : operation.baseProjection.entries[old.offset - 1].id
                return .move([new.id], after: anchor.map { replacements[$0] ?? $0 })
            }
        case .create:
            let document = next.playlistMutationDocuments[docIndex]
            guard let owned = document.ownedCreateSnapshots[operation.id], !document.acknowledgedMissing,
                  document.isOwnedCreateSnapshot(owned, operation: operation),
                  let current = document.acknowledged, try current.fingerprint() == owned.fingerprint() else {
                next.remotePlaylistMutations[index].issue = .undoNeedsResolution
                next.playlistMutationDocuments[docIndex].conflictedCopy = manifest.playlistMutationDocuments[docIndex].projection
                try commitPlaylistMutation(next); throw PlaylistMutationError.undoNeedsResolution
            }
            // Keep the captured owned baseline for the compensation's fresh-read precondition.
            intents = [.delete]
        default:
            // Missing/deleted occurrences cannot be restored by reusing a stale server ID.
            next.remotePlaylistMutations[index].issue = .undoNeedsResolution
            next.playlistMutationDocuments[docIndex].conflictedCopy = operation.baseProjection
            try commitPlaylistMutation(next); throw PlaylistMutationError.undoNeedsResolution
        }
        var projected = next.playlistMutationDocuments[docIndex].projection
        do {
            for intent in intents { projected = try projected.applying(intent, scope: operation.scope) }
        } catch {
            next.remotePlaylistMutations[index].issue = .undoNeedsResolution
            next.playlistMutationDocuments[docIndex].conflictedCopy = operation.baseProjection
            try commitPlaylistMutation(next); throw PlaylistMutationError.undoNeedsResolution
        }
        var ids: [UUID] = []
        for intent in intents {
            let document = next.playlistMutationDocuments[docIndex]
            let projection = try document.projection.applying(intent, scope: document.scope)
            let base = if case .create = effectiveIntent { document.ownedCreateSnapshots[operation.id] } else { document.acknowledged }
            let compensation = PlaylistMutationRecord(scope: document.scope, base: base, baseProjection: document.projection, intent: intent)
            next.remotePlaylistMutations.append(compensation); ids.append(compensation.id)
            next.playlistMutationDocuments[docIndex].projection = projection
        }
        next.remotePlaylistMutations[index].compensationIDs = ids
        next.remotePlaylistMutations[index].undoRequested = false
        try commitPlaylistMutation(next); return ids
    }

    func activatePlaylistMutationLease(_ lease: PlaylistMutationLease?) { playlistMutationLease = lease }
    func activatePlaylistMutationLease(_ lease: PlaylistMutationLease?, gate: PlaylistRecoveryAdmissionGate,
                                      capability: PlaylistRecoveryCapability) {
        _ = gate.install(capability) { playlistMutationLease = lease }
    }
    func checkPlaylistMutationLease(_ lease: PlaylistMutationLease, scope: PlaylistMutationScope) throws {
        guard playlistMutationLease == lease, lease.authorizes(scope) else { throw PlaylistMutationError.sessionChanged }
    }
    func playlistMutationHead(_ scope: PlaylistMutationScope) -> PlaylistMutationRecord? {
        guard let document = playlistMutationDocument(scope) else { return nil }
        return manifest.remotePlaylistMutations.first { $0.scope == document.scope && !document.quarantinedOperationIDs.contains($0.id) &&
            ![.applied, .cancelled].contains($0.status) }
    }
    func mutationRecord(_ id: UUID) -> PlaylistMutationRecord? { manifest.remotePlaylistMutations.first { $0.id == id } }

    func refreshPlaylistMutation(_ id: UUID, snapshot: PlaylistServerSnapshot, lease: PlaylistMutationLease) throws {
        guard let record = mutationRecord(id), let index = documentIndex(record.scope, in: manifest) else { throw PlaylistMutationError.missingPlaylist }
        try checkPlaylistMutationLease(lease, scope: record.scope)
        var next = manifest; try refreshDocument(&next.playlistMutationDocuments[index], snapshot: snapshot)
        try reproject(&next, documentIndex: index); try commitPlaylistMutation(next)
    }
    func beginPlaylistMutationAttempt(_ id: UUID, request: PlaylistMutationRequest, lease: PlaylistMutationLease) throws {
        guard let index = manifest.remotePlaylistMutations.firstIndex(where: { $0.id == id }),
              playlistMutationHead(manifest.remotePlaylistMutations[index].scope)?.id == id,
              [.pending, .retryable].contains(manifest.remotePlaylistMutations[index].status) else { throw PlaylistMutationError.busy }
        try checkPlaylistMutationLease(lease, scope: manifest.remotePlaylistMutations[index].scope)
        var next = manifest; let step = next.remotePlaylistMutations[index].confirmedSteps
        let baseline: PlaylistServerSnapshot?
        if let fingerprint = request.preDispatchFingerprint {
            guard let document = playlistMutationDocument(request.scope), let snapshot = document.acknowledged,
                  snapshot.scope == request.scope, try snapshot.fingerprint() == fingerprint else {
                throw PlaylistMutationError.invalidIntent
            }
            baseline = snapshot
        } else { baseline = nil }
        next.remotePlaylistMutations[index].attempts.append(.init(id: request.attemptID, step: step, request: request,
                                                                preDispatchSnapshot: baseline))
        next.remotePlaylistMutations[index].status = .dispatching; next.remotePlaylistMutations[index].issue = nil
        try commitPlaylistMutation(next)
    }
    func recordPlaylistMutationDelivery(_ id: UUID, delivery: PlaylistMutationDelivery) throws {
        guard let index = manifest.remotePlaylistMutations.firstIndex(where: { $0.id == id }),
              let attempt = manifest.remotePlaylistMutations[index].attempts.indices.last else { throw PlaylistMutationError.invalidIntent }
        var next = manifest
        switch delivery {
        case .notSent(let issue):
            next.remotePlaylistMutations[index].status = .retryable; next.remotePlaylistMutations[index].issue = issue
            next.remotePlaylistMutations[index].attempts[attempt].state = .notSent
        case .responded(let receipt):
            do {
                try receipt.validateAcknowledgement(for: next.remotePlaylistMutations[index].attempts[attempt].request)
                next.remotePlaylistMutations[index].status = .verifying
                next.remotePlaylistMutations[index].attempts[attempt].state = .verifying
                next.remotePlaylistMutations[index].attempts[attempt].receipt = receipt
            } catch {
                // A dispatched malformed acknowledgement is uncertainty, never a safe retry.
                next.remotePlaylistMutations[index].status = .uncertain
                next.remotePlaylistMutations[index].issue = .invalidResponse
                next.remotePlaylistMutations[index].attempts[attempt].state = .uncertain
                next.remotePlaylistMutations[index].attempts[attempt].receipt = nil
            }
        case .possiblyApplied:
            next.remotePlaylistMutations[index].status = .uncertain
            next.remotePlaylistMutations[index].attempts[attempt].state = .uncertain
        }
        try commitPlaylistMutation(next)
    }
    func markPlaylistMutationUncertain(_ id: UUID) throws {
        guard let index = manifest.remotePlaylistMutations.firstIndex(where: { $0.id == id }) else { return }
        var next = manifest
        next.remotePlaylistMutations[index].status = .uncertain
        if let attempt = next.remotePlaylistMutations[index].attempts.indices.last,
           next.remotePlaylistMutations[index].attempts[attempt].state != .confirmed {
            next.remotePlaylistMutations[index].attempts[attempt].state = .uncertain
        }
        try commitPlaylistMutation(next)
    }
    func retryPlaylistMutation(_ id: UUID, issue: PlaylistMutationIssue, lease: PlaylistMutationLease) throws {
        try setPlaylistMutationStatus(id, status: .retryable, issue: issue, lease: lease)
    }
    func failPlaylistMutation(_ id: UUID, issue: PlaylistMutationIssue, lease: PlaylistMutationLease) throws {
        try setPlaylistMutationStatus(id, status: .failed, issue: issue, lease: lease)
    }
    private func setPlaylistMutationStatus(_ id: UUID, status: PlaylistMutationStatus, issue: PlaylistMutationIssue, lease: PlaylistMutationLease) throws {
        guard let index = manifest.remotePlaylistMutations.firstIndex(where: { $0.id == id }) else { throw PlaylistMutationError.missingPlaylist }
        try checkPlaylistMutationLease(lease, scope: manifest.remotePlaylistMutations[index].scope)
        var next = manifest; next.remotePlaylistMutations[index].status = status; next.remotePlaylistMutations[index].issue = issue
        try commitPlaylistMutation(next)
    }
    func conflictPlaylistMutation(_ id: UUID, issue: PlaylistMutationIssue, snapshot: PlaylistServerSnapshot? = nil, lease: PlaylistMutationLease) throws {
        guard let index = manifest.remotePlaylistMutations.firstIndex(where: { $0.id == id }),
              let doc = documentIndex(manifest.remotePlaylistMutations[index].scope, in: manifest) else { throw PlaylistMutationError.missingPlaylist }
        try checkPlaylistMutationLease(lease, scope: manifest.remotePlaylistMutations[index].scope)
        var next = manifest
        next.remotePlaylistMutations[index].status = .conflicted; next.remotePlaylistMutations[index].issue = issue
        next.playlistMutationDocuments[doc].conflictedCopy = next.playlistMutationDocuments[doc].projection
        if let snapshot {
            try refreshDocument(&next.playlistMutationDocuments[doc], snapshot: snapshot)
        }
        try commitPlaylistMutation(next)
    }
    func confirmPlaylistMutationStep(_ id: UUID, snapshot: PlaylistServerSnapshot?, missing: Bool = false,
                                     mapping: [UUID: String] = [:], lease: PlaylistMutationLease,
                                     recoveryAdmission: PlaylistRecoveryStoreAdmission? = nil) throws {
        guard let index = manifest.remotePlaylistMutations.firstIndex(where: { $0.id == id }),
              let doc = documentIndex(manifest.remotePlaylistMutations[index].scope, in: manifest) else { throw PlaylistMutationError.missingPlaylist }
        try checkPlaylistMutationLease(lease, scope: manifest.remotePlaylistMutations[index].scope)
        let operation = manifest.remotePlaylistMutations[index]
        let recoveringConflict = recoveryAdmission != nil && operation.status == .conflicted &&
            operation.attempts.last.map { [.dispatching, .verifying, .uncertain].contains($0.state) } == true
        guard ([.dispatching, .verifying, .uncertain].contains(operation.status) || recoveringConflict),
              playlistMutationHead(operation.scope)?.id == id,
              manifest.remotePlaylistMutations[index].attempts.last?.step == manifest.remotePlaylistMutations[index].confirmedSteps else { throw PlaylistMutationError.busy }
        var next = manifest
        next.playlistMutationDocuments[doc].occurrenceMappings.merge(mapping) { _, new in new }
        next.remotePlaylistMutations[index].confirmedSteps += 1
        if let attempt = next.remotePlaylistMutations[index].attempts.indices.last {
            next.remotePlaylistMutations[index].attempts[attempt].state = .confirmed
        }
        let applied = next.remotePlaylistMutations[index].confirmedSteps == next.remotePlaylistMutations[index].steps.count
        next.remotePlaylistMutations[index].status = applied ? .applied : .pending
        next.remotePlaylistMutations[index].issue = nil
        if let snapshot { try refreshDocument(&next.playlistMutationDocuments[doc], snapshot: snapshot) }
        if case .create = next.remotePlaylistMutations[index].intent, let snapshot {
            let owned = next.playlistMutationDocuments[doc].isOwnedCreateSnapshot(snapshot, operation: next.remotePlaylistMutations[index])
            next.playlistMutationDocuments[doc].ownedCreateSnapshots[id] = owned ? snapshot : nil
        }
        if missing {
            next.playlistMutationDocuments[doc].acknowledgedMissing = true
            next.playlistMutationDocuments[doc].projection.isDeleted = true
        }
        else { try reproject(&next, documentIndex: doc) }
        try PlaylistMutationDocument.validate(documents: next.playlistMutationDocuments, records: next.remotePlaylistMutations)
        try commitPlaylistMutation(next, scope: operation.scope, admission: recoveryAdmission)
    }

    private func documentIndex(_ scope: PlaylistMutationScope, in value: StoreManifest) -> Int? {
        value.playlistMutationDocuments.firstIndex { $0.scope == scope || $0.acknowledged?.scope == scope }
    }
    private func refreshDocument(_ document: inout PlaylistMutationDocument, snapshot: PlaylistServerSnapshot) throws {
        try snapshot.validate(); try snapshot.entries.forEach { try Self.validateMetadata($0.track) }
        guard snapshot.scope.account.utf8.elementsEqual(document.scope.account.utf8),
              snapshot.scope.server.utf8.elementsEqual(document.scope.server.utf8),
              case let .playlist(key) = snapshot.scope.target else { throw PlaylistMutationError.invalidScope }
        for scope in [document.scope, document.acknowledged?.scope].compactMap({ $0 }) {
            if case let .playlist(previous) = scope.target, !previous.utf8.elementsEqual(key.utf8) {
                throw PlaylistMutationError.invalidScope
            }
        }
        // Swift equality can hide a changed provider path. Retire a displayed
        // review even if the rest of the document would compare equal at commit.
        if let prior = document.acknowledged, prior == snapshot,
           !zip(prior.entries, snapshot.entries).allSatisfy({ $0.track.matchesDisplayedTrack($1.track) }) {
            document.revision = UUID()
        }
        var known = [String: String](minimumCapacity: document.occurrenceMappings.count)
        for mapped in document.occurrenceMappings.values {
            guard known.updateValue(mapped, forKey: mapped) == nil else { throw PlaylistMutationError.invalidSnapshot }
        }
        for entry in snapshot.entries {
            guard entry.track.id.account.utf8.elementsEqual(snapshot.scope.account.utf8),
                  entry.track.id.server.utf8.elementsEqual(snapshot.scope.server.utf8) else {
                throw PlaylistMutationError.invalidSnapshot
            }
            if let previous = known[entry.id] {
                guard previous.utf8.elementsEqual(entry.id.utf8) else { throw PlaylistMutationError.invalidSnapshot }
            } else {
                document.occurrenceMappings[UUID()] = entry.id
            }
        }
        document.acknowledged = snapshot
        document.acknowledgedMissing = false
    }
    private func reproject(_ value: inout StoreManifest, documentIndex index: Int) throws {
        let document = value.playlistMutationDocuments[index]
        let reverse = Dictionary(uniqueKeysWithValues: document.occurrenceMappings.map { ($0.value, $0.key) })
        var projection = PlaylistMutationProjection(title: document.acknowledged?.title ?? document.projection.title,
            entries: document.acknowledged?.entries.map { .init(id: reverse[$0.id]!, serverID: $0.id, track: $0.track) } ?? [])
        for operation in value.remotePlaylistMutations where operation.scope == document.scope &&
            !document.quarantinedOperationIDs.contains(operation.id) && ![.applied, .cancelled].contains(operation.status) {
            for step in operation.steps.dropFirst(operation.confirmedSteps) {
                if case .create(let title, _) = step { projection = .init(title: title, entries: []) }
                else { projection = try projection.applying(step, scope: document.scope) }
            }
        }
        for entry in projection.entries.indices { projection.entries[entry].serverID = document.occurrenceMappings[projection.entries[entry].id] }
        value.playlistMutationDocuments[index].projection = projection
    }

    /// Rotates only changed playlist revisions. Late dispatch evidence keeps the generic commit semantics.
    private func commitPlaylistMutation(_ candidate: StoreManifest, scope: PlaylistMutationScope? = nil,
                                        admission: PlaylistRecoveryStoreAdmission? = nil) throws {
        var next = candidate
        for index in next.playlistMutationDocuments.indices {
            let document = next.playlistMutationDocuments[index]
            if let old = manifest.playlistMutationDocuments.first(where: { $0.scope == document.scope }) {
                let before = manifest.remotePlaylistMutations.filter { $0.scope == document.scope }
                let after = next.remotePlaylistMutations.filter { $0.scope == document.scope }
                if old.revision == document.revision, old != document || before != after {
                    next.playlistMutationDocuments[index].revision = UUID()
                }
            }
        }
        try PlaylistMutationDocument.validate(documents: next.playlistMutationDocuments, records: next.remotePlaylistMutations)
        if let admission {
            guard let scope else { throw PlaylistRecoveryError.invalidChoice }
            try admission.gate.admit(admission.capability) {
                try Task.checkCancellation()
                guard let lease = admission.capability.lease else { throw PlaylistRecoveryError.sessionChanged }
                try checkPlaylistMutationLease(lease, scope: scope)
                guard playlistMutationDocument(scope)?.revision == admission.revision else { throw PlaylistRecoveryError.staleReview }
            }
        }
        // No suspension/cancellation throw between admission and the one atomic writer.
        try commit(next)
    }

    func commitPlaylistRecovery(_ scope: PlaylistMutationScope, observed: PlaylistServerSnapshot,
                               mappings: [UUID: String], choice: PlaylistRecoveryChoice,
                               affectedOperationIDs: [UUID], admission: PlaylistRecoveryStoreAdmission) throws -> PlaylistRecoveryResolution {
        guard let index = documentIndex(scope, in: manifest) else { throw PlaylistMutationError.missingPlaylist }
        let document = manifest.playlistMutationDocuments[index]
        guard document.revision == admission.revision else { throw PlaylistRecoveryError.staleReview }
        try observed.validate()
        guard observed.canEdit, !observed.isSmart else { throw PlaylistMutationError.readOnly }
        let records = manifest.remotePlaylistMutations.filter { $0.scope == document.scope }
        let affected = recoveryAffectedIDs(document, records: records)
        guard affected == affectedOperationIDs else { throw PlaylistRecoveryError.staleReview }
        var next = manifest
        var refreshed = document
        // A reviewed mapping may add fresh UUIDs, but may never rename an existing occurrence.
        guard document.occurrenceMappings.allSatisfy({ mappings[$0.key] == $0.value }),
              Set(mappings.values).count == mappings.count,
              mappings.values.allSatisfy(PlaylistMutationScope.safeID) else { throw PlaylistRecoveryError.invalidChoice }
        refreshed.occurrenceMappings = mappings
        try refreshDocument(&refreshed, snapshot: observed)
        let reverse = Dictionary(uniqueKeysWithValues: refreshed.occurrenceMappings.map { ($0.value, $0.key) })
        let remote = PlaylistMutationProjection(title: observed.title, entries: observed.entries.map {
            .init(id: reverse[$0.id]!, serverID: $0.id, track: $0.track)
        })
        try choice.validate(scope: document.scope, remote: remote)
        let replacements: [PlaylistMutationIntent]
        let decision: PlaylistRecoveryArchive.Decision
        switch choice {
        case .usePlex: replacements = []; decision = .usePlex
        case .rebase(let intents):
            let unknownAppend = records.filter { affected.contains($0.id) }.contains { record in
                record.attempts.contains { attempt in
                    guard [.dispatching, .verifying, .uncertain].contains(attempt.state) else { return false }
                    if case .append = attempt.request.command { return true }; return false
                }
            }
            if unknownAppend, intents.contains(where: { if case .append = $0 { return true }; return false }) {
                throw PlaylistRecoveryError.ambiguousWrite
            }
            let historicalIDs = Set(document.occurrenceMappings.keys)
                .union(document.projection.entries.map(\.id))
                .union(document.conflictedCopy?.entries.map(\.id) ?? [])
                .union(records.flatMap { record -> [UUID] in
                    switch record.intent { case .append(let entries), .create(_, let entries): return entries.map(\.id); default: return [] }
                })
            guard intents.allSatisfy({ intent in
                if case .append(let entries) = intent { return entries.allSatisfy { !historicalIDs.contains($0.id) } }
                return true
            }) else { throw PlaylistRecoveryError.invalidChoice }
            replacements = intents; decision = .rebase
        }
        refreshed.quarantinedOperationIDs.append(contentsOf: affected.filter { !refreshed.quarantinedOperationIDs.contains($0) })
        refreshed.projection = remote; refreshed.conflictedCopy = nil
        var newIDs: [UUID] = []
        for intent in replacements {
            let operation = PlaylistMutationRecord(scope: document.scope, base: observed,
                                                  baseProjection: refreshed.projection, intent: intent)
            try operation.validate()
            refreshed.projection = try refreshed.projection.applying(intent, scope: document.scope)
            try refreshed.projection.entries.forEach { try Self.validateMetadata($0.track) }
            next.remotePlaylistMutations.append(operation); newIDs.append(operation.id)
        }
        let archive = PlaylistRecoveryArchive(scope: document.scope, revisionBefore: document.revision,
            acknowledged: document.acknowledged, projection: document.projection, conflictedCopy: document.conflictedCopy,
            occurrenceMappings: document.occurrenceMappings, ownedCreateSnapshots: document.ownedCreateSnapshots,
            records: records, affectedOperationIDs: affected, decision: decision, observed: observed,
            reviewOccurrenceMappings: refreshed.occurrenceMappings, replacementIntents: replacements, newOperationIDs: newIDs)
        try archive.validate()
        refreshed.recoveryHistory.append(archive)
        try checkRecoveryHistoryCapacity(refreshed)
        next.playlistMutationDocuments[index] = refreshed
        try commitPlaylistMutation(next, scope: document.scope, admission: admission)
        return .init(decisionID: archive.id, scope: document.scope,
                     revision: manifest.playlistMutationDocuments[index].revision, newOperationIDs: newIDs,
                     unknownArchivedOperationIDs: records.filter { affected.contains($0.id) && $0.hasUnresolvedPlaylistAttempt }.map(\.id))
    }

    func discardUnsentPlaylistChanges(_ scope: PlaylistMutationScope, operationIDs: [UUID],
                                     admission: PlaylistRecoveryStoreAdmission) throws -> PlaylistRecoveryResolution {
        guard let index = documentIndex(scope, in: manifest) else { throw PlaylistMutationError.missingPlaylist }
        let document = manifest.playlistMutationDocuments[index]
        guard document.revision == admission.revision else { throw PlaylistRecoveryError.staleReview }
        let records = manifest.remotePlaylistMutations.filter { $0.scope == document.scope }
        let active = records.filter { !document.quarantinedOperationIDs.contains($0.id) && ![.applied, .cancelled].contains($0.status) }
        guard !operationIDs.isEmpty, Set(operationIDs).count == operationIDs.count,
              let first = active.firstIndex(where: { operationIDs.contains($0.id) }),
              Set(active.dropFirst(first).map(\.id)) == Set(operationIDs),
              active.dropFirst(first).allSatisfy({ !$0.hasUnresolvedPlaylistAttempt &&
                  $0.attempts.allSatisfy { $0.state == .confirmed || ($0.state == .notSent && $0.receipt == nil) } }) else {
            throw PlaylistRecoveryError.invalidChoice
        }
        var affected = Set(operationIDs)
        expandRecoveryDependencies(&affected, records: records)
        let orderedAffected = records.filter { affected.contains($0.id) }.map(\.id)
        let archive = PlaylistRecoveryArchive(scope: document.scope, revisionBefore: document.revision,
            acknowledged: document.acknowledged, projection: document.projection, conflictedCopy: document.conflictedCopy,
            occurrenceMappings: document.occurrenceMappings, ownedCreateSnapshots: document.ownedCreateSnapshots,
            records: records, affectedOperationIDs: orderedAffected, decision: .discardUnsent, observed: nil)
        try archive.validate()
        var next = manifest
        for recordIndex in next.remotePlaylistMutations.indices where operationIDs.contains(next.remotePlaylistMutations[recordIndex].id) {
            next.remotePlaylistMutations[recordIndex].status = .cancelled
        }
        next.playlistMutationDocuments[index].recoveryHistory.append(archive)
        next.playlistMutationDocuments[index].quarantinedOperationIDs.append(contentsOf: orderedAffected.filter {
            !document.quarantinedOperationIDs.contains($0)
        })
        if !active.prefix(first).contains(where: { $0.status == .conflicted }) {
            next.playlistMutationDocuments[index].conflictedCopy = nil
        }
        try reproject(&next, documentIndex: index)
        if document.acknowledged == nil && active.prefix(first).isEmpty { next.playlistMutationDocuments[index].projection.isDeleted = true }
        try checkRecoveryHistoryCapacity(next.playlistMutationDocuments[index])
        try commitPlaylistMutation(next, scope: document.scope, admission: admission)
        return .init(decisionID: archive.id, scope: document.scope, revision: manifest.playlistMutationDocuments[index].revision,
                     newOperationIDs: [], unknownArchivedOperationIDs: [])
    }

    private func checkRecoveryHistoryCapacity(_ document: PlaylistMutationDocument) throws {
        guard document.recoveryHistory.count <= 128,
              try JSONEncoder().encode(document.recoveryHistory).count <= 8 * 1_024 * 1_024 else { throw PlaylistRecoveryError.historyFull }
    }
}

extension PlaylistMutationRecord {
    var hasUnresolvedPlaylistAttempt: Bool { attempts.contains { [.dispatching, .verifying, .uncertain].contains($0.state) } }
}

func recoveryAffectedIDs(_ document: PlaylistMutationDocument, records: [PlaylistMutationRecord]) -> [UUID] {
    var ids = Set(records.filter { !document.quarantinedOperationIDs.contains($0.id) && ![.applied, .cancelled].contains($0.status) }.map(\.id))
    expandRecoveryDependencies(&ids, records: records)
    return records.filter { ids.contains($0.id) && !document.quarantinedOperationIDs.contains($0.id) }.map(\.id)
}

private func expandRecoveryDependencies(_ ids: inout Set<UUID>, records: [PlaylistMutationRecord]) {
    var changed = true
    while changed {
        let before = ids
        for record in records where ids.contains(record.id) || !ids.isDisjoint(with: record.compensationIDs) {
            ids.insert(record.id); ids.formUnion(record.compensationIDs)
        }
        changed = ids != before
    }
}
