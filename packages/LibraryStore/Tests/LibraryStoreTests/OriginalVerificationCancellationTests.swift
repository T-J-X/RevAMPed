#if DEBUG
import Foundation
import RevAMPedDomain
import Testing
@testable import LibraryStore

// All inputs are synthetic silence. The observer reports only bytes read on
// this task. A synchronous callback stops a precise chunk without a timer.
private final class OriginalReadMeter: Sendable {
    let lengths = StoreStateLock(initialState: [Int]())
    var sizes: [Int] { lengths.withLock { $0 } }
    var total: Int { sizes.reduce(0, +) }

    func observe(_ size: Int) { lengths.withLock { $0.append(size) } }
    func cancel(_ size: Int) {
        observe(size)
        withUnsafeCurrentTask { $0?.cancel() }
    }
}

private struct VerificationFixture: Sendable {
    static let chunk = 1_048_576
    static let length = 2 * chunk + 80
    static let account = "listener"
    let root: URL
    let store: LibraryStore
    let item: OfflineTrack
    let url: URL
    let saved: DownloadedPlaylistSnapshot
    let device: LocalMusicID

    static func silentFile(_ file: URL, length: Int) throws {
        var bytes = Data()
        func text(_ word: String) { bytes.append(contentsOf: word.utf8) }
        func put<T: FixedWidthInteger>(_ value: T) {
            var number = value.littleEndian
            withUnsafeBytes(of: &number) { bytes.append(contentsOf: $0) }
        }
        text("RIFF"); put(UInt32(length - 8)); text("WAVEfmt "); put(UInt32(16))
        put(UInt16(1)); put(UInt16(1)); put(UInt32(44_100)); put(UInt32(88_200))
        put(UInt16(2)); put(UInt16(16)); text("data"); put(UInt32(length - 44))
        bytes.append(Data(repeating: 0, count: length - bytes.count))
        try bytes.write(to: file)
    }

    static func save(_ store: LibraryStore, file: URL, key: String, length: Int) async throws -> OfflineTrack {
        try silentFile(file, length: length)
        let part = MediaPart(id: key, path: "/library/parts/\(key)/silent.wav", size: Int64(length))
        let track = Track(id: .init(account: account, server: "fixture", library: "sounds", key: key),
                          title: "Silence", artist: "Fixture", album: "Tests", parts: [part])
        return try await store.importOriginalFile(file, track: track, part: part, retentionID: "fixture",
            metadataInspector: { _ in AudioQuality(codec: "pcm", sampleRate: 44_100, channels: 1) })
    }

    static func make() async throws -> Self {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            let store = try LibraryStore(root: root)
            let file = root.appendingPathComponent("input.wav")
            let original = try await save(store, file: file, key: "1", length: length)
            let deviceLibrary = try await store.deviceLibrary()
            let batch = try await store.importLocalMusic([file], into: deviceLibrary, batchID: UUID(),
                                                        policy: .init(minimumFreeBytes: 0))
            let device = try #require(batch.outcomes.first?.recordingID)
            try await store.saveDownloadedPlaylistSnapshot(collectionID: "fixture-list", account: account,
                title: "Test", occurrences: [.init(track: original.track), .init(track: original.track)])
            let snapshots = try await store.downloadedPlaylistSnapshots(account: account)
            let saved = try #require(snapshots.first)
            let url = try #require(try await store.localURL(for: original.id))
            return .init(root: root, store: store, item: original, url: url, saved: saved, device: device)
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
    func touch(_ offset: Int, url other: URL? = nil) throws {
        let date = Date(timeIntervalSince1970: 1_600_000_000 + Double(offset))
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: (other ?? url).path)
    }
}

@Suite("Interruptible saved original verification")
struct OriginalVerificationCancellationTests {
    private typealias Fixture = VerificationFixture

    private enum Read: String, CaseIterable, Sendable {
        case selected, mediaID, track, file, device, receiver, deviceReceiver
        case listing, playlists, start, repeated

        func run(_ f: Fixture, remote: ReceiverOriginalSelection, device: ReceiverOriginalSelection) async throws {
            let store = f.store
            switch self {
            case .selected: try await store.verifyOriginal(f.item.track, expectedArtifactID: f.item.artifactID)
            case .mediaID:
                if let pin = try await store.acquirePlaybackLease(for: f.item.id) { try await store.releasePlaybackLease(pin.id) }
            case .track:
                if let pin = try await store.acquireOriginalPlaybackLease(matching: f.item.track) {
                    try await store.releasePlaybackLease(pin.id)
                }
            case .file: _ = try await store.localURL(for: f.item.id)
            case .device:
                if let pin = try await store.acquireLocalOriginalPlaybackLease(for: f.device, in: f.device.libraryID) {
                    try await store.releasePlaybackLease(pin.id)
                }
            case .receiver, .deviceReceiver:
                let selection = self == .receiver ? remote : device
                if let receipt = try await store.acquireReceiverDeliveryLease(for: selection) {
                    _ = try await store.releaseReceiverDeliveryLease(receipt)
                }
            case .listing: _ = try await store.downloadsSnapshot(account: Fixture.account)
            case .playlists: _ = try await store.downloadedPlaylistSnapshots(account: Fixture.account)
            case .start: _ = try await store.verifiedDownloadedPlaylist(f.saved, account: Fixture.account)
            case .repeated:
                _ = try await store.verifiedDownloadedPlaylist(f.saved, account: Fixture.account,
                                                               startingAt: f.saved.occurrences.last?.id)
            }
        }
    }

    @Test(arguments: [true, false])
    func cancellationStopsBeforeAPinAndPreservesEveryOtherOwner(beforeRead: Bool) async throws {
        let f = try await Fixture.make(); defer { f.clean() }
        let store = f.store
        let held = try #require(try await store.acquireOriginalPlaybackLease(matching: f.item.track))
        let local = try #require(try await store.acquireLocalOriginalPlaybackLease(for: f.device, in: f.device.libraryID))
        let originalPins = await store.leases
        let remote = try #require(try await store.receiverOriginalSelection(for: f.item.id, part: f.item.track.parts[0]))
        let device = ReceiverOriginalSelection.device(recording: f.device, expectedContent: local.content)
        let snapshot = try Data(contentsOf: f.root.appendingPathComponent("library-v1.json"))
        for (index, route) in Read.allCases.enumerated() {
            try f.touch(index)
            let meter = OriginalReadMeter()
            let task = Task {
                if beforeRead { withUnsafeCurrentTask { $0?.cancel() } }
                try await LibraryStore.$didReadOriginalChunk.withValue({ size in meter.cancel(size) }) {
                    try await route.run(f, remote: remote, device: device)
                }
            }
            if route == .receiver || route == .deviceReceiver {
                await #expect(throws: CancellationError.self) { try await task.value }
            } else {
                await #expect(throws: MusicError.cancelled) { try await task.value }
            }
            #expect(meter.sizes == (beforeRead ? [] : [Fixture.chunk]), "Unexpected reads for \(route.rawValue)")
            #expect(await store.leases == originalPins)
            #expect(await store.receiverDeliveryReferences.isEmpty)
            // A cancelled metadata refresh cannot make the next listing a stat-only hit.
            let retry = OriginalReadMeter()
            let fresh = try await LibraryStore.$didReadOriginalChunk.withValue({ size in retry.observe(size) }) {
                try await store.downloadsSnapshot(account: Fixture.account)
            }
            #expect(fresh.offlineTracks == [f.item])
            #expect(retry.total == Fixture.length)
        }
        #expect(try Data(contentsOf: f.root.appendingPathComponent("library-v1.json")) == snapshot)
        try await store.releasePlaybackLease(held.id)
        try await store.releasePlaybackLease(local.id)
        #expect(await store.leases.isEmpty)
    }

    @Test func cancellationNeverPublishesADamagedFileOrAnEmptyListing() async throws {
        let f = try await Fixture.make(); defer { f.clean() }
        let handle = try FileHandle(forWritingTo: f.url)
        try handle.seek(toOffset: UInt64(Fixture.length - 1))
        try handle.write(contentsOf: Data([1]))
        try handle.close()
        try f.touch(40)
        let meter = OriginalReadMeter()
        let interrupted = Task {
            try await LibraryStore.$didReadOriginalChunk.withValue({ size in meter.cancel(size) }) {
                try await f.store.downloadsSnapshot(account: Fixture.account)
            }
        }
        await #expect(throws: MusicError.cancelled) { try await interrupted.value }
        #expect(meter.sizes == [Fixture.chunk])
        let retry = OriginalReadMeter()
        let confirmed = try await LibraryStore.$didReadOriginalChunk.withValue({ size in retry.observe(size) }) {
            try await f.store.downloadsSnapshot(account: Fixture.account)
        }
        #expect(retry.total == Fixture.length && confirmed.offlineTracks.isEmpty)
        await #expect(throws: LibraryStoreError.corruptFile) {
            try await f.store.acquireOriginalPlaybackLease(matching: f.item.track)
        }
        #expect(await f.store.leases.isEmpty)
    }

    @Test(arguments: [false, true])
    func selectedOriginalIsReadOnceAfterOtherChangedFiles(changeDuringScan: Bool) async throws {
        let f = try await Fixture.make(); defer { f.clean() }
        let other = try await Fixture.save(f.store, file: f.root.appendingPathComponent("other.wav"),
                                           key: "2", length: 4096)
        let secondURL = try #require(try await f.store.localURL(for: other.id))
        let rows = [f.item.track, other.track, f.item.track].map { DownloadedPlaylistOccurrence(track: $0) }
        try await f.store.saveDownloadedPlaylistSnapshot(collectionID: "pair", account: Fixture.account,
            title: "Pairs", occurrences: rows)
        let snapshots = try await f.store.downloadedPlaylistSnapshots(account: Fixture.account)
        let shown = try #require(snapshots.first { $0.id == "pair" })
        try f.touch(77)
        try f.touch(78, url: secondURL)
        let meter = OriginalReadMeter()
        let changed = StoreStateLock(initialState: false)
        let observe: @Sendable (Int) -> Void = { size in
            meter.observe(size)
            guard changeDuringScan, size == 4096 else { return }
            do {
                // Replace the last byte of the selected file while the other file
                // is being inspected. Keep its byte count and touched date.
                let handle = try FileHandle(forWritingTo: f.url)
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64(Fixture.length - 1))
                try handle.write(contentsOf: Data([1]))
                try f.touch(77)
                changed.withLock { $0 = true }
            } catch {
                Issue.record("Could not change the synthetic original during verification")
            }
        }
        do {
            let tracks = try await LibraryStore.$didReadOriginalChunk.withValue(observe) {
                try await f.store.verifiedDownloadedPlaylist(shown, account: Fixture.account, startingAt: rows[2].id)
            }
            #expect(!changeDuringScan)
            #expect(tracks == rows.map(\.track))
        } catch LibraryStoreError.missingOccurrence, LibraryStoreError.corruptFile {
            #expect(changeDuringScan)
        }
        #expect(changed.withLock { $0 } == changeDuringScan)
        #expect(meter.sizes.first == 4096)
        #expect(meter.total == Fixture.length + 4096)
        if changeDuringScan {
            await #expect(throws: LibraryStoreError.corruptFile) {
                try await f.store.acquireOriginalPlaybackLease(matching: f.item.track)
            }
        } else {
            // A cached listing is still insufficient to start playback.
            let again = OriginalReadMeter()
            let selected = try await LibraryStore.$didReadOriginalChunk.withValue({ size in again.observe(size) }) {
                try await f.store.verifiedDownloadedPlaylist(shown, account: Fixture.account,
                                                            selectedOccurrenceIDs: [rows[2].id])
            }
            #expect(selected == [f.item.track])
            #expect(again.total == Fixture.length)
        }
        #expect(await f.store.leases.isEmpty)
    }

    @Test func nonthrowingInventoryAndExistingReleaseCompleteAfterCancellation() async throws {
        let f = try await Fixture.make(); defer { f.clean() }
        let held = try #require(try await f.store.acquireOriginalPlaybackLease(matching: f.item.track))
        try f.touch(50)
        let meter = OriginalReadMeter()
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await LibraryStore.$didReadOriginalChunk.withValue({ size in meter.observe(size) }) {
                await f.store.downloads(account: Fixture.account)
            }
        }
        #expect(await cancelled.value == [f.item])
        #expect(meter.total == Fixture.length)
        let release = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await f.store.releasePlaybackLease(held.id)
        }
        try await release.value
        #expect(await f.store.leases.isEmpty)
    }
}
#endif
