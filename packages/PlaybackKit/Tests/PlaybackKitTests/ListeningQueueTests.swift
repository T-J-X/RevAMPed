import Foundation
import RevAMPedDomain
import Testing
@testable import PlaybackKit

private struct ListeningFixture {
    let owner: ListeningCollectionOwner
    let a: QueueEntry
    let b: QueueEntry
    let c: QueueEntry

    init() throws {
        let id = LocalMusicID(libraryID: .init(rawValue: UUID()), rawValue: UUID())
        let principal = try PlexListeningPrincipal(bootstrapAccountID: "parent", personID: "person")
        let remote = try PlexListeningRecording(principal: principal, serverMachineID: "server", libraryID: "songs",
                                                recordingKey: "example")
        let bytes = try VerifiedOriginalContentID(sha256: String(repeating: "b", count: 64), bytes: 4)
        let device = try ListeningRecordingReference(recordingID: .device(id),
                                                     representation: .deviceOriginal(evidence: .originalContent(bytes)))
        let plex = try ListeningRecordingReference(recordingID: .plex(remote),
                                                   representation: .plexOriginal(partID: "part", evidence: .originalContent(bytes)))
        let local = Track(id: id.mediaID, title: "Starlight", artist: "Synth", album: "Test")
        let original = Track(id: .init(account: "person", server: "server", library: "songs", key: "example"),
                             title: local.title, artist: local.artist, album: local.album,
                             parts: [.init(id: "part", path: "/library/parts/part/fixture.wav", size: 4)])
        owner = .plex(principal)
        a = try .init(occurrence: .init(reference: device), track: local)
        b = try .init(occurrence: .init(reference: plex), track: original)
        c = a.repeatedOccurrence()
    }
}

struct ListeningQueueTests {
    @Test func editUndoRepeatAndReopenKeepTheRightOccurrence() throws {
        let f = try ListeningFixture()
        var queue = PlaybackQueue()
        let replaced = queue.replace(entries: [f.a, f.b, f.c], startingAt: f.c.id)
        #expect(replaced)
        #expect(!queue.canUndo)
        #expect(queue.current == f.c)
        queue.move(f.b.id, before: f.a.id)
        #expect(queue.snapshot.entries == [f.b, f.a, f.c])
        queue.remove(f.a.id)
        queue.undo()
        #expect(queue.snapshot.entries == [f.b, f.a, f.c])
        queue.setShuffled(true)
        let session = try queue.listeningSession(owner: f.owner, position: 4.25, repeatMode: .all)
        #expect(session.originalOrder == [f.b.id, f.a.id, f.c.id])
        #expect(session.repeatMode == .all)
        #expect(session.position == 4.25)
        var reopened = PlaybackQueue()
        let didRestore = reopened.restore(listening: session, tracks: queue.snapshot.entries.map(\.track))
        #expect(didRestore)
        #expect(reopened.isShuffled)
        #expect(!reopened.canUndo)
        #expect(reopened.current == f.c)
        #expect(reopened.snapshot.position == 4.25)
        reopened.setShuffled(false)
        #expect(reopened.snapshot.entries == [f.b, f.a, f.c])
        #expect(reopened.following(repeatMode: .one, automatic: true) == f.c.id)
        #expect(reopened.following(repeatMode: .all, automatic: true) == f.b.id)
        let history = f.c.repeatedOccurrence()
        #expect(history.listeningReference == f.a.listeningReference)
        #expect(history.id != f.a.id && history.id != f.c.id)
        let appended = reopened.append(entries: [history])
        #expect(appended)
        #expect(reopened.snapshot.entries.last == history)
    }

    @Test func partialLegacyAndForeignRowsPreservePriorQueue() throws {
        let f = try ListeningFixture()
        var queue = PlaybackQueue()
        let legacy = QueueEntry(track: f.a.track)
        let installedPlain = queue.replace(entries: [legacy])
        #expect(installedPlain)
        let before = queue.snapshot
        let plainAppendAccepted = queue.append(entries: [f.a])
        #expect(!plainAppendAccepted)
        let mixedReplacementAccepted = queue.replace(entries: [f.a, legacy])
        #expect(!mixedReplacementAccepted)
        let malformedRestoreAccepted = queue.restore(.init(entries: [f.a, legacy], currentID: legacy.id))
        #expect(!malformedRestoreAccepted)
        let session = try ListeningSession(owner: f.owner, entries: [f.a, f.b].compactMap(\.listeningOccurrence),
                                           currentID: f.b.id)
        let partialAccepted = queue.restore(listening: session, tracks: [f.a.track])
        #expect(!partialAccepted)
        let reorderedAccepted = queue.restore(listening: session, tracks: [f.b.track, f.a.track])
        #expect(!reorderedAccepted)
        #expect(queue.snapshot == before)
        let fullAccepted = queue.restore(listening: session, tracks: [f.a.track, f.b.track])
        #expect(fullAccepted)
        let same = queue.snapshot
        let other = try ListeningFixture()
        let foreignAccepted = queue.append(entries: [other.a])
        #expect(!foreignAccepted)
        let mixedAppendAccepted = queue.append(entries: [legacy])
        #expect(!mixedAppendAccepted)
        #expect(queue.snapshot == same)
        let replacedPlain = queue.replace(entries: [legacy])
        #expect(replacedPlain)
        #expect(!queue.canUndo)
        queue.undo()
        #expect(queue.snapshot == before)
    }

    @MainActor
    @Test func onlyBoundManagedAcquisitionsCanServeTypedOccurrences() async throws {
        let f = try ListeningFixture()
        let url = URL(fileURLWithPath: "/synthetic/fixture.wav")
        let ticket = PlaybackSourceResolutionTicket(generation: UUID(), entry: f.a)
        for wrong in [nil, f.b.listeningReference] {
            let handle = PlaybackSourceAcquisition(source: .local(url), listeningReference: wrong, release: {})
            do {
                _ = try await PlaybackSourceResolutionPolicy.acquire(ticket: ticket, using: .acquisition { _ in handle },
                                                                    currentTicket: { ticket })
                Issue.record("Wrong reference admitted")
            } catch let value as PlaybackSourceResolutionError {
                #expect(value == .acquisitionRequiresLifetimeOwner)
            }
            #expect(handle.state == .released)
        }
        let right = PlaybackSourceAcquisition(source: .local(url), listeningReference: f.a.listeningReference, release: {})
        let acquired = try await PlaybackSourceResolutionPolicy.acquire(ticket: ticket, using: .acquisition { _ in right },
                                                                       currentTicket: { ticket })
        #expect(acquired === right)
        #expect(acquired.expectedOriginal?.bytes == 4)
        try await acquired.close()
        for resolver in [PlaybackSourceResolver.queueEntry { _ in
            Issue.record("Entry callback called")
            return .local(url)
        }, .legacyTrack { _ in
            Issue.record("Legacy callback called")
            return .local(url)
        }] {
            do {
                _ = try await PlaybackSourceResolutionPolicy.resolve(ticket.entry, using: resolver)
                Issue.record("Unmanaged result admitted")
            } catch let value as PlaybackSourceResolutionError {
                #expect(value == .acquisitionRequiresLifetimeOwner)
            }
        }
    }
}

extension ListeningQueueTests {
    @Test func removingLastTypedRowsKeepsTheRegistrationAndUndoUntilReplacement() throws {
        let f = try ListeningFixture()
        var queue = PlaybackQueue()
        let plain = QueueEntry(track: f.b.track)
        queue.replace(entries: [f.a, f.b], startingAt: f.b.id)
        queue.remove(f.b.id)
        #expect(queue.current == nil && queue.isPersonalQueue)
        let stopped = try queue.listeningSession(owner: f.owner, position: 2, repeatMode: .off)
        #expect(stopped.currentID == nil)
        #expect(stopped.position == 0)
        var restored = PlaybackQueue()
        restored.restore(listening: stopped, tracks: [f.a.track])
        #expect(restored.snapshot.entries == [f.a])
        #expect(restored.current == nil && restored.isPersonalQueue)
        queue.remove(f.a.id)
        #expect(queue.snapshot.entries.isEmpty && queue.isPersonalQueue)
        let stamp = queue.revisionID
        let acceptedPlain = queue.append(entries: [plain])
        let acceptedTyped = queue.append(entries: [f.c])
        #expect(!acceptedPlain && !acceptedTyped && queue.revisionID == stamp)
        queue.undo()
        #expect(queue.snapshot.entries == [f.a] && queue.isPersonalQueue)
        queue.remove(f.a.id)
        queue.replace(entries: [plain])
        #expect(!queue.canUndo && !queue.isPersonalQueue)
        queue.undo()
        #expect(queue.snapshot.entries == [plain])
        queue.replace(entries: [f.a])
        queue.clear()
        #expect(!queue.canUndo && !queue.isPersonalQueue && queue.snapshot.entries.isEmpty)
    }
}
