import Foundation
import Testing
@testable import RevAMPedDomain

struct LocalMusicModelTests {
    private func record(library: DeviceLibraryID = .init(rawValue: UUID()), metadata: LocalMusicMetadata = .init()) -> LocalMusicRecord {
        .init(id: .init(libraryID: library, rawValue: UUID()), artifactID: UUID(), originalSHA256: String(repeating: "a", count: 64),
              bytes: 100, displayFilename: "Same title.wav", metadata: metadata,
              sourceFormat: .init(codec: "lpcm", container: "WAVE", sampleRate: 44_100, bitDepth: 16, channels: 2),
              decoder: .init(decodedFrames: 4_096, sampleRate: 44_100, channels: 2))
    }
    @Test func deviceContextRoundTripsWithoutRemoteAuthorization() throws {
        let id = DeviceLibraryID(rawValue: UUID())
        let context = MusicLibraryContext.device(id)
        #expect(try JSONDecoder().decode(MusicLibraryContext.self, from: JSONEncoder().encode(context)) == context)
        #expect(record(library: id).id.mediaID.account != "owner")
    }
    @Test func knownTagsGroupWithinOneLibraryAndUnknownTagsNeverMergeByFilename() {
        let library = DeviceLibraryID(rawValue: UUID())
        let tags = LocalMusicMetadata(artist: "Artist", album: "Album", albumArtist: "Various", year: 2026)
        let first = record(library: library, metadata: tags); let second = record(library: library, metadata: tags)
        #expect(first.track.albumID == second.track.albumID)
        #expect(first.track.artistID == second.track.artistID)
        #expect(first.track.albumID != record(metadata: tags).track.albumID)
        #expect(record(library: library).track.albumID != record(library: library).track.albumID)
        #expect(record(library: library, metadata: .init(album: "Album")).track.albumID != record(library: library, metadata: .init(album: "Album")).track.albumID)
    }
    @Test func fasterProjectionPreservesExactVersionOneGroupingKeys() {
        let tags = LocalMusicMetadata(title: "Chimes", artist: " Artist ", album: "Album", albumArtist: "Various", year: 2026)
        let item = record(metadata: tags)
        let view = item.track
        #expect(view.id == item.id.mediaID && view.title == "Chimes")
        #expect(view.artistID?.key == "artist.652cd25742d90edaa84172d7b88ae1f6e2d9b7f8d6dbf917983beb0414844f54")
        #expect(view.albumID?.key == "album.8dad68f41a1d79c83003f52a98f0c1801536960de4bbed9a5b513bf737866b98")
        #expect(view.artistID?.account == view.id.account && view.albumID?.library == view.id.library)
    }
    @Test func groupingUsesFramedTagsAndCanonicalUnicodeRatherThanJoinedTitles() {
        let library = DeviceLibraryID(rawValue: UUID())
        #expect(record(library: library, metadata: .init(artist: "é", album: "Album")).track.albumID == record(library: library, metadata: .init(artist: "e\u{301}", album: "Album")).track.albumID)
        #expect(record(library: library, metadata: .init(artist: "c", album: "ab")).track.albumID != record(library: library, metadata: .init(artist: "bc", album: "a")).track.albumID)
    }
    @Test func projectionCarriesTruthfulFallbackAndNoPretendRemoteParts() {
        let value = record()
        #expect(value.titleOrigin == .filename && value.artistOrigin == .unavailable && value.albumOrigin == .unavailable)
        #expect(value.track.title == "Same title")
        #expect(value.track.parts.isEmpty && value.track.artworkPath == nil)
        #expect(value.lyricsRecording.sourcePartID == value.originalSHA256)
        #expect(value.lyricsRecording.isValid)
    }
    @Test func recordValidationRejectsBadSourceFactsAndUnboundedReferences() {
        let value = record()
        #expect(value.isValid)
        let invalid = LocalMusicRecord(id: value.id, artifactID: value.artifactID, originalSHA256: value.originalSHA256, bytes: value.bytes,
                                      displayFilename: "../secret.wav", metadata: .init(title: "Bad\u{0}title"), sourceFormat: .init(sampleRate: .infinity),
                                      decoder: value.decoder, artwork: .init(sha256: value.originalSHA256, bytes: 13 * 1_024 * 1_024))
        #expect(!invalid.isValid)
        #expect(!LocalMusicRecord.isSHA256(String(repeating: "A", count: 64)))
        #expect(!LocalMusicDecoderEvidence(decodedFrames: 0, sampleRate: 44_100, channels: 2).isValid)
        #expect(!LocalMusicDecoderEvidence(decodedFrames: 4_097, sampleRate: 44_100, channels: 2).isValid)
        #expect(!LocalMusicMetadata(trackNumber: 0).isValid)
    }
    @Test func missingAndRemovedRetainIdentityButCannotClaimPlayable() {
        var value = record(); let identity = value.id
        value.availability = .missing; #expect(!value.isPlayable && value.id == identity)
        value.availability = .removed; #expect(!value.isPlayable && value.id == identity)
    }
    @Test func policyBoundsAreResourceControlsAndErrorsAreSanitized() {
        #expect(LocalMusicImportPolicy().isValid)
        #expect(!LocalMusicImportPolicy(maximumFiles: 257).isValid)
        #expect(!LocalMusicImportPolicy(maximumFileBytes: 0).isValid)
        #expect(!LocalMusicImportPolicy(minimumFreeBytes: -1).isValid)
        #expect(LocalMusicImportError.protectedContent.localizedDescription.contains("Protected"))
        #expect(!LocalMusicImportError.accessUnavailable.localizedDescription.contains("file://"))
    }
}
