import Foundation
import RevAMPedDomain
import Synchronization

/// One process-shared dispatcher uses the durable store and the adapter's existing authorization.
/// No platform should construct a second remote playlist authority.
public actor PlaylistSyncCoordinator {
    private let store: LibraryStore
    private let gateway: any PlaylistMutationGateway
    private var lease: PlaylistMutationLease?
    private var running: Set<PlaylistMutationScope> = []
    private let recoveryGate = PlaylistRecoveryAdmissionGate()
    private var recoveryTickets: [UUID: RecoveryTicket] = [:]

    private struct RecoveryTicket: Sendable {
        let capability: PlaylistRecoveryCapability
        let review: PlaylistRecoveryReview
        let snapshot: PlaylistServerSnapshot
        let mappings: [UUID: String]
    }

    public init(store: LibraryStore, gateway: any PlaylistMutationGateway) {
        self.store = store; self.gateway = gateway
    }

    /// The active selected-person/server lease is ephemeral; switching never removes old intent.
    public func activate(_ lease: PlaylistMutationLease?) async {
        let capability = recoveryGate.begin(lease)
        self.lease = lease
        recoveryTickets.removeAll()
        await store.activatePlaylistMutationLease(lease, gate: recoveryGate, capability: capability)
        // An older activation cannot republish itself after a newer Store installation.
        guard recoveryGate.isCurrent(capability) else { return }
    }

    /// Call with synchronous gateway retirement before awaiting native profile/server teardown.
    public nonisolated func retireRecoveryAdmission() { recoveryGate.retire() }

    /// Observes at most the chosen unresolved head. It sends no mutation, suffix or compensation.
    public func checkOutcome(_ scope: PlaylistMutationScope, operationID: UUID? = nil) async throws -> PlaylistOutcomeCheck {
        let capability = try recoveryGate.capture(scope)
        let (document, records) = try await recoveryState(scope, capability: capability)
        guard running.insert(document.scope).inserted else { throw PlaylistMutationError.busy }
        defer { running.remove(document.scope) }
        guard let operation = records.first(where: { !document.quarantinedOperationIDs.contains($0.id) &&
            ![.applied, .cancelled].contains($0.status) }) else { return .nothingToCheck }
        guard operationID == nil || operationID == operation.id else { throw PlaylistRecoveryError.invalidChoice }
        guard operation.hasUnresolvedPlaylistAttempt, let attempt = operation.attempts.last,
              attempt.step == operation.confirmedSteps else { return .nothingToCheck }
        let target = try recoveryTarget(document, records: records)
        let result = try await recoveryRead(target, capability: capability)
        let (latest, latestRecords) = try await recoveryState(document.scope, capability: capability)
        guard latest.revision == document.revision, latestRecords.first(where: { $0.id == operation.id }) == operation else {
            throw PlaylistRecoveryError.staleReview
        }
        let missing: Bool
        switch result {
        case .missing: missing = true
        case .notVisible:
            if case .delete = attempt.request.command, let receipt = attempt.receipt,
               case .delete = receipt.acknowledgement,
               let baseline = attempt.preDispatchSnapshot, let acknowledged = latest.acknowledged,
               let fingerprint = attempt.request.preDispatchFingerprint,
               (try? baseline.fingerprint()) == fingerprint, (try? acknowledged.fingerprint()) == fingerprint,
               (try? receipt.validateAcknowledgement(for: attempt.request)) != nil { missing = true }
            else { return .stillUnknown(operationID: operation.id, issue: .unavailable) }
        case .unavailable(let issue): return .unavailable(issue)
        case .snapshot: missing = false
        }
        let snapshot: PlaylistServerSnapshot?
        let mapping: [UUID: String]
        if missing {
            guard case .delete = attempt.request.command else {
                return .stillUnknown(operationID: operation.id, issue: .missingPlaylist)
            }
            snapshot = nil; mapping = [:]
        } else {
            guard case .snapshot(let observed) = result else { throw PlaylistRecoveryError.invalidChoice }
            do {
                try observed.validate()
                guard observed.scope == target else { return .unavailable(.invalidResponse) }
                guard observed.canEdit, !observed.isSmart else { return .unavailable(.readOnly) }
                mapping = try validateEffect(attempt, snapshot: observed, document: latest)
                snapshot = observed
            } catch {
                return .stillUnknown(operationID: operation.id, issue: .ambiguousApplication)
            }
        }
        try recoveryGate.check(capability)
        guard let active = capability.lease else { throw PlaylistRecoveryError.sessionChanged }
        try await store.confirmPlaylistMutationStep(operation.id, snapshot: snapshot, missing: missing, mapping: mapping, lease: active,
            recoveryAdmission: .init(gate: recoveryGate, capability: capability, revision: document.revision))
        // Confirmation was locally admitted. Return its receipt even if the presentation context retired meanwhile.
        return .confirmed(operationID: operation.id, remainingSteps: operation.steps.count - operation.confirmedSteps - 1)
    }

    /// Produces a fresh same-scope comparison; its ticket is valid only in this installed activation.
    public func prepareRecovery(_ scope: PlaylistMutationScope, expectedRevision: UUID) async throws -> PlaylistRecoveryReview {
        let capability = try recoveryGate.capture(scope)
        let (document, records) = try await recoveryState(scope, capability: capability)
        guard document.revision == expectedRevision else { throw PlaylistRecoveryError.staleReview }
        guard running.insert(document.scope).inserted else { throw PlaylistMutationError.busy }
        defer { running.remove(document.scope) }
        let target = try recoveryTarget(document, records: records)
        let observed = try recoverySnapshot(try await recoveryRead(target, capability: capability), target: target)
        let (latest, latestRecords) = try await recoveryState(document.scope, capability: capability)
        guard latest.revision == document.revision, latestRecords == records else { throw PlaylistRecoveryError.staleReview }
        var mappings = document.occurrenceMappings
        for entry in observed.entries where !mappings.values.contains(entry.id) { mappings[UUID()] = entry.id }
        let reverse = Dictionary(uniqueKeysWithValues: mappings.map { ($0.value, $0.key) })
        let remote = PlaylistMutationProjection(title: observed.title, entries: observed.entries.map {
            .init(id: reverse[$0.id]!, serverID: $0.id, track: $0.track)
        })
        try remote.validate(scope: document.scope)
        let affected = recoveryAffectedIDs(document, records: records)
        let review = PlaylistRecoveryReview(id: UUID(), scope: document.scope, expectedRevision: document.revision,
            remoteFingerprint: try observed.fingerprint(), remote: remote, local: document.projection,
            conflictedCopy: document.conflictedCopy, affectedOperationIDs: affected,
            unknownOperationIDs: records.filter { affected.contains($0.id) && $0.hasUnresolvedPlaylistAttempt }.map(\.id),
            availableActions: [.usePlex, .rebase])
        try recoveryGate.admit(capability) {
            // Publication shares retirement's linearization boundary. Eviction cannot erase durable history.
            if recoveryTickets.count >= 16 { recoveryTickets.removeAll() }
            recoveryTickets[review.id] = .init(capability: capability, review: review, snapshot: observed, mappings: mappings)
        }
        return review
    }

    /// Reobserves the reviewed remote version and atomically archives old intent plus a local resolution.
    /// This method sends no HTTP mutation; admitted success survives later context retirement.
    public func resolveRecovery(ticketID: UUID, choice: PlaylistRecoveryChoice) async throws -> PlaylistRecoveryResolution {
        guard let ticket = recoveryTickets[ticketID] else { throw PlaylistRecoveryError.staleReview }
        let capability = ticket.capability
        try recoveryGate.check(capability)
        guard running.insert(ticket.review.scope).inserted else { throw PlaylistMutationError.busy }
        defer { running.remove(ticket.review.scope) }
        recoveryTickets[ticketID] = nil
        let observed = try recoverySnapshot(try await recoveryRead(ticket.snapshot.scope, capability: capability), target: ticket.snapshot.scope)
        guard try observed.fingerprint() == ticket.review.remoteFingerprint else { throw PlaylistRecoveryError.staleReview }
        try choice.validate(scope: ticket.review.scope, remote: ticket.review.remote)
        try recoveryGate.check(capability)
        return try await store.commitPlaylistRecovery(ticket.review.scope, observed: observed, mappings: ticket.mappings,
            choice: choice, affectedOperationIDs: ticket.review.affectedOperationIDs,
            admission: .init(gate: recoveryGate, capability: capability, revision: ticket.review.expectedRevision))
    }

    /// Stops only a reviewed never-dispatched suffix without making a claim about current remote content.
    public func discardUnsentPlaylistChanges(_ scope: PlaylistMutationScope, operationIDs: [UUID],
                                            expectedRevision: UUID) async throws -> PlaylistRecoveryResolution {
        let capability = try recoveryGate.capture(scope)
        let (document, _) = try await recoveryState(scope, capability: capability)
        guard document.revision == expectedRevision else { throw PlaylistRecoveryError.staleReview }
        guard running.insert(document.scope).inserted else { throw PlaylistMutationError.busy }
        defer { running.remove(document.scope) }
        try recoveryGate.check(capability)
        return try await store.discardUnsentPlaylistChanges(document.scope, operationIDs: operationIDs,
            admission: .init(gate: recoveryGate, capability: capability, revision: expectedRevision))
    }

    private func recoveryState(_ scope: PlaylistMutationScope, capability: PlaylistRecoveryCapability) async throws
        -> (PlaylistMutationDocument, [PlaylistMutationRecord]) {
        try recoveryGate.check(capability)
        let state = try await store.remotePlaylistState(account: scope.account, server: scope.server)
        try recoveryGate.check(capability)
        guard let document = state.documents.first(where: { $0.scope == scope || $0.acknowledged?.scope == scope }) else {
            throw PlaylistMutationError.missingPlaylist
        }
        return (document, state.records.filter { $0.scope == document.scope })
    }

    private func recoveryTarget(_ document: PlaylistMutationDocument, records: [PlaylistMutationRecord]) throws -> PlaylistMutationScope {
        if let acknowledged = document.acknowledged { return acknowledged.scope }
        if case .playlist = document.scope.target { return document.scope }
        for record in records where !document.quarantinedOperationIDs.contains(record.id) {
            for attempt in record.attempts {
                if case .create = attempt.request.command, let key = attempt.receipt?.createdPlaylistKey,
                   PlaylistMutationScope.safeID(key) {
                    return .init(account: document.scope.account, server: document.scope.server, target: .playlist(key))
                }
            }
        }
        throw PlaylistRecoveryError.unknownCreate
    }

    private func recoveryRead(_ scope: PlaylistMutationScope, capability: PlaylistRecoveryCapability) async throws -> PlaylistMutationRead {
        try recoveryGate.check(capability)
        guard let active = capability.lease else { throw PlaylistRecoveryError.sessionChanged }
        let result: PlaylistMutationRead
        do { result = try await gateway.read(scope, lease: active) }
        catch is CancellationError { throw CancellationError() }
        catch { result = .unavailable(.unavailable) }
        try recoveryGate.check(capability)
        return result
    }

    private func recoverySnapshot(_ read: PlaylistMutationRead, target: PlaylistMutationScope) throws -> PlaylistServerSnapshot {
        guard case .snapshot(let snapshot) = read else {
            if case .unavailable(let issue) = read { throw PlaylistRecoveryError.unavailable(issue) }
            throw PlaylistRecoveryError.unavailable(.missingPlaylist)
        }
        try snapshot.validate()
        guard snapshot.scope == target else { throw PlaylistMutationError.invalidScope }
        guard snapshot.canEdit, !snapshot.isSmart else { throw PlaylistRecoveryError.unavailable(.readOnly) }
        return snapshot
    }

    /// Runs a bounded series for one canonical playlist; uncertain work is read back before dispatch.
    public func synchronize(_ scope: PlaylistMutationScope, maximumSteps: Int = 32) async throws {
        guard (1...128).contains(maximumSteps), let active = lease, active.authorizes(scope),
              let document = await store.playlistMutationDocument(scope) else { throw PlaylistMutationError.invalidScope }
        let canonical = document.scope
        guard running.insert(canonical).inserted else { throw PlaylistMutationError.busy }
        defer { running.remove(canonical) }
        for _ in 0..<maximumSteps {
            try check(active)
            guard let operation = await store.playlistMutationHead(canonical) else { return }
            try operation.validate()
            guard ![.conflicted, .failed].contains(operation.status) else { return }
            if [.dispatching, .uncertain, .verifying].contains(operation.status) {
                try await recover(operation, active: active)
                if let updated = await store.mutationRecord(operation.id), ![.pending, .applied, .cancelled].contains(updated.status) { return }
                continue
            }
            let steps = operation.steps
            guard steps.indices.contains(operation.confirmedSteps) else { throw PlaylistMutationError.invalidIntent }
            let step = steps[operation.confirmedSteps]
            let current: PlaylistServerSnapshot?
            if case .create = step { current = nil }
            else {
                let target = await readScope(operation)
                let read = try await read(target, active: active, operation: operation)
                try check(active)
                guard case .snapshot(let snapshot) = read else {
                    try await handleReadFailure(read, operation: operation, active: active)
                    return
                }
                do {
                    try snapshot.validate()
                    guard snapshot.scope == target else { throw PlaylistMutationError.invalidScope }
                    if snapshot.isSmart || !snapshot.canEdit {
                        try await store.conflictPlaylistMutation(operation.id, issue: .readOnly, snapshot: snapshot, lease: active)
                        return
                    }
                    if case .rename(let title) = step, snapshot.title != operation.baseProjection.title && snapshot.title != title {
                        try await store.conflictPlaylistMutation(operation.id, issue: .externalChange, snapshot: snapshot, lease: active)
                        return
                    }
                    if case .delete = step, let base = operation.base, try base.fingerprint() != snapshot.fingerprint() {
                        try await store.conflictPlaylistMutation(operation.id, issue: .externalChange, snapshot: snapshot, lease: active)
                        return
                    }
                    try await store.refreshPlaylistMutation(operation.id, snapshot: snapshot, lease: active)
                    current = snapshot
                } catch let error as PlaylistMutationError {
                    if error == .sessionChanged { throw CancellationError() }
                    try await store.conflictPlaylistMutation(operation.id, issue: error == .missingOccurrence ? .missingOccurrence : .invalidResponse, snapshot: error == .missingOccurrence ? snapshot : nil, lease: active)
                    return
                }
            }
            try check(active)
            guard let updatedDocument = await store.playlistMutationDocument(canonical) else { throw PlaylistMutationError.missingPlaylist }
            let command: PlaylistMutationRequest.Command
            do { command = try self.command(step, document: updatedDocument, current: current) }
            catch {
                try await store.conflictPlaylistMutation(operation.id, issue: .missingOccurrence, lease: active)
                return
            }
            let attempts = operation.attempts.filter { $0.step == operation.confirmedSteps }
            if attempts.count >= 3 {
                try await store.failPlaylistMutation(operation.id, issue: .unavailable, lease: active)
                return
            }
            let request = PlaylistMutationRequest(scope: current?.scope ?? canonical, operationID: operation.id, attemptID: UUID(),
                                                  command: command, preDispatchFingerprint: try current?.fingerprint())
            try await store.beginPlaylistMutationAttempt(operation.id, request: request, lease: active)
            // The adapter must enforce this same lease at its final authorization/dispatch boundary.
            try check(active)
            let delivery: PlaylistMutationDelivery
            do { delivery = try await gateway.send(request, lease: active) }
            catch { delivery = .possiblyApplied }
            try await store.recordPlaylistMutationDelivery(operation.id, delivery: delivery)
            if lease != active || Task.isCancelled {
                try await store.markPlaylistMutationUncertain(operation.id)
                throw CancellationError()
            }
            if case .notSent(let issue) = delivery {
                if [.readOnly, .missingPlaylist].contains(issue) {
                    try await store.conflictPlaylistMutation(operation.id, issue: issue, lease: active)
                }
                return
            }
            guard let dispatched = await store.mutationRecord(operation.id) else { throw PlaylistMutationError.invalidIntent }
            try await recover(dispatched, active: active)
            guard let recovered = await store.mutationRecord(operation.id), [.pending, .applied, .cancelled].contains(recovered.status) else { return }
        }
    }

    private func check(_ active: PlaylistMutationLease) throws {
        try Task.checkCancellation()
        guard lease == active else { throw CancellationError() }
    }

    private func readScope(_ operation: PlaylistMutationRecord) async -> PlaylistMutationScope {
        if let document = await store.playlistMutationDocument(operation.scope), let snapshot = document.acknowledged { return snapshot.scope }
        if let key = operation.attempts.last?.receipt?.createdPlaylistKey, PlaylistMutationScope.safeID(key) {
            return .init(account: operation.scope.account, server: operation.scope.server, target: .playlist(key))
        }
        return operation.scope
    }

    private func read(_ scope: PlaylistMutationScope, active: PlaylistMutationLease, operation: PlaylistMutationRecord) async throws -> PlaylistMutationRead {
        try check(active)
        let result: PlaylistMutationRead
        do { result = try await gateway.read(scope, lease: active) }
        catch { result = .unavailable(.unavailable) }
        try check(active)
        return result
    }

    private func handleReadFailure(_ read: PlaylistMutationRead, operation: PlaylistMutationRecord, active: PlaylistMutationLease) async throws {
        switch read {
        case .missing:
            let issue: PlaylistMutationIssue
            if case .draft = operation.scope.target, await store.playlistMutationDocument(operation.scope)?.acknowledged == nil { issue = .ambiguousApplication }
            else { issue = .missingPlaylist }
            try await store.conflictPlaylistMutation(operation.id, issue: issue, lease: active)
        case .notVisible:
            // A 404 may hide an inaccessible playlist. It never authorizes replay or a tombstone.
            if [.dispatching, .verifying, .uncertain].contains(operation.status) {
                try await store.markPlaylistMutationUncertain(operation.id)
            } else {
                try await store.retryPlaylistMutation(operation.id, issue: .unavailable, lease: active)
            }
        case .unavailable(let issue):
            if [.authorization, .readOnly, .missingPlaylist].contains(issue) {
                try await store.conflictPlaylistMutation(operation.id, issue: issue, lease: active)
            } else if [.dispatching, .verifying, .uncertain].contains(operation.status) {
                try await store.markPlaylistMutationUncertain(operation.id)
            } else {
                try await store.retryPlaylistMutation(operation.id, issue: issue, lease: active)
            }
        case .snapshot: break
        }
    }

    private func recover(_ operation: PlaylistMutationRecord, active: PlaylistMutationLease) async throws {
        guard let attempt = operation.attempts.last, attempt.step == operation.confirmedSteps else { throw PlaylistMutationError.invalidIntent }
        let target = await readScope(operation)
        let result: PlaylistMutationRead
        do { result = try await read(target, active: active, operation: operation) }
        catch {
            try await store.markPlaylistMutationUncertain(operation.id)
            throw error
        }
        guard let document = await store.playlistMutationDocument(operation.scope) else { throw PlaylistMutationError.missingPlaylist }
        let deletionProven: Bool
        if case .missing = result { deletionProven = true }
        else { deletionProven = false }
        let acknowledgedNotVisible: Bool
        if case .notVisible = result, case .delete = attempt.request.command,
           let receipt = attempt.receipt, case .delete = receipt.acknowledgement,
           let baseline = attempt.preDispatchSnapshot, let acknowledged = document.acknowledged,
           let fingerprint = attempt.request.preDispatchFingerprint,
           (try? baseline.fingerprint()) == fingerprint, (try? acknowledged.fingerprint()) == fingerprint {
            acknowledgedNotVisible = (try? receipt.validateAcknowledgement(for: attempt.request)) != nil
        } else { acknowledgedNotVisible = false }
        if case .delete = attempt.request.command, deletionProven || acknowledgedNotVisible {
            try await store.confirmPlaylistMutationStep(operation.id, snapshot: nil, missing: true, lease: active)
            if operation.undoRequested {
                try check(active)
                _ = try await store.undoPlaylistMutation(operation.id)
            }
            return
        }
        guard case .snapshot(let snapshot) = result else {
            try await handleReadFailure(result, operation: operation, active: active)
            return
        }
        do {
            try snapshot.validate()
            guard snapshot.scope == target else { throw PlaylistMutationError.invalidScope }
        } catch {
            try await store.conflictPlaylistMutation(operation.id, issue: .invalidResponse, lease: active)
            return
        }
        if snapshot.isSmart || !snapshot.canEdit {
            try await store.conflictPlaylistMutation(operation.id, issue: .readOnly, snapshot: snapshot, lease: active)
            return
        }
        let mapping: [UUID: String]
        do { mapping = try validateEffect(attempt, snapshot: snapshot, document: document) }
        catch {
            try await store.conflictPlaylistMutation(operation.id, issue: .ambiguousApplication, snapshot: snapshot, lease: active)
            return
        }
        try check(active)
        try await store.confirmPlaylistMutationStep(operation.id, snapshot: snapshot, mapping: mapping, lease: active)
        if let applied = await store.mutationRecord(operation.id), [.pending, .applied].contains(applied.status), applied.undoRequested {
            try check(active)
            _ = try await store.undoPlaylistMutation(operation.id)
        }
    }

    private func command(_ intent: PlaylistMutationIntent, document: PlaylistMutationDocument, current: PlaylistServerSnapshot?) throws -> PlaylistMutationRequest.Command {
        func serverID(_ id: UUID) throws -> String {
            guard let mapped = document.occurrenceMappings[id], current?.entries.contains(where: { $0.id == mapped }) == true else { throw PlaylistMutationError.missingOccurrence }
            return mapped
        }
        switch intent {
        case .create(let title, _): return .create(title: title)
        case .append(let entries):
            guard entries.count == 1, let entry = entries.first else { throw PlaylistMutationError.invalidIntent }
            return .append(localID: entry.id, track: entry.track)
        case .remove(let ids): return .remove(serverID: try serverID(ids[0]))
        case .move(let ids, let anchor): return .move(serverID: try serverID(ids[0]), after: try anchor.map(serverID))
        case .rename(let title): return .rename(title)
        case .delete: return .delete
        }
    }

    private func validateEffect(_ attempt: PlaylistMutationAttempt, snapshot: PlaylistServerSnapshot, document: PlaylistMutationDocument) throws -> [UUID: String] {
        let receipt = attempt.receipt
        switch attempt.request.command {
        case .create(let title):
            guard let key = receipt?.createdPlaylistKey, PlaylistMutationScope.safeID(key), receipt?.occurrenceMappings.isEmpty == true,
                  snapshot.scope.target == .playlist(key), snapshot.title == title, !snapshot.isSmart, snapshot.canEdit else { throw PlaylistMutationError.invalidSnapshot }
        case .append(let localID, let track):
            if receipt?.acknowledgement != nil {
                try receipt?.validateAcknowledgement(for: attempt.request)
                guard case .append(_, let count, let fingerprint) = receipt?.acknowledgement,
                      let baseline = attempt.preDispatchSnapshot,
                      try baseline.fingerprint() == fingerprint,
                      let acknowledged = document.acknowledged,
                      try acknowledged.fingerprint() == fingerprint,
                      baseline.scope == snapshot.scope, baseline.title == snapshot.title,
                      baseline.isSmart == snapshot.isSmart, baseline.canEdit == snapshot.canEdit,
                      count == baseline.entries.count + 1, snapshot.entries.count == count,
                      zip(baseline.entries, snapshot.entries).allSatisfy({ $0.id == $1.id && $0.track.id == $1.track.id }),
                      let tail = snapshot.entries.last, tail.track.id == track.id,
                      !document.occurrenceMappings.values.contains(tail.id), document.occurrenceMappings[localID] == nil else {
                    throw PlaylistMutationError.invalidSnapshot
                }
                return [localID: tail.id]
            }
            guard receipt?.createdPlaylistKey == nil, let mappings = receipt?.occurrenceMappings,
                  mappings.count == 1, let serverID = mappings[localID], PlaylistMutationScope.safeID(serverID),
                  !document.occurrenceMappings.values.contains(serverID),
                  snapshot.entries.first(where: { $0.id == serverID })?.track.id == track.id else { throw PlaylistMutationError.invalidSnapshot }
            return mappings
        case .remove(let serverID):
            guard !snapshot.entries.contains(where: { $0.id == serverID }) else { throw PlaylistMutationError.invalidSnapshot }
        case .move(let serverID, let anchor):
            guard let index = snapshot.entries.firstIndex(where: { $0.id == serverID }),
                  anchor.map({ index > 0 && snapshot.entries[index - 1].id == $0 }) ?? (index == 0) else { throw PlaylistMutationError.invalidSnapshot }
        case .rename(let title):
            guard snapshot.title == title else { throw PlaylistMutationError.invalidSnapshot }
        case .delete: throw PlaylistMutationError.invalidSnapshot
        }
        if case .create = attempt.request.command { return [:] }
        guard receipt?.createdPlaylistKey == nil, receipt?.occurrenceMappings.isEmpty ?? true else { throw PlaylistMutationError.invalidSnapshot }
        return [:]
    }
}

/// Producer identity is process-local and cannot replace the Client's issued authorization lease.
struct PlaylistRecoveryCapability: Sendable {
    fileprivate let issuerID: UUID
    fileprivate let activationID: UUID
    let lease: PlaylistMutationLease?
    fileprivate init(issuerID: UUID, activationID: UUID, lease: PlaylistMutationLease?) {
        self.issuerID = issuerID; self.activationID = activationID; self.lease = lease
    }
}

/// Short critical sections linearize activation, installation and local commit admission, never file I/O.
final class PlaylistRecoveryAdmissionGate: Sendable {
    private struct State: Sendable {
        let issuerID = UUID()
        var activationID = UUID()
        var lease: PlaylistMutationLease?
        var installed = false
    }
    private let state = Mutex(State())

    func begin(_ lease: PlaylistMutationLease?) -> PlaylistRecoveryCapability {
        state.withLock { value in
            value.activationID = UUID(); value.lease = lease; value.installed = false
            return .init(issuerID: value.issuerID, activationID: value.activationID, lease: lease)
        }
    }
    func retire() { _ = begin(nil) }
    func install(_ capability: PlaylistRecoveryCapability, body: () -> Void) -> Bool {
        state.withLock { value in
            guard matches(capability, value) else { return false }
            body(); value.installed = true; return true
        }
    }
    func capture(_ scope: PlaylistMutationScope) throws -> PlaylistRecoveryCapability {
        try Task.checkCancellation(); try scope.validate()
        return try state.withLock { value in
            guard value.installed, let lease = value.lease, lease.authorizes(scope) else { throw PlaylistRecoveryError.sessionChanged }
            return .init(issuerID: value.issuerID, activationID: value.activationID, lease: lease)
        }
    }
    func isCurrent(_ capability: PlaylistRecoveryCapability) -> Bool {
        state.withLock { matches(capability, $0) && $0.installed }
    }
    func check(_ capability: PlaylistRecoveryCapability) throws {
        try Task.checkCancellation()
        guard isCurrent(capability), capability.lease != nil else { throw PlaylistRecoveryError.sessionChanged }
    }
    func admit(_ capability: PlaylistRecoveryCapability, validation: () throws -> Void) throws {
        try state.withLock { value in
            try Task.checkCancellation()
            guard matches(capability, value), value.installed, capability.lease != nil else { throw PlaylistRecoveryError.sessionChanged }
            try validation()
        }
    }
    private func matches(_ capability: PlaylistRecoveryCapability, _ value: State) -> Bool {
        capability.issuerID == value.issuerID && capability.activationID == value.activationID && capability.lease == value.lease
    }
}
