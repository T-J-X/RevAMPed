import Foundation
import RevAMPedDomain
import Testing
@testable import PlaybackKit

@Suite struct CanonicalQueueRevisionTests {
    @Test func undoAfterAdvancingToAnIdenticalTitleKeepsThePlayingOccurrenceAndItsPolicy() {
        let entries = revisionEntries()
        var queue = PlaybackQueue(snapshot: .init(entries: entries, currentID: entries[0].id, position: 0.59))
        queue.move(entries[2].id, before: entries[1].id)
        let next = queue.following(repeatMode: .off, automatic: true)
        #expect(next == entries[2].id)
        queue.select(entries[2].id)
        queue.setPosition(2.565)
        let stamp = queue.revisionID
        let retired = queue.undoRequiringSourceRetirement()
        #expect(!retired && queue.revisionID != stamp)
        #expect(queue.snapshot.entries == entries)
        #expect(queue.current == entries[2] && queue.current?.playbackPolicy == .downloadedOnly)
        #expect(queue.snapshot.position == 2.565)
    }

    @Test func undoUnrelatedRemovalAndRepeatedMovesKeepsTheLiveCursor() {
        let entries = revisionEntries()
        var queue = PlaybackQueue(snapshot: .init(entries: entries, currentID: entries[0].id, position: 0.59))
        queue.remove(entries[2].id)
        queue.select(entries[1].id)
        queue.setPosition(2.565)
        queue.move(entries[1].id, before: entries[0].id)
        queue.setPosition(3.75)
        for _ in 0..<2 {
            let retired = queue.undoRequiringSourceRetirement()
            #expect(!retired && queue.current == entries[1])
            #expect(queue.snapshot.position == 3.75)
        }
        #expect(queue.snapshot.entries == entries && !queue.canUndo)
    }

    @Test func advancingIntoAnInsertionExpiresTheEditThatWouldDeleteTheCurrentSource() {
        let entries = revisionEntries()
        var queue = PlaybackQueue(snapshot: .init(entries: Array(entries.prefix(2)), currentID: entries[0].id))
        let accepted = queue.append(entries: [entries[2]], next: true)
        #expect(accepted && queue.canUndo)
        queue.select(entries[2].id)
        queue.setPosition(2.5)
        let snapshot = queue.snapshot, revision = queue.revision
        #expect(!queue.canUndo)
        queue.undo()
        #expect(queue.snapshot == snapshot && queue.revision == revision)
        queue.move(entries[1].id, before: entries[0].id)
        #expect(queue.canUndo)
        queue.undo()
        #expect(queue.snapshot == snapshot && !queue.canUndo)
    }

    @Test func acceptedEditsAdvanceTheRealClockAndPreserveDuplicatePolicies() {
        let entries = revisionEntries()
        var queue = PlaybackQueue()
        let replacedInitialEntries = queue.replace(entries: entries, startingAt: entries[0].id)
        #expect(replacedInitialEntries)
        let first = queue.revisionID
        #expect(queue.revision == 1)
        queue.select(entries[2].id)
        #expect(queue.revision == 2 && queue.revisionID != first)
        queue.setPosition(11)
        queue.move(entries[2].id, before: entries[0].id)
        #expect(queue.revision == 3 && queue.current?.id == entries[2].id)
        #expect(queue.snapshot.entries.map(\.playbackPolicy) == [.downloadedOnly, .automatic, .automatic])
        let removedOriginalOccurrences = queue.remove(Set([entries[0].id, entries[1].id]))
        #expect(removedOriginalOccurrences)
        #expect(queue.revision == 4 && queue.snapshot.entries == [entries[2]] && queue.snapshot.position == 11)
        queue.undo()
        #expect(queue.revision == 5 && queue.snapshot.entries == [entries[2], entries[0], entries[1]])
        queue.undo()
        #expect(queue.revision == 6 && queue.snapshot.entries == entries && queue.current?.id == entries[2].id)
    }

    @Test func moveUndoAndEqualRestorationCannotReviveARevision() {
        let entries = revisionEntries()
        var queue = PlaybackQueue(snapshot: .init(entries: entries, currentID: entries[0].id, position: 11))
        let original = queue.snapshot, stamp = queue.revisionID
        queue.move(entries[2].id, before: entries[0].id)
        queue.undo()
        #expect(queue.snapshot == original && queue.revision == 2 && queue.revisionID != stamp)
        let afterUndo = queue.revisionID
        let restoredOriginalOnce = queue.restore(original)
        #expect(restoredOriginalOnce)
        #expect(queue.snapshot == original && queue.revision == 3 && queue.revisionID != afterUndo)
        #expect(!queue.canUndo && !queue.isShuffled)
        let restoredOriginalAgain = queue.restore(original)
        #expect(restoredOriginalAgain)
        #expect(queue.revision == 4 && queue.revisionID != afterUndo)
    }

    @Test func rejectedEditsEmptyUndoAndPositionTicksKeepTheClock() {
        let entries = revisionEntries()
        var queue = PlaybackQueue(snapshot: .init(entries: entries, currentID: entries[0].id))
        let originalID = queue.revisionID
        let replacedDuplicateOccurrences = queue.replace(entries: [entries[0], entries[0]])
        #expect(!replacedDuplicateOccurrences)
        let replacedWithUnknownCurrent = queue.replace(entries: entries, startingAt: UUID())
        #expect(!replacedWithUnknownCurrent)
        let appendedEmptyEntries = queue.append(entries: [])
        #expect(!appendedEmptyEntries)
        let appendedDuplicateOccurrence = queue.append(entries: [entries[0]])
        #expect(!appendedDuplicateOccurrence)
        let removedUnknownOccurrence = queue.remove(Set([UUID()]))
        #expect(!removedUnknownOccurrence)
        queue.select(UUID()); queue.move(UUID(), before: nil); queue.move(entries[0].id, before: entries[0].id)
        queue.move(entries[0].id, before: UUID()); queue.setShuffled(false); queue.undo()
        for position in [0, 11, 11.25, Double.nan, -1, Double.infinity] { queue.setPosition(position) }
        #expect(queue.revision == 0 && queue.revisionID == originalID && queue.snapshot.entries == entries && !queue.canUndo)
    }

    @Test func equalValueSelectAndMoveRetainTheirExistingAcceptedIntent() {
        let entries = revisionEntries()
        var queue = PlaybackQueue(snapshot: .init(entries: entries, currentID: entries[0].id))
        queue.select(entries[0].id)
        #expect(queue.revision == 1 && queue.snapshot.position == 0)
        queue.move(entries[0].id, before: entries[1].id)
        #expect(queue.revision == 2 && queue.snapshot.entries == entries && queue.canUndo)
        queue.undo()
        #expect(queue.revision == 3 && queue.snapshot.entries == entries && !queue.canUndo)
        queue.move(entries[2].id, before: nil)
        #expect(queue.revision == 4 && queue.snapshot.entries == entries && queue.canUndo)
    }

    @Test func shuffleHistoryAndRestoreKeepClockSeparateFromSavedMetadata() throws {
        let entries = revisionEntries()
        var queue = PlaybackQueue(snapshot: .init(entries: entries, currentID: entries[2].id, position: 11))
        let original = queue.snapshot
        queue.setShuffled(true)
        let shuffled = queue.snapshot, stamp = queue.revisionID
        queue.setShuffled(true)
        #expect(queue.revision == 1 && queue.revisionID == stamp)
        queue.setShuffled(false)
        #expect(queue.revision == 2 && queue.snapshot == original)
        queue.undo()
        #expect(queue.revision == 3 && queue.snapshot == shuffled && queue.isShuffled)
        let data = try JSONEncoder().encode(queue.snapshot)
        let saved = try JSONDecoder().decode(QueueSnapshot.self, from: data)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["revision"] == nil && json["revisionID"] == nil)
        let restoredSavedMetadata = queue.restore(saved)
        #expect(restoredSavedMetadata)
        #expect(queue.revision == 4 && queue.snapshot == shuffled && !queue.isShuffled && !queue.canUndo)
    }

    @Test func exhaustedClockRefusesEditsButPrivacyClearStillSanitizes() {
        let entries = revisionEntries()
        let original = QueueSnapshot(entries: entries, currentID: entries[0].id, position: 11)
        var queue = PlaybackQueue(snapshot: original, initialRevision: .max - 1)
        queue.select(entries[0].id)
        #expect(queue.revision == .max && queue.isRevisionExhausted)
        let terminal = queue.snapshot, stamp = queue.revisionID
        let replacedAtExhaustion = queue.replace(entries: [])
        #expect(!replacedAtExhaustion)
        let appendedAtExhaustion = queue.append(entries: [QueueEntry(track: entries[0].track)])
        #expect(!appendedAtExhaustion)
        let removedAtExhaustion = queue.remove(Set(entries.map(\.id)))
        #expect(!removedAtExhaustion)
        let restoredAtExhaustion = queue.restore(original)
        #expect(!restoredAtExhaustion)
        queue.select(entries[1].id); queue.move(entries[0].id, before: nil); queue.setShuffled(true); queue.undo()
        #expect(queue.snapshot == terminal && queue.revisionID == stamp && queue.revision == .max)
        queue.clear()
        #expect(queue.snapshot.entries.isEmpty && queue.current == nil && queue.snapshot.position == 0 && !queue.canUndo)
        #expect(queue.revision == .max && queue.isRevisionExhausted && queue.revisionID != stamp)
        let clearStamp = queue.revisionID
        queue.clear()
        #expect(queue.snapshot.entries.isEmpty && queue.revision == .max && queue.revisionID != clearStamp)
    }
}

private func revisionEntries() -> [QueueEntry] {
    let a = Track(id: .init(account: "synthetic-revision", server: "fixture", library: "fixture", key: "a"),
                  title: "A", artist: "Synthetic revision fixture", album: "Synthetic revision album", duration: 30)
    let b = Track(id: .init(account: "synthetic-revision", server: "fixture", library: "fixture", key: "b"),
                  title: "B", artist: "Synthetic revision fixture", album: "Synthetic revision album", duration: 30)
    return [QueueEntry(track: a), QueueEntry(track: b), QueueEntry(track: a, playbackPolicy: .downloadedOnly)]
}
