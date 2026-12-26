import Foundation
import RevAMPedDomain
import Synchronization
import Testing
@testable import LibraryStore

@Suite("Explicit durable playlist recovery", .serialized)
struct PlaylistRecoveryTests {
    @Test func atomicScopedInventoryIncludesEmptyDraftAliasAndOtherScopeIsolation() async throws {
        let (root, store, _, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        let empty = try await store.createRemotePlaylistDraft(account: "alice", server: "server", title: "Empty")
        let draft = try await store.createRemotePlaylistDraft(account: "alice", server: "server", title: "Mapped")
        await coordinator.activate(OutboxFixture.lease)
        try await coordinator.synchronize(draft)
        _ = try await store.createRemotePlaylistDraft(account: "bob", server: "server", title: "Other")
        _ = try await store.createRemotePlaylistDraft(account: "alice", server: "other", title: "Other server")
        let state = try await store.remotePlaylistState(account: "alice", server: "server")
        #expect(state.documents.map(\.scope) == [empty, draft])
        #expect(state.documents[1].acknowledged?.scope.target == .playlist("created-1"))
        #expect(state.records.count == 2 && state.records.map(\.status) == [.pending, .applied])
        let reopened = try LibraryStore(root: root)
        #expect(try await reopened.remotePlaylistState(account: "alice", server: "server") == state)
    }

    @Test func checkOutcomeConfirmsOneStepButNeverSendsSuffixOrCompensation() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        let base = OutboxFixture.snapshot()
        try await store.installPlaylistMutationSnapshot(base)
        let entries = [PlaylistMutationOccurrence(track: OutboxFixture.track()), PlaylistMutationOccurrence(track: OutboxFixture.track())]
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append(entries))
        await coordinator.activate(OutboxFixture.lease)
        await gateway.failReadAfterSend(.unavailable)
        try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await gateway.requests.count == 1)
        let before = try #require(await store.mutationRecord(operation.id))
        #expect(before.status == .uncertain && before.attempts[0].receipt != nil)
        _ = try await store.undoPlaylistMutation(operation.id)
        let result = try await coordinator.checkOutcome(OutboxFixture.scope, operationID: operation.id)
        #expect(result == .confirmed(operationID: operation.id, remainingSteps: 1))
        let after = try #require(await store.mutationRecord(operation.id))
        #expect(after.confirmedSteps == 1 && after.status == .pending && after.undoRequested)
        #expect(after.compensationIDs.isEmpty && after.attempts.count == 1)
        #expect(await gateway.requests.count == 1)
        #expect(await store.playlistMutationDocument(OutboxFixture.scope)?.projection.entries.last?.id == entries[1].id)
    }

    @Test func checkUnknownAppendKeepsEveryReceiptAndDoesNotCountMatchOrReplay() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([.init(track: OutboxFixture.track())]))
        await gateway.setBehaviors([.lostResponse]); await coordinator.activate(OutboxFixture.lease)
        try await coordinator.synchronize(OutboxFixture.scope)
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let record = try #require(await store.mutationRecord(operation.id))
        #expect(try await coordinator.checkOutcome(OutboxFixture.scope) == .stillUnknown(operationID: operation.id, issue: .ambiguousApplication))
        #expect(await store.mutationRecord(operation.id) == record)
        #expect(await store.playlistMutationDocument(OutboxFixture.scope) == document)
        #expect(await gateway.requests.count == 1)
    }

    @Test func usePlexPreservesUnknownCopyAndQuarantineAcrossRestartWithoutReplay() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let incoming = PlaylistMutationOccurrence(track: OutboxFixture.track())
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([incoming]))
        await gateway.setBehaviors([.lostResponse]); await coordinator.activate(OutboxFixture.lease)
        try await coordinator.synchronize(OutboxFixture.scope)
        let before = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let beforeRecord = try #require(await store.mutationRecord(operation.id))
        let review = try await coordinator.prepareRecovery(OutboxFixture.scope, expectedRevision: before.revision)
        let resolution = try await coordinator.resolveRecovery(ticketID: review.id, choice: .usePlex)
        #expect(resolution.unknownArchivedOperationIDs == [operation.id] && resolution.newOperationIDs.isEmpty)
        let after = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        #expect(after.revision == resolution.revision && after.revision != before.revision)
        #expect(after.conflictedCopy == nil && after.projection == review.remote)
        #expect(after.quarantinedOperationIDs == [operation.id])
        #expect(after.recoveryHistory[0].projection == before.projection && after.recoveryHistory[0].conflictedCopy == before.conflictedCopy)
        #expect(after.recoveryHistory[0].records == [beforeRecord])
        #expect(await store.mutationRecord(operation.id) == beforeRecord)
        #expect(after.occurrenceMappings[incoming.id] == nil)
        await #expect(throws: PlaylistRecoveryError.archivedChange) { try await store.undoPlaylistMutation(operation.id) }
        await coordinator.activate(nil)
        let reopened = try LibraryStore(root: root)
        let fresh = PlaylistSyncCoordinator(store: reopened, gateway: gateway); await fresh.activate(OutboxFixture.lease)
        try await fresh.synchronize(OutboxFixture.scope)
        #expect(await gateway.requests.count == 1)
        #expect(await reopened.playlistMutationDocument(OutboxFixture.scope) == after)
        #expect(await reopened.mutationRecord(operation.id) == beforeRecord)
        try await reopened.installPlaylistMutationSnapshot(try #require(await gateway.snapshot(OutboxFixture.scope)))
        #expect(await reopened.playlistMutationHead(OutboxFixture.scope) == nil)
    }

    @Test func explicitRebaseKeepsExternalOccurrencesAndOnlyMovesChosenRepeatedCopy() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let old = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Local title"))
        await gateway.put(OutboxFixture.snapshot(["a", "external", "b", "c"], title: "Another title"))
        await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(OutboxFixture.scope)
        let before = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let review = try await coordinator.prepareRecovery(OutboxFixture.scope, expectedRevision: before.revision)
        let chosen = try #require(review.remote.entries.first { $0.serverID == "b" })
        let first = try #require(review.remote.entries.first { $0.serverID == "a" })
        let result = try await coordinator.resolveRecovery(ticketID: review.id,
            choice: .rebase([.move([chosen.id], after: nil), .remove([first.id]), .rename("Reviewed title")]))
        #expect(result.newOperationIDs.count == 3)
        #expect(await gateway.requests.isEmpty)
        let pending = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        #expect(pending.projection.entries.map(\.serverID) == ["b", "external", "c"])
        #expect(pending.projection.entries.first?.id == chosen.id && pending.quarantinedOperationIDs == [old.id])
        try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await gateway.snapshot(OutboxFixture.scope)?.entries.map(\.id) == ["b", "external", "c"])
        #expect(await gateway.snapshot(OutboxFixture.scope)?.title == "Reviewed title")
        #expect(await gateway.requests.count == 3)
    }

    @Test func ambiguousAppendCannotBeReplayedAsNewAppend() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let occurrence = PlaylistMutationOccurrence(track: OutboxFixture.track())
        _ = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([occurrence]))
        await gateway.setBehaviors([.lostResponse]); await coordinator.activate(OutboxFixture.lease)
        try await coordinator.synchronize(OutboxFixture.scope)
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let review = try await coordinator.prepareRecovery(OutboxFixture.scope, expectedRevision: document.revision)
        await #expect(throws: PlaylistRecoveryError.ambiguousWrite) {
            try await coordinator.resolveRecovery(ticketID: review.id, choice: .rebase([.append([.init(track: OutboxFixture.track())])]))
        }
        #expect(await store.playlistMutationDocument(OutboxFixture.scope) == document)
        #expect(await gateway.requests.count == 1)
    }

    @Test(arguments: ["revision", "fingerprint", "capability", "ticket", "anchor"])
    func staleOrInvalidReviewNeverCommits(kind: String) async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        _ = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Pending"))
        await coordinator.activate(OutboxFixture.lease)
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let review = try await coordinator.prepareRecovery(OutboxFixture.scope, expectedRevision: document.revision)
        var ticket = review.id, choice = PlaylistRecoveryChoice.usePlex
        switch kind {
        case "revision": _ = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([.init(track: OutboxFixture.track())]))
        case "fingerprint": await gateway.put(OutboxFixture.snapshot(["a", "b", "c", "external"]))
        case "capability": coordinator.retireRecoveryAdmission(); await coordinator.activate(nil); await coordinator.activate(OutboxFixture.lease)
        case "ticket": ticket = UUID()
        default: choice = .rebase([.move([review.remote.entries[0].id], after: UUID())])
        }
        let before = try Data(contentsOf: root.appendingPathComponent("library-v1.json"))
        await #expect(throws: (any Error).self) { try await coordinator.resolveRecovery(ticketID: ticket, choice: choice) }
        #expect(try Data(contentsOf: root.appendingPathComponent("library-v1.json")) == before)
        #expect(await gateway.requests.isEmpty)
    }

    @Test(arguments: ["prepare", "resolve", "check"])
    func heldObservationCannotMintOrCommitAcrossSameLeaseABA(kind: String) async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Pending"))
        await coordinator.activate(OutboxFixture.lease)
        if kind == "check" {
            await gateway.failReadAfterSend(.unavailable); try await coordinator.synchronize(OutboxFixture.scope)
        }
        let before = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let review = kind == "resolve" ? try await coordinator.prepareRecovery(OutboxFixture.scope, expectedRevision: before.revision) : nil
        let gate = OutboxGate(); await gateway.holdRead(number: await gateway.reads.count + 1, gate: gate)
        let task = Task {
            switch kind {
            case "prepare": _ = try await coordinator.prepareRecovery(OutboxFixture.scope, expectedRevision: before.revision)
            case "resolve": _ = try await coordinator.resolveRecovery(ticketID: try #require(review?.id), choice: .usePlex)
            default: _ = try await coordinator.checkOutcome(OutboxFixture.scope, operationID: operation.id)
            }
        }
        await gate.waitForArrival()
        coordinator.retireRecoveryAdmission(); await coordinator.activate(nil); await coordinator.activate(OutboxFixture.lease)
        await gate.release()
        await #expect(throws: PlaylistRecoveryError.sessionChanged) { try await task.value }
        #expect(await store.playlistMutationDocument(OutboxFixture.scope) == before)
        #expect(await gateway.requests.count == (kind == "check" ? 1 : 0))
        let newReview = try await coordinator.prepareRecovery(OutboxFixture.scope, expectedRevision: before.revision)
        #expect(newReview.expectedRevision == before.revision)
    }

    @Test func privateGateRejectsSupersededInstallAndEqualLeaseAdmission() async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root), gate = PlaylistRecoveryAdmissionGate()
        let old = gate.begin(OutboxFixture.lease)
        await store.activatePlaylistMutationLease(OutboxFixture.lease, gate: gate, capability: old)
        let nilCapability = gate.begin(nil), latest = gate.begin(OutboxFixture.lease)
        await store.activatePlaylistMutationLease(OutboxFixture.lease, gate: gate, capability: latest)
        await store.activatePlaylistMutationLease(nil, gate: gate, capability: nilCapability)
        #expect(await store.playlistMutationLease == OutboxFixture.lease && gate.isCurrent(latest))
        #expect(throws: PlaylistRecoveryError.sessionChanged) { try gate.admit(old) {} }
        gate.retire()
        #expect(throws: PlaylistRecoveryError.sessionChanged) { try gate.capture(OutboxFixture.scope) }
    }

    @Test func finalStoreAdmissionRejectsOldGenerationDespiteRestoredEqualLease() async throws {
        let (root, store, _, _) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        let snapshot = OutboxFixture.snapshot(); try await store.installPlaylistMutationSnapshot(snapshot)
        _ = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Pending"))
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let records = await store.remotePlaylistJournal(account: "alice", server: "server")
        let gate = PlaylistRecoveryAdmissionGate(), old = gate.begin(OutboxFixture.lease)
        await store.activatePlaylistMutationLease(OutboxFixture.lease, gate: gate, capability: old)
        gate.retire(); let latest = gate.begin(OutboxFixture.lease)
        await store.activatePlaylistMutationLease(OutboxFixture.lease, gate: gate, capability: latest)
        let bytes = try Data(contentsOf: root.appendingPathComponent("library-v1.json"))
        await #expect(throws: PlaylistRecoveryError.sessionChanged) {
            try await store.commitPlaylistRecovery(OutboxFixture.scope, observed: snapshot, mappings: document.occurrenceMappings,
                choice: .usePlex, affectedOperationIDs: recoveryAffectedIDs(document, records: records),
                admission: .init(gate: gate, capability: old, revision: document.revision))
        }
        #expect(try Data(contentsOf: root.appendingPathComponent("library-v1.json")) == bytes)
        #expect(await store.playlistMutationDocument(OutboxFixture.scope) == document)
    }

    @Test func admittedCommitSurvivesSynchronousRetirementWithoutHoldingGateAcrossWriter() async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let writer = RecoveryObservingWriter(), store = try LibraryStore(root: root, manifestWriter: writer.write)
        let gateway = FixturePlaylistGateway([OutboxFixture.snapshot()])
        let coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        _ = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Pending"))
        await coordinator.activate(OutboxFixture.lease)
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let review = try await coordinator.prepareRecovery(OutboxFixture.scope, expectedRevision: document.revision)
        writer.arm { coordinator.retireRecoveryAdmission() }
        let result = try await coordinator.resolveRecovery(ticketID: review.id, choice: .usePlex)
        #expect(result.revision != document.revision && writer.callbackCount == 1)
        #expect(await store.playlistMutationDocument(OutboxFixture.scope)?.recoveryHistory.count == 1)
        #expect(await gateway.requests.isEmpty)
        await #expect(throws: PlaylistRecoveryError.sessionChanged) {
            try await coordinator.prepareRecovery(OutboxFixture.scope, expectedRevision: result.revision)
        }
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.playlistMutationDocument(OutboxFixture.scope)?.revision == result.revision)
    }

    @Test func cancellationBeforeAdmissionDoesNotCommit() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        _ = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Pending"))
        await coordinator.activate(OutboxFixture.lease)
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let review = try await coordinator.prepareRecovery(OutboxFixture.scope, expectedRevision: document.revision)
        let gate = OutboxGate(); await gateway.holdRead(number: 2, gate: gate)
        let task = Task { try await coordinator.resolveRecovery(ticketID: review.id, choice: .usePlex) }
        await gate.waitForArrival(); task.cancel(); await gate.release()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await store.playlistMutationDocument(OutboxFixture.scope) == document)
        #expect(await gateway.requests.isEmpty)
    }

    @Test func failedResolutionWriterPreservesWholePriorManifestAndDraft() async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let writer = OutboxManifestWriter(), store = try LibraryStore(root: root, manifestWriter: writer.write)
        let gateway = FixturePlaylistGateway([OutboxFixture.snapshot()]), coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        _ = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Pending"))
        await coordinator.activate(OutboxFixture.lease)
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let review = try await coordinator.prepareRecovery(OutboxFixture.scope, expectedRevision: document.revision)
        let bytes = try Data(contentsOf: root.appendingPathComponent("library-v1.json")); writer.arm(.next)
        await #expect(throws: MusicError.self) { try await coordinator.resolveRecovery(ticketID: review.id, choice: .usePlex) }
        #expect(try Data(contentsOf: root.appendingPathComponent("library-v1.json")) == bytes)
        #expect(await store.playlistMutationDocument(OutboxFixture.scope) == document)
        #expect(await gateway.requests.isEmpty)
    }

    @Test func confirmedUndoStillCompensatesButArchivedCompensationCannotRevive() async throws {
        let (root, store, _, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Changed"))
        await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(OutboxFixture.scope)
        let compensation = try #require(try await store.undoPlaylistMutation(operation.id).first)
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let review = try await coordinator.prepareRecovery(OutboxFixture.scope, expectedRevision: document.revision)
        _ = try await coordinator.resolveRecovery(ticketID: review.id, choice: .usePlex)
        let after = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        #expect(Set(after.quarantinedOperationIDs) == Set([operation.id, compensation]))
        await #expect(throws: PlaylistRecoveryError.archivedChange) { try await store.undoPlaylistMutation(operation.id) }
        await #expect(throws: PlaylistRecoveryError.archivedChange) { try await store.undoPlaylistMutation(compensation) }
    }

    @Test func discardOnlyNeverDispatchedSuffixPreservesCopyAndRejectsUnknown() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let first = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Pending"))
        let second = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([.init(track: OutboxFixture.track())]))
        await coordinator.activate(OutboxFixture.lease)
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        await #expect(throws: PlaylistRecoveryError.invalidChoice) {
            try await coordinator.discardUnsentPlaylistChanges(OutboxFixture.scope, operationIDs: [first.id], expectedRevision: document.revision)
        }
        let resolution = try await coordinator.discardUnsentPlaylistChanges(OutboxFixture.scope,
            operationIDs: [first.id, second.id], expectedRevision: document.revision)
        let after = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        #expect(after.recoveryHistory[0].projection == document.projection && after.revision == resolution.revision)
        #expect(await gateway.requests.isEmpty && after.projection.title == "Remote")
        let unknown = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([.init(track: OutboxFixture.track())]))
        await gateway.setBehaviors([.lostResponse]); try await coordinator.synchronize(OutboxFixture.scope)
        let uncertain = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        await #expect(throws: PlaylistRecoveryError.invalidChoice) {
            try await coordinator.discardUnsentPlaylistChanges(OutboxFixture.scope, operationIDs: [unknown.id], expectedRevision: uncertain.revision)
        }
        #expect(await store.playlistMutationDocument(OutboxFixture.scope) == uncertain)
    }

    @Test(arguments: ["unknownCreate", "smart", "readOnly", "incomplete", "foreign"])
    func unsupportedObservationPreservesOriginalCopy(kind: String) async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        await coordinator.activate(OutboxFixture.lease)
        let scope: PlaylistMutationScope
        if kind == "unknownCreate" {
            scope = try await store.createRemotePlaylistDraft(account: "alice", server: "server", title: "Unknown")
        } else {
            scope = OutboxFixture.scope; try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
            _ = try await store.enqueuePlaylistMutation(scope, intent: .rename("Pending"))
            if kind == "smart" || kind == "readOnly" {
                await gateway.put(OutboxFixture.snapshot(editable: kind != "readOnly", smart: kind == "smart"))
            } else if kind == "incomplete" {
                await gateway.put(.init(scope: scope, title: "Remote", entries: [], evidence: .incomplete))
            }
        }
        let document = try #require(await store.playlistMutationDocument(scope))
        if kind == "foreign" { await coordinator.activate(.init(account: "bob", server: "server")) }
        await #expect(throws: (any Error).self) { try await coordinator.prepareRecovery(scope, expectedRevision: document.revision) }
        #expect(await store.playlistMutationDocument(scope) == document)
        #expect(await gateway.requests.isEmpty)
    }

    @Test(arguments: ["revision", "recoveryHistory", "quarantinedOperationIDs", "recoveryVersion"])
    func presentNullRecoveryFieldCannotEraseReplayBarrier(field: String) async throws {
        let (root, store, _, _) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(document)) as? [String: Any])
        object[field] = NSNull()
        let bytes = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(PlaylistMutationDocument.self, from: bytes) }
    }

    @Test func absentLegacyRecoveryFieldsMigrateAndFutureVersionLeavesOriginalBytesUntouched() async throws {
        let (root, store, _, _) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let url = root.appendingPathComponent("library-v1.json")
        var manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var documents = try #require(manifest["playlistMutationDocuments"] as? [[String: Any]])
        for key in ["revision", "recoveryHistory", "quarantinedOperationIDs", "recoveryVersion"] { documents[0].removeValue(forKey: key) }
        manifest["playlistMutationDocuments"] = documents
        try JSONSerialization.data(withJSONObject: manifest).write(to: url)
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.playlistMutationDocument(OutboxFixture.scope)?.recoveryHistory.isEmpty == true)
        manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        documents = try #require(manifest["playlistMutationDocuments"] as? [[String: Any]])
        documents[0]["recoveryVersion"] = 2; manifest["playlistMutationDocuments"] = documents
        let future = try JSONSerialization.data(withJSONObject: manifest); try future.write(to: url)
        #expect(throws: LibraryStoreError.unsupportedVersion) { try LibraryStore(root: root) }
        #expect(try Data(contentsOf: url) == future)
    }

    @Test func historyDecisionLimitAbortsWithoutSilentEviction() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        let snapshot = OutboxFixture.snapshot(); try await store.installPlaylistMutationSnapshot(snapshot)
        var manifest = await store.manifest
        let document = manifest.playlistMutationDocuments[0]
        manifest.playlistMutationDocuments[0].recoveryHistory = (0..<128).map { _ in
            .init(scope: document.scope, revisionBefore: UUID(), acknowledged: snapshot,
                  projection: document.projection, conflictedCopy: nil, occurrenceMappings: document.occurrenceMappings,
                  ownedCreateSnapshots: [:], records: [], affectedOperationIDs: [], decision: .usePlex, observed: snapshot,
                  reviewOccurrenceMappings: document.occurrenceMappings)
        }
        try await store.commit(manifest); await coordinator.activate(OutboxFixture.lease)
        let review = try await coordinator.prepareRecovery(OutboxFixture.scope, expectedRevision: document.revision)
        let bytes = try Data(contentsOf: root.appendingPathComponent("library-v1.json"))
        await #expect(throws: PlaylistRecoveryError.historyFull) { try await coordinator.resolveRecovery(ticketID: review.id, choice: .usePlex) }
        #expect(try Data(contentsOf: root.appendingPathComponent("library-v1.json")) == bytes)
        #expect(await store.playlistMutationDocument(OutboxFixture.scope)?.recoveryHistory.count == 128)
        #expect(await gateway.requests.isEmpty)
    }

    @Test func queuedStoreAdmissionCannotCrossRetirementAndSupersededInstallation() async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let writer = RecoveryObservingWriter(), store = try LibraryStore(root: root, manifestWriter: writer.write)
        let snapshot = OutboxFixture.snapshot(); try await store.installPlaylistMutationSnapshot(snapshot)
        _ = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Pending"))
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let records = await store.remotePlaylistJournal(account: "alice", server: "server")
        let gate = PlaylistRecoveryAdmissionGate(), old = gate.begin(OutboxFixture.lease)
        await store.activatePlaylistMutationLease(OutboxFixture.lease, gate: gate, capability: old)
        let held = RecoveryBoundedHold(); writer.arm { held.pause() }
        let unrelated = Task { try await store.saveQueue(.init(entries: [], position: 0), account: "alice") }
        try await held.waitForArrival()
        let resolution = Task {
            try await store.commitPlaylistRecovery(OutboxFixture.scope, observed: snapshot, mappings: document.occurrenceMappings,
                choice: .usePlex, affectedOperationIDs: recoveryAffectedIDs(document, records: records),
                admission: .init(gate: gate, capability: old, revision: document.revision))
        }
        let obsolete = gate.begin(nil), latest = gate.begin(OutboxFixture.lease)
        let staleInstall = Task { await store.activatePlaylistMutationLease(nil, gate: gate, capability: obsolete) }
        let newInstall = Task { await store.activatePlaylistMutationLease(OutboxFixture.lease, gate: gate, capability: latest) }
        held.release(); try await unrelated.value; await staleInstall.value; await newInstall.value
        await #expect(throws: PlaylistRecoveryError.sessionChanged) { try await resolution.value }
        #expect(!held.timedOut && gate.isCurrent(latest))
        #expect(await store.playlistMutationLease == OutboxFixture.lease)
        #expect(await store.playlistMutationDocument(OutboxFixture.scope) == document)
    }

    @Test func cancellationAfterAdmissionReturnsAcceptedDurableReceipt() async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let writer = RecoveryObservingWriter(), store = try LibraryStore(root: root, manifestWriter: writer.write)
        let gateway = FixturePlaylistGateway([OutboxFixture.snapshot()]), coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        _ = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Pending"))
        await coordinator.activate(OutboxFixture.lease)
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let review = try await coordinator.prepareRecovery(OutboxFixture.scope, expectedRevision: document.revision)
        let hold = RecoveryBoundedHold(); writer.arm { hold.pause() }
        let task = Task { try await coordinator.resolveRecovery(ticketID: review.id, choice: .usePlex) }
        try await hold.waitForArrival(); task.cancel(); hold.release()
        let receipt = try await task.value
        #expect(task.isCancelled && !hold.timedOut && receipt.revision != document.revision)
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.playlistMutationDocument(OutboxFixture.scope)?.revision == receipt.revision)
        #expect(await gateway.requests.isEmpty)
    }

    @Test(arguments: [true, false])
    func checkDeletionRequiresConcreteAcknowledgementWhenOnlyNotVisible(acknowledged: Bool) async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root), snapshot = OutboxFixture.snapshot()
        let gateway = MetadataAcknowledgementGateway(snapshot, modes: [acknowledged ? .metadata : .noAcknowledgement])
        let coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
        try await store.installPlaylistMutationSnapshot(snapshot)
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .delete)
        await coordinator.activate(OutboxFixture.lease); await gateway.failNextPostSendRead()
        try await coordinator.synchronize(OutboxFixture.scope)
        let before = try #require(await store.mutationRecord(operation.id))
        let result = try await coordinator.checkOutcome(OutboxFixture.scope)
        if acknowledged {
            #expect(result == .confirmed(operationID: operation.id, remainingSteps: 0))
            #expect(await store.playlistMutationDocument(OutboxFixture.scope)?.acknowledgedMissing == true)
        } else {
            #expect(result == .stillUnknown(operationID: operation.id, issue: .unavailable))
            #expect(await store.mutationRecord(operation.id) == before)
        }
        #expect(await gateway.requests.count == 1)
    }

    @Test func archivedOccurrenceUUIDCannotBeReusedForANewAppend() async throws {
        let (root, store, _, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let old = PlaylistMutationOccurrence(track: OutboxFixture.track())
        _ = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([old]))
        await coordinator.activate(OutboxFixture.lease)
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let review = try await coordinator.prepareRecovery(OutboxFixture.scope, expectedRevision: document.revision)
        await #expect(throws: PlaylistRecoveryError.invalidChoice) {
            try await coordinator.resolveRecovery(ticketID: review.id, choice: .rebase([.append([old])]))
        }
        #expect(await store.playlistMutationDocument(OutboxFixture.scope) == document)
    }

    @Test func durableRevisionTracksReceiptsButNotUnrelatedQueueWrites() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let initial = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        try await store.saveQueue(.init(entries: [], position: 0), account: "alice")
        #expect(await store.playlistMutationDocument(OutboxFixture.scope)?.revision == initial.revision)
        _ = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([.init(track: OutboxFixture.track())]))
        let pending = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        #expect(pending.revision != initial.revision)
        await coordinator.activate(OutboxFixture.lease); await gateway.failReadAfterSend(.unavailable)
        try await coordinator.synchronize(OutboxFixture.scope)
        let uncertain = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        #expect(uncertain.revision != pending.revision)
        _ = try await coordinator.checkOutcome(OutboxFixture.scope)
        let confirmed = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        #expect(confirmed.revision != uncertain.revision)
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.playlistMutationDocument(OutboxFixture.scope)?.revision == confirmed.revision)
    }

    @Test(arguments: ["archiveVersion", "quarantineDuplicate", "quarantineForeign", "revisionMalformed"])
    func malformedRecoveryManifestPreservesExactOriginalBackup(kind: String) async throws {
        let (root, store, _, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        _ = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Pending"))
        await coordinator.activate(OutboxFixture.lease)
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let review = try await coordinator.prepareRecovery(OutboxFixture.scope, expectedRevision: document.revision)
        _ = try await coordinator.resolveRecovery(ticketID: review.id, choice: .usePlex)
        let url = root.appendingPathComponent("library-v1.json")
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var documents = try #require(object["playlistMutationDocuments"] as? [[String: Any]])
        switch kind {
        case "archiveVersion":
            var history = try #require(documents[0]["recoveryHistory"] as? [[String: Any]])
            history[0]["version"] = 2; documents[0]["recoveryHistory"] = history
        case "quarantineDuplicate":
            let ids = try #require(documents[0]["quarantinedOperationIDs"] as? [String]); documents[0]["quarantinedOperationIDs"] = ids + ids
        case "quarantineForeign": documents[0]["quarantinedOperationIDs"] = [UUID().uuidString]
        default: documents[0]["revision"] = "invalid"
        }
        object["playlistMutationDocuments"] = documents
        let malformed = try JSONSerialization.data(withJSONObject: object); try malformed.write(to: url)
        if kind == "archiveVersion" {
            #expect(throws: LibraryStoreError.unsupportedVersion) { try LibraryStore(root: root) }
            #expect(try Data(contentsOf: url) == malformed)
        } else {
            let reopened = try LibraryStore(root: root)
            #expect(await reopened.playlistMutationDocument(OutboxFixture.scope) == nil)
            let backups = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            let preserved = try backups.contains { backup in
                guard backup.lastPathComponent.hasPrefix("recovery-") else { return false }
                return try Data(contentsOf: backup) == malformed
            }
            #expect(preserved)
        }
    }

    @Test(arguments: ["document", "archive", "archiveAndDocument"])
    func futureRecoveryMarkerWinsBeforeMalformedDependentBodyAndDoesNotWrite(kind: String) async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let writer = RecoveryObservingWriter(), store = try LibraryStore(root: root, manifestWriter: writer.write)
        let gateway = FixturePlaylistGateway([OutboxFixture.snapshot()]), coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
        let media = recoveryWaveData(), original = root.appendingPathComponent("protected-fixture.wav")
        try media.write(to: original)
        let track = Track(id: OutboxFixture.track("protected").id, title: "Protected", artist: "Fixture", album: "Fixture",
            parts: [.init(id: "protected-part", path: "/library/parts/protected/original.wav", size: Int64(media.count))])
        _ = try await store.importOriginalFile(original, track: track, part: track.parts[0], retentionID: "fixture-protected",
            metadataInspector: { _ in .init(codec: "lpcm", container: "wav", sampleRate: 44_100, bitDepth: 16, channels: 1) })
        let maybeProtectedURL = try await store.localURL(for: track.id)
        let protectedURL = try #require(maybeProtectedURL)
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        _ = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Pending"))
        await coordinator.activate(OutboxFixture.lease)
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let review = try await coordinator.prepareRecovery(OutboxFixture.scope, expectedRevision: document.revision)
        _ = try await coordinator.resolveRecovery(ticketID: review.id, choice: .usePlex)
        let url = root.appendingPathComponent("library-v1.json")
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var documents = try #require(object["playlistMutationDocuments"] as? [[String: Any]])
        if kind == "document" {
            documents[0]["recoveryVersion"] = 2; documents[0]["projection"] = NSNull()
        } else {
            var history = try #require(documents[0]["recoveryHistory"] as? [[String: Any]])
            history[0]["version"] = 2; history[0]["projection"] = NSNull(); documents[0]["recoveryHistory"] = history
            if kind == "archiveAndDocument" { documents[0]["projection"] = NSNull() }
        }
        object["playlistMutationDocuments"] = documents
        let future = try JSONSerialization.data(withJSONObject: object); try future.write(to: url)
        let beforeFiles = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        writer.arm { Issue.record("Future recovery schema must never enter the writer") }
        #expect(throws: LibraryStoreError.unsupportedVersion) { try LibraryStore(root: root, manifestWriter: writer.write) }
        #expect(writer.callbackCount == 0)
        #expect(try Data(contentsOf: protectedURL) == media)
        #expect(try Data(contentsOf: original) == media)
        #expect(try Data(contentsOf: url) == future)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == beforeFiles)
    }

    @Test func historyByteLimitPreservesPriorHistoryWithoutEviction() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        let snapshot = OutboxFixture.snapshot((0..<320).map { "entry-\($0)" })
        try await store.installPlaylistMutationSnapshot(snapshot)
        var manifest = await store.manifest; let document = manifest.playlistMutationDocuments[0]
        let archive = PlaylistRecoveryArchive(scope: document.scope, revisionBefore: UUID(), acknowledged: snapshot,
            projection: document.projection, conflictedCopy: nil, occurrenceMappings: document.occurrenceMappings,
            ownedCreateSnapshots: [:], records: [], affectedOperationIDs: [], decision: .usePlex, observed: snapshot,
            reviewOccurrenceMappings: document.occurrenceMappings)
        var history: [PlaylistRecoveryArchive] = []
        while true {
            let candidate = history + [archiveReplacingID(archive)]
            if try JSONEncoder().encode(candidate).count > 8 * 1_024 * 1_024 { break }
            history = candidate
        }
        #expect(!history.isEmpty && history.count < 128)
        manifest.playlistMutationDocuments[0].recoveryHistory = history; try await store.commit(manifest)
        await coordinator.activate(OutboxFixture.lease)
        let review = try await coordinator.prepareRecovery(OutboxFixture.scope, expectedRevision: document.revision)
        let bytes = try Data(contentsOf: root.appendingPathComponent("library-v1.json"))
        await #expect(throws: PlaylistRecoveryError.historyFull) { try await coordinator.resolveRecovery(ticketID: review.id, choice: .usePlex) }
        #expect(try Data(contentsOf: root.appendingPathComponent("library-v1.json")) == bytes)
        #expect(await store.playlistMutationDocument(OutboxFixture.scope)?.recoveryHistory == history)
        #expect(await gateway.requests.isEmpty)
    }

    @Test func resolutionDoesNotRewriteQueueLocalJournalOrDownloadsSnapshot() async throws {
        let (root, store, _, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        let queue = QueueSnapshot(entries: [.init(track: OutboxFixture.track()), .init(track: OutboxFixture.track())], position: 13)
        try await store.saveQueue(queue, account: "alice")
        let local = try await store.createLocalPlaylist(title: "Local", account: "alice", tracks: [OutboxFixture.track()])
        let localJournal = await store.playlistJournal(account: "alice")
        let downloads = try await store.downloadsSnapshot(account: "alice")
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        _ = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Pending"))
        await coordinator.activate(OutboxFixture.lease)
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let review = try await coordinator.prepareRecovery(OutboxFixture.scope, expectedRevision: document.revision)
        _ = try await coordinator.resolveRecovery(ticketID: review.id, choice: .usePlex)
        #expect(await store.queue(account: "alice") == queue)
        #expect(await store.localPlaylists(account: "alice") == [local])
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        #expect(try encoder.encode(await store.playlistJournal(account: "alice")) == encoder.encode(localJournal))
        let afterDownloads = try await store.downloadsSnapshot(account: "alice")
        #expect(afterDownloads.account == downloads.account && afterDownloads.protectedBytes == downloads.protectedBytes)
        #expect(try encoder.encode(afterDownloads.offlineTracks) == encoder.encode(downloads.offlineTracks))
        #expect(try encoder.encode(afterDownloads.jobs) == encoder.encode(downloads.jobs))
        #expect(try encoder.encode(afterDownloads.collections) == encoder.encode(downloads.collections))
    }
}

/// Calls only a synchronous injected callback after admission, before the genuine atomic write.
private final class RecoveryObservingWriter: Sendable {
    private struct State: Sendable { var callback: (@Sendable () -> Void)?; var calls = 0 }
    private let state = Mutex(State())
    var callbackCount: Int { state.withLock { $0.calls } }
    func arm(_ callback: @escaping @Sendable () -> Void) { state.withLock { $0.callback = callback } }
    func write(_ data: Data, _ url: URL) throws {
        let callback = state.withLock { value -> (@Sendable () -> Void)? in
            let callback = value.callback; value.callback = nil
            if callback != nil { value.calls += 1 }; return callback
        }
        callback?()
        try data.write(to: url, options: .atomic)
    }
}

/// Bounded synchronous writer hold; it never blocks the async caller or holds the admission mutex.
private final class RecoveryBoundedHold: Sendable {
    private struct State: Sendable { var reached = false; var released = false; var timedOut = false }
    private let state = Mutex(State())
    var timedOut: Bool { state.withLock { $0.timedOut } }
    func pause() {
        state.withLock { $0.reached = true }
        let deadline = Date().addingTimeInterval(2)
        while !state.withLock({ $0.released }) {
            if Date() >= deadline { state.withLock { $0.timedOut = true }; break }
            Thread.sleep(forTimeInterval: 0.001)
        }
    }
    func waitForArrival() async throws {
        let deadline = Date().addingTimeInterval(2)
        while !state.withLock({ $0.reached }) {
            if Date() >= deadline { throw PlaylistRecoveryError.staleReview }
            try await Task.sleep(for: .milliseconds(1))
        }
    }
    func release() { state.withLock { $0.released = true } }
}

private func archiveReplacingID(_ archive: PlaylistRecoveryArchive) -> PlaylistRecoveryArchive {
    .init(scope: archive.scope, revisionBefore: archive.revisionBefore, acknowledged: archive.acknowledged,
        projection: archive.projection, conflictedCopy: archive.conflictedCopy, occurrenceMappings: archive.occurrenceMappings,
        ownedCreateSnapshots: archive.ownedCreateSnapshots, records: archive.records, affectedOperationIDs: archive.affectedOperationIDs,
        decision: archive.decision, observed: archive.observed, reviewOccurrenceMappings: archive.reviewOccurrenceMappings,
        replacementIntents: archive.replacementIntents, newOperationIDs: archive.newOperationIDs)
}

/// Synthetic PCM data verifies retained bytes through the real Store; no player or output is created.
private func recoveryWaveData() -> Data {
    var data = Data()
    func text(_ value: String) { data.append(contentsOf: value.utf8) }
    func little<T: FixedWidthInteger>(_ number: T) {
        var value = number.littleEndian; withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
    }
    let payload: UInt32 = 8_820
    text("RIFF"); little(UInt32(36) + payload); text("WAVEfmt "); little(UInt32(16))
    little(UInt16(1)); little(UInt16(1)); little(UInt32(44_100)); little(UInt32(88_200)); little(UInt16(2)); little(UInt16(16))
    text("data"); little(payload); data.append(Data(repeating: 0, count: Int(payload)))
    return data
}
