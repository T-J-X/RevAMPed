#if canImport(AVFAudio)
import AVFAudio
#endif
import Foundation
import RevAMPedDomain
import Testing
@testable import PlaybackKit

private func track(_ key: String, album: String = "album", number: Int? = nil, disc: Int? = 1) -> Track {
    Track(id: .init(account: "fixture", server: "fixture", library: "music", key: key), title: key, artist: "Synthetic fixture", album: album,
          albumID: .init(account: "fixture", server: "fixture", library: "music", key: album), duration: 30, discNumber: disc, trackNumber: number)
}

@Suite struct PlaybackPositionClockTests {
    @Test(arguments: [8_000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000,
                      44_100, 48_000, 64_000, 88_200, 96_000, 176_400, 192_000,
                      352_800, 384_000, 705_600, 768_000])
    func framePositionsRemainExactDuringLongListening(_ rate: Int) throws {
        let scale = Int64(PlaybackPositionClock.scale)
        #expect(scale.isMultiple(of: Int64(rate)))
        for frame in [0, 1, 8_184, 8_190, 8_191, rate * 60 * 60 * 24 + 137] {
            let ticks = try #require(PlaybackPositionClock.ticks(Double(frame) / Double(rate)))
            #expect(ticks == Int64(frame) * (scale / Int64(rate)))
        }
    }

    @Test func unsafePositionsNeverReachTheRestoredOrEditedQueue() {
        let rows = [QueueEntry(track: track("A")), QueueEntry(track: track("A"))]
        let overflow = Double(Int64.max) / Double(PlaybackPositionClock.scale)
        let ordinary = 8_184 / 192_000.0
        var queue = PlaybackQueue()
        for value in [-1, .nan, .infinity, .greatestFiniteMagnitude, overflow.nextUp] {
            let raw = QueueSnapshot(entries: rows, currentID: rows[1].id, position: value)
            #expect(PlaybackPositionClock.ticks(value) == nil)
            #expect(PlaybackQueue(snapshot: raw).snapshot.position == 0)
            let restored = queue.restore(raw)
            #expect(restored)
            #expect(queue.snapshot.position == 0)
            #expect(queue.current?.id == rows[1].id && queue.snapshot.entries == rows)
            queue.setPosition(ordinary)
            #expect(queue.snapshot.position == ordinary)
            queue.setPosition(value)
            #expect(queue.snapshot.position == 0)
        }
    }
}

@Test func duplicateOccurrencesSurviveReorderRemovalUndoAndPersistence() throws {
    var queue = PlaybackQueue()
    queue.replace(tracks: [track("A"), track("B"), track("A")], startingAt: nil)
    let original = queue.snapshot
    #expect(Set(original.entries.map(\.id)).count == 3)
    let repeated = original.entries[2].id
    queue.select(repeated)
    queue.move(repeated, before: original.entries[0].id)
    #expect(queue.snapshot.entries.first?.id == repeated)
    #expect(queue.current?.id == repeated)
    queue.remove(original.entries[0].id)
    #expect(queue.snapshot.entries.map(\.track.title) == ["A", "B"])
    #expect(queue.current?.id == repeated)
    queue.undo()
    #expect(queue.snapshot.entries.count == 3)
    let restored = try JSONDecoder().decode(QueueSnapshot.self, from: JSONEncoder().encode(queue.snapshot))
    #expect(restored == queue.snapshot)
}

@Test func shuffleRestoreRetainsEveryOccurrenceAndExplicitNext() {
    var queue = PlaybackQueue()
    queue.replace(tracks: [track("A"), track("B"), track("A"), track("C")], startingAt: nil)
    let initial = queue.snapshot.entries
    queue.setShuffled(true)
    #expect(queue.snapshot.entries.first?.id == initial.first?.id)
    #expect(Set(queue.snapshot.entries.map(\.id)) == Set(initial.map(\.id)))
    queue.setShuffled(false)
    #expect(queue.snapshot.entries == initial)
    #expect(queue.following(repeatMode: .one, automatic: true) == initial[0].id)
    #expect(queue.following(repeatMode: .one) == initial[1].id)
    queue.select(initial[3].id)
    #expect(queue.following(repeatMode: .off) == nil)
    #expect(queue.following(repeatMode: .all) == initial[0].id)
}

@Suite struct SelectedOriginalQueueTests {
    private func saved(_ key: String) -> QueueEntry {
        QueueEntry(track: track(key), playbackPolicy: .downloadedOnly)
    }

    @Test func bindingRequiresTheExactLiveEntryEvenWhenAnOccurrenceIDIsReused() throws {
        var queue = PlaybackQueue()
        let a = saved("A"), original = UUID()
        let installed = queue.replace(entries: [a], selectedOriginals: [a.id: original])
        try #require(installed)
        #expect(queue.selectedOriginalID(for: a) == original)
        let other = QueueEntry(id: a.id, track: track("B"), playbackPolicy: .downloadedOnly)
        #expect(queue.selectedOriginalID(for: other) == nil)
        #expect(queue.selectedOriginalID(for: QueueEntry(id: a.id, track: a.track)) == nil)
        #expect(queue.selectedOriginalID(for: a.repeatedOccurrence()) == nil)
    }

    @Test func partialForeignAutomaticAndCollidingBindingsRejectTheWholeEdit() throws {
        var queue = PlaybackQueue()
        let a = saved("A"), b = saved("B"), c = saved("C"), original = UUID()
        let installed = queue.replace(entries: [a], selectedOriginals: [a.id: original])
        try #require(installed)
        queue.setPosition(7)
        let snapshot = queue.snapshot, revision = queue.revisionID
        let automatic = QueueEntry(track: track("D"))
        let invalid: [([QueueEntry], [UUID: UUID])] = [
            ([b, c], [b.id: UUID()]),
            ([b, c], [b.id: UUID(), a.id: UUID()]),
            ([b], [b.id: UUID(), UUID(): UUID()]),
            ([b, automatic], [b.id: UUID(), automatic.id: UUID()]),
            ([b, b], [b.id: UUID()])
        ]
        for (entries, bindings) in invalid {
            let replaced = queue.replace(entries: entries, selectedOriginals: bindings)
            let appended = queue.append(entries: entries, selectedOriginals: bindings)
            #expect(!replaced && !appended)
        }
        let collision = queue.append(entries: [b, a], selectedOriginals: [b.id: UUID(), a.id: UUID()])
        #expect(!collision)
        #expect(queue.revisionID == revision && queue.snapshot == snapshot)
        #expect(queue.selectedOriginalID(for: a) == original)
        #expect(queue.selectedOriginalID(for: b) == nil)
        queue.undo()
        #expect(queue.snapshot.entries.isEmpty && !queue.canUndo)
    }

    @Test func personalSessionsOwnTheirReferencesExclusively() throws {
        let id = LocalMusicID(libraryID: .init(rawValue: UUID()), rawValue: UUID())
        let bytes = try VerifiedOriginalContentID(sha256: String(repeating: "a", count: 64), bytes: 4)
        let reference = try ListeningRecordingReference(recordingID: .device(id),
            representation: .deviceOriginal(evidence: .originalContent(bytes)))
        let personal = try QueueEntry(occurrence: .init(reference: reference),
            track: .init(id: id.mediaID, title: "Device", artist: "Fixture", album: "Test"))
        let a = saved("A"), original = UUID()
        var queue = PlaybackQueue()
        let installed = queue.replace(entries: [a], selectedOriginals: [a.id: original])
        try #require(installed)
        let rejected = queue.replace(entries: [personal], selectedOriginals: [personal.id: UUID()])
        #expect(!rejected && queue.selectedOriginalID(for: a) == original)
        let switched = queue.replace(entries: [personal])
        try #require(switched && queue.isPersonalQueue)
        let repeated = personal.repeatedOccurrence()
        let appended = queue.append(entries: [repeated], selectedOriginals: [repeated.id: UUID()])
        #expect(!appended && !queue.canUndo)
        #expect(queue.selectedOriginalID(for: a) == nil)
        #expect(queue.selectedOriginalID(for: personal) == nil)
        #expect(queue.snapshot.entries == [personal])
    }

    @Test func shuffledPlayNextAndRemovalUndoKeepEachRepeatedOriginal() throws {
        let a = saved("A"), b = saved("B"), repeated = a.repeatedOccurrence(), next = saved("C")
        let first = UUID(), second = UUID(), third = UUID()
        var queue = PlaybackQueue()
        let installed = queue.replace(entries: [a, b, repeated], startingAt: b.id,
            selectedOriginals: [a.id: first, repeated.id: first, b.id: second])
        try #require(installed)
        queue.setPosition(11)
        queue.setShuffled(true)
        let added = queue.append(entries: [next], next: true, selectedOriginals: [next.id: third])
        try #require(added)
        let shuffled = queue.snapshot
        #expect(Array(shuffled.entries.prefix(2)) == [b, next])
        let removed = queue.remove([b.id, repeated.id])
        #expect(removed && queue.current == next)
        #expect(queue.selectedOriginalID(for: b) == nil && queue.selectedOriginalID(for: repeated) == nil)
        #expect(queue.selectedOriginalID(for: a) == first && queue.selectedOriginalID(for: next) == third)
        let retire = queue.undoRequiringSourceRetirement()
        #expect(retire && queue.snapshot == shuffled && queue.isShuffled)
        queue.setShuffled(false)
        #expect(queue.snapshot.entries == [a, b, repeated, next])
        #expect(queue.selectedOriginalID(for: a) == first && queue.selectedOriginalID(for: repeated) == first)
        #expect(queue.selectedOriginalID(for: b) == second && queue.selectedOriginalID(for: next) == third)
    }

    @Test func undoRetiresChangedOriginalButKeepsLivePositionForIdenticalSelection() throws {
        let a = saved("A"), original = UUID(), replacement = UUID()
        var queue = PlaybackQueue()
        let installed = queue.replace(entries: [a], selectedOriginals: [a.id: original])
        try #require(installed)
        queue.setPosition(17)
        let replaced = queue.replace(entries: [a], selectedOriginals: [a.id: replacement])
        try #require(replaced)
        queue.setPosition(3)
        let retire = queue.undoRequiringSourceRetirement()
        #expect(retire && queue.selectedOriginalID(for: a) == original && queue.snapshot.position == 17)
        let identical = queue.replace(entries: [a], selectedOriginals: [a.id: original])
        try #require(identical)
        queue.setPosition(6)
        let keep = queue.undoRequiringSourceRetirement()
        #expect(!keep && queue.snapshot.position == 6 && queue.selectedOriginalID(for: a) == original)
        queue.replace(entries: [a])
        #expect(queue.selectedOriginalID(for: a) == nil)
        let rebound = queue.undoRequiringSourceRetirement()
        #expect(rebound && queue.selectedOriginalID(for: a) == original)
    }

    @Test func navigationIntoAReboundOccurrenceExpiresIncompatibleUndo() {
        let a = saved("A"), b = saved("B"), first = UUID(), second = UUID(), replacement = UUID()
        var queue = PlaybackQueue()
        queue.replace(entries: [a, b], selectedOriginals: [a.id: first, b.id: second])
        queue.replace(entries: [a, b], selectedOriginals: [a.id: first, b.id: replacement])
        #expect(queue.canUndo)
        queue.select(b.id)
        #expect(!queue.canUndo)
        queue.undo()
        #expect(queue.current == b && queue.selectedOriginalID(for: b) == replacement)
    }

    @Test func onlyDurableQueueMetadataSurvivesEncodingRestoreAndClear() throws {
        let a = saved("A"), original = UUID()
        var queue = PlaybackQueue()
        queue.replace(entries: [a], selectedOriginals: [a.id: original])
        queue.setShuffled(true)
        let encoded = try JSONEncoder().encode(queue.snapshot)
        let json = String(decoding: encoded, as: UTF8.self).lowercased()
        #expect(!json.contains(original.uuidString.lowercased()) && !json.contains("selectedoriginals"))
        let snapshot = try JSONDecoder().decode(QueueSnapshot.self, from: encoded)
        #expect(snapshot == queue.snapshot && snapshot.entries == [a])
        let restored = queue.restore(snapshot)
        #expect(restored && !queue.canUndo && !queue.isShuffled && queue.selectedOriginalID(for: a) == nil)
        queue.replace(entries: [a], selectedOriginals: [a.id: original])
        queue.clear()
        queue.undo()
        #expect(queue.snapshot.entries.isEmpty && !queue.canUndo && queue.selectedOriginalID(for: a) == nil)
    }
}

/// Pure tests exercise the shared occurrence authority without native audio or a server.
@Suite struct QueueBatchRemovalTests {
    private func snapshot(_ keys: [String] = ["A", "B", "A", "C"], currentIndex: Int = 0,
                          position: Double = 17) -> QueueSnapshot {
        let entries = keys.map { QueueEntry(track: track($0)) }
        return QueueSnapshot(entries: entries, currentID: entries[currentIndex].id, position: position)
    }

    @Test func repeatedTrackSelectionIsOneUndoWithExactOrderAndPosition() {
        let original = snapshot()
        var queue = PlaybackQueue(snapshot: original)
        #expect(original.entries[0].track.id == original.entries[2].track.id)
        #expect(original.entries[0].id != original.entries[2].id)

        let didRemove = queue.remove(Set([original.entries[2].id, original.entries[1].id, UUID()]))
        #expect(didRemove)
        #expect(queue.snapshot.entries == [original.entries[0], original.entries[3]])
        #expect(queue.snapshot.currentID == original.currentID)
        #expect(queue.snapshot.position == 17)
        #expect(queue.canUndo)

        queue.undo()
        #expect(queue.snapshot == original)
        #expect(!queue.canUndo)
    }

    @Test func emptyAndUnknownBatchesDoNotCreateOrConsumeUndo() {
        let original = snapshot()
        var queue = PlaybackQueue(snapshot: original)
        let removedEmpty = queue.remove(Set<UUID>())
        let removedUnknown = queue.remove(Set([UUID(), UUID()]))
        #expect(!removedEmpty)
        #expect(!removedUnknown)
        #expect(queue.snapshot == original)
        #expect(!queue.canUndo)

        queue.remove(Set([original.entries[1].id, original.entries[2].id]))
        let removed = queue.snapshot
        let removedUnknownAfterEdit = queue.remove(Set([UUID()]))
        let removedEmptyAfterEdit = queue.remove(Set<UUID>())
        #expect(!removedUnknownAfterEdit)
        #expect(!removedEmptyAfterEdit)
        #expect(queue.snapshot == removed)
        queue.undo()
        #expect(queue.snapshot == original)
        #expect(!queue.canUndo)
    }

    @Test func removingCurrentAndItsFollowersChoosesOneFinalSurvivor() {
        let original = snapshot(["A", "B", "A", "C", "D"], currentIndex: 1, position: 11)
        var queue = PlaybackQueue(snapshot: original)
        queue.remove(Set([original.entries[0].id, original.entries[1].id, original.entries[2].id]))
        #expect(queue.snapshot.entries == [original.entries[3], original.entries[4]])
        #expect(queue.snapshot.currentID == original.entries[3].id)
        #expect(queue.snapshot.position == 0)
        queue.undo()
        #expect(queue.snapshot == original)
        #expect(!queue.canUndo)
    }

    @Test func removingEveryFollowerDoesNotRestartAnEarlierOccurrence() {
        let original = snapshot(currentIndex: 2, position: 21)
        var queue = PlaybackQueue(snapshot: original)
        queue.remove(Set([original.entries[2].id, original.entries[3].id]))
        #expect(queue.snapshot.entries == [original.entries[0], original.entries[1]])
        #expect(queue.snapshot.currentID == nil)
        #expect(queue.snapshot.position == 0)
        queue.undo()
        #expect(queue.snapshot == original)
    }

    @Test func removingAllOccurrencesRemainsOneRecoverableEdit() {
        let original = snapshot(currentIndex: 2, position: 22)
        var queue = PlaybackQueue(snapshot: original)
        queue.remove(Set(original.entries.map(\.id)))
        #expect(queue.snapshot.entries.isEmpty)
        #expect(queue.snapshot.currentID == nil)
        #expect(queue.snapshot.position == 0)
        queue.undo()
        #expect(queue.snapshot == original)
        #expect(!queue.canUndo)
    }

    @Test func clearUpcomingPreservesCurrentAndUndoesTheWholeSelection() {
        let original = snapshot(currentIndex: 1, position: 19)
        var queue = PlaybackQueue(snapshot: original)
        let upcomingIDs = Set([original.entries[2].id, original.entries[3].id])
        queue.remove(upcomingIDs)
        #expect(queue.snapshot.entries == [original.entries[0], original.entries[1]])
        #expect(queue.snapshot.currentID == original.currentID)
        #expect(queue.snapshot.position == 19)
        queue.undo()
        #expect(queue.snapshot == original)
        #expect(!queue.canUndo)
    }

    @Test func shuffledRemovalUndoAndUnshuffleRetainCanonicalOccurrences() {
        let original = snapshot(["A", "B", "A", "C", "D", "A"], currentIndex: 2, position: 23)
        var queue = PlaybackQueue(snapshot: original)
        queue.setShuffled(true)
        let shuffled = queue.snapshot
        #expect(queue.isShuffled)
        #expect(shuffled.entries.first?.id == original.currentID)
        queue.remove(Set([shuffled.entries[1].id, shuffled.entries[4].id]))
        #expect(queue.snapshot.entries == [shuffled.entries[0], shuffled.entries[2], shuffled.entries[3], shuffled.entries[5]])
        #expect(queue.snapshot.currentID == original.currentID)
        #expect(queue.snapshot.position == 23)

        queue.undo()
        #expect(queue.snapshot == shuffled)
        #expect(queue.isShuffled)
        queue.setShuffled(false)
        #expect(queue.snapshot == original)
        #expect(!queue.isShuffled)
        queue.undo()
        #expect(queue.snapshot == shuffled)
        #expect(queue.isShuffled)
        queue.undo()
        #expect(queue.snapshot == original)
        #expect(!queue.isShuffled)
        #expect(!queue.canUndo)
    }

    @Test func shuffledCurrentBatchContinuesOnceAndRestoresBeforeUnshuffle() {
        let original = snapshot(["A", "B", "A", "C", "D"], currentIndex: 2, position: 24)
        var queue = PlaybackQueue(snapshot: original)
        queue.setShuffled(true)
        let shuffled = queue.snapshot
        queue.remove(Set([shuffled.entries[0].id, shuffled.entries[1].id]))
        #expect(queue.snapshot.entries == [shuffled.entries[2], shuffled.entries[3], shuffled.entries[4]])
        #expect(queue.snapshot.currentID == shuffled.entries[2].id)
        #expect(queue.snapshot.position == 0)
        queue.undo()
        #expect(queue.snapshot == shuffled)
        #expect(queue.isShuffled)
        queue.setShuffled(false)
        #expect(queue.snapshot == original)
    }

    @Test func singleOccurrenceRemovalUsesTheSameRecoveryContract() {
        let original = snapshot(currentIndex: 2, position: 25)
        var queue = PlaybackQueue(snapshot: original)
        queue.remove(original.entries[2].id)
        #expect(queue.snapshot.entries == [original.entries[0], original.entries[1], original.entries[3]])
        #expect(queue.snapshot.currentID == original.entries[3].id)
        #expect(queue.snapshot.position == 0)
        queue.undo()
        #expect(queue.snapshot == original)
        #expect(!queue.canUndo)
    }
}

@Test func albumContinuityAndPreparedAudioBoundTransitions() {
    #expect(TransitionPolicy.decision(from: track("1", number: 1), to: track("2", number: 2), requestedOverlap: 6, preparedSeconds: 6, rendererSupportsOverlap: true) == .preserveBoundary(reason: "Album order preserved"))
    #expect(TransitionPolicy.decision(from: track("8", number: 8), to: track("1", number: 1, disc: 2), requestedOverlap: 6, preparedSeconds: 6, rendererSupportsOverlap: true) == .preserveBoundary(reason: "Album order preserved"))
    #expect(TransitionPolicy.decision(from: track("A"), to: track("B", album: "other"), requestedOverlap: 12, preparedSeconds: 2, rendererSupportsOverlap: true) == .overlap(seconds: 2))
    #expect(TransitionPolicy.decision(from: track("A"), to: track("B", album: "other"), requestedOverlap: 6) == .preserveBoundary(reason: "Fade rendering is not yet qualified"))
}

@Test @MainActor func resourceLoaderRejectsCredentialURLsAndMalformedRanges() {
    #expect(AuthorizedMediaLoader.isSafe(URL(string: "https://server.example/library/parts/1/file.flac")!))
    for address in ["http://server.example/a", "https://user:password@server.example/a", "https://server.example/a?X-Plex-Token=secret", "https://server.example/a#secret"] {
        #expect(!AuthorizedMediaLoader.isSafe(URL(string: address)!))
    }
    #expect(MediaRange("bytes 0-1/123")?.total == 123)
    for header in ["bytes 2-1/123", "bytes 0-123/123", "bytes 0-1/*", "bytes -1-10/123", "bytes +1-10/123", "bytes 0-1/0", "bytes 0-1/9999999999999999999999999"] {
        #expect(MediaRange(header) == nil)
    }
}

#if canImport(AVFAudio)
@Test @MainActor func staleResolutionCannotResurrectReplacedQueue() async {
    let playback = PlaybackController()
    let first = Task { await playback.play(tracks: [track("old")]) { _ in
        try? await Task.sleep(for: .milliseconds(100))
        throw MusicError.serverUnavailable
    } }
    try? await Task.sleep(for: .milliseconds(10))
    await playback.play(tracks: [track("new")]) { _ in throw MusicError.unsupportedMedia }
    await first.value
    #expect(playback.currentTrack?.title == "new")
    #expect(playback.error == MusicError.unsupportedMedia.localizedDescription)
    #expect(playback.phase == .failed)
    playback.clear()
}

@Test @MainActor func restorationDoesNotResolveOrAutoplayAndDuplicateSelectionIsExact() async {
    let tracks = [track("A"), track("A")]
    let playback = PlaybackController()
    await playback.play(tracks: tracks, startingAtIndex: 1) { _ in throw MusicError.unsupportedMedia }
    #expect(playback.currentEntryID == playback.queue[1].id)
    let entries = tracks.map { QueueEntry(track: $0) }
    playback.restore(.init(entries: entries, currentID: entries[1].id, position: 12)) { _ in
        Issue.record("Restore unexpectedly attempted source resolution")
        throw MusicError.unsupportedMedia
    }
    #expect(playback.phase == .paused)
    #expect(playback.playhead.elapsed == 12)
    #expect(playback.currentEntryID == entries[1].id)
    playback.clear()
}

@Test @MainActor func pauseBeforeResumeTaskRunsPreservesUserIntent() async {
    let playback = PlaybackController()
    let entry = QueueEntry(track: track("A"))
    playback.restore(.init(entries: [entry], currentID: entry.id)) { _ in
        Issue.record("A paused resume task must not resolve media")
        throw MusicError.unsupportedMedia
    }
    playback.resume()
    playback.pause()
    try? await Task.sleep(for: .milliseconds(20))
    #expect(playback.phase == .paused)
    #expect(!playback.isPlaying)
    playback.clear()
}

@Test @MainActor func sleepTimerStatusCancelsAndExpires() async {
    let playback = PlaybackController()
    #expect(!playback.setSleepTimer(endOfTrack: true))
    let entry = QueueEntry(track: track("timer"))
    playback.restore(.init(entries: [entry], currentID: entry.id)) { _ in throw MusicError.unsupportedMedia }
    playback.setSleepTimer(endOfTrack: true)
    #expect(playback.isSleepTimerActive)
    #expect(playback.sleepTimerDescription == "At end of track")
    playback.setSleepTimer()
    #expect(!playback.isSleepTimerActive)
    playback.setSleepTimer(seconds: 0.01)
    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
    while playback.isSleepTimerActive && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    #expect(!playback.isSleepTimerActive)
}

private actor ResolutionCounter {
    private(set) var count = 0
    func next() -> Int { count += 1; return count }
}

@Test @MainActor func failedNativeItemRetriesThroughResolver() async throws {
    let playback = PlaybackController()
    let counter = ResolutionCounter()
    let missingFile = FileManager.default.temporaryDirectory.appending(path: "revamped-missing-\(UUID().uuidString).caf")
    await playback.play(tracks: [track("missing")]) { _ in
        let attempt = await counter.next()
        if attempt == 1 { return .local(missingFile) }
        throw MusicError.serverUnavailable
    }
    let failureDeadline = ContinuousClock.now.advanced(by: .seconds(3))
    while playback.phase != .failed && ContinuousClock.now < failureDeadline { try await Task.sleep(for: .milliseconds(10)) }
    try #require(playback.phase == .failed)
    playback.resume()
    let retryDeadline = ContinuousClock.now.advanced(by: .seconds(1))
    while await counter.count < 2 && ContinuousClock.now < retryDeadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(await counter.count == 2)
    #expect(playback.phase == .failed)
    #expect(playback.error == MusicError.serverUnavailable.localizedDescription)
    playback.clear()
}

/// Generated silence/impulse PCM is original test material; this verifies native local decode only.
@Test func syntheticPCMNativeDecodeProbe() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "revamped-pcm-\(UUID().uuidString).caf")
    defer { try? FileManager.default.removeItem(at: url) }
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
    buffer.frameLength = 4800
    let channels = try #require(buffer.floatChannelData)
    for channel in 0..<2 {
        for frame in 0..<4800 { channels[channel][frame] = frame == 2400 ? 0.25 : 0 }
    }
    var fileSettings = format.settings
    fileSettings[AVLinearPCMIsNonInterleaved] = false
    do { let output = try AVAudioFile(forWriting: url, settings: fileSettings); try output.write(from: buffer) }
    let input = try AVAudioFile(forReading: url)
    #expect(input.length == 4800)
    #expect(input.processingFormat.sampleRate == 48000)
    let decoded = try #require(AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 4800))
    try input.read(into: decoded)
    let samples = try #require(decoded.floatChannelData)
    #expect(samples[0][2400] == 0.25)
    #expect(samples[1][2399] == 0)
}
#endif
