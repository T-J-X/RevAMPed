import Foundation
import Testing
@testable import RevAMPedDomain

@Suite("Local music search")
struct MusicSearchTests {
    private func song(_ key: String = "1", title: String = "Snow in June") -> Track {
        let id = MediaID(account: "test", server: "scope", library: "music", key: key)
        let quality = AudioQuality(codec: "FLAC", container: "ogg", sampleRate: 96_000, bitDepth: 24)
        return Track(id: id, title: title, artist: "Café Arcade", album: "Morning Rooms", year: 2026,
                     genres: ["Jazz", "Modern classical"], artworkPath: "/do-not-index-cover",
                     parts: [.init(id: "opaque-part", path: "/do-not-index-audio", quality: quality)])
    }

    @Test(arguments: ["Snow cafe", "ARCADE 2026", "ｍｏｒｎｉｎｇ jazz", "artist:\"Café Arcade\" genre:jazz",
                      "artist:cafe album:rooms title:June", "year:2020-2026 genre:“modern classical”",
                      "Year:2026 codec:FlAc", "format:OGG Snow", "2026 \n Classical", "FLAC JUNE", "   "])
    func combinesKnownFactsWithoutReordering(_ text: String) {
        #expect(MusicSearchQuery(text).matches(song()))
    }

    @Test(arguments: ["title:rooms", "artist:June", "genre:arcade", "year:2027-2030", "year:2026-2021",
                      "year:0", "year:+2026", "year:99999", "year:202", "year:abc", "codec:ogg", "codec:fla",
                      "format:wave", "do-not-index-cover", "opaque-part", "do-not-index-audio",
                      "\"June Café\"", "genre:\"Jazz Modern\"", "artist:cafe snow missing"])
    func cannotMatchUnknownOrWrongFields(_ text: String) {
        #expect(!MusicSearchQuery(text).matches(song()))
    }

    @Test func normalizedMatchesHandleLongRepeatedPrefixesAndUnicode() async throws {
        let samples = [song("1", title: "Café déjà vu"), song("2", title: "별빛"),
                       song("3", title: String(repeating: "a", count: 512) + "b"), song("4", title: "L’été 🏔️")]
        let index = MusicSearchIndex(), scope = UUID()
        for (n, word) in ["cafe deja", "별빛".decomposedStringWithCanonicalMapping,
                          String(repeating: "a", count: 80) + "b", "été 🏔️"].enumerated() {
            let query = MusicSearchQuery(word.split(separator: " ").map { "title:" + $0 }.joined(separator: " "))
            #expect(try await index.matching(samples, query: query, scope: scope) == [samples[n]])
            #expect(samples.filter { query.matches($0) } == [samples[n]])
        }
        #expect(!MusicSearchQuery("genre:\"Jazz\u{1f}Modern\"").matches(samples[0]))
    }

    @Test func fallbackLabelsAreNotSearchableArtistOrAlbumFacts() {
        var value = song()
        value.artist = "Unknown Artist"
        value.album = "Unknown album"
        #expect(!MusicSearchQuery("unknown").matches(value))
        value.artistID = value.id
        #expect(MusicSearchQuery("artist:unknown").matches(value))
        #expect(!MusicSearchQuery("album:unknown").matches(value))
        #expect(MusicSearchQuery("  genre:“modern    classical”  ").matches(value))
    }

    @Test func inspectedDeviceFormatStaysSeparateFromTheTrack() async throws {
        var local = song()
        local.parts = []
        let index = MusicSearchIndex()
        let scope = UUID()
        let query = MusicSearchQuery("codec:lpcm format:wave")
        #expect(try await index.matching([local], query: query, scope: scope).isEmpty)
        let facts = AudioQuality(codec: "LPCM", container: "WAVE")
        let actual = try await index.matching([local], query: query, scope: scope, inspected: [local.id: facts])
        #expect(actual == [local] && actual.first?.parts.isEmpty == true)
        #expect(try await index.matching([local], query: query, scope: scope).isEmpty)
        #expect(!MusicSearchQuery("codec:FLAC").matches(song(), quality: .init()))
    }

    @Test func returnedRowsAlwaysComeFromTheCurrentInput() async throws {
        let scope = UUID(), index = MusicSearchIndex(rowLimit: 2)
        let songs = (0..<100).map { song(String($0)) }
        let ordered = [songs[3], songs[1], songs[3], songs[8]] + songs
        let query = MusicSearchQuery("Jazz")
        #expect(try await index.matching(ordered, query: query, scope: scope) == ordered)
        #expect(await index.indexedRows == 2)
        var updated = songs[9]
        updated.rating = .init(halfStars: 9)
        var changed = songs[0]
        changed.genres = ["Folk"]
        let new = try await index.matching([changed, updated], query: query, scope: scope)
        #expect(new == [updated])
        #expect(try await index.matching([changed], query: query, scope: UUID()).isEmpty)
        #expect(await index.indexedRows == 1)
        await index.reset()
        #expect(await index.indexedRows == 0)
    }

    @Test func capacityLimitsCacheWorkWithoutTruncatingResultsOrQueries() async throws {
        let index = MusicSearchIndex(tagByteLimit: 4)
        let tracks = [song(), song("2")]
        #expect(try await index.matching(tracks, query: .init("Snow"), scope: UUID()) == tracks)
        #expect(await index.indexedRows == 0)
        for longQuery in [String(repeating: "snow ", count: 33), String(repeating: "é", count: 257)] {
            let query = MusicSearchQuery(longQuery)
            #expect(query.isTooLong && !query.isEmpty && !query.matches(song()))
            #expect(try await index.matching(tracks, query: query, scope: UUID()).isEmpty)
        }
        #expect(MusicSearchQuery("snow morning").matches(playlistTitle: "Morning snow"))
        #expect(!MusicSearchQuery("codec:flac").matches(playlistTitle: "codec:flac"))
    }

    @Test func retainedScopeUsesTheSavedEditionAndNeverRequestsStreaming() async throws {
        let index = MusicSearchIndex(), scope = UUID()
        let saved = song(), other = song("2")
        var live = song(title: "A new version")
        live.parts = [.init(id: "new", path: "/replacement", quality: .init(codec: "alac"))]
        let foreign = Track(id: .init(account: "another", server: "s", library: "m", key: "x"),
                            title: "Snow", artist: "A", album: "B", parts: other.parts)
        let online = try await index.search(.server(account: "test", tracks: [live, foreign, other], retained: [saved, other],
                                                    downloadedOnly: false), query: .init("cafe"), scope: scope)
        #expect(online.matches == [live, other])
        #expect(online.downloadedIDs == [other.id])
        #expect(online.playbackPolicy == .automatic)
        let offline = try await index.search(.server(account: "test", tracks: [live, other, foreign],
                                                     retained: [foreign, other, saved], downloadedOnly: true),
                                             query: .init("title:snow"), scope: scope)
        #expect(offline.searchedCount == 2 && offline.playbackPolicy == .downloadedOnly)
        #expect(offline.matches == [other, saved])
        #expect(offline.matches == offline.playableMatches)
        #expect(offline.downloadedIDs == [saved.id, other.id])
        let ambiguous = try await index.search(.server(account: "test", tracks: [live], retained: [saved, live],
                                                       downloadedOnly: true), query: .init("cafe"), scope: scope)
        #expect(ambiguous.matches.isEmpty && ambiguous.playbackPolicy == .downloadedOnly)
    }

    @Test(arguments: [false, true])
    func searchAndDownloadsRequireExactProfileBytes(_ offline: Bool) async throws {
        let index = MusicSearchIndex(), scope = UUID()
        let profile = "Caf\u{e9}", other = "Cafe\u{301}"
        func row(_ account: String, _ key: String, _ title: String) -> Track {
            Track(id: .init(account: account, server: "source", library: "music", key: key),
                  title: title, artist: "Café", album: "Study", parts: song().parts)
        }
        let first = row(profile, "1", "First"), last = row(profile, "2", "Last")
        let collision = row(other, "1", "Foreign alias"), foreign = row(other, "3", "Foreign")
        #expect(first.id == collision.id)
        let rows = [foreign, last, collision, row(profile, "", "Missing key"), first]
        let result = try await index.search(.server(account: profile, tracks: rows, retained: rows,
                                                    downloadedOnly: offline), query: .init("artist:cafe"), scope: scope)
        #expect(result.searchedCount == 2)
        #expect(result.matches == [last, first])
        #expect(result.playableMatches == result.matches)
        #expect(result.downloadedIDs == [first.id, last.id])
        #expect(result.playbackPolicy == (offline ? .downloadedOnly : .automatic))
        #expect(MusicSearchLibrary.downloadedIDs(in: [foreign], retained: [foreign], account: profile).isEmpty)
    }

    @Test(arguments: ["server", "library", "key"])
    func equalTextCannotShareABadgeAcrossDistinctRecordings(_ field: String) {
        func row(_ changed: Bool) -> Track {
            func value(_ component: String) -> String { changed && field == component ? "e\u{301}" : "\u{e9}" }
            let id = MediaID(account: "test", server: value("server"), library: value("library"), key: value("key"))
            return Track(id: id, title: "Study", artist: "Fixture", album: "Collection", parts: song().parts)
        }
        let saved = row(false), alias = row(true)
        #expect(saved.id == alias.id)
        #expect(MusicSearchLibrary.downloadedIDs(in: [saved, saved], retained: [saved], account: "test") == [saved.id])
        for rows in [[saved, alias], [alias, saved]] {
            #expect(MusicSearchLibrary.downloadedIDs(in: rows, retained: [saved], account: "test").isEmpty)
        }
    }

    @Test func deviceSearchUsesInspectedCodecAndKeepsUnavailableRowsOutOfTheQueue() async throws {
        let index = MusicSearchIndex(), scope = UUID()
        let id = DeviceLibraryID(rawValue: UUID())
        func make(_ library: DeviceLibraryID, _ status: LocalMusicAvailability) -> LocalMusicRecord {
            LocalMusicRecord(id: .init(libraryID: library, rawValue: UUID()), artifactID: UUID(),
                             originalSHA256: String(repeating: "a", count: 64), bytes: 1000, displayFilename: "A.wav",
                             metadata: .init(title: "Same", artist: "Café", album: "Weather", genres: ["Jazz"]),
                             sourceFormat: .init(codec: "LPCM", container: "WAVE", sampleRate: 48_000, bitDepth: 24, channels: 2),
                             decoder: .init(decodedFrames: 32, sampleRate: 48_000, channels: 2), availability: status)
        }
        let here = make(id, .ready), missing = make(id, .missing), other = make(.init(rawValue: UUID()), .ready)
        let records = [other, missing, here]
        for only in [true, false] {
            let result = try await index.search(.device(library: id, tracks: records.map(\.track), records: records,
                                                        availableOnly: only), query: .init("cafe codec:lpcm format:wave"), scope: scope)
            #expect(result.playableMatches == [here.track])
            #expect(result.matches == (only ? [here.track] : [missing.track, here.track]))
            #expect(result.searchedCount == (only ? 1 : 2))
            #expect(result.downloadedIDs.isEmpty && result.playbackPolicy == .automatic)
        }
    }

    @Test func aDeviceFilenameIsForDisplayOnlyAndNeverBecomesIndexedMetadata() async throws {
        let id = DeviceLibraryID(rawValue: UUID()), scope = UUID()
        let record = LocalMusicRecord(id: .init(libraryID: id, rawValue: UUID()), artifactID: UUID(),
                                      originalSHA256: String(repeating: "b", count: 64), bytes: 1000,
                                      displayFilename: "Unindexed-Label.wav", metadata: .init(artist: "Known Artist"),
                                      sourceFormat: .init(codec: "lpcm", container: "wave"),
                                      decoder: .init(decodedFrames: 8, sampleRate: 48_000, channels: 2))
        let track = record.track
        let query = MusicSearchQuery("unindexed")
        #expect(track.title == "Unindexed-Label")
        #expect(!query.matches(track, excludingDisplayTitle: true))
        let index = MusicSearchIndex()
        let device = MusicSearchLibrary.device(library: id, tracks: [track], records: [record], availableOnly: false)
        #expect(try await index.search(device, query: query, scope: scope).matches.isEmpty)
        #expect(try await index.search(device, query: .init("artist:known"), scope: scope).matches == [track])
        #expect(try await index.matching([track], query: query, scope: scope) == [track])
        #expect(try await index.matching([track], query: query, scope: scope, excludingDisplayTitles: [track.id]).isEmpty)
    }

    @Test func cancelledSearchCannotPublishPartialHits() async throws {
        let index = MusicSearchIndex(), tracks = [song()]
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await index.matching(tracks, query: .init("Snow"), scope: UUID())
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(await index.indexedRows == 0)
    }
}
