import Foundation
import RevAMPedDomain
import Testing
@testable import LibraryStore

/// Synthetic remote observations exercise the actual durable Store/coordinator, without HTTP.
actor MetadataAcknowledgementGateway: PlaylistMutationGateway {
    enum Mode: Sendable { case metadata, noAcknowledgement, lostResponse, throwAfterApply, wrongTarget, wrongCount, notSent }
    enum Delta: String, CaseIterable, Sendable {
        case exact, insertedPrefix, removedOld, reordered, retitled, wrongSection, replacedID, twoTails, incomplete, readOnly, smart
    }
    enum Failure: Error { case lost }
    private var current: PlaylistServerSnapshot?
    private var modes: [Mode]
    private let delta: Delta
    private var unavailable = false
    private var failReadAfterSend = false
    private var gate: OutboxGate?
    private(set) var requests: [PlaylistMutationRequest] = []
    init(_ base: PlaylistServerSnapshot, modes: [Mode] = [.metadata], delta: Delta = .exact) {
        current = base; self.modes = modes; self.delta = delta
    }
    func put(_ value: PlaylistServerSnapshot) { current = value }
    func failNextPostSendRead() { failReadAfterSend = true }
    func holdSend(_ value: OutboxGate) { gate = value }
    func read(_ scope: PlaylistMutationScope, lease: PlaylistMutationLease) async throws -> PlaylistMutationRead {
        if unavailable { unavailable = false; return .unavailable(.unavailable) }
        return current.map(PlaylistMutationRead.snapshot) ?? .notVisible
    }
    func send(_ request: PlaylistMutationRequest, lease: PlaylistMutationLease) async throws -> PlaylistMutationDelivery {
        requests.append(request)
        let mode = modes.isEmpty ? .metadata : modes.removeFirst()
        if mode == .notSent { return .notSent(.unavailable) }
        guard let old = current, case .playlist(let key) = request.scope.target else { return .possiblyApplied }
        let receipt: PlaylistMutationReceipt
        switch request.command {
        case .append(_, let track):
            let tail = PlaylistEntry(id: "tail-\(requests.count)", track: track)
            var entries = old.entries + [tail], title = old.title
            var evidence = PlaylistSnapshotEvidence.stableComplete, editable = true, smart = false
            switch delta {
            case .exact: break
            case .insertedPrefix: entries = [tail] + old.entries
            case .removedOld: entries.removeFirst()
            case .reordered: entries.swapAt(0, 1)
            case .retitled: title = "External title"
            case .wrongSection: entries[0] = .init(id: old.entries[0].id, track: OutboxFixture.track(library: "other-section"))
            case .replacedID: entries[0] = .init(id: "external-replacement", track: old.entries[0].track)
            case .twoTails: entries.append(.init(id: "external-tail", track: track))
            case .incomplete: evidence = .incomplete
            case .readOnly: editable = false
            case .smart: smart = true
            }
            current = .init(scope: old.scope, title: title, isSmart: smart, canEdit: editable, entries: entries, evidence: evidence)
            receipt = .init(acknowledgement: .append(playlistKey: mode == .wrongTarget ? "other" : key,
                leafCount: old.entries.count + (mode == .wrongCount ? 2 : 1), baselineFingerprint: request.preDispatchFingerprint ?? ""))
        case .delete:
            current = nil
            receipt = .init(acknowledgement: .delete(playlistKey: mode == .wrongTarget ? "other" : key))
        default: return .notSent(.readOnly)
        }
        if failReadAfterSend { failReadAfterSend = false; unavailable = true }
        if let gate { self.gate = nil; await gate.pause() }
        switch mode {
        case .lostResponse: return .possiblyApplied
        case .throwAfterApply: throw Failure.lost
        case .noAcknowledgement: return .responded(.init())
        default: return .responded(receipt)
        }
    }
}

@Suite("Persisted Plex metadata acknowledgement reconciliation")
struct PlaylistAcknowledgementTests {
    @Test func repeatedAppendUsesFreshRebasedAndPerStepBaselinesWithoutChangingOccurrenceOrder() async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root), base = OutboxFixture.snapshot()
        try await store.installPlaylistMutationSnapshot(base)
        let before = try #require(await store.playlistMutationDocument(base.scope))
        let incoming = (0..<3).map { _ in PlaylistMutationOccurrence(track: OutboxFixture.track()) }
        let operation = try await store.enqueuePlaylistMutation(base.scope, intent: .append(incoming))
        let rebased = OutboxFixture.snapshot(["a", "b", "c", "external"])
        let gateway = MetadataAcknowledgementGateway(rebased), coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
        await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(base.scope)
        let record = try #require(await store.mutationRecord(operation.id))
        #expect(record.status == .applied && record.confirmedSteps == 3)
        #expect(record.attempts.map { $0.preDispatchSnapshot?.entries.count } == [4, 5, 6])
        #expect(record.attempts.first?.preDispatchSnapshot == rebased)
        #expect(record.base == base)
        for attempt in record.attempts {
            #expect(try attempt.request.preDispatchFingerprint == attempt.preDispatchSnapshot?.fingerprint())
            #expect(attempt.receipt?.occurrenceMappings.isEmpty == true)
        }
        let after = try #require(await store.playlistMutationDocument(base.scope))
        #expect(after.projection.entries.prefix(3).map(\.id) == before.projection.entries.map(\.id))
        #expect(after.projection.entries.suffix(3).map(\.id) == incoming.map(\.id))
        #expect(after.projection.entries.compactMap(\.serverID) == ["a", "b", "c", "external", "tail-1", "tail-2", "tail-3"])
        #expect(await gateway.requests.count == 3)
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.playlistMutationDocument(base.scope) == after)
        #expect(await reopened.mutationRecord(operation.id) == record)
    }

    @Test(arguments: MetadataAcknowledgementGateway.Delta.allCases.filter { $0 != .exact })
    func completeOneTailRuleRejectsExternalChanges(delta: MetadataAcknowledgementGateway.Delta) async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root), base = OutboxFixture.snapshot()
        try await store.installPlaylistMutationSnapshot(base)
        let entry = PlaylistMutationOccurrence(track: OutboxFixture.track())
        let operation = try await store.enqueuePlaylistMutation(base.scope, intent: .append([entry]))
        let originalProjection = await store.playlistMutationDocument(base.scope)?.projection
        let gateway = MetadataAcknowledgementGateway(base, delta: delta), coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
        await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(base.scope)
        #expect(await store.mutationRecord(operation.id)?.status == .conflicted)
        #expect(await store.mutationRecord(operation.id)?.confirmedSteps == 0)
        #expect(await store.playlistMutationDocument(base.scope)?.occurrenceMappings[entry.id] == nil)
        #expect(await store.playlistMutationDocument(base.scope)?.conflictedCopy == originalProjection)
        try await coordinator.synchronize(base.scope)
        #expect(await gateway.requests.count == 1)
    }

    @Test(arguments: [MetadataAcknowledgementGateway.Mode.noAcknowledgement, .lostResponse, .throwAfterApply, .wrongTarget, .wrongCount])
    func absentOrInvalidAppendAcknowledgementNeverInfersOrReplays(mode: MetadataAcknowledgementGateway.Mode) async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root), base = OutboxFixture.snapshot()
        try await store.installPlaylistMutationSnapshot(base)
        let entry = PlaylistMutationOccurrence(track: OutboxFixture.track())
        let operation = try await store.enqueuePlaylistMutation(base.scope, intent: .append([entry]))
        let gateway = MetadataAcknowledgementGateway(base, modes: [mode]), coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
        await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(base.scope)
        let reopened = try LibraryStore(root: root)
        let resumed = PlaylistSyncCoordinator(store: reopened, gateway: gateway)
        await resumed.activate(OutboxFixture.lease); try await resumed.synchronize(base.scope)
        #expect(await reopened.mutationRecord(operation.id)?.status == .conflicted)
        #expect(await reopened.mutationRecord(operation.id)?.confirmedSteps == 0)
        #expect(await reopened.playlistMutationDocument(base.scope)?.occurrenceMappings[entry.id] == nil)
        #expect(await gateway.requests.count == 1)
    }

    @Test func persistedAcknowledgementRecoversAfterRestartWithoutSecondSend() async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root), base = OutboxFixture.snapshot()
        try await store.installPlaylistMutationSnapshot(base)
        let entry = PlaylistMutationOccurrence(track: OutboxFixture.track())
        let operation = try await store.enqueuePlaylistMutation(base.scope, intent: .append([entry]))
        let gateway = MetadataAcknowledgementGateway(base), coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
        await gateway.failNextPostSendRead(); await coordinator.activate(OutboxFixture.lease)
        try await coordinator.synchronize(base.scope)
        #expect(await store.mutationRecord(operation.id)?.status == .uncertain)
        #expect(await store.mutationRecord(operation.id)?.attempts.last?.receipt?.acknowledgement != nil)
        let reopened = try LibraryStore(root: root), resumed = PlaylistSyncCoordinator(store: reopened, gateway: gateway)
        await resumed.activate(OutboxFixture.lease); try await resumed.synchronize(base.scope)
        #expect(await reopened.mutationRecord(operation.id)?.status == .applied)
        #expect(await reopened.playlistMutationDocument(base.scope)?.occurrenceMappings[entry.id] == "tail-1")
        #expect(await gateway.requests.count == 1)
    }

    @Test(arguments: [false, true])
    func receiptAndConfirmationPersistenceFailuresPreserveTheEvidenceBoundary(failReceipt: Bool) async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let writer = OutboxManifestWriter(), store = try LibraryStore(root: root, manifestWriter: writer.write)
        let base = OutboxFixture.snapshot(); try await store.installPlaylistMutationSnapshot(base)
        let entry = PlaylistMutationOccurrence(track: OutboxFixture.track())
        let operation = try await store.enqueuePlaylistMutation(base.scope, intent: .append([entry]))
        let gateway = MetadataAcknowledgementGateway(base), coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
        let gate = OutboxGate(); await gateway.holdSend(gate); await coordinator.activate(OutboxFixture.lease)
        let task = Task { try await coordinator.synchronize(base.scope) }; await gate.waitForArrival()
        writer.arm(failReceipt ? .next : .acknowledgement); await gate.release()
        await #expect(throws: MusicError.self) { try await task.value }
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.mutationRecord(operation.id)?.status == .uncertain)
        #expect((await reopened.mutationRecord(operation.id)?.attempts.last?.receipt?.acknowledgement != nil) == !failReceipt)
        let resumed = PlaylistSyncCoordinator(store: reopened, gateway: gateway)
        await resumed.activate(OutboxFixture.lease); try await resumed.synchronize(base.scope)
        #expect(await reopened.mutationRecord(operation.id)?.status == (failReceipt ? .conflicted : .applied))
        #expect(await gateway.requests.count == 1)
    }

    @Test(arguments: [MetadataAcknowledgementGateway.Mode.metadata, .noAcknowledgement, .lostResponse, .throwAfterApply, .wrongTarget])
    func notVisibleRequiresTheExactPersistedDeleteAcknowledgement(mode: MetadataAcknowledgementGateway.Mode) async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root), base = OutboxFixture.snapshot()
        try await store.installPlaylistMutationSnapshot(base)
        let operation = try await store.enqueuePlaylistMutation(base.scope, intent: .delete)
        let gateway = MetadataAcknowledgementGateway(base, modes: [mode]), coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
        await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(base.scope)
        let reopened = try LibraryStore(root: root), resumed = PlaylistSyncCoordinator(store: reopened, gateway: gateway)
        await resumed.activate(OutboxFixture.lease); try await resumed.synchronize(base.scope)
        let confirmed = mode == .metadata
        #expect(await reopened.mutationRecord(operation.id)?.status == (confirmed ? .applied : .uncertain))
        #expect(await reopened.playlistMutationDocument(base.scope)?.acknowledgedMissing == confirmed)
        #expect(await reopened.playlistMutationDocument(base.scope)?.acknowledged == base)
        #expect(await gateway.requests.count == 1)
    }

    @Test func revivedPlaylistAfterDeleteAcknowledgementKeepsRecoveryCopy() async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root), base = OutboxFixture.snapshot()
        try await store.installPlaylistMutationSnapshot(base)
        let operation = try await store.enqueuePlaylistMutation(base.scope, intent: .delete)
        let projection = await store.playlistMutationDocument(base.scope)?.projection
        let gateway = MetadataAcknowledgementGateway(base), coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
        let gate = OutboxGate(); await gateway.holdSend(gate); await coordinator.activate(OutboxFixture.lease)
        let task = Task { try await coordinator.synchronize(base.scope) }; await gate.waitForArrival()
        await gateway.put(base); await gate.release(); try await task.value
        #expect(await store.mutationRecord(operation.id)?.status == .conflicted)
        #expect(await store.playlistMutationDocument(base.scope)?.acknowledgedMissing == false)
        #expect(await store.playlistMutationDocument(base.scope)?.conflictedCopy == projection)
        #expect(await gateway.requests.count == 1)
    }

    @Test func partialBatchAndRetiredLeaseRetainAcceptedEvidenceAndUnsentSuffix() async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root), base = OutboxFixture.snapshot()
        try await store.installPlaylistMutationSnapshot(base)
        let entries = (0..<3).map { _ in PlaylistMutationOccurrence(track: OutboxFixture.track()) }
        let operation = try await store.enqueuePlaylistMutation(base.scope, intent: .append(entries))
        let gateway = MetadataAcknowledgementGateway(base, modes: [.metadata, .metadata, .notSent])
        let coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
        await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(base.scope, maximumSteps: 1)
        #expect(await store.mutationRecord(operation.id)?.confirmedSteps == 1)
        let gate = OutboxGate(); await gateway.holdSend(gate)
        let task = Task { try await coordinator.synchronize(base.scope) }; await gate.waitForArrival()
        await coordinator.activate(nil); await gate.release()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await store.mutationRecord(operation.id)?.status == .uncertain)
        #expect(await store.mutationRecord(operation.id)?.confirmedSteps == 1)
        #expect(await store.playlistMutationDocument(base.scope)?.occurrenceMappings[entries[1].id] == nil)
        await coordinator.activate(.init(account: "other", server: "server"))
        await #expect(throws: PlaylistMutationError.invalidScope) { try await coordinator.synchronize(base.scope) }
        #expect(await gateway.requests.count == 2)
        let reopened = try LibraryStore(root: root), resumed = PlaylistSyncCoordinator(store: reopened, gateway: gateway)
        await resumed.activate(.init(account: "alice", server: "server")); try await resumed.synchronize(base.scope)
        #expect(await reopened.mutationRecord(operation.id)?.confirmedSteps == 2)
        #expect(await reopened.mutationRecord(operation.id)?.status == .retryable)
        #expect(await reopened.playlistMutationDocument(base.scope)?.occurrenceMappings[entries[2].id] == nil)
        #expect(await gateway.requests.count == 3)
    }
}
