import Foundation

/// Local recovery failures never imply that an earlier remote request did not apply.
public enum PlaylistRecoveryError: Error, Equatable, Sendable {
    case staleReview, sessionChanged, invalidChoice, unknownCreate, archivedChange
    case ambiguousWrite, historyFull, unsupportedVersion
    case unavailable(PlaylistMutationIssue)
}

/// A resolution changes local state; reviewed new intents synchronize separately.
public enum PlaylistRecoveryChoice: Equatable, Sendable {
    case usePlex
    case rebase([PlaylistMutationIntent])

    /// Bounds an explicit new edit plan without replacing the whole remote playlist.
    public func validate(scope: PlaylistMutationScope, remote: PlaylistMutationProjection) throws {
        try remote.validate(scope: scope)
        guard !remote.isDeleted else { throw PlaylistRecoveryError.invalidChoice }
        guard case .rebase(let intents) = self else { return }
        guard !intents.isEmpty, intents.count <= 128 else { throw PlaylistRecoveryError.invalidChoice }
        var projection = remote, steps = 0
        for intent in intents {
            let count: Int
            switch intent {
            case .create: throw PlaylistRecoveryError.invalidChoice
            case .append(let entries): count = entries.count
            case .remove(let ids), .move(let ids, _): count = ids.count
            case .rename: count = 1
            case .delete:
                guard intents.count == 1 else { throw PlaylistRecoveryError.invalidChoice }
                count = 1
            }
            guard count <= 128 - steps else { throw PlaylistRecoveryError.invalidChoice }
            steps += count
            projection = try projection.applying(intent, scope: scope)
        }
    }
}

/// Current observed choices; a missing capability is not a fake disabled retry action.
public enum PlaylistRecoveryAction: String, Equatable, Sendable {
    case usePlex, rebase
}

/// A credential-free preview. Only its producer's live, private ticket can authorize resolution.
public struct PlaylistRecoveryReview: Equatable, Sendable {
    public let id: UUID
    public let scope: PlaylistMutationScope
    public let expectedRevision: UUID
    public let remoteFingerprint: String
    public let remote: PlaylistMutationProjection
    public let local: PlaylistMutationProjection
    public let conflictedCopy: PlaylistMutationProjection?
    public let affectedOperationIDs: [UUID]
    public let unknownOperationIDs: [UUID]
    public let availableActions: [PlaylistRecoveryAction]

    public init(id: UUID, scope: PlaylistMutationScope, expectedRevision: UUID, remoteFingerprint: String,
                remote: PlaylistMutationProjection, local: PlaylistMutationProjection,
                conflictedCopy: PlaylistMutationProjection?, affectedOperationIDs: [UUID],
                unknownOperationIDs: [UUID], availableActions: [PlaylistRecoveryAction]) {
        self.id = id; self.scope = scope; self.expectedRevision = expectedRevision
        self.remoteFingerprint = remoteFingerprint; self.remote = remote; self.local = local
        self.conflictedCopy = conflictedCopy; self.affectedOperationIDs = affectedOperationIDs
        self.unknownOperationIDs = unknownOperationIDs; self.availableActions = availableActions
    }
}

/// Readback can confirm one chosen step, but this command never sends a mutation or compensation.
public enum PlaylistOutcomeCheck: Equatable, Sendable {
    case nothingToCheck
    case confirmed(operationID: UUID, remainingSteps: Int)
    case stillUnknown(operationID: UUID, issue: PlaylistMutationIssue?)
    case unavailable(PlaylistMutationIssue)
}

/// Durable local success remains accepted even if its presentation context retires after admission.
public struct PlaylistRecoveryResolution: Equatable, Sendable {
    public let decisionID: UUID
    public let scope: PlaylistMutationScope
    public let revision: UUID
    public let newOperationIDs: [UUID]
    public let unknownArchivedOperationIDs: [UUID]

    public init(decisionID: UUID, scope: PlaylistMutationScope, revision: UUID,
                newOperationIDs: [UUID], unknownArchivedOperationIDs: [UUID]) {
        self.decisionID = decisionID; self.scope = scope; self.revision = revision
        self.newOperationIDs = newOperationIDs; self.unknownArchivedOperationIDs = unknownArchivedOperationIDs
    }
}

/// Retained intent and dispatch evidence are separate from the active optimistic projection.
public struct PlaylistRecoveryArchive: Codable, Equatable, Sendable {
    public enum Decision: String, Codable, Sendable { case usePlex, rebase, discardUnsent }

    public let version: Int
    public let id: UUID
    public let scope: PlaylistMutationScope
    public let revisionBefore: UUID
    public let acknowledged: PlaylistServerSnapshot?
    public let projection: PlaylistMutationProjection
    public let conflictedCopy: PlaylistMutationProjection?
    public let occurrenceMappings: [UUID: String]
    public let ownedCreateSnapshots: [UUID: PlaylistServerSnapshot]
    public let records: [PlaylistMutationRecord]
    public let affectedOperationIDs: [UUID]
    public let decision: Decision
    public let observed: PlaylistServerSnapshot?
    public let reviewOccurrenceMappings: [UUID: String]
    public let replacementIntents: [PlaylistMutationIntent]
    public let newOperationIDs: [UUID]

    public init(id: UUID = UUID(), scope: PlaylistMutationScope, revisionBefore: UUID,
                acknowledged: PlaylistServerSnapshot?, projection: PlaylistMutationProjection,
                conflictedCopy: PlaylistMutationProjection?, occurrenceMappings: [UUID: String],
                ownedCreateSnapshots: [UUID: PlaylistServerSnapshot], records: [PlaylistMutationRecord],
                affectedOperationIDs: [UUID], decision: Decision, observed: PlaylistServerSnapshot?,
                reviewOccurrenceMappings: [UUID: String] = [:],
                replacementIntents: [PlaylistMutationIntent] = [], newOperationIDs: [UUID] = []) {
        version = 1; self.id = id; self.scope = scope; self.revisionBefore = revisionBefore
        self.acknowledged = acknowledged; self.projection = projection; self.conflictedCopy = conflictedCopy
        self.occurrenceMappings = occurrenceMappings; self.ownedCreateSnapshots = ownedCreateSnapshots
        self.records = records; self.affectedOperationIDs = affectedOperationIDs; self.decision = decision
        self.observed = observed; self.reviewOccurrenceMappings = reviewOccurrenceMappings
        self.replacementIntents = replacementIntents; self.newOperationIDs = newOperationIDs
    }

    private enum CodingKeys: String, CodingKey {
        case version, id, scope, revisionBefore, acknowledged, projection, conflictedCopy, occurrenceMappings
        case ownedCreateSnapshots, records, affectedOperationIDs, decision, observed, reviewOccurrenceMappings
        case replacementIntents, newOperationIDs
    }

    /// Future archives stay untouched even when their dependent schema is unknown or malformed.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        guard version == 1 else { throw PlaylistRecoveryError.unsupportedVersion }
        id = try values.decode(UUID.self, forKey: .id)
        scope = try values.decode(PlaylistMutationScope.self, forKey: .scope)
        revisionBefore = try values.decode(UUID.self, forKey: .revisionBefore)
        acknowledged = try values.decodeIfPresent(PlaylistServerSnapshot.self, forKey: .acknowledged)
        projection = try values.decode(PlaylistMutationProjection.self, forKey: .projection)
        conflictedCopy = try values.decodeIfPresent(PlaylistMutationProjection.self, forKey: .conflictedCopy)
        occurrenceMappings = try values.decode([UUID: String].self, forKey: .occurrenceMappings)
        ownedCreateSnapshots = try values.decode([UUID: PlaylistServerSnapshot].self, forKey: .ownedCreateSnapshots)
        records = try values.decode([PlaylistMutationRecord].self, forKey: .records)
        affectedOperationIDs = try values.decode([UUID].self, forKey: .affectedOperationIDs)
        decision = try values.decode(Decision.self, forKey: .decision)
        observed = try values.decodeIfPresent(PlaylistServerSnapshot.self, forKey: .observed)
        reviewOccurrenceMappings = try values.decode([UUID: String].self, forKey: .reviewOccurrenceMappings)
        replacementIntents = try values.decode([PlaylistMutationIntent].self, forKey: .replacementIntents)
        newOperationIDs = try values.decode([UUID].self, forKey: .newOperationIDs)
    }

    /// Reject malformed or future history instead of silently removing its replay barrier.
    public func validate() throws {
        guard version == 1 else { throw PlaylistRecoveryError.unsupportedVersion }
        try scope.validate(); try projection.validate(scope: scope); try conflictedCopy?.validate(scope: scope)
        guard Set(records.map(\.id)).count == records.count,
              Set(affectedOperationIDs).count == affectedOperationIDs.count,
              Set(affectedOperationIDs).isSubset(of: Set(records.map(\.id))),
              Set(newOperationIDs).count == newOperationIDs.count,
              Set(newOperationIDs).isDisjoint(with: Set(records.map(\.id))),
              Set(occurrenceMappings.values).count == occurrenceMappings.count,
              occurrenceMappings.values.allSatisfy(PlaylistMutationScope.safeID),
              projection.entries.allSatisfy({ $0.serverID == occurrenceMappings[$0.id] }),
              records.allSatisfy({ $0.scope == scope }) else { throw PlaylistRecoveryError.invalidChoice }
        try records.forEach { try $0.validate() }
        for snapshot in [acknowledged, observed].compactMap({ $0 }) + Array(ownedCreateSnapshots.values) {
            try snapshot.validate()
            guard snapshot.scope.account == scope.account, snapshot.scope.server == scope.server,
                  permitsRemoteTarget(snapshot.scope.target) else { throw PlaylistRecoveryError.invalidChoice }
        }
        guard acknowledged?.entries.allSatisfy({ occurrenceMappings.values.contains($0.id) }) ?? true,
              ownedCreateSnapshots.allSatisfy({ id, snapshot in
                  records.contains { record in
                      guard record.id == id, case .create = record.intent, record.confirmedSteps > 0,
                            let receipt = record.attempts.first(where: { $0.step == 0 && $0.state == .confirmed })?.receipt,
                            let key = receipt.createdPlaylistKey else { return false }
                      return snapshot.scope.target == .playlist(key)
                  }
              }) else {
            throw PlaylistRecoveryError.invalidChoice
        }
        guard Set(reviewOccurrenceMappings.values).count == reviewOccurrenceMappings.count,
              reviewOccurrenceMappings.values.allSatisfy(PlaylistMutationScope.safeID),
              observed?.entries.allSatisfy({ reviewOccurrenceMappings.values.contains($0.id) }) ?? true else {
            throw PlaylistRecoveryError.invalidChoice
        }
        switch decision {
        case .usePlex:
            guard let observed, observed.canEdit, !observed.isSmart,
                  replacementIntents.isEmpty, newOperationIDs.isEmpty else { throw PlaylistRecoveryError.invalidChoice }
        case .rebase:
            guard let observed, observed.canEdit, !observed.isSmart,
                  replacementIntents.count == newOperationIDs.count else { throw PlaylistRecoveryError.invalidChoice }
            let reverse = Dictionary(uniqueKeysWithValues: reviewOccurrenceMappings.map { ($0.value, $0.key) })
            let remote = PlaylistMutationProjection(title: observed.title, entries: observed.entries.map {
                .init(id: reverse[$0.id]!, serverID: $0.id, track: $0.track)
            })
            guard !replacementIntents.isEmpty, replacementIntents.count <= 128,
                  newOperationIDs.count <= 128 else { throw PlaylistRecoveryError.invalidChoice }
            try PlaylistRecoveryChoice.rebase(replacementIntents).validate(scope: scope, remote: remote)
        case .discardUnsent:
            guard observed == nil, reviewOccurrenceMappings.isEmpty, replacementIntents.isEmpty, newOperationIDs.isEmpty,
                  !affectedOperationIDs.isEmpty,
                  records.filter({ affectedOperationIDs.contains($0.id) }).allSatisfy({ record in
                      record.attempts.allSatisfy { $0.state == .confirmed || $0.state == .notSent }
                  }) else { throw PlaylistRecoveryError.invalidChoice }
        }
    }
    private func permitsRemoteTarget(_ target: PlaylistMutationScope.Target) -> Bool {
        if case .draft = scope.target { return true }
        return scope.target == target
    }
}
