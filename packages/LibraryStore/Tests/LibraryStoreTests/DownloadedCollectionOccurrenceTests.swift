import Foundation
import RevAMPedDomain
import Synchronization
import Testing
@testable import LibraryStore

/// Disposable synthetic media only. These checks exercise the real Store publication and lease paths.
struct DownloadedCollectionOccurrenceTests {
    private let account = "fixture-alice"
    private let storageFailure = MusicError.storage("The local library could not be saved. Your previous saved state remains available.")

    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-downloaded-playlist-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    private func track(account: String = "fixture-alice", key: String = "A", size: Int64? = nil) -> Track {
        Track(id: .init(account: account, server: "fixture-server", library: "music", key: key),
              title: "Synthetic \(key)", artist: "Fixture", album: "Generated PCM",
              parts: [.init(id: "part-\(key)", path: "/library/parts/\(key)/fixture.wav", size: size)])
    }

    private func wave(at root: URL) throws -> URL {
        var bytes = Data()
        func text(_ value: String) { bytes.append(contentsOf: value.utf8) }
        func little<T: FixedWidthInteger>(_ value: T) {
            var value = value.littleEndian
            withUnsafeBytes(of: &value) { bytes.append(contentsOf: $0) }
        }
        let samples: UInt32 = 4_410
        text("RIFF"); little(UInt32(36) + samples * 2); text("WAVEfmt "); little(UInt32(16))
        little(UInt16(1)); little(UInt16(1)); little(UInt32(44_100)); little(UInt32(88_200))
        little(UInt16(2)); little(UInt16(16)); text("data"); little(samples * 2)
        for index in 0..<samples {
            little(Int16(sin(Double(index) * 2 * .pi * 440 / 44_100) * 4_000))
        }
        let source = root.appendingPathComponent("fixture.wav")
        try bytes.write(to: source)
        return source
    }

    private func manifestURL(_ root: URL) -> URL { root.appendingPathComponent("library-v1.json") }

    /// Encoded with the old six-field collection shape, not through a new metadata decoder.
    private func legacyManifest(tracks: [Track]) throws -> Data {
        let date = Date(timeIntervalSinceReferenceDate: 123)
        let collections = [
            DownloadCollection(id: "legacy", account: account, title: "Legacy repeats", kind: .playlist, tracks: tracks, savedAt: date),
            DownloadCollection(id: "album", account: account, title: "Album", kind: .album, tracks: tracks, savedAt: date),
            DownloadCollection(id: "artist", account: account, title: "Artist", kind: .artist, tracks: tracks, savedAt: date),
            DownloadCollection(id: "manual", account: account, title: "Manual", kind: .manual, tracks: tracks, savedAt: date)
        ]
        let encoded = try collections.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
        return try JSONSerialization.data(withJSONObject: ["version": 1, "collections": encoded], options: [.sortedKeys])
    }

    @Test func repeatedMissingOccurrencesColdOpenTwiceAndFreshOfflineQueueKeepSavedQueue() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(at: root)
        let a = track(size: Int64(try Data(contentsOf: source).count))
        let b = track(key: "B"); let missing = track(key: "missing")
        let store = try LibraryStore(root: root)
        let original = try await store.importOriginalFile(source, track: a, part: a.parts[0], retentionID: "manual")
        #expect(original.storedAudioQuality.sampleRate == 44_100)
        #expect(original.storedAudioQuality.channels == 1)
        let occurrences = [a, a, b, missing].map { DownloadedPlaylistOccurrence(track: $0) }
        let queue = QueueSnapshot(entries: [QueueEntry(track: a), QueueEntry(track: a)], position: 0.04)
        var savedQueue = queue; savedQueue.currentID = queue.entries[1].id
        try await store.saveQueue(savedQueue, account: account)
        let savedAt = Date(timeIntervalSinceReferenceDate: 321)
        // Plex playlist IDs and track IDs need not use the same library field.
        let origin = DownloadPlaylistOrigin.plex(.init(account: account, server: "fixture-server", library: "playlists", key: "trip"))
        _ = try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account, title: "Trip",
            origin: origin, occurrences: occurrences, savedAt: savedAt)
        for _ in 0..<2 {
            let reopened = try LibraryStore(root: root)
            let snapshot = try #require(try await reopened.downloadedPlaylistSnapshots(account: account).first)
            #expect(snapshot.occurrences == occurrences)
            #expect(snapshot.collection.savedAt == savedAt)
            #expect(snapshot.collection.playlistOrigin == origin)
            #expect(snapshot.totalOccurrenceCount == 4)
            #expect(snapshot.availableOccurrenceIDs == Set(occurrences.prefix(2).map(\.id)))
            #expect(snapshot.availableOccurrenceCount == 2)
            #expect(snapshot.availableOriginalCount == 1)
            let first = snapshot.makeAvailableQueueEntries(); let second = snapshot.makeAvailableQueueEntries()
            #expect(first.map(\.track) == [a, a])
            #expect(first.allSatisfy { $0.playbackPolicy == .downloadedOnly })
            #expect(Set(first.map(\.id)).count == 2)
            #expect(Set(first.map(\.id)).isDisjoint(with: occurrences.map(\.id)))
            #expect(Set(first.map(\.id)).isDisjoint(with: second.map(\.id)))
            #expect(await reopened.queue(account: account) == savedQueue)
        }
    }

    /// Keep the generated WAV header and byte count intact while changing one sample.
    private func changeSample(at file: URL) throws {
        var bytes = try Data(contentsOf: file)
        bytes[bytes.count - 2] ^= 1
        try bytes.write(to: file)
    }

    @Test func byteDistinctProfilesKeepSeparateSavedPlaylistSelections() async throws {
        let owner = "Café", other = "Cafe\u{301}"
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root)
        let song = track(account: owner), alias = track(account: other)
        let source = try wave(at: root)
        _ = try await store.importOriginalFile(source, track: song, part: song.parts[0], retentionID: "manual")
        try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: owner,
            title: "Trip", occurrences: [.init(track: song), .init(track: song)])
        let displayed = try #require(try await store.downloadedPlaylistSnapshots(account: owner).first)
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await store.verifiedDownloadedPlaylist(displayed, account: other)
        }
        #expect(throws: LibraryStoreError.missingOccurrence) {
            try displayed.playbackOriginals(for: [QueueEntry(track: alias, playbackPolicy: .downloadedOnly)])
        }
        // A different profile may use the same list name or retention key independently.
        for key in ["trip", "manual"] {
            try await store.saveDownloadedPlaylistSnapshot(collectionID: key, account: other,
                title: "Other", occurrences: [.init(track: alias)])
        }
        let reopened = try LibraryStore(root: root)
        let separate = try await reopened.downloadedPlaylistSnapshots(account: other)
        #expect(separate.map(\.id) == ["trip", "manual"])
        #expect(separate.allSatisfy { $0.availableOccurrenceIDs.isEmpty })
        #expect(try await reopened.verifiedDownloadedPlaylist(displayed, account: owner) == [song, song])
        #expect(await reopened.leases.isEmpty)
    }

    @Test func savedSelectionSurvivesReopenButNotReorderedRepeats() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(at: root)
        let store = try LibraryStore(root: root)
        let a = track(), b = track(key: "B"), missing = track(key: "missing")
        for song in [a, b] {
            _ = try await store.importOriginalFile(source, track: song, part: song.parts[0], retentionID: "manual")
        }
        let rows = [a, missing, b, a].map { DownloadedPlaylistOccurrence(track: $0) }
        let queue = QueueSnapshot(entries: [QueueEntry(track: b)], position: 0.03)
        try await store.saveQueue(queue, account: account)
        let collection = try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account,
            title: "Trip", origin: .localPlaylist(account: account, id: UUID()), occurrences: rows)
        let displayed = try #require(try await store.downloadedPlaylistSnapshots(account: account).first)
        let reopened = try LibraryStore(root: root)
        let current = try #require(try await reopened.downloadedPlaylistSnapshots(account: account).first)
        #expect(displayed.hasSamePlaybackSelection(as: current))
        #expect(try await reopened.verifiedDownloadedPlaylist(displayed, account: account,
            startingAt: rows[3].id) == [a, b, a])
        let sparse: Set<UUID> = [rows[3].id, rows[1].id, rows[2].id]
        #expect(try await reopened.verifiedDownloadedPlaylist(displayed, account: account,
            selectedOccurrenceIDs: sparse) == [b, a])
        let invalidSelections: [Set<UUID>] = [[], [rows[1].id], [rows[0].id, UUID()]]
        for ids in invalidSelections {
            await #expect(throws: LibraryStoreError.missingOccurrence) {
                try await reopened.verifiedDownloadedPlaylist(displayed, account: account, selectedOccurrenceIDs: ids)
            }
        }
        for start in [rows[0].id, rows[1].id, UUID()] {
            await #expect(throws: LibraryStoreError.missingOccurrence) {
                try await reopened.verifiedDownloadedPlaylist(displayed, account: account,
                    startingAt: start, selectedOccurrenceIDs: sparse)
            }
        }
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await reopened.verifiedDownloadedPlaylist(displayed, account: "fixture-bob")
        }

        // Swap only the occurrence IDs of the two A rows. Tracks, availability and date still match.
        var ids = rows.map(\.id)
        ids.swapAt(0, 3)
        try await reopened.saveDownloadCollection(.init(id: collection.id, account: account, title: collection.title,
            kind: .playlist, tracks: collection.tracks, savedAt: collection.savedAt, playlistOccurrenceIDs: ids,
            playlistOrigin: collection.playlistOrigin))
        let reordered = try #require(try await reopened.downloadedPlaylistSnapshots(account: account).first)
        #expect(reordered.availableOccurrenceIDs == displayed.availableOccurrenceIDs)
        #expect(!displayed.hasSamePlaybackSelection(as: reordered))
        await #expect(throws: LibraryStoreError.missingOccurrence) {
            try await reopened.verifiedDownloadedPlaylist(displayed, account: account)
        }
        #expect(await reopened.queue(account: account) == queue)
        #expect(await reopened.leases.isEmpty)
    }

    @Test func playbackOriginalsRequireAnOrderedSubsetWithDistinctQueueOccurrences() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(at: root)
        let store = try LibraryStore(root: root)
        let a = track(), b = track(key: "B"), missing = track(key: "missing")
        let first = try await store.importOriginalFile(source, track: a, part: a.parts[0], retentionID: "manual")
        let second = try await store.importOriginalFile(source, track: b, part: b.parts[0], retentionID: "manual")
        let rows = [a, missing, b, a].map { DownloadedPlaylistOccurrence(track: $0) }
        try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account, title: "Trip", occurrences: rows)
        let saved = try #require(try await store.downloadedPlaylistSnapshots(account: account).first)
        let entries = saved.makeAvailableQueueEntries()
        try #require(entries.map(\.track) == [a, b, a])
        let bindings = try saved.playbackOriginals(for: entries)
        #expect(bindings == [entries[0].id: first.artifactID, entries[1].id: second.artifactID, entries[2].id: first.artifactID])
        #expect(Set(bindings.keys).isDisjoint(with: rows.map(\.id)))
        let repeats = [entries[0], entries[2]]
        #expect(try saved.playbackOriginals(for: repeats) == [entries[0].id: first.artifactID, entries[2].id: first.artifactID])
        let tail = [entries[1], entries[2]]
        #expect(try saved.playbackOriginals(for: tail) == [entries[1].id: second.artifactID, entries[2].id: first.artifactID])

        var changed = a
        changed.title = "Changed after display"
        let mismatches: [[QueueEntry]] = [
            [], [QueueEntry(track: missing, playbackPolicy: .downloadedOnly)],
            [QueueEntry(track: changed, playbackPolicy: .downloadedOnly)],
            [entries[1], entries[0], entries[2]],
            repeats + [entries[0].repeatedOccurrence()]
        ]
        for input in mismatches {
            #expect(throws: LibraryStoreError.missingOccurrence) { try saved.playbackOriginals(for: input) }
        }
        #expect(throws: LibraryStoreError.invalidPlaylist) {
            try saved.playbackOriginals(for: [entries[0], entries[0]])
        }
        #expect(throws: LibraryStoreError.self) {
            try saved.playbackOriginals(for: [entries[0], QueueEntry(track: b)])
        }
        #expect(await store.leases.isEmpty)
    }

    @Test func gainingOrLosingAnOriginalRequiresARefreshedSavedSelection() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(at: root)
        let store = try LibraryStore(root: root)
        let a = track(), b = track(key: "B")
        _ = try await store.importOriginalFile(source, track: a, part: a.parts[0], retentionID: "manual")
        let rows = [a, b, a].map { DownloadedPlaylistOccurrence(track: $0) }
        try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account, title: "Trip", occurrences: rows)
        let partial = try #require(try await store.downloadedPlaylistSnapshots(account: account).first)
        #expect(try await store.verifiedDownloadedPlaylist(partial, account: account) == [a, a])
        try changeSample(at: source)
        _ = try await store.importOriginalFile(source, track: b, part: b.parts[0], retentionID: "manual")
        let complete = try #require(try await store.downloadedPlaylistSnapshots(account: account).first)
        #expect(!partial.hasSamePlaybackSelection(as: complete))
        await #expect(throws: LibraryStoreError.missingOccurrence) {
            try await store.verifiedDownloadedPlaylist(partial, account: account)
        }
        #expect(try await store.verifiedDownloadedPlaylist(complete, account: account) == [a, b, a])
        let lost = try #require(await store.localURL(for: b.id))
        try FileManager.default.removeItem(at: lost)
        await #expect(throws: LibraryStoreError.missingOccurrence) {
            try await store.verifiedDownloadedPlaylist(complete, account: account, selectedOccurrenceIDs: [rows[0].id])
        }
        let remaining = try #require(try await store.downloadedPlaylistSnapshots(account: account).first)
        #expect(remaining.hasSamePlaybackSelection(as: partial))
        #expect(try await store.verifiedDownloadedPlaylist(remaining, account: account) == [a, a])
        #expect(await store.leases.isEmpty)
    }

    @Test(arguments: ["same", "note", "partial", "legacy", "part", "path", "spelling", "length", "version", "mixed"])
    func savedPlaylistProtectsOnlyAnAvailableEdition(_ variant: String) async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(at: root)
        let bytes = Int64(try Data(contentsOf: source).count)
        let store = try LibraryStore(root: root)
        var local = track()
        let part = MediaPart(id: "part", path: "/library/parts/1/Café.wav", mediaVersionID: "11")
        local.parts = [part]
        let copy = try await store.importOriginalFile(source, track: local, part: part, retentionID: "manual")
        var request = local
        request.parts = [.init(id: variant == "part" ? "other" : part.id,
            path: variant == "path" ? "/library/parts/1/else.wav" : variant == "spelling"
                ? "/library/parts/1/Cafe\u{301}.wav" : part.path,
            size: variant == "length" ? bytes + 1 : bytes,
            mediaVersionID: variant == "legacy" ? nil : ["version", "mixed"].contains(variant) ? "12" : "11")]
        if variant == "note" { request.title = "Edited title" }
        if variant == "partial" { request.parts = [] }
        let matching = ["same", "note", "partial", "legacy"].contains(variant)
        let rows = [DownloadedPlaylistOccurrence(track: request), .init(track: variant == "mixed" ? local : request)]
        try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account,
            title: "Trip", occurrences: rows)
        let listing = try #require(try await store.downloadedPlaylistSnapshots(account: account).first)
        let expected = matching ? Set(rows.map(\.id)) : variant == "mixed" ? [rows[1].id] : Set<UUID>()
        #expect(listing.availableOccurrenceIDs == expected)
        let protected = try #require(await store.manifest.artifacts.first)
        #expect(protected.retentionIDs.contains("trip") == !expected.isEmpty)
        try await store.removeRetention("manual", account: account, matching: copy)
        let reopened = try LibraryStore(root: root)
        let remaining = await reopened.downloads(account: account)
        #expect(remaining.map(\.artifactID) == (expected.isEmpty ? [] : [copy.artifactID]))
        let again = try #require(try await reopened.downloadedPlaylistSnapshots(account: account).first)
        #expect(again.occurrences == rows && again.availableOccurrenceIDs == expected)
    }

    @Test(arguments: ["path", "part", "version", "origin"])
    func replayingASnapshotRequiresTheSameOpaqueResources(_ change: String) async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root)
        let row = UUID()
        func capture(_ updated: Bool) async throws -> DownloadCollection {
            func opaque(_ field: String) -> String { updated && field == change ? "e\u{301}" : "é" }
            var a = track()
            a.parts = [.init(id: opaque("part"), path: "/library/parts/7/\(opaque("path")).wav",
                             mediaVersionID: opaque("version"))]
            let origin = MediaID(account: account, server: a.id.server, library: a.id.library, key: opaque("origin"))
            return try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account,
                title: "Trip", origin: .plex(origin), occurrences: [.init(id: row, track: a)])
        }
        let first = try await capture(false)
        let published = try Data(contentsOf: manifestURL(root))
        #expect(try await capture(false).savedAt == first.savedAt)
        await #expect(throws: LibraryStoreError.invalidPlaylist) { try await capture(true) }
        #expect(try Data(contentsOf: manifestURL(root)) == published)
        #expect(try await store.downloadedPlaylistSnapshots(account: account).first?.occurrences.first?.id == row)
    }

    @Test(arguments: ["part", "path", "version", "list", "row"])
    func remoteReviewDoesNotSurviveAChangedResourceSpelling(_ change: String) async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root)
        func snapshot(_ updated: Bool) -> PlaylistServerSnapshot {
            func opaque(_ field: String) -> String { updated && field == change ? "e\u{301}" : "é" }
            var a = track()
            a.parts = [.init(id: opaque("part"), path: "/library/parts/1/\(opaque("path")).wav",
                             mediaVersionID: opaque("version"))]
            return .init(scope: .init(account: account, server: a.id.server, target: .playlist(opaque("list"))),
                title: "Evening", entries: [.init(id: "first", track: a), .init(id: opaque("row"), track: a)],
                evidence: .stableComplete)
        }
        let original = snapshot(false)
        try await store.installPlaylistMutationSnapshot(original)
        let first = try #require(await store.playlistMutationDocument(original.scope))
        try await store.installPlaylistMutationSnapshot(original)
        #expect(await store.playlistMutationDocument(original.scope)?.revision == first.revision)
        if change == "list" || change == "row" {
            let expected: PlaylistMutationError = change == "list" ? .invalidScope : .invalidSnapshot
            await #expect(throws: expected) { try await store.installPlaylistMutationSnapshot(snapshot(true)) }
            #expect(await store.playlistMutationDocument(original.scope)?.revision == first.revision)
        } else {
            try await store.installPlaylistMutationSnapshot(snapshot(true))
            let revised = try #require(await store.playlistMutationDocument(original.scope))
            #expect(revised.revision != first.revision)
            #expect(revised.projection.entries.map(\.id) == first.projection.entries.map(\.id))
            let resumed = try LibraryStore(root: root)
            #expect(await resumed.playlistMutationDocument(original.scope)?.revision == revised.revision)
        }
    }

    @Test func savingAPlaylistDoesNotReviveAReplacedLease() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let file = try wave(at: root), a = track()
        let store = try LibraryStore(root: root)
        let first = try await store.importOriginalFile(file, track: a, part: a.parts[0], retentionID: "manual")
        let held = try #require(await store.acquireOriginalPlaybackLease(matching: a, expectedArtifactID: first.artifactID))
        let originalData = try Data(contentsOf: held.url)
        try changeSample(at: file)
        let current = try await store.importOriginalFile(file, track: a, part: a.parts[0], retentionID: "manual")
        let rows = [DownloadedPlaylistOccurrence(track: a), .init(track: a)]
        try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account, title: "Trip", occurrences: rows)
        let reasons = await store.manifest.artifacts.filter { $0.retentionIDs.contains("trip") }
        #expect(reasons.map(\.item.artifactID) == [current.artifactID])
        #expect(try Data(contentsOf: held.url) == originalData)
        try await store.releasePlaybackLease(held.id)
        #expect(await store.downloads(account: account).map(\.artifactID) == [current.artifactID])
        let saved = try #require(try await store.downloadedPlaylistSnapshots(account: account).first)
        #expect(saved.availableOccurrenceIDs == Set(rows.map(\.id)))
        #expect(try await store.verifiedDownloadedPlaylist(saved, account: account) == [a, a])
    }

    @Test(arguments: [true, false])
    func removingAnOwnerDropsOnlyProvenStalePlaylistReasons(exactRemoval: Bool) async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(at: root), a = track()
        let store = try LibraryStore(root: root)
        let original = try await store.importOriginalFile(source, track: a, part: a.parts[0], retentionID: "manual")
        var other = a
        other.parts = [.init(id: "second", path: "/library/parts/2/other.wav")]
        try await store.saveDownloadedPlaylistSnapshot(collectionID: "other", account: account, title: "Different",
            occurrences: [.init(track: other)])
        try await store.saveDownloadedPlaylistSnapshot(collectionID: "matched", account: account, title: "Current",
            occurrences: [.init(track: a)])
        // Reproduce a stale reason persisted by a prior version. Startup preserves its owners.
        var old = await store.manifest
        old.artifacts[0].retentionIDs.insert("other")
        let bytes = try JSONEncoder().encode(old)
        try bytes.write(to: manifestURL(root), options: .atomic)
        let reopened = try LibraryStore(root: root)
        let restored = try #require(await reopened.manifest.artifacts.first)
        #expect(restored.item.artifactID == original.artifactID)
        #expect(restored.retentionIDs == ["manual", "other", "matched"])
        if exactRemoval { try await reopened.removeRetention("manual", account: account, matching: original) }
        else { try await reopened.removeRetention("manual", account: account) }
        let protected = try #require(await reopened.manifest.artifacts.first)
        #expect(protected.retentionIDs == ["matched"])
        #expect(await reopened.downloads(account: account).map(\.artifactID) == [original.artifactID])
        try await reopened.removeRetention("matched", account: account)
        #expect(await reopened.downloads(account: account).isEmpty)
        let stale = try #require(try await reopened.downloadedPlaylistSnapshots(account: account).first)
        #expect(stale.id == "other" && stale.availableOccurrenceIDs.isEmpty)
    }

    @Test func samePartReplacementBetweenSelectionAndLeaseCannotSatisfyTheOldChoice() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(at: root)
        let store = try LibraryStore(root: root)
        let a = track(size: Int64(try Data(contentsOf: source).count))
        let old = try await store.importOriginalFile(source, track: a, part: a.parts[0], retentionID: "manual")
        let queue = QueueSnapshot(entries: [QueueEntry(track: track(key: "previous"))], position: 0.02)
        try await store.saveQueue(queue, account: account)
        try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account, title: "Trip",
            occurrences: [.init(track: a), .init(track: a)])
        let displayed = try #require(try await store.downloadedPlaylistSnapshots(account: account).first)
        let accepted = try await store.verifiedDownloadedPlaylist(displayed, account: account)
        try #require(accepted == [a, a])
        let held = try #require(await store.acquireOriginalPlaybackLease(matching: a, expectedArtifactID: old.artifactID))

        try changeSample(at: source)
        let fresh = try await store.importOriginalFile(source, track: a, part: a.parts[0], retentionID: "manual")
        try #require(fresh.track == old.track && fresh.bytes == old.bytes && fresh.artifactID != old.artifactID)
        let current = try #require(try await store.downloadedPlaylistSnapshots(account: account).first)
        #expect(current.occurrences == displayed.occurrences)
        #expect(current.availableOccurrenceIDs == displayed.availableOccurrenceIDs)
        #expect(!current.hasSamePlaybackSelection(as: displayed))
        await #expect(throws: LibraryStoreError.missingOccurrence) {
            try await store.verifiedDownloadedPlaylist(displayed, account: account)
        }
        await #expect(throws: LibraryStoreError.corruptFile) {
            try await store.verifyOriginal(a, expectedArtifactID: old.artifactID)
        }
        #expect(try await store.acquireOriginalPlaybackLease(matching: accepted[1], expectedArtifactID: old.artifactID) == nil)
        #expect(try await store.verifiedDownloadedPlaylist(current, account: account) == [a, a])
        #expect(await store.leases == [held.id: 1])
        let next = try #require(await store.acquireOriginalPlaybackLease(matching: a, expectedArtifactID: fresh.artifactID))
        #expect(next.id == fresh.artifactID && next.content != held.content)
        #expect(try Data(contentsOf: held.url) != Data(contentsOf: next.url))
        try await store.releasePlaybackLease(next.id)
        try await store.releasePlaybackLease(held.id)
        #expect(await store.leases.isEmpty)
        #expect(await store.queue(account: account) == queue)
    }

    @Test func chosenLaterOccurrenceRequiresFullVerificationDespiteAnUnchangedListing() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(at: root)
        let store = try LibraryStore(root: root)
        let a = track(), b = track(key: "B")
        _ = try await store.importOriginalFile(source, track: a, part: a.parts[0], retentionID: "manual")
        try changeSample(at: source)
        let original = try await store.importOriginalFile(source, track: b, part: b.parts[0], retentionID: "manual")
        let rows = [a, b, a].map { DownloadedPlaylistOccurrence(track: $0) }
        try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account, title: "Trip", occurrences: rows)
        let queue = QueueSnapshot(entries: [QueueEntry(track: a)], position: 0.01)
        try await store.saveQueue(queue, account: account)
        let local = try #require(await store.localURL(for: b.id))
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: local.path)
        let displayed = try #require(try await store.downloadedPlaylistSnapshots(account: account).first)
        try changeSample(at: local)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: local.path)
        let cached = try #require(try await store.downloadedPlaylistSnapshots(account: account).first)
        try #require(cached.hasSamePlaybackSelection(as: displayed))
        #expect(try await store.verifiedDownloadedPlaylist(displayed, account: account) == [a, b, a])
        await #expect(throws: LibraryStoreError.corruptFile) {
            try await store.verifiedDownloadedPlaylist(displayed, account: account, startingAt: rows[1].id)
        }
        await #expect(throws: LibraryStoreError.corruptFile) {
            try await store.verifiedDownloadedPlaylist(displayed, account: account, selectedOccurrenceIDs: [rows[1].id, rows[2].id])
        }
        await #expect(throws: LibraryStoreError.corruptFile) {
            try await store.acquireOriginalPlaybackLease(matching: b, expectedArtifactID: original.artifactID)
        }
        #expect(await store.queue(account: account) == queue)
        #expect(await store.leases.isEmpty)
    }

    @Test func legacyDecoderNeverIssuesIDsAndStartupPersistsOneStableMigration() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let songs = [track(), track(), track(key: "B"), track(key: "missing")]
        let literal = try legacyManifest(tracks: songs)
        let firstDecode = try JSONDecoder().decode(StoreManifest.self, from: literal)
        let secondDecode = try JSONDecoder().decode(StoreManifest.self, from: literal)
        #expect(firstDecode.collections.allSatisfy { $0.playlistOccurrenceIDs == nil && $0.playlistOrigin == nil })
        #expect(secondDecode.collections.allSatisfy { $0.playlistOccurrenceIDs == nil && $0.playlistOrigin == nil })
        try literal.write(to: manifestURL(root))
        let store = try LibraryStore(root: root)
        let first = try #require(try await store.downloadedPlaylistSnapshots(account: account).first)
        #expect(first.occurrences.map(\.track) == songs)
        #expect(Set(first.occurrences.map(\.id)).count == 4)
        #expect(first.availableOccurrenceCount == 0)
        #expect(first.collection.playlistOrigin == nil)
        for _ in 0..<2 {
            let reopened = try LibraryStore(root: root)
            #expect(try await reopened.downloadedPlaylistSnapshots(account: account).first?.occurrences == first.occurrences)
        }
        let persisted = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL(root))) as? [String: Any])
        let collections = try #require(persisted["collections"] as? [[String: Any]])
        let oldKeys = Set(["id", "account", "title", "kind", "tracks", "savedAt"])
        for collection in collections where collection["kind"] as? String != "playlist" {
            #expect(Set(collection.keys) == oldKeys)
        }
    }

    @Test func failedStartupWriteLeavesLiteralLegacyBytesForRetry() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let literal = try legacyManifest(tracks: [track(), track()])
        try literal.write(to: manifestURL(root))
        #expect(throws: LibraryStoreError.invalidManifest) {
            _ = try LibraryStore(root: root, manifestWriter: { _, _ in throw LibraryStoreError.invalidManifest })
        }
        #expect(try Data(contentsOf: manifestURL(root)) == literal)
        let recovered = try LibraryStore(root: root)
        let ids = try #require(try await recovered.downloadedPlaylistSnapshots(account: account).first).occurrences.map(\.id)
        let reopened = try LibraryStore(root: root)
        #expect(try await reopened.downloadedPlaylistSnapshots(account: account).first?.occurrences.map(\.id) == ids)
        #expect(await reopened.recoveryMessages.isEmpty)
    }

    @Test(arguments: ["nullIDs", "malformedIDs", "count", "duplicate", "foreignTrack", "emptyTrackScope", "nullOrigin", "foreignOrigin", "serverOrigin", "unknownOrigin", "nonPlaylistMetadata"])
    func invalidPersistedMetadataPreservesExactRecoveryBytes(_ invalid: String) async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let ids = [UUID(), UUID()]
        let collection = DownloadCollection(id: "trip", account: account, title: "Trip", kind: .playlist,
            tracks: [track(), track()], playlistOccurrenceIDs: ids)
        var encoded = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(collection)) as? [String: Any])
        switch invalid {
        case "nullIDs": encoded["playlistOccurrenceIDs"] = NSNull()
        case "malformedIDs": encoded["playlistOccurrenceIDs"] = ["invalid", ids[1].uuidString]
        case "count": encoded["playlistOccurrenceIDs"] = [ids[0].uuidString]
        case "duplicate": encoded["playlistOccurrenceIDs"] = [ids[0].uuidString, ids[0].uuidString]
        case "foreignTrack":
            encoded["tracks"] = try [track(account: "fixture-bob"), track()].map {
                try JSONSerialization.jsonObject(with: JSONEncoder().encode($0))
            }
        case "emptyTrackScope":
            let malformed = Track(id: .init(account: account, server: "", library: "music", key: "A"),
                title: "Invalid scope", artist: "Fixture", album: "Fixture")
            encoded["tracks"] = try [malformed, track()].map {
                try JSONSerialization.jsonObject(with: JSONEncoder().encode($0))
            }
        case "nullOrigin": encoded["playlistOrigin"] = NSNull()
        case "foreignOrigin":
            encoded["playlistOrigin"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
                DownloadPlaylistOrigin.localPlaylist(account: "fixture-bob", id: UUID())))
        case "serverOrigin":
            encoded["playlistOrigin"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
                DownloadPlaylistOrigin.plex(.init(account: account, server: "another-server", library: "playlists", key: "trip"))))
        case "unknownOrigin": encoded["playlistOrigin"] = ["unknown": [:]]
        case "nonPlaylistMetadata": encoded["kind"] = "album"
        default: Issue.record("Unrecognized invalid metadata fixture: \(invalid)")
        }
        let literal = try JSONSerialization.data(withJSONObject: ["version": 1, "collections": [encoded]], options: [.sortedKeys])
        #expect(throws: (any Error).self) { _ = try JSONDecoder().decode(StoreManifest.self, from: literal) }
        try literal.write(to: manifestURL(root))
        let store = try LibraryStore(root: root)
        #expect(await store.recoveryMessages.count == 1)
        #expect(try await store.downloadedPlaylistSnapshots(account: account).isEmpty)
        let recovery = try #require(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix("recovery-") })
        #expect(try Data(contentsOf: recovery) == literal)
    }

    @Test func captureRetriesDoNotRewriteAndConflictsDoNotOverwrite() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let writer = DownloadedPlaylistManifestWriter()
        let store = try LibraryStore(root: root, manifestWriter: { try writer.write($0, to: $1) })
        let entries = [track(), track()].map { DownloadedPlaylistOccurrence(track: $0) }
        let origin = DownloadPlaylistOrigin.localPlaylist(account: account, id: UUID())
        let date = Date(timeIntervalSinceReferenceDate: 123)
        _ = try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account, title: "Trip",
            origin: origin, occurrences: entries, savedAt: date)
        let bytes = try Data(contentsOf: manifestURL(root)); let writes = writer.attempts
        let retry = try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account, title: "Trip",
            origin: origin, occurrences: entries, savedAt: date.addingTimeInterval(99))
        #expect(retry.savedAt == date)
        #expect(writer.attempts == writes)
        #expect(try Data(contentsOf: manifestURL(root)) == bytes)
        for variant in 0..<4 {
            let changed = variant == 1 ? [DownloadedPlaylistOccurrence(track: track()), entries[1]] : entries
            let changedOrigin = variant == 2 ? DownloadPlaylistOrigin.localPlaylist(account: account, id: UUID()) : origin
            let changedTracks = variant == 3 ? [DownloadedPlaylistOccurrence(id: entries[0].id, track: track(key: "B")), entries[1]] : changed
            await #expect(throws: LibraryStoreError.invalidPlaylist) {
                try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account,
                    title: variant == 0 ? "Changed" : "Trip", origin: changedOrigin, occurrences: changedTracks)
            }
            #expect(try Data(contentsOf: manifestURL(root)) == bytes)
        }
        try await store.saveDownloadCollection(.init(id: "album", account: account, title: "Album", kind: .album, tracks: [track()]))
        let afterAlbum = try Data(contentsOf: manifestURL(root))
        await #expect(throws: LibraryStoreError.invalidPlaylist) {
            try await store.saveDownloadedPlaylistSnapshot(collectionID: "album", account: account, title: "Album", occurrences: entries)
        }
        #expect(try Data(contentsOf: manifestURL(root)) == afterAlbum)
    }

    @Test func invalidProducerInputsAndFailedPublicationPreserveQueueMembershipAndReasons() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(at: root); let a = track(size: Int64(try Data(contentsOf: source).count))
        let writer = DownloadedPlaylistManifestWriter()
        let store = try LibraryStore(root: root, manifestWriter: { try writer.write($0, to: $1) })
        _ = try await store.importOriginalFile(source, track: a, part: a.parts[0], retentionID: "manual")
        let entries = [DownloadedPlaylistOccurrence(track: a)]
        let queue = QueueSnapshot(entries: [QueueEntry(track: a)], position: 0.02)
        try await store.saveQueue(queue, account: account)
        let originalBytes = try Data(contentsOf: manifestURL(root))
        let duplicate = [entries[0], entries[0]]
        await #expect(throws: LibraryStoreError.invalidPlaylist) {
            try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account, title: "Trip", occurrences: duplicate)
        }
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: "fixture-bob", title: "Trip", occurrences: entries)
        }
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account, title: "Trip",
                origin: .localPlaylist(account: "fixture-bob", id: UUID()), occurrences: entries)
        }
        await #expect(throws: LibraryStoreError.invalidPlaylist) {
            try await store.saveDownloadedPlaylistSnapshot(collectionID: "manual", account: account, title: "Trip", occurrences: entries)
        }
        #expect(try Data(contentsOf: manifestURL(root)) == originalBytes)
        writer.fail(afterSuccessfulWrites: 0)
        await #expect(throws: storageFailure) {
            try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account, title: "Trip", occurrences: entries)
        }
        #expect(try Data(contentsOf: manifestURL(root)) == originalBytes)
        #expect(try await store.downloadedPlaylistSnapshots(account: account).isEmpty)
        #expect(await store.queue(account: account) == queue)
        let failedState = await store.manifest
        #expect(failedState.artifacts.first?.retentionIDs == Set(["manual"]))
        writer.allowWrites()
        _ = try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account, title: "Trip", occurrences: entries)
        #expect(await store.manifest.artifacts.first?.retentionIDs == Set(["manual", "trip"]))
    }

    @Test func overlappingCollectionsUseOneOriginalAndIndependentReasonsAndLease() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(at: root); let originalSource = try Data(contentsOf: source)
        let a = track(size: Int64(originalSource.count)); let store = try LibraryStore(root: root)
        let original = try await store.importOriginalFile(source, track: a, part: a.parts[0], retentionID: "manual")
        _ = try await store.saveDownloadedPlaylistSnapshot(collectionID: "P", account: account, title: "P",
            occurrences: [DownloadedPlaylistOccurrence(track: a), DownloadedPlaylistOccurrence(track: a)])
        _ = try await store.saveDownloadedPlaylistSnapshot(collectionID: "Q", account: account, title: "Q",
            occurrences: [DownloadedPlaylistOccurrence(track: a)])
        let reused = try await reuseOriginal(store: store, track: a, retentionID: "P")
        #expect(reused.artifactID == original.artifactID)
        let library = try await store.downloadsSnapshot(account: account)
        #expect(library.protectedBytes == original.bytes)
        #expect(library.offlineTracks.count == 1)
        #expect(library.jobs.last?.completionKind == .reused)
        #expect(library.jobs.last?.bytesReceived == 0)
        #expect(library.jobs.last?.completedArtifactID == original.artifactID)
        #expect(try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Media"), includingPropertiesForKeys: nil).count == 1)
        let lease = try #require(await store.acquirePlaybackLease(for: a.id))
        try await store.removeRetention("P", account: account)
        #expect(try await store.downloadedPlaylistSnapshots(account: account).map(\.id) == ["Q"])
        #expect(await store.downloads(account: account).first?.artifactID == original.artifactID)
        try await store.removeRetention("Q", account: account)
        #expect(await store.downloads(account: account).count == 1)
        try await store.removeRetention("manual", account: account)
        #expect(await store.downloads(account: account).isEmpty)
        #expect(FileManager.default.fileExists(atPath: lease.url.path))
        try await store.releasePlaybackLease(lease.id)
        #expect(!FileManager.default.fileExists(atPath: lease.url.path))
        #expect(await store.manifest.artifacts.isEmpty)
        #expect(try Data(contentsOf: source) == originalSource)
    }

    @Test func missingOriginalKeepsOccurrencesDespiteHistoricalReadyJobAndNeverLeases() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(at: root); let a = track(size: Int64(try Data(contentsOf: source).count))
        let store = try LibraryStore(root: root)
        _ = try await store.importOriginalFile(source, track: a, part: a.parts[0], retentionID: "manual")
        let entries = [DownloadedPlaylistOccurrence(track: a), DownloadedPlaylistOccurrence(track: a)]
        _ = try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account, title: "Trip", occurrences: entries)
        _ = try await reuseOriginal(store: store, track: a, retentionID: "trip")
        let local = try #require(await store.localURL(for: a.id))
        try FileManager.default.removeItem(at: local)
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.downloadJobs(account: account).last?.state == .ready)
        let snapshot = try #require(try await reopened.downloadedPlaylistSnapshots(account: account).first)
        #expect(snapshot.occurrences == entries)
        #expect(snapshot.availableOccurrenceCount == 0)
        #expect(snapshot.makeAvailableQueueEntries().isEmpty)
        await #expect(throws: LibraryStoreError.corruptFile) { try await reopened.acquirePlaybackLease(for: a.id) }
        #expect(try await reopened.downloadsSnapshot(account: account).protectedBytes == 0)
    }

    @Test func cachedListingDoesNotPromisePlaybackIntegrityForSameSizeSameDateCorruption() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(at: root); let a = track(size: Int64(try Data(contentsOf: source).count))
        let store = try LibraryStore(root: root)
        _ = try await store.importOriginalFile(source, track: a, part: a.parts[0], retentionID: "manual")
        let entries = [DownloadedPlaylistOccurrence(track: a), DownloadedPlaylistOccurrence(track: a)]
        _ = try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account, title: "Trip", occurrences: entries)
        let local = try #require(await store.localURL(for: a.id))
        let modificationDate = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: modificationDate], ofItemAtPath: local.path)
        let baseline = try #require(try await store.downloadedPlaylistSnapshots(account: account).first)
        #expect(baseline.occurrences == entries)
        #expect(baseline.availableOccurrenceCount == 2)
        let beforeCorruption = try FileManager.default.attributesOfItem(atPath: URL(fileURLWithPath: local.path).path)
        try #require(beforeCorruption[.modificationDate] as? Date == modificationDate)
        var bytes = try Data(contentsOf: local)
        let originalSize = bytes.count
        try #require((beforeCorruption[.size] as? NSNumber)?.intValue == originalSize)
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: local)
        try FileManager.default.setAttributes([.modificationDate: modificationDate], ofItemAtPath: local.path)
        let afterCorruption = try FileManager.default.attributesOfItem(atPath: URL(fileURLWithPath: local.path).path)
        try #require(afterCorruption[.modificationDate] as? Date == modificationDate)
        try #require((afterCorruption[.size] as? NSNumber)?.intValue == originalSize)
        let cached = try #require(try await store.downloadedPlaylistSnapshots(account: account).first)
        #expect(cached.availableOccurrenceCount == 2)
        await #expect(throws: LibraryStoreError.corruptFile) { try await store.acquirePlaybackLease(for: a.id) }
        try FileManager.default.setAttributes([.modificationDate: modificationDate.addingTimeInterval(10)], ofItemAtPath: local.path)
        let changed = try #require(try await store.downloadedPlaylistSnapshots(account: account).first)
        #expect(changed.occurrences == entries)
        #expect(changed.availableOccurrenceCount == 0)
        #expect(changed.makeAvailableQueueEntries().isEmpty)
    }

    @Test func genericUnchangedSavePreservesMetadataAndExplicitDuplicateRemovalKeepsOriginal() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(at: root); let a = track(size: Int64(try Data(contentsOf: source).count))
        let store = try LibraryStore(root: root)
        _ = try await store.importOriginalFile(source, track: a, part: a.parts[0], retentionID: "manual")
        let entries = [DownloadedPlaylistOccurrence(track: a), DownloadedPlaylistOccurrence(track: a)]
        let origin = DownloadPlaylistOrigin.localPlaylist(account: account, id: UUID())
        _ = try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account, title: "Trip", origin: origin, occurrences: entries)
        try await store.saveDownloadCollection(.init(id: "trip", account: account, title: "Renamed", kind: .playlist, tracks: [a, a]))
        let unchanged = try #require(try await store.downloadedPlaylistSnapshots(account: account).first)
        #expect(unchanged.occurrences == entries)
        #expect(unchanged.collection.playlistOrigin == origin)
        try await store.removeRetention("manual", account: account)
        try await store.saveDownloadCollection(.init(id: "trip", account: account, title: "Renamed", kind: .playlist,
            tracks: [a], playlistOccurrenceIDs: [entries[1].id], playlistOrigin: origin))
        let removed = try #require(try await store.downloadedPlaylistSnapshots(account: account).first)
        #expect(removed.occurrences == [entries[1]])
        #expect(await store.downloads(account: account).count == 1)
        let local = try #require(await store.localURL(for: a.id))
        #expect(FileManager.default.fileExists(atPath: local.path))
        // A legacy-shaped replacement makes no guess about which repeated entry survived.
        try await store.saveDownloadCollection(.init(id: "trip", account: account, title: "Replacement", kind: .playlist, tracks: [a, a]))
        let replacement = try #require(try await store.downloadedPlaylistSnapshots(account: account).first)
        #expect(Set(replacement.occurrences.map(\.id)).isDisjoint(with: entries.map(\.id)))
        #expect(replacement.collection.playlistOrigin == nil)
    }

    @Test func removalPublishedBeforeLaterGCFailureReportsActualCommittedState() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(at: root); let a = track(size: Int64(try Data(contentsOf: source).count))
        let writer = DownloadedPlaylistManifestWriter()
        let store = try LibraryStore(root: root, manifestWriter: { try writer.write($0, to: $1) })
        _ = try await store.importOriginalFile(source, track: a, part: a.parts[0], retentionID: "manual")
        _ = try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: account, title: "Trip",
            occurrences: [DownloadedPlaylistOccurrence(track: a)])
        try await store.removeRetention("manual", account: account)
        let local = try #require(await store.localURL(for: a.id))
        writer.fail(afterSuccessfulWrites: 1)
        await #expect(throws: storageFailure) { try await store.removeRetention("trip", account: account) }
        #expect(try await store.downloadedPlaylistSnapshots(account: account).isEmpty)
        let published = try JSONDecoder().decode(StoreManifest.self, from: Data(contentsOf: manifestURL(root)))
        #expect(published.collections.isEmpty)
        #expect(published.artifacts.count == 1)
        #expect(published.artifacts[0].retentionIDs.isEmpty)
        #expect(FileManager.default.fileExists(atPath: local.path))
        #expect(await store.downloads(account: account).isEmpty)
        writer.allowWrites()
        // The real release/collector path finishes the already committed removal.
        try await store.releasePlaybackLease(UUID())
        #expect(!FileManager.default.fileExists(atPath: local.path))
        #expect(await store.manifest.artifacts.isEmpty)
    }

    @Test func equalCaptureIDsRemainAccountIsolatedAndQueuesUntouched() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root)
        let a = track(); let b = track(account: "fixture-bob", key: "B")
        let queueA = QueueSnapshot(entries: [QueueEntry(track: a)], position: 1)
        let queueB = QueueSnapshot(entries: [QueueEntry(track: b)], position: 2)
        try await store.saveQueue(queueA, account: account)
        try await store.saveQueue(queueB, account: "fixture-bob")
        let occurrenceID = UUID(); let sourceID = UUID()
        _ = try await store.saveDownloadedPlaylistSnapshot(collectionID: "same", account: account, title: "Alice",
            origin: .localPlaylist(account: account, id: sourceID), occurrences: [.init(id: occurrenceID, track: a)])
        _ = try await store.saveDownloadedPlaylistSnapshot(collectionID: "same", account: "fixture-bob", title: "Bob",
            origin: .localPlaylist(account: "fixture-bob", id: sourceID), occurrences: [.init(id: occurrenceID, track: b)])
        #expect(try await store.downloadedPlaylistSnapshots(account: account).first?.occurrences.map(\.track) == [a])
        #expect(try await store.downloadedPlaylistSnapshots(account: "fixture-bob").first?.occurrences.map(\.track) == [b])
        try await store.removeRetention("same", account: account)
        let reopened = try LibraryStore(root: root)
        #expect(try await reopened.downloadedPlaylistSnapshots(account: account).isEmpty)
        #expect(try await reopened.downloadedPlaylistSnapshots(account: "fixture-bob").first?.occurrences.map(\.track) == [b])
        #expect(await reopened.queue(account: account) == queueA)
        #expect(await reopened.queue(account: "fixture-bob") == queueB)
    }

    /// Verified existing-original reuse must never enter acquisition or metadata inspection.
    private func reuseOriginal(store: LibraryStore, track: Track, retentionID: String) async throws -> OfflineTrack {
        let request = AuthorizedRequest(url: try #require(URL(string: "https://fixture.invalid\(track.parts[0].path)")), headers: [:])
        return try await store.downloadOriginal(track: track, part: track.parts[0], request: request, retentionID: retentionID,
            transfer: { _, _, _, _ in
                Issue.record("Verified original reuse unexpectedly entered transfer")
                throw LibraryStoreError.transferFailed
            }, metadataInspector: { _ in
                Issue.record("Verified original reuse unexpectedly entered metadata inspection")
                throw LibraryStoreError.unplayable
            })
    }
}

/// Thread-safe failure injection around the unchanged manifest-writer seam; no Store authority is forked.
private final class DownloadedPlaylistManifestWriter: Sendable {
    private struct State { var attempts = 0; var successfulWritesBeforeFailure: Int? }
    private let state = Mutex(State())
    var attempts: Int { state.withLock { $0.attempts } }
    func fail(afterSuccessfulWrites count: Int) { state.withLock { $0.successfulWritesBeforeFailure = count } }
    func allowWrites() { state.withLock { $0.successfulWritesBeforeFailure = nil } }
    func write(_ data: Data, to url: URL) throws {
        let reject = state.withLock { value in
            value.attempts += 1
            guard let remaining = value.successfulWritesBeforeFailure else { return false }
            guard remaining > 0 else { return true }
            value.successfulWritesBeforeFailure = remaining - 1
            return false
        }
        guard !reject else { throw LibraryStoreError.invalidManifest }
        try data.write(to: url, options: .atomic)
    }
}
