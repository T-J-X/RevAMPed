#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import RevAMPedDomain
import Testing
@testable import LibraryStore

// Fictional inspection metadata only. Every original below is a genuine bounded copy/hash
// in a disposable Store; no AV inspection, player, receiver, network or drain is simulated.
private struct ReceiverFixtureInspector: LocalMusicInspecting {
    func inspect(_ url: URL, control: ManagedOriginalControl) async throws -> LocalMusicInspectionResult {
        try control.check()
        return .init(metadata: .init(title: "Labelled fixture", artist: "Fixture artist", album: "Fixture album"),
                     sourceFormat: .init(codec: "fixture", sampleRate: 44_100, channels: 1),
                     decoder: .init(decodedFrames: 32, sampleRate: 44_100, channels: 1),
                     duration: 1, artwork: nil, lyrics: nil)
    }
    func embedded(_ url: URL, control: ManagedOriginalControl) async throws -> (artwork: Data?, lyrics: String?) {
        try control.check(); return (nil, nil)
    }
}

private final class ReceiverFixtureWriter: Sendable {
    struct State: Sendable { var fail = false; var writes = 0 }
    let state = StoreStateLock(initialState: State())
    func write(_ data: Data, to url: URL) throws {
        let fail = state.withLock { $0.writes += 1; return $0.fail }
        if fail { throw LibraryStoreError.invalidManifest }
        try data.write(to: url, options: .atomic)
    }
    var writes: Int { state.withLock { $0.writes } }
    func reject(_ reject: Bool) { state.withLock { $0.fail = reject } }
}

private struct ReceiverFixture: Sendable {
    let root: URL
    let store: LibraryStore
    let writer: ReceiverFixtureWriter
    let library: DeviceLibraryID
    let records: [LocalMusicRecord]
    let sources: [URL]
    var storeRoot: URL { root.appendingPathComponent("Store", isDirectory: true) }
    var manifestURL: URL { storeRoot.appendingPathComponent("library-v1.json") }
    func clean() { try? FileManager.default.removeItem(at: root) }
    func bytes() throws -> Data { try Data(contentsOf: manifestURL) }
    static func make(keepBoth: Bool = false) async throws -> Self {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-receiver-Store3-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        do {
            let writer = ReceiverFixtureWriter()
            let store = try LibraryStore(root: root.appendingPathComponent("Store"), manifestWriter: { try writer.write($0, to: $1) })
            await store.installReceiverFixtureInspector()
            let library = try await store.deviceLibrary()
            let sources = [root.appendingPathComponent("first.fixture"), root.appendingPathComponent("second.fixture")]
            try Data(repeating: 7, count: 64).write(to: sources[0])
            try Data(repeating: keepBoth ? 7 : 9, count: 64).write(to: sources[1])
            let result = try await store.importLocalMusic(sources, into: library, batchID: UUID(),
                policy: .init(minimumFreeBytes: 0, duplicates: .keepBoth))
            var records: [LocalMusicRecord] = []
            for outcome in result.outcomes {
                #expect(outcome.disposition == .imported)
                let id = try #require(outcome.recordingID)
                records.append(try #require(await store.localMusicRecord(for: id.mediaID, in: library)))
            }
            return .init(root: root, store: store, writer: writer, library: library, records: records, sources: sources)
        } catch { try? FileManager.default.removeItem(at: root); throw error }
    }
    func selection(_ index: Int = 0) throws -> ReceiverOriginalSelection {
        let record = records[index]
        return .device(recording: record.id, expectedContent: try .init(sha256: record.originalSHA256, bytes: record.bytes))
    }
    func plex(key: String = "remote-one", account: String = "fixture-person") async throws -> (Track, MediaPart, VerifiedOriginalContentID, OfflineTrack) {
        let source = root.appendingPathComponent("\(key).fixture")
        let bytes = Data(repeating: 17, count: 96); try bytes.write(to: source)
        let part = MediaPart(id: "part-\(key)", path: "/library/parts/\(key)/original.fixture", size: Int64(bytes.count))
        let track = Track(id: .init(account: account, server: "fixture-server", library: "fixture-music", key: key),
                          title: "Remote fixture", artist: "Fixture artist", album: "Fixture album", parts: [part])
        let item = try await store.importOriginalFile(source, track: track, part: part, retentionID: "fixture-album",
            metadataInspector: { _ in .init(codec: "fixture", sampleRate: 44_100, channels: 1) })
        let content = try VerifiedOriginalContentID(sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), bytes: Int64(bytes.count))
        return (track, part, content, item)
    }
}

private actor ReceiverFixtureGate {
    private var entered = false
    private var open = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var blocked: CheckedContinuation<Void, Never>?
    func hold() async {
        entered = true; enteredWaiters.forEach { $0.resume() }; enteredWaiters = []
        if !open { await withCheckedContinuation { blocked = $0 } }
    }
    func waitForEntry() async {
        if !entered { await withCheckedContinuation { enteredWaiters.append($0) } }
    }
    func release() { open = true; blocked?.resume(); blocked = nil }
}

private extension LibraryStore {
    func installReceiverFixtureInspector() { localMusicInspector = ReceiverFixtureInspector() }
    func exhaustReceiverFixtureSequence() { receiverDeliveryNextSequence = UInt64.max }
}

struct ReceiverDeliveryLeaseTests {
    @Test func independentDeviceReferencesShareOneArtifactWithoutSharingReleaseIdentity() async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let before = try f.bytes(), writes = f.writer.writes
        let first = try #require(try await f.store.acquireReceiverDeliveryLease(for: f.selection()))
        let second = try #require(try await f.store.acquireReceiverDeliveryLease(for: f.selection()))
        let legacy = try #require(try await f.store.acquireLocalMusicPlaybackLease(for: f.records[0].id, in: f.library))
        #expect(first.id != second.id && first.id != legacy.id && second.id != legacy.id)
        #expect(first.recording == .device(f.records[0].id) && first.expectedContent == second.expectedContent)
        #expect(first.quality == .original)
        #expect(try await f.store.receiverDeliveryURL(for: first) == legacy.url)
        #expect(await f.store.leases[legacy.id] == 3)
        #expect(try f.bytes() == before && f.writer.writes == writes)
        try await f.store.removeLocalMusic(f.records[0].id, in: f.library)
        #expect(FileManager.default.fileExists(atPath: legacy.url.path))
        #expect(try await f.store.releaseReceiverDeliveryLease(first))
        #expect(try await f.store.releaseReceiverDeliveryLease(first) == false)
        #expect(await f.store.leases[legacy.id] == 2)
        #expect(try await f.store.releaseReceiverDeliveryLease(second))
        #expect(await f.store.leases[legacy.id] == 1)
        #expect(FileManager.default.fileExists(atPath: legacy.url.path))
        try await f.store.releasePlaybackLease(legacy.id)
        #expect(!FileManager.default.fileExists(atPath: legacy.url.path))
        await #expect(throws: ReceiverDeliveryLeaseError.unknownLease) { try await f.store.receiverDeliveryURL(for: first) }
    }

    @Test func retainedPlexOriginalUsesExactPartAndIndependentProtection() async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let (track, part, content, item) = try await f.plex()
        let selection = ReceiverOriginalSelection.plex(recording: track.id, part: part, expectedContent: content)
        let first = try #require(try await f.store.acquireReceiverDeliveryLease(for: selection))
        let second = try #require(try await f.store.acquireReceiverDeliveryLease(for: selection))
        let url = try await f.store.receiverDeliveryURL(for: first)
        #expect(first.id != second.id && first.id != item.artifactID)
        #expect(first.recording == .plex(track.id, partID: part.id))
        try await f.store.retain(trackID: track.id, retentionID: "other-protected-collection")
        try await f.store.removeRetention("fixture-album", account: track.id.account)
        try await f.store.removeRetention("fixture-album", account: "foreign-person")
        #expect(try await f.store.releaseReceiverDeliveryLease(first))
        #expect(try await f.store.releaseReceiverDeliveryLease(first) == false)
        #expect(await f.store.leases[item.artifactID] == 1)
        #expect(try await f.store.releaseReceiverDeliveryLease(second))
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(await f.store.downloads(account: track.id.account).map(\.artifactID) == [item.artifactID])
        try await f.store.removeRetention("other-protected-collection", account: track.id.account)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func collectionThrowConsumesReceiptBeforeRetryCanStealNewReference() async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let (track, part, content, item) = try await f.plex()
        let selection = ReceiverOriginalSelection.plex(recording: track.id, part: part, expectedContent: content)
        let old = try #require(try await f.store.acquireReceiverDeliveryLease(for: selection))
        let url = try await f.store.receiverDeliveryURL(for: old)
        try await f.store.removeRetention("fixture-album", account: track.id.account)
        let before = try f.bytes()
        f.writer.reject(true)
        await #expect(throws: ReceiverDeliveryLeaseError.collectionFailed) {
            try await f.store.releaseReceiverDeliveryLease(old)
        }
        #expect(await f.store.leases[item.artifactID] == nil)
        #expect(try f.bytes() == before && FileManager.default.fileExists(atPath: url.path))
        let writes = f.writer.writes
        #expect(try await f.store.releaseReceiverDeliveryLease(old) == false)
        #expect(f.writer.writes == writes)
        f.writer.reject(false)
        try await f.store.retain(trackID: track.id, retentionID: "reprotected")
        let fresh = try #require(try await f.store.acquireReceiverDeliveryLease(for: selection))
        #expect(fresh.id != old.id)
        #expect(await f.store.leases[item.artifactID] == 1)
        #expect(try await f.store.releaseReceiverDeliveryLease(old) == false)
        #expect(await f.store.leases[item.artifactID] == 1)
        try await f.store.removeRetention("reprotected", account: track.id.account)
        #expect(try await f.store.releaseReceiverDeliveryLease(fresh))
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func unrelatedCollectionFailureDoesNotReplayDecrementOfAnotherHeldPin() async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let first = try #require(try await f.store.acquireReceiverDeliveryLease(for: f.selection()))
        let second = try #require(try await f.store.acquireReceiverDeliveryLease(for: f.selection()))
        let unrelated = try #require(try await f.store.acquireLocalMusicPlaybackLease(for: f.records[1].id, in: f.library))
        let url = try await f.store.receiverDeliveryURL(for: first)
        try await f.store.removeLocalMusic(f.records[0].id, in: f.library)
        try await f.store.removeLocalMusic(f.records[1].id, in: f.library)
        f.writer.reject(true)
        let failure = MusicError.storage("The local library could not be saved. Your previous saved state remains available.")
        await #expect(throws: failure) { try await f.store.releasePlaybackLease(unrelated.id) }
        await #expect(throws: ReceiverDeliveryLeaseError.collectionFailed) { try await f.store.releaseReceiverDeliveryLease(first) }
        #expect(await f.store.leases[f.records[0].artifactID] == 1)
        let writes = f.writer.writes
        #expect(try await f.store.releaseReceiverDeliveryLease(first) == false)
        #expect(await f.store.leases[f.records[0].artifactID] == 1)
        #expect(f.writer.writes == writes && FileManager.default.fileExists(atPath: url.path))
        f.writer.reject(false)
        #expect(try await f.store.releaseReceiverDeliveryLease(second))
        #expect(!FileManager.default.fileExists(atPath: url.path) && !FileManager.default.fileExists(atPath: unrelated.url.path))
    }

    @Test func foreignStoreAndCopiedReceiptCannotStealIndependentPins() async throws {
        let a = try await ReceiverFixture.make(), b = try await ReceiverFixture.make(); defer { a.clean(); b.clean() }
        let first = try #require(try await a.store.acquireReceiverDeliveryLease(for: a.selection()))
        let other = try #require(try await b.store.acquireReceiverDeliveryLease(for: b.selection()))
        await #expect(throws: ReceiverDeliveryLeaseError.foreignLease) { try await b.store.releaseReceiverDeliveryLease(first) }
        await #expect(throws: ReceiverDeliveryLeaseError.foreignLease) { try await b.store.receiverDeliveryURL(for: first) }
        #expect(await a.store.leases[a.records[0].artifactID] == 1)
        #expect(await b.store.leases[b.records[0].artifactID] == 1)
        let copy = first
        #expect(try await a.store.releaseReceiverDeliveryLease(copy))
        #expect(try await a.store.releaseReceiverDeliveryLease(first) == false)
        #expect(try await b.store.releaseReceiverDeliveryLease(other))
    }

    @Test func sequentialReopenMintsNewIssuerAndNeverPersistsReceiptOrPin() async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let before = try f.bytes()
        let old = try #require(try await f.store.acquireReceiverDeliveryLease(for: f.selection()))
        #expect(try f.bytes() == before)
        #expect(try await f.store.releaseReceiverDeliveryLease(old))
        let reopened = try LibraryStore(root: f.storeRoot)
        let fresh = try #require(try await reopened.acquireReceiverDeliveryLease(for: f.selection()))
        #expect(fresh.id != old.id && fresh.expectedContent == old.expectedContent)
        await #expect(throws: ReceiverDeliveryLeaseError.foreignLease) { try await reopened.releaseReceiverDeliveryLease(old) }
        #expect(await reopened.leases[f.records[0].artifactID] == 1)
        #expect(try await reopened.releaseReceiverDeliveryLease(fresh))
        let json = try #require(String(data: f.bytes(), encoding: .utf8))
        #expect(!json.contains(old.id.uuidString) && !json.contains(fresh.id.uuidString) && !json.contains("receiverDelivery"))
    }

    @Test(arguments: ["hash", "bytes"])
    func expectedDeviceContentMustMatchGenuineStoredOriginal(_ mismatch: String) async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let record = f.records[0], before = try f.bytes(), writes = f.writer.writes
        let content = try VerifiedOriginalContentID(sha256: mismatch == "hash" ? String(repeating: "0", count: 64) : record.originalSHA256,
                                                   bytes: mismatch == "bytes" ? record.bytes + 1 : record.bytes)
        await #expect(throws: ReceiverDeliveryLeaseError.contentMismatch) {
            try await f.store.acquireReceiverDeliveryLease(for: .device(recording: record.id, expectedContent: content))
        }
        #expect(await f.store.leases.isEmpty)
        #expect(await f.store.receiverDeliveryReferences.isEmpty)
        #expect(try f.bytes() == before && f.writer.writes == writes)
    }

    @Test func explicitDeviceRegistryMismatchDoesNotCreateOrGuessLibraryIdentity() async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let content = try VerifiedOriginalContentID(sha256: f.records[0].originalSHA256, bytes: f.records[0].bytes)
        let foreign = LocalMusicID(libraryID: .init(rawValue: UUID()), rawValue: f.records[0].id.rawValue)
        await #expect(throws: ReceiverDeliveryLeaseError.invalidSelection) {
            try await f.store.acquireReceiverDeliveryLease(for: .device(recording: foreign, expectedContent: content))
        }
        let missing = LocalMusicID(libraryID: f.library, rawValue: UUID())
        #expect(try await f.store.acquireReceiverDeliveryLease(for: .device(recording: missing, expectedContent: content)) == nil)
        let empty = try LibraryStore(root: f.root.appendingPathComponent("UnselectedStore"))
        await #expect(throws: ReceiverDeliveryLeaseError.invalidSelection) {
            try await empty.acquireReceiverDeliveryLease(for: f.selection())
        }
        #expect(await empty.savedDeviceLibraryID() == nil)
        #expect(await empty.leases.isEmpty)
        #expect(await f.store.savedDeviceLibraryID() == f.library)
        #expect(await f.store.leases.isEmpty)
    }

    @Test(arguments: ["account", "server", "library", "key"])
    func completePlexRecordingScopeCannotFallBackAcrossIdentity(_ component: String) async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let (track, part, content, _) = try await f.plex()
        let id = MediaID(account: component == "account" ? "other-person" : track.id.account,
                         server: component == "server" ? "other-server" : track.id.server,
                         library: component == "library" ? "other-section" : track.id.library,
                         key: component == "key" ? "other-recording" : track.id.key)
        let before = try f.bytes(), writes = f.writer.writes
        #expect(try await f.store.acquireReceiverDeliveryLease(for: .plex(recording: id, part: part, expectedContent: content)) == nil)
        let noLeases = await f.store.leases.isEmpty
        let unchanged = try noLeases && f.writer.writes == writes && f.bytes() == before
        #expect(unchanged)
    }

    @Test(arguments: ["part", "path", "size", "quality"])
    func exactPlexPartMetadataCannotSelectAnotherSourceOrRendition(_ mismatch: String) async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let (track, part, content, _) = try await f.plex()
        let candidate = MediaPart(id: mismatch == "part" ? "different-part" : part.id,
                                  path: mismatch == "path" ? "/library/parts/other/original.fixture" : part.path,
                                  size: mismatch == "size" ? (part.size ?? 0) + 1 : part.size,
                                  quality: mismatch == "quality" ? .init(codec: "declared-transcode") : part.quality)
        await #expect(throws: ReceiverDeliveryLeaseError.invalidSelection) {
            try await f.store.acquireReceiverDeliveryLease(for: .plex(recording: track.id, part: candidate, expectedContent: content))
        }
        #expect(await f.store.leases.isEmpty)
        #expect(await f.store.receiverDeliveryReferences.isEmpty)
    }

    @Test(arguments: ["hash", "bytes"])
    func expectedPlexContentCannotReplaceManifestContentExpectation(_ mismatch: String) async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let (track, part, content, _) = try await f.plex()
        let changed = try VerifiedOriginalContentID(sha256: mismatch == "hash" ? String(repeating: "0", count: 64) : content.sha256,
                                                   bytes: mismatch == "bytes" ? content.bytes + 1 : content.bytes)
        await #expect(throws: ReceiverDeliveryLeaseError.contentMismatch) {
            try await f.store.acquireReceiverDeliveryLease(for: .plex(recording: track.id, part: part, expectedContent: changed))
        }
        #expect(await f.store.leases.isEmpty)
    }

    @Test func keepBothContentDuplicatesRetainTheirDistinctRecordingAndArtifactIdentity() async throws {
        let f = try await ReceiverFixture.make(keepBoth: true); defer { f.clean() }
        #expect(f.records[0].originalSHA256 == f.records[1].originalSHA256)
        let first = try #require(try await f.store.acquireReceiverDeliveryLease(for: f.selection(0)))
        let second = try #require(try await f.store.acquireReceiverDeliveryLease(for: f.selection(1)))
        let firstURL = try await f.store.receiverDeliveryURL(for: first), secondURL = try await f.store.receiverDeliveryURL(for: second)
        #expect(first.recording != second.recording && first.expectedContent == second.expectedContent && firstURL != secondURL)
        try await f.store.removeLocalMusic(f.records[0].id, in: f.library)
        #expect(try await f.store.releaseReceiverDeliveryLease(first))
        #expect(!FileManager.default.fileExists(atPath: firstURL.path) && FileManager.default.fileExists(atPath: secondURL.path))
        #expect(await f.store.leases[f.records[1].artifactID] == 1)
        #expect(try await f.store.releaseReceiverDeliveryLease(second))
        #expect(FileManager.default.fileExists(atPath: secondURL.path))
    }

    @Test(arguments: ["missing", "size", "hash", "symlink"])
    func changedOrMissingDeviceOriginalNeverAcquiresAPin(_ fault: String) async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let legacy = try #require(try await f.store.acquireLocalMusicPlaybackLease(for: f.records[0].id, in: f.library))
        try await f.store.releasePlaybackLease(legacy.id)
        switch fault {
        case "missing": try FileManager.default.removeItem(at: legacy.url)
        case "size": try Data(repeating: 7, count: 65).write(to: legacy.url)
        case "hash": try Data(repeating: 99, count: 64).write(to: legacy.url)
        default:
            try FileManager.default.removeItem(at: legacy.url)
            try FileManager.default.createSymbolicLink(at: legacy.url, withDestinationURL: f.sources[0])
        }
        await #expect(throws: ReceiverDeliveryLeaseError.originalUnavailable) { try await f.store.acquireReceiverDeliveryLease(for: f.selection()) }
        #expect(await f.store.leases.isEmpty)
        #expect(await f.store.receiverDeliveryReferences.isEmpty)
        #expect(try Data(contentsOf: f.sources[0]) == Data(repeating: 7, count: 64))
    }

    @Test func removedOrUnretainedSelectionIsAbsentRatherThanAnAuthorizationFallback() async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let (track, part, content, _) = try await f.plex()
        try await f.store.removeLocalMusic(f.records[0].id, in: f.library)
        try await f.store.removeRetention("fixture-album", account: track.id.account)
        #expect(try await f.store.acquireReceiverDeliveryLease(for: f.selection()) == nil)
        #expect(try await f.store.acquireReceiverDeliveryLease(for: .plex(recording: track.id, part: part, expectedContent: content)) == nil)
        #expect(await f.store.leases.isEmpty)
        #expect(await f.store.receiverDeliveryReferences.isEmpty)
    }

    @Test(arguments: ["missing", "size", "hash", "unreadable"])
    func plexFilesystemFailuresExposeOnlySafeNewAPIErrorWithoutAcquiringPin(_ fault: String) async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let (track, part, content, _) = try await f.plex()
        let legacy = try #require(try await f.store.acquirePlaybackLease(for: track.id))
        try await f.store.releasePlaybackLease(legacy.id)
        switch fault {
        case "missing": try FileManager.default.removeItem(at: legacy.url)
        case "size": try Data(repeating: 17, count: 97).write(to: legacy.url)
        case "hash": try Data(repeating: 18, count: 96).write(to: legacy.url)
        default:
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: legacy.url.path)
            // The genuine FileHandle failure may contain its URL. Establish this fixture's
            // actual read failure rather than pretending an elevated process cannot read.
            var refusedRead = false
            do { let handle = try FileHandle(forReadingFrom: legacy.url); try handle.close() }
            catch { refusedRead = true }
            #expect(refusedRead)
        }
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: legacy.url.path) }
        do {
            _ = try await f.store.acquireReceiverDeliveryLease(for: .plex(recording: track.id, part: part, expectedContent: content))
            Issue.record("Corrupt retained Original unexpectedly acquired a receiver pin")
        } catch {
            #expect(error as? ReceiverDeliveryLeaseError == .originalUnavailable)
            let diagnostic = String(reflecting: error)
            #expect(!diagnostic.contains(legacy.url.path) && !diagnostic.contains(track.id.account))
        }
        #expect(await f.store.leases.isEmpty)
        #expect(await f.store.receiverDeliveryReferences.isEmpty)
    }

    @Test func cancellationBeforeAcquireRefusesPinButCancellationDoesNotPreventTerminalRelease() async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let selection = try f.selection(), gate = ReceiverFixtureGate()
        let task = Task {
            await gate.hold()
            do { _ = try await f.store.acquireReceiverDeliveryLease(for: selection); return false }
            catch { return error is CancellationError }
        }
        await gate.waitForEntry(); task.cancel(); await gate.release()
        #expect(await task.value)
        #expect(await f.store.leases.isEmpty)
        #expect(await f.store.receiverDeliveryReferences.isEmpty)
        let receipt = try #require(try await f.store.acquireReceiverDeliveryLease(for: selection))
        let releaseGate = ReceiverFixtureGate()
        let releasing = Task {
            await releaseGate.hold()
            return try await f.store.releaseReceiverDeliveryLease(receipt)
        }
        await releaseGate.waitForEntry(); releasing.cancel(); await releaseGate.release()
        #expect(try await releasing.value)
        #expect(await f.store.leases.isEmpty)
    }

    @Test func boundedActiveReceiptsRefuseCapacityThenRecoverAfterOneRelease() async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        var receipts: [ReceiverDeliveryLease] = []
        for _ in 0..<LibraryStore.maximumReceiverDeliveryReferences {
            receipts.append(try #require(try await f.store.acquireReceiverDeliveryLease(for: f.selection())))
        }
        #expect(Set(receipts.map(\.id)).count == receipts.count)
        let before = try f.bytes()
        await #expect(throws: ReceiverDeliveryLeaseError.referenceCapacity) { try await f.store.acquireReceiverDeliveryLease(for: f.selection()) }
        #expect(await f.store.leases[f.records[0].artifactID] == receipts.count)
        #expect(try f.bytes() == before)
        #expect(try await f.store.releaseReceiverDeliveryLease(receipts[0]))
        let replacement = try #require(try await f.store.acquireReceiverDeliveryLease(for: f.selection()))
        #expect(!receipts.contains(replacement))
        #expect(try await f.store.releaseReceiverDeliveryLease(receipts[0]) == false)
        #expect(await f.store.leases[f.records[0].artifactID] == receipts.count)
        for receipt in receipts.dropFirst() { #expect(try await f.store.releaseReceiverDeliveryLease(receipt)) }
        #expect(try await f.store.releaseReceiverDeliveryLease(replacement))
        #expect(await f.store.leases.isEmpty)
    }

    @Test func sequenceExhaustionCannotReuseConsumedReceiptOrMutateOtherPins() async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let receipt = try #require(try await f.store.acquireReceiverDeliveryLease(for: f.selection()))
        await f.store.exhaustReceiverFixtureSequence()
        await #expect(throws: ReceiverDeliveryLeaseError.referenceCapacity) { try await f.store.acquireReceiverDeliveryLease(for: f.selection()) }
        #expect(await f.store.leases[f.records[0].artifactID] == 1)
        #expect(try await f.store.releaseReceiverDeliveryLease(receipt))
        #expect(try await f.store.releaseReceiverDeliveryLease(receipt) == false)
        await #expect(throws: ReceiverDeliveryLeaseError.referenceCapacity) { try await f.store.acquireReceiverDeliveryLease(for: f.selection()) }
        #expect(await f.store.leases.isEmpty)
    }

    @Test func acquireReleasePreserveCanonicalQueuesPlaylistsBookmarksFavouritesAndOriginals() async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let record = f.records[0], (remote, part, content, _) = try await f.plex()
        let entries = [QueueEntry(track: record.track), QueueEntry(track: record.track), QueueEntry(track: f.records[1].track)]
        let queue = QueueSnapshot(entries: entries, currentID: entries[1].id, position: 0.4)
        try await f.store.saveLocalMusicQueue(queue, in: f.library)
        let playlist = try await f.store.createDevicePlaylist(title: "Actual repeats", recordings: [record.id, record.id], in: f.library)
        let journal = try await f.store.devicePlaylistJournal(in: f.library)
        let bookmark = try await f.store.createDeviceBookmark(recording: record.id, originalSHA256: record.originalSHA256,
                                                             title: "Passage", position: 0.2, in: f.library)
        let favourites = try await f.store.setTrackFavourite(true, recordingID: .device(record.id), in: .device(f.library))
        let remoteEntries = [QueueEntry(track: remote), QueueEntry(track: remote)]
        let remoteQueue = QueueSnapshot(entries: remoteEntries, currentID: remoteEntries[1].id, position: 11)
        try await f.store.saveQueue(remoteQueue, account: remote.id.account)
        let before = try f.bytes(), writes = f.writer.writes
        let device = try #require(try await f.store.acquireReceiverDeliveryLease(for: f.selection()))
        let plex = try #require(try await f.store.acquireReceiverDeliveryLease(for: .plex(recording: remote.id, part: part, expectedContent: content)))
        #expect(try await f.store.releaseReceiverDeliveryLease(device))
        #expect(try await f.store.releaseReceiverDeliveryLease(plex))
        #expect(try f.bytes() == before && f.writer.writes == writes)
        let reopened = try LibraryStore(root: f.storeRoot)
        #expect(await reopened.localMusicQueue(in: f.library) == queue)
        #expect(await reopened.queue(account: remote.id.account) == remoteQueue)
        #expect(try await reopened.devicePlaylist(playlist.id, in: f.library)?.playlist == playlist)
        #expect(try await reopened.devicePlaylistJournal(in: f.library) == journal)
        #expect(try await reopened.deviceBookmarks(in: f.library).map(\.bookmark) == [bookmark])
        let restoredFavourites = try await reopened.favouriteTracks(in: .device(f.library))
        #expect(restoredFavourites.recordingIDs == favourites.recordingIDs && restoredFavourites.revision == favourites.revision)
        #expect(await reopened.downloads(account: remote.id.account).map(\.id) == [remote.id])
        #expect(try Data(contentsOf: f.sources[0]) == Data(repeating: 7, count: 64))
    }

    @Test func receiptDiagnosticsExposeNeitherManagedPathNorRecordingOrContent() async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let receipt = try #require(try await f.store.acquireReceiverDeliveryLease(for: f.selection()))
        let url = try await f.store.receiverDeliveryURL(for: receipt)
        let strings = [String(describing: receipt), String(reflecting: receipt), String(describing: Mirror(reflecting: receipt).children.map { $0.value })]
        #expect(strings.allSatisfy { !$0.contains(url.path) && !$0.contains(receipt.expectedContent.sha256)
            && !$0.contains(f.library.rawValue.uuidString) && !$0.contains(f.records[0].id.rawValue.uuidString) })
        #expect(try await f.store.releaseReceiverDeliveryLease(receipt))
    }
}

// Additive selection2 checks. The original Store3 test declarations and assertions above
// remain intact; these fixtures exercise the new metadata read against the SAME real Store.
extension ReceiverDeliveryLeaseTests {
    @Test func metadataSelectionUsesExactStoredContentThenGenuineAcquireWithoutReadSideEffects() async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let (track, part, content, _) = try await f.plex()
        let before = try f.bytes(), writes = f.writer.writes
        f.writer.reject(true)
        let selection = try #require(try await f.store.receiverOriginalSelection(for: track.id, part: part))
        guard case let .plex(id, selectedPart, expected) = selection else {
            Issue.record("Plex metadata returned a different recording kind"); return
        }
        #expect(id == track.id && selectedPart == part && expected == content)
        #expect(await f.store.leases.isEmpty)
        #expect(await f.store.receiverDeliveryReferences.isEmpty)
        #expect(await f.store.receiverDeliveryNextSequence == 0)
        #expect(try f.bytes() == before)
        #expect(f.writer.writes == writes)
        f.writer.reject(false)
        let receipt = try #require(try await f.store.acquireReceiverDeliveryLease(for: selection))
        #expect(receipt.recording == .plex(track.id, partID: part.id))
        #expect(receipt.expectedContent == content)
        #expect(try await f.store.releaseReceiverDeliveryLease(receipt))
        #expect(try f.bytes() == before)
        #expect(f.writer.writes == writes)
    }

    @Test(arguments: ["account", "server", "library", "key"])
    func metadataSelectionCannotCrossCompletePlexIdentity(_ component: String) async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let (track, part, _, _) = try await f.plex()
        let id = MediaID(account: component == "account" ? "other-person" : track.id.account,
                         server: component == "server" ? "other-server" : track.id.server,
                         library: component == "library" ? "other-library" : track.id.library,
                         key: component == "key" ? "other-recording" : track.id.key)
        let before = try f.bytes(), writes = f.writer.writes
        #expect(try await f.store.receiverOriginalSelection(for: id, part: part) == nil)
        #expect(await f.store.leases.isEmpty)
        #expect(try f.bytes() == before)
        #expect(f.writer.writes == writes)
    }

    @Test(arguments: ["part", "path", "size", "quality", "empty-id", "empty-path"])
    func metadataSelectionRejectsExactPartAndRenditionMismatch(_ mismatch: String) async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let (track, part, _, _) = try await f.plex()
        let candidate = MediaPart(id: mismatch == "part" ? "other-part" : mismatch == "empty-id" ? "" : part.id,
                                  path: mismatch == "path" ? "/library/parts/other/original.fixture" : mismatch == "empty-path" ? "" : part.path,
                                  size: mismatch == "size" ? (part.size ?? 0) + 1 : part.size,
                                  quality: mismatch == "quality" ? .init(codec: "encoded-rendition") : part.quality)
        let before = try f.bytes(), writes = f.writer.writes
        await #expect(throws: ReceiverDeliveryLeaseError.invalidSelection) {
            try await f.store.receiverOriginalSelection(for: track.id, part: candidate)
        }
        #expect(await f.store.leases.isEmpty)
        #expect(try f.bytes() == before)
        #expect(f.writer.writes == writes)
    }

    @Test(arguments: [false, true])
    func firstRetainedOriginalMetadataMatchesLegacyAcquireDespiteALaterCandidate(_ samePart: Bool) async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let (track, firstPart, firstContent, firstItem) = try await f.plex()
        // Genuine old pin keeps the departing original through replacement. A real collection
        // then protects both stored artifacts, establishing a valid multiple-retained fixture.
        let held = try #require(try await f.store.acquirePlaybackLease(for: track.id))
        let secondPart = samePart ? firstPart : MediaPart(id: "second-part", path: "/library/parts/second/original.fixture", size: 96)
        var replacement = track
        if !samePart { replacement.parts.append(secondPart) }
        let source = f.root.appendingPathComponent("later-original.fixture")
        try Data(repeating: 29, count: 96).write(to: source)
        let secondItem = try await f.store.importOriginalFile(source, track: replacement, part: secondPart,
            retentionID: "later-original", metadataInspector: { _ in .init(codec: "fixture", sampleRate: 44_100, channels: 1) })
        try await f.store.saveDownloadCollection(.init(id: "both-originals", account: track.id.account,
            title: "Both genuine originals", kind: .manual, tracks: [replacement]))
        try await f.store.releasePlaybackLease(held.id)
        let retained = await f.store.manifest.artifacts.filter { $0.item.id == track.id && !$0.retentionIDs.isEmpty }
        #expect(retained.map { $0.item.artifactID } == [firstItem.artifactID, secondItem.artifactID])
        let before = try f.bytes(), writes = f.writer.writes
        let selection = try #require(try await f.store.receiverOriginalSelection(for: track.id, part: firstPart))
        guard case let .plex(_, _, content) = selection else { Issue.record("Original kind changed"); return }
        #expect(content == firstContent)
        if !samePart {
            await #expect(throws: ReceiverDeliveryLeaseError.invalidSelection) {
                try await f.store.receiverOriginalSelection(for: track.id, part: secondPart)
            }
        }
        let receipt = try #require(try await f.store.acquireReceiverDeliveryLease(for: selection))
        #expect(receipt.expectedContent == firstContent)
        #expect(await f.store.leases[firstItem.artifactID] == 1)
        #expect(await f.store.leases[secondItem.artifactID] == nil)
        #expect(try await f.store.releaseReceiverDeliveryLease(receipt))
        #expect(try f.bytes() == before)
        #expect(f.writer.writes == writes)
    }

    @Test(arguments: ["missing", "size", "hash"])
    func manifestSelectionDoesNotPretendDamagedBytesAreVerifiedOrAcquireAPin(_ fault: String) async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let (track, part, content, _) = try await f.plex()
        let held = try #require(try await f.store.acquirePlaybackLease(for: track.id))
        try await f.store.releasePlaybackLease(held.id)
        switch fault {
        case "missing": try FileManager.default.removeItem(at: held.url)
        case "size": try Data(repeating: 17, count: 97).write(to: held.url)
        default: try Data(repeating: 99, count: 96).write(to: held.url)
        }
        let before = try f.bytes(), writes = f.writer.writes
        let selection = try #require(try await f.store.receiverOriginalSelection(for: track.id, part: part))
        guard case let .plex(_, _, expected) = selection else { Issue.record("Original kind changed"); return }
        #expect(expected == content)
        await #expect(throws: ReceiverDeliveryLeaseError.originalUnavailable) {
            try await f.store.acquireReceiverDeliveryLease(for: selection)
        }
        #expect(await f.store.leases.isEmpty)
        #expect(await f.store.receiverDeliveryReferences.isEmpty)
        #expect(try f.bytes() == before)
        #expect(f.writer.writes == writes)
    }

    @Test func replacementAfterMetadataReadRefusesTheOldCompleteContent() async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let (track, part, oldContent, _) = try await f.plex()
        let old = try #require(try await f.store.receiverOriginalSelection(for: track.id, part: part))
        let source = f.root.appendingPathComponent("replacement.fixture")
        try Data(repeating: 31, count: 96).write(to: source)
        _ = try await f.store.importOriginalFile(source, track: track, part: part, retentionID: "replacement",
            metadataInspector: { _ in .init(codec: "fixture", sampleRate: 44_100, channels: 1) })
        let before = try f.bytes(), writes = f.writer.writes
        await #expect(throws: ReceiverDeliveryLeaseError.contentMismatch) { try await f.store.acquireReceiverDeliveryLease(for: old) }
        let current = try #require(try await f.store.receiverOriginalSelection(for: track.id, part: part))
        guard case let .plex(_, _, currentContent) = current else { Issue.record("Original kind changed"); return }
        #expect(currentContent != oldContent && currentContent.bytes == oldContent.bytes)
        let receipt = try #require(try await f.store.acquireReceiverDeliveryLease(for: current))
        #expect(receipt.expectedContent == currentContent)
        #expect(try await f.store.releaseReceiverDeliveryLease(receipt))
        #expect(try f.bytes() == before)
        #expect(f.writer.writes == writes)
    }

    @Test func unretentionAfterMetadataReadCannotBorrowAnotherExistingPin() async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let (track, part, _, item) = try await f.plex()
        let selection = try #require(try await f.store.receiverOriginalSelection(for: track.id, part: part))
        let held = try #require(try await f.store.acquirePlaybackLease(for: track.id))
        try await f.store.removeRetention("fixture-album", account: track.id.account)
        let before = try f.bytes(), writes = f.writer.writes
        #expect(try await f.store.receiverOriginalSelection(for: track.id, part: part) == nil)
        #expect(try await f.store.acquireReceiverDeliveryLease(for: selection) == nil)
        #expect(await f.store.leases[item.artifactID] == 1)
        #expect(FileManager.default.fileExists(atPath: held.url.path))
        #expect(try f.bytes() == before)
        #expect(f.writer.writes == writes)
        try await f.store.releasePlaybackLease(held.id)
        #expect(!FileManager.default.fileExists(atPath: held.url.path))
    }

    @Test func cancelledMetadataReadCreatesNoReferenceAndChangesNoSavedState() async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let (track, part, _, _) = try await f.plex()
        let before = try f.bytes(), writes = f.writer.writes, gate = ReceiverFixtureGate()
        let task = Task {
            await gate.hold()
            do { _ = try await f.store.receiverOriginalSelection(for: track.id, part: part); return false }
            catch { return error is CancellationError }
        }
        await gate.waitForEntry(); task.cancel(); await gate.release()
        #expect(await task.value)
        #expect(await f.store.leases.isEmpty)
        #expect(await f.store.receiverDeliveryReferences.isEmpty)
        #expect(try f.bytes() == before)
        #expect(f.writer.writes == writes)
    }

    @Test(arguments: ["invalid-hash", "zero-bytes", "negative-bytes"])
    func malformedStoredContentRefusesOnlyTheSafeMetadataSelectionError(_ fault: String) async throws {
        let f = try await ReceiverFixture.make(); defer { f.clean() }
        let (track, part, _, _) = try await f.plex()
        // Explicitly labelled malformed legacy-record fixture, committed by this real Store.
        // No fabricated file/hash proof or receiver permission is introduced.
        try await f.store.corruptReceiverSelectionFixtureContent(for: track.id, fault: fault)
        let before = try f.bytes(), writes = f.writer.writes
        await #expect(throws: ReceiverDeliveryLeaseError.invalidSelection) {
            try await f.store.receiverOriginalSelection(for: track.id, part: part)
        }
        #expect(await f.store.leases.isEmpty)
        #expect(await f.store.receiverDeliveryReferences.isEmpty)
        #expect(try f.bytes() == before)
        #expect(f.writer.writes == writes)
    }
}

private extension LibraryStore {
    func corruptReceiverSelectionFixtureContent(for id: MediaID, fault: String) throws {
        guard let index = manifest.artifacts.firstIndex(where: { $0.item.id == id && !$0.retentionIDs.isEmpty }) else {
            throw LibraryStoreError.invalidScope
        }
        let record = manifest.artifacts[index]
        let item = OfflineTrack(artifactID: record.item.artifactID, track: record.item.track,
            bytes: fault == "zero-bytes" ? 0 : fault == "negative-bytes" ? -1 : record.item.bytes,
            quality: record.item.quality, storedAudioQuality: record.item.storedAudioQuality, addedAt: record.item.addedAt)
        var next = manifest
        next.artifacts[index] = ArtifactRecord(item: item, filename: record.filename,
            sha256: fault == "invalid-hash" ? "malformed" : record.sha256, sourcePartID: record.sourcePartID,
            sourceSize: record.sourceSize, sourcePath: record.sourcePath,
            verifiedModificationDate: record.verifiedModificationDate, retentionIDs: record.retentionIDs)
        try commit(next)
    }
}
