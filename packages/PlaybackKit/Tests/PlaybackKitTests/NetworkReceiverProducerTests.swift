import Foundation
import RevAMPedDomain
import Testing
@testable import PlaybackKit

/// Pure genuine queue/producer checks. All identities/permissions are explicitly synthetic owner
/// callbacks; no Controller, AVPlayer, Store, Client, transport, decoder or receiver is constructed.
@MainActor @Suite struct NetworkReceiverProducerTests {
    @Test func fullMixedQueueAndCurrentNextOffersPreserveDuplicatesWithoutAdvancing() async throws {
        let fixture = try ProducerFixture()
        let original = fixture.queue.snapshot
        let prepared = try await fixture.prepare(offerNext: fixture.entries[1].id)
        #expect(fixture.metadataVisits == fixture.entries.map(\.id))
        #expect(fixture.admissions == Array(fixture.entries.prefix(2)).map(\.id))
        try fixture.producer.dispatch(prepared) { _ in fixture.enqueues += 1 }
        #expect(fixture.enqueues == 1 && fixture.queue.snapshot == original && fixture.queue.revision == 0)
        #expect(fixture.producer.blocksLocalPlayback)
        #expect(throws: NetworkReceiverAdmissionIssue.dispatchAlreadyConsumed) {
            try fixture.producer.dispatch(prepared) { _ in fixture.enqueues += 1 }
        }
        #expect(fixture.enqueues == 1)
    }

    @Test func unregisteredAndUnknownPermissionNeverAskAnAudioResolverOrEnqueue() async throws {
        let fixture = try ProducerFixture(registerOwner: false)
        await #expect(throws: NetworkReceiverProducerIssue.sourceOwnerUnavailable) { try await fixture.prepare() }
        #expect(fixture.metadataVisits.isEmpty && fixture.admissions.isEmpty && fixture.enqueues == 0)
        fixture.registerOwner()
        fixture.permitted.remove(fixture.entries[0].id)
        await #expect(throws: NetworkReceiverProducerIssue.unavailableOccurrence) { try await fixture.prepare() }
        #expect(fixture.enqueues == 0 && fixture.queue.snapshot.entries == fixture.entries)
    }

    @Test func unavailableFutureMetadataRefusesWholeSnapshotRatherThanTruncating() async throws {
        let fixture = try ProducerFixture()
        fixture.missingMetadata.insert(fixture.entries[2].id)
        await #expect(throws: NetworkReceiverProducerIssue.unavailableOccurrence) { try await fixture.prepare() }
        #expect(fixture.admissions.isEmpty && fixture.enqueues == 0 && fixture.queue.snapshot.entries.count == 3)
    }

    @Test func unavailableNextDoesNotAuthorizeOrRemoveFutureOccurrences() async throws {
        let fixture = try ProducerFixture()
        fixture.permitted.remove(fixture.entries[1].id)
        await #expect(throws: NetworkReceiverProducerIssue.unavailableOccurrence) {
            try await fixture.prepare(offerNext: fixture.entries[1].id)
        }
        #expect(fixture.queue.snapshot.entries == fixture.entries && fixture.enqueues == 0)
        let currentOnly = try await fixture.prepare()
        try fixture.producer.dispatch(currentOnly) { _ in fixture.enqueues += 1 }
        #expect(fixture.enqueues == 1)
    }

    @Test func nonAdjacentOfferCannotReorderCanonicalFuture() async throws {
        let fixture = try ProducerFixture()
        await #expect(throws: NetworkReceiverProducerIssue.invalidOfferWindow) {
            try await fixture.prepare(offerNext: fixture.entries[2].id)
        }
        #expect(fixture.admissions.isEmpty && fixture.queue.snapshot.entries == fixture.entries)
    }

    @Test func refreshedRevokedUnknownOrUnsupportedReceiverNeverConsultsSourceOwner() async throws {
        for state in 0..<3 {
            let fixture = try ProducerFixture(), original = fixture.evidence
            let refreshed = NetworkReceiverProducerEvidence(lifetime: original.lifetime,
                isOwned: state != 0, statusKnown: state != 1, statusRevision: 2,
                capabilityRevision: UUID(), capabilities: state == 2
                    ? .init(actions: [.pause, .stop], queue: .supported) : original.capabilities,
                bindings: original.bindings)
            let expected: NetworkReceiverAdmissionIssue = state == 0 ? .receiverRetired
                : state == 1 ? .unknownCapability : .unsupportedCommand
            await #expect(throws: expected) {
                try await fixture.producer.prepare(.load) { _ in refreshed }
            }
            #expect(fixture.metadataVisits.isEmpty && fixture.admissions.isEmpty && fixture.enqueues == 0)
        }
    }

    @Test func heldStatusSuccessAndFailureBothRejectEqualValueRestoreABA() async throws {
        for failing in [false, true] {
            let fixture = try ProducerFixture(), gate = ProducerGate()
            let original = fixture.queue.snapshot
            let originalEvidence = fixture.evidence
            let task = Task { @MainActor in
                let command = try await fixture.producer.prepare(.load) { _ in
                    await gate.hold()
                    if failing { throw ProducerFixtureFailure.status }
                    return originalEvidence
                }
                try fixture.producer.dispatch(command) { _ in fixture.enqueues += 1 }
            }
            await gate.waitUntilHeld()
            let restoredOriginalDuringHeldStatus = fixture.queue.restore(original)
            #expect(restoredOriginalDuringHeldStatus)
            gate.release()
            await #expect(throws: NetworkReceiverProducerIssue.staleCapture) { try await task.value }
            #expect(fixture.queue.snapshot == original && fixture.queue.revision == 1 && fixture.enqueues == 0)
            #expect(fixture.metadataVisits.isEmpty && fixture.admissions.isEmpty)
        }
    }

    @Test func heldAdmissionMoveUndoABARejectsOriginalSuccessAndFailure() async throws {
        for failing in [false, true] {
            let fixture = try ProducerFixture(), gate = ProducerGate()
            let original = fixture.queue.snapshot
            fixture.admissionHook = { _ in
                await gate.hold()
                if failing { throw ProducerFixtureFailure.permission }
            }
            let task = Task { @MainActor in
                let command = try await fixture.prepare()
                try fixture.producer.dispatch(command) { _ in fixture.enqueues += 1 }
            }
            await gate.waitUntilHeld()
            fixture.queue.move(fixture.entries[2].id, before: fixture.entries[0].id)
            fixture.queue.undo()
            gate.release()
            await #expect(throws: NetworkReceiverProducerIssue.staleCapture) { try await task.value }
            #expect(fixture.queue.snapshot == original && fixture.queue.revision == 2 && fixture.enqueues == 0)
        }
    }

    @Test func cancellationAfterHeldPermissionCannotEnqueue() async throws {
        let fixture = try ProducerFixture(), gate = ProducerGate()
        fixture.admissionHook = { _ in await gate.hold() }
        let task = Task { @MainActor in try await fixture.prepare() }
        await gate.waitUntilHeld(); task.cancel(); gate.release()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(fixture.enqueues == 0)
    }

    @Test func synchronousMetadataAndPermissionReentryIsCheckedImmediately() async throws {
        for stage in [ProducerReentry.metadata, .permission] {
            let fixture = try ProducerFixture()
            if stage == .metadata {
                fixture.metadataHook = { fixture.queue.select(fixture.entries[0].id) }
            } else {
                fixture.currentHook = { fixture.queue.select(fixture.entries[0].id) }
            }
            await #expect(throws: NetworkReceiverProducerIssue.staleCapture) { try await fixture.prepare() }
            #expect(fixture.queue.revision == 1 && fixture.enqueues == 0)
        }
    }

    @Test func finalOwnerRevocationOrReentryPreventsOneDispatch() async throws {
        for reentrant in [false, true] {
            let fixture = try ProducerFixture()
            let prepared = try await fixture.prepare()
            if reentrant { fixture.currentHook = { fixture.queue.select(fixture.entries[0].id) } }
            else { fixture.permitted.remove(fixture.entries[0].id) }
            #expect(throws: (any Error).self) { try fixture.producer.dispatch(prepared) { _ in fixture.enqueues += 1 } }
            #expect(fixture.enqueues == 0)
        }
    }

    @Test func refusedPreparedReceiptRetiresOnlyItselfAndAllowsGenuinePermissionRecovery() async throws {
        let fixture = try ProducerFixture()
        let refused = try await fixture.prepare()
        fixture.permitted.remove(fixture.entries[0].id)
        #expect(throws: NetworkReceiverProducerIssue.unavailableOccurrence) {
            try fixture.producer.dispatch(refused) { _ in fixture.enqueues += 1 }
        }
        #expect(fixture.enqueues == 0 && fixture.producer.lastOutcome == .notInvoked)
        fixture.permitted.insert(fixture.entries[0].id)
        let recovered = try await fixture.prepare()
        #expect(throws: NetworkReceiverProducerIssue.staleCapture) {
            try fixture.producer.dispatch(refused) { _ in fixture.enqueues += 1 }
        }
        try fixture.producer.dispatch(recovered) { _ in fixture.enqueues += 1 }
        #expect(fixture.enqueues == 1 && fixture.producer.blocksLocalPlayback)
        #expect(try fixture.producer.acknowledge(recovered) == .requestAcknowledged)
    }

    @Test func positionTicksPreserveCaptureButChangedCompleteEntryDoesNot() async throws {
        let fixture = try ProducerFixture()
        let prepared = try await fixture.prepare()
        fixture.queue.setPosition(11); fixture.queue.setPosition(11.25)
        try fixture.producer.dispatch(prepared) { _ in fixture.enqueues += 1 }
        #expect(fixture.enqueues == 1 && fixture.queue.revision == 0)
        let changed = try ProducerFixture()
        let old = try await changed.prepare()
        var entries = changed.entries
        entries[0] = QueueEntry(id: entries[0].id, track: entries[0].track, playbackPolicy: .downloadedOnly)
        let replacedChangedPolicy = changed.queue.replace(entries: entries, startingAt: entries[0].id)
        #expect(replacedChangedPolicy)
        #expect(throws: NetworkReceiverProducerIssue.staleCapture) { try changed.producer.dispatch(old) { _ in changed.enqueues += 1 } }
        #expect(changed.enqueues == 0)
    }

    @Test func sourceOwnerAndReceiverABADoNotReviveCallbacks() async throws {
        let fixture = try ProducerFixture()
        let original = try await fixture.prepare()
        fixture.ownerLifetime = UUID(); fixture.sourceGeneration = UUID(); fixture.registerOwner()
        #expect(throws: NetworkReceiverProducerIssue.staleCapture) { try fixture.producer.acknowledge(original) }
        let next = try await fixture.prepare()
        try fixture.producer.dispatch(next) { _ in fixture.enqueues += 1 }
        try fixture.activate(epoch: 2); try fixture.activate(epoch: 3)
        #expect(throws: NetworkReceiverProducerIssue.staleCapture) { try fixture.producer.acknowledge(next) }
        #expect(fixture.enqueues == 1 && fixture.producer.blocksLocalPlayback)
    }

    @Test func itemRetirementKeepsReceiverPauseButReceiverRetirementRejectsIt() async throws {
        let fixture = try ProducerFixture()
        let prepared = try await fixture.prepare()
        fixture.producer.retireSource(); fixture.sourceGeneration = UUID()
        #expect(throws: NetworkReceiverProducerIssue.staleCapture) { try fixture.producer.dispatch(prepared) { _ in fixture.enqueues += 1 } }
        let pause = try await fixture.prepare(.pause)
        try fixture.producer.dispatch(pause) { _ in fixture.enqueues += 1 }
        fixture.producer.retireReceiver()
        #expect(throws: NetworkReceiverProducerIssue.staleCapture) { try fixture.producer.acknowledge(pause) }
        await #expect(throws: NetworkReceiverAdmissionIssue.receiverRetired) { try await fixture.prepare(.pause) }
        #expect(fixture.enqueues == 1)
    }

    @Test func acknowledgementTimeoutAndUncertainStopNeverResumeLocalOrReplay() async throws {
        let fixture = try ProducerFixture()
        let command = try await fixture.prepare(.stop)
        let issuedSequence = fixture.sequence, issuedOperation = fixture.lastOperationID
        try fixture.producer.dispatch(command) { _ in fixture.enqueues += 1 }
        #expect(try fixture.producer.acknowledge(command) == .requestAcknowledged)
        #expect(fixture.producer.lastOutcome == nil && fixture.producer.blocksLocalPlayback)
        #expect(try fixture.producer.abandon(command) == .uncertain)
        await #expect(throws: NetworkReceiverAdmissionIssue.uncertainCommand) { try await fixture.prepare(.stop) }
        let fresh = fixture.updatedEvidence(status: 2)
        let observation = try NetworkReceiverCommandObservation(lifetime: fixture.evidence.lifetime,
            sequence: issuedSequence, operationID: issuedOperation, statusRevision: 2, state: .stopped)
        #expect(try fixture.producer.observe(observation, for: command, evidence: fresh) == .uncertainWithReportedState(.stopped))
        #expect(fixture.producer.blocksLocalPlayback && fixture.enqueues == 1)
        fixture.producer.retireReceiver()
        #expect(fixture.producer.blocksLocalPlayback)
    }

    @Test func originalInitialLoadPromotionUsesActualCorrelationAndKeepsLocalBlocked() async throws {
        let fixture = try ProducerFixture(provider: .castApplication)
        let command = try await fixture.prepare(offerNext: fixture.entries[1].id)
        try fixture.producer.dispatch(command) { _ in fixture.enqueues += 1 }
        #expect(try fixture.producer.acknowledge(command) == .requestAcknowledged)
        let old = fixture.evidence.lifetime
        let media = try NetworkReceiverLifetime(authorityID: old.authorityID, receiverID: old.receiverID,
            routeID: old.routeID, sessionID: old.sessionID, epoch: old.epoch, provider: .cast(mediaSessionID: 91))
        let bindings = try fixture.entries.prefix(2).enumerated().map {
            try NetworkReceiverItemBinding(occurrenceID: $0.element.id, itemID: UInt64($0.offset + 1))
        }
        let evidence = NetworkReceiverProducerEvidence(lifetime: media, isOwned: true, statusKnown: true,
            statusRevision: 2, capabilityRevision: fixture.evidence.capabilityRevision,
            capabilities: fixture.evidence.capabilities, bindings: bindings)
        let items = try fixture.entries.prefix(2).enumerated().map {
            try NetworkReceiverPromotedItem(offerID: #require(fixture.offerIDs[$0.element.id]),
                occurrenceID: $0.element.id, itemID: UInt64($0.offset + 1))
        }
        let promotion = try NetworkReceiverInitialLoadPromotion(originalLifetime: old, mediaLifetime: media,
            sequence: fixture.sequence, operationID: #require(fixture.lastOperationID), statusRevision: 2, items: items)
        #expect(try fixture.producer.promote(promotion, for: command, evidence: evidence) == .matchingReportedState(.loaded))
        #expect(fixture.producer.blocksLocalPlayback && fixture.enqueues == 1)
        #expect(throws: (any Error).self) { try fixture.producer.promote(promotion, for: command, evidence: evidence) }
    }

    @Test func queueAndCommandClockExhaustionRefuseBeforeOwnerCallbacks() async throws {
        let fixture = try ProducerFixture()
        fixture.queue = PlaybackQueue(snapshot: fixture.queue.snapshot, initialRevision: .max)
        await #expect(throws: NetworkReceiverProducerIssue.clockExhausted) { try await fixture.prepare() }
        #expect(fixture.metadataVisits.isEmpty && fixture.admissions.isEmpty)
        let sequence = try ProducerFixture()
        sequence.sequence = .max - 1
        await #expect(throws: NetworkReceiverProducerIssue.clockExhausted) { try await sequence.prepare() }
        #expect(sequence.metadataVisits.isEmpty && sequence.admissions.isEmpty && sequence.enqueues == 0)
    }

    @Test func oversizedCanonicalQueueIsRefusedWholeBeforeAnyOffer() async throws {
        let fixture = try ProducerFixture()
        let oversized = (0..<1_025).map { _ in QueueEntry(track: fixture.entries[0].track) }
        let replacedOversizedQueue = fixture.queue.replace(entries: oversized, startingAt: oversized[0].id)
        #expect(replacedOversizedQueue)
        await #expect(throws: NetworkReceiverAdmissionIssue.queueCapacity) { try await fixture.prepare() }
        #expect(fixture.queue.snapshot.entries == oversized && fixture.metadataVisits.isEmpty && fixture.admissions.isEmpty)
    }
}

private enum ProducerFixtureFailure: Error { case status, permission }
private enum ProducerReentry { case metadata, permission }

@MainActor private final class ProducerGate {
    private var held = false
    private var entered: CheckedContinuation<Void, Never>?
    private var continuation: CheckedContinuation<Void, Never>?
    func hold() async {
        held = true; entered?.resume(); entered = nil
        await withCheckedContinuation { continuation = $0 }
    }
    func waitUntilHeld() async {
        if held { return }
        await withCheckedContinuation { entered = $0 }
    }
    func release() { continuation?.resume(); continuation = nil }
}

/// Explicit synthetic issuance/permission, over the actual PlaybackQueue/producer, never live proof.
@MainActor private final class ProducerFixture {
    let authorityID: UUID
    let entries: [QueueEntry]
    let baseOccurrences: [NetworkReceiverOccurrence]
    var queue: PlaybackQueue
    var sourceGeneration = UUID()
    var sourceRegistrationID = UUID()
    var ownerLifetime = UUID()
    var evidence: NetworkReceiverProducerEvidence
    var permitted: Set<UUID>
    var missingMetadata: Set<UUID> = []
    var offerIDs: [UUID: UUID]
    var metadataVisits: [UUID] = []
    var admissions: [UUID] = []
    var enqueues = 0
    var sequence: UInt64 = 0
    var lastOperationID: UUID?
    var metadataHook: (@MainActor () -> Void)?
    var currentHook: (@MainActor () -> Void)?
    var admissionHook: (@MainActor (NetworkReceiverOccurrence) async throws -> Void)?
    lazy var producer = NetworkReceiverProducer(authorityID: authorityID,
        canonical: { [unowned self] in
            .init(queue: queue.snapshot, revision: queue.revision, revisionID: queue.revisionID,
                sourceGeneration: sourceGeneration, sourceRegistrationID: sourceRegistrationID,
                isRevisionExhausted: queue.isRevisionExhausted)
        }, issueCommand: { [unowned self] in
            guard sequence < UInt64.max - 1 else { throw NetworkReceiverProducerIssue.clockExhausted }
            sequence += 1
            let id = UUID(); lastOperationID = id
            return .init(sequence: sequence, operationID: id)
        })

    init(registerOwner: Bool = true, provider: NetworkReceiverProvider = .cast(mediaSessionID: 90)) throws {
        let authority = UUID(), ownerEpoch = UUID()
        authorityID = authority; ownerLifetime = ownerEpoch
        let library = DeviceLibraryID(rawValue: UUID())
        let local = LocalMusicID(libraryID: library, rawValue: UUID())
        let principal = try PlexListeningPrincipal(bootstrapAccountID: "synthetic-bootstrap", personID: "synthetic-person")
        let plex = try PlexListeningRecording(principal: principal, serverMachineID: "synthetic-server",
            libraryID: "synthetic-library", recordingKey: "synthetic-remote")
        let localReference = try ListeningRecordingReference(recordingID: .device(local), representation: .deviceOriginal(evidence: .unknown))
        let plexReference = try ListeningRecordingReference(recordingID: .plex(plex), representation: .plexOriginal(partID: "synthetic-part", evidence: .unknown))
        let a = Track(id: local.mediaID, title: "A", artist: "Synthetic casting owner", album: "Synthetic casting album", duration: 120)
        let b = Track(id: .init(account: principal.personID, server: plex.serverMachineID,
            library: plex.libraryID, key: plex.recordingKey), title: "B", artist: "Synthetic casting owner", album: "Synthetic casting album", duration: 120)
        let canonicalEntries = [QueueEntry(track: a), QueueEntry(track: b), QueueEntry(track: a, playbackPolicy: .downloadedOnly)]
        entries = canonicalEntries
        let deviceOwner = NetworkReceiverSourceOwner(context: .device(library), principal: nil, lifetimeID: ownerEpoch)
        let plexOwner = NetworkReceiverSourceOwner(context: .plex(.init(account: principal.personID,
            server: plex.serverMachineID, library: plex.libraryID)), principal: principal, lifetimeID: ownerEpoch)
        baseOccurrences = try [NetworkReceiverOccurrence(entry: canonicalEntries[0], recording: localReference, owner: deviceOwner),
            NetworkReceiverOccurrence(entry: canonicalEntries[1], recording: plexReference, owner: plexOwner),
            NetworkReceiverOccurrence(entry: canonicalEntries[2], recording: localReference, owner: deviceOwner)]
        queue = .init(snapshot: .init(entries: canonicalEntries, currentID: canonicalEntries[0].id, position: 11))
        permitted = Set(canonicalEntries.map(\.id)); offerIDs = Dictionary(uniqueKeysWithValues: canonicalEntries.map { ($0.id, UUID()) })
        let lifetime = try NetworkReceiverLifetime(authorityID: authority, receiverID: UUID(), routeID: UUID(),
            sessionID: UUID(), epoch: 1, provider: provider)
        let bindings = provider == .castApplication ? [] : try canonicalEntries.enumerated().map {
            try NetworkReceiverItemBinding(occurrenceID: $0.element.id, itemID: UInt64($0.offset + 1))
        }
        evidence = .init(lifetime: lifetime, isOwned: true, statusKnown: true, statusRevision: 1,
            capabilityRevision: UUID(), capabilities: .init(actions: [.load, .resume, .seek, .next, .previous, .pause, .stop], queue: .supported), bindings: bindings)
        try producer.activate(evidence)
        if registerOwner { self.registerOwner() }
    }

    func registerOwner() {
        sourceRegistrationID = UUID()
        producer.registerSourceOwner(.init(metadata: { [unowned self] entry in
            metadataVisits.append(entry.id); metadataHook?()
            guard !missingMetadata.contains(entry.id), let base = baseOccurrences.first(where: { $0.id == entry.id }) else { return nil }
            return try NetworkReceiverOccurrence(entry: entry, recording: base.recording,
                owner: .init(context: base.owner.context, principal: base.owner.principal, lifetimeID: ownerLifetime))
        }, admit: { [unowned self] occurrence in
            admissions.append(occurrence.id); try await admissionHook?(occurrence)
            guard permitted.contains(occurrence.id), let id = offerIDs[occurrence.id] else { return nil }
            return .init(occurrence: occurrence, offerID: id)
        }, isCurrent: { [unowned self] occurrence, offer in
            currentHook?()
            return occurrence.owner.lifetimeID == ownerLifetime && (offer == nil || permitted.contains(occurrence.id))
        }), id: sourceRegistrationID)
    }

    func prepare(_ command: NetworkReceiverCommand = .load, offerNext: UUID? = nil) async throws -> NetworkReceiverPreparedCommand {
        let original = evidence
        return try await producer.prepare(command, offerNext: offerNext) { lifetime in
            guard original.lifetime == lifetime else { throw NetworkReceiverProducerIssue.staleCapture }
            return original
        }
    }
    func updatedEvidence(status: UInt64) -> NetworkReceiverProducerEvidence {
        .init(lifetime: evidence.lifetime, isOwned: evidence.isOwned, statusKnown: evidence.statusKnown,
              statusRevision: status, capabilityRevision: evidence.capabilityRevision,
              capabilities: evidence.capabilities, bindings: evidence.bindings)
    }
    func activate(epoch: UInt64) throws {
        let old = evidence.lifetime
        let lifetime = try NetworkReceiverLifetime(authorityID: old.authorityID, receiverID: old.receiverID,
            routeID: old.routeID, sessionID: old.sessionID, epoch: epoch, provider: old.provider)
        evidence = .init(lifetime: lifetime, isOwned: true, statusKnown: true, statusRevision: 1,
            capabilityRevision: UUID(), capabilities: evidence.capabilities, bindings: evidence.bindings)
        try producer.activate(evidence)
    }
}
