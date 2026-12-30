import Foundation
import PrismCore
import RevAMPedDomain
import Testing

struct PersonalDiscoveryTests {
    private let date = Date(timeIntervalSince1970: 20_000 * 86_400 + 14)

    private func id(_ key: String, person: String = "local", server: String = "s", library: String = "l") -> MediaID {
        MediaID(account: person, server: server, library: library, key: key)
    }

    private func track(_ key: String, artist: String? = nil, album: String? = nil,
                       genre: String? = nil, rating: Int? = nil) -> Track {
        Track(id: id(key), title: "Study \(key)", artist: artist ?? "Unknown", album: album ?? "Unknown",
              albumID: album.map { id($0) }, artistID: artist.map { id($0) }, year: 2026,
              genres: genre.map { [$0] } ?? [], rating: rating.flatMap { Rating(halfStars: $0) })
    }

    @Test func noEvidenceMeansNoInventedSuggestions() {
        let input = [track("a", artist: "r1", genre: "Ambient"), track("b", artist: "r1", genre: "Ambient")]
        #expect(PersonalDiscovery.recommendations(tracks: input, day: date).isEmpty)
        #expect(PersonalDiscovery.recommendations(tracks: input, favourites: [id("a", person: "other")]).isEmpty)
        #expect(PersonalDiscovery.recommendations(tracks: input, favourites: [id("a")], playlistOnly: true).isEmpty)
        #expect(PersonalDiscovery.recommendations(tracks: [track("a"), track("b")], seeds: [id("a")]).isEmpty)
    }

    @Test func clockSkewAndNonfiniteDatesCannotCreateAnAnchor() {
        let input = [track("a", artist: "r1"), track("b", artist: "r1")]
        for future in [date.addingTimeInterval(3600), Date(timeIntervalSince1970: .nan)] {
            let facts = [id("a"): DiscoveryListening(qualifyingPlays: 4, lastPlayed: future)]
            #expect(PersonalDiscovery.recommendations(tracks: input, history: facts, day: date).isEmpty)
        }
    }

    @Test func candidatesHaveVerifiableReasonsAndDistinctOccurrenceSemantics() {
        let seed = track("a", artist: "r1", album: "a1", genre: "Ambient")
        let album = track("b", artist: "r1", album: "a1")
        let artist = track("c", artist: "r1", album: "a2")
        let genre = track("d", artist: "r2", genre: " ámbient ")
        let set = [seed, album, seed, artist, genre, track("e"), album]
        let picks = PersonalDiscovery.recommendations(tracks: set, seeds: [seed.id], playlistOnly: true, day: date)
        #expect(picks.count == 3)
        #expect(picks.allSatisfy { $0.anchor == seed })
        #expect(picks.first { $0.id == album.id }?.reason == .album)
        #expect(picks.first { $0.id == artist.id }?.reason == .artist)
        #expect(picks.first { $0.id == genre.id }?.reason == .genre("ámbient"))
        #expect(Set(picks.prefix(2).map(\.track.artistID)).count == 2)
        #expect(picks.allSatisfy { !$0.explanation.isEmpty })
        #expect(set.filter { $0.id == album.id }.count == 2)
    }

    @Test func missingHistoryLowRatingsAndOfflineGatesStayIndependent() {
        let favourites: Set<MediaID> = [id("a")]
        let input = [track("a", artist: "r1"), track("b", artist: "r1", rating: 1),
                     track("c", artist: "r1"), track("d", artist: "r1"), track("e", rating: 9)]
        let picks = PersonalDiscovery.recommendations(tracks: input, favourites: favourites,
            excluding: [id("d")], offlineReady: [id("b"), id("c"), id("d")], offlineOnly: true, day: date)
        #expect(picks.map(\.id) == [id("c")])
        #expect(picks.first?.reason == .artist)
        #expect(PersonalDiscovery.recommendations(tracks: input, favourites: favourites, offlineOnly: true).isEmpty)
        let saved = PersonalDiscovery.recommendations(tracks: input, favourites: favourites, day: date)
        #expect(saved.first { $0.id == id("a") }?.reason == .favourite)
        #expect(saved.first { $0.id == id("e") }?.reason == .highlyRated)
        #expect(!saved.contains { $0.reason == .rediscover })
    }

    @Test func scopedHistoryIsBoundedAndNeverInterpretsUnknownAsUnplayed() {
        let input = [track("a"), track("b"), track("c"), track("d")]
        let past = date.addingTimeInterval(-31 * 86_400)
        let picks = PersonalDiscovery.recommendations(tracks: input, history: [
            id("a"): .init(qualifyingPlays: .max, lastPlayed: past),
            id("b"): .init(qualifyingPlays: 2),
            id("c"): .init(qualifyingPlays: 3, lastPlayed: date.addingTimeInterval(100)),
            id("d", library: "other"): .init(qualifyingPlays: 2, lastPlayed: past)
        ], day: date)
        #expect(picks.map(\.id) == [id("a")])
        #expect(picks.first?.reason == .rediscover)
    }

    @Test func mixedProfilesAndEditedDuplicateMetadataAreRejected() {
        let seed = track("a", artist: "r", rating: 9)
        for other in [id("b", person: "other"), id("b", server: "other"), id("b", library: "other"),
                      id(""), seed.id] {
            let foreign = Track(id: other, title: "Changed", artist: "r", album: "x", artistID: id("r"))
            #expect(PersonalDiscovery.recommendations(tracks: [foreign, seed]).isEmpty)
        }
        var forged = track("b", artist: "r")
        forged.artistID = id("r", person: "other")
        #expect(PersonalDiscovery.recommendations(tracks: [seed, forged], seeds: [seed.id]).isEmpty)
    }

    @Test func songMixRechecksEveryPartOfTheSelectedRecording() throws {
        var seed = track("seed", artist: "North")
        seed.parts = [.init(id: "main", path: "/study/main"),
                      .init(id: "other", path: "/study/Caf\u{e9}")]
        let related = track("related", artist: "North")
        let catalog = try #require(PersonalDiscovery.prepare([seed, related]))
        let measured = try #require(seed.retainedEdition(bytes: 512))
        func mix(_ selection: Track) -> [DiscoveryPick] {
            PersonalDiscovery.songMix(around: selection, in: catalog, retainedAnchor: measured,
                                      offlineReady: [seed.id], day: date)
        }
        #expect(mix(seed).map(\.id) == [related.id])
        #expect(mix(measured).first?.anchor == measured)
        for original in [seed, measured] {
            var changed = original
            changed.parts[1] = .init(id: "other", path: "/study/Cafe\u{301}")
            #expect(original == changed)
            #expect(PersonalDiscovery.prepare([original, changed]) == nil)
            #expect(mix(changed).isEmpty)
        }
    }

    @Test func partlessSelectionCannotBorrowAnotherRecordingKey() {
        let seed = track("Caf\u{e9}", artist: "North")
        let other = track("Cafe\u{301}", artist: "North")
        #expect(seed == other)
        #expect(PersonalDiscovery.prepare([seed, other]) == nil)
        #expect(PersonalDiscovery.songMix(around: other, tracks: [seed, track("related", artist: "North")],
                                          day: date).isEmpty)
    }

    @Test func visuallyIdenticalScopesCannotSupplyCatalogueRowsOrRelationships() {
        let owner = "Café", other = "Cafe\u{301}"
        let scope = id("a", person: owner, server: owner, library: owner)
        let seed = Track(id: scope, title: "One", artist: "North", album: "Unknown")
        for foreign in [id("b", person: other, server: owner, library: owner),
                        id("b", person: owner, server: other, library: owner),
                        id("b", person: owner, server: owner, library: other)] {
            let row = Track(id: foreign, title: "Two", artist: "North", album: "Unknown")
            #expect(PersonalDiscovery.prepare([seed, row]) == nil)
            var linked = seed
            linked.artistID = foreign
            #expect(!PersonalDiscovery.acceptsHistorySignal(for: linked, fact: .init(qualifyingPlays: 1),
                                                           favourite: false, day: date))
        }
    }

    // A single signal takes the dense set path with 2 rows and binary search with 32.
    @Test(arguments: [0, 30])
    func evidenceUsesTheExactStoredRecordingKey(_ extraRows: Int) throws {
        let seed = track("seed", artist: "North")
        let related = track("Café", artist: "North")
        let other = id("Cafe\u{301}")
        let rows = [seed, related] + (0..<extraRows).map { track("other-\($0)") }
        let catalog = try #require(PersonalDiscovery.prepare(rows))
        #expect(catalog.track(for: other) == nil)
        #expect(PersonalDiscovery.recommendations(in: catalog, favourites: [other], day: date).isEmpty)
        #expect(PersonalDiscovery.recommendations(in: catalog, seeds: [other], day: date).isEmpty)
        #expect(PersonalDiscovery.recommendations(in: catalog, history: [other: .init(qualifyingPlays: 2)],
                                                  day: date).isEmpty)
        #expect(PersonalDiscovery.songMix(around: seed, in: catalog, offlineReady: [other],
                                          offlineOnly: true, day: date).isEmpty)
        let saved = PersonalDiscovery.songMix(around: seed, in: catalog, excluding: [other],
                                               offlineReady: [related.id], offlineOnly: true, day: date)
        #expect(saved.map(\.id) == [related.id])
        let rated = PersonalDiscovery.recommendations(tracks: [track("Café", rating: 9)],
                                                       favourites: [other], day: date)
        #expect(rated.first?.reason == .highlyRated)
    }

    @Test func songMixCannotBorrowLengthEvidenceFromAnotherKey() throws {
        var seed = track("Café", artist: "North", rating: 1)
        seed.parts = [.init(id: "part", path: "/study/main")]
        let related = track("related", artist: "North")
        let other = id("Cafe\u{301}")
        let catalog = try #require(PersonalDiscovery.prepare([seed, related]))
        let measured = try #require(seed.retainedEdition(bytes: 512))
        #expect(PersonalDiscovery.songMix(around: measured, in: catalog, retainedAnchor: measured,
                                          offlineReady: [other], day: date).isEmpty)
        let picks = PersonalDiscovery.songMix(around: measured, in: catalog, retainedAnchor: measured,
                                               favourites: [other], offlineReady: [seed.id], day: date)
        #expect(picks.map(\.id) == [related.id])
        #expect(picks.first?.anchor == measured)
    }

    @Test func artistAndAlbumExplanationsRequireExactRelationshipKeys() {
        var seed = track("seed", artist: "North", album: "One")
        seed.artistID = id("Café")
        seed.albumID = id("Café")
        var other = track("other", artist: "North", album: "One")
        other.artistID = id("Cafe\u{301}")
        other.albumID = id("Cafe\u{301}")
        #expect(PersonalDiscovery.songMix(around: seed, tracks: [seed, other], day: date).isEmpty)
        var changed = seed
        changed.artistID = other.artistID
        #expect(!seed.matchesDiscoverySeed(changed, retained: nil))
        changed = seed
        changed.albumID = other.albumID
        #expect(!seed.matchesDiscoverySeed(changed, retained: nil))
        other.albumID = seed.albumID
        #expect(PersonalDiscovery.songMix(around: seed, tracks: [seed, other], day: date).first?.reason == .album)
    }

    @Test func stableWithinUTCDayIndependentOfInputPermutation() {
        let tracks = (0..<90).map { track("t\($0)", artist: "r\($0)", genre: "Jazz") }
        let id = tracks[0].id
        let first = PersonalDiscovery.recommendations(tracks: tracks, favourites: [id], day: date)
        let second = PersonalDiscovery.recommendations(tracks: tracks.reversed(), favourites: [id],
                                                       day: date.addingTimeInterval(86_380))
        #expect(first.count == 12)
        #expect(first == second)
        let tomorrow = PersonalDiscovery.recommendations(tracks: tracks, favourites: [id],
                                                        day: date.addingTimeInterval(86_400))
        #expect(first != tomorrow)
        #expect(PersonalDiscovery.recommendations(tracks: tracks, favourites: [id], limit: 0).isEmpty)
        #expect(PersonalDiscovery.recommendations(tracks: tracks, favourites: [id], limit: .max).count == 50)
    }

    @Test func boundedABIAvoidsPartialResults() {
        var output: [Int32] = [9, 9, 9, 9, 95]
        let rows: [Int32] = [1, 1, 1, 1, 2000, 1, 0, -1]
        #expect(prism_recommend_v1(rows, 1, 0, &output, 1) == 1)
        #expect(output[4] == 95)
        let before = output
        #expect(prism_recommend_v1(rows + rows, 2, 0, &output, 1) == -1)
        #expect(prism_recommend_v1(nil, 1, 0, &output, 1) == -1)
        #expect(prism_recommend_v1(rows, -1, 0, &output, 1) == -1)
        #expect(prism_recommend_v1(rows, 1, 0, &output, 51) == -1)
        #expect(prism_recommend_v1(rows, 1, -1, &output, 1) == -1)
        #expect(prism_recommend_v1(rows, 1, 0, nil, 1) == -1)
        #expect(output == before)
    }
}

extension PersonalDiscoveryTests {
    @Test func aMidnightCrossingDoesNotCompleteThirtyElapsedDays() {
        let original = track("one")
        let boundary = Date(timeIntervalSince1970: 20_000 * 86_400)
        func picks(age: Double) -> [DiscoveryPick] {
            PersonalDiscovery.recommendations(tracks: [original], history: [
                original.id: .init(qualifyingPlays: 2, lastPlayed: boundary.addingTimeInterval(-age))
            ], day: boundary)
        }
        #expect(picks(age: 29 * 86_400 + 1).isEmpty)
        #expect(picks(age: 30 * 86_400).first?.reason == .rediscover)
    }

    @Test func aNoonAnniversaryWaitsUntilTheNextDailyRotation() {
        let item = track("one")
        let midnight = Date(timeIntervalSince1970: 20_000 * 86_400)
        let fact = DiscoveryListening(qualifyingPlays: 2, lastPlayed: midnight.addingTimeInterval(-29.5 * 86_400))
        for hour in [1, 12, 23, 24] {
            let now = midnight.addingTimeInterval(Double(hour) * 3600)
            let available = PersonalDiscovery.acceptsHistorySignal(for: item, fact: fact, favourite: false, day: now)
            let picks = PersonalDiscovery.recommendations(tracks: [item], history: [item.id: fact], day: now)
            #expect(available == (hour == 24))
            #expect(picks.count == (hour == 24 ? 1 : 0))
        }
    }

    @Test func compilationArtistIDDoesNotOverrideIndependentCreditsOrPlaceholders() {
        let seed = track("seed", artist: "North", album: "One", genre: "Unknown")
        var other = track("other", artist: "South", album: "Two", genre: "Unknown")
        other.artistID = seed.artistID
        func picks(_ item: Track) -> [DiscoveryPick] {
            PersonalDiscovery.songMix(around: seed, tracks: [seed, item])
        }
        #expect(picks(other).isEmpty)
        other.artist = ""
        #expect(picks(other).isEmpty)
        other.albumID = seed.albumID
        other.album = "Unknown album"
        #expect(picks(other).isEmpty)
        other.album = "One"
        #expect(picks(other).first?.reason == .album)
    }
}

extension PersonalDiscoveryTests {
    @Test func metadataReuseNeverRetainsAnEarlierRequestsEvidence() throws {
        let all = (0..<128).map { index in
            track("song-\(index)", artist: "artist-\(index % 4)", album: "edition-\(index / 6)",
                  genre: "sound-\(index % 3)", rating: index == 1 ? 1 : nil)
        }
        let catalog = try #require(PersonalDiscovery.prepare(all + [all[1]]))
        let positive = Set([all[1].id])
        let sparse = PersonalDiscovery.recommendations(in: catalog, favourites: positive, day: date)
        #expect(!sparse.isEmpty && sparse.allSatisfy { $0.anchor == all[1] })
        #expect(PersonalDiscovery.recommendations(in: catalog, day: date).isEmpty)
        let saved = Set(all.prefix(64).map(\.id))
        let queued = Set(all.prefix(32).map(\.id))
        let picks = PersonalDiscovery.recommendations(in: catalog, favourites: positive, excluding: queued,
                                                      offlineReady: saved, offlineOnly: true, day: date)
        #expect(!picks.isEmpty && picks.allSatisfy { saved.contains($0.id) && !queued.contains($0.id) })
        #expect(PersonalDiscovery.recommendations(in: catalog, favourites: positive,
                                                 offlineOnly: true, day: date).isEmpty)
        let replay = PersonalDiscovery.recommendations(in: catalog, favourites: positive, day: date)
        #expect(replay == sparse)
        #expect(catalog.track(for: id("song-1", library: "other")) == nil)
        var stale = all[1]
        stale.title = "Not the current edition"
        #expect(PersonalDiscovery.songMix(around: stale, in: catalog).isEmpty)
    }
}
