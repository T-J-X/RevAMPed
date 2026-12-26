import Foundation
import os
import RevAMPedDomain
import Testing
@testable import LibraryStore

private final class ExpectedOriginalWriter: Sendable {
    struct State: Sendable {
        var rejectWrites = false
        var attempted: [Data] = []
        var accepted: [Data] = []
    }

    let state = OSAllocatedUnfairLock(initialState: State())

    func write(_ data: Data, to url: URL) throws {
        let reject = state.withLock { value in
            value.attempted.append(data)
            return value.rejectWrites
        }
        if reject { throw LibraryStoreError.invalidManifest }
        try data.write(to: url, options: .atomic)
        state.withLock { $0.accepted.append(data) }
    }
}

private struct ExpectedOriginalCheckpoint: Sendable {
    let manifest: StoreManifest
    let manifestBytes: Data
    let media: [String: Data]
    let attemptedWrites: Int
    let acceptedWrites: Int
}

private struct ExpectedOriginalFixture: Sendable {
    let root: URL
    let store: LibraryStore
    let writer: ExpectedOriginalWriter
    let track: Track
    let bytes: Data

    var manifestURL: URL { root.appendingPathComponent("library-v1.json") }
    var mediaDirectory: URL { root.appendingPathComponent("Media", isDirectory: true) }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RevAMPed-expected-original-\(UUID())", isDirectory: true)
        writer = ExpectedOriginalWriter()
        let writer = self.writer
        store = try LibraryStore(root: root, manifestWriter: { try writer.write($0, to: $1) })
        bytes = Data((0..<512).map { UInt8($0 % 251) })
        track = Track(id: .init(account: "fixture-person", server: "fixture-server", library: "music", key: "song"),
            title: "Synthetic Original", artist: "Fixture", album: "Fixture Album", duration: 123,
            discNumber: 1, trackNumber: 2, genres: ["Fixture"],
            parts: [.init(id: "original", path: "/library/parts/fixture/original.bin", size: 512)])
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func importSynthetic(_ data: Data, retentionID: String) async throws -> OfflineTrack {
        let source = root.appendingPathComponent("source-\(UUID()).bin")
        try data.write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        return try await store.importOriginalFile(source, track: track, part: track.parts[0],
            retentionID: retentionID, metadataInspector: { _ in AudioQuality() })
    }

    func seed() async throws -> OfflineTrack {
        let original = try await importSynthetic(bytes, retentionID: "old")
        let other = Track(id: .init(account: track.id.account, server: track.id.server,
            library: track.id.library, key: "other"), title: "Other", artist: "Fixture", album: "Fixture")
        let entries = [QueueEntry(track: track, playbackPolicy: .downloadedOnly),
            QueueEntry(track: track), QueueEntry(track: other)]
        try await store.saveQueue(.init(entries: entries, currentID: entries[1].id, position: 23.75),
            account: track.id.account)
        var next = await store.manifest
        next.jobs = [
            .init(id: UUID(), track: track, retentionID: "old", state: .ready,
                bytesReceived: original.bytes, expectedBytes: original.bytes,
                createdAt: Date(timeIntervalSinceReferenceDate: 100),
                completedArtifactID: original.artifactID, completionKind: .downloaded),
            .init(id: UUID(), track: other, retentionID: "unrelated", state: .failed,
                bytesReceived: 17, expectedBytes: 512, message: "Fixture failure",
                createdAt: Date(timeIntervalSinceReferenceDate: 200))
        ]
        try await store.commit(next)
        return original
    }

    func mediaContents() throws -> [String: Data] {
        let files = try FileManager.default.contentsOfDirectory(at: mediaDirectory, includingPropertiesForKeys: nil)
        return try Dictionary(uniqueKeysWithValues: files.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }

    func checkpoint() async throws -> ExpectedOriginalCheckpoint {
        let writes = writer.state.withLock { ($0.attempted.count, $0.accepted.count) }
        return ExpectedOriginalCheckpoint(manifest: await store.manifest,
            manifestBytes: try Data(contentsOf: manifestURL), media: try mediaContents(),
            attemptedWrites: writes.0, acceptedWrites: writes.1)
    }
}

@Suite("Retention of the exact protected Original")
struct ExpectedOriginalRetentionTests {
    private func expectJobs(_ actual: [DownloadJob], match expected: [DownloadJob]) {
        #expect(actual.map(\.id) == expected.map(\.id))
        #expect(actual.map(\.track) == expected.map(\.track))
        #expect(actual.map(\.retentionID) == expected.map(\.retentionID))
        #expect(actual.map(\.state) == expected.map(\.state))
        #expect(actual.map(\.bytesReceived) == expected.map(\.bytesReceived))
        #expect(actual.map(\.expectedBytes) == expected.map(\.expectedBytes))
        #expect(actual.map(\.message) == expected.map(\.message))
        #expect(actual.map(\.createdAt) == expected.map(\.createdAt))
        #expect(actual.map(\.completedArtifactID) == expected.map(\.completedArtifactID))
        #expect(actual.map(\.completionKind) == expected.map(\.completionKind))
    }

    private func expectCoreState(_ actual: StoreManifest, match expected: StoreManifest) {
        #expect(actual.version == expected.version)
        #expect(actual.queues == expected.queues)
        #expect(actual.artifacts.map(\.item) == expected.artifacts.map(\.item))
        #expect(actual.artifacts.map(\.filename) == expected.artifacts.map(\.filename))
        #expect(actual.artifacts.map(\.sha256) == expected.artifacts.map(\.sha256))
        #expect(actual.artifacts.map(\.sourcePartID) == expected.artifacts.map(\.sourcePartID))
        #expect(actual.artifacts.map(\.sourceSize) == expected.artifacts.map(\.sourceSize))
        #expect(actual.artifacts.map(\.sourcePath) == expected.artifacts.map(\.sourcePath))
        #expect(actual.artifacts.map(\.verifiedModificationDate) == expected.artifacts.map(\.verifiedModificationDate))
        #expect(actual.artifacts.map(\.retentionIDs) == expected.artifacts.map(\.retentionIDs))
        expectJobs(actual.jobs, match: expected.jobs)
    }

    private func expectPreserved(_ fixture: ExpectedOriginalFixture, before: ExpectedOriginalCheckpoint,
                                 additionalAttempts: Int = 0) async throws -> LibraryStore {
        #expect(try Data(contentsOf: fixture.manifestURL) == before.manifestBytes)
        #expect(try fixture.mediaContents() == before.media)
        let writes = fixture.writer.state.withLock { ($0.attempted.count, $0.accepted.count) }
        #expect(writes.0 == before.attemptedWrites + additionalAttempts)
        #expect(writes.1 == before.acceptedWrites)
        expectCoreState(await fixture.store.manifest, match: before.manifest)
        let cold = try LibraryStore(root: fixture.root)
        #expect(await cold.recoveryMessages.isEmpty)
        expectCoreState(await cold.manifest, match: before.manifest)
        let coldQueue = await cold.queue(account: fixture.track.id.account)
        let currentQueue = await fixture.store.queue(account: fixture.track.id.account)
        #expect(coldQueue == currentQueue)
        #expect(try fixture.mediaContents() == before.media)
        return cold
    }

    @Test func exactOriginalAddsOneDurableReasonWithoutAnotherPhysicalFileOrJob() async throws {
        let fixture = try ExpectedOriginalFixture(); defer { fixture.remove() }
        let original = try await fixture.seed()
        let before = try await fixture.checkpoint()
        try #require(before.media.count == 1)
        try await fixture.store.retain(original: original, retentionID: "trip")
        let writes = fixture.writer.state.withLock { ($0.attempted.count, $0.accepted) }
        #expect(writes.0 == before.attemptedWrites + 1 && writes.1.count == before.acceptedWrites + 1)
        var expected = before.manifest
        expected.artifacts[0].retentionIDs.insert("trip")
        expectCoreState(await fixture.store.manifest, match: expected)
        let committed = try JSONDecoder().decode(StoreManifest.self, from: #require(writes.1.last))
        expectCoreState(committed, match: expected)
        #expect(try fixture.mediaContents() == before.media)
        #expect(await fixture.store.downloads(account: fixture.track.id.account) == [original])
        #expect(await fixture.store.retainedBytes(account: fixture.track.id.account) == original.bytes)

        try await fixture.store.removeRetention("old", account: fixture.track.id.account)
        expected.artifacts[0].retentionIDs = ["trip"]
        expectCoreState(await fixture.store.manifest, match: expected)
        let cold = try LibraryStore(root: fixture.root)
        #expect(await cold.recoveryMessages.isEmpty)
        expectCoreState(await cold.manifest, match: expected)
        #expect(await cold.downloads(account: fixture.track.id.account) == [original])
        #expect(await cold.retainedBytes(account: fixture.track.id.account) == original.bytes)
        let url = try #require(await cold.localURL(for: fixture.track.id))
        #expect(try Data(contentsOf: url) == fixture.bytes)
        #expect(try fixture.mediaContents() == before.media)
        try await cold.removeRetention("trip", account: fixture.track.id.account)
        #expect(await cold.downloads(account: fixture.track.id.account).isEmpty)
        #expect(try fixture.mediaContents().isEmpty)
        #expect(await cold.queue(account: fixture.track.id.account) ==
            before.manifest.queues[LibraryStore.scopeKey([fixture.track.id.account])])
        expectJobs(await cold.downloadJobs(account: fixture.track.id.account), match: before.manifest.jobs)
    }

    @Test(arguments: ["artifact", "track", "title", "partID", "partPath", "partSize", "bytes", "storedQuality", "addedAt", "emptyRetention"])
    func mismatchedCaptureRejectsBeforeAnyWrite(change: String) async throws {
        let fixture = try ExpectedOriginalFixture(); defer { fixture.remove() }
        let original = try await fixture.seed()
        var artifactID = original.artifactID
        var track = original.track
        var bytes = original.bytes
        var storedQuality = original.storedAudioQuality
        var addedAt = original.addedAt
        switch change {
        case "artifact": artifactID = UUID()
        case "track":
            track = Track(id: .init(account: "other-person", server: track.id.server,
                library: track.id.library, key: track.id.key), title: track.title,
                artist: track.artist, album: track.album, parts: track.parts)
        case "title": track.title += " changed"
        case "partID":
            let part = track.parts[0]
            track.parts = [.init(id: "another-original", path: part.path, size: part.size, quality: part.quality)]
        case "partPath":
            let part = track.parts[0]
            track.parts = [.init(id: part.id, path: "/library/parts/fixture/another.bin", size: part.size, quality: part.quality)]
        case "partSize":
            let part = track.parts[0]
            track.parts = [.init(id: part.id, path: part.path, size: original.bytes + 1, quality: part.quality)]
        case "bytes": bytes += 1
        case "storedQuality": storedQuality.channels = 2
        case "addedAt": addedAt = addedAt.addingTimeInterval(1)
        default: break
        }
        let capture = OfflineTrack(artifactID: artifactID, track: track, bytes: bytes, quality: original.quality,
            storedAudioQuality: storedQuality, addedAt: addedAt)
        let before = try await fixture.checkpoint()
        await #expect(throws: LibraryStoreError.corruptFile) {
            try await fixture.store.retain(original: capture, retentionID: change == "emptyRetention" ? "" : "trip")
        }
        let cold = try await expectPreserved(fixture, before: before)
        #expect(await cold.downloads(account: fixture.track.id.account) == [original])
        let url = try #require(await cold.localURL(for: fixture.track.id))
        #expect(try Data(contentsOf: url) == fixture.bytes)
    }

    @Test(arguments: [false, true])
    func staleCaptureCannotRetainSameTrackReplacement(holdOldLease: Bool) async throws {
        let fixture = try ExpectedOriginalFixture(); defer { fixture.remove() }
        let captured = try await fixture.seed()
        var oldLease: (id: UUID, url: URL)?
        if holdOldLease {
            let acquiredLease: (id: UUID, url: URL)? = try await fixture.store.acquirePlaybackLease(for: fixture.track.id)
            let requiredLease: (id: UUID, url: URL) = try #require(acquiredLease)
            oldLease = requiredLease
        }
        var replacementBytes = fixture.bytes
        replacementBytes[17] ^= 1
        let replacement = try await fixture.importSynthetic(replacementBytes, retentionID: "replacement")
        try #require(replacement.artifactID != captured.artifactID && replacement.track == captured.track)
        let before = try await fixture.checkpoint()
        #expect(before.media.count == (holdOldLease ? 2 : 1))
        await #expect(throws: LibraryStoreError.corruptFile) {
            try await fixture.store.retain(original: captured, retentionID: "trip")
        }
        let cold = try await expectPreserved(fixture, before: before)
        #expect(await cold.downloads(account: fixture.track.id.account) == [replacement])
        let current = try #require(await cold.manifest.artifacts.first { $0.item.artifactID == replacement.artifactID })
        #expect(current.retentionIDs == ["old", "replacement"])
        let url = try #require(await cold.localURL(for: fixture.track.id))
        #expect(try Data(contentsOf: url) == replacementBytes)
        if let oldLease {
            #expect(try Data(contentsOf: oldLease.url) == fixture.bytes)
            try await fixture.store.releasePlaybackLease(oldLease.id)
            #expect(!FileManager.default.fileExists(atPath: oldLease.url.path))
            #expect(try Data(contentsOf: url) == replacementBytes)
        }
    }

    @Test func playbackLeaseAloneCannotReviveRemovedOriginal() async throws {
        let fixture = try ExpectedOriginalFixture(); defer { fixture.remove() }
        let captured = try await fixture.seed()
        let lease = try #require(await fixture.store.acquirePlaybackLease(for: fixture.track.id))
        try await fixture.store.removeRetention("old", account: fixture.track.id.account)
        let before = try await fixture.checkpoint()
        try #require(before.manifest.artifacts.count == 1 && before.manifest.artifacts[0].retentionIDs.isEmpty)
        #expect(try Data(contentsOf: lease.url) == fixture.bytes)
        await #expect(throws: LibraryStoreError.corruptFile) {
            try await fixture.store.retain(original: captured, retentionID: "trip")
        }
        let cold = try await expectPreserved(fixture, before: before)
        #expect(await cold.downloads(account: fixture.track.id.account).isEmpty)
        #expect(try await cold.localURL(for: fixture.track.id) == nil)
        try await fixture.store.releasePlaybackLease(lease.id)
        #expect(!FileManager.default.fileExists(atPath: lease.url.path))
        #expect(try fixture.mediaContents().isEmpty)
        expectJobs(await fixture.store.downloadJobs(account: fixture.track.id.account), match: before.manifest.jobs)
    }

    @Test func cancelledCallerCannotAddRetentionOrChangeDurableState() async throws {
        let fixture = try ExpectedOriginalFixture(); defer { fixture.remove() }
        let captured = try await fixture.seed()
        let before = try await fixture.checkpoint()
        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await fixture.store.retain(original: captured, retentionID: "trip")
        }
        await #expect(throws: MusicError.cancelled) { try await caller.value }
        let cold = try await expectPreserved(fixture, before: before)
        let url = try #require(await cold.localURL(for: fixture.track.id))
        #expect(try Data(contentsOf: url) == fixture.bytes)
    }

    @Test func sameLengthCorruptionRejectsBeforeWriteAndPreservesRecordAndBytes() async throws {
        let fixture = try ExpectedOriginalFixture(); defer { fixture.remove() }
        let captured = try await fixture.seed()
        let url = try #require(await fixture.store.localURL(for: fixture.track.id))
        var corruptBytes = fixture.bytes
        corruptBytes[corruptBytes.count - 1] ^= 1
        try corruptBytes.write(to: url)
        let before = try await fixture.checkpoint()
        await #expect(throws: LibraryStoreError.corruptFile) {
            try await fixture.store.retain(original: captured, retentionID: "trip")
        }
        let cold = try await expectPreserved(fixture, before: before)
        #expect(try Data(contentsOf: url) == corruptBytes)
        await #expect(throws: LibraryStoreError.corruptFile) { try await cold.localURL(for: fixture.track.id) }
        #expect(await cold.downloads(account: fixture.track.id.account).isEmpty)
        try fixture.bytes.write(to: url)
        #expect(try await cold.localURL(for: fixture.track.id) == url)
        #expect(await cold.downloads(account: fixture.track.id.account) == [captured])
    }

    @Test func failedManifestWriterCannotPublishRetentionAndLaterExactRetryCanCommit() async throws {
        let fixture = try ExpectedOriginalFixture(); defer { fixture.remove() }
        let captured = try await fixture.seed()
        fixture.writer.state.withLock { $0.rejectWrites = true }
        let before = try await fixture.checkpoint()
        await #expect(throws: MusicError.storage("The local library could not be saved. Your previous saved state remains available.")) {
            try await fixture.store.retain(original: captured, retentionID: "trip")
        }
        let cold = try await expectPreserved(fixture, before: before, additionalAttempts: 1)
        let url = try #require(await cold.localURL(for: fixture.track.id))
        #expect(try Data(contentsOf: url) == fixture.bytes)
        fixture.writer.state.withLock { $0.rejectWrites = false }
        try await fixture.store.retain(original: captured, retentionID: "trip")
        var expected = before.manifest
        expected.artifacts[0].retentionIDs.insert("trip")
        expectCoreState(await fixture.store.manifest, match: expected)
        let saved = try JSONDecoder().decode(StoreManifest.self, from: Data(contentsOf: fixture.manifestURL))
        expectCoreState(saved, match: expected)
        #expect(try fixture.mediaContents() == before.media)
    }
}
