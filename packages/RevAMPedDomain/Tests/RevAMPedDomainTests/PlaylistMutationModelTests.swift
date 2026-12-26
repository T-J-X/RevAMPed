import Foundation
import Testing
@testable import RevAMPedDomain

@Suite("Remote playlist mutation identity")
struct PlaylistMutationModelTests {
    let scope = PlaylistMutationScope(account: "person", server: "server", target: .playlist("playlist"))
    func track(_ key: String, library: String = "7") -> Track {
        .init(id: .init(account: "person", server: "server", library: library, key: key), title: key, artist: "Fixture", album: "Fixture")
    }

    @Test func `Playlist identity is independent of browsing library but isolated by person and server`() throws {
        let left = MusicPlaylist(id: .init(account: "person", server: "server", library: "7", key: "playlist"), title: "Fixture")
        let right = MusicPlaylist(id: .init(account: "person", server: "server", library: "9", key: "playlist"), title: "Fixture")
        #expect(left.id != right.id)
        let normalized = PlaylistMutationScope(account: right.id.account, server: right.id.server, target: .playlist(right.id.key))
        #expect(scope == normalized)
        #expect(scope != .init(account: "other", server: "server", target: .playlist("playlist")))
        #expect(scope != .init(account: "person", server: "other", target: .playlist("playlist")))
        #expect(PlaylistMutationLease(account: "person", server: "server").authorizes(scope))
        #expect(!PlaylistMutationLease(account: "other", server: "server").authorizes(scope))
    }

    @Test func `Repeated tracks retain persistent local UUIDs and distinct server mappings`() throws {
        let entries = [PlaylistMutationOccurrence(serverID: "11", track: track("A")),
                       PlaylistMutationOccurrence(serverID: "12", track: track("B")),
                       PlaylistMutationOccurrence(serverID: "13", track: track("A"))]
        let projection = PlaylistMutationProjection(title: "Fixture", entries: entries)
        let reopened = try JSONDecoder().decode(PlaylistMutationProjection.self, from: JSONEncoder().encode(projection))
        #expect(reopened == projection)
        #expect(Set(reopened.entries.map(\.id)).count == 3)
        #expect(reopened.entries[0].track == reopened.entries[2].track)
        let removed = try reopened.applying(.remove([entries[2].id]), scope: scope)
        #expect(removed.entries.map(\.serverID) == ["11", "12"])
    }

    @Test func `Batch move and dispatch steps follow canonical order rather than reversed selection`() throws {
        let entries = ["A", "B", "A", "C"].enumerated().map { PlaylistMutationOccurrence(serverID: String($0.offset + 11), track: track($0.element)) }
        let base = PlaylistMutationProjection(title: "Fixture", entries: entries)
        let selection = [entries[2].id, entries[0].id]
        let moved = try base.applying(.move(selection, after: entries[3].id), scope: scope)
        #expect(moved.entries.map(\.id) == [entries[1].id, entries[3].id, entries[0].id, entries[2].id])
        let record = PlaylistMutationRecord(scope: scope, base: nil, baseProjection: base, intent: .move(selection, after: entries[3].id))
        #expect(record.steps == [.move([entries[0].id], after: entries[3].id), .move([entries[2].id], after: entries[0].id)])
    }

    @Test func `Missing self and duplicate anchors fail without changing the input`() throws {
        let a = PlaylistMutationOccurrence(serverID: "11", track: track("A"))
        let base = PlaylistMutationProjection(title: "Fixture", entries: [a])
        for intent in [PlaylistMutationIntent.move([a.id], after: a.id), .move([a.id], after: UUID()), .move([a.id, a.id], after: nil), .remove([UUID()])] {
            #expect(throws: PlaylistMutationError.missingOccurrence) { try base.applying(intent, scope: scope) }
        }
        #expect(base.entries == [a])
    }

    @Test func `Count equality does not turn unstable or incomplete snapshots into mutation bases`() throws {
        let entries = [PlaylistEntry(id: "11", track: track("A"))]
        for evidence in [PlaylistSnapshotEvidence.incomplete, .unstable] {
            let snapshot = PlaylistServerSnapshot(scope: scope, title: "Fixture", entries: entries, evidence: evidence)
            #expect(throws: PlaylistMutationError.incompleteSnapshot) { try snapshot.validate() }
        }
        let valid = PlaylistServerSnapshot(scope: scope, title: "Fixture", entries: entries, evidence: .stableComplete)
        #expect(try valid.fingerprint() == valid.fingerprint())
        #expect(try valid.fingerprint() != PlaylistServerSnapshot(scope: scope, title: "Changed", entries: entries, evidence: .stableComplete).fingerprint())
    }

    @Test func `Operation round trip preserves UUID base fingerprint anchors attempts and progress`() throws {
        let entry = PlaylistMutationOccurrence(serverID: "11", track: track("A"))
        let snapshot = PlaylistServerSnapshot(scope: scope, title: "Fixture", entries: [.init(id: "11", track: entry.track)], evidence: .stableComplete)
        var operation = PlaylistMutationRecord(scope: scope, base: snapshot, baseProjection: .init(title: "Fixture", entries: [entry]), intent: .move([entry.id], after: nil))
        let attemptID = UUID()
        operation.status = .uncertain
        operation.attempts = [.init(id: attemptID, step: 0, request: .init(scope: scope, operationID: operation.id, attemptID: attemptID, command: .move(serverID: "11", after: nil)), state: .uncertain)]
        let restored = try JSONDecoder().decode(PlaylistMutationRecord.self, from: JSONEncoder().encode(operation))
        try restored.validate()
        #expect(restored == operation)
        #expect(try restored.base?.fingerprint() == snapshot.fingerprint())
    }

    @Test func `Persisted lifecycle cannot restart complete or possibly dispatched work as pending`() throws {
        let base = PlaylistMutationProjection(title: "Old", entries: [])
        var record = PlaylistMutationRecord(scope: scope, base: nil, baseProjection: base, intent: .rename("Mine"))
        let id = UUID(); let request = PlaylistMutationRequest(scope: scope, operationID: record.id, attemptID: id, command: .rename("Mine"))
        record.attempts = [.init(id: id, step: 0, request: request, state: .confirmed, receipt: .init())]
        record.confirmedSteps = 1; record.status = .applied; try record.validate()
        for status in [PlaylistMutationStatus.pending, .retryable, .failed, .dispatching, .verifying, .uncertain] {
            record.status = status
            #expect(throws: PlaylistMutationError.invalidIntent) { try record.validate() }
        }
        record.confirmedSteps = 0
        for state in [PlaylistMutationAttempt.State.dispatching, .verifying, .uncertain] {
            record.attempts = [.init(id: id, step: 0, request: request, state: state, receipt: state == .dispatching ? nil : .init())]
            for status in [PlaylistMutationStatus.pending, .retryable, .applied, .cancelled, .failed] {
                record.status = status
                #expect(throws: PlaylistMutationError.invalidIntent) { try record.validate() }
            }
            record.status = state == .dispatching ? .dispatching : state == .verifying ? .verifying : .uncertain
            try record.validate()
        }
    }
}
