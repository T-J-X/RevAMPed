import Foundation
import RevAMPedDomain
import Testing
@testable import PlaybackKit

@Suite struct NetworkReceiverAdmissionTests {
    @Test func repeatedRecordingsRetainCanonicalOrderAndDistinctOccurrences() throws {
        let fixture = try ReceiverFixture()
        let snapshot = try fixture.snapshot()
        let before = snapshot
        #expect(snapshot.source?.occurrences.map(\.id) == [rid(100), rid(101), rid(102)])
        #expect(snapshot.source?.occurrences[0].recording == snapshot.source?.occurrences[2].recording)
        let command = try NetworkReceiverAdmission.capture(.next(rid(102)), in: snapshot, sequence: 1)
        var ledger = NetworkReceiverCommandLedger(lifetime: snapshot.lifetime)
        let receipt = try ledger.admit(command, current: snapshot)
        try ledger.consumeDispatchAdmission(receipt, current: snapshot)
        let fresh = try fixture.snapshot(status: 2)
        let observation = try fixture.observation(target: 2, status: 2, state: .loaded)
        #expect(try ledger.observe(observation, for: receipt, current: fresh) == .matchingReportedState(.loaded))
        #expect(!ledger.hasPendingCommand && snapshot == before)
        #expect(fresh.source?.currentOccurrenceID == rid(100)) // Helper never advances the actual queue.
    }

    @Test func declaredSourceConsistencySeparatesDevicePersonAndBootstrap() throws {
        let device = try ReceiverFixture()
        let source = try #require(try device.snapshot().source)
        #expect(throws: NetworkReceiverAdmissionIssue.invalidSource) {
            try NetworkReceiverSourceSnapshot(context: .device(.init(rawValue: rid(900))), principal: nil,
                lifetimeID: rid(10), queueRevision: rid(11), currentOccurrenceID: rid(100), occurrences: source.occurrences)
        }
        let plex = try ReceiverFixture(person: "fixture-private-person", bootstrap: "fixture-bootstrap")
        let snapshot = try plex.snapshot()
        let principal = try #require(snapshot.source?.principal)
        #expect(throws: NetworkReceiverAdmissionIssue.invalidSource) {
            try NetworkReceiverSourceSnapshot(context: .plex(.init(account: principal.bootstrapAccountID,
                server: "fixture-server", library: "fixture-library")), principal: principal,
                lifetimeID: rid(10), queueRevision: rid(11), currentOccurrenceID: rid(100), occurrences: plex.occurrences)
        }
        let wrong = try PlexListeningPrincipal(bootstrapAccountID: "other-bootstrap", personID: principal.personID)
        #expect(throws: NetworkReceiverAdmissionIssue.invalidSource) {
            try NetworkReceiverSourceSnapshot(context: try #require(snapshot.source).context, principal: wrong,
                lifetimeID: rid(10), queueRevision: rid(11), currentOccurrenceID: rid(100), occurrences: plex.occurrences)
        }
        #expect(throws: Never.self) { try NetworkReceiverAdmission.capture(.load, in: snapshot, sequence: 1) }
    }

    @Test(arguments: SourceChange.allCases)
    func sourceQueuePersonAndOccurrenceChangesCannotRestampOldCapture(change: SourceChange) throws {
        let fixture = try ReceiverFixture(person: "fixture-person-a", bootstrap: "fixture-bootstrap-a")
        let original = try fixture.snapshot()
        let capture = try NetworkReceiverAdmission.capture(.load, in: original, sequence: 1)
        let current: NetworkReceiverCommandSnapshot
        switch change {
        case .lifetime: current = try fixture.snapshot(sourceEpoch: 20)
        case .queue: current = try fixture.snapshot(queueRevision: 21)
        case .current: current = try fixture.snapshot(current: 2)
        case .person: current = try ReceiverFixture(person: "fixture-person-b", bootstrap: "fixture-bootstrap-a").snapshot()
        case .bootstrap: current = try ReceiverFixture(person: "fixture-person-a", bootstrap: "fixture-bootstrap-b").snapshot()
        case .rendition: current = try ReceiverFixture(person: "fixture-person-a", bootstrap: "fixture-bootstrap-a", originalEvidence: true).snapshot()
        }
        #expect(throws: (any Error).self) { try NetworkReceiverAdmission.check(capture, against: current) }
        // Same visible person/library labels returning with a different producer lifetime stay stale.
        let returned = try fixture.snapshot(sourceEpoch: 30)
        #expect(throws: NetworkReceiverAdmissionIssue.staleSource) { try NetworkReceiverAdmission.check(capture, against: returned) }
    }

    @Test func receiverSessionAndRouteABARejectOldCommandsAndCallbacks() throws {
        let fixture = try ReceiverFixture()
        let original = try fixture.snapshot()
        let capture = try NetworkReceiverAdmission.capture(.load, in: original, sequence: 1)
        var ledger = NetworkReceiverCommandLedger(lifetime: original.lifetime)
        let receipt = try ledger.admit(capture, current: original)
        try ledger.consumeDispatchAdmission(receipt, current: original)
        let second = try fixture.snapshot(epoch: 2, route: 42, mediaSession: 200)
        try ledger.activate(second.lifetime)
        let returned = try fixture.snapshot(epoch: 3) // Reused provider IDs with a fresh supplied lifetime.
        try ledger.activate(returned.lifetime)
        #expect(throws: NetworkReceiverAdmissionIssue.staleLifetime) { try ledger.admit(capture, current: returned) }
        #expect(throws: NetworkReceiverAdmissionIssue.staleLifetime) {
            try ledger.observe(fixture.observation(status: 2, state: .loaded), for: receipt, current: fixture.snapshot(status: 2))
        }
        #expect(throws: NetworkReceiverAdmissionIssue.staleLifetime) { try ledger.activate(original.lifetime) }
        #expect(throws: NetworkReceiverAdmissionIssue.staleLifetime) {
            try ledger.activate(fixture.snapshot(epoch: 4, authority: 99).lifetime)
        }
        let fresh = try NetworkReceiverAdmission.capture(.load, in: returned, sequence: 1)
        #expect(throws: Never.self) { try ledger.admit(fresh, current: returned) }
    }

    @Test func sourceRetirementStillPermitsOwnedSessionPauseAndStop() throws {
        let fixture = try ReceiverFixture()
        let retiredSource = try fixture.snapshot(includeSource: false)
        #expect(throws: NetworkReceiverAdmissionIssue.staleSource) {
            try NetworkReceiverAdmission.capture(.load, in: retiredSource, sequence: 1)
        }
        for command in [NetworkReceiverCommand.pause, .stop] {
            let capture = try NetworkReceiverAdmission.capture(command, in: retiredSource, sequence: 1)
            var ledger = NetworkReceiverCommandLedger(lifetime: retiredSource.lifetime)
            let receipt = try ledger.admit(capture, current: retiredSource)
            try ledger.consumeDispatchAdmission(receipt, current: retiredSource)
            #expect(ledger.hasPendingCommand)
            #expect(throws: NetworkReceiverAdmissionIssue.receiverRetired) {
                try NetworkReceiverAdmission.check(capture, against: fixture.snapshot(includeSource: false, owned: false))
            }
            ledger.retire()
            #expect(throws: NetworkReceiverAdmissionIssue.receiverRetired) { try ledger.acknowledge(receipt) }
            #expect(throws: NetworkReceiverAdmissionIssue.receiverRetired) { try ledger.activate(retiredSource.lifetime) }
        }
    }

    @Test func orderedMappingsRejectDuplicatesMissingCurrentAndOverflowWholeSnapshot() throws {
        let fixture = try ReceiverFixture()
        let original = try fixture.snapshot()
        let source = try #require(original.source)
        #expect(throws: NetworkReceiverAdmissionIssue.invalidQueue) {
            try fixture.source(occurrences: [fixture.occurrences[0], fixture.occurrences[0]])
        }
        #expect(throws: NetworkReceiverAdmissionIssue.missingOccurrence) { try fixture.source(current: 999) }
        let repeatedItems = try [NetworkReceiverItemBinding(occurrenceID: rid(100), itemID: 1),
            NetworkReceiverItemBinding(occurrenceID: rid(101), itemID: 1),
            NetworkReceiverItemBinding(occurrenceID: rid(102), itemID: 3)]
        #expect(throws: NetworkReceiverAdmissionIssue.invalidMapping) { try fixture.snapshot(bindings: repeatedItems) }
        #expect(throws: NetworkReceiverAdmissionIssue.invalidMapping) { try fixture.snapshot(bindings: Array(original.bindings.reversed())) }
        #expect(throws: NetworkReceiverAdmissionIssue.invalidMapping) { try NetworkReceiverItemBinding(occurrenceID: rid(100), itemID: 0) }
        let many = try (0..<1_024).map { try fixture.occurrence(id: rid(1_000 + $0), recording: source.occurrences[0].recording, duration: nil) }
        let bounded = try fixture.source(currentID: rid(1_000), occurrences: many)
        #expect(bounded.occurrences.count == 1_024 && many.count == 1_024)
        let mappings = try many.enumerated().map { try NetworkReceiverItemBinding(occurrenceID: $0.element.id, itemID: UInt64($0.offset + 1)) }
        #expect(try fixture.snapshot(sourceOverride: bounded, bindings: mappings).bindings.count == 1_024)
        let overflow = many + [try fixture.occurrence(id: rid(3_000), recording: many[0].recording, duration: nil)]
        #expect(throws: NetworkReceiverAdmissionIssue.queueCapacity) { try fixture.source(currentID: rid(1_000), occurrences: overflow) }
        #expect(overflow.count == 1_025 && original.source?.occurrences == fixture.occurrences)
    }

    @Test func unknownCapabilitiesAndUPnPInstanceDoNotBecomeQueueActions() throws {
        let fixture = try ReceiverFixture()
        let unknown = try fixture.snapshot(capabilities: .init(actions: nil, queue: .unknown))
        #expect(throws: NetworkReceiverAdmissionIssue.unknownCapability) { try NetworkReceiverAdmission.capture(.load, in: unknown, sequence: 1) }
        let upnp = try fixture.snapshot(provider: .upnp(transport: .init(serviceID: rid(23), kind: .avTransport,
            instanceID: 0, zeroEvidence: .protocolDefaultWithoutPreparation), rendering: nil),
            capabilities: .init(actions: [.load, .next, .pause, .stop], queue: .unknown))
        #expect(upnp.bindings.count == 1 && upnp.bindings[0].itemID == nil)
        #expect(throws: NetworkReceiverAdmissionIssue.unknownCapability) { try NetworkReceiverAdmission.capture(.next(rid(102)), in: upnp, sequence: 1) }
        #expect(throws: Never.self) { try NetworkReceiverAdmission.capture(.load, in: upnp, sequence: 1) }
        let refused = try fixture.snapshot(capabilities: .init(actions: [.load, .previous], queue: .unsupported))
        #expect(throws: NetworkReceiverAdmissionIssue.unsupportedCommand) { try NetworkReceiverAdmission.capture(.previous(rid(102)), in: refused, sequence: 1) }
        #expect(throws: NetworkReceiverAdmissionIssue.unsupportedCommand) { try NetworkReceiverAdmission.capture(.seek(0), in: refused, sequence: 1) }
    }

    @Test(arguments: [Double.nan, Double.infinity, -Double.infinity, -1, 121])
    func seekRejectsNonfiniteAndOutOfKnownDuration(position: Double) throws {
        let fixture = try ReceiverFixture()
        #expect(throws: NetworkReceiverAdmissionIssue.invalidParameter) {
            try NetworkReceiverAdmission.capture(.seek(position), in: fixture.snapshot(), sequence: 1)
        }
    }

    @Test func seekKnownBoundariesPassAndUnknownDurationRefuses() throws {
        let fixture = try ReceiverFixture()
        for position in [0.0, 120.0] {
            #expect(throws: Never.self) { try NetworkReceiverAdmission.capture(.seek(position), in: fixture.snapshot(), sequence: 1) }
        }
        let unknown = try ReceiverFixture(duration: nil)
        #expect(throws: NetworkReceiverAdmissionIssue.invalidParameter) {
            try NetworkReceiverAdmission.capture(.seek(0), in: unknown.snapshot(), sequence: 1)
        }
        #expect(throws: NetworkReceiverAdmissionIssue.invalidParameter) {
            try fixture.occurrence(id: rid(100), recording: fixture.occurrences[0].recording, duration: .nan)
        }
    }

    @Test(arguments: [Double.nan, Double.infinity, -Double.infinity, -0.1, 1.1])
    func volumeRequiresFiniteActualProviderRange(value: Double) throws {
        let fixture = try ReceiverFixture()
        #expect(throws: NetworkReceiverAdmissionIssue.invalidParameter) {
            try NetworkReceiverAdmission.capture(.volume(value), in: fixture.snapshot(), sequence: 1)
        }
    }

    @Test func volumeBoundaryAndUnknownRangeControlsAreIndependentOfEQ() throws {
        let fixture = try ReceiverFixture()
        for value in [0.0, 1.0] {
            #expect(throws: Never.self) { try NetworkReceiverAdmission.capture(.volume(value), in: fixture.snapshot(), sequence: 1) }
        }
        #expect(throws: NetworkReceiverAdmissionIssue.invalidParameter) { try NetworkReceiverVolumeRange(minimum: 1, maximum: 0) }
        #expect(throws: NetworkReceiverAdmissionIssue.invalidParameter) { try NetworkReceiverVolumeRange(minimum: .nan, maximum: 1) }
        let unknown = try fixture.snapshot(capabilities: .init(actions: [.volume], queue: .unsupported))
        #expect(throws: NetworkReceiverAdmissionIssue.unknownCapability) { try NetworkReceiverAdmission.capture(.volume(0), in: unknown, sequence: 1) }
    }

    @Test func finalDispatchRechecksStatusAndCapabilityEvidence() throws {
        let fixture = try ReceiverFixture()
        let original = try fixture.snapshot()
        let capture = try NetworkReceiverAdmission.capture(.load, in: original, sequence: 1)
        for changed in [try fixture.snapshot(status: 2), try fixture.snapshot(capabilityRevision: 33)] {
            var ledger = NetworkReceiverCommandLedger(lifetime: original.lifetime)
            let receipt = try ledger.admit(capture, current: original)
            #expect(throws: NetworkReceiverAdmissionIssue.staleEvidence) { try ledger.consumeDispatchAdmission(receipt, current: changed) }
            #expect(try ledger.abandon(receipt) == .notInvoked)
        }
        #expect(throws: NetworkReceiverAdmissionIssue.staleEvidence) {
            try NetworkReceiverAdmission.capture(.load, in: fixture.snapshot(statusKnown: false), sequence: 1)
        }
    }

    @Test(arguments: ReceiverSuspension.allCases)
    func finiteAwaitAndAdmissionReentryCannotDispatchStaleLifetime(stage: ReceiverSuspension) async throws {
        let fixture = try ReceiverFixture()
        let original = try fixture.snapshot()
        let changed = try fixture.snapshot(epoch: 2)
        let spy = ReceiverDispatchFixture(initial: original)
        let result = try await spy.attempt(replacingAt: stage, with: changed)
        #expect(result.dispatchCount == 0 && result.outcome == .notInvoked)
        #expect(result.trace.last == "fresh structural dispatch check")
        let positive = ReceiverDispatchFixture(initial: original)
        #expect(try await positive.attempt(replacingAt: nil, with: changed).dispatchCount == 1)
        #expect(original == (try fixture.snapshot()))
    }

    @Test func acknowledgementIsNotAReceiverStateAndCannotReleasePendingEffect() throws {
        let fixture = try ReceiverFixture()
        let original = try fixture.snapshot()
        var ledger = NetworkReceiverCommandLedger(lifetime: original.lifetime)
        let receipt = try ledger.admit(NetworkReceiverAdmission.capture(.load, in: original, sequence: 1), current: original)
        try ledger.consumeDispatchAdmission(receipt, current: original)
        #expect(try ledger.acknowledge(receipt) == .requestAcknowledged)
        #expect(ledger.hasPendingCommand && ledger.lastOutcome == nil)
        #expect(throws: NetworkReceiverAdmissionIssue.receiptAlreadyConsumed) { try ledger.acknowledge(receipt) }
        #expect(throws: NetworkReceiverAdmissionIssue.pendingCommand) {
            try ledger.admit(NetworkReceiverAdmission.capture(.load, in: original, sequence: 2), current: original)
        }
        #expect(try ledger.observe(fixture.observation(status: 2, state: .loaded), for: receipt,
                                   current: fixture.snapshot(status: 2)) == .matchingReportedState(.loaded))
    }

    @Test(arguments: ["cancelled", "timeout", "sender tracking lost"])
    func ambiguousLoadNeverBecomesReplayableAfterLateReportedEffect(reason: String) throws {
        let fixture = try ReceiverFixture()
        let original = try fixture.snapshot()
        var ledger = NetworkReceiverCommandLedger(lifetime: original.lifetime)
        let receipt = try ledger.admit(NetworkReceiverAdmission.capture(.load, in: original, sequence: 1), current: original)
        try ledger.consumeDispatchAdmission(receipt, current: original)
        #expect(!reason.isEmpty)
        #expect(try ledger.abandon(receipt) == .uncertain)
        let fresh = try fixture.snapshot(status: 2)
        let observation = try fixture.observation(status: 2, state: .loaded)
        #expect(try ledger.observe(observation, for: receipt, current: fresh) == .uncertainWithReportedState(.loaded))
        #expect(throws: NetworkReceiverAdmissionIssue.uncertainCommand) {
            try ledger.admit(NetworkReceiverAdmission.capture(.load, in: fresh, sequence: 2), current: fresh)
        }
        #expect(throws: NetworkReceiverAdmissionIssue.receiptAlreadyConsumed) { try ledger.observe(observation, for: receipt, current: fresh) }
        #expect(throws: NetworkReceiverAdmissionIssue.invalidReceipt) { try ledger.acknowledge(receipt) }
    }

    @Test func consumedSequenceCannotReplayAndSameActivationDoesNotResetHighwater() throws {
        let fixture = try ReceiverFixture()
        let original = try fixture.snapshot()
        var ledger = NetworkReceiverCommandLedger(lifetime: original.lifetime)
        let receipt = try ledger.admit(NetworkReceiverAdmission.capture(.load, in: original, sequence: 1), current: original)
        try ledger.consumeDispatchAdmission(receipt, current: original)
        #expect(throws: NetworkReceiverAdmissionIssue.dispatchAlreadyConsumed) { try ledger.consumeDispatchAdmission(receipt, current: original) }
        let fresh = try fixture.snapshot(status: 2)
        _ = try ledger.observe(fixture.observation(status: 2, state: .loaded), for: receipt, current: fresh)
        try ledger.activate(original.lifetime)
        #expect(throws: NetworkReceiverAdmissionIssue.receiptAlreadyConsumed) {
            try ledger.admit(NetworkReceiverAdmission.capture(.load, in: fresh, sequence: 1), current: fresh)
        }
        #expect(throws: NetworkReceiverAdmissionIssue.receiptAlreadyConsumed) {
            try ledger.observe(fixture.observation(status: 2, state: .loaded), for: receipt, current: fresh)
        }
        #expect(throws: NetworkReceiverAdmissionIssue.invalidSequence) { try NetworkReceiverAdmission.capture(.load, in: fresh, sequence: 0) }
        #expect(throws: NetworkReceiverAdmissionIssue.sequenceExhausted) { try NetworkReceiverAdmission.capture(.load, in: fresh, sequence: .max) }
        #expect(throws: Never.self) { try ledger.admit(NetworkReceiverAdmission.capture(.load, in: fresh, sequence: 2), current: fresh) }
    }

    @Test(arguments: ObservationChange.allCases)
    func callbackMappingAndOperationMustMatchOriginalReceipt(change: ObservationChange) throws {
        let fixture = try ReceiverFixture()
        let original = try fixture.snapshot()
        var ledger = NetworkReceiverCommandLedger(lifetime: original.lifetime)
        let operation = rid(500)
        let receipt = try ledger.admit(NetworkReceiverAdmission.capture(.load, in: original, sequence: 1, operationID: operation), current: original)
        try ledger.consumeDispatchAdmission(receipt, current: original)
        let fresh = try fixture.snapshot(status: 2)
        let bad = try fixture.observation(status: change == .status ? 1 : 2,
            state: change == .state ? .playing : .loaded,
            operation: change == .operation ? rid(501) : operation,
            sequence: change == .sequence ? 2 : 1,
            occurrence: change == .occurrence ? rid(102) : rid(100),
            recording: change == .recording ? fixture.occurrences[1].recording : fixture.occurrences[0].recording,
            item: change == .item ? 2 : 1,
            lifetime: change == .session ? fixture.snapshot(epoch: 2, mediaSession: 200).lifetime : original.lifetime)
        #expect(throws: NetworkReceiverAdmissionIssue.unmatchedObservation) { try ledger.observe(bad, for: receipt, current: fresh) }
        #expect(ledger.hasPendingCommand)
        #expect(try ledger.observe(fixture.observation(status: 2, state: .loaded, operation: operation),
                                   for: receipt, current: fresh) == .matchingReportedState(.loaded))
    }

    @Test func uncertainStopKeepsReportedStateUnconfirmedAndRefusesNewEffects() throws {
        let fixture = try ReceiverFixture()
        let original = try fixture.snapshot(includeSource: false)
        var ledger = NetworkReceiverCommandLedger(lifetime: original.lifetime)
        let receipt = try ledger.admit(NetworkReceiverAdmission.capture(.stop, in: original, sequence: 1), current: original)
        try ledger.consumeDispatchAdmission(receipt, current: original)
        #expect(try ledger.acknowledge(receipt) == .requestAcknowledged)
        #expect(ledger.hasPendingCommand && ledger.lastOutcome == nil)
        #expect(try ledger.abandon(receipt) == .uncertain)
        #expect(ledger.lastOutcome == .uncertain)
        #expect(throws: NetworkReceiverAdmissionIssue.uncertainCommand) {
            try ledger.admit(NetworkReceiverAdmission.capture(.stop, in: original, sequence: 2), current: original)
        }
        let fresh = try fixture.snapshot(includeSource: false, status: 2)
        #expect(try ledger.observe(fixture.observation(status: 2, state: .stopped, sourceScoped: false),
                                   for: receipt, current: fresh) == .uncertainWithReportedState(.stopped))
        // This is a reported fact only. No local-play command, permission or automatic resume exists.
        #expect(throws: NetworkReceiverAdmissionIssue.uncertainCommand) {
            try ledger.admit(NetworkReceiverAdmission.capture(.pause, in: fresh, sequence: 2), current: fresh)
        }
    }

    @Test func unknownReportedStopDoesNotSettleAndPreDispatchCancelIsDistinct() throws {
        let fixture = try ReceiverFixture()
        let original = try fixture.snapshot(includeSource: false)
        var ledger = NetworkReceiverCommandLedger(lifetime: original.lifetime)
        let beforeDispatch = try ledger.admit(NetworkReceiverAdmission.capture(.stop, in: original, sequence: 1), current: original)
        #expect(try ledger.abandon(beforeDispatch) == .notInvoked)
        let receipt = try ledger.admit(NetworkReceiverAdmission.capture(.stop, in: original, sequence: 2), current: original)
        try ledger.consumeDispatchAdmission(receipt, current: original)
        let fresh = try fixture.snapshot(includeSource: false, status: 2)
        #expect(throws: NetworkReceiverAdmissionIssue.unmatchedObservation) {
            try ledger.observe(fixture.observation(status: 2, state: .unknown, sequence: 2, sourceScoped: false), for: receipt, current: fresh)
        }
        #expect(ledger.hasPendingCommand)
        #expect(try ledger.observe(fixture.observation(status: 2, state: .stopped, sequence: 2, sourceScoped: false),
                                   for: receipt, current: fresh) == .matchingReportedState(.stopped))
        #expect(throws: NetworkReceiverAdmissionIssue.receiptAlreadyConsumed) {
            try ledger.observe(fixture.observation(status: 2, state: .stopped, sequence: 2, sourceScoped: false), for: receipt, current: fresh)
        }
    }

    @Test func foreignLedgerReceiptWithIdenticalValuesCannotReplaceOwnReceipt() throws {
        let fixture = try ReceiverFixture()
        let original = try fixture.snapshot()
        let capture = try NetworkReceiverAdmission.capture(.load, in: original, sequence: 1)
        var canonical = NetworkReceiverCommandLedger(lifetime: original.lifetime)
        var foreign = NetworkReceiverCommandLedger(lifetime: original.lifetime)
        let actual = try canonical.admit(capture, current: original)
        let substitute = try foreign.admit(capture, current: original)
        #expect(actual != substitute)
        #expect(throws: NetworkReceiverAdmissionIssue.invalidReceipt) { try canonical.consumeDispatchAdmission(substitute, current: original) }
        #expect(throws: Never.self) { try canonical.consumeDispatchAdmission(actual, current: original) }
        #expect(canonical.hasPendingCommand && foreign.hasPendingCommand)
        #expect(original == (try fixture.snapshot()))
    }

    @Test func redactedDiagnosticsExposeNoCorrelationOrPrivateRecordingIdentity() throws {
        let fixture = try ReceiverFixture(person: "fixture-private-person", bootstrap: "fixture-private-bootstrap")
        let original = try fixture.snapshot()
        let capture = try NetworkReceiverAdmission.capture(.load, in: original, sequence: 1, operationID: rid(500))
        var ledger = NetworkReceiverCommandLedger(lifetime: original.lifetime)
        let receipt = try ledger.admit(capture, current: original)
        let observation = try fixture.observation(status: 2, state: .loaded)
        let diagnostic = [String(describing: capture), String(reflecting: capture), String(reflecting: receipt),
            String(reflecting: original), String(reflecting: observation), String(reflecting: ledger)].joined(separator: " ")
        for privateValue in ["fixture-private-person", "fixture-private-bootstrap", rid(100).uuidString,
                             rid(10).uuidString, rid(500).uuidString, "fixture-recording-a"] {
            #expect(!diagnostic.contains(privateValue))
        }
        #expect(Mirror(reflecting: receipt).children.map(\.label) == ["kind"])
        #expect(Mirror(reflecting: capture).children.map(\.label) == ["command"])
        #expect(original == (try fixture.snapshot()))
    }

    @Test func mixedCanonicalScopesKeepFullEntriesPoliciesAndRepeatedOrder() throws {
        let device = try ReceiverFixture()
        let plex = try ReceiverFixture(person: "mixed-person")
        let remote = try receiverOccurrence(id: rid(701), recording: plex.occurrences[0].recording,
            owner: plex.occurrences[0].owner, policy: .downloadedOnly)
        let entries = [device.occurrences[0], remote, device.occurrences[2]]
        let source = try NetworkReceiverSourceSnapshot(lifetimeID: rid(10), queueRevision: rid(11),
            currentOccurrenceID: entries[0].id, occurrences: entries)
        let current = try device.snapshot(sourceOverride: source, bindings: [.init(occurrenceID: entries[0].id, itemID: 1)],
            offers: [.init(occurrence: entries[0], offerID: rid(40))])
        #expect(current.source?.occurrences.map(\.entry) == entries.map(\.entry))
        #expect(current.source?.occurrences.map(\.id) == [rid(100), rid(701), rid(102)])
        #expect(current.source?.occurrences[1].entry.playbackPolicy == .downloadedOnly)
        #expect(current.source?.occurrences[0].recording == current.source?.occurrences[2].recording)
        #expect(throws: Never.self) { try NetworkReceiverAdmission.capture(.load, in: current, sequence: 1) }
        #expect(throws: NetworkReceiverAdmissionIssue.missingOccurrence) {
            try NetworkReceiverAdmission.capture(.next(rid(701)), in: current, sequence: 1)
        }
        #expect(source.occurrences == entries) // Unavailable future permission does not erase metadata.
    }

    @Test func perOccurrenceScopeAndFullTrackIdentityAreCheckedIndividually() throws {
        let device = try ReceiverFixture()
        let original = device.occurrences[0]
        let wrongDevice = NetworkReceiverSourceOwner(context: .device(.init(rawValue: rid(999))),
            principal: nil, lifetimeID: rid(10))
        #expect(throws: NetworkReceiverAdmissionIssue.invalidSource) {
            try NetworkReceiverOccurrence(entry: original.entry, recording: original.recording, owner: wrongDevice)
        }
        let plex = try ReceiverFixture(person: "mixed-person")
        let remote = plex.occurrences[0]
        let wrongPrincipal = try PlexListeningPrincipal(bootstrapAccountID: "other-bootstrap", personID: "mixed-person")
        #expect(throws: NetworkReceiverAdmissionIssue.invalidSource) {
            try NetworkReceiverOccurrence(entry: remote.entry, recording: remote.recording,
                owner: .init(context: remote.owner.context, principal: wrongPrincipal, lifetimeID: rid(10)))
        }
        var wrongTrack = original.entry.track
        wrongTrack = Track(id: remote.entry.track.id, title: wrongTrack.title, artist: wrongTrack.artist, album: wrongTrack.album)
        #expect(throws: NetworkReceiverAdmissionIssue.invalidSource) {
            try NetworkReceiverOccurrence(entry: .init(id: original.id, track: wrongTrack),
                recording: original.recording, owner: original.owner)
        }
        let recording = try #require({ () -> PlexListeningRecording? in
            if case .plex(let id) = remote.recording.recordingID { id } else { nil }
        }())
        let differentLibrary = try ListeningRecordingReference(recordingID: .plex(.init(principal: recording.principal,
            serverMachineID: recording.serverMachineID, libraryID: "other-library", recordingKey: recording.recordingKey)),
            representation: remote.recording.representation)
        let other = try receiverOccurrence(id: rid(702), recording: differentLibrary,
            owner: .init(context: .plex(.init(account: recording.principal.personID, server: recording.serverMachineID,
                library: "other-library")), principal: recording.principal, lifetimeID: rid(90)))
        let mixed = try NetworkReceiverSourceSnapshot(lifetimeID: rid(10), queueRevision: rid(11),
            currentOccurrenceID: remote.id, occurrences: [remote, other])
        #expect(mixed.occurrences.map(\.entry) == [remote.entry, other.entry])
    }

    @Test func perOccurrenceOwnerABAInvalidatesCaptureEvenWithIdenticalQueueRevision() throws {
        let fixture = try ReceiverFixture()
        let old = try fixture.snapshot()
        let capture = try NetworkReceiverAdmission.capture(.load, in: old, sequence: 1)
        var occurrences = fixture.occurrences
        let future = occurrences[1]
        occurrences[1] = try .init(entry: future.entry, recording: future.recording,
            owner: .init(context: future.owner.context, principal: future.owner.principal, lifetimeID: rid(80)))
        let changed = try fixture.snapshot(sourceOverride: fixture.source(occurrences: occurrences))
        #expect(throws: NetworkReceiverAdmissionIssue.staleSource) { try NetworkReceiverAdmission.check(capture, against: changed) }
        let current = occurrences[0]
        occurrences[0] = try .init(entry: current.entry, recording: current.recording,
            owner: .init(context: current.owner.context, principal: current.owner.principal, lifetimeID: rid(81)))
        let returned = try fixture.snapshot(sourceOverride: fixture.source(occurrences: occurrences))
        #expect(returned.source?.queueRevision == old.source?.queueRevision)
        #expect(returned.source?.occurrences.map(\.entry) == old.source?.occurrences.map(\.entry))
        #expect(throws: NetworkReceiverAdmissionIssue.staleSource) { try NetworkReceiverAdmission.check(capture, against: returned) }
    }

    @Test func boundedCurrentNextOffersPreserveFullQueueAndRejectRestampedPolicy() throws {
        let fixture = try ReceiverFixture()
        let original = try fixture.snapshot()
        let source = try #require(original.source)
        let currentOnly = [NetworkReceiverMediaOffer(occurrence: fixture.occurrences[0], offerID: rid(40))]
        let one = try fixture.snapshot(bindings: [.init(occurrenceID: rid(100), itemID: 1)], offers: currentOnly)
        #expect(one.source?.occurrences == fixture.occurrences && one.offers.count == 1)
        #expect(throws: NetworkReceiverAdmissionIssue.missingOccurrence) {
            try NetworkReceiverAdmission.capture(.next(rid(102)), in: one, sequence: 1)
        }
        #expect(throws: NetworkReceiverAdmissionIssue.invalidSource) {
            try fixture.snapshot(offers: fixture.occurrences.enumerated().map { .init(occurrence: $0.element, offerID: rid(40 + $0.offset)) })
        }
        #expect(throws: NetworkReceiverAdmissionIssue.invalidSource) { try fixture.snapshot(offers: [currentOnly[0], currentOnly[0]]) }
        let differentPolicy = try NetworkReceiverOccurrence(entry: .init(id: fixture.occurrences[0].id,
            track: fixture.occurrences[0].entry.track, playbackPolicy: .downloadedOnly),
            recording: fixture.occurrences[0].recording, owner: fixture.occurrences[0].owner)
        #expect(throws: NetworkReceiverAdmissionIssue.invalidSource) {
            try fixture.snapshot(offers: [.init(occurrence: differentPolicy, offerID: rid(40))])
        }
        let capture = try NetworkReceiverAdmission.capture(.load, in: original, sequence: 1)
        var entries = source.occurrences; entries[0] = differentPolicy
        let policySource = try fixture.source(occurrences: entries)
        #expect(throws: NetworkReceiverAdmissionIssue.staleSource) {
            try NetworkReceiverAdmission.check(capture, against: fixture.snapshot(sourceOverride: policySource))
        }
        #expect(source.occurrences.map(\.entry.playbackPolicy) == [.automatic, .automatic, .automatic])
    }

    @Test func initialCastLoadHasNoGuessedMediaIDsAndRequiresOriginalOperation() throws {
        let fixture = try InitialReceiverFixture()
        #expect(fixture.initial.lifetime.provider == .castApplication && fixture.initial.bindings.isEmpty)
        #expect(fixture.initial.source?.occurrences.count == 3 && fixture.initial.offers.count == 2)
        #expect(throws: NetworkReceiverAdmissionIssue.invalidReceipt) {
            try NetworkReceiverAdmission.capture(.load, in: fixture.initial, sequence: 1)
        }
        #expect(throws: NetworkReceiverAdmissionIssue.unsupportedCommand) {
            try NetworkReceiverAdmission.capture(.resume, in: fixture.initial, sequence: 1)
        }
        #expect(throws: NetworkReceiverAdmissionIssue.invalidMapping) {
            try fixture.native.snapshot(provider: .castApplication, bindings: [.init(occurrenceID: rid(100), itemID: 1)])
        }
        #expect(throws: NetworkReceiverAdmissionIssue.invalidLifetime) { try fixture.native.snapshot(mediaSession: 0) }
        var ledger = NetworkReceiverCommandLedger(lifetime: fixture.initial.lifetime)
        let receipt = try ledger.admit(fixture.capture(), current: fixture.initial)
        #expect(throws: NetworkReceiverAdmissionIssue.invalidReceipt) {
            try ledger.promoteInitialLoad(fixture.promotion(), for: receipt, current: fixture.media())
        }
        try ledger.consumeDispatchAdmission(receipt, current: fixture.initial)
        #expect(try ledger.acknowledge(receipt) == .requestAcknowledged && ledger.hasPendingCommand)
        #expect(ledger.lastOutcome == nil) // ACK never manufactures actual media status.
        let uncorrelatedStatus = try NetworkReceiverCommandObservation(lifetime: fixture.initial.lifetime, sequence: 1,
            operationID: rid(500), statusRevision: 2, occurrenceID: rid(100), recording: fixture.native.occurrences[0].recording,
            state: .loaded)
        #expect(throws: NetworkReceiverAdmissionIssue.unmatchedObservation) {
            try ledger.observe(uncorrelatedStatus, for: receipt, current: fixture.native.snapshot(provider: .castApplication, status: 2))
        }
        #expect(ledger.hasPendingCommand)
    }

    @Test func correlatedInitialLoadPromotionPreservesOneShotHistoryAndWholeQueue() throws {
        let fixture = try InitialReceiverFixture()
        var ledger = NetworkReceiverCommandLedger(lifetime: fixture.initial.lifetime)
        let receipt = try ledger.admit(fixture.capture(), current: fixture.initial)
        try ledger.consumeDispatchAdmission(receipt, current: fixture.initial)
        let actual = try fixture.media()
        #expect(try ledger.promoteInitialLoad(fixture.promotion(), for: receipt, current: actual) == .matchingReportedState(.loaded))
        #expect(!ledger.hasPendingCommand && ledger.lastOutcome == .matchingReportedState(.loaded))
        #expect(actual.source?.occurrences == fixture.initial.source?.occurrences)
        #expect(actual.bindings.map(\.occurrenceID) == [rid(100), rid(102)])
        #expect(throws: (any Error).self) { try ledger.promoteInitialLoad(fixture.promotion(), for: receipt, current: actual) }
        try ledger.activate(actual.lifetime)
        #expect(throws: NetworkReceiverAdmissionIssue.receiptAlreadyConsumed) {
            try ledger.admit(NetworkReceiverAdmission.capture(.load, in: actual, sequence: 1), current: actual)
        }
        #expect(throws: Never.self) {
            try ledger.admit(NetworkReceiverAdmission.capture(.load, in: actual, sequence: 2), current: actual)
        }
    }

    @Test func initialCurrentOnlyUnknownQueuePromotesWithoutAuthorizingFutureMusic() throws {
        let fixture = try ReceiverFixture()
        let offer = NetworkReceiverMediaOffer(occurrence: fixture.occurrences[0], offerID: rid(40))
        let caps = NetworkReceiverCapabilities(actions: [.load], queue: .unknown)
        let initial = try fixture.snapshot(provider: .castApplication, capabilities: caps, offers: [offer])
        let current = try fixture.snapshot(mediaSession: 400, status: 2, capabilities: caps,
            bindings: [.init(occurrenceID: rid(100), itemID: 81)], offers: [offer])
        let capture = try NetworkReceiverAdmission.capture(.load, in: initial, sequence: 1, operationID: rid(500))
        var ledger = NetworkReceiverCommandLedger(lifetime: initial.lifetime)
        let receipt = try ledger.admit(capture, current: initial)
        try ledger.consumeDispatchAdmission(receipt, current: initial)
        let promotion = try NetworkReceiverInitialLoadPromotion(originalLifetime: initial.lifetime,
            mediaLifetime: current.lifetime, sequence: 1, operationID: rid(500), statusRevision: 2,
            items: [.init(offerID: rid(40), occurrenceID: rid(100), itemID: 81)])
        #expect(try ledger.promoteInitialLoad(promotion, for: receipt, current: current) == .matchingReportedState(.loaded))
        #expect(current.source?.occurrences == fixture.occurrences && current.bindings.count == 1)
        let unknownNext = try fixture.snapshot(provider: .castApplication, capabilities: caps)
        #expect(throws: NetworkReceiverAdmissionIssue.unknownCapability) {
            try NetworkReceiverAdmission.capture(.load, in: unknownNext, sequence: 1, operationID: rid(500))
        }
    }

    @Test(arguments: InitialPromotionChange.allCases)
    func initialPromotionMustMatchOriginalOperationOffersAndApplication(change: InitialPromotionChange) throws {
        let fixture = try InitialReceiverFixture()
        var ledger = NetworkReceiverCommandLedger(lifetime: fixture.initial.lifetime)
        let receipt = try ledger.admit(fixture.capture(), current: fixture.initial)
        try ledger.consumeDispatchAdmission(receipt, current: fixture.initial)
        let validItems = try fixture.items()
        let items: [NetworkReceiverPromotedItem]
        switch change {
        case .offerTag: items = try [.init(offerID: rid(999), occurrenceID: rid(100), itemID: 81), validItems[1]]
        case .partial: items = [validItems[0]]
        case .reordered: items = Array(validItems.reversed())
        default: items = validItems
        }
        let media = try fixture.media(route: change == .route ? 99 : 4, epoch: change == .epoch ? 2 : 1,
            session: change == .application ? 99 : 5, receiver: change == .receiver ? 99 : 2)
        let promotion = try NetworkReceiverInitialLoadPromotion(originalLifetime: fixture.initial.lifetime,
            mediaLifetime: media.lifetime, sequence: change == .sequence ? 2 : 1,
            operationID: change == .operation ? rid(999) : rid(500), statusRevision: change == .status ? 1 : 2, items: items)
        #expect(throws: NetworkReceiverAdmissionIssue.unmatchedObservation) {
            try ledger.promoteInitialLoad(promotion, for: receipt, current: media)
        }
        #expect(ledger.hasPendingCommand && ledger.lastOutcome == nil)
        #expect(try ledger.promoteInitialLoad(fixture.promotion(), for: receipt, current: fixture.media()) == .matchingReportedState(.loaded))
    }

    @Test func initialPromotionRejectsDuplicateMappingsAndForeignReceipt() throws {
        let fixture = try InitialReceiverFixture()
        let items = try fixture.items()
        #expect(throws: NetworkReceiverAdmissionIssue.invalidMapping) {
            try NetworkReceiverInitialLoadPromotion(originalLifetime: fixture.initial.lifetime, mediaLifetime: fixture.media().lifetime,
                sequence: 1, operationID: rid(500), statusRevision: 2, items: [items[0], items[0]])
        }
        var canonical = NetworkReceiverCommandLedger(lifetime: fixture.initial.lifetime)
        var foreign = NetworkReceiverCommandLedger(lifetime: fixture.initial.lifetime)
        let own = try canonical.admit(fixture.capture(), current: fixture.initial)
        let substitute = try foreign.admit(fixture.capture(), current: fixture.initial)
        try canonical.consumeDispatchAdmission(own, current: fixture.initial)
        try foreign.consumeDispatchAdmission(substitute, current: fixture.initial)
        #expect(throws: NetworkReceiverAdmissionIssue.invalidReceipt) {
            try canonical.promoteInitialLoad(fixture.promotion(), for: substitute, current: fixture.media())
        }
        #expect(throws: Never.self) { try canonical.promoteInitialLoad(fixture.promotion(), for: own, current: fixture.media()) }
    }

    @Test func timedOutInitialLoadPromotionKeepsUncertaintyAndCannotResetSequence() throws {
        let fixture = try InitialReceiverFixture()
        var ledger = NetworkReceiverCommandLedger(lifetime: fixture.initial.lifetime)
        let receipt = try ledger.admit(fixture.capture(), current: fixture.initial)
        try ledger.consumeDispatchAdmission(receipt, current: fixture.initial)
        #expect(try ledger.abandon(receipt) == .uncertain)
        let media = try fixture.media()
        let unrelated = try NetworkReceiverInitialLoadPromotion(originalLifetime: fixture.initial.lifetime,
            mediaLifetime: media.lifetime, sequence: 1, operationID: rid(999), statusRevision: 2, items: fixture.items())
        #expect(throws: NetworkReceiverAdmissionIssue.unmatchedObservation) {
            try ledger.promoteInitialLoad(unrelated, for: receipt, current: media)
        }
        #expect(ledger.lastOutcome == .uncertain)
        #expect(try ledger.promoteInitialLoad(fixture.promotion(), for: receipt, current: media) == .uncertainWithReportedState(.loaded))
        try ledger.activate(media.lifetime)
        #expect(throws: NetworkReceiverAdmissionIssue.uncertainCommand) {
            try ledger.admit(NetworkReceiverAdmission.capture(.load, in: media, sequence: 2), current: media)
        }
        #expect(throws: (any Error).self) { try ledger.promoteInitialLoad(fixture.promotion(), for: receipt, current: media) }
        #expect(ledger.lastOutcome == .uncertainWithReportedState(.loaded))
    }

    @Test func reconnectTakeoverAndChangedSourceRefuseOldInitialLoadStatus() throws {
        let fixture = try InitialReceiverFixture()
        var ledger = NetworkReceiverCommandLedger(lifetime: fixture.initial.lifetime)
        let receipt = try ledger.admit(fixture.capture(), current: fixture.initial)
        try ledger.consumeDispatchAdmission(receipt, current: fixture.initial)
        let takeover = try fixture.native.snapshot(mediaSession: 400, owned: false, status: 2,
            bindings: fixture.items().map { try .init(occurrenceID: $0.occurrenceID, itemID: $0.itemID) }, offers: fixture.initial.offers)
        #expect(throws: NetworkReceiverAdmissionIssue.receiverRetired) {
            try ledger.promoteInitialLoad(fixture.promotion(), for: receipt, current: takeover)
        }
        let changed = try fixture.native.snapshot(mediaSession: 400, sourceEpoch: 70, status: 2,
            bindings: fixture.items().map { try .init(occurrenceID: $0.occurrenceID, itemID: $0.itemID) }, offers: fixture.initial.offers)
        #expect(throws: NetworkReceiverAdmissionIssue.unmatchedObservation) {
            try ledger.promoteInitialLoad(fixture.promotion(), for: receipt, current: changed)
        }
        let reconnected = try fixture.native.snapshot(epoch: 2, route: 44, provider: .castApplication)
        try ledger.activate(reconnected.lifetime)
        #expect(throws: NetworkReceiverAdmissionIssue.staleLifetime) {
            try ledger.promoteInitialLoad(fixture.promotion(), for: receipt, current: fixture.media())
        }
        let sameVisibleRoute = try fixture.native.snapshot(epoch: 3, provider: .castApplication)
        try ledger.activate(sameVisibleRoute.lifetime)
        #expect(throws: NetworkReceiverAdmissionIssue.staleLifetime) {
            try ledger.promoteInitialLoad(fixture.promotion(), for: receipt, current: fixture.media())
        }
        #expect(!ledger.hasPendingCommand)
    }

    @Test func upnpRenderingControlCannotBorrowTransportIdentityOrInventChannel() throws {
        let fixture = try ReceiverFixture()
        let transport = try NetworkReceiverUPnPInstance(serviceID: rid(23), kind: .avTransport, instanceID: 3)
        #expect(throws: NetworkReceiverAdmissionIssue.invalidMapping) {
            try NetworkReceiverUPnPRenderingControl(instance: transport, channel: "Master", advertisedChannels: ["Master"])
        }
        let rendering = try NetworkReceiverUPnPInstance(serviceID: rid(24), kind: .renderingControl, instanceID: 17)
        #expect(throws: NetworkReceiverAdmissionIssue.invalidParameter) {
            try NetworkReceiverUPnPRenderingControl(instance: rendering, channel: "Invented", advertisedChannels: ["Master"])
        }
        let volume = try NetworkReceiverUPnPRenderingControl(instance: rendering, channel: "Master", advertisedChannels: ["Master", "LF"])
        let actual = try fixture.snapshot(provider: .upnp(transport: transport, rendering: volume),
            capabilities: .init(actions: [.load, .volume], queue: .unsupported, volume: .init(minimum: 0, maximum: 100)))
        #expect(throws: Never.self) { try NetworkReceiverAdmission.capture(.volume(50), in: actual, sequence: 1) }
        #expect(throws: Never.self) { try NetworkReceiverAdmission.capture(.load, in: actual, sequence: 1) }
        #expect(volume.instance.instanceID == 17 && transport.instanceID == 3)
    }

    @Test func upnpAbsentServicesZeroEvidenceAndChannelRetirementRemainExplicit() throws {
        let fixture = try ReceiverFixture()
        #expect(throws: NetworkReceiverAdmissionIssue.invalidParameter) {
            try NetworkReceiverUPnPInstance(serviceID: rid(23), kind: .avTransport, instanceID: 0)
        }
        let transport = try NetworkReceiverUPnPInstance(serviceID: rid(23), kind: .avTransport, instanceID: 0,
            zeroEvidence: .protocolDefaultWithoutPreparation)
        let noVolume = try fixture.snapshot(provider: .upnp(transport: transport, rendering: nil),
            capabilities: .init(actions: [.load, .volume], queue: .unsupported, volume: .init(minimum: 0, maximum: 1)))
        #expect(throws: NetworkReceiverAdmissionIssue.unknownCapability) { try NetworkReceiverAdmission.capture(.volume(0.5), in: noVolume, sequence: 1) }
        let rcs = try NetworkReceiverUPnPInstance(serviceID: rid(24), kind: .renderingControl, instanceID: 0,
            zeroEvidence: .connectionManagerAssigned)
        let master = try NetworkReceiverUPnPRenderingControl(instance: rcs, channel: "Master", advertisedChannels: ["Master", "LF"])
        let left = try NetworkReceiverUPnPRenderingControl(instance: rcs, channel: "LF", advertisedChannels: ["Master", "LF"])
        let caps = try NetworkReceiverCapabilities(actions: [.load, .volume], queue: .unsupported, volume: .init(minimum: 0, maximum: 1))
        let current = try fixture.snapshot(provider: .upnp(transport: nil, rendering: master), capabilities: caps)
        #expect(throws: NetworkReceiverAdmissionIssue.unknownCapability) { try NetworkReceiverAdmission.capture(.load, in: current, sequence: 1) }
        let capture = try NetworkReceiverAdmission.capture(.volume(0.5), in: current, sequence: 1)
        let changed = try fixture.snapshot(provider: .upnp(transport: nil, rendering: left), capabilities: caps)
        #expect(throws: NetworkReceiverAdmissionIssue.staleLifetime) { try NetworkReceiverAdmission.check(capture, against: changed) }
        #expect(current.source?.occurrences == fixture.occurrences)
    }
}

enum InitialPromotionChange: CaseIterable, Equatable, Sendable {
    case operation, sequence, route, application, receiver, epoch, status, offerTag, partial, reordered
}

private struct InitialReceiverFixture {
    let native: ReceiverFixture
    let initial: NetworkReceiverCommandSnapshot
    init() throws {
        native = try ReceiverFixture()
        initial = try native.snapshot(provider: .castApplication)
    }
    func capture() throws -> NetworkReceiverCommandCapture {
        try NetworkReceiverAdmission.capture(.load, in: initial, sequence: 1, operationID: rid(500))
    }
    func items() throws -> [NetworkReceiverPromotedItem] {
        try initial.offers.enumerated().map { try .init(offerID: $0.element.offerID, occurrenceID: $0.element.occurrence.id,
                                                        itemID: UInt64(81 + $0.offset)) }
    }
    func media(route: Int = 4, epoch: UInt64 = 1, session: Int = 5, receiver: Int = 2) throws -> NetworkReceiverCommandSnapshot {
        try native.snapshot(epoch: epoch, session: session, receiver: receiver, route: route, mediaSession: 400, status: 2,
            bindings: items().map { try .init(occurrenceID: $0.occurrenceID, itemID: $0.itemID) }, offers: initial.offers)
    }
    func promotion() throws -> NetworkReceiverInitialLoadPromotion {
        try .init(originalLifetime: initial.lifetime, mediaLifetime: media().lifetime, sequence: 1,
                  operationID: rid(500), statusRevision: 2, items: items())
    }
}

enum SourceChange: CaseIterable, Equatable, Sendable { case lifetime, queue, current, person, bootstrap, rendition }
enum ObservationChange: CaseIterable, Equatable, Sendable { case operation, sequence, session, status, occurrence, recording, item, state }
enum ReceiverSuspension: CaseIterable, Equatable, Sendable { case authorization, statusRead, admissionReentry }

/// Deterministic declared identity fixtures only; no bytes, authorization or receiver is verified.
private struct ReceiverFixture: Sendable {
    let context: MusicLibraryContext
    let principal: PlexListeningPrincipal?
    let occurrences: [NetworkReceiverOccurrence]
    init(person: String? = nil, bootstrap: String = "fixture-bootstrap", duration: Double? = 120,
         originalEvidence: Bool = false) throws {
        let evidence: ListeningRepresentationEvidence = originalEvidence
            ? .originalContent(try .init(sha256: String(repeating: "a", count: 64), bytes: 4)) : .unknown
        let a: ListeningRecordingReference
        let b: ListeningRecordingReference
        if let person {
            let principal = try PlexListeningPrincipal(bootstrapAccountID: bootstrap, personID: person)
            self.principal = principal
            context = .plex(.init(account: person, server: "fixture-server", library: "fixture-library"))
            a = try .init(recordingID: .plex(.init(principal: principal, serverMachineID: "fixture-server",
                libraryID: "fixture-library", recordingKey: "fixture-recording-a")), representation: .plexOriginal(partID: "fixture-part-a", evidence: evidence))
            b = try .init(recordingID: .plex(.init(principal: principal, serverMachineID: "fixture-server",
                libraryID: "fixture-library", recordingKey: "fixture-recording-b")), representation: .plexOriginal(partID: "fixture-part-b", evidence: evidence))
        } else {
            let library = DeviceLibraryID(rawValue: rid(3))
            self.principal = nil; context = .device(library)
            a = try .init(recordingID: .device(.init(libraryID: library, rawValue: rid(201))), representation: .deviceOriginal(evidence: evidence))
            b = try .init(recordingID: .device(.init(libraryID: library, rawValue: rid(202))), representation: .deviceOriginal(evidence: evidence))
        }
        let owner = NetworkReceiverSourceOwner(context: context, principal: self.principal, lifetimeID: rid(10))
        occurrences = try [receiverOccurrence(id: rid(100), recording: a, owner: owner, duration: duration),
                           receiverOccurrence(id: rid(101), recording: b, owner: owner, duration: duration),
                           receiverOccurrence(id: rid(102), recording: a, owner: owner, duration: duration)]
    }
    func occurrence(id: UUID, recording: ListeningRecordingReference, duration: Double?) throws -> NetworkReceiverOccurrence {
        try receiverOccurrence(id: id, recording: recording,
            owner: .init(context: context, principal: principal, lifetimeID: rid(10)), duration: duration)
    }
    func source(sourceEpoch: Int = 10, queueRevision: Int = 11, current: Int = 0,
                currentID: UUID? = nil, occurrences: [NetworkReceiverOccurrence]? = nil) throws -> NetworkReceiverSourceSnapshot {
        try .init(context: context, principal: principal, lifetimeID: rid(sourceEpoch), queueRevision: rid(queueRevision),
                  currentOccurrenceID: currentID ?? rid(100 + current), occurrences: occurrences ?? self.occurrences)
    }
    func snapshot(epoch: UInt64 = 1, session: Int = 5, receiver: Int = 2, route: Int = 4, authority: Int = 1, mediaSession: UInt64 = 100,
                  provider: NetworkReceiverProvider? = nil, sourceEpoch: Int = 10, queueRevision: Int = 11,
                  current: Int = 0, includeSource: Bool = true, owned: Bool = true, statusKnown: Bool = true,
                  status: UInt64 = 1, capabilityRevision: Int = 12, capabilities: NetworkReceiverCapabilities? = nil,
                  sourceOverride: NetworkReceiverSourceSnapshot? = nil,
                  bindings: [NetworkReceiverItemBinding]? = nil,
                  offers: [NetworkReceiverMediaOffer]? = nil) throws -> NetworkReceiverCommandSnapshot {
        let provider = provider ?? .cast(mediaSessionID: mediaSession)
        let caps: NetworkReceiverCapabilities = try capabilities ?? NetworkReceiverCapabilities(actions: Set([.load, .resume, .seek, .next, .previous, .pause, .stop, .volume]),
                                             queue: .supported, volume: .init(minimum: 0, maximum: 1))
        let source = try includeSource ? (sourceOverride ?? self.source(sourceEpoch: sourceEpoch, queueRevision: queueRevision, current: current)) : nil
        let mapped: [NetworkReceiverItemBinding]
        if let source, provider != .castApplication {
            let entries = caps.queue == .supported ? source.occurrences : source.occurrences.filter { $0.id == source.currentOccurrenceID }
            mapped = try entries.enumerated().map {
                try NetworkReceiverItemBinding(occurrenceID: $0.element.id, itemID: provider.kind == "cast" ? UInt64($0.offset + 1) : nil)
            }
        } else { mapped = [] }
        let offered: [NetworkReceiverMediaOffer]
        if let source, let currentOccurrence = source.occurrences.first(where: { $0.id == source.currentOccurrenceID }) {
            let next = source.occurrences.last(where: { $0.id != currentOccurrence.id })
            offered = [NetworkReceiverMediaOffer(occurrence: currentOccurrence, offerID: rid(40))] +
                (next.map { [NetworkReceiverMediaOffer(occurrence: $0, offerID: rid(41))] } ?? [])
        } else { offered = [] }
        return try .init(lifetime: .init(authorityID: rid(authority), receiverID: rid(receiver), routeID: rid(route),
            sessionID: rid(session), epoch: epoch, provider: provider), isOwned: owned, statusKnown: statusKnown,
            statusRevision: status, capabilityRevision: rid(capabilityRevision), capabilities: caps,
            source: source, bindings: bindings ?? mapped, offers: offers ?? offered)
    }
    func observation(target: Int = 0, status: UInt64, state: NetworkReceiverReportedState,
                     operation: UUID? = nil, sequence: UInt64 = 1, occurrence: UUID? = nil,
                     recording: ListeningRecordingReference? = nil, item: UInt64? = nil,
                     lifetime: NetworkReceiverLifetime? = nil, sourceScoped: Bool = true) throws -> NetworkReceiverCommandObservation {
        try .init(lifetime: lifetime ?? snapshot().lifetime, sequence: sequence, operationID: operation, statusRevision: status,
                  occurrenceID: sourceScoped ? (occurrence ?? occurrences[target].id) : nil,
                  recording: sourceScoped ? (recording ?? occurrences[target].recording) : nil,
                  itemID: sourceScoped ? (item ?? UInt64(target + 1)) : nil, state: state)
    }
}

/// Declared fixture metadata only; no permission, media bytes or receiver state is inferred.
private func receiverOccurrence(id: UUID, recording: ListeningRecordingReference, owner: NetworkReceiverSourceOwner,
                                duration: Double? = 120, policy: QueueEntryPlaybackPolicy = .automatic) throws -> NetworkReceiverOccurrence {
    let mediaID: MediaID
    switch recording.recordingID {
    case .device(let local): mediaID = local.mediaID
    case .plex(let plex): mediaID = .init(account: plex.principal.personID, server: plex.serverMachineID,
                                       library: plex.libraryID, key: plex.recordingKey)
    }
    let entry = QueueEntry(id: id, track: Track(id: mediaID, title: "Declared fixture track", artist: "Declared fixture artist",
        album: "Declared fixture album", duration: duration), playbackPolicy: policy)
    return try .init(entry: entry, recording: recording, owner: owner)
}

private struct ReceiverDispatchTrace: Sendable {
    let dispatchCount: Int
    let trace: [String]
    let outcome: NetworkReceiverCommandOutcome?
}

/// Finite injected call-order study. This actor records fake dispatch, never actual provider effects.
private actor ReceiverDispatchFixture {
    private let initial: NetworkReceiverCommandSnapshot
    init(initial: NetworkReceiverCommandSnapshot) { self.initial = initial }
    func attempt(replacingAt stage: ReceiverSuspension?, with replacement: NetworkReceiverCommandSnapshot) async throws -> ReceiverDispatchTrace {
        var current = initial
        var ledger = NetworkReceiverCommandLedger(lifetime: initial.lifetime)
        let receipt = try ledger.admit(NetworkReceiverAdmission.capture(.load, in: initial, sequence: 1), current: initial)
        var trace = ["original capture"]
        await Task.yield()
        trace.append("injected authorization return")
        if stage == .authorization { current = replacement }
        await Task.yield()
        trace.append("injected status return")
        if stage == .statusRead { current = replacement }
        trace.append("injected synchronous admission reentry")
        if stage == .admissionReentry { current = replacement }
        trace.append("fresh structural dispatch check")
        do {
            try ledger.consumeDispatchAdmission(receipt, current: current)
            return .init(dispatchCount: 1, trace: trace, outcome: nil)
        } catch {
            return .init(dispatchCount: 0, trace: trace, outcome: try ledger.abandon(receipt))
        }
    }
}

private func rid(_ value: Int) -> UUID {
    precondition((0...65_535).contains(value))
    return UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(value >> 8), UInt8(value & 255)))
}
