import Foundation
import RevAMPedDomain
import Testing
@testable import LibraryStore

struct LibraryStoreTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-store-test-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func track(account: String = "alice", key: String = "1", size: Int64? = nil) -> Track {
        Track(id: .init(account: account, server: "server", library: "music", key: key), title: "Fixture", artist: "Test", album: "Album",
              parts: [.init(id: "part-\(key)", path: "/library/parts/\(key)/fixture.wav", size: size)])
    }
    private func wave(at directory: URL) throws -> URL {
        var data = Data()
        func text(_ value: String) { data.append(contentsOf: value.utf8) }
        func little<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian; withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        let samples: UInt32 = 4_410
        text("RIFF"); little(UInt32(36) + samples * 2); text("WAVEfmt "); little(UInt32(16))
        little(UInt16(1)); little(UInt16(1)); little(UInt32(44_100)); little(UInt32(88_200)); little(UInt16(2)); little(UInt16(16))
        text("data"); little(samples * 2)
        for index in 0..<samples { little(Int16(sin(Double(index) * 2 * .pi * 440 / 44_100) * 4_000)) }
        let url = directory.appendingPathComponent("fixture.wav"); try data.write(to: url); return url
    }

    @Test func catalogAndDuplicateQueueSurviveRestartWithoutCrossAccountAccess() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root)
        let song = track(); let first = QueueEntry(track: song); let second = QueueEntry(track: song)
        try await store.saveCatalog([song], account: "alice", server: "server", library: "music")
        let snapshot = QueueSnapshot(entries: [first, second], currentID: second.id, position: 4.5)
        try await store.saveQueue(snapshot, account: "alice")
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.queue(account: "alice") == snapshot)
        #expect(await reopened.queue(account: "bob").entries.isEmpty)
        #expect(await reopened.catalog(account: "bob", server: "server", library: "music").isEmpty)
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await reopened.saveCatalog([song], account: "bob", server: "server", library: "music")
        }
    }

    @Test func byteDistinctOwnerCannotReplaceQueueCatalogOrPlaylistRows() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = "Caf\u{e9}", other = "Cafe\u{301}"
        let store = try LibraryStore(root: root)
        let song = track(account: owner)
        let foreign = track(account: other, key: "other")
        let queue = QueueSnapshot(entries: [QueueEntry(track: song)])
        let index = MusicPlaylist(id: .init(account: owner, server: "server", library: "music", key: "list"),
                                  title: "Index", entries: [.init(id: "row", track: song)], totalCount: 1)
        try await store.saveCatalog([song], account: owner, server: "server", library: "music")
        try await store.saveQueue(queue, account: owner)
        try await store.saveRemotePlaylists([index], account: owner, server: "server", library: "music")
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await store.saveCatalog([foreign], account: owner, server: "server", library: "music")
        }
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await store.saveQueue(.init(entries: [QueueEntry(track: foreign)]), account: owner)
        }
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await store.saveRemotePlaylists([index], account: other, server: "server", library: "music")
        }
        let mixed = MusicPlaylist(id: index.id, title: "Mixed",
                                  entries: [.init(id: "row", track: foreign)], totalCount: 1)
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await store.saveRemotePlaylists([mixed], account: owner, server: "server", library: "music")
        }
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.queue(account: owner) == queue)
        #expect(await reopened.catalog(account: owner, server: "server", library: "music") == [song])
        #expect(await reopened.remotePlaylists(account: owner, server: "server", library: "music") == [index])
        #expect(await reopened.remotePlaylists(account: other, server: "server", library: "music").isEmpty)
    }

    @Test func verifiedOriginalRetainsSharedMembershipAndPlaybackLease() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(at: root); let song = track(size: Int64(try Data(contentsOf: source).count))
        let store = try LibraryStore(root: root)
        let downloaded = try await store.importOriginalFile(source, track: song, part: song.parts[0], retentionID: "album")
        #expect(downloaded.storedAudioQuality.sampleRate == 44_100)
        #expect(downloaded.storedAudioQuality.channels == 1)
        try await store.retain(trackID: song.id, retentionID: "trip")
        try await store.removeRetention("album", account: "alice")
        #expect(await store.downloads(account: "alice").count == 1)
        #expect(await store.retainedBytes(account: "alice") == downloaded.bytes)
        #expect(await store.downloads(account: "bob").isEmpty)
        let lease = try #require(await store.acquirePlaybackLease(for: song.id))
        try await store.removeRetention("trip", account: "alice")
        #expect(await store.downloads(account: "alice").isEmpty)
        #expect(FileManager.default.fileExists(atPath: lease.url.path))
        try await store.releasePlaybackLease(lease.id)
        #expect(!FileManager.default.fileExists(atPath: lease.url.path))
    }

    @Test func corruptionAndMissingFilesNeverAppearReady() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(at: root); let song = track()
        let store = try LibraryStore(root: root)
        _ = try await store.importOriginalFile(source, track: song, part: song.parts[0], retentionID: "manual")
        let url = try #require(await store.localURL(for: song.id))
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.downloads(account: "alice").count == 1)
        var changed = try Data(contentsOf: url); changed[changed.count - 1] ^= 1; try changed.write(to: url)
        #expect(await reopened.downloads(account: "alice").isEmpty)
        await #expect(throws: LibraryStoreError.corruptFile) { try await reopened.localURL(for: song.id) }
        try FileManager.default.removeItem(at: url)
        #expect(await reopened.downloads(account: "alice").isEmpty)
    }

    @Test func failedReplacementPreservesLastGoodCopy() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(at: root); let song = track()
        let store = try LibraryStore(root: root)
        let original = try await store.importOriginalFile(source, track: song, part: song.parts[0], retentionID: "manual")
        let damaged = root.appendingPathComponent("bad.wav"); try Data("not audio".utf8).write(to: damaged)
        await #expect(throws: LibraryStoreError.unplayable) {
            try await store.importOriginalFile(damaged, track: song, part: song.parts[0], retentionID: "manual")
        }
        #expect(await store.downloads(account: "alice").first?.artifactID == original.artifactID)
    }

    @Test func traversalAndCredentialPathsAreRejected() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root)
        for path in ["/library/../secret.wav", "/library/%2e%2e/secret.wav", "https://server/track?X-Plex-Token=secret", "/art?X-Plex-Token=secret"] {
            var song = track(); song.artworkPath = path
            await #expect(throws: LibraryStoreError.unsafeMetadata) {
                try await store.saveCatalog([song], account: "alice", server: "server", library: "music")
            }
        }
        let source = try wave(at: root); let song = track()
        _ = try await store.importOriginalFile(source, track: song, part: song.parts[0], retentionID: "manual")
        var manifest = await store.manifest
        let existing = try #require(manifest.artifacts.first)
        manifest.artifacts[0] = .init(item: existing.item, filename: "../fixture.wav", sha256: existing.sha256, sourcePartID: existing.sourcePartID,
                                     sourceSize: existing.sourceSize, sourcePath: existing.sourcePath, verifiedModificationDate: existing.verifiedModificationDate, retentionIDs: ["manual"])
        try await store.commit(manifest)
        #expect(await store.downloads(account: "alice").isEmpty)
        await #expect(throws: LibraryStoreError.corruptFile) { try await store.localURL(for: song.id) }
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test func corruptManifestIsPreservedAndInterruptedJobsRequireFreshRetry() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let manifestURL = root.appendingPathComponent("library-v1.json")
        let broken = Data("{broken".utf8); try broken.write(to: manifestURL)
        let store = try LibraryStore(root: root)
        #expect(await store.recoveryMessages.count == 1)
        let recovery = try #require(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix("recovery-") })
        #expect(try Data(contentsOf: recovery) == broken)
        var state = await store.manifest
        state.jobs.append(.init(id: UUID(), track: track(), retentionID: "manual", state: .downloading, bytesReceived: 500, expectedBytes: 1_000, createdAt: .now))
        try await store.commit(state)
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.downloadJobs(account: "alice").first?.state == .failed)
        #expect(await reopened.downloadJobs(account: "alice").first?.bytesReceived == 500)
    }

    @Test func playlistEditsKeepDuplicateOccurrenceAndUndoAcrossRestart() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root); let song = track(); let other = track(key: "2")
        let playlist = try await store.createLocalPlaylist(title: "Trip", account: "alice", tracks: [song, other, song])
        let ids = playlist.entries.map(\.id)
        let moved = try #require(await store.editLocalPlaylist(playlist.id, account: "alice", intent: .move([ids[2]], after: nil)))
        #expect(moved.entries.map(\.id) == [ids[2], ids[0], ids[1]])
        let reopened = try LibraryStore(root: root)
        try await reopened.undoLocalPlaylistEdit(playlist.id, account: "alice")
        #expect(await reopened.localPlaylists(account: "alice").first?.entries.map(\.id) == ids)
        _ = try await reopened.editLocalPlaylist(playlist.id, account: "alice", intent: .remove([ids[2]]))
        #expect(await reopened.localPlaylists(account: "alice").first?.entries.map(\.id) == Array(ids.prefix(2)))
        #expect(await reopened.localPlaylists(account: "bob").isEmpty)
        #expect(await reopened.playlistJournal(account: "alice").allSatisfy(\.isLocalOnly))
    }

    @Test func backupPreservesUnresolvedOccurrencesAndContainsNoMediaURLs() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root); let song = track()
        let playlist = try await store.createLocalPlaylist(title: "Duplicates", account: "alice", tracks: [song, song])
        let data = try await store.exportLocalPlaylist(playlist.id, account: "alice")
        #expect(!String(decoding: data, as: UTF8.self).contains("/library/parts"))
        let unresolved = try await store.previewPlaylistImport(data, account: "alice")
        #expect(unresolved.unresolved.count == 2)
        try await store.saveCatalog([song], account: "alice", server: "server", library: "music")
        let resolved = try await store.previewPlaylistImport(data, account: "alice")
        #expect(resolved.matched.map(\.id) == playlist.entries.map(\.id))
        #expect(resolved.unresolved.isEmpty)
    }

    @Test func localRulesTreatUnknownRatingAsUnknownAndEventsAreDeduplicated() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root); let unknown = track()
        var rated = track(key: "2"); rated.rating = Rating(halfStars: 8)
        try await store.saveCatalog([unknown, rated], account: "alice", server: "server", library: "music")
        let collection = SmartCollection(account: "alice", title: "Rated", rules: [.minimumRating(6)])
        #expect(await store.evaluate(collection).map(\.id) == [rated.id])
        let event = ListeningEvent(id: UUID(), trackID: rated.id, listenedSeconds: 100)
        try await store.recordListening(event, account: "alice"); try await store.recordListening(event, account: "alice")
        #expect(await store.listeningEvents(account: "alice").count == 1)
        #expect(await store.listeningEvents(account: "bob").isEmpty)
    }

    @Test func replacementLeasesDoNotCaptureNewRetention() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(at: root); let song = track(); let store = try LibraryStore(root: root)
        _ = try await store.importOriginalFile(source, track: song, part: song.parts[0], retentionID: "manual")
        let oldLease = try #require(await store.acquirePlaybackLease(for: song.id))
        let replacement = try await store.importOriginalFile(source, track: song, part: song.parts[0], retentionID: "manual")
        try await store.retain(trackID: song.id, retentionID: "trip")
        try await store.removeRetention("manual", account: "alice")
        #expect(await store.downloads(account: "alice").map(\.artifactID) == [replacement.artifactID])
        #expect(FileManager.default.fileExists(atPath: oldLease.url.path))
        try await store.releasePlaybackLease(oldLease.id)
        #expect(!FileManager.default.fileExists(atPath: oldLease.url.path))
    }

    @Test func originalRequestCannotPointToUnrelatedOrInsecureEndpoint() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root); let song = track()
        for string in ["http://server/library/parts/1/fixture.wav", "https://server/transcode", "https://user:password@server/library/parts/1/fixture.wav"] {
            let url = try #require(URL(string: string))
            await #expect(throws: MusicError.unsafeURL) {
                try await store.downloadOriginal(track: song, part: song.parts[0], request: .init(url: url, headers: [:]), retentionID: "manual")
            }
        }
        let origin = try #require(URL(string: "https://server:32400/library/parts/1/fixture.wav"))
        #expect(!LibraryStore.sameOrigin(URL(string: "https://other:32400/library/parts/1/fixture.wav"), origin))
        #expect(!LibraryStore.sameOrigin(URL(string: "http://server:32400/library/parts/1/fixture.wav"), origin))
        #expect(!LibraryStore.sameOrigin(URL(string: "https://server/library/parts/1/fixture.wav"), origin))
        #expect(await store.downloadJobs(account: "alice").isEmpty)
    }

    @Test func managedMediaDirectoryCannotEscapeThroughSymlink() throws {
        let root = try directory(); let external = try directory()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: external) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Media"), withDestinationURL: external)
        #expect(throws: LibraryStoreError.invalidManifest) { try LibraryStore(root: root) }
    }

    @Test func collectionReplacementReleasesOnlyRemovedMemberships() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(at: root); let first = track(); let second = track(key: "2")
        let store = try LibraryStore(root: root)
        _ = try await store.importOriginalFile(source, track: first, part: first.parts[0], retentionID: "collection")
        _ = try await store.importOriginalFile(source, track: second, part: second.parts[0], retentionID: "collection")
        try await store.saveDownloadCollection(.init(id: "collection", account: "alice", title: "Trip", kind: .playlist, tracks: [first, second]))
        try await store.saveDownloadCollection(.init(id: "collection", account: "alice", title: "Trip", kind: .playlist, tracks: [second]))
        #expect(await store.downloads(account: "alice").map(\.id) == [second.id])
        #expect(try await store.localURL(for: first.id) == nil)
    }

    @Test func remotePlaylistIndexSurvivesDisconnectedRestart() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let song = track(); let store = try LibraryStore(root: root)
        let playlist = MusicPlaylist(id: .init(account: "alice", server: "server", library: "music", key: "playlist"), title: "Remote", entries: [.init(id: "a", track: song), .init(id: "b", track: song)], totalCount: 2)
        try await store.saveRemotePlaylists([playlist], account: "alice", server: "server", library: "music")
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.remotePlaylists(account: "alice", server: "server", library: "music") == [playlist])
        #expect(await reopened.remotePlaylists(account: "bob", server: "server", library: "music").isEmpty)
    }
}
