import Foundation
import RevAMPedDomain

/// Internal producer vocabulary. Construction supplies facts, never media permission or a driver.
enum NetworkReceiverProducerIssue: Error, Equatable, Sendable {
    case sourceOwnerUnavailable, unavailableOccurrence, staleCapture, invalidOfferWindow, clockExhausted
}

/// The sole queue's complete value and process clocks. Position ticks do not invalidate an offer.
struct NetworkReceiverCanonicalState: Sendable {
    let queue: QueueSnapshot
    let revision: UInt64
    let revisionID: UUID
    let sourceGeneration: UUID
    let sourceRegistrationID: UUID
    let isRevisionExhausted: Bool

    func matches(_ other: Self) -> Bool {
        !isRevisionExhausted && !other.isRevisionExhausted
            && revision == other.revision && revisionID == other.revisionID
            && sourceGeneration == other.sourceGeneration && sourceRegistrationID == other.sourceRegistrationID
            && queue.entries == other.queue.entries && queue.currentID == other.queue.currentID
    }
}

/// Explicit callbacks from the registered entry-aware owner. Missing/unknown permission stays nil.
/// Metadata does not acquire media and cannot stand in for admit/isCurrent.
struct NetworkReceiverSourceRegistration {
    let metadata: @MainActor @Sendable (QueueEntry) throws -> NetworkReceiverOccurrence?
    let admit: @MainActor @Sendable (NetworkReceiverOccurrence) async throws -> NetworkReceiverMediaOffer?
    let isCurrent: @MainActor @Sendable (NetworkReceiverOccurrence, NetworkReceiverMediaOffer?) -> Bool
    let admitCaptured: (@MainActor @Sendable (NetworkReceiverOccurrence, @escaping @MainActor @Sendable () -> Bool) async throws -> NetworkReceiverMediaOffer?)?
    let retire: @MainActor @Sendable () -> Void
    let isDrained: @MainActor @Sendable () -> Bool

    init(metadata: @escaping @MainActor @Sendable (QueueEntry) throws -> NetworkReceiverOccurrence?,
         admit: @escaping @MainActor @Sendable (NetworkReceiverOccurrence) async throws -> NetworkReceiverMediaOffer?,
         isCurrent: @escaping @MainActor @Sendable (NetworkReceiverOccurrence, NetworkReceiverMediaOffer?) -> Bool,
         admitCaptured: (@MainActor @Sendable (NetworkReceiverOccurrence, @escaping @MainActor @Sendable () -> Bool) async throws -> NetworkReceiverMediaOffer?)? = nil,
         retire: @escaping @MainActor @Sendable () -> Void = {},
         isDrained: @escaping @MainActor @Sendable () -> Bool = { true }) {
        self.metadata = metadata; self.admit = admit; self.isCurrent = isCurrent
        self.admitCaptured = admitCaptured; self.retire = retire; self.isDrained = isDrained
    }
}

/// Status/capabilities from the selected protocol owner, separate from the canonical queue.
struct NetworkReceiverProducerEvidence: Equatable, Sendable {
    let lifetime: NetworkReceiverLifetime
    let isOwned: Bool
    let statusKnown: Bool
    let statusRevision: UInt64
    let capabilityRevision: UUID
    let capabilities: NetworkReceiverCapabilities
    let bindings: [NetworkReceiverItemBinding]
}

/// Only the controller issues operation correlation and the sequence; a fixture explicitly injects it.
struct NetworkReceiverIssuedCommand: Sendable {
    let sequence: UInt64
    let operationID: UUID
}

/// An original immutable callback stamp. No public/native effect API is enabled by this value.
struct NetworkReceiverPreparedCommand: Sendable, CustomReflectable {
    fileprivate let receipt: NetworkReceiverCommandReceipt
    fileprivate let canonical: NetworkReceiverCanonicalState
    fileprivate let evidence: NetworkReceiverProducerEvidence
    fileprivate let registrationID: UUID
    fileprivate let source: NetworkReceiverSourceSnapshot?
    fileprivate let offers: [NetworkReceiverMediaOffer]
    fileprivate let command: NetworkReceiverCommand
    var mayStartPlayback: Bool {
        switch command { case .load, .resume, .next, .previous: true; default: false }
    }
    var customMirror: Mirror { Mirror(self, children: ["kind": "original controller command capture"]) }
}

/// Controller-owned capture policy and its one passive ledger. It stores no editable queue,
/// URL, read grant, player or clock issuer. CPU fixtures supply the real queue through this reader.
@MainActor
final class NetworkReceiverProducer {
    private let authorityID: UUID
    private let canonical: @MainActor () -> NetworkReceiverCanonicalState
    private let issueCommand: @MainActor () throws -> NetworkReceiverIssuedCommand
    private var registrationID: UUID?
    private var sourceOwner: NetworkReceiverSourceRegistration?
    // One departing registration, not an unbounded list of retired adapters.
    private var retiringSourceOwner: NetworkReceiverSourceRegistration?
    private var lifecycleMutationID = UUID()
    private var completedRegistrationMutationID: UUID?
    var lifetimeMutationID: UUID { lifecycleMutationID }
    func registrationIsCurrent(_ id: UUID) -> Bool {
        registrationID == id && completedRegistrationMutationID == lifecycleMutationID
    }
    private var evidence: NetworkReceiverProducerEvidence?
    private var ledger: NetworkReceiverCommandLedger?
    private var preparing: UUID?
    private var pending: NetworkReceiverPreparedCommand?
    private(set) var blocksLocalPlayback = false
    var lastOutcome: NetworkReceiverCommandOutcome? { ledger?.lastOutcome }
    func requirePreparationOwner(for command: NetworkReceiverCommand) throws {
        guard let evidence, evidence.isOwned else { throw NetworkReceiverAdmissionIssue.receiverRetired }
        guard evidence.statusKnown, let actions = evidence.capabilities.actions else {
            throw NetworkReceiverAdmissionIssue.unknownCapability
        }
        guard actions.contains(command.action) else { throw NetworkReceiverAdmissionIssue.unsupportedCommand }
        if command.needsSource, sourceOwner == nil { throw NetworkReceiverProducerIssue.sourceOwnerUnavailable }
    }

    init(authorityID: UUID, canonical: @escaping @MainActor () -> NetworkReceiverCanonicalState,
         issueCommand: @escaping @MainActor () throws -> NetworkReceiverIssuedCommand) {
        self.authorityID = authorityID; self.canonical = canonical; self.issueCommand = issueCommand
    }

    @discardableResult
    func registerSourceOwner(_ owner: NetworkReceiverSourceRegistration?, id: UUID) -> Bool {
        let expected = canonical()
        completedRegistrationMutationID = nil
        // Clear active ownership before external retirement can reenter registration.
        let previous = sourceOwner
        sourceOwner = nil; registrationID = id
        if let previous { retiringSourceOwner = previous }
        let token = retireSource(retiring: previous)
        guard lifecycleMutationID == token, expected.matches(canonical()), registrationID == id else { return false }
        completedRegistrationMutationID = token
        if let retiringSourceOwner {
            let drained = retiringSourceOwner.isDrained()
            guard lifecycleMutationID == token, expected.matches(canonical()), registrationID == id else { return false }
            guard drained else { return false }
            self.retiringSourceOwner = nil
        }
        sourceOwner = owner
        return true
    }

    func activate(_ incoming: NetworkReceiverProducerEvidence) throws {
        guard incoming.lifetime.authorityID == authorityID else { throw NetworkReceiverAdmissionIssue.staleLifetime }
        // Validate actual structural facts without inventing source/bindings or dispatching anything.
        guard incoming.statusRevision > 0,
              incoming.bindings.count <= NetworkReceiverSourceSnapshot.maximumOccurrences else {
            throw NetworkReceiverAdmissionIssue.staleEvidence
        }
        if let existing = evidence, existing.lifetime == incoming.lifetime {
            guard incoming.statusRevision >= existing.statusRevision,
                  incoming.statusRevision > existing.statusRevision || incoming == existing else {
                throw NetworkReceiverAdmissionIssue.staleEvidence
            }
        }
        if let existing = evidence, incoming != existing {
            let expected = canonical()
            let token = retireSource(retiring: sourceOwner)
            guard lifecycleMutationID == token, expected.matches(canonical()), evidence == existing else {
                throw NetworkReceiverProducerIssue.staleCapture
            }
        }
        if var ledger {
            try ledger.activate(incoming.lifetime)
            if evidence?.lifetime != incoming.lifetime { pending = nil; preparing = nil }
            self.ledger = ledger
        } else { ledger = .init(lifetime: incoming.lifetime) }
        evidence = incoming
    }

    /// Item/source detachment invalidates offers but preserves continuously owned receiver lifetime.
    @discardableResult
    func retireSource() -> UUID { retireSource(retiring: sourceOwner) }

    @discardableResult
    private func retireSource(retiring owner: NetworkReceiverSourceRegistration?) -> UUID {
        let token = UUID()
        lifecycleMutationID = token
        preparing = nil
        if let pending, var ledger {
            if let outcome = try? ledger.abandon(pending.receipt), outcome == .uncertain { blocksLocalPlayback = true }
            self.ledger = ledger
        }
        pending = nil
        // Last operation: a native retirement observer can reenter the controller.
        owner?.retire()
        return token
    }

    /// Disconnect/retirement never proves quiet or authorizes local autoplay.
    @discardableResult
    func retireReceiver() -> UUID {
        let token = UUID()
        lifecycleMutationID = token
        preparing = nil; pending = nil
        ledger?.retire(); evidence = nil
        sourceOwner?.retire()
        return token
    }

    /// Await owner status and current/explicit-next permission, checking real canonical state after
    /// every suspension and synchronous owner callback. No audio resolver is invoked here.
    func prepare(_ command: NetworkReceiverCommand, offerNext: UUID? = nil,
                 refresh: @MainActor @Sendable (NetworkReceiverLifetime) async throws -> NetworkReceiverProducerEvidence) async throws -> NetworkReceiverPreparedCommand {
        try Task.checkCancellation()
        guard preparing == nil, pending == nil else { throw NetworkReceiverAdmissionIssue.pendingCommand }
        let expected = canonical()
        guard !expected.isRevisionExhausted else { throw NetworkReceiverProducerIssue.clockExhausted }
        try requirePreparationOwner(for: command)
        guard let original = evidence else { throw NetworkReceiverAdmissionIssue.receiverRetired }
        let operation = try issueCommand()
        try check(expected, evidence: original)
        let preparationID = operation.operationID
        preparing = preparationID
        var expectedEvidence = original
        var admittedOwner: NetworkReceiverSourceRegistration?
        defer { if preparing == preparationID { preparing = nil } }
        do {
            let refreshed = try await refresh(original.lifetime)
            try check(expected, evidence: original, preparation: preparationID)
            guard refreshed.lifetime == original.lifetime,
                  refreshed.statusRevision >= original.statusRevision,
                  refreshed.statusRevision > original.statusRevision || refreshed == original else {
                throw NetworkReceiverAdmissionIssue.staleEvidence
            }
            evidence = refreshed
            expectedEvidence = refreshed
            try requirePreparationOwner(for: command)
            var source: NetworkReceiverSourceSnapshot?
            var offers: [NetworkReceiverMediaOffer] = []
            var ownerID = expected.sourceRegistrationID
            if command.needsSource {
                guard let owner = sourceOwner, let registered = registrationID,
                      registered == expected.sourceRegistrationID else { throw NetworkReceiverProducerIssue.sourceOwnerUnavailable }
                ownerID = registered
                admittedOwner = owner
                if owner.admitCaptured != nil {
                    owner.retire()
                    try check(expected, evidence: refreshed, preparation: preparationID)
                }
                let occurrences = try project(expected, evidence: refreshed, owner: owner, preparation: preparationID)
                guard let currentID = expected.queue.currentID,
                      let index = occurrences.firstIndex(where: { $0.id == currentID }) else {
                    throw NetworkReceiverAdmissionIssue.missingOccurrence
                }
                var requested = [occurrences[index]]
                if let offerNext {
                    guard occurrences.indices.contains(index + 1), occurrences[index + 1].id == offerNext else {
                        throw NetworkReceiverProducerIssue.invalidOfferWindow
                    }
                    requested.append(occurrences[index + 1])
                }
                for occurrence in requested {
                    let offer: NetworkReceiverMediaOffer?
                    if let admitCaptured = owner.admitCaptured {
                        offer = try await admitCaptured(occurrence) { [self] in
                            !Task.isCancelled && canonicalIsCurrent(expected) && evidence == refreshed
                                && registrationID == registered && preparing == preparationID
                        }
                    } else { offer = try await owner.admit(occurrence) }
                    try check(expected, evidence: refreshed, preparation: preparationID)
                    guard let offer, offer.occurrence == occurrence else { throw NetworkReceiverProducerIssue.unavailableOccurrence }
                    let current = owner.isCurrent(occurrence, offer)
                    try check(expected, evidence: refreshed, preparation: preparationID)
                    guard current else { throw NetworkReceiverProducerIssue.unavailableOccurrence }
                    offers.append(offer)
                }
                source = try .init(lifetimeID: expected.sourceGeneration, queueRevision: expected.revisionID,
                                   currentOccurrenceID: currentID, occurrences: occurrences)
            }
            try check(expected, evidence: refreshed, preparation: preparationID)
            let snapshot = try snapshot(evidence: refreshed, source: source, offers: offers)
            let capture = try NetworkReceiverAdmission.capture(command, in: snapshot,
                sequence: operation.sequence, operationID: operation.operationID)
            guard var ledger else { throw NetworkReceiverAdmissionIssue.receiverRetired }
            let receipt = try ledger.admit(capture, current: snapshot)
            let value = NetworkReceiverPreparedCommand(receipt: receipt, canonical: expected, evidence: refreshed,
                registrationID: ownerID, source: source, offers: offers, command: command)
            self.ledger = ledger; pending = value
            return value
        } catch {
            // Close only this still-active preparation's original window, including a
            // stale canonical return. Never retire a replacement registration/preparation.
            if preparing == preparationID, registrationID == expected.sourceRegistrationID,
               let admittedOwner, admittedOwner.admitCaptured != nil { admittedOwner.retire() }
            try check(expected, evidence: expectedEvidence, preparation: preparationID)
            throw error
        }
    }

    /// The real driver receives the original receipt once. After final consume there is no await
    /// or external callback before enqueue. A thrown enqueue is uncertain, never replay-safe.
    func dispatch(_ command: NetworkReceiverPreparedCommand,
                  enqueue: @MainActor (NetworkReceiverCommandReceipt) throws -> Void) throws {
        do {
            try validate(command)
            guard var ledger else { throw NetworkReceiverAdmissionIssue.receiverRetired }
            let current = try snapshot(evidence: command.evidence, source: command.source, offers: command.offers)
            try ledger.consumeDispatchAdmission(command.receipt, current: current)
            self.ledger = ledger
        } catch {
            retireUninvoked(command)
            throw error
        }
        if command.command.needsSource || command.command == .stop { blocksLocalPlayback = true }
        do {
            try enqueue(command.receipt)
            guard isCurrent(command) else { throw NetworkReceiverProducerIssue.staleCapture }
        }
        catch {
            // Do not stamp an obsolete callback onto a newly selected receiver/command.
            guard isCurrent(command) else { throw NetworkReceiverProducerIssue.staleCapture }
            if var ledger {
                _ = try? ledger.abandon(command.receipt); self.ledger = ledger; pending = nil
            }
            throw error
        }
    }

    func acknowledge(_ command: NetworkReceiverPreparedCommand) throws -> NetworkReceiverCommandOutcome {
        try validate(command)
        guard var ledger else { throw NetworkReceiverAdmissionIssue.receiverRetired }
        let outcome = try ledger.acknowledge(command.receipt)
        self.ledger = ledger
        return outcome
    }

    func abandon(_ command: NetworkReceiverPreparedCommand) throws -> NetworkReceiverCommandOutcome {
        try validate(command)
        guard var ledger else { throw NetworkReceiverAdmissionIssue.receiverRetired }
        let outcome = try ledger.abandon(command.receipt)
        self.ledger = ledger; pending = nil
        if outcome == .uncertain { blocksLocalPlayback = true }
        return outcome
    }

    func observe(_ observation: NetworkReceiverCommandObservation, for command: NetworkReceiverPreparedCommand,
                 evidence incoming: NetworkReceiverProducerEvidence) throws -> NetworkReceiverCommandOutcome {
        try validate(command, requiresPending: false)
        guard incoming.lifetime == command.evidence.lifetime else { throw NetworkReceiverAdmissionIssue.staleLifetime }
        guard var ledger else { throw NetworkReceiverAdmissionIssue.receiverRetired }
        let current = try snapshot(evidence: incoming, source: command.source, offers: command.offers)
        let outcome = try ledger.observe(observation, for: command.receipt, current: current)
        self.ledger = ledger; evidence = incoming; pending = nil
        return outcome
    }

    func promote(_ promotion: NetworkReceiverInitialLoadPromotion, for command: NetworkReceiverPreparedCommand,
                 evidence incoming: NetworkReceiverProducerEvidence) throws -> NetworkReceiverCommandOutcome {
        try validate(command, requiresPending: false)
        guard var ledger else { throw NetworkReceiverAdmissionIssue.receiverRetired }
        let current = try snapshot(evidence: incoming, source: command.source, offers: command.offers)
        let outcome = try ledger.promoteInitialLoad(promotion, for: command.receipt, current: current)
        self.ledger = ledger; evidence = incoming; pending = nil
        return outcome
    }

    private func snapshot(evidence: NetworkReceiverProducerEvidence, source: NetworkReceiverSourceSnapshot?,
                          offers: [NetworkReceiverMediaOffer]) throws -> NetworkReceiverCommandSnapshot {
        try .init(lifetime: evidence.lifetime, isOwned: evidence.isOwned, statusKnown: evidence.statusKnown,
            statusRevision: evidence.statusRevision, capabilityRevision: evidence.capabilityRevision,
            capabilities: evidence.capabilities, source: source, bindings: source == nil ? [] : evidence.bindings,
            offers: offers)
    }

    private func check(_ expected: NetworkReceiverCanonicalState, evidence expectedEvidence: NetworkReceiverProducerEvidence,
                       preparation: UUID? = nil) throws {
        try Task.checkCancellation()
        guard canonicalIsCurrent(expected), evidence == expectedEvidence,
              preparation == nil || preparing == preparation else { throw NetworkReceiverProducerIssue.staleCapture }
    }

    private func project(_ expected: NetworkReceiverCanonicalState, evidence: NetworkReceiverProducerEvidence,
                         owner: NetworkReceiverSourceRegistration, preparation: UUID? = nil) throws -> [NetworkReceiverOccurrence] {
        guard !expected.queue.entries.isEmpty,
              expected.queue.entries.count <= NetworkReceiverSourceSnapshot.maximumOccurrences else {
            throw NetworkReceiverAdmissionIssue.queueCapacity
        }
        var result: [NetworkReceiverOccurrence] = []
        for entry in expected.queue.entries {
            let occurrence: NetworkReceiverOccurrence?
            do { occurrence = try owner.metadata(entry) }
            catch { try check(expected, evidence: evidence, preparation: preparation); throw error }
            try check(expected, evidence: evidence, preparation: preparation)
            guard let occurrence, occurrence.entry == entry else { throw NetworkReceiverProducerIssue.unavailableOccurrence }
            let current = owner.isCurrent(occurrence, nil)
            try check(expected, evidence: evidence, preparation: preparation)
            guard current else { throw NetworkReceiverProducerIssue.unavailableOccurrence }
            result.append(occurrence)
        }
        return result
    }

    private func isCurrent(_ command: NetworkReceiverPreparedCommand) -> Bool {
        canonicalIsCurrent(command.canonical) && evidence == command.evidence
            && (!command.command.needsSource || registrationID == command.registrationID)
    }
    private func canonicalIsCurrent(_ expected: NetworkReceiverCanonicalState) -> Bool {
        expected.matches(canonical())
    }

    /// Retire only this original, still-prepared receipt. The ledger decides its real phase;
    /// a copied uncertain result is discarded so an already-consumed dispatch is never erased.
    private func retireUninvoked(_ command: NetworkReceiverPreparedCommand) {
        guard pending?.receipt == command.receipt, var ledger,
              (try? ledger.abandon(command.receipt)) == .notInvoked else { return }
        self.ledger = ledger; pending = nil
    }

    private func validate(_ command: NetworkReceiverPreparedCommand, requiresPending: Bool = true) throws {
        guard isCurrent(command), !requiresPending || pending?.receipt == command.receipt else {
            throw NetworkReceiverProducerIssue.staleCapture
        }
        try check(command.canonical, evidence: command.evidence)
        if let source = command.source {
            guard let owner = sourceOwner else { throw NetworkReceiverProducerIssue.sourceOwnerUnavailable }
            let current = try project(command.canonical, evidence: command.evidence, owner: owner)
            guard current == source.occurrences else { throw NetworkReceiverProducerIssue.staleCapture }
            for offer in command.offers {
                let admitted = owner.isCurrent(offer.occurrence, offer)
                try check(command.canonical, evidence: command.evidence)
                guard admitted else { throw NetworkReceiverProducerIssue.unavailableOccurrence }
            }
        }
        try check(command.canonical, evidence: command.evidence)
    }
}
