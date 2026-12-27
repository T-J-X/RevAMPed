#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import RevAMPedDomain
import Testing
@testable import LibraryStore

private actor ManagedDownloadMetadataGate {
    private var entered = false
    private var inspectedURL: URL?
    private var waiters: [CheckedContinuation<URL?, Never>] = []
    private var blocked: CheckedContinuation<Void, Never>?
    private var released = false

    func inspect(_ url: URL) async throws -> AudioQuality {
        do {
            let quality = try await LibraryStore.inspectManagedOriginalMetadata(url)
            entered = true; inspectedURL = url
            waiters.forEach { $0.resume(returning: url) }; waiters = []
            if !released { await withCheckedContinuation { blocked = $0 } }
            return quality
        } catch {
            entered = true
            waiters.forEach { $0.resume(returning: nil) }; waiters = []
            throw error
        }
    }
    func wait() async -> URL? {
        if entered { return inspectedURL }
        return await withCheckedContinuation { waiters.append($0) }
    }
    func release() { released = true; blocked?.resume(); blocked = nil }
}

struct ManagedDownloadOriginalTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-managed-download-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func waveData(frames: UInt32 = 4_410) -> Data {
        var data = Data()
        func text(_ value: String) { data.append(contentsOf: value.utf8) }
        func little<T: FixedWidthInteger>(_ value: T) { var value = value.littleEndian; withUnsafeBytes(of: &value) { data.append(contentsOf: $0) } }
        text("RIFF"); little(UInt32(36) + frames * 2); text("WAVEfmt "); little(UInt32(16))
        little(UInt16(1)); little(UInt16(1)); little(UInt32(44_100)); little(UInt32(88_200)); little(UInt16(2)); little(UInt16(16))
        text("data"); little(frames * 2)
        for index in 0..<frames { little(Int16(sin(Double(index) * 2 * .pi * 440 / 44_100) * 4_000)) }
        return data
    }
    private func wave(_ root: URL) throws -> URL {
        let url = root.appendingPathComponent("original.wav"); try waveData().write(to: url); return url
    }
    private func song(size: Int64? = nil) -> Track {
        .init(id: .init(account: "fixture-person", server: "fixture-server", library: "fixture-music", key: "1"),
              title: "Fixture", artist: "Fixture", album: "Fixture", parts: [.init(id: "part", path: "/library/parts/fixture/original.wav", size: size)])
    }
    @Test func publicNormalOriginalUsesActualCopiedBytesNativeFormatAndSharedLease() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(root); let original = try Data(contentsOf: source)
        let track = song(size: Int64(original.count)); let store = try LibraryStore(root: root)
        let item = try await store.importOriginalFile(source, track: track, part: track.parts[0], retentionID: "album")
        #expect(item.bytes == Int64(original.count) && item.storedAudioQuality.codec == "lpcm")
        #expect(item.storedAudioQuality.sampleRate == 44_100 && item.storedAudioQuality.bitDepth == 16 && item.storedAudioQuality.channels == 1)
        #expect(await store.downloads(account: "another-person").isEmpty)
        let lease = try #require(await store.acquirePlaybackLease(for: track.id))
        #expect(try Data(contentsOf: lease.url) == original)
        try await store.removeRetention("album", account: track.id.account)
        #expect(FileManager.default.fileExists(atPath: lease.url.path))
        try await store.releasePlaybackLease(lease.id)
        #expect(!FileManager.default.fileExists(atPath: lease.url.path))
        #expect(try Data(contentsOf: source) == original)
    }

    @Test(arguments: [false, true]) func copiedOriginalTamperedDuringAwaitedMetadataCannotReplaceLastProtectedOriginal(truncated: Bool) async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(root); let original = try Data(contentsOf: source)
        let track = song(); let store = try LibraryStore(root: root)
        let old = try await store.importOriginalFile(source, track: track, part: track.parts[0], retentionID: "album")
        let oldLease = try #require(await store.acquirePlaybackLease(for: track.id))
        let a = QueueEntry(track: track); let b = QueueEntry(track: track)
        let queue = QueueSnapshot(entries: [a, b], currentID: b.id, position: 0.02)
        try await store.saveQueue(queue, account: track.id.account)
        let saved = try Data(contentsOf: root.appendingPathComponent("library-v1.json"))
        let gate = ManagedDownloadMetadataGate()
        let task = Task { try await store.importOriginalFile(source, track: track, part: track.parts[0], retentionID: "album", metadataInspector: { try await gate.inspect($0) }) }
        let staged = try #require(await gate.wait())
        let handle = try FileHandle(forWritingTo: staged)
        if truncated { try handle.truncate(atOffset: 100) }
        else { try handle.seek(toOffset: UInt64(original.count - 1)); try handle.write(contentsOf: Data([original.last! ^ 1])) }
        try handle.close(); await gate.release()
        await #expect(throws: LibraryStoreError.corruptFile) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        #expect(await store.downloads(account: track.id.account).first?.artifactID == old.artifactID)
        #expect(await store.queue(account: track.id.account) == queue)
        #expect(try Data(contentsOf: root.appendingPathComponent("library-v1.json")) == saved)
        #expect(try Data(contentsOf: oldLease.url) == original && Data(contentsOf: source) == original)
        try await store.releasePlaybackLease(oldLease.id)
    }

    @Test func callerCancellationAfterMetadataDiscardsOnlyNewCopy() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(root); let original = try Data(contentsOf: source)
        let track = song(); let store = try LibraryStore(root: root)
        let old = try await store.importOriginalFile(source, track: track, part: track.parts[0], retentionID: "album")
        let gate = ManagedDownloadMetadataGate()
        let task = Task { try await store.importOriginalFile(source, track: track, part: track.parts[0], retentionID: "album", metadataInspector: { try await gate.inspect($0) }) }
        let staged = try #require(await gate.wait()); task.cancel(); await gate.release()
        await #expect(throws: MusicError.cancelled) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        #expect(await store.downloads(account: track.id.account).first?.artifactID == old.artifactID)
        #expect(try Data(contentsOf: source) == original)
    }

    @Test func retentionRemovalDuringMetadataDoesNotResurrectUserRemovedDownloads() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(root); let track = song(); let store = try LibraryStore(root: root)
        _ = try await store.importOriginalFile(source, track: track, part: track.parts[0], retentionID: "album")
        let lease = try #require(await store.acquirePlaybackLease(for: track.id))
        let gate = ManagedDownloadMetadataGate()
        let task = Task { try await store.importOriginalFile(source, track: track, part: track.parts[0], retentionID: "album", metadataInspector: { try await gate.inspect($0) }) }
        let staged = try #require(await gate.wait())
        try await store.removeRetention("album", account: track.id.account); await gate.release()
        await #expect(throws: MusicError.cancelled) { try await task.value }
        #expect(await store.downloads(account: track.id.account).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: staged.path) && FileManager.default.fileExists(atPath: lease.url.path))
        try await store.releasePlaybackLease(lease.id)
        #expect(!FileManager.default.fileExists(atPath: lease.url.path))
    }

    @Test func staleUnspecifiedSourceStatCannotReplaceActualCoordinatedCopyByteCount() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(root); let actual = waveData(frames: 441)
        let track = song(); let store = try LibraryStore(root: root)
        // A controlled provider mutation occurs AFTER the caller's initial stat and
        // BEFORE coordination. ManagedOriginal then copies a real stable smaller WAV.
        let item = try await store.importOriginalFile(source, track: track, part: track.parts[0], retentionID: "album", beforeCoordinatedCopy: {
            let handle = try FileHandle(forWritingTo: source); try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: actual); try handle.close()
        }, metadataInspector: LibraryStore.inspectManagedOriginalMetadata)
        #expect(item.bytes == Int64(actual.count))
        let lease = try #require(await store.acquirePlaybackLease(for: track.id))
        #expect(try Data(contentsOf: lease.url) == actual && Data(contentsOf: source) == actual)
        try await store.releasePlaybackLease(lease.id)
    }

    @Test func actualCopiedSizeMustMatchSelectedPartEvenWhenPreCoordinationStatMatchesIt() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try wave(root); let actual = waveData(frames: 441)
        let expected = waveData().count
        let track = song(size: Int64(expected)); let store = try LibraryStore(root: root)
        await #expect(throws: LibraryStoreError.sizeMismatch) {
            try await store.importOriginalFile(source, track: track, part: track.parts[0], retentionID: "album", beforeCoordinatedCopy: {
                let handle = try FileHandle(forWritingTo: source); try handle.truncate(atOffset: 0)
                try handle.write(contentsOf: actual); try handle.close()
            }, metadataInspector: LibraryStore.inspectManagedOriginalMetadata)
        }
        #expect(await store.downloads(account: track.id.account).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Media").path).isEmpty)
        #expect(try Data(contentsOf: source) == actual)
    }

    @Test func postValidationCommitFailurePreservesLastOriginalAndQueue() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let fail = StoreStateLock(initialState: false)
        let store = try LibraryStore(root: root, manifestWriter: { data, url in
            if fail.withLock({ $0 }) { throw LibraryStoreError.invalidManifest }
            try data.write(to: url, options: .atomic)
        })
        let source = try wave(root); let track = song()
        let old = try await store.importOriginalFile(source, track: track, part: track.parts[0], retentionID: "album")
        let queue = QueueSnapshot(entries: [.init(track: track), .init(track: track)])
        try await store.saveQueue(queue, account: track.id.account)
        let saved = try Data(contentsOf: root.appendingPathComponent("library-v1.json"))
        let gate = ManagedDownloadMetadataGate()
        let task = Task { try await store.importOriginalFile(source, track: track, part: track.parts[0], retentionID: "album", metadataInspector: { try await gate.inspect($0) }) }
        let staged = try #require(await gate.wait()); fail.withLock { $0 = true }; await gate.release()
        await #expect(throws: MusicError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        #expect(await store.downloads(account: track.id.account).first?.artifactID == old.artifactID)
        #expect(await store.queue(account: track.id.account) == queue)
        #expect(try Data(contentsOf: root.appendingPathComponent("library-v1.json")) == saved)
    }
}
