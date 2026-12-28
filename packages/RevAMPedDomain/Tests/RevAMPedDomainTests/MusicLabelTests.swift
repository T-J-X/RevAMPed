import Foundation
import Testing
@testable import RevAMPedDomain

struct MusicLabelTests {
    let locale = Locale(identifier: "en_US_POSIX")
    let quality = AudioQuality(codec: "flac", container: "flac", sampleRate: 96_000, bitDepth: 24, bitrateKbps: 2_300)

    private func song(title: String = "Signal", artist: String = "North", album: String = "Spring",
                      key: String = "one") -> Track {
        Track(id: .init(account: "fixture", server: "test", library: "music", key: key),
              title: title, artist: artist, album: album)
    }

    @Test func repeatedDisplayTitlesKeepArtistAlbumAndExactOccurrenceOrder() {
        let a = song()
        let b = song(artist: "South", key: "two")
        let c = song(album: "Winter", key: "three")
        let rows = [a, b, a, c].map { QueueEntry(track: $0, playbackPolicy: .downloadedOnly) }
        let order = [rows[1], rows[2], rows[3], rows[0]]
        let credits = order.map { SongCredit($0.track, untitled: "No title") }
        #expect(credits.map(\.spokenName) == [
            "Signal, South, Spring", "Signal, North, Spring",
            "Signal, North, Winter", "Signal, North, Spring",
        ])
        #expect(credits.map(\.detail) == ["South · Spring", "North · Spring", "North · Winter", "North · Spring"])
        #expect(credits[1] == credits[3])
        #expect(order[1].id != order[3].id)
        #expect(order.map(\.track) == [b, a, c, a])
        #expect(order.allSatisfy { $0.playbackPolicy == .downloadedOnly })
    }

    @Test func exactDeviceIdentifiersAndPathFragmentsAreNeverShownAsCredits() {
        let id = LocalMusicID(libraryID: .init(rawValue: UUID()), rawValue: UUID()).mediaID
        for value in [id.key, id.account.lowercased(), id.library, id.server,
                      "Track 1 /fixture/record/song.flac", "Album/Disc 1/song.flac", "mix ../fixture/song.flac",
                      "Version C:/fixture/track", "folder/track.M4A", "visit www.example.invalid",
                      "Track 1 (/fixture/record/song.flac)", "“/fixture/record/song.wav”",
                      "Album/Disc 1/song.flac (Live)", "Track [\(id.key)]",
                      "Artist (\(id.library.lowercased()))", "Piece 『/fixture/source』",
                      "In (/fixture/item)", #"Edit: "/fixture/folder""#, "(file:record)",
                      "Song — 『../folder』", "Album/song.OGG, bonus"] {
            let track = Track(id: id, title: value, artist: value, album: value)
            let credit = SongCredit(track, untitled: "No title")
            #expect(credit.title == "No title" && credit.artist == nil && credit.album == nil)
            #expect(credit.spokenName == "No title")
        }
    }

    @Test func slashesAndNamedTracksAreNotAlwaysLocations() {
        for value in ["AC/DC", "Night / Day", "A/B/C", "Side A: Live", "Album / Disc 1", "Signal",
                      "A/B (Live)", "AC/DC (Audio)", "Artist's Title", "04/12/2025", "A/orB.wavering"] {
            let credit = SongCredit(song(title: value, artist: value, album: value), untitled: "No title")
            #expect(credit.title == value && credit.artist == value && credit.album == value)
        }
        let plain = song(title: "one", artist: "fixture", album: "music")
        #expect(SongCredit(plain, untitled: "No title").spokenName == "one, fixture, music")
    }

    @Test func creditPreservesScriptsPunctuationAndLegitimateJoiners() {
        let raw = song(title: "  緑 · بخش  ", artist: "AC/DC", album: "Café 🧑‍🚀")
        let credit = SongCredit(raw, untitled: "No title")
        #expect(credit.spokenName == "緑 · بخش, AC/DC, Café 🧑‍🚀")
        #expect(raw.title == "  緑 · بخش  ")
        #expect(SongCredit(song(artist: "می‌روم"), untitled: "No title").artist == "می‌روم")
        #expect(SongCredit(song(artist: "Unknown Places"), untitled: "No title").artist == "Unknown Places")
    }

    @Test func unknownCreditsDoNotBecomeArtistOrAlbumClaims() {
        let blank = song(title: "  ", artist: "Unknown Artist", album: " UNKNOWN ALBUM ")
        let credit = SongCredit(blank, untitled: "Sans titre")
        #expect(credit.spokenName == "Sans titre")
        #expect(credit.detail == nil)
        #expect(SongCredit(song(artist: ""), untitled: "No title").detail == "Spring")
        #expect(SongCredit(song(album: ""), untitled: "No title").detail == "North")
        #expect(credit.artist == nil && credit.album == nil)
        #expect(SongCredit(song(artist: "", album: "Live"), untitled: "No title").spokenName == "Signal, Live")
        #expect(SongCredit(song(title: "Unknown", album: ""), untitled: "No title").title == "Unknown")
    }

    @Test func pathAndLinkTagsNeverBecomeCaptionsOrSpokenActions() {
        let unsuitable = ["/fixture/library/item", "C:/fixture/item", #"Z:\fixture\item"#,
                          #"\\share\item"#, "file:/music", "HTTPS://example.invalid/item",
                          "open https://example.invalid/song", "../music", "~/music",
                          "line\nfeed", "line\u{2028}feed", "\u{202E}cut", "\u{200D}",
                          String(repeating: "é", count: 513)]
        for value in unsuitable {
            let credit = SongCredit(song(title: value, artist: value, album: value), untitled: "No title")
            #expect(credit.spokenName == "No title")
            #expect(credit.artist == nil && credit.album == nil)
        }
        let boundary = String(repeating: "é", count: 512)
        #expect(SongCredit(song(title: boundary), untitled: "No title").title == boundary)
    }

    @Test func independentSettingsOnlyShowRequestedInlineFacts() {
        for options in 0...7 {
            let prefs = MusicLabelPreferences(showExplicit: options & 1 != 0, showQuality: options & 2 != 0,
                                              showCodec: options & 4 != 0)
            let shown = prefs.labels(advisory: .explicit, source: quality, locale: locale)
            #expect(shown.explicit == prefs.showExplicit)
            #expect(shown.codec == (prefs.showCodec ? "FLAC" : nil))
            #expect(shown.quality == (prefs.showQuality ? "24-bit · 96 kHz" : nil))
            #expect(shown.sourceText == nil || prefs.showQuality || prefs.showCodec)
            #expect(!prefs.labels(advisory: nil, source: nil).explicit)
            #expect(!prefs.labels(advisory: .clean, source: nil).explicit)
        }
        let defaults = MusicLabelPreferences().labels(advisory: .explicit, source: quality)
        #expect(defaults.explicit && defaults.sourceText == nil)
    }

    @Test func codecCannotComeFromContainerAndUnsupportedNumbersStayHidden() {
        let prefs = MusicLabelPreferences(showQuality: true, showCodec: true)
        let hints = AudioQuality(container: "flac", sampleRate: .nan, bitDepth: -2, bitrateKbps: 0)
        #expect(prefs.labels(advisory: nil, source: hints).sourceText == nil)
        let raw = AudioQuality(codec: "unsupported/path", sampleRate: .infinity, bitDepth: 99, bitrateKbps: 320)
        #expect(prefs.labels(advisory: nil, source: raw).sourceText == "320 kbps")
        let mixed = AudioQuality(codec: " .mp3 ", sampleRate: 44_100)
        #expect(prefs.labels(advisory: nil, source: mixed, locale: locale).sourceText == "MP3 · 44.1 kHz")
        let german = Locale(identifier: "de_DE")
        #expect(prefs.labels(advisory: nil, source: mixed, locale: german).quality == "44,1 kHz")
        #expect(prefs.labels(advisory: nil, source: .init(codec: "lpcm")).sourceText == "PCM")
        #expect(prefs.labels(advisory: nil, source: quality, locale: locale).sourceText == "FLAC · 24-bit · 96 kHz")
    }

    @Test func advisoryNeedsExplicitSourceEvidenceAndRoundTripsWithoutBreakingLegacyQueues() throws {
        #expect(ContentAdvisory(declaredText: " EXPLICIT ") == .explicit)
        #expect(ContentAdvisory(declaredText: "Clean") == .clean)
        for value in ["1", "4", "TV-14", "Unrated", "explicit version", "Non-explicit", "", "false"] {
            #expect(ContentAdvisory(declaredText: value) == nil)
        }
        let record = LocalMusicRecord(id: .init(libraryID: .init(rawValue: UUID()), rawValue: UUID()),
            artifactID: UUID(), originalSHA256: String(repeating: "a", count: 64), bytes: 900,
            displayFilename: "clean.wav", metadata: .init(title: "One", advisory: .explicit),
            sourceFormat: quality, decoder: .init(decodedFrames: 16, sampleRate: 96_000, channels: 2))
        #expect(record.track.advisory == .explicit)
        let entry = QueueEntry(track: record.track, playbackPolicy: .downloadedOnly)
        let encoded = try JSONEncoder().encode(entry)
        #expect(try JSONDecoder().decode(QueueEntry.self, from: encoded) == entry)
        var payload = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var track = try #require(payload["track"] as? [String: Any])
        track.removeValue(forKey: "advisory")
        payload["track"] = track
        let legacy = try JSONDecoder().decode(QueueEntry.self, from: JSONSerialization.data(withJSONObject: payload))
        #expect(legacy.track.advisory == nil && legacy.playbackPolicy == .downloadedOnly && legacy.id == entry.id)
        let metadata = try JSONDecoder().decode(LocalMusicMetadata.self, from: Data(#"{"genres":[]}"#.utf8))
        #expect(metadata.advisory == nil)
    }
}
