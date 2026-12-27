import Foundation
import RevAMPedDomain
import Testing
@testable import PlaybackKit

@Suite struct PlaybackSleepTimerTests {
    func entry(_ id: String, album: String? = "a", account: String = "study") -> QueueEntry {
        let scoped: (String) -> MediaID = { .init(account: account, server: "server", library: "library", key: $0) }
        return QueueEntry(track: .init(id: scoped(id), title: "Study", artist: "Artist",
                                       album: "Shared name", albumID: album.map(scoped), duration: 50))
    }

    @Test(arguments: RepeatMode.allCases)
    func oneAlbumPassWinsOverEveryRepeatMode(_ repeatMode: RepeatMode) throws {
        let entries = [entry("a"), entry("a"), entry("b")]
        var queue = PlaybackQueue()
        queue.replace(entries: entries)
        var timer = PlaybackSleepTimer()
        let armed = timer.configure(queue: queue, endOfAlbum: true)
        #expect(armed && timer.mode == .endOfAlbum)
        #expect(timer.targetOccurrenceID == entries.last?.id)
        for index in 1..<entries.count {
            #expect(timer.action(in: queue, repeatMode: repeatMode) == .advance(entries[index].id))
            queue.select(entries[index].id)
            timer.reconcile(queue)
        }
        #expect(timer.action(in: queue, repeatMode: repeatMode) == .sleep)
        timer.configure(queue: queue)
        let after: PlaybackSleepTimer.Action = switch repeatMode {
        case .off: .finish
        case .one: .advance(entries.last!.id)
        case .all: .advance(entries[0].id)
        }
        #expect(timer.action(in: queue, repeatMode: repeatMode) == after)
    }

    @Test func aDifferentScopeMissingMetadataOrInterruptionEndsThisPass() {
        let first = entry("s")
        var source = entry("s", account: "other").track
        source.albumID = first.track.albumID
        let forged = QueueEntry(track: source)
        for next in [entry("t", album: nil), entry("t", album: "b"), entry("t", account: "other"), forged] {
            var queue = PlaybackQueue()
            queue.replace(entries: [first, next, entry("s")])
            var timer = PlaybackSleepTimer()
            timer.configure(queue: queue, endOfAlbum: true)
            #expect(timer.targetOccurrenceID == first.id)
            #expect(timer.action(in: queue, repeatMode: .all) == .sleep)
        }
    }

    @Test func insertsMovesRemovalAndOriginalValueReplacementCannotExtendTimer() {
        var queue = PlaybackQueue()
        let original = [entry("A"), entry("B"), entry("C")]
        queue.replace(entries: original)
        var timer = PlaybackSleepTimer()
        timer.configure(queue: queue, endOfAlbum: true)
        let older = timer.revision
        queue.append(entries: [entry("D")], next: false)
        timer.reconcile(queue)
        #expect(timer.targetOccurrenceID == original.last?.id)
        queue.remove(original[2].id)
        timer.reconcile(queue)
        #expect(timer.targetOccurrenceID == original[1].id)
        #expect(timer.revision != older)
        queue.undo()
        timer.reconcile(queue)
        #expect(timer.targetOccurrenceID == original[1].id)
        queue.append(entries: [entry("incoming")], next: true)
        timer.reconcile(queue)
        #expect(timer.targetOccurrenceID == original[0].id)
        #expect(timer.action(in: queue, repeatMode: .one) == .sleep)
        let replaced = QueueEntry(id: original[0].id, track: original[0].track, playbackPolicy: .downloadedOnly)
        queue.replace(entries: [replaced])
        timer.reconcile(queue)
        #expect(!timer.isActive)
    }

    @Test func manualSelectionOutsidePassAndFreshQueueCancelOnlyBoundaryTimers() {
        let pair = [entry("X"), entry("Y")]
        var queue = PlaybackQueue()
        queue.replace(entries: pair)
        var timer = PlaybackSleepTimer()
        timer.configure(queue: queue, endOfTrack: true)
        #expect(timer.action(in: queue, repeatMode: .all) == .sleep)
        queue.select(pair[1].id)
        timer.reconcile(queue)
        #expect(timer.mode == .off)
        timer.configure(queue: queue, endOfAlbum: true)
        timer.reconcile(queue, replacing: true)
        #expect(!timer.isActive)
        timer.configure(queue: queue, seconds: 900)
        timer.reconcile(queue, replacing: true)
        #expect(timer.mode == .duration)
    }

    @Test func monotonicDeadlineAndRevisionRejectOutdatedActions() {
        let queue = PlaybackQueue()
        let origin = ContinuousClock.now
        var timer = PlaybackSleepTimer()
        let invalid = timer.configure(queue: queue, endOfTrack: true)
        #expect(!invalid)
        timer.configure(queue: queue, seconds: 60, now: origin)
        let first = timer.revision
        timer.configure(queue: queue, seconds: 60, expectedRevision: first, now: origin)
        let latest = timer.revision
        #expect(first != latest)
        let stale = timer.configure(queue: queue, expectedRevision: first, now: origin)
        #expect(!stale && timer.revision == latest)
        for invalid in [Double.infinity, .nan, -1, 0] {
            let changed = timer.configure(queue: queue, seconds: invalid, now: origin)
            #expect(!changed && timer.revision == latest)
        }
        #expect(timer.remainingSeconds(at: origin.advanced(by: .seconds(17))) == 43)
        #expect(timer.remainingSeconds(at: origin.advanced(by: .seconds(65))) == 0)
        #expect(timer.action(in: queue, repeatMode: .off, now: origin.advanced(by: .seconds(60))) == .sleep)
        timer.configure(queue: queue, seconds: .greatestFiniteMagnitude, now: origin)
        #expect(timer.remainingSeconds(at: origin) == 86_400)
        timer.configure(queue: queue)
        #expect(timer.remainingSeconds(at: origin) == nil)
    }

    @Test func nonfiniteDurationAndOversizedTagNumbersCannotAuthorizeOrCrashOverlap() {
        var a = entry("A").track, b = entry("B").track
        a.trackNumber = .max; a.discNumber = .max
        b.trackNumber = 1; b.discNumber = 1
        for duration in [Double.nan, -.infinity, .infinity, 0, -1] {
            a.duration = duration
            let decision = TransitionPolicy.decision(from: a, to: b, requestedOverlap: 6,
                                                     preparedSeconds: 6, rendererSupportsOverlap: true)
            #expect(decision == .preserveBoundary(reason: "Track duration is unknown"))
        }
    }
}
