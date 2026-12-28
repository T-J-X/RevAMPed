import Foundation
import CoreMedia
import RevAMPedDomain
import Testing
@testable import PlaybackKit

/// Never produces a media URL. Each request parks until fixture cleanup rejects it,
/// so these controller studies cannot install an AVPlayerItem or start audio.
/// Resuming an unresolved occurrence reuses its load. Stop releases it, and
/// moving to another occurrence starts a separate request.
private actor CompletionResolver {
    private var tracks: [Track] = []
    private var pending: [CheckedContinuation<PlaybackSource, any Error>] = []
    private var finished = false
    private struct Waiter {
        let count: Int
        let continuation: CheckedContinuation<Bool, Never>
        let deadline: Task<Void, Never>
    }
    private var waiters: [UUID: Waiter] = [:]

    func resolve(_ track: Track) async throws -> PlaybackSource {
        tracks.append(track)
        return try await withCheckedThrowingContinuation { continuation in
            if finished { continuation.resume(throwing: MusicError.unsupportedMedia) }
            else { pending.append(continuation) }
            for (id, waiter) in waiters where tracks.count >= waiter.count {
                waiters.removeValue(forKey: id)
                waiter.deadline.cancel()
                waiter.continuation.resume(returning: true)
            }
        }
    }
    func waitForCalls(_ count: Int) async -> Bool {
        if tracks.count >= count { return true }
        if finished { return false }
        return await withCheckedContinuation { continuation in
            let id = UUID()
            // A failure deadline, not a sleep used to guess callback ordering.
            let deadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                await self?.expire(id)
            }
            waiters[id] = Waiter(count: count, continuation: continuation, deadline: deadline)
        }
    }
    private func expire(_ id: UUID) { waiters.removeValue(forKey: id)?.continuation.resume(returning: false) }
    func requests() -> [Track] { tracks }
    func rejectFutureRequests() { finished = true }
    func rejectHeldRequests() {
        let held = pending; pending.removeAll()
        for continuation in held { continuation.resume(throwing: MusicError.unsupportedMedia) }
    }
    func finish() {
        finished = true
        rejectHeldRequests()
        let heldWaiters = waiters; waiters.removeAll()
        for waiter in heldWaiters.values {
            waiter.deadline.cancel(); waiter.continuation.resume(returning: false)
        }
    }
}

@MainActor
private final class CompletionStudy {
    let controller = PlaybackController()
    let resolver = CompletionResolver()
    private var tasks: [Task<Void, Never>] = []

    func play(_ tracks: [Track]) {
        let task = Task { [controller, resolver] in
            await controller.play(tracks: tracks) { try await resolver.resolve($0) }
        }
        tasks.append(task)
    }
    @discardableResult
    func deliver(_ completion: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let task = Task { await completion() }
        tasks.append(task)
        return task
    }
    func cleanup() async {
        controller.clear()
        await resolver.finish()
        for task in tasks { await task.value }
    }
}

private func completionTrack(_ key: String, album: String? = "album") -> Track {
    Track(id: .init(account: "completion-fixture", server: "fixture", library: "music", key: key),
          title: key, artist: "Synthetic fixture", album: album ?? "Unknown album",
          albumID: album.map { .init(account: "completion-fixture", server: "fixture", library: "music", key: $0) },
          duration: 90)
}

@Suite("Controller completion intent and occurrence fences")
@MainActor
struct PlaybackCompletionTests {
    @Test(arguments: [8_000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000,
                      44_100, 48_000, 64_000, 88_200, 96_000, 176_400, 192_000,
                      352_800, 384_000, 705_600, 768_000])
    func scrubTargetPreservesFrameBoundaryAtTheNativeClock(_ rate: Int32) throws {
        for frame: Int64 in [0, 1, 8_184, 8_190, 8_191] {
            let value = try #require(PlaybackController.seekTarget(Double(frame) / Double(rate)))
            #expect(CMTimeCompare(value, CMTime(value: frame, timescale: rate)) == 0)
        }
    }

    @Test func unrepresentableTargetsHaveNoNativeTime() {
        for seconds in [-1.0, .nan, .infinity, Double.greatestFiniteMagnitude] {
            #expect(PlaybackController.seekTarget(seconds) == nil)
        }
    }

    private func study(_ tracks: [Track], body: (CompletionStudy) async throws -> Void) async throws {
        let study = CompletionStudy()
        study.play(tracks)
        do {
            let admitted = await study.resolver.waitForCalls(1)
            try #require(admitted)
            try await body(study)
        } catch {
            await study.cleanup()
            throw error
        }
        await study.cleanup()
    }

    @Test func queuedEndAfterPauseStagesCanonicalNextWithoutAutoplay() async throws {
        try await study([completionTrack("A"), completionTrack("A"), completionTrack("B")]) { study in
            let controller = study.controller
            let original = controller.queue
            #expect(original[0].track.id == original[1].track.id)
            #expect(original[0].id != original[1].id)
            controller.seek(to: 89)
            let queued = try #require(controller.captureEndCompletion())
            controller.pause()
            study.deliver(queued)
            let staged = await study.resolver.waitForCalls(2)
            try #require(staged)

            #expect(controller.queue == original)
            #expect(controller.currentEntryID == original[1].id)
            #expect(controller.playhead.elapsed == 0)
            #expect(controller.history.map(\.track) == [original[0].track])
            #expect(controller.history.first?.id != original[0].id)
            #expect(!controller.isPlaybackRequested)
            #expect(!controller.isPlaying)
            await queued()
            #expect(controller.history.count == 1)
            #expect(await study.resolver.requests().count == 2)
        }
    }

    @Test func normalCompletionRetainsIntentAndPauseDuringSuccessorPreparationWins() async throws {
        try await study([completionTrack("A"), completionTrack("B")]) { study in
            let controller = study.controller
            let original = controller.queue
            let queued = try #require(controller.captureEndCompletion())
            let delivery = study.deliver(queued)
            let staged = await study.resolver.waitForCalls(2)
            try #require(staged)
            #expect(controller.currentEntryID == original[1].id)
            #expect(controller.isPlaybackRequested)
            #expect(controller.history.map(\.track) == [original[0].track])
            controller.pause()
            #expect(!controller.isPlaybackRequested)
            await study.resolver.rejectHeldRequests()
            await delivery.value
            #expect(controller.phase == .failed)
            #expect(!controller.isPlaybackRequested)
            #expect(controller.currentEntryID == original[1].id)
            #expect(controller.playhead.elapsed == 0)
            await queued()
            #expect(controller.queue == original)
            #expect(controller.history.count == 1)
            #expect(await study.resolver.requests().count == 2)
        }
    }

    private enum Interrupt: CaseIterable { case stop, clear, restore, seek }
    @Test(arguments: Interrupt.allCases)
    private func queuedEndCannotOverwriteStopClearRestoreOrSeek(_ interrupt: Interrupt) async throws {
        try await study([completionTrack("A"), completionTrack("B")]) { study in
            let controller = study.controller
            controller.seek(to: 80)
            let queued = try #require(controller.captureEndCompletion())
            switch interrupt {
            case .stop: controller.stop()
            case .clear: controller.clear()
            case .restore:
                let restored = QueueEntry(track: completionTrack("Restored"))
                controller.restore(.init(entries: [restored], currentID: restored.id, position: 17)) {
                    try await study.resolver.resolve($0)
                }
            case .seek: controller.seek(to: 17)
            }
            let expected = controller.snapshot
            let phase = controller.phase
            let intent = controller.isPlaybackRequested
            await queued()
            #expect(controller.snapshot == expected)
            #expect(controller.phase == phase)
            #expect(controller.isPlaybackRequested == intent)
            #expect(controller.history.isEmpty)
            #expect(await study.resolver.requests().count == 1)
            if interrupt == .restore || interrupt == .seek { #expect(controller.playhead.elapsed == 17) }
        }
    }

    @Test func replacementOfSameTrackRejectsOldGenerationAndOccurrence() async throws {
        try await study([completionTrack("A"), completionTrack("B")]) { study in
            let controller = study.controller
            let oldID = controller.currentEntryID
            let queued = try #require(controller.captureEndCompletion())
            study.play([completionTrack("A"), completionTrack("C")])
            let admitted = await study.resolver.waitForCalls(2)
            try #require(admitted)
            let replacement = controller.snapshot
            #expect(replacement.currentID != oldID)
            await queued()
            #expect(controller.snapshot == replacement)
            #expect(controller.history.isEmpty)
            #expect(controller.isPlaybackRequested)
            #expect(await study.resolver.requests().count == 2)
        }
    }

    @Test func terminalCompletionIsIdempotentAndExplicitResumeRearmsAtZero() async throws {
        try await study([completionTrack("A")]) { study in
            let controller = study.controller
            let original = controller.queue
            controller.seek(to: 90)
            let queued = try #require(controller.captureEndCompletion())
            await queued()
            #expect(controller.phase == .ended)
            #expect(!controller.isPlaybackRequested)
            #expect(controller.history.count == 1)
            await queued()
            let repeated = try #require(controller.captureEndCompletion())
            await repeated()
            #expect(controller.history.count == 1)
            #expect(await study.resolver.requests().count == 1)

            controller.resume()
            #expect(controller.phase == .preparing)
            #expect(!controller.isPlaying)
            #expect(await study.resolver.requests().count == 1)
            #expect(controller.playhead.elapsed == 0)
            #expect(controller.isPlaybackRequested)
            #expect(controller.queue == original)
            await queued()
            #expect(controller.history.count == 1)
            let replayCompletion = try #require(controller.captureEndCompletion())
            await replayCompletion()
            #expect(controller.phase == .ended)
            #expect(controller.history.count == 2)
            #expect(Set(controller.history.map(\.id)).count == 2)
        }
    }

    private enum Recovery: CaseIterable { case terminal, sleep, midSong, scrubbedEnd }

    @Test(arguments: Recovery.allCases)
    private func stopRetainsTheNextPlayPositionAcrossSourceRelease(_ event: Recovery) async throws {
        try await study([completionTrack("A")]) { study in
            let controller = study.controller
            let selected = try #require(controller.currentEntryID)
            if event == .sleep { controller.setSleepTimer(endOfTrack: true) }
            controller.seek(to: 89)
            let delivered = try #require(controller.captureEndCompletion())
            if event != .midSong {
                await delivered()
                #expect(controller.playhead.elapsed == 89)
                #expect(controller.history.count == 1)
            }
            if event == .scrubbedEnd { controller.seek(to: 17) }
            let expected: Double = event == .midSong ? 89 : (event == .scrubbedEnd ? 17 : 0)
            #expect(controller.snapshot.position == expected)
            controller.stop()
            await delivered()
            #expect(controller.playhead.elapsed == expected)
            #expect(controller.currentEntryID == selected && controller.snapshot.position == expected)
            #expect(controller.history.count == (event == .midSong ? 0 : 1))
            controller.resume()
            let restarted = await study.resolver.waitForCalls(2)
            try #require(restarted)
            #expect(controller.playhead.elapsed == expected && controller.isPlaybackRequested)
        }
    }

    @Test func explicitSeekAfterTerminalEndPreservesSelectedResumePosition() async throws {
        try await study([completionTrack("A")]) { study in
            let controller = study.controller
            let queued = try #require(controller.captureEndCompletion())
            await queued()
            controller.seek(to: 17)
            controller.resume()
            #expect(controller.phase == .preparing)
            #expect(!controller.isPlaying)
            #expect(await study.resolver.requests().count == 1)
            #expect(controller.playhead.elapsed == 17)
            #expect(controller.isPlaybackRequested)
            await queued()
            #expect(controller.history.count == 1)
            #expect(controller.playhead.elapsed == 17)
        }
    }

    @Test(arguments: [RepeatMode.one, .all])
    func repeatUsesCanonicalOccurrencesAndEachNewCycleRecordsOnce(_ mode: RepeatMode) async throws {
        try await study([completionTrack("A")]) { study in
            let controller = study.controller
            controller.repeatMode = mode
            let original = controller.queue
            let first = try #require(controller.captureEndCompletion())
            study.deliver(first)
            let firstRepeat = await study.resolver.waitForCalls(2)
            try #require(firstRepeat)
            #expect(controller.queue == original)
            #expect(controller.currentEntryID == original[0].id)
            #expect(controller.isPlaybackRequested)
            await first()
            #expect(controller.history.count == 1)
            let second = try #require(controller.captureEndCompletion())
            study.deliver(second)
            let secondRepeat = await study.resolver.waitForCalls(3)
            try #require(secondRepeat)
            #expect(controller.queue == original)
            #expect(controller.history.map(\.track) == [original[0].track, original[0].track])
            #expect(Set(controller.history.map(\.id)).count == 2)
            await first(); await second()
            #expect(controller.history.count == 2)
            #expect(await study.resolver.requests().count == 3)
        }
    }

    @Test func endOfTrackSleepInterceptsBeforePreparingAndResumeRearms() async throws {
        try await study([completionTrack("A"), completionTrack("B")]) { study in
            let controller = study.controller
            let original = controller.snapshot
            controller.setSleepTimer(endOfTrack: true)
            controller.seek(to: 90)
            let queued = try #require(controller.captureEndCompletion())
            await queued()
            #expect(controller.currentEntryID == original.currentID)
            #expect(controller.queue == original.entries)
            #expect(controller.phase == .paused)
            #expect(!controller.isPlaybackRequested)
            #expect(!controller.isSleepTimerActive)
            #expect(controller.history.count == 1)
            #expect(await study.resolver.requests().count == 1)
            await queued()
            #expect(controller.history.count == 1)

            controller.resume()
            #expect(controller.phase == .preparing)
            #expect(!controller.isPlaying)
            #expect(await study.resolver.requests().count == 1)
            #expect(controller.currentEntryID == original.currentID)
            #expect(controller.playhead.elapsed == 0)
            #expect(controller.isPlaybackRequested)
            await queued()
            #expect(controller.history.count == 1)
        }
    }

    @Test func endOfAlbumSleepTraversesKnownAlbumThenStopsBeforeDifferentAlbum() async throws {
        try await study([completionTrack("A1", album: "A"), completionTrack("A2", album: "A"), completionTrack("B1", album: "B")]) { study in
            let controller = study.controller
            let original = controller.queue
            controller.setSleepTimer(endOfAlbum: true)
            let first = try #require(controller.captureEndCompletion())
            study.deliver(first)
            let advanced = await study.resolver.waitForCalls(2)
            try #require(advanced)
            #expect(controller.currentEntryID == original[1].id)
            #expect(controller.isSleepTimerActive)
            #expect(controller.isPlaybackRequested)
            let second = try #require(controller.captureEndCompletion())
            await second()
            #expect(controller.currentEntryID == original[1].id)
            #expect(controller.queue == original)
            #expect(controller.phase == .paused)
            #expect(!controller.isPlaybackRequested)
            #expect(!controller.isSleepTimerActive)
            #expect(controller.history.map(\.track) == [original[0].track, original[1].track])
            await first(); await second()
            #expect(controller.history.count == 2)
            #expect(await study.resolver.requests().count == 2)
        }
    }

    @Test(arguments: [RepeatMode.one, .all])
    func albumSleepIgnoresRepeatAndCannotWrap(_ mode: RepeatMode) async throws {
        try await study([completionTrack("A1", album: "A"), completionTrack("A2", album: "A")]) { study in
            let controller = study.controller
            controller.repeatMode = mode
            controller.setSleepTimer(endOfAlbum: true)
            let first = try #require(controller.captureEndCompletion())
            study.deliver(first)
            let advanced = await study.resolver.waitForCalls(2)
            try #require(advanced)
            let second = try #require(controller.captureEndCompletion())
            await second()
            #expect(controller.phase == .paused && !controller.isPlaybackRequested)
            #expect(controller.currentEntryID == controller.queue.last?.id)
            #expect(!controller.isSleepTimerActive && controller.repeatMode == mode)
            #expect(await study.resolver.requests().count == 2)
        }
    }

    @Test func endOfAlbumDoesNotGuessUnknownAlbumIdentity() async throws {
        try await study([completionTrack("A", album: nil), completionTrack("B", album: nil)]) { study in
            let controller = study.controller
            let original = controller.snapshot
            controller.setSleepTimer(endOfAlbum: true)
            let queued = try #require(controller.captureEndCompletion())
            await queued()
            #expect(controller.snapshot == original)
            #expect(controller.phase == .paused)
            #expect(!controller.isPlaybackRequested)
            #expect(!controller.isSleepTimerActive)
            #expect(controller.history.count == 1)
            #expect(await study.resolver.requests().count == 1)
        }
    }

    @Test func cancelledCompletionDeliveryCannotAdvanceOrRecordHistory() async throws {
        try await study([completionTrack("A"), completionTrack("B")]) { study in
            let controller = study.controller
            let original = controller.snapshot
            let queued = try #require(controller.captureEndCompletion())
            let task = Task { await queued() }
            task.cancel()
            await task.value
            #expect(controller.snapshot == original)
            #expect(controller.history.isEmpty)
            #expect(controller.isPlaybackRequested)
            #expect(await study.resolver.requests().count == 1)
        }
    }

    private enum DeferredEvent: CaseIterable { case seek, terminalReplay, sleepReplay }
    @Test(arguments: DeferredEvent.allCases)
    private func oldNativeListenerReleasedAfterSeekOrReplayCannotConstructANewCycleTicket(_ event: DeferredEvent) async throws {
        let tracks = event == .terminalReplay ? [completionTrack("A")] : [completionTrack("A"), completionTrack("B")]
        try await study(tracks) { study in
            let controller = study.controller
            // The same factory is called by actual native observer installation.
            // Hold its listener BEFORE the queued observer constructs a delivery closure.
            let oldListener = try #require(controller.captureEndObserverDelivery())
            if event == .seek { controller.seek(to: 17) }
            else {
                if event == .sleepReplay { controller.setSleepTimer(endOfTrack: true) }
                await oldListener()()
                #expect(controller.history.count == 1)
                controller.resume()
            }
            // Pause keeps the original load parked. The old listener must
            // remain invalid even though the generation has not changed.
            controller.pause()
            let expected = controller.snapshot, history = controller.history
            await study.resolver.rejectFutureRequests()
            let delivery = oldListener()
            await delivery()
            #expect(controller.snapshot == expected)
            #expect(controller.history == history)
            #expect(controller.phase == .paused)
            #expect(!controller.isPlaybackRequested)
            #expect(await study.resolver.requests().count == 1)
            #expect(controller.playhead.elapsed == (event == .seek ? 17 : 0))
        }
    }

    @Test func rearmedNativeListenerAcceptsLaterPausedEOFAfterRejectingOldDelivery() async throws {
        try await study([completionTrack("A"), completionTrack("A"), completionTrack("B")]) { study in
            let controller = study.controller, original = controller.queue
            let oldListener = try #require(controller.captureEndObserverDelivery())
            controller.seek(to: 17)
            let readyListener = try #require(controller.captureEndObserverDelivery())
            controller.pause()
            await oldListener()()
            #expect(controller.history.isEmpty)
            #expect(controller.currentEntryID == original[0].id)
            #expect(controller.playhead.elapsed == 17)
            let delivery = readyListener()
            study.deliver(delivery)
            let admitted = await study.resolver.waitForCalls(2)
            try #require(admitted)
            #expect(controller.queue == original)
            #expect(controller.currentEntryID == original[1].id)
            #expect(controller.playhead.elapsed == 0)
            #expect(controller.history.map(\.track) == [original[0].track])
            #expect(!controller.isPlaybackRequested)
            await oldListener()(); await delivery()
            #expect(controller.history.count == 1)
            #expect(await study.resolver.requests().count == 2)
        }
    }

    @Test(arguments: [true, false])
    func pendingSeekRejectsUnprovenEOFButRearmsLegitimateLaterDelivery(finished: Bool) async throws {
        try await study([completionTrack("A"), completionTrack("B")]) { study in
            let controller = study.controller, original = controller.queue
            controller.seek(to: 17); controller.pause()
            // This is the production pending/finish transition, with the actual
            // player's absent item. No fake position/duration or playback intent.
            let finish = try #require(controller.beginSeekCompletion())
            let pendingListener = try #require(controller.captureEndObserverDelivery())
            await pendingListener()()
            #expect(controller.history.isEmpty)
            #expect(controller.currentEntryID == original[0].id)
            #expect(controller.playhead.elapsed == 17)
            await finish(finished)
            // Even a true completion cannot prove native EOF for an empty item.
            await pendingListener()()
            #expect(controller.history.isEmpty)
            #expect(controller.playhead.elapsed == 17)
            let readyListener = try #require(controller.captureEndObserverDelivery())
            study.deliver(readyListener())
            let admitted = await study.resolver.waitForCalls(2)
            try #require(admitted)
            #expect(controller.queue == original)
            #expect(controller.currentEntryID == original[1].id)
            #expect(controller.history.count == 1)
            #expect(!controller.isPlaybackRequested)
        }
    }

    @Test func supersededSeekCompletionCannotRearmTheNewerPendingCycle() async throws {
        try await study([completionTrack("A"), completionTrack("B")]) { study in
            let controller = study.controller
            controller.seek(to: 17); controller.pause()
            let oldFinish = try #require(controller.beginSeekCompletion())
            let oldListener = try #require(controller.captureEndObserverDelivery())
            let newFinish = try #require(controller.beginSeekCompletion())
            let newListener = try #require(controller.captureEndObserverDelivery())
            await oldFinish(true)
            await oldListener()(); await newListener()()
            #expect(controller.history.isEmpty)
            #expect(controller.playhead.elapsed == 17)
            #expect(await study.resolver.requests().count == 1)
            await newFinish(false)
            let readyListener = try #require(controller.captureEndObserverDelivery())
            study.deliver(readyListener())
            let admitted = await study.resolver.waitForCalls(2)
            try #require(admitted)
            #expect(controller.history.count == 1)
            #expect(!controller.isPlaybackRequested)
        }
    }

    @Test func cancelledAndDepartedSeekFinishCannotPublishOrRearm() async throws {
        try await study([completionTrack("A"), completionTrack("B")]) { study in
            let controller = study.controller
            controller.pause()
            let finish = try #require(controller.beginSeekCompletion())
            let pending = try #require(controller.captureEndObserverDelivery())
            let cancelled = Task { await finish(true) }
            cancelled.cancel(); await cancelled.value
            await pending()()
            #expect(controller.history.isEmpty)
            #expect(await study.resolver.requests().count == 1)
            let restored = QueueEntry(track: completionTrack("Restored"))
            let snapshot = QueueSnapshot(entries: [restored], currentID: restored.id, position: 23)
            controller.restore(snapshot) { try await study.resolver.resolve($0) }
            await finish(true); await pending()()
            #expect(controller.snapshot == snapshot)
            #expect(controller.history.isEmpty)
            #expect(controller.phase == .paused)
            #expect(!controller.isPlaybackRequested)
        }
    }

    @Test func pendingSeekEndProofRequiresActualFiniteComparableTimeWithoutWidening() {
        let duration = CMTime(value: 90_000, timescale: 1_000)
        #expect(PlaybackController.provesNativeEnd(position: duration, duration: duration))
        #expect(PlaybackController.provesNativeEnd(position: CMTime(value: 90_001, timescale: 1_000), duration: duration))
        #expect(!PlaybackController.provesNativeEnd(position: CMTime(value: 89_999, timescale: 1_000), duration: duration))
        #expect(!PlaybackController.provesNativeEnd(position: CMTime(value: 1, timescale: 1, flags: .valid, epoch: 1), duration: duration))
        for unknown in [CMTime.invalid, .indefinite, .positiveInfinity, .negativeInfinity] {
            #expect(!PlaybackController.provesNativeEnd(position: unknown, duration: duration))
            #expect(!PlaybackController.provesNativeEnd(position: duration, duration: unknown))
        }
        #expect(!PlaybackController.provesNativeEnd(position: .zero, duration: .zero))
        #expect(!PlaybackController.provesNativeEnd(position: duration, duration: CMTime(value: -1, timescale: 1)))
    }
}
