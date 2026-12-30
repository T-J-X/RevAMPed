import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import RevAMPedDomain
import Testing
import UniformTypeIdentifiers
@testable import ArtworkKit

@Suite("Device-local artwork and shared authority")
struct LocalArtworkTests {
    private func root() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "local-artwork-" + UUID().uuidString)
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func identity(_ data: Data, library: UUID = UUID(), recording: UUID = UUID()) throws -> LocalArtworkIdentity {
        try #require(LocalArtworkIdentity(libraryID: library, recordingID: recording, artworkRevision: digest(data)))
    }

    private func image(width: Int = 128, height: Int = 128, blue: Bool = false) throws -> Data {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                           bytesPerRow: width * 4, space: space,
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(try #require(CGColor(colorSpace: space, components: blue ? [0, 0, 1, 1] : [1, 0, 0, 1])))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func track(account: String = "fixture-person") -> Track {
        Track(id: MediaID(account: account, server: "fixture-server", library: "fixture-library", key: "one"),
              title: "Fixture", artist: "Fixture", album: "Fixture", artworkPath: "/library/metadata/one/thumb")
    }

    private func request() -> AuthorizedRequest {
        AuthorizedRequest(url: URL(string: "https://fixture.invalid/library/metadata/one/thumb")!, headers: [:])
    }

    private func diskBytes(_ directory: URL) -> Int {
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        return files.reduce(0) { result, value in
            guard let url = value as? URL, url.pathExtension == "png" else { return result }
            return result + ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    @Test func identityRequiresAsciiSHA256AndCanonicalizesCase() throws {
        let library = UUID(), recording = UUID()
        let hash = String(repeating: "a1", count: 32)
        let first = try #require(LocalArtworkIdentity(libraryID: library, recordingID: recording, artworkRevision: hash))
        #expect(LocalArtworkIdentity(libraryID: library, recordingID: recording, artworkRevision: hash.uppercased()) == first)
        for bad in ["", String(hash.dropFirst()), hash + "0", String(repeating: "g", count: 64),
                    String(repeating: "Ａ", count: 64), "/../" + String(repeating: "a", count: 60)] {
            #expect(LocalArtworkIdentity(libraryID: library, recordingID: recording, artworkRevision: bad) == nil)
        }
    }

    @Test func localKeysSeparateLibrariesRecordingsRevisionsAndPlexNamespaces() throws {
        let red = try image(), blue = try image(blue: true)
        let local = try identity(red)
        let key = ArtworkIdentity(local: local, pixelSize: 600)
        let peer = try identity(red, library: local.libraryID)
        let revised = try identity(blue, library: local.libraryID, recording: local.recordingID)
        let elsewhere = try identity(red, recording: local.recordingID)
        #expect(key != ArtworkIdentity(local: peer, pixelSize: 600))
        #expect(key != ArtworkIdentity(local: revised, pixelSize: 600))
        #expect(key != ArtworkIdentity(local: elsewhere, pixelSize: 600))
        #expect(key != ArtworkIdentity(local: local, pixelSize: 64))
        #expect(key.accountDirectory != ArtworkIdentity.accountDirectory(for: local.libraryID.uuidString))
        #expect(key.accountDirectory != ArtworkIdentity.accountDirectory(for: local.libraryDirectory))
        #expect(local.retentionDirectory == revised.retentionDirectory)
        #expect(key.resource.count == 64 && key.accountDirectory.count == 64)
        #expect(!key.filename.contains(local.libraryID.uuidString))
        #expect(ArtworkIdentity.digest(["ab", "c"]) != ArtworkIdentity.digest(["a", "bc"]))
    }

    @Test func realLocalInputIsVerifiedNormalizedAndResizedOffline() async throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = try image(width: 1024, height: 512), local = try identity(data)
        let store = ArtworkStore(root: directory)
        let normalized = try #require(await store.imageData(forLocal: local, data: data, pixelSize: 600))
        #expect(ArtworkDecoder.isValidThumbnail(normalized, pixelSize: 600))
        let smaller = try #require(await store.imageData(forLocal: local, data: nil, pixelSize: 64))
        #expect(ArtworkDecoder.isValidThumbnail(smaller, pixelSize: 64))
        #expect(await store.imageData(forLocal: local, data: nil, pixelSize: 0) != nil)
        #expect(digest(data) == local.artworkRevision)
        #expect(data != normalized)
    }

    @Test func mismatchedDataCannotUseOrPoisonCachedImagePaletteOrRetention() async throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let red = try image(), blue = try image(blue: true), local = try identity(red)
        let store = ArtworkStore(root: directory)
        let expected = try #require(await store.imageData(forLocal: local, data: red))
        #expect(await store.imageData(forLocal: local, data: blue) == nil)
        #expect(await store.palette(forLocal: local, source: track().id, data: blue) == nil)
        #expect(await store.retainLocalArtwork(forLocal: local, data: blue) == false)
        #expect(await store.imageData(forLocal: local, data: nil) == expected)
    }

    @Test func corruptOversizedAndOverDimensionInputsNeverBecomeCached() async throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ArtworkStore(root: directory)
        let invalid = [Data("not an image".utf8), Data(repeating: 0, count: ArtworkDecoder.maximumInputBytes + 1),
                       try image(width: ArtworkDecoder.maximumSourceDimension + 1, height: 1)]
        for data in invalid {
            let local = try identity(data)
            #expect(await store.imageData(forLocal: local, data: data) == nil)
            #expect(await store.imageData(forLocal: local, data: nil) == nil)
        }
        #expect(diskBytes(directory) == 0)
    }

    @Test func realPaletteUsesSampledRevisionAndRebindsRequestedRecording() async throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = try image(width: 1024, height: 512), local = try identity(data)
        let store = ArtworkStore(root: directory)
        let source = track().id
        let palette = try #require(await store.palette(forLocal: local, source: source, data: data))
        #expect(palette.primary.red > 0.99 && palette.primary.blue < 0.01)
        #expect(palette.source == source)
        let thumbnail = try #require(await store.imageData(forLocal: local, data: nil, pixelSize: 600))
        #expect(palette.artworkRevision == digest(thumbnail))
        #expect(palette.artworkRevision != local.artworkRevision)
        let sibling = MediaID(account: source.account, server: source.server, library: source.library, key: "other-projection")
        let rebound = try #require(await store.palette(forLocal: local, source: sibling, data: nil))
        #expect(rebound.source == sibling && rebound.primary == palette.primary)
        #expect(rebound.artworkRevision == palette.artworkRevision)
    }

    @Test(arguments: [false, true])
    func alternateSizePreservesPendingAndCachedLocalPalette(cold: Bool) async throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try image(width: 1600, height: 800)
        let local = try identity(original), source = track().id
        let gate = FirstLocalResultGate<ArtworkPalette?>()
        let store = ArtworkStore(root: directory, maxMemoryBytes: 1_048_576, maxDiskBytes: 1_048_576,
            paletteExtractor: { data, source in
                await gate.holdFirst(await ArtworkPaletteExtractor.extract(from: data, source: source))
            }, loader: { _, _ in nil })
        if cold {
            let prior = ArtworkStore(root: directory)
            let saved = try #require(await prior.imageData(forLocal: local, data: original, pixelSize: 600))
            try #require(await store.imageData(forLocal: local, data: nil, pixelSize: 600) == saved)
        }
        let pending = Task { await store.palette(forLocal: local, source: source, data: cold ? nil : original) }
        await gate.waitUntilStarted()
        // Now Playing asks for a larger cover while the 600 px palette is being extracted.
        let cover = await store.imageData(forLocal: local, data: original, pixelSize: 1200)
        await gate.finish()
        let palette = try #require(await pending.value)
        let sampled = try #require(await store.imageData(forLocal: local, data: nil, pixelSize: 600))
        let larger = try #require(cover)
        #expect(larger != sampled)
        #expect(palette.artworkRevision == digest(sampled))
        #expect(palette.source == source && palette.primary.red > 0.99)

        // A subsequent size miss must also preserve an already cached palette.
        #expect(await store.imageData(forLocal: local, data: original, pixelSize: 1600) != nil)
        #expect(await store.palette(forLocal: local, source: source, data: nil) == palette)
        #expect(await gate.calls == 1)
    }

    @Test func alternateSizeReplacementRetiresColdPaletteEvenAfterOriginalReturns() async throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let red = try image(), blue = try image(blue: true), original = try identity(red)
        let replacement = try identity(blue, library: original.libraryID, recording: original.recordingID)
        let source = track().id, gate = FirstLocalResultGate<ArtworkPalette?>()
        let prior = ArtworkStore(root: directory)
        let saved = try #require(await prior.imageData(forLocal: original, data: red, pixelSize: 600))
        let store = ArtworkStore(root: directory, maxMemoryBytes: 1_048_576, maxDiskBytes: 1_048_576,
            paletteExtractor: { data, source in
                await gate.holdFirst(await ArtworkPaletteExtractor.extract(from: data, source: source))
            }, loader: { _, _ in nil })
        try #require(await store.imageData(forLocal: original, data: nil, pixelSize: 600) == saved)
        let pending = Task { await store.palette(forLocal: original, source: source, data: nil) }
        await gate.waitUntilStarted()
        #expect(await store.imageData(forLocal: replacement, data: blue, pixelSize: 1200) != nil)
        #expect(await store.imageData(forLocal: original, data: red, pixelSize: 1200) != nil)
        await gate.finish()
        #expect(await pending.value == nil)
        let current = try #require(await store.palette(forLocal: original, source: source, data: nil))
        #expect(current.artworkRevision == digest(saved))
        #expect(await gate.calls == 2)
    }

    @Test func localAndPlexCachesHaveIndependentClearScopesAndColdOfflineReads() async throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = try image(), local = try identity(data), other = try identity(data)
        let plexTrack = track(account: local.libraryID.uuidString)
        let store = ArtworkStore(root: directory, maxMemoryBytes: 1_048_576, maxDiskBytes: 1_048_576) { _, _ in data }
        #expect(await store.imageData(for: plexTrack, request: request()) != nil)
        let expected = try #require(await store.imageData(forLocal: local, data: data))
        #expect(await store.imageData(forLocal: other, data: data) != nil)
        await store.clear(account: plexTrack.id.account)
        #expect(await store.imageData(forLocal: local, data: nil) == expected)
        let cold = ArtworkStore(root: directory)
        #expect(await cold.imageData(forLocal: local, data: nil) == expected)
        #expect(await cold.imageData(for: plexTrack, request: nil) == nil)
        #expect(await store.imageData(for: plexTrack, request: request()) != nil)
        await store.clearLocalLibrary(local.libraryID)
        #expect(await store.imageData(forLocal: local, data: nil) == nil)
        #expect(await store.imageData(forLocal: other, data: nil) != nil)
        #expect(await store.imageData(for: plexTrack, request: nil) != nil)
    }

    @Test func plexAndLocalEntriesCompeteWithinOneMemoryAndDiskBudget() async throws {
        let data = try image(), normalized = try #require(ArtworkDecoder.thumbnail(data, pixelSize: 600))
        let budget = max(data.count, normalized.count)
        for disk in [false, true] {
            let directory = root()
            defer { try? FileManager.default.removeItem(at: directory) }
            let local = try identity(data)
            let store = ArtworkStore(root: directory, maxMemoryBytes: disk ? 0 : budget, maxDiskBytes: disk ? budget : 0) { _, _ in data }
            #expect(await store.imageData(for: track(), request: request()) != nil)
            #expect(await store.imageData(forLocal: local, data: data) != nil)
            #expect(await store.imageData(for: track(), request: nil) == nil)
            #expect(await store.imageData(forLocal: local, data: nil) != nil)
            #expect(diskBytes(directory) <= (disk ? budget : 0))
        }
    }

    @Test func retainedLocalArtSurvivesColdEvictionAndReleaseAffectsOnlyItsRecording() async throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = try image(width: 512, height: 512), local = try identity(data), peer = try identity(data, library: local.libraryID)
        let normalized = try #require(ArtworkDecoder.thumbnail(data, pixelSize: 1000))
        let store = ArtworkStore(root: directory, maxMemoryBytes: 0, maxDiskBytes: 0, maxRetainedBytes: normalized.count * 2)
        #expect(await store.retainLocalArtwork(forLocal: local, data: data))
        #expect(await store.retainLocalArtwork(forLocal: peer, data: data))
        let cold = ArtworkStore(root: directory, maxMemoryBytes: 0, maxDiskBytes: 0)
        #expect(await cold.imageData(forLocal: local, data: nil, pixelSize: 64) != nil)
        await cold.releaseLocalArtwork(forLocal: local)
        #expect(await cold.imageData(forLocal: local, data: nil, pixelSize: 64) == nil)
        #expect(await cold.imageData(forLocal: peer, data: nil, pixelSize: 64) != nil)
    }

    @Test func sharedRetentionBudgetNeverEvictsPlexOrAnotherDeviceRecording() async throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = try image(), local = try identity(data), peer = try identity(data)
        let normalized = try #require(ArtworkDecoder.thumbnail(data, pixelSize: 1000))
        let budget = max(data.count, normalized.count)
        let store = ArtworkStore(root: directory, maxMemoryBytes: 0, maxDiskBytes: 0, maxRetainedBytes: budget) { _, _ in data }
        #expect(await store.retainArtwork(for: track(), request: request()))
        #expect(await store.retainLocalArtwork(forLocal: local, data: data) == false)
        #expect(await store.imageData(for: track(), request: nil) != nil)
        await store.releaseArtwork(for: track())
        #expect(await store.retainLocalArtwork(forLocal: local, data: data))
        #expect(await store.retainLocalArtwork(forLocal: peer, data: data) == false)
        #expect(await store.imageData(forLocal: local, data: nil) != nil)
        #expect(diskBytes(directory) <= budget)
    }

    @Test func localAndPlexPalettesShareTheExistingFixedBound() async throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = try image(), local = try identity(data)
        let store = ArtworkStore(root: directory, maxMemoryBytes: 0, maxDiskBytes: 0) { _, _ in data }
        var oldest: Track?
        for index in 0..<128 {
            var item = track()
            item.artworkPath = "/covers/\(index)"
            if index == 0 { oldest = item }
            let request = AuthorizedRequest(url: URL(string: "https://fixture.invalid/covers/\(index)")!, headers: [:])
            #expect(await store.palette(for: item, request: request) != nil)
        }
        #expect(await store.palette(forLocal: local, source: track().id, data: data) != nil)
        #expect(await store.palette(for: try #require(oldest), request: nil) == nil)
        #expect(await store.palette(forLocal: local, source: track().id, data: nil) != nil)
        await store.clearMemory()
        #expect(await store.palette(forLocal: local, source: track().id, data: nil) == nil)
    }

    @Test func revisionReplacesOnlyItsOwnRetainedArtAndOldRevisionIsNotServed() async throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let red = try image(), blue = try image(blue: true), old = try identity(red)
        let current = try identity(blue, library: old.libraryID, recording: old.recordingID)
        let store = ArtworkStore(root: directory, maxMemoryBytes: 0, maxDiskBytes: 0)
        #expect(await store.retainLocalArtwork(forLocal: old, data: red))
        #expect(await store.retainLocalArtwork(forLocal: current, data: blue))
        #expect(await store.imageData(forLocal: old, data: nil) == nil)
        let cold = ArtworkStore(root: directory, maxMemoryBytes: 0, maxDiskBytes: 0)
        #expect(await cold.imageData(forLocal: old, data: nil) == nil)
        #expect(await cold.imageData(forLocal: current, data: nil) != nil)
    }

    @Test func libraryClearFencesDecodedLateImageAndRetention() async throws {
        for retain in [false, true] {
            let directory = root()
            defer { try? FileManager.default.removeItem(at: directory) }
            let data = try image(), local = try identity(data), gate = FirstLocalResultGate<Data?>()
            let store = ArtworkStore(root: directory, maxMemoryBytes: 1_048_576, maxDiskBytes: 1_048_576, localDecoder: { data, size, revision in
                await gate.holdFirst(await ArtworkTransport.decode(data: data, pixelSize: size, expectedRevision: revision))
            }, loader: { _, _ in nil })
            let pending = Task { () -> Bool in
                if retain { return await store.retainLocalArtwork(forLocal: local, data: data) }
                return await store.imageData(forLocal: local, data: data) != nil
            }
            await gate.waitUntilStarted()
            await store.clearLocalLibrary(local.libraryID)
            await gate.finish()
            #expect(await pending.value == false)
            #expect(await store.imageData(forLocal: local, data: nil) == nil)
            #expect(diskBytes(directory) == 0)
        }
    }

    @Test func revisionSupersedesACompletedButDelayedDecode() async throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let red = try image(), blue = try image(blue: true), old = try identity(red)
        let current = try identity(blue, library: old.libraryID, recording: old.recordingID)
        let gate = FirstLocalResultGate<Data?>()
        let store = ArtworkStore(root: directory, maxMemoryBytes: 1_048_576, maxDiskBytes: 1_048_576, localDecoder: { data, size, revision in
            await gate.holdFirst(await ArtworkTransport.decode(data: data, pixelSize: size, expectedRevision: revision))
        }, loader: { _, _ in nil })
        let pending = Task { await store.imageData(forLocal: old, data: red) }
        await gate.waitUntilStarted()
        let expected = try #require(await store.imageData(forLocal: current, data: blue))
        await gate.finish()
        #expect(await pending.value == nil)
        #expect(await store.imageData(forLocal: current, data: nil) == expected)
        #expect(await store.imageData(forLocal: old, data: nil) == nil)
    }

    @Test func cancelledConsumerCannotPublishEvenWhenDecoderFinishes() async throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = try image(), local = try identity(data), gate = FirstLocalResultGate<Data?>()
        let store = ArtworkStore(root: directory, maxMemoryBytes: 1_048_576, maxDiskBytes: 1_048_576, localDecoder: { data, size, revision in
            await gate.holdFirst(await ArtworkTransport.decode(data: data, pixelSize: size, expectedRevision: revision))
        }, loader: { _, _ in nil })
        let pending = Task { await store.imageData(forLocal: local, data: data) }
        await gate.waitUntilStarted()
        pending.cancel()
        await gate.finish()
        #expect(await pending.value == nil)
        #expect(await store.imageData(forLocal: local, data: nil) == nil)
        #expect(diskBytes(directory) == 0)
    }

    @Test func mismatchedConsumerCannotJoinValidFlightAndPlexClearDoesNotCancelIt() async throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = try image(), other = try image(blue: true), local = try identity(data), gate = FirstLocalResultGate<Data?>()
        let store = ArtworkStore(root: directory, maxMemoryBytes: 1_048_576, maxDiskBytes: 0, localDecoder: { data, size, revision in
            await gate.holdFirst(await ArtworkTransport.decode(data: data, pixelSize: size, expectedRevision: revision))
        }, loader: { _, _ in nil })
        let pending = Task { await store.imageData(forLocal: local, data: data) }
        await gate.waitUntilStarted()
        #expect(await store.imageData(forLocal: local, data: other) == nil)
        await store.clear(account: local.libraryID.uuidString)
        await gate.finish()
        #expect(await pending.value != nil)
        #expect(await gate.calls == 1)
    }

    @Test func invalidDifferentRevisionCannotSupersedeAcceptedImagePaletteOrRetention() async throws {
        for operation in LocalAcceptedOperation.allCases {
            let directory = root()
            defer { try? FileManager.default.removeItem(at: directory) }
            let red = try image(), blue = try image(blue: true), accepted = try identity(red)
            let rejected = try identity(blue, library: accepted.libraryID, recording: accepted.recordingID)
            let imageGate = FirstLocalResultGate<Data?>(), paletteGate = FirstLocalResultGate<ArtworkPalette?>()
            let store = ArtworkStore(root: directory, maxMemoryBytes: 1_048_576, maxDiskBytes: 1_048_576,
                                     paletteExtractor: { data, source in
                let result = await ArtworkPaletteExtractor.extract(from: data, source: source)
                return operation == .palette ? await paletteGate.holdFirst(result) : result
            }, localDecoder: { data, size, revision in
                let result = await ArtworkTransport.decode(data: data, pixelSize: size, expectedRevision: revision)
                return operation == .palette ? result : await imageGate.holdFirst(result)
            }, loader: { _, _ in nil })
            let source = track().id
            let pending = Task { () -> Bool in
                switch operation {
                case .image: return await store.imageData(forLocal: accepted, data: red) != nil
                case .palette: return await store.palette(forLocal: accepted, source: source, data: red) != nil
                case .retention: return await store.retainLocalArtwork(forLocal: accepted, data: red)
                }
            }
            if operation == .palette { await paletteGate.waitUntilStarted() }
            else { await imageGate.waitUntilStarted() }
            // A different valid-looking revision is claimed, but these are the old red bytes.
            #expect(await store.imageData(forLocal: rejected, data: red) == nil)
            #expect(await store.palette(forLocal: rejected, source: source, data: red) == nil)
            #expect(await store.retainLocalArtwork(forLocal: rejected, data: red) == false)
            if operation == .palette { await paletteGate.finish() }
            else { await imageGate.finish() }
            #expect(await pending.value)
            #expect(await store.imageData(forLocal: accepted, data: nil) != nil)
            #expect(await store.imageData(forLocal: rejected, data: nil) == nil)
        }
    }

    @Test func invalidNewOwnerAtCapacityCannotEvictHeldAcceptedWork() async throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let red = try image(), blue = try image(blue: true), accepted = try identity(red)
        let gate = FirstLocalResultGate<Data?>()
        let store = ArtworkStore(root: directory, maxMemoryBytes: 1_048_576, maxDiskBytes: 0, localDecoder: { data, size, revision in
            await gate.holdFirst(await ArtworkTransport.decode(data: data, pixelSize: size, expectedRevision: revision))
        }, loader: { _, _ in nil })
        let pending = Task { await store.imageData(forLocal: accepted, data: red) }
        await gate.waitUntilStarted()
        for _ in 0..<127 {
            #expect(await store.imageData(forLocal: try identity(red, library: accepted.libraryID), data: red) != nil)
        }
        let rejectedOwner = try identity(blue, library: accepted.libraryID)
        #expect(await store.imageData(forLocal: rejectedOwner, data: red) == nil)
        await gate.finish()
        #expect(await pending.value != nil)
        #expect(await store.imageData(forLocal: accepted, data: nil) != nil)
    }

    @Test func cancelledValidationCannotSupersedeHeldAcceptedRevision() async throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let red = try image(), blue = try image(blue: true), accepted = try identity(red)
        let cancelled = try identity(blue, library: accepted.libraryID, recording: accepted.recordingID)
        let imageGate = FirstLocalResultGate<Data?>(), validationGate = FirstLocalResultGate<Bool>()
        let store = ArtworkStore(root: directory, maxMemoryBytes: 1_048_576, maxDiskBytes: 0, localDecoder: { data, size, revision in
            await imageGate.holdFirst(await ArtworkTransport.decode(data: data, pixelSize: size, expectedRevision: revision))
        }, localValidator: { data, revision in
            let result = await LocalArtworkIdentity.matches(data, expectedRevision: revision)
            return revision == cancelled.artworkRevision ? await validationGate.holdFirst(result) : result
        }, loader: { _, _ in nil })
        let pending = Task { await store.imageData(forLocal: accepted, data: red) }
        await imageGate.waitUntilStarted()
        let replacement = Task { await store.imageData(forLocal: cancelled, data: blue) }
        await validationGate.waitUntilStarted()
        replacement.cancel()
        await validationGate.finish()
        #expect(await replacement.value == nil)
        await imageGate.finish()
        #expect(await pending.value != nil)
        #expect(await store.imageData(forLocal: accepted, data: nil) != nil)
        #expect(await store.imageData(forLocal: cancelled, data: nil) == nil)
    }

    @Test func olderValidationCannotRevertLaterAcceptedRevisionEvenAtCapacity() async throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let red = try image(), blue = try image(blue: true), old = try identity(red)
        let current = try identity(blue, library: old.libraryID, recording: old.recordingID)
        let gate = FirstLocalResultGate<Bool>()
        let store = ArtworkStore(root: directory, maxMemoryBytes: 1_048_576, maxDiskBytes: 0, localValidator: { data, revision in
            let result = await LocalArtworkIdentity.matches(data, expectedRevision: revision)
            return revision == old.artworkRevision ? await gate.holdFirst(result) : result
        }, loader: { _, _ in nil })
        let pending = Task { await store.imageData(forLocal: old, data: red) }
        await gate.waitUntilStarted()
        let expected = try #require(await store.imageData(forLocal: current, data: blue))
        // These accepted owners exercise eviction while the older validation still waits.
        for _ in 0..<128 {
            #expect(await store.imageData(forLocal: try identity(blue, library: old.libraryID), data: blue) != nil)
        }
        await gate.finish()
        #expect(await pending.value == nil)
        #expect(await store.imageData(forLocal: current, data: nil) == expected)
        #expect(await store.imageData(forLocal: old, data: nil) == nil)
    }

    @Test func releaseFencesLateRetentionWithoutRemovingAnotherRecording() async throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = try image(), local = try identity(data), peer = try identity(data, library: local.libraryID)
        let gate = FirstLocalResultGate<Data?>()
        let store = ArtworkStore(root: directory, maxMemoryBytes: 0, maxDiskBytes: 0, localDecoder: { data, size, revision in
            await gate.holdFirst(await ArtworkTransport.decode(data: data, pixelSize: size, expectedRevision: revision))
        }, loader: { _, _ in nil })
        let pending = Task { await store.retainLocalArtwork(forLocal: local, data: data) }
        await gate.waitUntilStarted()
        #expect(await store.retainLocalArtwork(forLocal: peer, data: data))
        await store.releaseLocalArtwork(forLocal: local)
        await gate.finish()
        #expect(await pending.value == false)
        #expect(await store.imageData(forLocal: local, data: nil) == nil)
        #expect(await store.imageData(forLocal: peer, data: nil) != nil)
    }

    @Test func clearAndRevisionChangeFenceLateActualPaletteExtraction() async throws {
        for clear in [false, true] {
            let directory = root()
            defer { try? FileManager.default.removeItem(at: directory) }
            let red = try image(), blue = try image(blue: true), old = try identity(red)
            let current = try identity(blue, library: old.libraryID, recording: old.recordingID)
            let gate = FirstLocalResultGate<ArtworkPalette?>()
            let store = ArtworkStore(root: directory, maxMemoryBytes: 1_048_576, maxDiskBytes: 1_048_576, paletteExtractor: { data, source in
                await gate.holdFirst(await ArtworkPaletteExtractor.extract(from: data, source: source))
            }, loader: { _, _ in nil })
            let source = track().id
            let pending = Task { await store.palette(forLocal: old, source: source, data: red) }
            await gate.waitUntilStarted()
            if clear { await store.clearLocalLibrary(old.libraryID) }
            else {
                let updated = try #require(await store.palette(forLocal: current, source: source, data: blue))
                #expect(updated.primary.blue > 0.99)
            }
            await gate.finish()
            #expect(await pending.value == nil)
            #expect(await store.palette(forLocal: old, source: source, data: nil) == nil)
        }
    }

    @Test func oneExistingWorkerGateLimitsFourOperationsAndCancelsWaitingWork() async throws {
        let data = try image(), revision = digest(data), workers = ArtworkWorkers(), gate = LocalWorkerGate()
        var tasks: [Task<Data?, Never>] = []
        for _ in 0..<4 {
            tasks.append(Task {
                await workers.run {
                    await gate.hold(await ArtworkTransport.decode(data: data, pixelSize: 64, expectedRevision: revision))
                }
            })
        }
        await gate.waitForFour()
        let fifth = Task { await workers.run { await gate.hold(data) } }
        for _ in 0..<1000 {
            if await workers.queuedOperationCount == 1 { break }
            await Task.yield()
        }
        #expect(await workers.queuedOperationCount == 1)
        fifth.cancel()
        #expect(await fifth.value == nil)
        #expect(await workers.queuedOperationCount == 0)
        #expect(await gate.calls == 4)
        await gate.finish()
        for task in tasks { #expect(await task.value != nil) }
        #expect(await gate.calls == 4)
        #expect(await workers.run(data: data, pixelSize: 64, expectedRevision: revision) != nil)
        #expect(await workers.run(data: data, pixelSize: 64, expectedRevision: String(repeating: "0", count: 64)) == nil)
    }
}

private enum LocalAcceptedOperation: CaseIterable, Sendable { case image, palette, retention }

private actor FirstLocalResultGate<Value: Sendable> {
    private var value: Value?
    private var completion: CheckedContinuation<Value, Never>?
    private var started: [CheckedContinuation<Void, Never>] = []
    private(set) var calls = 0

    func holdFirst(_ result: Value) async -> Value {
        calls += 1
        if calls > 1 { return result }
        value = .some(result)
        return await withCheckedContinuation { continuation in
            completion = continuation
            started.forEach { $0.resume() }
            started.removeAll()
        }
    }

    func waitUntilStarted() async {
        if calls > 0 { return }
        await withCheckedContinuation { started.append($0) }
    }

    func finish() {
        guard let value else { return }
        completion?.resume(returning: value)
        completion = nil
    }
}

private actor LocalWorkerGate {
    private var held: [(Data?, CheckedContinuation<Data?, Never>)] = []
    private var started: [CheckedContinuation<Void, Never>] = []
    private(set) var calls = 0

    func hold(_ data: Data?) async -> Data? {
        calls += 1
        return await withCheckedContinuation { continuation in
            held.append((data, continuation))
            if calls >= 4 { started.forEach { $0.resume() }; started.removeAll() }
        }
    }

    func waitForFour() async {
        if calls >= 4 { return }
        await withCheckedContinuation { started.append($0) }
    }

    func finish() {
        for (data, continuation) in held { continuation.resume(returning: data) }
        held.removeAll()
    }
}
