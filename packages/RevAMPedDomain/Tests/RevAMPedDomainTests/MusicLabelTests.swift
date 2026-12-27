import Foundation
import Testing
@testable import RevAMPedDomain

struct MusicLabelTests {
    let locale = Locale(identifier: "en_US_POSIX")
    let quality = AudioQuality(codec: "flac", container: "flac", sampleRate: 96_000, bitDepth: 24, bitrateKbps: 2_300)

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
