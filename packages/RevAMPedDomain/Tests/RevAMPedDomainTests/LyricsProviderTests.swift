import Foundation
import Testing
@testable import RevAMPedDomain

@Suite struct LyricsProviderTests {
    private var recording: LyricsRecording { .init(mediaID: .init(account: "fictional-person", server: "fixture", library: "music", key: "song"), sourcePartID: "original-v1") }
    private func descriptor(title: String = "Fixture (Live)", album: String? = "Fixture Album") throws -> LyricsLookupDescriptor {
        try #require(.init(recording: recording, title: title, artist: "Fixture Artist", album: album, durationSeconds: 120))
    }
    @Test func exactMetadataUsesSecondsAndPreservesVersionQualifiers() throws {
        let value = try descriptor()
        #expect(value.matches(title: " Fixture (Live) ", artist: "FIXTURE ARTIST", album: "fixture album", duration: 122))
        #expect(!value.matches(title: "Fixture", artist: "Fixture Artist", album: "Fixture Album", duration: 120))
        #expect(!value.matches(title: "Fixture (Live)", artist: "Fixture Artist", album: "Fixture Album", duration: 122.001))
        #expect(!value.matches(title: "Fixture (Live)", artist: "Different Artist", album: "Fixture Album", duration: 120))
        #expect(!value.matches(title: "Fixture (Live)", artist: "Fixture Artist", album: "Different Album", duration: 120))
        #expect(!value.matches(title: "Fixture (Live)", artist: "Fixture Artist", album: nil, duration: 120))
    }
    @Test func optionalAlbumIsUnknownWhileMetadataFingerprintRetainsEveryInput() throws {
        let value = try descriptor(album: nil)
        #expect(value.matches(title: "Fixture (Live)", artist: "Fixture Artist", album: "Known Elsewhere", duration: 118))
        #expect(value.metadataFingerprint != (try descriptor()).metadataFingerprint)
        #expect(value.metadataFingerprint != (try descriptor(title: "Fixture (Remastered)", album: nil)).metadataFingerprint)
        #expect(value.metadataFingerprint.count == 64)
    }
    @Test(arguments: [0.0, 3600.001, Double.nan, .infinity, -.infinity])
    func unknownOrOutOfServiceDurationIsNotAQuery(duration: Double) {
        #expect(LyricsLookupDescriptor(recording: recording, title: "Fixture", artist: "Artist", album: nil, durationSeconds: duration) == nil)
    }
    @Test(arguments: ["", "Unknown Artist", "Unknown Album", "Imported music", "Untitled track", "bad\nvalue", String(repeating: "x", count: 2049)])
    func placeholdersControlsAndUnboundedMetadataAreNotLookupEvidence(value: String) {
        #expect(LyricsLookupDescriptor(recording: recording, title: "Fixture", artist: value, album: nil, durationSeconds: 120) == nil)
    }
    @Test func canonicalUnicodeMatchesWithoutDeletingPunctuation() throws {
        let value = try descriptor(title: "Café — Live")
        #expect(value.matches(title: "Cafe\u{301} — Live", artist: "Fixture Artist", album: "Fixture Album", duration: 120))
        #expect(!value.matches(title: "Cafe Live", artist: "Fixture Artist", album: "Fixture Album", duration: 120))
    }
    @Test func providerTextReusesActualTimedParserButCannotBecomeASuppliedDocument() throws {
        let value = try descriptor()
        let provenance = try #require(LyricsProviderProvenance(recordID: 1, fetchedAt: .now, descriptor: value))
        let content = try LyricsParser.parseProvider(text: "[offset:500]\n[00:02][00:01]Synthetic line\n[00:01]Translation", descriptor: value, format: .lrc, provenance: provenance)
        #expect(content.lines.map(\.id) == [1, 2, 0])
        #expect(content.activeCues(at: 0.5).map(\.text) == ["Synthetic line", "Translation"])
        #expect(content.provenance == .provider(provenance))
        #expect(content.recording == recording)
        let supplied = try LyricsParser.parse(text: "Synthetic plain", recording: recording, format: .plain)
        #expect(LyricsResolvedContent(supplied: supplied).provenance == .supplied(.userImport))
        #expect(LyricsResolvedContent(supplied: supplied).activeCues(at: 10).isEmpty)
    }
    @Test func providerTimestampAndProvenanceMustBelongToTheCapturedRecording() throws {
        let value = try descriptor(), other = try descriptor(title: "Different")
        let provenance = try #require(LyricsProviderProvenance(recordID: 1, fetchedAt: .now, descriptor: other))
        #expect(throws: LyricsError.invalidRecording) {
            try LyricsParser.parseProvider(text: "Synthetic", descriptor: value, format: .plain, provenance: provenance)
        }
        let right = try #require(LyricsProviderProvenance(recordID: 1, fetchedAt: .now, descriptor: value))
        #expect(throws: LyricsError.self) {
            try LyricsParser.parseProvider(text: "[02:02.001]Synthetic", descriptor: value, format: .lrc, provenance: right)
        }
        #expect(LyricsProviderProvenance(recordID: 0, fetchedAt: .now, descriptor: value) == nil)
    }
    @Test func clientIdentityIsExplicitBoundedAndCannotCarryHeaderInjection() throws {
        // Reserved example.invalid is used only in injected fixtures, never production configuration.
        let contact = try #require(URL(string: "https://example.invalid/fixture"))
        #expect(LyricsClientIdentity(name: "SyntheticFixture", version: "1", contactURI: contact)?.headerValue == "SyntheticFixture/1 (https://example.invalid/fixture)")
        #expect(LyricsClientIdentity(name: "bad\r\nAuthorization: secret", version: "1", contactURI: contact) == nil)
        #expect(LyricsClientIdentity(name: "Fixture", version: "1", contactURI: URL(string: "http://example.invalid")!) == nil)
        #expect(LyricsClientIdentity(name: "Fixture", version: "1", contactURI: URL(string: "https://user:password@example.invalid")!) == nil)
        #expect(LyricsClientIdentity(name: "Fixture", version: "1", contactURI: URL(string: "mailto:fixture@example.invalid?body=secret")!) == nil)
    }
}
