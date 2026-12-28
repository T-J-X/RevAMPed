#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
import RevAMPedDomain
import Testing
@testable import LibraryStore

enum LocalMusicFixtures {
    static func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-local-music-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true); return url
    }
    static func wave(_ root: URL, name: String = "original.wav") throws -> URL {
        var data = Data()
        func text(_ value: String) { data.append(contentsOf: value.utf8) }
        func little<T: FixedWidthInteger>(_ value: T) { var value = value.littleEndian; withUnsafeBytes(of: &value) { data.append(contentsOf: $0) } }
        let samples: UInt32 = 4_410
        text("RIFF"); little(UInt32(36) + samples * 2); text("WAVEfmt "); little(UInt32(16))
        little(UInt16(1)); little(UInt16(1)); little(UInt32(44_100)); little(UInt32(88_200)); little(UInt16(2)); little(UInt16(16))
        text("data"); little(samples * 2)
        for index in 0..<samples { little(Int16(sin(Double(index) * 2 * .pi * 440 / 44_100) * 4_000)) }
        let url = root.appendingPathComponent(name); try data.write(to: url); return url
    }
    static func bytes(_ root: URL, name: String = "fixture.audio", count: Int = 32, marker: UInt8 = 1) throws -> URL {
        let url = root.appendingPathComponent(name); try Data(repeating: marker, count: count).write(to: url); return url
    }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static var policy: LocalMusicImportPolicy { .init(minimumFreeBytes: 0) }
    #if canImport(AVFoundation)
    static func png() throws -> Data {
        let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.8, green: 0.1, blue: 0.5, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let image = try #require(context.makeImage()); let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil); #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
    @concurrent static func taggedM4A(_ root: URL, name: String, title: String, artwork: Data) async throws -> URL {
        let source = try wave(root, name: "input-\(UUID()).wav")
        let export = try #require(AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetAppleM4A))
        func tag(_ identifier: AVMetadataIdentifier, _ value: any NSCopying & NSObjectProtocol, type: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem(); item.identifier = identifier; item.value = value; item.dataType = type; return item
        }
        export.metadata = [
            tag(.iTunesMetadataSongName, title as NSString, type: kCMMetadataBaseDataType_UTF8 as String),
            tag(.iTunesMetadataArtist, "Tagged Artist" as NSString, type: kCMMetadataBaseDataType_UTF8 as String),
            tag(.iTunesMetadataAlbum, "Tagged Album" as NSString, type: kCMMetadataBaseDataType_UTF8 as String),
            tag(.iTunesMetadataAlbumArtist, "Tagged Album Artist" as NSString, type: kCMMetadataBaseDataType_UTF8 as String),
            tag(.iTunesMetadataReleaseDate, "2026" as NSString, type: kCMMetadataBaseDataType_UTF8 as String),
            tag(.iTunesMetadataCoverArt, artwork as NSData, type: kCMMetadataBaseDataType_PNG as String),
            tag(.iTunesMetadataLyrics, "Embedded line one\nEmbedded line two" as NSString, type: kCMMetadataBaseDataType_UTF8 as String)
        ]
        let output = root.appendingPathComponent(name)
        try await export.export(to: output, as: .m4a)
        return output
    }
    #endif
    static func result(metadata: LocalMusicMetadata = .init(title: "Tagged title", artist: "Artist", album: "Album"), artwork: Data? = nil, lyrics: String? = nil) -> LocalMusicInspectionResult {
        .init(metadata: metadata, sourceFormat: .init(codec: "fixture", sampleRate: 44_100, channels: 1),
              decoder: .init(decodedFrames: 32, sampleRate: 44_100, channels: 1), duration: 1, artwork: artwork, lyrics: lyrics)
    }
}

actor LocalMusicFixtureGate {
    private var entered = false
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var blocked: CheckedContinuation<Void, Never>?
    func hold() async {
        entered = true; waiters.forEach { $0.resume() }; waiters = []
        if !released { await withCheckedContinuation { blocked = $0 } }
    }
    func wait() async { if !entered { await withCheckedContinuation { waiters.append($0) } } }
    func release() { released = true; blocked?.resume(); blocked = nil }
}

actor LocalMusicFixtureInspector: LocalMusicInspecting {
    let result: LocalMusicInspectionResult
    let gate: LocalMusicFixtureGate?
    let holdCall: Int
    let failure: LocalMusicImportError?
    var calls = 0
    var lastURL: URL?
    init(result: LocalMusicInspectionResult = LocalMusicFixtures.result(), gate: LocalMusicFixtureGate? = nil, holdCall: Int = 1, failure: LocalMusicImportError? = nil) {
        self.result = result; self.gate = gate; self.holdCall = holdCall; self.failure = failure
    }
    func inspect(_ url: URL, control: ManagedOriginalControl) async throws -> LocalMusicInspectionResult {
        calls += 1
        lastURL = url
        if calls == holdCall { await gate?.hold() }
        try control.check()
        if let failure { throw failure }
        return result
    }
    func embedded(_ url: URL, control: ManagedOriginalControl) async throws -> (artwork: Data?, lyrics: String?) {
        await gate?.hold(); try control.check(); return (result.artwork, result.lyrics)
    }
}

extension LibraryStore {
    func configureLocalMusicFixture(inspector: any LocalMusicInspecting, environment: ManagedOriginalEnvironment? = nil) {
        localMusicInspector = inspector
        if let environment { localMusicCopyEnvironment = environment }
    }
}

struct LocalMusicImportTests {
    #if canImport(AVFoundation)
    @Test func genuineEmbeddedTagsArtworkLyricsAndGroupingReopenFromOriginal() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let image = try LocalMusicFixtures.png()
        let first = try await LocalMusicFixtures.taggedM4A(root, name: "one.m4a", title: "Tagged One", artwork: image)
        let second = try await LocalMusicFixtures.taggedM4A(root, name: "two.m4a", title: "Tagged Two", artwork: image)
        let before = try Data(contentsOf: first)
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        let batch = try await store.importLocalMusic([first, second], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        #expect(batch.outcomes.allSatisfy { $0.disposition == .imported })
        let records = await store.localMusic(in: library)
        #expect(Set(records.map { $0.metadata.title }) == ["Tagged One", "Tagged Two"])
        #expect(records.allSatisfy { $0.metadata.artist == "Tagged Artist" && $0.metadata.album == "Tagged Album" && $0.metadata.albumArtist == "Tagged Album Artist" && $0.metadata.year == 2026 })
        #expect(records.count == 2 && records[0].track.albumID == records[1].track.albumID && records[0].track.artistID == records[1].track.artistID)
        let record = try #require(records.first)
        #expect(record.titleOrigin == .embedded && record.artwork?.sha256 == LocalMusicFixtures.hash(image))
        #expect(try await store.localMusicArtworkData(for: record.id, in: library) == image)
        #expect(try await store.localMusicEmbeddedLyrics(for: record.id, in: library) == "Embedded line one\nEmbedded line two")
        #expect(try Data(contentsOf: first) == before)
        let reopened = try LibraryStore(root: root)
        #expect(try await reopened.localMusicArtworkData(for: record.id, in: library) == image)
        #expect(try await reopened.localMusicEmbeddedLyrics(for: record.id, in: library) == "Embedded line one\nEmbedded line two")
    }
    #endif
    @Test func explicitCreationAndReadOnlySavedLookupNeverExposePlex() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root)
        let before = try Data(contentsOf: root.appendingPathComponent("library-v1.json"))
        #expect(await store.savedDeviceLibraryID() == nil)
        #expect(try Data(contentsOf: root.appendingPathComponent("library-v1.json")) == before)
        let remote = Track(id: .init(account: "protected-home", server: "server", library: "music", key: "1"), title: "Private", artist: "Private", album: "Private")
        try await store.saveCatalog([remote], account: remote.id.account, server: remote.id.server, library: remote.id.library)
        let id = try await store.deviceLibrary()
        #expect(try await store.deviceLibrary() == id)
        #expect(await store.localMusic(in: id).isEmpty)
        #expect(await store.localMusicRecord(for: remote.id, in: id) == nil)
        #expect(await store.localMusicQueue(in: id).entries.isEmpty)
        #expect(await store.queue(account: remote.id.account).entries.isEmpty)
        #expect(await store.savedDeviceLibraryID() == id)
        #expect(await store.validateDeviceLibrary(.init(rawValue: UUID())) == false)
    }
    @Test func devicePlaybackPinsRecordedBytesAcrossRemovalAndFailedReacquire() async throws {
        let root = try LocalMusicFixtures.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.wave(root)
        let data = try Data(contentsOf: source)
        let store = try LibraryStore(root: root)
        let library = try await store.deviceLibrary()
        _ = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        let record = try #require(await store.localMusic(in: library).first)
        let lease = try #require(await store.acquireLocalOriginalPlaybackLease(for: record.id, in: library))
        let pin = try #require(await store.acquireLocalMusicPlaybackLease(for: record.id, in: library))
        #expect(lease.id == record.artifactID && lease.id == pin.id && lease.url == pin.url)
        #expect(lease.content.sha256 == LocalMusicFixtures.hash(data) && lease.content.bytes == Int64(data.count))
        #expect(await store.leases[lease.id] == 2)
        try await store.removeLocalMusic(record.id, in: library)
        #expect(try await store.acquireLocalOriginalPlaybackLease(for: record.id, in: library) == nil)
        try await store.releasePlaybackLease(pin.id)
        #expect(await store.leases[lease.id] == 1)
        #expect(try Data(contentsOf: lease.url) == data)
        try await store.releasePlaybackLease(lease.id)
        #expect(await store.leases.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: lease.url.path))
    }

    @Test func generatedPCMUsesPlatformProbeAndProtectedByteIdenticalOriginal() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.wave(root); let original = try Data(contentsOf: source)
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        let batch = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        #expect(batch.state == .completed && batch.outcomes[0].disposition == .imported)
        let record = try #require(await store.localMusic(in: library).first)
        #expect(record.decoder.decodedFrames > 0 && record.decoder.decodedFrames <= 4_096)
        #expect(record.sourceFormat.codec == "lpcm" && record.sourceFormat.sampleRate == 44_100 && record.sourceFormat.channels == 1 && record.sourceFormat.bitDepth == 16)
        #expect(record.sourceFormat.container == "WAVE")
        #expect(record.metadata.artist == nil && record.artistOrigin == .unavailable)
        #expect(record.originalSHA256 == LocalMusicFixtures.hash(original))
        let lease = try #require(await store.acquireLocalMusicPlaybackLease(for: record.id, in: library))
        #expect(try Data(contentsOf: lease.url) == original)
        #expect(try Data(contentsOf: source) == original)
        #expect(try await store.localURL(for: record.id.mediaID) == nil)
        try await store.releasePlaybackLease(lease.id)
    }
    @Test func unsupportedPlatformInputCannotPublishReadyMusic() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.bytes(root, name: "pretend.flac")
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        let batch = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        #expect(batch.outcomes[0].disposition == .failed && batch.outcomes[0].error == .unsupportedDecoder)
        #expect(await store.localMusic(in: library).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Media").path).isEmpty)
    }
    @Test func exactDuplicatesReuseIdentityKeepBothAndColdReopenPreserveOccurrenceQueue() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.bytes(root)
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector())
        _ = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        let first = try #require(await store.localMusic(in: library).first)
        let repeatBatch = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        #expect(repeatBatch.outcomes[0].disposition == .alreadyPresent && repeatBatch.outcomes[0].recordingID == first.id)
        var keep = LocalMusicFixtures.policy; keep.duplicates = .keepBoth
        _ = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: keep)
        #expect(await store.localMusic(in: library).count == 2)
        var stale = first.track; stale.title = "Stale queue title"
        let a = QueueEntry(track: first.track, playbackPolicy: .automatic)
        let b = QueueEntry(track: stale, playbackPolicy: .downloadedOnly)
        let c = QueueEntry(track: first.track, playbackPolicy: .automatic)
        let queue = QueueSnapshot(entries: [a, b, c], currentID: b.id, position: 0.3)
        try await store.saveLocalMusicQueue(queue, in: library)
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.savedDeviceLibraryID() == library)
        let restored = await reopened.localMusicQueue(in: library)
        #expect(restored.entries.map(\.id) == [a.id, b.id, c.id])
        #expect(restored.entries.map(\.track) == [first.track, first.track, first.track])
        #expect(restored.entries.map(\.playbackPolicy) == [.automatic, .downloadedOnly, .automatic])
        #expect(restored.currentID == b.id)
        #expect(restored.position == queue.position)
        #expect(await reopened.localMusic(in: library).count == 2)
        #expect(await reopened.queue(account: first.id.mediaID.account).entries.isEmpty)
    }
    @Test func registryRejectsForgedOriginAndCanonicalizesQueueMetadata() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.bytes(root)
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector())
        _ = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        let record = try #require(await store.localMusic(in: library).first)
        var forged = record.track; forged.title = "Invented"; forged.parts = [.init(id: "secret", path: "/wrong?token=fixture")]
        let entry = QueueEntry(track: forged)
        try await store.saveLocalMusicQueue(.init(entries: [entry]), in: library)
        #expect(await store.localMusicQueue(in: library).entries[0].track == record.track)
        let nonexistent = LocalMusicID(libraryID: library, rawValue: UUID())
        #expect(await store.localMusicRecord(for: nonexistent.mediaID, in: library) == nil)
        var unknown = forged; unknown = Track(id: nonexistent.mediaID, title: "Unknown", artist: "Unknown", album: "Unknown")
        await #expect(throws: LocalMusicImportError.invalidLibrary) { try await store.saveLocalMusicQueue(.init(entries: [.init(track: unknown)]), in: library) }
        await #expect(throws: LocalMusicImportError.invalidLibrary) { try await store.acquireLocalMusicPlaybackLease(for: record.id, in: .init(rawValue: UUID())) }
    }
    @Test func removalWaitsForSharedLeaseAndExactReimportRestoresStableRecording() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.bytes(root)
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector())
        _ = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        let record = try #require(await store.localMusic(in: library).first)
        let other = try LocalMusicFixtures.bytes(root, name: "other.fixture", marker: 2)
        _ = try await store.importLocalMusic([other], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        let neighbour = try #require(await store.localMusic(in: library).first { $0.id != record.id })
        let rows = [QueueEntry(track: record.track, playbackPolicy: .automatic),
                    QueueEntry(track: neighbour.track, playbackPolicy: .downloadedOnly),
                    QueueEntry(track: record.track, playbackPolicy: .downloadedOnly)]
        let queue = QueueSnapshot(entries: rows, currentID: rows[2].id, position: 0.017)
        try await store.saveLocalMusicQueue(queue, in: library)
        let lease = try #require(await store.acquireLocalMusicPlaybackLease(for: record.id, in: library))
        try await store.removeLocalMusic(record.id, in: library)
        #expect(await store.localMusic(in: library).map(\.id) == [neighbour.id])
        #expect(await store.localMusicQueue(in: library) == queue)
        #expect(FileManager.default.fileExists(atPath: lease.url.path))
        let replacement = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        #expect(replacement.outcomes[0].recordingID == record.id)
        let restored = try #require(await store.localMusic(in: library).first { $0.id == record.id })
        #expect(restored.artifactID != record.artifactID && restored.id == record.id)
        try await store.releasePlaybackLease(lease.id)
        #expect(!FileManager.default.fileExists(atPath: lease.url.path))
        let after = await store.localMusicQueue(in: library)
        #expect(after.entries.map(\.playbackPolicy) == rows.map(\.playbackPolicy))
        #expect(after.entries.map(\.id) == rows.map(\.id))
        #expect(after.currentID == rows[2].id && after.position == 0.017)
        let reopened = try LibraryStore(root: root)
        let cold = await reopened.localMusicQueue(in: library)
        #expect(cold == queue)
    }
    @Test func boundedEmbeddedMaterialReopensFromOneOriginalAndExactEdition() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.bytes(root)
        let artwork = Data([1, 2, 3]); let lyrics = "Real fixture supplied lyrics\nSecond line"
        let inspector = LocalMusicFixtureInspector(result: LocalMusicFixtures.result(artwork: artwork, lyrics: lyrics))
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        await store.configureLocalMusicFixture(inspector: inspector)
        _ = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        let record = try #require(await store.localMusic(in: library).first)
        #expect(record.artwork?.sha256 == LocalMusicFixtures.hash(artwork))
        #expect(try await store.localMusicArtworkData(for: record.id, in: library) == artwork)
        #expect(try await store.localMusicEmbeddedLyrics(for: record.id, in: library) == lyrics)
        #expect(record.lyricsRecording.sourcePartID == record.originalSHA256)
        let manifest = try Data(contentsOf: root.appendingPathComponent("library-v1.json"))
        #expect(!String(decoding: manifest, as: UTF8.self).contains(lyrics))
        let changed = LocalMusicFixtureInspector(result: LocalMusicFixtures.result(artwork: Data([9]), lyrics: "Changed"))
        await store.configureLocalMusicFixture(inspector: changed)
        #expect(try await store.localMusicArtworkData(for: record.id, in: library) == nil)
        #expect(try await store.localMusicEmbeddedLyrics(for: record.id, in: library) == nil)
    }
}
