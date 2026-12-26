import Foundation
import RevAMPedDomain
import Testing
@testable import LibraryStore

@Suite("Remote playlist dispatch fault boundaries")
struct PlaylistSyncFaultTests {
    @Test func duplicateBatchMoveRebasesByOccurrencesAndRetainsExternalAdditions() async throws {
        let base = OutboxFixture.snapshot(["a", "b", "c", "d"])
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(base); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(base)
        let document = try #require(await store.playlistMutationDocument(base.scope)); let ids = document.projection.entries.map(\.id)
        let operation = try await store.enqueuePlaylistMutation(base.scope, intent: .move([ids[2], ids[1]], after: nil))
        await gateway.put(OutboxFixture.snapshot(["a", "external", "b", "c", "d"]))
        await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(base.scope)
        // Independent occurrence-array reference: remove selected in base order, then insert at front.
        let reference = ["b", "c"] + ["a", "external", "b", "c", "d"].filter { !["b", "c"].contains($0) }
        #expect(await gateway.snapshot(base.scope)?.entries.map(\.id) == reference)
        #expect(await store.playlistMutationDocument(base.scope)?.projection.entries.compactMap(\.serverID) == reference)
        #expect(await store.mutationRecord(operation.id)?.confirmedSteps == 2)
        #expect(await gateway.durableAttemptsObserved == [true, true])
        #expect(await store.playlistMutationDocument(base.scope)?.projection.entries.first?.id == ids[1])
    }

    @Test func lostAppendResponseIsConflictAndNeverGreedilyMatchedOrReplayed() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let entry = PlaylistMutationOccurrence(track: OutboxFixture.track())
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([entry]))
        await gateway.setBehaviors([.lostResponse]); await coordinator.activate(OutboxFixture.lease)
        try await coordinator.synchronize(OutboxFixture.scope); try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await gateway.requests.count == 1)
        #expect(await store.mutationRecord(operation.id)?.status == .conflicted)
        #expect(await store.mutationRecord(operation.id)?.confirmedSteps == 0)
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        #expect(document.conflictedCopy?.entries.last?.id == entry.id)
        #expect(document.occurrenceMappings[entry.id] == nil)
        #expect(document.acknowledged?.entries.count == 4)
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.playlistMutationDocument(OutboxFixture.scope) == document)
    }

    @Test func lostRemovalResponseIsProvedAbsentBeforeAcknowledgementWithoutReplay() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .remove([document.projection.entries[1].id]))
        await gateway.setBehaviors([.lostResponse]); await coordinator.activate(OutboxFixture.lease)
        try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await store.mutationRecord(operation.id)?.status == .applied)
        #expect(await gateway.events == ["read", "send", "read"])
        #expect(await gateway.snapshot(OutboxFixture.scope)?.entries.map(\.id) == ["a", "c"])
    }

    @Test func partialAppendPrefixIsAcknowledgedOnceAndUnprovenSuffixPreserved() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let entries = [PlaylistMutationOccurrence(track: OutboxFixture.track()), PlaylistMutationOccurrence(track: OutboxFixture.track())]
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append(entries))
        await gateway.setBehaviors([.success, .lostResponse]); await coordinator.activate(OutboxFixture.lease)
        try await coordinator.synchronize(OutboxFixture.scope)
        let record = try #require(await store.mutationRecord(operation.id))
        #expect(record.confirmedSteps == 1); #expect(record.status == .conflicted)
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        #expect(document.occurrenceMappings[entries[0].id] != nil); #expect(document.occurrenceMappings[entries[1].id] == nil)
        let reopened = try LibraryStore(root: root)
        let resumed = PlaylistSyncCoordinator(store: reopened, gateway: gateway); await resumed.activate(OutboxFixture.lease)
        try await resumed.synchronize(OutboxFixture.scope)
        #expect(await gateway.requests.count == 2)
        #expect(await gateway.snapshot(OutboxFixture.scope)?.entries.count == 5)
        #expect(await reopened.mutationRecord(operation.id) == record)
    }

    @Test func failedDispatchCommitPreventsGatewayCall() async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let writer = OutboxManifestWriter(); let store = try LibraryStore(root: root, manifestWriter: writer.write)
        let gateway = FixturePlaylistGateway([OutboxFixture.snapshot()], observedStore: store)
        let coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("New"))
        await coordinator.activate(OutboxFixture.lease); writer.arm(.dispatch)
        await #expect(throws: MusicError.self) { try await coordinator.synchronize(OutboxFixture.scope) }
        #expect(await gateway.requests.isEmpty)
        #expect(await store.mutationRecord(operation.id)?.status == .pending)
        #expect(await store.mutationRecord(operation.id)?.attempts.isEmpty == true)
    }

    @Test func failedAcknowledgementRestartsUncertainAndUsesDurableReceiptWithoutResending() async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let writer = OutboxManifestWriter(); let store = try LibraryStore(root: root, manifestWriter: writer.write)
        let gateway = FixturePlaylistGateway([OutboxFixture.snapshot()], observedStore: store)
        let coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let entry = PlaylistMutationOccurrence(track: OutboxFixture.track())
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([entry]))
        await coordinator.activate(OutboxFixture.lease); writer.arm(.acknowledgement)
        await #expect(throws: MusicError.self) { try await coordinator.synchronize(OutboxFixture.scope) }
        #expect(await store.mutationRecord(operation.id)?.status == .verifying)
        #expect(await store.mutationRecord(operation.id)?.confirmedSteps == 0)
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.mutationRecord(operation.id)?.status == .uncertain)
        #expect(await reopened.mutationRecord(operation.id)?.attempts.last?.receipt?.occurrenceMappings[entry.id] != nil)
        let resumed = PlaylistSyncCoordinator(store: reopened, gateway: gateway); await resumed.activate(OutboxFixture.lease)
        try await resumed.synchronize(OutboxFixture.scope)
        #expect(await reopened.mutationRecord(operation.id)?.status == .applied)
        #expect(await gateway.requests.count == 1)
        #expect(await gateway.events == ["read", "send", "read", "read"])
    }

    @Test func processDeathAfterDurableDispatchReadsBackBeforeAnyReplay() async throws {
        let (root, store, gateway, _) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .remove([document.projection.entries[1].id]))
        await store.activatePlaylistMutationLease(OutboxFixture.lease)
        let request = PlaylistMutationRequest(scope: OutboxFixture.scope, operationID: operation.id, attemptID: UUID(), command: .remove(serverID: "b"))
        try await store.beginPlaylistMutationAttempt(operation.id, request: request, lease: OutboxFixture.lease)
        // Server outcome exists, but the original process died before persisting its response.
        await gateway.put(OutboxFixture.snapshot(["a", "c"]))
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.mutationRecord(operation.id)?.attempts.last?.state == .uncertain)
        let resumed = PlaylistSyncCoordinator(store: reopened, gateway: gateway); await resumed.activate(OutboxFixture.lease)
        try await resumed.synchronize(OutboxFixture.scope)
        #expect(await gateway.events == ["read"])
        #expect(await reopened.mutationRecord(operation.id)?.status == .applied)
    }

    @Test func readFailureAfterResponsePreservesReceiptAndManualRecoveryDoesNotDuplicate() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let entry = PlaylistMutationOccurrence(track: OutboxFixture.track())
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([entry]))
        await gateway.failReadAfterSend(.unavailable); await coordinator.activate(OutboxFixture.lease)
        try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await store.mutationRecord(operation.id)?.status == .uncertain)
        try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await store.mutationRecord(operation.id)?.status == .applied)
        #expect(await gateway.requests.count == 1)
        #expect(await gateway.snapshot(OutboxFixture.scope)?.entries.count == 4)
    }

    @Test func lateOldProfileResponseStaysUncertainAndCannotPublishNewPersonContent() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let bob = OutboxFixture.snapshot(["bob-a"], scope: .init(account: "bob", server: "server", target: .playlist("list")))
        try await store.installPlaylistMutationSnapshot(bob)
        let bobBefore = await store.playlistMutationDocument(bob.scope)
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([.init(track: OutboxFixture.track())]))
        let gate = OutboxGate(); await gateway.holdNextSend(gate); await coordinator.activate(OutboxFixture.lease)
        let task = Task { try await coordinator.synchronize(OutboxFixture.scope) }
        await gate.waitForArrival(); await coordinator.activate(.init(account: "bob", server: "server")); await gate.release()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await store.mutationRecord(operation.id)?.status == .uncertain)
        #expect(await store.playlistMutationDocument(OutboxFixture.scope)?.acknowledged?.entries.count == 3)
        #expect(await store.playlistMutationDocument(bob.scope) == bobBefore)
        await coordinator.activate(.init(account: "alice", server: "server")); try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await store.mutationRecord(operation.id)?.status == .applied)
        #expect(await gateway.requests.count == 1)
    }

    @Test func replacedSamePersonSessionCancelsLateVerificationBeforeAcknowledgement() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("New"))
        let gate = OutboxGate(); await gateway.holdRead(number: 2, gate: gate); await coordinator.activate(OutboxFixture.lease)
        let task = Task { try await coordinator.synchronize(OutboxFixture.scope) }
        await gate.waitForArrival(); let replacement = PlaylistMutationLease(account: "alice", server: "server")
        await coordinator.activate(replacement); await gate.release()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await store.mutationRecord(operation.id)?.status == .uncertain)
        #expect(await store.playlistMutationDocument(OutboxFixture.scope)?.acknowledged?.title == "Remote")
        try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await store.mutationRecord(operation.id)?.status == .applied)
        #expect(await gateway.requests.count == 1)
    }

    @Test func missingAnchorsReadOnlySmartAndExternalRenameAreConflictsBeforeDispatch() async throws {
        for outcome in ["anchor", "readonly", "smart", "rename", "deleted"] {
            let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
            try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
            let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope)); let ids = document.projection.entries.map(\.id)
            let intent: PlaylistMutationIntent = outcome == "rename" ? .rename("Mine") : .move([ids[2]], after: ids[1])
            let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: intent)
            if outcome == "deleted" { await gateway.erase(OutboxFixture.scope) }
            else { await gateway.put(OutboxFixture.snapshot(outcome == "anchor" ? ["a", "c"] : ["a", "b", "c"], title: outcome == "rename" ? "Theirs" : "Remote", editable: outcome != "readonly", smart: outcome == "smart")) }
            await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(OutboxFixture.scope)
            #expect(await gateway.requests.isEmpty)
            #expect(await store.mutationRecord(operation.id)?.status == .conflicted)
            #expect(await store.playlistMutationDocument(OutboxFixture.scope)?.conflictedCopy != nil)
        }
    }

    @Test func unprovenCreateAndMalformedAppendReceiptDoNotGuessIdentities() async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root); let gateway = FixturePlaylistGateway([], observedStore: store)
        let coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
        let draft = try await store.createRemotePlaylistDraft(account: "alice", server: "server", title: "Same title")
        await gateway.setBehaviors([.lostResponse]); await coordinator.activate(OutboxFixture.lease)
        try await coordinator.synchronize(draft); try await coordinator.synchronize(draft)
        #expect(await gateway.requests.count == 1)
        #expect(await gateway.reads == [draft])
        #expect(await store.playlistMutationDocument(draft)?.acknowledged == nil)
        #expect(await store.remotePlaylistJournal(account: "alice", server: "server").first?.status == .conflicted)
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot()); await gateway.put(OutboxFixture.snapshot())
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([.init(track: OutboxFixture.track())]))
        await gateway.setBehaviors([.malformedReceipt]); try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await store.mutationRecord(operation.id)?.status == .conflicted)
        #expect(await store.mutationRecord(operation.id)?.confirmedSteps == 0)
    }

    @Test func explicitNotSentRetriesAreBoundedAndNeverLoopAutomatically() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("New"))
        await gateway.setBehaviors(Array(repeating: .notSent(.unavailable), count: 4)); await coordinator.activate(OutboxFixture.lease)
        try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await gateway.requests.count == 1)
        #expect(await store.mutationRecord(operation.id)?.status == .retryable)
        for _ in 0..<3 { try await coordinator.synchronize(OutboxFixture.scope) }
        #expect(await gateway.requests.count == 3)
        #expect(await store.mutationRecord(operation.id)?.status == .failed)
        #expect(await gateway.snapshot(OutboxFixture.scope)?.title == "Remote")
    }

    @Test func samePlaylistSerializesWhileDifferentPlaylistMayProgress() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        let other = OutboxFixture.snapshot(scope: .init(account: "alice", server: "server", target: .playlist("other")))
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot()); try await store.installPlaylistMutationSnapshot(other)
        await gateway.put(other)
        _ = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("First"))
        _ = try await store.enqueuePlaylistMutation(other.scope, intent: .rename("Other"))
        let gate = OutboxGate(); await gateway.holdNextSend(gate); await coordinator.activate(OutboxFixture.lease)
        let task = Task { try await coordinator.synchronize(OutboxFixture.scope) }; await gate.waitForArrival()
        await #expect(throws: PlaylistMutationError.busy) { try await coordinator.synchronize(OutboxFixture.scope) }
        try await coordinator.synchronize(other.scope)
        #expect(await gateway.snapshot(other.scope)?.title == "Other")
        await gate.release(); try await task.value
        #expect(await gateway.requests.count == 2)
    }

    @Test func appliedAppendUndoCompensatesWithoutDroppingExternalOccurrences() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let entry = PlaylistMutationOccurrence(track: OutboxFixture.track())
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([entry]))
        await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(OutboxFixture.scope)
        let current = try #require(await gateway.snapshot(OutboxFixture.scope))
        await gateway.put(.init(scope: current.scope, title: current.title, entries: current.entries + [.init(id: "external", track: OutboxFixture.track())], evidence: .stableComplete))
        let compensation = try await store.undoPlaylistMutation(operation.id)
        #expect(compensation.count == 1); try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await gateway.snapshot(OutboxFixture.scope)?.entries.map(\.id) == ["a", "b", "c", "external"])
        #expect(await store.mutationRecord(compensation[0])?.status == .applied)
        #expect(try await store.undoPlaylistMutation(operation.id) == compensation)
        let removedElsewhere = PlaylistMutationOccurrence(track: OutboxFixture.track())
        let second = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([removedElsewhere]))
        try await coordinator.synchronize(OutboxFixture.scope)
        let latest = try #require(await gateway.snapshot(OutboxFixture.scope))
        let mapped = try #require(await store.playlistMutationDocument(OutboxFixture.scope)?.occurrenceMappings[removedElsewhere.id])
        let externalRemoval = PlaylistServerSnapshot(scope: latest.scope, title: latest.title, entries: latest.entries.filter { $0.id != mapped }, evidence: .stableComplete)
        await gateway.put(externalRemoval); try await store.installPlaylistMutationSnapshot(externalRemoval)
        #expect(try await store.undoPlaylistMutation(second.id).isEmpty)
        try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await gateway.requests.count == 3)
        #expect(await gateway.snapshot(OutboxFixture.scope) == externalRemoval)
    }

    @Test func appliedRemovalUndoRestoresNewIdentitiesWithAnchorsAndRetainsExternalContent() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope)); let removed = document.projection.entries[1]
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .remove([removed.id]))
        await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(OutboxFixture.scope)
        await gateway.put(OutboxFixture.snapshot(["a", "external", "c"]))
        let ids = try await store.undoPlaylistMutation(operation.id); #expect(ids.count == 2)
        try await coordinator.synchronize(OutboxFixture.scope)
        let after = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        #expect(after.projection.entries.compactMap(\.serverID) == ["a", "new-2", "external", "c"])
        #expect(after.projection.entries[1].id != removed.id)
        #expect(after.projection.entries[1].serverID != removed.serverID)
    }

    @Test func uncertainUndoWaitsForProofThenCreatesCompensation() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([.init(track: OutboxFixture.track())]))
        await gateway.failReadAfterSend(.unavailable); await coordinator.activate(OutboxFixture.lease)
        try await coordinator.synchronize(OutboxFixture.scope)
        #expect(try await store.undoPlaylistMutation(operation.id).isEmpty)
        #expect(await store.mutationRecord(operation.id)?.undoRequested == true)
        try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await gateway.snapshot(OutboxFixture.scope)?.entries.map(\.id) == ["a", "b", "c"])
        #expect(await gateway.requests.count == 2)
        #expect(await store.mutationRecord(operation.id)?.compensationIDs.count == 1)
    }

    @Test func cancellationAllowsLateTransportCompletionButRetainsUncertainWork() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("New"))
        let gate = OutboxGate(); await gateway.holdNextSend(gate); await coordinator.activate(OutboxFixture.lease)
        let task = Task { try await coordinator.synchronize(OutboxFixture.scope) }; await gate.waitForArrival()
        task.cancel(); await gate.release()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await store.mutationRecord(operation.id)?.status == .uncertain)
        #expect(await store.playlistMutationDocument(OutboxFixture.scope)?.acknowledged?.title == "Remote")
        #expect(await gateway.snapshot(OutboxFixture.scope)?.title == "New")
        try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await store.mutationRecord(operation.id)?.status == .applied)
        #expect(await gateway.requests.count == 1)
    }

    @Test func failedReceiptCommitRestartsDispatchAsUncertainWithoutReplay() async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let writer = OutboxManifestWriter(); let store = try LibraryStore(root: root, manifestWriter: writer.write)
        let gateway = FixturePlaylistGateway([OutboxFixture.snapshot()], observedStore: store)
        let coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([.init(track: OutboxFixture.track())]))
        let gate = OutboxGate(); await gateway.holdNextSend(gate); await coordinator.activate(OutboxFixture.lease)
        let task = Task { try await coordinator.synchronize(OutboxFixture.scope) }; await gate.waitForArrival()
        writer.arm(.next); await gate.release()
        await #expect(throws: MusicError.self) { try await task.value }
        #expect(await store.mutationRecord(operation.id)?.status == .dispatching)
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.mutationRecord(operation.id)?.status == .uncertain)
        let resumed = PlaylistSyncCoordinator(store: reopened, gateway: gateway); await resumed.activate(OutboxFixture.lease)
        try await resumed.synchronize(OutboxFixture.scope)
        #expect(await reopened.mutationRecord(operation.id)?.status == .conflicted)
        #expect(await gateway.requests.count == 1)
        #expect(await gateway.events == ["read", "send", "read"])
    }

    @Test func incompleteReadAndWrongServerLeaseCannotDispatchOrEraseIntent() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("New"))
        await coordinator.activate(.init(account: "alice", server: "other-server"))
        await #expect(throws: PlaylistMutationError.invalidScope) { try await coordinator.synchronize(OutboxFixture.scope) }
        #expect(await store.mutationRecord(operation.id)?.status == .pending)
        let base = OutboxFixture.snapshot()
        await gateway.put(.init(scope: base.scope, title: base.title, entries: base.entries, evidence: .unstable))
        await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await gateway.requests.isEmpty)
        #expect(await store.mutationRecord(operation.id)?.status == .conflicted)
        #expect(await store.playlistMutationDocument(OutboxFixture.scope)?.acknowledged == base)
    }

    @Test func appliedDeleteUndoRetainsRecoveryCopyWithoutInventingServerIdentity() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let before = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .delete)
        await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await store.mutationRecord(operation.id)?.status == .applied)
        await #expect(throws: PlaylistMutationError.undoNeedsResolution) { try await store.undoPlaylistMutation(operation.id) }
        #expect(await store.playlistMutationDocument(OutboxFixture.scope)?.acknowledgedMissing == true)
        await #expect(throws: PlaylistMutationError.missingPlaylist) { try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Gone")) }
        #expect(await store.playlistMutationDocument(OutboxFixture.scope)?.conflictedCopy == before.projection)
        #expect(await gateway.requests.count == 1)
        #expect(await gateway.snapshot(OutboxFixture.scope) == nil)
    }

    @Test func seededMixedEditsMatchIndependentOccurrenceReferenceAcrossRestarts() async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        var store = try LibraryStore(root: root)
        let gateway = FixturePlaylistGateway([OutboxFixture.snapshot()])
        var coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot()); await coordinator.activate(OutboxFixture.lease)
        var reference = ["a", "b", "c"]; var title = "Remote"; var seed: UInt64 = 0x524556414D50
        func random(_ count: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 32) % UInt64(count))
        }
        for index in 0..<48 {
            if index % 4 == 0 {
                reference.insert("external-\(index)", at: random(reference.count + 1))
                await gateway.put(OutboxFixture.snapshot(reference, title: title))
            }
            let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
            let entries = document.projection.entries
            let intent: PlaylistMutationIntent
            switch random(4) {
            case 0:
                intent = .append([.init(track: OutboxFixture.track())])
                reference.append("new-\(await gateway.requests.count + 1)")
            case 1 where entries.count > 1:
                let selected = entries[random(entries.count)]
                intent = .remove([selected.id]); reference.removeAll { $0 == selected.serverID }
            case 2 where entries.count > 1:
                let selected = entries[random(entries.count)]
                let candidates = entries.filter { $0.id != selected.id }
                let anchor = index % 3 == 0 ? nil : candidates[random(candidates.count)]
                intent = .move([selected.id], after: anchor?.id)
                let source = try #require(reference.firstIndex { $0 == selected.serverID }); let value = reference.remove(at: source)
                let target = try anchor.map { entry in try #require(reference.firstIndex { $0 == entry.serverID }) + 1 } ?? 0
                reference.insert(value, at: target)
            default:
                title = "Title-\(index)"; intent = .rename(title)
            }
            let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: intent)
            try await coordinator.synchronize(OutboxFixture.scope)
            #expect(await store.mutationRecord(operation.id)?.status == .applied)
            #expect(await gateway.snapshot(OutboxFixture.scope)?.entries.map(\.id) == reference)
            #expect(await store.playlistMutationDocument(OutboxFixture.scope)?.projection.entries.compactMap(\.serverID) == reference)
            #expect(await store.playlistMutationDocument(OutboxFixture.scope)?.projection.title == title)
            if index % 7 == 0 {
                let before = await store.playlistMutationDocument(OutboxFixture.scope)
                store = try LibraryStore(root: root); coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
                await coordinator.activate(OutboxFixture.lease)
                #expect(await store.playlistMutationDocument(OutboxFixture.scope) == before)
            }
        }
        #expect(await gateway.requests.count == 48)
        #expect(await store.remotePlaylistJournal(account: "alice", server: "server").allSatisfy { $0.status == .applied })
    }

    @Test func undoPartialAcknowledgedBatchCancelsUnsentSuffixAndCompensatesOnlyPrefix() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let entries = (0..<3).map { _ in PlaylistMutationOccurrence(track: OutboxFixture.track()) }
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append(entries))
        await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(OutboxFixture.scope, maximumSteps: 1)
        #expect(await store.mutationRecord(operation.id)?.confirmedSteps == 1)
        let compensation = try await store.undoPlaylistMutation(operation.id)
        #expect(compensation.count == 1)
        try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await store.mutationRecord(operation.id)?.status == .cancelled)
        #expect(await gateway.requests.count == 2)
        #expect(await gateway.snapshot(OutboxFixture.scope)?.entries.map(\.id) == ["a", "b", "c"])
        #expect(await store.playlistMutationDocument(OutboxFixture.scope)?.occurrenceMappings[entries[1].id] == nil)
        #expect(await store.playlistMutationDocument(OutboxFixture.scope)?.occurrenceMappings[entries[2].id] == nil)
    }

    @Test func undoUncertainPartialBatchRecoversCurrentStepThenCancelsSuffix() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let entries = (0..<3).map { _ in PlaylistMutationOccurrence(track: OutboxFixture.track()) }
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append(entries))
        await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(OutboxFixture.scope, maximumSteps: 1)
        await gateway.failReadAfterSend(.unavailable); try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await store.mutationRecord(operation.id)?.status == .uncertain)
        #expect(try await store.undoPlaylistMutation(operation.id).isEmpty)
        try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await store.mutationRecord(operation.id)?.confirmedSteps == 2)
        #expect(await store.mutationRecord(operation.id)?.status == .cancelled)
        #expect(await gateway.requests.count == 4)
        #expect(await gateway.snapshot(OutboxFixture.scope)?.entries.map(\.id) == ["a", "b", "c"])
        #expect(await store.playlistMutationDocument(OutboxFixture.scope)?.occurrenceMappings[entries[2].id] == nil)
    }

    @Test func externalReorderAndRemovalAreRetainedAroundIntendedOccurrenceEdit() async throws {
        let base = OutboxFixture.snapshot(["a", "b", "c", "d"])
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(base); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(base)
        let document = try #require(await store.playlistMutationDocument(base.scope))
        let operation = try await store.enqueuePlaylistMutation(base.scope, intent: .remove([document.projection.entries[2].id]))
        await gateway.put(OutboxFixture.snapshot(["d", "c", "b", "external"]))
        await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(base.scope)
        #expect(await gateway.snapshot(base.scope)?.entries.map(\.id) == ["d", "b", "external"])
        #expect(await store.mutationRecord(operation.id)?.status == .applied)
    }

    @Test func transportThrowAfterApplyAndReadOnlyConversionRemainUnacknowledged() async throws {
        for mode in ["throw", "readonly"] {
            let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
            try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
            let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([.init(track: OutboxFixture.track())]))
            await coordinator.activate(OutboxFixture.lease)
            if mode == "throw" {
                await gateway.setBehaviors([.throwAfterApply]); try await coordinator.synchronize(OutboxFixture.scope)
            } else {
                let gate = OutboxGate(); await gateway.holdNextSend(gate)
                let task = Task { try await coordinator.synchronize(OutboxFixture.scope) }; await gate.waitForArrival()
                let current = try #require(await gateway.snapshot(OutboxFixture.scope))
                await gateway.put(.init(scope: current.scope, title: current.title, isSmart: true, canEdit: false, entries: current.entries, evidence: .stableComplete))
                await gate.release(); try await task.value
            }
            #expect(await store.mutationRecord(operation.id)?.status == .conflicted)
            #expect(await store.mutationRecord(operation.id)?.confirmedSteps == 0)
            #expect(await gateway.requests.count == 1)
        }
    }

    @Test func appliedMoveRenameAndCreateUndoUseCompensationAndProtectExternalChanges() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot()); await coordinator.activate(OutboxFixture.lease)
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let moved = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .move([document.projection.entries[2].id], after: nil))
        try await coordinator.synchronize(OutboxFixture.scope); _ = try await store.undoPlaylistMutation(moved.id)
        try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await gateway.snapshot(OutboxFixture.scope)?.entries.map(\.id) == ["a", "b", "c"])
        let renamed = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Mine"))
        try await coordinator.synchronize(OutboxFixture.scope); _ = try await store.undoPlaylistMutation(renamed.id)
        await gateway.put(OutboxFixture.snapshot(title: "Theirs")); try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await gateway.snapshot(OutboxFixture.scope)?.title == "Theirs")
        #expect(await store.playlistMutationHead(OutboxFixture.scope)?.status == .conflicted)
        let draft = try await store.createRemotePlaylistDraft(account: "alice", server: "server", title: "New", tracks: [OutboxFixture.track()])
        try await coordinator.synchronize(draft)
        let created = try #require(await store.remotePlaylistJournal(account: "alice", server: "server").first { $0.scope == draft })
        _ = try await store.undoPlaylistMutation(created.id)
        let remote = try #require(await store.playlistMutationDocument(draft)?.acknowledged)
        await gateway.put(.init(scope: remote.scope, title: remote.title, entries: remote.entries + [.init(id: "external", track: OutboxFixture.track())], evidence: .stableComplete))
        try await coordinator.synchronize(draft)
        #expect(await store.playlistMutationHead(draft)?.status == .conflicted)
        #expect(await gateway.snapshot(remote.scope)?.entries.count == 2)
    }

    @Test func multiRemoveUndoRestoresCanonicalDuplicateOrderUsingNewServerIDs() async throws {
        let base = OutboxFixture.snapshot(["a", "b", "c", "d"])
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(base); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(base)
        let document = try #require(await store.playlistMutationDocument(base.scope)); let entries = document.projection.entries
        let operation = try await store.enqueuePlaylistMutation(base.scope, intent: .remove([entries[2].id, entries[1].id]))
        await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(base.scope)
        await gateway.put(OutboxFixture.snapshot(["external-front", "a", "external-middle", "d", "external-end"]))
        let compensations = try await store.undoPlaylistMutation(operation.id); #expect(compensations.count == 3)
        try await coordinator.synchronize(base.scope)
        let after = try #require(await store.playlistMutationDocument(base.scope))
        #expect(after.projection.entries.compactMap(\.serverID) == ["external-front", "a", "new-3", "new-4", "external-middle", "d", "external-end"])
        #expect(after.projection.entries[2].id != entries[1].id && after.projection.entries[3].id != entries[2].id)
        #expect(Set(after.projection.entries.map(\.id)).count == after.projection.entries.count)
    }

    @Test func externalAddOrRenameInstalledBeforeCreateUndoCannotBecomeOwnedDeleteBaseline() async throws {
        for mode in ["add", "rename"] {
            for empty in [true, false] {
                let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
                let store = try LibraryStore(root: root); let gateway = FixturePlaylistGateway([], observedStore: store)
                let coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway); await coordinator.activate(OutboxFixture.lease)
                let draft = try await store.createRemotePlaylistDraft(account: "alice", server: "server", title: "Mine", tracks: empty ? [] : [OutboxFixture.track(), OutboxFixture.track()])
                try await coordinator.synchronize(draft)
                let operation = try #require(await store.remotePlaylistJournal(account: "alice", server: "server").first)
                let owned = try #require(await store.playlistMutationDocument(draft)?.ownedCreateSnapshots[operation.id])
                let external = PlaylistServerSnapshot(scope: owned.scope, title: mode == "rename" ? "Theirs" : owned.title,
                    entries: owned.entries + (mode == "add" ? [.init(id: "external", track: OutboxFixture.track())] : []), evidence: .stableComplete)
                await gateway.put(external); try await store.installPlaylistMutationSnapshot(external)
                let reopened = try LibraryStore(root: root)
                #expect(await reopened.playlistMutationDocument(draft)?.ownedCreateSnapshots[operation.id] == owned)
                await #expect(throws: PlaylistMutationError.undoNeedsResolution) { try await reopened.undoPlaylistMutation(operation.id) }
                let resumed = PlaylistSyncCoordinator(store: reopened, gateway: gateway); await resumed.activate(OutboxFixture.lease)
                try await resumed.synchronize(draft)
                #expect(await gateway.snapshot(owned.scope) == external)
                #expect(await gateway.requests.count == (empty ? 1 : 3))
                #expect(await reopened.mutationRecord(operation.id)?.compensationIDs.isEmpty == true)
                #expect(await reopened.playlistMutationDocument(draft)?.conflictedCopy != nil)
            }
        }
    }

    @Test func externalChangesDuringCreateCannotBeBlessedByFinalReadback() async throws {
        for mode in ["add", "rename"] {
            let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
            let store = try LibraryStore(root: root); let gateway = FixturePlaylistGateway([], observedStore: store)
            let coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway); await coordinator.activate(OutboxFixture.lease)
            let draft = try await store.createRemotePlaylistDraft(account: "alice", server: "server", title: "Mine", tracks: [OutboxFixture.track(), OutboxFixture.track()])
            try await coordinator.synchronize(draft, maximumSteps: 1)
            let gate = OutboxGate(); await gateway.holdNextSend(gate)
            let task = Task { try await coordinator.synchronize(draft) }; await gate.waitForArrival()
            let scope = try #require(await store.playlistMutationDocument(draft)?.acknowledged?.scope)
            let current = try #require(await gateway.snapshot(scope))
            await gateway.put(.init(scope: scope, title: mode == "rename" ? "Theirs" : current.title,
                entries: current.entries + (mode == "add" ? [.init(id: "external", track: OutboxFixture.track())] : []), evidence: .stableComplete))
            await gate.release(); try await task.value
            let operation = try #require(await store.remotePlaylistJournal(account: "alice", server: "server").first)
            #expect(operation.status == .applied)
            #expect(await store.playlistMutationDocument(draft)?.ownedCreateSnapshots[operation.id] == nil)
            let before = await gateway.snapshot(scope)
            await #expect(throws: PlaylistMutationError.undoNeedsResolution) { try await store.undoPlaylistMutation(operation.id) }
            try await coordinator.synchronize(draft)
            #expect(await gateway.snapshot(scope) == before); #expect(await gateway.requests.count == 3)
        }
    }

    @Test func partialCreateUndoDeletesOnlyProvenPrefixAndFreshExternalContentConflicts() async throws {
        for external in [false, true] {
            let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
            let store = try LibraryStore(root: root); let gateway = FixturePlaylistGateway([], observedStore: store)
            let coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway); await coordinator.activate(OutboxFixture.lease)
            let draft = try await store.createRemotePlaylistDraft(account: "alice", server: "server", title: "Mine", tracks: [OutboxFixture.track(), OutboxFixture.track()])
            try await coordinator.synchronize(draft, maximumSteps: 2)
            let operation = try #require(await store.remotePlaylistJournal(account: "alice", server: "server").first)
            let owned = try #require(await store.playlistMutationDocument(draft)?.ownedCreateSnapshots[operation.id])
            #expect(owned.entries.count == 1)
            if external { await gateway.put(.init(scope: owned.scope, title: owned.title, entries: owned.entries + [.init(id: "external", track: OutboxFixture.track())], evidence: .stableComplete)) }
            let ids = try await store.undoPlaylistMutation(operation.id); #expect(ids.count == 1)
            try await coordinator.synchronize(draft)
            #expect(await store.mutationRecord(operation.id)?.status == .cancelled)
            if external {
                #expect(await gateway.requests.count == 2)
                #expect(await store.mutationRecord(ids[0])?.status == .conflicted)
                #expect(await gateway.snapshot(owned.scope)?.entries.count == 2)
            } else {
                #expect(await gateway.requests.count == 3)
                #expect(await store.mutationRecord(ids[0])?.status == .applied)
                #expect(await gateway.snapshot(owned.scope) == nil)
            }
        }
    }

    @Test func externalTitleInstalledBeforeRenameUndoCannotBecomeExpectedOwnedTitle() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot()); await coordinator.activate(OutboxFixture.lease)
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Mine"))
        try await coordinator.synchronize(OutboxFixture.scope)
        let theirs = OutboxFixture.snapshot(title: "Theirs")
        await gateway.put(theirs); try await store.installPlaylistMutationSnapshot(theirs)
        await #expect(throws: PlaylistMutationError.undoNeedsResolution) { try await store.undoPlaylistMutation(operation.id) }
        try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await gateway.snapshot(theirs.scope) == theirs)
        #expect(await gateway.requests.count == 1)
        #expect(await store.mutationRecord(operation.id)?.compensationIDs.isEmpty == true)
        #expect(await store.playlistMutationDocument(theirs.scope)?.conflictedCopy?.title == "Remote")
    }
}
