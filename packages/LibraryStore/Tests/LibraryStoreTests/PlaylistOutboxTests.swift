import Foundation
import RevAMPedDomain
import Synchronization
import Testing
@testable import LibraryStore

enum OutboxFixture {
    static let scope = PlaylistMutationScope(account: "alice", server: "server", target: .playlist("list"))
    static let lease = PlaylistMutationLease(account: "alice", server: "server")
    static func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-outbox-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true); return url
    }
    static func track(_ key: String = "song", account: String = "alice", server: String = "server", library: String = "music") -> Track {
        .init(id: .init(account: account, server: server, library: library, key: key), title: key, artist: "Fixture", album: "Album")
    }
    static func snapshot(_ ids: [String] = ["a", "b", "c"], scope: PlaylistMutationScope = scope,
                         title: String = "Remote", editable: Bool = true, smart: Bool = false) -> PlaylistServerSnapshot {
        .init(scope: scope, title: title, isSmart: smart, canEdit: editable,
              entries: ids.map { .init(id: $0, track: track(account: scope.account, server: scope.server)) }, evidence: .stableComplete)
    }
    static func rig(_ snapshot: PlaylistServerSnapshot = snapshot()) throws -> (URL, LibraryStore, FixturePlaylistGateway, PlaylistSyncCoordinator) {
        let root = try directory(); let store = try LibraryStore(root: root)
        let gateway = FixturePlaylistGateway([snapshot], observedStore: store)
        return (root, store, gateway, PlaylistSyncCoordinator(store: store, gateway: gateway))
    }
}

/// Pauses at a real gateway suspension without sleeps or scheduler assumptions.
actor OutboxGate {
    private var reached = false
    private var released = false
    private var arrivals: [CheckedContinuation<Void, Never>] = []
    private var waiting: CheckedContinuation<Void, Never>?
    func pause() async {
        reached = true; arrivals.forEach { $0.resume() }; arrivals = []
        if !released { await withCheckedContinuation { waiting = $0 } }
    }
    func waitForArrival() async {
        if !reached { await withCheckedContinuation { arrivals.append($0) } }
    }
    func release() { released = true; waiting?.resume(); waiting = nil }
}

actor FixturePlaylistGateway: PlaylistMutationGateway {
    enum Behavior: Sendable { case success, lostResponse, throwAfterApply, notSent(PlaylistMutationIssue), malformedReceipt }
    enum TransportFailure: Error { case lost }
    private var snapshots: [PlaylistMutationScope: PlaylistServerSnapshot]
    private let observedStore: LibraryStore?
    private var behavior: [Behavior] = []
    private var sendGate: OutboxGate?
    private var readGate: (Int, OutboxGate)?
    private var unavailableAfterSend: PlaylistMutationIssue?
    private var unavailableNextRead: PlaylistMutationIssue?
    private var serial = 0
    private(set) var requests: [PlaylistMutationRequest] = []
    private(set) var reads: [PlaylistMutationScope] = []
    private(set) var events: [String] = []
    private(set) var durableAttemptsObserved: [Bool] = []
    private(set) var leases: [PlaylistMutationLease] = []
    init(_ snapshots: [PlaylistServerSnapshot], observedStore: LibraryStore? = nil) {
        self.snapshots = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.scope, $0) }); self.observedStore = observedStore
    }
    func setBehaviors(_ values: [Behavior]) { behavior = values }
    func holdNextSend(_ gate: OutboxGate) { sendGate = gate }
    func holdRead(number: Int, gate: OutboxGate) { readGate = (number, gate) }
    func failReadAfterSend(_ issue: PlaylistMutationIssue) { unavailableAfterSend = issue }
    func failNextRead(_ issue: PlaylistMutationIssue) { unavailableNextRead = issue }
    func put(_ snapshot: PlaylistServerSnapshot) { snapshots[snapshot.scope] = snapshot }
    func erase(_ scope: PlaylistMutationScope) { snapshots[scope] = nil }
    func snapshot(_ scope: PlaylistMutationScope) -> PlaylistServerSnapshot? { snapshots[scope] }
    func read(_ scope: PlaylistMutationScope, lease: PlaylistMutationLease) async throws -> PlaylistMutationRead {
        reads.append(scope); events.append("read"); leases.append(lease)
        let value: PlaylistMutationRead
        if let issue = unavailableNextRead { unavailableNextRead = nil; value = .unavailable(issue) }
        else { value = snapshots[scope].map(PlaylistMutationRead.snapshot) ?? .missing }
        if let (number, gate) = readGate, number == reads.count { readGate = nil; await gate.pause() }
        return value
    }
    func send(_ request: PlaylistMutationRequest, lease: PlaylistMutationLease) async throws -> PlaylistMutationDelivery {
        requests.append(request); events.append("send"); leases.append(lease)
        if let observedStore {
            let record = await observedStore.mutationRecord(request.operationID)
            durableAttemptsObserved.append(record?.status == .dispatching && record?.attempts.last?.request == request)
        }
        let action = behavior.isEmpty ? .success : behavior.removeFirst()
        if case .notSent(let issue) = action { return .notSent(issue) }
        guard lease.authorizes(request.scope) else { return .notSent(.authorization) }
        serial += 1
        let receipt: PlaylistMutationReceipt
        switch request.command {
        case .create(let title):
            let key = "created-\(serial)"
            let scope = PlaylistMutationScope(account: request.scope.account, server: request.scope.server, target: .playlist(key))
            snapshots[scope] = .init(scope: scope, title: title, entries: [], evidence: .stableComplete)
            receipt = .init(createdPlaylistKey: key)
        case .delete:
            snapshots[request.scope] = nil; receipt = .init()
        default:
            guard let old = snapshots[request.scope] else { return .possiblyApplied }
            var entries = old.entries; var title = old.title; var mappings: [UUID: String] = [:]
            switch request.command {
            case .append(let id, let track):
                let serverID = "new-\(serial)"; entries.append(.init(id: serverID, track: track)); mappings[id] = serverID
            case .remove(let id): entries.removeAll { $0.id == id }
            case .move(let id, let anchor):
                if let index = entries.firstIndex(where: { $0.id == id }) {
                    let entry = entries.remove(at: index)
                    let target = anchor.flatMap { value in entries.firstIndex { $0.id == value }.map { $0 + 1 } } ?? 0
                    entries.insert(entry, at: target)
                }
            case .rename(let value): title = value
            default: break
            }
            snapshots[request.scope] = .init(scope: old.scope, title: title, isSmart: old.isSmart, canEdit: old.canEdit, entries: entries, evidence: old.evidence)
            receipt = .init(occurrenceMappings: mappings)
        }
        if let issue = unavailableAfterSend { unavailableAfterSend = nil; unavailableNextRead = issue }
        if let gate = sendGate { sendGate = nil; await gate.pause() }
        switch action {
        case .lostResponse: return .possiblyApplied
        case .throwAfterApply: throw TransportFailure.lost
        case .malformedReceipt: return .responded(.init(occurrenceMappings: [UUID(): "unrelated"]))
        default: return .responded(receipt)
        }
    }
}

/// Fails one selected manifest commit, keeping the real atomic writer in all other cases.
final class OutboxManifestWriter: Sendable {
    enum Failure: Sendable { case next, dispatch, acknowledgement }
    enum Injected: Error { case commit }
    private let failure = Mutex<Failure?>(nil)
    func arm(_ value: Failure) { failure.withLock { $0 = value } }
    func write(_ data: Data, _ url: URL) throws {
        let manifest = try JSONDecoder().decode(StoreManifest.self, from: data)
        let shouldFail = failure.withLock { armed in
            guard let value = armed else { return false }
            let matches: Bool
            switch value {
            case .next: matches = true
            case .dispatch: matches = manifest.remotePlaylistMutations.contains { $0.status == .dispatching }
            case .acknowledgement: matches = manifest.remotePlaylistMutations.contains { $0.status == .applied }
            }
            if matches { armed = nil }; return matches
        }
        if shouldFail { throw Injected.commit }
        try data.write(to: url, options: .atomic)
    }
}

@Suite("Durable remote playlist outbox")
struct PlaylistOutboxTests {
    @Test func intentAndProjectionCommitTogetherAndRestartWithStableUUIDs() async throws {
        let (root, store, _, _) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let before = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let occurrence = PlaylistMutationOccurrence(track: OutboxFixture.track(library: "other-library"))
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([occurrence]))
        let reopened = try LibraryStore(root: root)
        let after = try #require(await reopened.playlistMutationDocument(OutboxFixture.scope))
        #expect(after.acknowledged == before.acknowledged)
        #expect(after.projection.entries.map(\.id) == before.projection.entries.map(\.id) + [occurrence.id])
        #expect(await reopened.remotePlaylistJournal(account: "alice", server: "server") == [operation])
        #expect(await reopened.remotePlaylistJournal(account: "bob", server: "server").isEmpty)
        #expect(await reopened.playlistMutationDocument(.init(account: "alice", server: "other", target: .playlist("list"))) == nil)
    }

    @Test func failedIntentCommitChangesNeitherBytesNorMemory() async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let writer = OutboxManifestWriter(); let store = try LibraryStore(root: root, manifestWriter: writer.write)
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let before = await store.playlistMutationDocument(OutboxFixture.scope)
        let bytes = try Data(contentsOf: root.appendingPathComponent("library-v1.json")); writer.arm(.next)
        await #expect(throws: MusicError.self) {
            try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Changed"))
        }
        #expect(await store.playlistMutationDocument(OutboxFixture.scope) == before)
        #expect(await store.remotePlaylistJournal(account: "alice", server: "server").isEmpty)
        #expect(try Data(contentsOf: root.appendingPathComponent("library-v1.json")) == bytes)
    }

    @Test func pendingUndoCancelsOnlyRemoteIntentAndPreservesOldLocalOutboxQueue() async throws {
        let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        let local = try await store.createLocalPlaylist(title: "Local", account: "alice", tracks: [OutboxFixture.track()])
        let journal = await store.playlistJournal(account: "alice")
        let queue = QueueSnapshot(entries: [.init(track: OutboxFixture.track())], position: 9)
        try await store.saveQueue(queue, account: "alice")
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let before = await store.playlistMutationDocument(OutboxFixture.scope)
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Pending"))
        #expect(try await store.undoPlaylistMutation(operation.id).isEmpty)
        await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(OutboxFixture.scope)
        #expect(await gateway.requests.isEmpty)
        #expect(await store.playlistMutationDocument(OutboxFixture.scope)?.projection == before?.projection)
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.queue(account: "alice") == queue)
        #expect(await reopened.localPlaylists(account: "alice") == [local])
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        #expect(try encoder.encode(await reopened.playlistJournal(account: "alice")) == encoder.encode(journal))
        #expect(!journal.isEmpty && journal.allSatisfy { $0.isLocalOnly })
    }

    @Test func earlierV1ManifestDefaultsOnlyNewFields() async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root)
        let local = try await store.createLocalPlaylist(title: "Old", account: "alice", tracks: [OutboxFixture.track(), OutboxFixture.track()])
        let url = root.appendingPathComponent("library-v1.json")
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object.removeValue(forKey: "playlistMutationDocuments"); object.removeValue(forKey: "remotePlaylistMutations")
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.localPlaylists(account: "alice") == [local])
        #expect(await reopened.remotePlaylistJournal(account: "alice", server: "server").isEmpty)
        #expect(await reopened.playlistJournal(account: "alice").allSatisfy(\.isLocalOnly))
    }

    @Test func invalidDecodedRemoteStatePreservesExactRecoveryBytes() async throws {
        let (root, store, _, _) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        _ = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Pending"))
        var state = await store.manifest; state.remotePlaylistMutations[0].status = .applied
        let broken = try JSONEncoder().encode(state); try broken.write(to: root.appendingPathComponent("library-v1.json"))
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.recoveryMessages.count == 1)
        let copy = try #require(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix("recovery-") })
        #expect(try Data(contentsOf: copy) == broken)
        #expect(await reopened.remotePlaylistJournal(account: "alice", server: "server").isEmpty)
    }

    @Test func draftIdentityMapsOnlyThroughProvenCreateReceiptAndReadback() async throws {
        let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root); let gateway = FixturePlaylistGateway([], observedStore: store)
        let coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
        let draft = try await store.createRemotePlaylistDraft(account: "alice", server: "server", title: "Created", tracks: [OutboxFixture.track(), OutboxFixture.track()])
        let before = try #require(await store.playlistMutationDocument(draft)); await coordinator.activate(OutboxFixture.lease)
        try await coordinator.synchronize(draft)
        let after = try #require(await store.playlistMutationDocument(draft)); let remote = try #require(after.acknowledged?.scope)
        #expect(remote != draft); #expect(after.scope == draft)
        #expect(after.projection.entries.map(\.id) == before.projection.entries.map(\.id))
        #expect(Set(after.projection.entries.compactMap(\.serverID)).count == 2)
        #expect(await store.playlistMutationDocument(remote) == after)
        #expect(await gateway.requests.count == 3)
        #expect(await gateway.durableAttemptsObserved == [true, true, true])
        #expect(await store.remotePlaylistJournal(account: "alice", server: "server").first?.status == .applied)
    }

    @Test func decodedAttemptCannotSubstituteAnotherOccurrenceCommand() async throws {
        let (root, store, _, _) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
        try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let document = try #require(await store.playlistMutationDocument(OutboxFixture.scope))
        let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .remove([document.projection.entries[1].id]))
        let attemptID = UUID()
        var state = await store.manifest
        state.remotePlaylistMutations[0].status = .dispatching
        state.remotePlaylistMutations[0].attempts = [.init(id: attemptID, step: 0, request: .init(scope: OutboxFixture.scope, operationID: operation.id, attemptID: attemptID, command: .remove(serverID: "a")))]
        let broken = try JSONEncoder().encode(state); try broken.write(to: root.appendingPathComponent("library-v1.json"))
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.recoveryMessages.count == 1)
        let copy = try #require(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix("recovery-") })
        #expect(try Data(contentsOf: copy) == broken)
    }

    @Test func failedUndoCommitsPreservePendingAndAppliedIntentAtomically() async throws {
        for applied in [false, true] {
            let root = try OutboxFixture.directory(); defer { try? FileManager.default.removeItem(at: root) }
            let writer = OutboxManifestWriter(); let store = try LibraryStore(root: root, manifestWriter: writer.write)
            let gateway = FixturePlaylistGateway([OutboxFixture.snapshot()]); let coordinator = PlaylistSyncCoordinator(store: store, gateway: gateway)
            try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
            let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([.init(track: OutboxFixture.track())]))
            if applied { await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(OutboxFixture.scope) }
            let document = await store.playlistMutationDocument(OutboxFixture.scope)
            let journal = await store.remotePlaylistJournal(account: "alice", server: "server")
            let bytes = try Data(contentsOf: root.appendingPathComponent("library-v1.json")); writer.arm(.next)
            await #expect(throws: MusicError.self) { try await store.undoPlaylistMutation(operation.id) }
            #expect(await store.playlistMutationDocument(OutboxFixture.scope) == document)
            #expect(await store.remotePlaylistJournal(account: "alice", server: "server") == journal)
            #expect(try Data(contentsOf: root.appendingPathComponent("library-v1.json")) == bytes)
        }
    }

    @Test func completedProgressWithPendingOrRetryableStatusPreservesRecoveryBytesWithoutDispatch() async throws {
        for status in [PlaylistMutationStatus.pending, .retryable] {
            let (root, store, gateway, coordinator) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
            try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
            _ = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Mine"))
            await coordinator.activate(OutboxFixture.lease); try await coordinator.synchronize(OutboxFixture.scope)
            var state = await store.manifest; state.remotePlaylistMutations[0].status = status
            let bytes = try JSONEncoder().encode(state); try bytes.write(to: root.appendingPathComponent("library-v1.json"))
            let reopened = try LibraryStore(root: root)
            #expect(await reopened.recoveryMessages.count == 1)
            let copy = try #require(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix("recovery-") })
            #expect(try Data(contentsOf: copy) == bytes)
            #expect(await reopened.remotePlaylistJournal(account: "alice", server: "server").isEmpty)
            let resumed = PlaylistSyncCoordinator(store: reopened, gateway: gateway); await resumed.activate(OutboxFixture.lease)
            await #expect(throws: PlaylistMutationError.invalidScope) { try await resumed.synchronize(OutboxFixture.scope) }
            #expect(await gateway.requests.count == 1)
        }
    }

    @Test func pendingOrRetryableWithUnresolvedAppendAttemptCannotSurviveRecoveryOrReplay() async throws {
        for status in [PlaylistMutationStatus.pending, .retryable] {
            for attemptState in [PlaylistMutationAttempt.State.dispatching, .verifying, .uncertain] {
                let (root, store, gateway, _) = try OutboxFixture.rig(); defer { try? FileManager.default.removeItem(at: root) }
                try await store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
                let entry = PlaylistMutationOccurrence(track: OutboxFixture.track())
                let operation = try await store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .append([entry]))
                let id = UUID(); let request = PlaylistMutationRequest(scope: OutboxFixture.scope, operationID: operation.id, attemptID: id, command: .append(localID: entry.id, track: entry.track))
                var state = await store.manifest; state.remotePlaylistMutations[0].status = status
                state.remotePlaylistMutations[0].attempts = [.init(id: id, step: 0, request: request, state: attemptState, receipt: attemptState == .dispatching ? nil : .init())]
                let bytes = try JSONEncoder().encode(state); try bytes.write(to: root.appendingPathComponent("library-v1.json"))
                let reopened = try LibraryStore(root: root)
                #expect(await reopened.recoveryMessages.count == 1)
                let copy = try #require(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix("recovery-") })
                #expect(try Data(contentsOf: copy) == bytes)
                let resumed = PlaylistSyncCoordinator(store: reopened, gateway: gateway); await resumed.activate(OutboxFixture.lease)
                await #expect(throws: PlaylistMutationError.invalidScope) { try await resumed.synchronize(OutboxFixture.scope) }
                #expect(await gateway.requests.isEmpty)
            }
        }
    }
}
