import Foundation
import Testing
import RevAMPedDomain
@testable import DailyListening

/// Mirrors the shape of the native design study without files, accounts or player access.
@Suite("Listen recommendations")
struct DailyListeningTests {
    private let scope = PlexLibraryScope(account: "study", server: "server", library: "library")
    private let day = PersonalDiscovery.dayNumber(Date(timeIntervalSince1970: 1_747_459_200))

    private func id(_ key: String, account: String = "study", server: String = "server",
                    library: String = "library") -> MediaID {
        MediaID(account: account, server: server, library: library, key: key)
    }

    private func track(_ index: Int, _ identity: MediaID? = nil, parts: Bool = true, rating: Int? = nil) -> Track {
        let album = index / 3
        return Track(id: identity ?? id("track-\(album)-\(index % 3)"), title: "Study \(index)",
                     artist: "Artist \(album)", album: "Album \(album)", albumID: id("album-\(album)"),
                     artistID: id("artist-\(album)"), year: 2026, genres: ["Synthetic study"],
                     parts: parts ? [.init(id: "p\(index)", path: "/synthetic")] : [],
                     rating: rating.flatMap(Rating.init(halfStars:)))
    }

    private func request(_ catalogue: [Track], current: MediaID? = nil, queued: [QueueEntry] = [],
                         saved: [Track] = [], offline: Bool = false, playlists: [MusicPlaylist] = []) -> DailyLibrary {
        DailyLibrary(scope: .plex(scope), tracks: catalogue, records: [], retained: saved, playlists: playlists,
                     devicePlaylists: [], queue: queued, current: current, downloadsOnly: offline, day: day)
    }

    @Test func requestedMixNeverUsesUnrelatedLikesOrListeningHistoryAsItsReason() async {
        let seed = track(0, rating: 1)
        let related = track(1)
        let queued = track(2)
        var unrelated = track(5, rating: 10)
        unrelated.genres = ["Different"]
        var study = request([unrelated, seed, related, queued, track(8, rating: 1)],
                            current: unrelated.id, queued: [.init(track: queued)])
        study.mixAnchor = seed
        study.history = [unrelated.id: .init(qualifyingPlays: 12,
            lastPlayed: Date(timeIntervalSince1970: Double(day - 50) * 86_400))]
        let result = await study.prepare(favourites: [unrelated.id])
        #expect(result.basis == .songMix(seed.title))
        #expect(result.picks.map(\.track) == [related])
        #expect(result.picks.first?.anchor == seed)
        #expect(result.picks.first?.reason == .album)
        #expect(study.playbackPolicy == .automatic)
    }

    @Test func mixRetainsDownloadScopeAndRejectsReplacedOrForeignAnchors() async {
        let tracks = (0..<18).map { track($0) }
        var mix = request(tracks, queued: [.init(track: tracks[0]), .init(track: tracks[2])],
                          saved: Array(tracks.prefix(6)), offline: true)
        mix.mixAnchor = tracks[0]
        let result = await mix.prepare(favourites: [tracks[11].id])
        #expect(result.picks.count == 4 && result.hasDownloads)
        #expect(mix.playbackPolicy == .downloadedOnly)
        #expect(Set(result.picks.map(\.id)) == Set([tracks[1].id, tracks[3].id, tracks[4].id, tracks[5].id]))
        var changed = tracks[0]
        changed.parts = [.init(id: "new", path: "/changed")]
        mix.mixAnchor = changed
        #expect(await mix.prepare(favourites: [tracks[3].id]).picks.isEmpty)
        mix.mixAnchor = track(0, id("foreign", account: "other"))
        let invalid = await mix.prepare(favourites: [tracks[0].id])
        #expect(invalid.picks.isEmpty && invalid.basis == nil)
    }

    @Test func deviceMixUsesRegistryAndKeepsUnavailableCopiesOut() async {
        let library = DeviceLibraryID(rawValue: UUID())
        let records = [record(library), record(library), record(library, .removed), record(library, .missing)]
        var mixed = DailyLibrary(scope: .device(library), tracks: records.map(\.track), records: records, retained: [],
            playlists: [], devicePlaylists: [], queue: [], current: nil, downloadsOnly: false, day: day)
        mixed.mixAnchor = records[0].track
        #expect(await mixed.prepare(favourites: []).picks.map(\.id) == [records[1].id.mediaID])
        mixed.mixAnchor = records[3].track
        #expect(await mixed.prepare(favourites: []).picks.isEmpty)
    }

    @Test func stableOrderedReasonsExcludeQueuedSongs() async {
        let tracks = (0..<18).map { track($0) }
        let queue = tracks.prefix(3).map { QueueEntry(track: $0) }
        let study = request(tracks, current: tracks[0].id, queued: queue, saved: Array(tracks.prefix(9)))
        let online = await study.prepare(favourites: [])
        #expect(online.hasDownloads)
        #expect(study.playbackPolicy == .automatic)
        #expect(online.picks.count == 12)
        #expect(online.basis == .current(tracks[0].title))
        #expect(online.picks.allSatisfy { $0.anchor.id == tracks[0].id && !$0.explanation.isEmpty })
        #expect(Set(online.picks.map(\.id)).isDisjoint(with: Set(queue.map(\.track.id))))
        let repeated = await study.prepare(favourites: [])
        #expect(repeated.picks == online.picks)
    }

    @Test func downloadedPicksCannotFallBackToStreaming() async {
        let tracks = (0..<18).map { track($0) }
        let queue = tracks.prefix(3).map { QueueEntry(track: $0) }
        let retained = Array(tracks.prefix(9))
        let study = request(tracks, current: tracks[0].id, queued: queue, saved: retained, offline: true)
        let offline = await study.prepare(favourites: [])
        #expect(study.playbackPolicy == .downloadedOnly)
        #expect(offline.picks.count == 6)
        #expect(offline.picks.allSatisfy { retained.contains($0.track) })
        let removed = request(tracks, current: tracks[0].id, queued: queue, offline: true)
        #expect(study != removed)
        let gone = await removed.prepare(favourites: [])
        #expect(gone.picks.isEmpty && !gone.hasDownloads)
    }

    @Test func partialCatalogueRetainsSavedSongsButNeverSubstitutesAnotherEdition() async {
        let songs = (0..<9).map { track($0) }
        var corrected = songs[1]
        corrected.title += " (corrected)"
        corrected.rating = Rating(halfStars: 8)
        var replacement = songs[2]
        replacement.parts = [.init(id: "different", path: "/new")]
        let study = request([songs[0], corrected, replacement], saved: songs, offline: true)
        let mix = await study.prepare(favourites: [songs[0].id])
        #expect(mix.hasDownloads)
        #expect(mix.picks.contains { $0.track == corrected })
        #expect(mix.picks.contains { $0.id == songs[8].id })
        #expect(!mix.picks.contains { $0.id == replacement.id })
        let savedOnly = await request([], saved: songs, offline: true).prepare(favourites: [songs[0].id])
        #expect(savedOnly.hasDownloads && !savedOnly.picks.isEmpty)
        let ambiguous = await request(songs, saved: songs + [replacement], offline: true).prepare(favourites: [songs[0].id])
        #expect(ambiguous.picks.isEmpty)
    }

    @Test func noSyntheticColdStartOrCrossLibrarySignals() async {
        let tracks = (0..<18).map { track($0) }
        let cold = await request(tracks).prepare(favourites: [])
        #expect(cold.picks.isEmpty)
        let noPart = track(18, parts: false)
        let foreign = [track(0, id("other", account: "x")), track(1, id("server", server: "x")),
                       track(2, id("library", library: "x"))]
        let filtered = await request([tracks[0], noPart] + foreign, current: tracks[0].id, saved: foreign)
            .prepare(favourites: [])
        #expect(filtered.picks.isEmpty && !filtered.hasDownloads)
        let none = await request(tracks).prepare(favourites: [foreign[0].id])
        #expect(none.picks.isEmpty)
    }

    @Test func plexScopeAndPlaylistOwnerUseExactProviderBytes() async {
        let selected = PlexLibraryScope(account: "K", server: "K", library: "K")
        let alias = "\u{212A}" // Kelvin sign compares equal to K in Swift.
        #expect(alias == "K")
        func study(_ source: PlexLibraryScope, owner: String = "K", host: String = "K") -> DailyLibrary {
            func scoped(_ key: String) -> MediaID {
                id(key, account: source.account, server: source.server, library: source.library)
            }
            let songs = [0, 1].map { index in
                var song = track(index, scoped("song-\(index)"))
                song.albumID = scoped("album")
                song.artistID = scoped("artist")
                return song
            }
            // An authored Plex playlist may span music sections on the same server.
            let playlist = MusicPlaylist(id: id("list", account: owner, server: host, library: "playlists"),
                title: "Study", entries: [.init(id: "1", track: songs[0])])
            return DailyLibrary(scope: .plex(selected), tracks: songs, records: [], retained: songs,
                playlists: [playlist], devicePlaylists: [], queue: [], current: nil, downloadsOnly: true, day: day)
        }
        let valid = await study(selected).prepare(favourites: [])
        #expect(valid.hasDownloads && valid.basis == .playlists && valid.picks.count == 1)
        for source in [PlexLibraryScope(account: alias, server: "K", library: "K"),
                       PlexLibraryScope(account: "K", server: alias, library: "K"),
                       PlexLibraryScope(account: "K", server: "K", library: alias)] {
            let foreign = await study(source).prepare(favourites: [])
            #expect(!foreign.hasDownloads && foreign.picks.isEmpty)
        }
        for foreign in [study(selected, owner: alias), study(selected, host: alias)] {
            let ignored = await foreign.prepare(favourites: [])
            #expect(ignored.hasDownloads && ignored.picks.isEmpty)
        }
    }

    @Test func equivalentTextCannotTransferAFavouriteOrListeningHistory() async {
        let song = track(0, id("K"))
        let alias = id("\u{212A}")
        #expect(song.id == alias && !song.id.hasSameSource(as: alias))
        var study = request([song, track(1)])
        let fact = DiscoveryListening(qualifyingPlays: 3)
        study.history = [alias: fact]
        let foreign = await study.prepare(favourites: [alias])
        #expect(foreign.picks.isEmpty && foreign.basis == nil)
        let favourite = await study.prepare(favourites: [song.id])
        #expect(favourite.basis == .favourites)
        study.history = [song.id: fact]
        let history = await study.prepare(favourites: [alias])
        #expect(history.basis == .history)
    }

    @Test func authoredMembershipCountsOnceAndNeverUsesSmartMembership() async {
        let tracks = [track(0), track(1)]
        var playlist = MusicPlaylist(id: id("playlist"), title: "Study",
                                     entries: [.init(id: "1", track: tracks[0]), .init(id: "2", track: tracks[0])])
        let seeded = await request(tracks, playlists: [playlist]).prepare(favourites: [])
        #expect(seeded.picks.map(\.id) == [tracks[1].id])
        #expect(seeded.basis == .playlists)
        playlist.isSmart = true
        let smart = await request(tracks, playlists: [playlist]).prepare(favourites: [])
        #expect(smart.picks.isEmpty)
    }

    @Test func stalePlaylistAndCurrentEditionsCannotSeedAReplacement() async {
        let songs = [track(0), track(1)]
        var previous = songs[0]
        previous.parts = [.init(id: "replaced", path: "/other")]
        let playlist = MusicPlaylist(id: id("playlist"), title: "History",
                                     entries: [.init(id: "a", track: previous)])
        var library = request(songs, current: previous.id, playlists: [playlist])
        library.currentEdition = previous
        let stale = await library.prepare(favourites: [])
        #expect(stale.picks.isEmpty && stale.basis == nil)
        library.currentEdition = songs[0]
        #expect(await library.prepare(favourites: []).picks.map(\.id) == [songs[1].id])
    }

    @Test func dailyRequestRetiresAChangedAlbumAndItsIdenticalReturn() async {
        var anchor = track(0), related = track(1)
        anchor.artistID = nil
        related.artistID = nil
        anchor.genres = []
        related.genres = []
        anchor.albumID = id("Caf\u{e9}")
        related.albumID = anchor.albumID
        var changed = related
        changed.albumID = id("Cafe\u{301}")
        #expect(related == changed)

        let entry = QueueEntry(track: anchor)
        func snapshot(_ item: Track, revision: UUID) -> DailyLibrary {
            var result = request([anchor, item], current: anchor.id, queued: [entry])
            result.catalogRevision = revision
            return result
        }
        let revision = UUID()
        let original = snapshot(related, revision: revision)
        let refreshed = snapshot(changed, revision: UUID())
        let restored = snapshot(related, revision: UUID())
        #expect(original == snapshot(related, revision: revision))
        #expect(original != refreshed && original != restored)
        let before = await original.prepare(favourites: [])
        #expect(before.picks.map(\.track) == [related] && before.picks.first?.reason == .album)
        #expect(await refreshed.prepare(favourites: []).picks.isEmpty)
        #expect(await restored.prepare(favourites: []).picks == before.picks)
    }

    @Test func songMixMenuRequiresItsOriginalVisitAndPublication() {
        let visit = UUID(), publication = UUID()
        let menu = SongMixRequest(track: track(0), contextID: visit, catalogRevision: publication, retainedOnly: false)
        #expect(menu.matchesPublication(contextID: visit, catalogRevision: publication))
        #expect(!menu.matchesPublication(contextID: visit, catalogRevision: UUID()))
        #expect(!menu.matchesPublication(contextID: UUID(), catalogRevision: publication))
    }

    @Test func measuredCopyCanStartAMixWhenTheServerOmittedSizeButCannotHideAConflict() async throws {
        let songs = [track(0), track(1)]
        let measured = try #require(songs[0].retainedEdition(bytes: 8_864))
        var mix = request(songs, saved: [measured, songs[1]], offline: true)
        mix.mixAnchor = measured
        let selection = await mix.prepare(favourites: [])
        #expect(selection.picks.map(\.id) == [songs[1].id])
        #expect(selection.picks.first?.anchor == measured)
        var partial = request([], saved: [measured, songs[1]], offline: true)
        partial.mixAnchor = songs[0]
        let savedOnly = await partial.prepare(favourites: [])
        #expect(savedOnly.picks.first?.anchor == songs[0])
        mix.mixAnchor = songs[0].retainedEdition(bytes: 8_866)
        #expect(await mix.prepare(favourites: []).picks.isEmpty)
        var changed = songs
        changed[1] = try #require(songs[1].retainedEdition(bytes: 8_866))
        let second = try #require(songs[1].retainedEdition(bytes: 8_864))
        var conflict = request(changed, saved: [measured, second], offline: true)
        conflict.mixAnchor = songs[0]
        #expect(await conflict.prepare(favourites: []).picks.isEmpty)
    }

    @Test func currentSavedSongUsesVerifiedLengthWithoutBorrowingAnEdition() async throws {
        let songs = [track(0), track(1)]
        let measured = try #require(songs[0].retainedEdition(bytes: 8_864))
        func picks(_ current: Track, saved: [Track]) async -> DailyLibrary.Selection {
            var study = request(songs, current: current.id, queued: [.init(track: current)], saved: saved)
            study.currentEdition = current
            return await study.prepare(favourites: [])
        }
        let valid = await picks(measured, saved: [measured])
        #expect(valid.picks.map(\.id) == [songs[1].id])
        #expect(valid.basis == .current(songs[0].title))
        #expect(await picks(measured, saved: []).picks.isEmpty)
        let wrongSize = try #require(songs[0].retainedEdition(bytes: 8_866))
        #expect(await picks(wrongSize, saved: [measured]).picks.isEmpty)
        var renamed = measured
        renamed.title = "Different title"
        #expect(await picks(renamed, saved: [measured]).picks.isEmpty)
        var otherVersion = measured
        otherVersion.parts = [.init(id: "p0", path: "/synthetic", size: 8_864, mediaVersionID: "301")]
        #expect(await picks(otherVersion, saved: [measured]).picks.isEmpty)
    }

    @Test func explicitPreferencesTakePrecedenceOverTheCurrentTrack() async {
        let tracks = [track(0), track(1)]
        let liked = await request(tracks, current: tracks[1].id).prepare(favourites: [tracks[0].id])
        #expect(!liked.picks.isEmpty)
        #expect(liked.basis == .favourites)
        let rated = await request([track(1, rating: 8), track(2)]).prepare(favourites: [])
        #expect(!rated.picks.isEmpty)
        #expect(rated.basis == .ratings)
        let belowThreshold = await request([track(1, rating: 7), track(2)]).prepare(favourites: [])
        #expect(belowThreshold.picks.isEmpty)
    }

    private func record(_ library: DeviceLibraryID, _ state: LocalMusicAvailability = .ready,
                        frames: Int = 4) -> LocalMusicRecord {
        .init(id: .init(libraryID: library, rawValue: UUID()), artifactID: UUID(),
              originalSHA256: String(repeating: "a", count: 64), bytes: 12, displayFilename: "study.wav",
              metadata: .init(title: "Study", artist: "Group", album: "Album"), sourceFormat: .init(),
              decoder: .init(decodedFrames: frames, sampleRate: 48_000, channels: 2), duration: 12, availability: state)
    }

    @Test func deviceOriginalsRequireTheSelectedLibraryAndPlayableRegistryEntry() async {
        let library = DeviceLibraryID(rawValue: UUID())
        let records = [record(library), record(library), record(library, .missing), record(library, .removed),
                       record(library, frames: 0), record(.init(rawValue: UUID()))]
        func device(current: MediaID?, playlists: [DevicePlaylist] = []) -> DailyLibrary {
            .init(scope: .device(library), tracks: records.map(\.track), records: records, retained: [], playlists: [],
                  devicePlaylists: playlists, queue: [], current: current, downloadsOnly: false, day: day)
        }
        let local = await device(current: records[0].track.id).prepare(favourites: [])
        #expect(!local.hasDownloads)
        #expect(local.picks.map(\.id) == [records[1].track.id])
        let playlist = DevicePlaylist(id: .init(libraryID: library, rawValue: UUID()), title: "Study",
                                      entries: [.init(recordingID: records[1].id)])
        let fromPlaylist = await device(current: nil, playlists: [playlist]).prepare(favourites: [])
        #expect(fromPlaylist.picks.map(\.id) == [records[0].track.id])
        let retired = await device(current: records[2].track.id).prepare(favourites: [])
        #expect(retired.picks.isEmpty)
    }

    @Test func qualifiedListeningCanPersonalizeWithoutRatingsAndNeverLeaksAcrossLibraries() async {
        let tracks = (0..<18).map { track($0) }
        var study = request(tracks)
        let today = Date(timeIntervalSince1970: Double(day) * 86_400 + 3600)
        study.history = [tracks[0].id: .init(qualifyingPlays: 1, lastPlayed: today)]
        let local = await study.prepare(favourites: [])
        #expect(local.basis == .history)
        #expect(!local.picks.isEmpty && local.picks.allSatisfy { $0.anchor.id == tracks[0].id })
        let combined = await study.prepare(favourites: [tracks[8].id])
        #expect(combined.basis == .historyAndPreferences)
        study.history = [
            id("a", account: "foreign"): .init(qualifyingPlays: 20, lastPlayed: today),
            id("b", server: "foreign"): .init(qualifyingPlays: 20, lastPlayed: today),
            tracks[1].id: .init(qualifyingPlays: 0, lastPlayed: today),
            tracks[0].id: .init(qualifyingPlays: 20, lastPlayed: today.addingTimeInterval(86_400))
        ]
        let unavailable = await study.prepare(favourites: [])
        #expect(unavailable.picks.isEmpty)
    }
}

extension DailyListeningTests {
    @Test func weakListeningOrUnrelatedRatingsCannotEraseUsefulOfflinePicks() async {
        var unsupported = track(7)
        unsupported.parts = [.init(id: "", path: "", size: 0)]
        var isolated = track(9)
        isolated.genres = []
        let disliked = track(10, rating: 1)
        let mix = [track(0), track(1), isolated, disliked, unsupported]
        var study = request(mix, current: mix[0].id, queued: [.init(track: mix[0])],
                            saved: [mix[0], mix[1]], offline: true)
        study.history = [disliked.id: .init(qualifyingPlays: 8), isolated.id: .init(qualifyingPlays: 1)]
        let active = await study.prepare(favourites: [isolated.id])
        #expect(active.basis == .current(mix[0].title))
        #expect(active.picks.map(\.track) == [mix[1]])
        let online = await request([mix[0], unsupported], current: mix[0].id).prepare(favourites: [])
        #expect(online.picks.isEmpty)
        study.history = [disliked.id: .init(qualifyingPlays: 8)]
        #expect(await study.prepare(favourites: [mix[0].id]).basis == .favourites)
    }

    @Test func emptyCurrentSongMatchFallsBackToAuthoredMembership() async {
        let source = track(0), next = track(1)
        var current = track(6)
        current.genres = []
        let playlist = MusicPlaylist(id: id("playlist"), title: "Study",
                                     entries: [.init(id: "1", track: source)])
        let prepared = await request([current, source, next], current: current.id, playlists: [playlist])
            .prepare(favourites: [])
        #expect(prepared.basis == .playlists)
        #expect(prepared.picks.map(\.id) == [next.id])
    }
}

extension DailyListeningTests {
    @Test func preparedDeviceShelfMatchesDirectRankingAndInvalidatesEveryDynamicInput() async throws {
        let library = DeviceLibraryID(rawValue: UUID())
        let source = (0..<36).map { _ in record(library) } + [record(library, .missing)]
        let projection = try await DeviceMusicProjection.prepare(library: library, records: source)
        let seed = source[0].track
        func request(_ items: [QueueEntry] = [], scope: DeviceLibraryID? = nil) -> DailyLibrary {
            .init(scope: .device(scope ?? library), tracks: [], records: [], retained: [], playlists: [],
                  devicePlaylists: [], queue: items, current: nil, downloadsOnly: false, day: day,
                  deviceProjection: projection)
        }
        let direct = DailyLibrary(scope: .device(library), tracks: source.map(\.track), records: source,
                                  retained: [], playlists: [], devicePlaylists: [], queue: [], current: nil,
                                  downloadsOnly: false, day: day)
        let fresh = await direct.prepare(favourites: [seed.id])
        let cached = await request().prepare(favourites: [seed.id])
        #expect(cached.picks == fresh.picks && cached.picks.count == 12)
        let queued = cached.picks.map { QueueEntry(track: $0.track) }
        let after = await request(queued).prepare(favourites: [seed.id])
        #expect(after.picks.count == 12 && Set(cached.picks.map(\.id)).isDisjoint(with: after.picks.map(\.id)))
        #expect(await request().prepare(favourites: []).picks.isEmpty)
        #expect(await request(scope: .init(rawValue: UUID())).prepare(favourites: [seed.id]).picks.isEmpty)
        var ambiguous = direct
        ambiguous.deviceProjection = projection
        #expect(await ambiguous.prepare(favourites: [seed.id]).picks.isEmpty)
        var mix = request()
        mix.mixAnchor = source.last?.track
        #expect(await mix.prepare(favourites: [seed.id]).basis == nil)
        mix.mixAnchor = seed
        let fromSong = await mix.prepare(favourites: [])
        #expect(fromSong.picks.count == 12 && fromSong.picks.allSatisfy { $0.id != seed.id && $0.anchor == seed })
    }
}
