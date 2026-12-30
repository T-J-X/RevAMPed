import Foundation
import LibraryStore
import RevAMPedDomain
import Testing
@testable import MacEQPolicy
@testable import MacListening

/// Value boundaries shared by the native views and model. No AppKit, network or media.
struct MacListeningTests {
    private let day = Date(timeIntervalSince1970: 1_800_000_000)
    private func plex(_ owner: String = "11") throws -> MacListeningSource {
        .plex(try PlexListeningPrincipal(bootstrapAccountID: owner, personID: "22"), server: "srv", library: "7")
    }

    private func track(_ key: String, person: String = "22", library: String = "7") -> Track {
        func id(_ key: String) -> MediaID { .init(account: person, server: "srv", library: library, key: key) }
        return Track(id: id(key), title: "Tone \(key)", artist: "Emitter", album: "Signals",
                     artistID: id("123"), genres: ["Ambient"], parts: [.init(id: key, path: "/synthetic/\(key)")])
    }


    private struct SearchVectors: Decodable {
        struct Song: Decodable {
            let id: String, title: String
            let artist: String?, album: String?, genre: String?, year: Int?, codec: String?, container: String?
        }
        struct Vector: Decodable {
            let query: String
            let matches: [String]
        }
        let tracks: [Song]
        let vectors: [Vector]
    }

    private func serverSearchScope() -> MacMusicSearchScope {
        .init(presentation: UUID(), revision: UUID(), access: .server(person: "22", server: "srv",
                                                                       library: "7", savedSession: UUID()))
    }

    private func savedScope() -> MacMusicSearchScope {
        .init(presentation: UUID(), revision: UUID(),
              access: .server(person: "22", server: nil, library: nil, savedSession: UUID()))
    }

    @Test func catalogueChoiceRequiresExplicitReselectionAndScopesSameLibraryKeys() {
        let choose = MacCatalogueChoice.resolve
        #expect(choose(nil, ["A"], false) == .selected("A"))
        #expect(choose(nil, ["A", "B"], false) == .choose)
        #expect(choose("A", ["B"], false) == .missing)
        #expect(choose("A", [], false) == .missing)
        #expect(choose("A", ["A", "A"], false) == .missing)
        #expect(choose(nil, ["B"], true) == .choose)
        #expect(choose(nil, ["7"], true) == .choose)
        #expect(choose("7", ["8"], true) == .missing)
        #expect(choose("7", ["7", "8"], true) == .selected("7"))
        #expect(choose(nil, [], true) == .empty)
        let visit = MacCatalogueVisit(presentation: UUID(), operation: UUID(), profile: UUID(), server: "A")
        let different = MacCatalogueVisit(presentation: visit.presentation, operation: visit.operation,
                                         profile: visit.profile, server: "B")
        let refresh = MacCatalogueVisit(presentation: visit.presentation, operation: UUID(),
                                       profile: visit.profile, server: "A")
        #expect(visit != different && visit != refresh)
    }

    @Test func catalogueChoiceParksMixedAutomaticRowsAndKeepsSavedPolicyForVerifiedAccount() {
        let value = track("1")
        let online = QueueEntry(track: value)
        let saved = QueueEntry(track: value, playbackPolicy: .downloadedOnly)
        let ordinary = QueueSnapshot(entries: [online], currentID: online.id)
        let retained = QueueSnapshot(entries: [saved], currentID: nil)
        let mixed = QueueSnapshot(entries: [saved, online], currentID: saved.id)
        let verify = MacCatalogueChoice.canRestore
        #expect(verify(ordinary, "22", "srv", "7"))
        #expect(!verify(ordinary, "22", "replacement", "7"))
        #expect(!verify(ordinary, "22", "srv", "8"))
        #expect(!verify(ordinary, "22", nil, nil))
        #expect(!verify(mixed, "22", "replacement", "7"))
        #expect(verify(retained, "22", nil, nil))
        #expect(!verify(retained, "other", nil, nil))
    }

    @Test func savedArtistCardsAndDetailsRequireTheReadyRetainedEdition() async throws {
        let scope = savedScope()
        let worker = MacMusicSearchWorker(scope: scope)
        let saved = track("1"), second = track("2"), missing = track("missing")
        var replaced = saved
        replaced.artist = "Online name"
        replaced.parts = [.init(id: "new", path: "/replacement")]
        let outsider = track("foreign", person: "33")
        let input = MacMusicSearchInventory(scope: scope, tracks: [replaced, missing], records: [],
            retained: [saved, outsider, second, missing], ready: [saved.id, second.id, outsider.id])
        for query in ["", "artist:emitter", "title:1"] {
            let result = try await worker.search(.init(query, scope: scope, onlyOnDisk: false),
                                                 in: input, groupCollections: true)
            #expect(result.policy == .downloadedOnly && result.visibleArtists.count == 1)
            let card = try #require(result.visibleArtists.first)
            #expect(card.name == "Emitter" && card.tracks == [saved, second])
            #expect(result.artists.first(where: { $0.id == card.id })?.tracks == [saved, second])
        }
        let stale = try await worker.search(.init("online", scope: scope, onlyOnDisk: true),
                                             in: input, groupCollections: true)
        #expect(stale.visibleArtists.isEmpty)
    }

    @Test func equalNamesRetainArtistOrderAcrossRefreshAndSavedOnlyViews() async throws {
        let songs = (1...8).map { number -> Track in
            var song = track("n\(number)")
            song.artistID = track("artist-\(number)").id
            return song
        }
        let expected = songs.compactMap(\.artistID).sorted { MacMusicIdentity.mediaID($0) < MacMusicIdentity.mediaID($1) }
        for iteration in 0..<16 {
            let scope = iteration % 4 < 2 ? savedScope() : serverSearchScope()
            let rows = iteration.isMultiple(of: 2) ? songs : Array(songs.reversed())
            let input = MacMusicSearchInventory(scope: scope, tracks: rows, records: [], retained: rows, ready: Set(rows.map(\.id)))
            let request = MacMusicSearchRequest("emitter", scope: scope, onlyOnDisk: false)
            let result = try await MacMusicSearchWorker(scope: scope).search(request, in: input, groupCollections: true)
            #expect(result.artists.map(\.id) == expected)
            #expect(result.visibleArtists.map(\.id) == expected)
        }
    }

    @MainActor @Test func savedAlbumMenusAndSpotlightRefuseChangedOriginalsAndSearchLifetimes() async throws {
        let scope = savedScope(), a = track("1"), b = track("2")
        let window = MacMusicSearchSession()
        let request = MacMusicSearchRequest("", scope: scope, onlyOnDisk: false)
        let input = MacMusicSearchInventory(scope: scope, tracks: [], records: [], retained: [a,b], ready: [a.id,b.id])
        let originals = [a.id:a, b.id:b]
        await window.update(request, inventory: input, groupCollections: true, debounce: false)
        let access = try #require(window.admission)
        let plan = MacAlbumPlayback([b, track("x"), a, b], source: .saved(personID: "22", originals: originals),
                                    presentation: scope.presentation, search: access)
        let choice = plan.selection
        #expect(plan.isPartial && choice.policy == request.policy && choice.tracks == [b,a,b])
        #expect(choice.accepts(scope: scope, ready: input.ready, originals: originals))
        let rows = try #require(choice.entries(currentPresentation: scope.presentation, retained: input.ready))
        #expect(Set(rows.map(\.id)).count == 3 && rows.allSatisfy { $0.playbackPolicy == .downloadedOnly })
        var replaced = b
        replaced.parts = [.init(id: "other", path: "/synthetic/other")]
        #expect(!choice.accepts(scope: scope, ready: input.ready, originals: [a.id:a,b.id:replaced]))
        #expect(!choice.accepts(scope: scope, ready: [b.id], originals: originals))
        let switched = MacMusicSearchScope(presentation: scope.presentation, revision: scope.revision,
            access: .server(person: "22", server: nil, library: nil, savedSession: UUID()))
        #expect(!choice.accepts(scope: switched, ready: input.ready, originals: originals))
        let unsafe = MacQueueSelection(tracks: [b], policy: .automatic, presentation: scope.presentation)
        #expect(!unsafe.accepts(scope: scope, ready: input.ready, originals: originals))
        window.retire()
        #expect(!choice.accepts(scope: scope, ready: input.ready, originals: originals))
    }

    @MainActor @Test func localPlaylistHeaderRowsAndFocusKeepOccurrenceIdentityAndSavedPolicy() async throws {
        let song = track("r"), scope = savedScope(), window = MacMusicSearchSession()
        let source = MacMusicSearchInventory(scope: scope, tracks: [], records: [], retained: [song], ready: [song.id])
        let request = MacMusicSearchRequest("", scope: scope, onlyOnDisk: false)
        await window.update(request, inventory: source, groupCollections: false, debounce: false)
        let admission = try #require(window.admission)
        let list = LocalPlaylist(account: "22", title: "Repeated", entries: [
            .init(id: "z", track: song), .init(id: "a", track: song)])
        let table = MacLocalPlaylistFilter()
        await table.update(list, query: "tone")?.value
        let header = try #require(MacLocalPlaylistAdmission.whole(list))
        let selected = try #require(table.capture(["a","z"], in: list, query: "tone"))
        #expect(!header.acceptsEdit(list) && selected.acceptsEdit(list) && !selected.allowsReordering)
        for target in [header, selected] {
            let choice = target.selection(policy: request.policy, presentation: scope.presentation, search: admission)
            #expect(choice.accepts(scope: scope, ready: [song.id], originals: [song.id:song], currentPlaylist: list))
            let rows = try #require(choice.entries(currentPresentation: scope.presentation, retained: [song.id]))
            #expect(rows.map(\.track) == [song, song] && Set(rows.map(\.id)).count == 2)
            #expect(rows.allSatisfy { $0.playbackPolicy == .downloadedOnly })
            #expect(!choice.accepts(scope: scope, ready: [], originals: [song.id:song], currentPlaylist: list))
            var changed = list
            changed.entries.reverse()
            #expect(!choice.accepts(scope: scope, ready: [song.id], originals: [song.id:song], currentPlaylist: changed))
        }
        window.retire()
        let stale = selected.selection(policy: request.policy, presentation: scope.presentation, search: admission)
        #expect(!stale.accepts(scope: scope, ready: [song.id], originals: [song.id:song], currentPlaylist: list))
    }

    @MainActor @Test func pendingRapidPlaylistSearchAndDismissalRevokeVisibleEditsAndPlayback() async throws {
        let song = track("1"), other = track("2")
        let entries = (0..<10_000).map { PlaylistEntry(id: String($0), track: $0.isMultiple(of: 2) ? song : other) }
        let list = LocalPlaylist(account: "22", title: "Multiple", entries: entries)
        let table = MacLocalPlaylistFilter()
        let ids: Set<String> = ["0", "2"]
        table.update(list, query: "")
        let first = try #require(table.capture(ids, in: list, query: ""))
        let scope = savedScope()
        let focus = first.selection(policy: .downloadedOnly, presentation: scope.presentation, search: nil)
        let pending = table.update(list, query: "absent")
        #expect(table.isSearching && table.rows.isEmpty && table.capture(ids, in: list, query: "absent") == nil)
        #expect(!first.acceptsEdit(list) && !focus.accepts(scope: scope, ready: [song.id],
            originals: [song.id:song], currentPlaylist: list))
        let rapid = table.update(list, query: "title:1")
        #expect(!first.acceptsEdit(list) && table.capture(ids, in: list, query: "title:1") == nil)
        await pending?.value
        await rapid?.value
        #expect(table.rows.count == 5_000 && table.rows.prefix(2).map(\.number) == [1,3])
        let fresh = try #require(table.capture(ids, in: list, query: "title:1"))
        #expect(!first.acceptsEdit(list) && fresh.acceptsEdit(list))
        #expect(table.capture(["0","1"], in: list, query: "title:1") == nil)
        let dismissed = table.update(list, query: "tone")
        table.retire()
        await dismissed?.value
        #expect(table.rows.isEmpty && !fresh.acceptsEdit(list))
        let corrupt = LocalPlaylist(account: "22", title: "Invalid", entries: [entries[0],entries[0]])
        table.update(corrupt, query: "")
        #expect(table.capture(["0"], in: corrupt, query: "") == nil && MacLocalPlaylistAdmission.whole(corrupt) == nil)
    }

    @MainActor @Test func storeEditsCheckVisibleTargetAndCurrentSnapshotWithinOneTurn() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-MacCuration-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root), table = MacLocalPlaylistFilter()
        let a = track("1"), b = track("2")
        let original = try await store.createLocalPlaylist(title: "Echoes", account: "22", tracks: [a, b, a])
        let ids = original.entries.map(\.id)
        table.update(original, query: "")
        let stale = try #require(table.capture([ids[0]], in: original, query: ""))
        await table.update(original, query: "title:1")?.value
        let target = try #require(table.capture([ids[2]], in: original, query: "title:1"))
        await #expect(throws: LibraryStoreError.self) { try await stale.apply(.remove, in: store, account: "22") }
        await #expect(throws: LibraryStoreError.self) { try await target.apply(.move(after: nil), in: store, account: "22") }
        await #expect(throws: LibraryStoreError.self) { try await target.apply(.remove, in: store, account: "33") }
        #expect(await store.playlistJournal(account: "22").count == 1)
        try await target.apply(.remove, in: store, account: "22")
        let now = try #require(await store.localPlaylists(account: "22").first)
        #expect(now.entries.map(\.id) == [ids[0], ids[1]])
        await #expect(throws: LibraryStoreError.self) { try await target.apply(.remove, in: store, account: "22") }
        table.update(now, query: "")
        let move = try #require(table.capture([ids[1]], in: now, query: ""))
        try await move.apply(.move(after: nil), in: store, account: "22")
        let latest = try #require(await store.localPlaylists(account: "22").first)
        #expect(latest.entries.map(\.id) == [ids[1],ids[0]])
        #expect(await store.playlistJournal(account: "22").count == 3)
    }

    @Test func openingLevelsRequireAnExplicitCurrentPreparedHeadAndRejectLateResults() throws {
        let key = MacOpeningInspection.Key(presentation: UUID(), occurrence: UUID(), receipt: UUID())
        let reading = MacOpeningInspection.Reading(receipt: key.receipt, seconds: 0.5, samplePeakDBFS: -6, rmsDBFS: -9)
        var state = MacOpeningInspection()
        #expect(state.request == nil && !state.isLoading && state.reading == nil)
        state.setExpanded(true, for: key)
        let first = try #require(state.request)
        state.setExpanded(true, for: key)
        #expect(state.request == first && state.isLoading)
        state.setExpanded(false, for: key)
        state.setExpanded(true, for: key)
        let fresh = try #require(state.request)
        #expect(first.id != fresh.id)
        state.finish(reading, for: first, current: key)
        #expect(state.isLoading && state.reading == nil)
        state.finish(reading, for: fresh, current: key)
        #expect(!state.isLoading && state.reading == reading)
        state.setExpanded(false, for: key)
        #expect(state.request == nil && state.reading == nil)
        let changed: [MacOpeningInspection.Key?] = [
            .init(presentation: UUID(), occurrence: key.occurrence, receipt: key.receipt),
            .init(presentation: key.presentation, occurrence: UUID(), receipt: key.receipt),
            .init(presentation: key.presentation, occurrence: key.occurrence, receipt: UUID()), nil]
        for current in changed {
            state.setExpanded(true, for: key)
            let owner = try #require(state.request)
            state.finish(reading, for: owner, current: current)
            #expect(!state.isLoading && state.reading == nil && state.request == nil)
        }
    }

    @Test func openingReadoutDistinguishesSilenceFromUnavailableOrInvalidAudio() throws {
        let key = MacOpeningInspection.Key(presentation: UUID(), occurrence: UUID(), receipt: UUID())
        let quiet = MacOpeningInspection.Reading(receipt: key.receipt, seconds: 1, samplePeakDBFS: nil, rmsDBFS: nil)
        let choices: [MacOpeningInspection.Reading?] = [
            nil, .init(receipt: UUID(), seconds: 1, samplePeakDBFS: nil, rmsDBFS: nil),
            .init(receipt: key.receipt, seconds: 0, samplePeakDBFS: nil, rmsDBFS: nil),
            .init(receipt: key.receipt, seconds: .nan, samplePeakDBFS: nil, rmsDBFS: nil),
            .init(receipt: key.receipt, seconds: 1, samplePeakDBFS: .infinity, rmsDBFS: -4),
            .init(receipt: key.receipt, seconds: 1, samplePeakDBFS: -1, rmsDBFS: .nan), quiet]
        for choice in choices {
            var state = MacOpeningInspection()
            state.setExpanded(true, for: key)
            let request = try #require(state.request)
            state.finish(choice, for: request, current: key)
            #expect(!state.isLoading && state.reading == (choice == quiet ? quiet : nil))
        }
        #expect(MacOpeningInspection.Reading.level(nil) == "Silence")
        #expect(MacOpeningInspection.Reading.level(.nan) == "Unavailable")
        #expect(MacOpeningInspection.Reading.level(-6.25).hasSuffix(" dBFS"))
    }

    @Test func macSearchUsesEverySharedVectorAndPreservesLoadedOrder() async throws {
        // Read only the checked-in synthetic fixture. The native app has no file
        // path for search history or query diagnostics.
        let root = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let data = try Data(contentsOf: root.appendingPathComponent("contracts/search-v1.json"))
        let fixture = try JSONDecoder().decode(SearchVectors.self, from: data)
        let tracks = fixture.tracks.map { song -> Track in
            Track(id: track(song.id).id, title: song.title, artist: song.artist ?? "Unknown Artist",
                  album: song.album ?? "Unknown Album", artistID: song.artist.map { track($0).id },
                  year: song.year, genres: song.genre.map { [$0] } ?? [],
                  parts: [.init(id: song.id, path: "/never-index-this", quality: .init(codec: song.codec, container: song.container))])
        }
        let scope = serverSearchScope()
        let source = MacMusicSearchInventory(scope: scope, tracks: tracks, records: [], retained: [], ready: [])
        let worker = MacMusicSearchWorker(scope: scope)
        #expect(fixture.vectors.count >= 24)
        for vector in fixture.vectors {
            let request = MacMusicSearchRequest(vector.query, scope: scope, onlyOnDisk: false)
            let result = try await worker.search(request, in: source, groupCollections: true)
            #expect(result.songs.map(\.track.id.key) == vector.matches)
            #expect(result.policy == .automatic)
        }
        for term in ["never-index-this", "unknown", String(repeating: "ü", count: 257),
                     String(repeating: "snow ", count: 33)] {
            let request = MacMusicSearchRequest(term, scope: scope, onlyOnDisk: false)
            let result = try await worker.search(request, in: source, groupCollections: true)
            #expect(result.songs.isEmpty && result.visibleAlbums.isEmpty && result.visibleArtists.isEmpty)
        }
    }

    @Test func deviceSearchRespectsInspectionAvailabilityAndFallbackTitlePrivacy() async throws {
        let library = DeviceLibraryID(rawValue: UUID())
        func record(_ title: String?, _ availability: LocalMusicAvailability) -> LocalMusicRecord {
            .init(id: .init(libraryID: library, rawValue: UUID()), artifactID: UUID(),
                  originalSHA256: String(repeating: "a", count: 64), bytes: 2048, displayFilename: "Unlisted-file.mp3",
                  metadata: .init(title: title, artist: "Café Arcade", album: "Slow Room"),
                  sourceFormat: .init(codec: "FLAC", container: "ogg"),
                  decoder: .init(decodedFrames: 128, sampleRate: 48_000, channels: 1), availability: availability)
        }
        let first = record("Morning", .ready), missing = record("Evening", .missing)
        let fallback = record(nil, .ready), unregistered = record("Ghost", .ready)
        let removed = record("Removed", .removed), ambiguous = record("Ambiguous", .ready)
        let scope = MacMusicSearchScope(presentation: UUID(), revision: UUID(), access: .device(library, session: UUID()))
        let worker = MacMusicSearchWorker(scope: scope)
        var stale = first.track
        stale.title = "Stale"
        let input = MacMusicSearchInventory(scope: scope,
            tracks: [first.track, missing.track, fallback.track, first.track, stale, unregistered.track, removed.track, ambiguous.track],
            records: [first, missing, fallback, removed, ambiguous, ambiguous], retained: [first.track], ready: [first.track.id])
        let words = "artist:cafe codec:flac format:ogg"
        let all = MacMusicSearchRequest(words, scope: scope, onlyOnDisk: false)
        let result = try await worker.search(all, in: input, groupCollections: true)
        #expect(result.songs.map(\.track) == [first.track, missing.track, fallback.track, first.track])
        #expect(Set(result.songs.map(\.id)).count == 4)
        #expect(result.downloadedIDs.isEmpty && result.policy == .automatic)
        #expect(result.selection(result.songs[1], request: all, current: scope) == nil)
        let onDisk = MacMusicSearchRequest(words, scope: scope, onlyOnDisk: true)
        let available = try await worker.search(onDisk, in: input, groupCollections: false)
        #expect(available.songs.map(\.track) == [first.track, fallback.track, first.track])
        #expect(available.playableIDs == Set([first.track.id, fallback.track.id]))
        for term in ["filename", "Unlisted-file", "codec:mp3", "format:mp3", "Stale", "Ghost", "Removed", "Ambiguous"] {
            let request = MacMusicSearchRequest(term, scope: scope, onlyOnDisk: false)
            let hidden = try await worker.search(request, in: input, groupCollections: true)
            #expect(hidden.songs.isEmpty && hidden.visibleAlbums.isEmpty)
        }
    }

    @Test func savedSearchKeepsTheRetainedEditionThroughPlayAndQueue() async throws {
        var current = track("one")
        current.title = "New version"
        current.parts = [.init(id: "replacement", path: "/new", quality: .init(codec: "AAC"))]
        var saved = current
        saved.title = "Original"
        saved.parts = [.init(id: "master", path: "/original", quality: .init(codec: "FLAC"))]
        let wrongPerson = track("hidden", person: "99")
        let otherLibrary = track("elsewhere", library: "9")
        let scope = serverSearchScope()
        let worker = MacMusicSearchWorker(scope: scope)
        let inventory = MacMusicSearchInventory(scope: scope, tracks: [current, wrongPerson, otherLibrary],
            records: [], retained: [saved, wrongPerson, otherLibrary], ready: [saved.id, wrongPerson.id])
        let all = MacMusicSearchRequest("", scope: scope, onlyOnDisk: false)
        let online = try await worker.search(all, in: inventory, groupCollections: true)
        #expect(online.songs.map(\.track) == [current] && online.downloadedIDs.isEmpty)
        let only = MacMusicSearchRequest("codec:flac", scope: scope, onlyOnDisk: true)
        let offline = try await worker.search(only, in: inventory, groupCollections: true)
        #expect(offline.songs.map(\.track) == [saved] && offline.downloadedIDs == [saved.id])
        #expect(offline.visibleAlbums.flatMap(\.tracks) == [saved])
        let row = try #require(offline.songs.first)
        let selection = try #require(offline.selection(row, request: only, current: scope))
        #expect(selection.policy == .downloadedOnly && selection.tracks == [saved])
        let admitted = try #require(selection.entries(currentPresentation: scope.presentation, retained: [saved.id]))
        #expect(admitted.first?.playbackPolicy == .downloadedOnly && admitted.first?.track == saved)
        #expect(selection.entries(currentPresentation: scope.presentation, retained: []) == nil)
        #expect(offline.selection(row, request: all, current: scope) == nil)
        #expect(offline.selection(row, request: only, current: serverSearchScope()) == nil)
        #expect(online.selection(row, request: all, current: scope) == nil)
    }

    @MainActor @Test func searchFoldsTitlesButKeepsOpaqueLibraryBytesInResultsAndMenus() async throws {
        let a = "Caf\u{e9}", b = "Cafe\u{301}", session = UUID()
        let presentation = UUID(), revision = UUID()
        func scope(_ id: MediaID) -> MacMusicSearchScope {
            .init(presentation: presentation, revision: revision, access: .server(
                person: id.account, server: id.server, library: id.library, savedSession: session))
        }
        func song(_ person: String, _ server: String, _ library: String) -> Track {
            Track(id: .init(account: person, server: server, library: library, key: "1"),
                  title: a, artist: "Ensemble", album: "Signals", parts: [.init(id: "1", path: "/fixture")])
        }
        let selected = song(a, a, a), others = [song(b, a, a), song(a, b, a), song(a, a, b)]
        let current = scope(selected.id), window = MacMusicSearchSession()
        let input = MacMusicSearchInventory(scope: current, tracks: [selected] + others,
                                             records: [], retained: [], ready: [])
        let request = MacMusicSearchRequest("cafe", scope: current, onlyOnDisk: false)
        await window.update(request, inventory: input, groupCollections: true, debounce: false)
        let result = try #require(window.current(request))
        let admission = try #require(window.admission)
        let row = try #require(result.songs.first)
        #expect(result.searchedCount == 1 && result.songs.count == 1 && row.track.id.hasSameSource(as: selected.id))
        #expect(result.visibleAlbums.flatMap(\.tracks).count == 1 && result.visibleArtists.flatMap(\.tracks).count == 1)
        #expect(result.selection(row, request: request, current: current) != nil)
        for other in others {
            let switched = scope(other.id)
            let next = MacMusicSearchRequest("cafe", scope: switched, onlyOnDisk: false)
            #expect(window.current(next) == nil && !admission.accepts(switched, policy: .automatic))
            #expect(result.selection(row, request: next, current: switched) == nil)
        }
    }

    @Test func savedSearchRejectsLookalikeReadinessAndMeasuredEditionKeys() async throws {
        let scope = serverSearchScope(), saved = track("Caf\u{e9}"), other = track("Cafe\u{301}")
        let valid = track("ready")
        #expect(saved.id == other.id && !saved.id.hasSameSource(as: other.id))
        for mismatch in [true, false] {
            let ready = mismatch ? other.id : saved.id
            let measured = mismatch ? saved.id : other.id
            let input = MacMusicSearchInventory(scope: scope, tracks: [saved, valid], records: [],
                retained: [saved, valid], ready: [ready, valid.id], editions: [measured: saved, valid.id: valid])
            let worker = MacMusicSearchWorker(scope: scope)
            let online = try await worker.search(.init("", scope: scope, onlyOnDisk: false),
                                                 in: input, groupCollections: true)
            #expect(online.songs.count == 2 && online.downloadedIDs == [valid.id])
            let offline = try await worker.search(.init("", scope: scope, onlyOnDisk: true),
                                                  in: input, groupCollections: true)
            #expect(offline.songs.map(\.track) == [valid] && offline.playableIDs == [valid.id])
            #expect(offline.visibleAlbums.flatMap(\.tracks) == [valid])
        }
    }

    @Test func commandSearchChecksEveryDisplayedPartAndTheSelectedRowsOwnAvailability() async throws {
        let scope = serverSearchScope()
        var shown = track("one")
        shown.parts.append(.init(id: "alternate", path: "/Caf\u{e9}"))
        var changed = shown, missing = shown
        changed.parts[1] = .init(id: "alternate", path: "/Cafe\u{301}")
        missing.parts = []
        #expect(shown == changed)
        let input = MacMusicSearchInventory(scope: scope, tracks: [shown, missing], records: [], retained: [], ready: [])
        let request = MacMusicSearchRequest("", scope: scope, onlyOnDisk: false)
        let result = try await MacMusicSearchWorker(scope: scope).search(request, in: input, groupCollections: false)
        try #require(result.songs.count == 2)
        let row = result.songs[0]
        #expect(result.selection(row, request: request, current: scope) != nil)
        #expect(result.selection(.init(id: row.id, track: changed), request: request, current: scope) == nil)
        #expect(result.selection(result.songs[1], request: request, current: scope) == nil)
    }

    @Test func missingServerAndConflictingSavedInventoryNeverBecomeStreamingSearches() async throws {
        let song = track("a"), other = track("b")
        let scope = MacMusicSearchScope(presentation: UUID(), revision: UUID(),
            access: .server(person: "22", server: nil, library: nil, savedSession: UUID()))
        let request = MacMusicSearchRequest("", scope: scope, onlyOnDisk: false)
        let input = MacMusicSearchInventory(scope: scope, tracks: [song, other], records: [],
            retained: [song, song, other], ready: [song.id, other.id])
        let result = try await MacMusicSearchWorker(scope: scope).search(request, in: input, groupCollections: false)
        #expect(request.onlyOnDisk && result.policy == .downloadedOnly && result.songs.map(\.track) == [other])
        let noAccess = MacMusicSearchScope(presentation: scope.presentation, revision: UUID(),
            access: .server(person: "22", server: "srv", library: "7", savedSession: nil))
        let denied = MacMusicSearchInventory(scope: noAccess, tracks: [song], records: [], retained: [song], ready: [song.id])
        let unavailable = try await MacMusicSearchWorker(scope: noAccess).search(
            .init("", scope: noAccess, onlyOnDisk: true), in: denied, groupCollections: false)
        #expect(unavailable.songs.isEmpty && unavailable.policy == .downloadedOnly)
    }

    @Test func staleWorkersRejectDifferentInventoryAndSamplesNeverAuthorizePlayback() async throws {
        let song = track("sample")
        let a = serverSearchScope(), b = serverSearchScope()
        let request = MacMusicSearchRequest("tone", scope: a, onlyOnDisk: false)
        let input = MacMusicSearchInventory(scope: b, tracks: [song], records: [], retained: [], ready: [])
        let original = MacMusicSearchWorker(scope: a)
        await #expect(throws: CancellationError.self) {
            try await original.search(request, in: input, groupCollections: false)
        }
        let sample = MacMusicSearchScope(presentation: UUID(), revision: UUID(), access: .sample("22"))
        let demo = MacMusicSearchInventory(scope: sample, tracks: [song, track("other", person: "99")],
                                           records: [], retained: [song], ready: [song.id])
        let view = MacMusicSearchRequest("tone", scope: sample, onlyOnDisk: false)
        let result = try await MacMusicSearchWorker(scope: sample).search(view, in: demo, groupCollections: true)
        let row = try #require(result.songs.first)
        #expect(result.songs.count == 1 && result.downloadedIDs.isEmpty && result.playableIDs.isEmpty)
        #expect(result.selection(row, request: view, current: sample) == nil)
    }

    @MainActor @Test func searchMenusRetireOnFilterLockAndCatalogChanges() async throws {
        let scope = serverSearchScope()
        let song = track("first")
        let source = MacMusicSearchInventory(scope: scope, tracks: [song], records: [], retained: [song], ready: [song.id])
        let window = MacMusicSearchSession()
        let all = MacMusicSearchRequest("tone", scope: scope, onlyOnDisk: false)
        await window.update(all, inventory: source, groupCollections: true, debounce: false)
        let first = try #require(window.admission)
        #expect(first.accepts(scope, policy: .automatic))
        let newRevision = MacMusicSearchScope(presentation: scope.presentation, revision: UUID(), access: scope.access)
        #expect(!first.accepts(newRevision, policy: .automatic))
        let only = MacMusicSearchRequest("tone", scope: scope, onlyOnDisk: true)
        #expect(window.current(only) == nil)
        await window.update(only, inventory: source, groupCollections: false, debounce: false)
        let second = try #require(window.admission)
        #expect(!first.accepts(scope, policy: .automatic))
        #expect(second.accepts(scope, policy: .downloadedOnly))
        #expect(!second.accepts(scope, policy: .automatic))
        let locked = MacMusicSearchScope(presentation: scope.presentation, revision: scope.revision, access: .locked)
        await window.update(.init("", scope: locked, onlyOnDisk: false),
            inventory: .init(scope: locked, tracks: [song], records: [], retained: [song], ready: [song.id]),
            groupCollections: true, debounce: false)
        #expect(window.result?.songs.isEmpty == true && window.admission == nil)
        #expect(!second.accepts(scope, policy: .downloadedOnly))
        window.retire()
        #expect(window.request == nil && window.result == nil)
    }

    @MainActor @Test func lateQueriesAndRetiredWindowsCannotPublish() async throws {
        let scope = serverSearchScope(), song = track("one")
        let source = MacMusicSearchInventory(scope: scope, tracks: [song], records: [], retained: [], ready: [])
        let window = MacMusicSearchSession()
        let first = MacMusicSearchRequest("one", scope: scope, onlyOnDisk: false)
        let second = MacMusicSearchRequest("two", scope: scope, onlyOnDisk: false)
        let old = Task { await window.update(first, inventory: source, groupCollections: true) }
        for _ in 0..<10_000 where window.request != first { await Task.yield() }
        try #require(window.request == first)
        await window.update(second, inventory: source, groupCollections: true, debounce: false)
        await old.value
        #expect(window.current(first) == nil && window.current(second)?.songs.isEmpty == true)
        let pending = Task { await window.update(first, inventory: source, groupCollections: true) }
        for _ in 0..<10_000 where window.request != first { await Task.yield() }
        try #require(window.request == first)
        window.retire()
        await pending.value
        #expect(window.request == nil && window.result == nil && window.admission == nil)
    }

    @MainActor @Test func playlistFilteringKeepsOccurrenceIdentityAndDiscardsStaleQueries() async {
        let rows = [PlaylistEntry(id: "one", track: track("a")), PlaylistEntry(id: "two", track: track("b")),
                    PlaylistEntry(id: "three", track: track("a"))]
        let search = MacOrderedSearch<PlaylistEntry>()
        let stale = search.update(rows, term: "title:b", accepts: { item, query in query.matches(item.track) })
        let next = search.update(rows, term: "title:a artist:emitter", accepts: { item, query in query.matches(item.track) })
        await next?.value
        await stale?.value
        #expect(search.rows.map(\.id) == ["one", "three"])
        let retired = search.update(rows, term: "tone", accepts: { item, query in query.matches(item.track) })
        search.retire()
        await retired?.value
        #expect(search.rows.isEmpty && !search.isSearching)
        #expect(MusicSearchQuery("title:\"Cafe classics\"").matches(playlistTitle: "Café Classics"))
        #expect(!MusicSearchQuery("artist:cafe").matches(playlistTitle: "Café Classics"))
    }

    @Test func providerDenialBlocksEveryAcquisitionButAllowsRemovalInCurrentScope() {
        for suppliedClient in [false, true] {
            for suppliedTransfer in [false, true] {
                let permission = MacOfflineOperation.canAcquire(providerAllows: false,
                    injectedClient: suppliedClient, injectedTransfer: suppliedTransfer)
                #expect(!permission)
                #expect(MacOfflineOperation.allCases.filter {
                    $0.permitsAcquisitionOrRemoval(canAcquire: permission)
                } == [.removal])
            }
        }
    }

    @Test func explicitlyAdmittedTestClientsStillNeedTheirOwnTransfer() {
        #expect(!MacOfflineOperation.canAcquire(providerAllows: true, injectedClient: true, injectedTransfer: false))
        let synthetic = MacOfflineOperation.canAcquire(providerAllows: true, injectedClient: true, injectedTransfer: true)
        #expect(synthetic)
        #expect(MacOfflineOperation.allCases.allSatisfy { $0.permitsAcquisitionOrRemoval(canAcquire: synthetic) })
    }

    private struct CheckSnapshot: Identifiable, Sendable {
        let id = UUID()
    }

    @Test func connectionReviewRequiresExplicitCurrentClearAndSurfacesNewChecks() throws {
        let scope = MacConnectionCheckScope(presentation: UUID(), operation: UUID(), profile: UUID(), picker: UUID())
        var review = MacConnectionReview<CheckSnapshot>()
        let original = CheckSnapshot(), newer = CheckSnapshot(), empty = CheckSnapshot()
        review.refresh(in: scope)
        #expect(review.request == nil)
        review.open(in: scope)
        let first = try #require(review.request)
        #expect(first.clearing == nil && review.snapshot == nil)
        let didLoad = review.publish(original, empty: false, for: first, current: scope)
        #expect(didLoad)
        review.clear(newer, in: scope)
        #expect(review.request == nil)
        review.clear(original, in: scope)
        let clear = try #require(review.request)
        #expect(clear.clearing?.id == original.id)
        review.refresh(in: scope)
        #expect(review.request?.id == clear.id)
        let didRetain = review.publish(newer, empty: false, for: clear, current: scope)
        #expect(didRetain)
        #expect(review.needsReview && review.snapshot?.id == newer.id)
        review.clear(original, in: scope)
        #expect(review.request == nil)
        review.clear(newer, in: scope)
        let retry = try #require(review.request)
        let didReplace = review.publish(original, empty: false, for: clear, current: scope)
        #expect(!didReplace)
        let didClear = review.publish(empty, empty: true, for: retry, current: scope)
        #expect(didClear)
        #expect(!review.needsReview && review.snapshot?.id == empty.id)
        review.retire()
        #expect(review.scope == nil && review.request == nil && review.snapshot == nil)
    }

    @Test func connectionReviewCannotOutliveSettingsOrDormantAccountChanges() throws {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        let original = MacConnectionCheckScope(presentation: a, operation: b, profile: c, picker: d)
        let otherScopes: [MacConnectionCheckScope?] = [
            nil,
            .init(presentation: UUID(), operation: b, profile: c, picker: d),
            .init(presentation: a, operation: UUID(), profile: c, picker: d),
            .init(presentation: a, operation: b, profile: UUID(), picker: d),
            .init(presentation: a, operation: b, profile: c, picker: UUID())
        ]
        let sample = CheckSnapshot()
        for other in otherScopes {
            var review = MacConnectionReview<CheckSnapshot>()
            review.open(in: original)
            let retired = try #require(review.request)
            review.retire()
            review.open(in: original)
            let next = try #require(review.request)
            let didPublishRetired = review.publish(sample, empty: false, for: retired, current: original)
            #expect(!didPublishRetired)
            #expect(review.request?.id == next.id && review.snapshot == nil)
            let didCrossScope = review.publish(sample, empty: false, for: next, current: other)
            #expect(!didCrossScope)
            #expect(review.scope == nil && review.snapshot == nil && review.request == nil)
        }
    }

    @Test func bootstrapAloneNeverUnlocksAPerson() {
        func canRestore(_ bootstrap: String?, person: String? = "22", locked: Bool = false) -> Bool {
            MacServicePolicy.canRestore(bootstrap: "11", verifiedBootstrap: bootstrap, person: person,
                                        account: "22", requiresSelection: locked)
        }
        #expect(canRestore("11"))
        #expect(!canRestore(nil))
        #expect(!canRestore("12"))
        #expect(!canRestore("11", person: nil))
        #expect(!canRestore("11", person: "11"))
        #expect(!canRestore("11", locked: true))
    }

    @Test func connectionStatePrioritizesRetirementAndLocks() {
        func state(_ stage: MacConnectionStage, linked: Bool = true, verified: Bool = true,
                   retiring: Bool = false, failed: Bool = false) -> MacServicePolicy.State {
            MacServicePolicy(stage: stage, linked: linked, verified: verified,
                             disconnecting: retiring, disconnectFailed: failed).state
        }
        #expect(state(.idle, linked: false, verified: false) == .disconnected)
        #expect(state(.waitingForAuthorization, linked: false) == .connecting)
        #expect(state(.cancelled, linked: false) == .reconnect)
        #expect(state(.connected, verified: false) == .locked)
        #expect(state(.failed) == .serverError)
        #expect(state(.connected) == .connected)
        #expect(state(.connected, retiring: true) == .disconnecting)
        #expect(state(.idle, failed: true) == .disconnectFailed)
    }

    @Test func dormantPlexPreservesLocalLifetimeIncludingPendingDeviceLoad() {
        #expect(MacServicePolicy.preservesDeviceSession(DeviceLibraryID(rawValue: UUID()), loading: false) == true)
        #expect(MacServicePolicy.preservesDeviceSession(nil, loading: true))
        #expect(!MacServicePolicy.preservesDeviceSession(nil, loading: false))
    }

    @Test func unusableHistoryAndPreferencePassesFallThroughToThePlayingOccurrence() async throws {
        let playing = track("1"), next = track("2"), source = try plex()
        let owner = QueueEntry(track: playing)
        var signal = track("3")
        signal.artistID = nil
        signal.albumID = nil
        signal.genres = []
        let recent = DiscoveryListening(qualifyingPlays: 1, lastPlayed: day.addingTimeInterval(-2))
        var input = MacDailyListening(source: source, tracks: [signal, playing, next],
                                      queue: [owner], currentOccurrence: owner.id, day: day)
        let tagless = await input.prepare(history: [signal.id: recent])
        #expect(tagless.basis == .current && tagless.picks.map(\.track) == [next])
        signal = track("3")
        signal.rating = Rating(halfStars: 1)
        input = .init(source: source, tracks: [signal, playing, next], queue: [owner], currentOccurrence: owner.id, day: day)
        let disliked = await input.prepare(history: [signal.id: recent])
        #expect(disliked.basis == .current && disliked.picks.map(\.track) == [next])
        signal.rating = nil
        signal.artist = "Unrelated"
        signal.artistID = track("777").id
        signal.genres = []
        input = .init(source: source, tracks: [signal, playing, next], queue: [owner], currentOccurrence: owner.id, day: day)
        input.queue.append(QueueEntry(track: signal))
        let unrelated = try #require(source.plexRecording(for: signal.id))
        let noMatches = await input.prepare(favourites: [unrelated], history: [signal.id: recent])
        #expect(noMatches.basis == .current && noMatches.picks.map(\.track) == [next])
        #expect(noMatches.picks.allSatisfy { $0.anchor == playing })
    }

    @Test func currentWithoutRelationsFallsThroughOnlyToAuthoredMembership() async throws {
        var playing = track("9")
        playing.artistID = nil
        playing.genres = []
        let a = track("1"), b = track("2"), owner = QueueEntry(track: playing)
        let seed = PlaylistEntry(id: "one", track: a)
        var input = MacDailyListening(source: try plex(), tracks: [playing, a, b], savedPlaylists: [[seed]],
            queue: [owner,QueueEntry(track: a)], currentOccurrence: owner.id, day: day)
        let result = await input.prepare()
        #expect(result.basis == .playlists && result.picks.map(\.track) == [b])
        #expect(result.picks.first?.anchor == a)
        var stale = a
        stale.parts = [.init(id: "replacement", path: "/fixture/replacement")]
        input.savedPlaylists = [[.init(id: "two", track: stale)]]
        let missing = await input.prepare()
        #expect(missing.picks.isEmpty && missing.basis.isEmpty)
        input.savedPlaylists = []
        #expect(await input.prepare().picks.isEmpty)
    }

    @Test func mixScopeRequiresTheExactServerAndStoredHistoryOrReadyKey() async throws {
        let principal = try PlexListeningPrincipal(bootstrapAccountID: "11", personID: "22")
        let selected = MacListeningSource.plex(principal, server: "K", library: "7")
        let recording = MediaID(account: "22", server: "K", library: "7", key: "1")
        let alias = MediaID(account: "22", server: "\u{212A}", library: "7", key: "1")
        #expect(recording == alias && !recording.hasSameSource(as: alias))
        #expect(selected.plexRecording(for: recording) != nil)
        #expect(selected.plexRecording(for: alias) == nil)

        var song = track("K")
        song.genres = []
        song.artistID = nil
        let otherKey = track("\u{212A}").id
        let source = try plex()
        var input = MacDailyListening(source: source, tracks: [song], retained: [song],
                                     readyIDs: [otherKey], day: day)
        let signal = DiscoveryListening(qualifyingPlays: 2, lastPlayed: day.addingTimeInterval(-40 * 86_400))
        let stale = await input.prepare(history: [otherKey: signal])
        #expect(!stale.hasDownloads && stale.basis.isEmpty && stale.picks.isEmpty)
        input.readyIDs = [song.id]
        let current = await input.prepare(history: [song.id: signal])
        #expect(current.hasDownloads && current.basis == .history && current.picks.first?.reason == .rediscover)
    }

    @Test func macHistoryWaitsUntilThirtyFullUtcDaysAndIgnoresFuturePlays() async throws {
        var a = track("tagless")
        a.artistID = nil
        a.albumID = nil
        a.genres = []
        let midnight = Date(timeIntervalSince1970: 20_000 * 86_400)
        let fact = DiscoveryListening(qualifyingPlays: 2, lastPlayed: midnight.addingTimeInterval(-29.5 * 86_400))
        var input = MacDailyListening(source: try plex(), tracks: [a], day: midnight.addingTimeInterval(23 * 3_600))
        let early = await input.prepare(history: [a.id: fact])
        #expect(early.basis.isEmpty && early.picks.isEmpty)
        input.day = midnight.addingTimeInterval(86_400)
        let rotated = await input.prepare(history: [a.id: fact])
        #expect(rotated.basis == .history && rotated.picks.first?.reason == .rediscover)
        let future = DiscoveryListening(qualifyingPlays: 2, lastPlayed: input.day.addingTimeInterval(1))
        #expect(await input.prepare(history: [a.id: future]).picks.isEmpty)
    }

    @Test func dailyRequestRetiresAChangedArtistAndItsIdenticalReturn() async throws {
        let source = try plex()
        var anchor = track("1"), related = track("2")
        anchor.genres = []
        related.genres = []
        anchor.artistID = track("Caf\u{e9}").id
        related.artistID = anchor.artistID
        var changed = related
        changed.artistID = track("Cafe\u{301}").id
        #expect(related == changed)

        let row = QueueEntry(track: anchor), queueRevision = UUID()
        func snapshot(_ item: Track, revision: UUID) -> MacDailyListening {
            .init(source: source, catalogRevision: revision, queueRevision: queueRevision,
                  tracks: [anchor, item], queue: [row], currentOccurrence: row.id, day: day)
        }
        let revision = UUID()
        let original = snapshot(related, revision: revision)
        let refreshed = snapshot(changed, revision: UUID())
        let restored = snapshot(related, revision: UUID())
        #expect(original == snapshot(related, revision: revision))
        #expect(original != refreshed && original != restored)
        let before = await original.prepare()
        #expect(before.picks.map(\.track) == [related] && before.picks.first?.reason == .artist)
        #expect(await refreshed.prepare().picks.isEmpty)
        #expect(await restored.prepare() == before)
    }

    @Test func dailyAndSongMixActionsExpireWhenUndoRestoresTheSameOccurrences() async throws {
        let anchor = track("1"), related = track("2"), row = QueueEntry(track: anchor)
        var original = MacDailyListening(source: try plex(), catalogRevision: UUID(), queueRevision: UUID(),
            tracks: [anchor, related], queue: [row], currentOccurrence: row.id, day: day)
        for explicitMix in [false, true] {
            original.mixAnchor = explicitMix ? anchor : nil
            var restored = original
            restored.queueRevision = UUID()
            #expect(restored.queue == original.queue && restored.currentOccurrence == original.currentOccurrence)
            #expect(restored != original)
            let before = await original.prepare()
            #expect(before.picks.map(\.track) == [related])
            #expect(await restored.prepare() == before)
        }
    }

    @Test func macSongMixUsesOnlyTheChosenEditionAndRelatedSongsOutsideTheQueue() async throws {
        let a = track("1"), b = track("2"), queued = track("3"), source = try plex()
        var other = track("4")
        other.artist = "Other credit"
        other.genres = ["Unrelated"]
        var malformed = track("5")
        malformed.parts = [.init(id: "", path: "/fixture")]
        let entry = QueueEntry(track: a)
        let owner = MacQueueSelection(tracks: [a], policy: .automatic, presentation: UUID())
        let scope = MacMusicSearchScope(presentation: owner.presentation, revision: UUID(),
            access: .server(person: "22", server: "srv", library: "7", savedSession: UUID()))
        let launch = try #require(MacSongMixSource(owner, scope: scope, source: source, current: entry))
        let repeated = try #require(MacSongMixSource(owner, scope: scope, source: source, current: QueueEntry(track: a)))
        #expect(repeated != launch && launch.occurrence == entry.id)
        let wrong = MacMusicSearchScope(presentation: owner.presentation, revision: scope.revision,
            access: .server(person: "22", server: "different", library: "7", savedSession: UUID()))
        #expect(MacSongMixSource(owner, scope: wrong, source: source) == nil)
        #expect(MacSongMixSource(owner, scope: scope, source: source, current: QueueEntry(track: b)) == nil)
        let liked = try #require(source.plexRecording(for: other.id))
        var input = MacDailyListening(source: source, tracks: [a,b,queued,other,malformed,track("6",person: "33")],
            queue: [entry, QueueEntry(track: queued)], currentOccurrence: entry.id, mixAnchor: launch.anchor, day: day)
        let history = [other.id: DiscoveryListening(qualifyingPlays: 9, lastPlayed: day.addingTimeInterval(-50 * 86_400))]
        let mix = await input.prepare(favourites: [liked], history: history)
        #expect(mix.basis == .songMix && mix.picks.map(\.track) == [b] && mix.picks.first?.anchor == a)
        #expect(launch.queueChoice([b], from: mix)?.policy == .automatic)
        #expect(launch.queueChoice([a], from: mix) == nil && launch.queueChoice([other], from: mix) == nil)
        #expect(launch.queueChoice([b,b], from: mix) == nil && launch.queueChoice([], from: mix) == nil)
        input = .init(source: source, tracks: [a,other], mixAnchor: launch.anchor, day: day)
        let unrelated = await input.prepare(favourites: [liked], history: history)
        #expect(unrelated.basis.isEmpty && unrelated.picks.isEmpty)
        var replacement = a
        replacement.parts = [.init(id: "replacement", path: "/changed")]
        input = .init(source: source, tracks: [replacement, b, other], mixAnchor: launch.anchor, day: day)
        let expired = await input.prepare(favourites: [liked])
        #expect(expired.picks.isEmpty && expired.basis.isEmpty)
    }

    @Test func mixDispatchRejectsEquivalentNamesWithDifferentPathBytes() async throws {
        var a = track("1"), b = track("2")
        a.parts = [.init(id: "1", path: "/Caf\u{e9}/1")]
        b.parts = [.init(id: "2", path: "/Caf\u{e9}/2")]
        var changedA = a, changedB = b
        changedA.parts = [.init(id: "1", path: "/Cafe\u{301}/1")]
        changedB.parts = [.init(id: "2", path: "/Cafe\u{301}/2")]
        let scope = serverSearchScope(), source = try plex()
        let owner = MacQueueSelection(tracks: [a], policy: .automatic, presentation: scope.presentation)
        let launch = try #require(MacSongMixSource(owner, scope: scope, source: source))
        #expect(MacSongMixSource(owner, scope: scope, source: source, current: .init(track: changedA)) == nil)
        var input = MacDailyListening(source: source, tracks: [a,b], mixAnchor: a, day: day)
        let valid = await input.prepare()
        #expect(launch.queueChoice([b], from: valid) != nil)
        #expect(launch.queueChoice([changedB], from: valid) == nil)
        input = MacDailyListening(source: source, tracks: [changedA,b], mixAnchor: a, day: day)
        #expect(await input.prepare().picks.isEmpty)
        input.mixAnchor = changedA
        let changed = await input.prepare()
        #expect(changed.picks.count == 1)
        #expect(launch.queueChoice([b], from: changed) == nil)
    }

    @Test func measuredLengthAloneCanBridgeSavedAndCurrentMixSources() async throws {
        let a = track("1"), b = track("2"), source = try plex()
        let copy = try #require(a.retainedEdition(bytes: 8_864))
        let row = QueueEntry(track: copy)
        var input = MacDailyListening(source: source, tracks: [a,b], retained: [a],
            readyIDs: [a.id], queue: [row], currentOccurrence: row.id, day: day, editions: [a.id: copy])
        let fromQueue = await input.prepare()
        #expect(fromQueue.basis == .current && fromQueue.picks.map(\.track) == [b])
        input.mixAnchor = copy
        let fromSelection = await input.prepare()
        #expect(fromSelection.basis == .songMix && fromSelection.picks.map(\.track) == [b])
        let scope = serverSearchScope()
        let owner = MacQueueSelection(tracks: [copy], policy: .automatic, presentation: scope.presentation)
        let launch = try #require(MacSongMixSource(owner, scope: scope, source: source, current: row))
        #expect(fromSelection.picks.first?.anchor == copy)
        #expect(launch.queueChoice([b], from: fromSelection)?.policy == .automatic)
        let saved = savedScope()
        let offlineOwner = MacQueueSelection(tracks: [copy], policy: .downloadedOnly, presentation: saved.presentation)
        let offline = try #require(MacSongMixSource(offlineOwner, scope: saved, source: source))
        let local = MacDailyListening(source: source, tracks: [], retained: [a,b], readyIDs: [a.id,b.id],
            downloadsOnly: true, mixAnchor: copy, day: day, editions: [a.id: copy, b.id: b])
        let fromDownloads = await local.prepare()
        #expect(offline.queueChoice([b], from: fromDownloads)?.policy == .downloadedOnly)
        input.readyIDs = []
        #expect(await input.prepare().picks.isEmpty)
        input.readyIDs = [a.id]
        input.editions = [a.id: try #require(a.retainedEdition(bytes: 8_866))]
        #expect(await input.prepare().picks.isEmpty)
        input.editions = [a.id: copy]
        var renamed = copy
        renamed.title = "Different title"
        input.mixAnchor = renamed
        #expect(await input.prepare().picks.isEmpty)
        var other = copy
        other.parts = [.init(id: "1", path: "/synthetic/1", size: 8_864, mediaVersionID: "301")]
        input.mixAnchor = other
        #expect(await input.prepare().picks.isEmpty)
    }

    @MainActor @Test func offlineMixWithoutASelectedServerKeepsAnExactReadyEditionAtDispatch() async throws {
        let a = track("1"), b = track("2"), c = track("3"), scope = savedScope(), source = try plex()
        let owner = MacQueueSelection(tracks: [a], policy: .downloadedOnly, presentation: scope.presentation)
        let launch = try #require(MacSongMixSource(owner, scope: scope, source: source))
        var input = MacDailyListening(source: source, tracks: [], retained: [a,b,c,track("4",library:"8")],
            readyIDs: [a.id,b.id], downloadsOnly: true, mixAnchor: launch.anchor, day: day)
        let mix = await input.prepare()
        #expect(mix.basis == .songMix && mix.picks.map(\.track) == [b])
        let choice = try #require(launch.queueChoice([b], from: mix))
        #expect(choice.policy == .downloadedOnly && choice.accepts(scope: scope, ready: [b.id], originals: [b.id:b]))
        #expect(!choice.accepts(scope: scope, ready: [], originals: [b.id:b]))
        var replaced = b
        replaced.parts = [.init(id: "later", path: "/later")]
        #expect(!choice.accepts(scope: scope, ready: [b.id], originals: [b.id:replaced]))
        input.readyIDs = [b.id,c.id]
        let missing = await input.prepare()
        #expect(missing.picks.isEmpty && missing.basis.isEmpty)
        #expect(MacSongMixSource(owner, scope: scope, source: source, current: QueueEntry(track: a)) == nil)
    }

    @Test func macDeviceMixRequiresTheExactRegistrationAndPlaybackSession() async throws {
        let library = DeviceLibraryID(rawValue: UUID()), session = UUID()
        func song(_ title: String, _ state: LocalMusicAvailability) -> LocalMusicRecord {
            .init(id: .init(libraryID: library, rawValue: UUID()), artifactID: UUID(),
                  originalSHA256: String(repeating: "d", count: 64), bytes: 2048, displayFilename: "silence.wav",
                  metadata: .init(title: title, artist: "Emitter"), sourceFormat: .init(codec: "PCM"),
                  decoder: .init(decodedFrames: 128, sampleRate: 48_000, channels: 1), availability: state)
        }
        let a = song("1",.ready), b = song("2",.ready), missing = song("3",.missing), absent = song("4",.ready)
        let scope = MacMusicSearchScope(presentation: UUID(), revision: UUID(), access: .device(library, session: session))
        let owner = MacQueueSelection(tracks: [a.track], policy: .automatic, presentation: scope.presentation)
        let source = MacListeningSource.device(library, session: session)
        let launch = try #require(MacSongMixSource(owner, scope: scope, source: source))
        #expect(MacSongMixSource(owner, scope: scope, source: .device(library, session: UUID())) == nil)
        var input = MacDailyListening(source: source, tracks: [a.track,b.track,missing.track,absent.track],
            records: [a,b,missing], mixAnchor: launch.anchor, day: day)
        let result = await input.prepare()
        #expect(result.picks.map(\.track) == [b.track] && result.basis == .songMix)
        input.records = [a,a,b]
        #expect(await input.prepare().picks.isEmpty)
        input.records = [b, missing]
        #expect(await input.prepare().picks.isEmpty)
    }


    private func projectedSong(library: DeviceLibraryID, title: String,
                               availability: LocalMusicAvailability = .ready) -> LocalMusicRecord {
        .init(id: .init(libraryID: library, rawValue: UUID()), artifactID: UUID(),
              originalSHA256: String(repeating: "d", count: 64), bytes: 2_048, displayFilename: "silence.wav",
              metadata: .init(title: title, artist: "Emitter", album: "Signals"),
              sourceFormat: .init(codec: "PCM"), decoder: .init(decodedFrames: 128, sampleRate: 48_000, channels: 1),
              availability: availability)
    }

    @MainActor @Test func deviceQueueAndAlbumAdmissionUseTheRegisteredEditionThroughDispatch() async throws {
        let library = DeviceLibraryID(rawValue: UUID())
        let earlier = projectedSong(library: library, title: "Earlier")
        let missing = projectedSong(library: library, title: "Missing", availability: .missing)
        let latest = LocalMusicRecord(id: earlier.id, artifactID: earlier.artifactID, originalSHA256: earlier.originalSHA256,
            bytes: earlier.bytes, displayFilename: earlier.displayFilename, metadata: .init(title: "Current", artist: "Emitter"),
            sourceFormat: earlier.sourceFormat, decoder: earlier.decoder, addedAt: earlier.addedAt)
        let before = try await DeviceMusicProjection.prepare(library: library, records: [earlier])
        let current = try await DeviceMusicProjection.prepare(library: library, records: [latest, missing])
        let scope = MacMusicSearchScope(presentation: UUID(), revision: UUID(), access: .device(library, session: UUID()))
        let stale = MacQueueSelection(tracks: [earlier.track], policy: .automatic, presentation: scope.presentation)
        let prior = try #require(MacQueueDispatch(stale, scope: scope, ready: [], originals: [:],
                                                   currentPlaylist: nil, projection: before))
        #expect(!prior.accepts(scope: scope, ready: [], originals: [:], currentPlaylist: nil, projection: current))
        #expect(!stale.accepts(scope: scope, ready: [], originals: [:], projection: current))
        #expect(current.playlistIDs(for: [latest.track, earlier.track], in: library) == nil)
        #expect(current.playlistIDs(for: [latest.track, missing.track, latest.track], in: library)?.count == 2)
        #expect(current.playlistIDs(for: [latest.track], in: nil) == nil)
        #expect(MacQueueDispatch(stale, scope: scope, ready: [], originals: [:], currentPlaylist: nil, projection: current) == nil)
        #expect(!MacAlbumPlayback([earlier.track], source: .projected(current), presentation: scope.presentation).canPlay)
        let album = MacAlbumPlayback([latest.track, missing.track, latest.track], source: .projected(current),
                                      presentation: scope.presentation)
        #expect(album.canPlay && album.isPartial && album.missingCount == 1 && album.availableCount == 2)
        let choice = album.selection
        #expect(choice.accepts(scope: scope, ready: [], originals: [:], projection: current))
        #expect(!choice.accepts(scope: scope, ready: [], originals: [:]))
        let now = try #require(MacQueueDispatch(choice, scope: scope, ready: [], originals: [:],
                                                 currentPlaylist: nil, projection: current))
        #expect(now.entries.map(\.track) == [latest.track, latest.track])
        #expect(now.accepts(scope: scope, ready: [], originals: [:], currentPlaylist: nil, projection: current))
        let updated = try await DeviceMusicProjection.prepare(library: library, records: [latest, missing])
        #expect(!now.accepts(scope: scope, ready: [], originals: [:], currentPlaylist: nil, projection: updated))
    }

    @Test func deviceSearchAndDiscoveryShareOneProjectionAndReevaluateOnlyCurrentSignals() async throws {
        let library = DeviceLibraryID(rawValue: UUID()), session = UUID()
        let a = projectedSong(library: library, title: "Arc")
        let b = projectedSong(library: library, title: "Beam")
        let c = projectedSong(library: library, title: "Curve")
        let missing = projectedSong(library: library, title: "Missing", availability: .missing)
        let projection = try await DeviceMusicProjection.prepare(library: library, records: [a,b,c,missing])
        let scope = MacMusicSearchScope(presentation: UUID(), revision: UUID(), access: .device(library, session: session))
        let worker = MacMusicSearchWorker(scope: scope)
        let input = MacMusicSearchInventory(scope: scope, tracks: [], records: [], retained: [], ready: [],
                                              projection: projection)
        let all = try await worker.search(.init("", scope: scope, onlyOnDisk: false), in: input, groupCollections: true)
        #expect(all.songs.count == 4 && all.playableIDs == Set([a,b,c].map(\.track.id)))
        let ready = try await worker.search(.init("", scope: scope, onlyOnDisk: true), in: input, groupCollections: true)
        #expect(ready.songs.map(\.track) == [a.track,b.track,c.track])
        let source = MacListeningSource.device(library, session: session)
        var listening = MacDailyListening(source: source, tracks: [], day: day, projection: projection)
        let first = await listening.prepare(favourites: [.device(a.id)])
        #expect(first.basis == .favourites && first.eligibleCount == 3)
        #expect(!first.picks.isEmpty && first.picks.allSatisfy { $0.anchor == a.track && $0.track != missing.track })
        let empty = await listening.prepare()
        #expect(empty.picks.isEmpty && empty.basis.isEmpty)
        listening.mixAnchor = b.track
        listening.queue = [QueueEntry(track: a.track)]
        let mix = await listening.prepare()
        #expect(mix.basis == .songMix && mix.picks.map(\.track) == [c.track])
        listening.mixAnchor = missing.track
        #expect(await listening.prepare(favourites: [.device(a.id)]).picks.isEmpty)
        let foreign = DeviceLibraryID(rawValue: UUID())
        let other = MacDailyListening(source: .device(foreign, session: session), tracks: [], mixAnchor: a.track,
                                      day: day, projection: projection)
        #expect(await other.prepare().picks.isEmpty)
        let stale = MacMusicSearchInventory(scope: scope, tracks: [a.track], records: [], retained: [], ready: [],
                                              projection: projection)
        let replaced = try await DeviceMusicProjection.prepare(library: library, records: [b])
        let newInventory = MacMusicSearchInventory(scope: scope, tracks: [], records: [], retained: [], ready: [],
                                                     projection: replaced)
        await #expect(throws: CancellationError.self) {
            _ = try await worker.search(.init("", scope: scope, onlyOnDisk: false), in: newInventory, groupCollections: true)
        }
        let fresh = MacMusicSearchWorker(scope: scope)
        await #expect(throws: CancellationError.self) {
            _ = try await fresh.search(.init("", scope: scope, onlyOnDisk: false), in: stale, groupCollections: true)
        }
    }

    @Test func savedDiscoveryCountsMeasuredEditionsWithoutChangingTheRenderedTitle() async throws {
        let a = track("1"), b = track("2")
        let editions = try [a.id: #require(a.retainedEdition(bytes: 8_864)), b.id: #require(b.retainedEdition(bytes: 8_864))]
        var changed = b
        changed.parts = [.init(id: "2", path: "/synthetic/2", size: 8_866)]
        let source = try plex()
        let online = MacDailyListening(source: source, tracks: [a,changed], retained: [a,b], readyIDs: [a.id,b.id],
                                       downloadsOnly: true, mixAnchor: a, day: day, editions: editions)
        let restricted = await online.prepare()
        #expect(restricted.eligibleCount == 1 && restricted.picks.isEmpty && restricted.basis.isEmpty)
        let saved = MacDailyListening(source: source, tracks: [], retained: [a,b], readyIDs: [a.id,b.id],
                                      downloadsOnly: true, mixAnchor: a, day: day, editions: editions)
        let local = await saved.prepare()
        #expect(local.eligibleCount == 2 && local.picks.map(\.track) == [b])
        #expect(local.picks.first?.track.parts.first?.size == nil)
    }

    @Test func songLabelsUseDeclaredAdvisoryAndOptInSourceFactsOnly() throws {
        var a = track("1")
        let locale = Locale(identifier: "en_US")
        a.title = "Explicit 24-bit master.flac"
        a.parts = [.init(id: "1", path: "/fixture", quality: .init(codec: "flac", sampleRate: 96_000, bitDepth: 24))]
        #expect(MacSongLabels(track: a, preferences: .init(), locale: locale).line.isEmpty)
        a.advisory = .explicit
        #expect(MacSongLabels(track: a, preferences: .init(), locale: locale).line == "Explicit")
        let preferences = MusicLabelPreferences(showExplicit: false, showQuality: true, showCodec: true)
        let labels = MacSongLabels(track: a, preferences: preferences, locale: locale)
        #expect(!labels.facts.explicit && labels.facts.sourceText == "FLAC · 24-bit · 96 kHz")
        #expect(labels.origin == .library)
        a.advisory = .clean
        a.parts = [.init(id: "1", path: "/fixture", quality: .init(codec: "not-a-codec", sampleRate: .nan, bitDepth: -1))]
        let unknown = MacSongLabels(track: a, preferences: .init(showQuality: true, showCodec: true), locale: locale)
        #expect(unknown.line.isEmpty)
    }

    @MainActor @Test func closingCommandSearchDoesNotCancelAnAcceptedPlayOrReopenStaleMenus() async throws {
        let a = track("1"), scope = savedScope(), window = MacMusicSearchSession()
        let inventory = MacMusicSearchInventory(scope: scope, tracks: [], records: [], retained: [a], ready: [a.id])
        let request = MacMusicSearchRequest("tone", scope: scope, onlyOnDisk: true)
        await window.update(request, inventory: inventory, groupCollections: false, debounce: false)
        let admission = try #require(window.admission)
        let owner = MacQueueSelection(tracks: [a], policy: .downloadedOnly,
                                      presentation: scope.presentation, search: admission)
        let dispatch = try #require(MacQueueDispatch(owner, scope: scope, ready: [a.id], originals: [a.id:a],
                                                     currentPlaylist: nil))
        window.retire()
        #expect(!owner.accepts(scope: scope, ready: [a.id], originals: [a.id:a]))
        #expect(MacQueueDispatch(owner, scope: scope, ready: [a.id], originals: [a.id:a], currentPlaylist: nil) == nil)
        #expect(dispatch.accepts(scope: scope, ready: [a.id], originals: [a.id:a], currentPlaylist: nil))
        #expect(dispatch.entries.first?.track == a && dispatch.entries.first?.playbackPolicy == .downloadedOnly)
        #expect(!dispatch.accepts(scope: scope, ready: [], originals: [a.id:a], currentPlaylist: nil))
        let updated = MacMusicSearchScope(presentation: scope.presentation, revision: UUID(), access: scope.access)
        #expect(!dispatch.accepts(scope: updated, ready: [a.id], originals: [a.id:a], currentPlaylist: nil))
        var replacement = a
        replacement.parts = [.init(id: "changed", path: "/fixture/changed")]
        #expect(!dispatch.accepts(scope: scope, ready: [a.id], originals: [a.id:replacement], currentPlaylist: nil))
    }

    @Test func favouritesAreBoundToBothPeopleServerAndLibrary() async throws {
        let source = try plex()
        let a = track("1"), b = track("2")
        let input = MacDailyListening(source: source, tracks: [a, b, track("3", person: "11"), track("4", library: "8")], day: day)
        let other = try plex("99")
        let foreign = try #require(other.plexRecording(for: a.id))
        let local = try #require(source.plexRecording(for: a.id))
        let empty = await input.prepare(favourites: [foreign])
        #expect(empty.picks.isEmpty)
        #expect(empty.eligibleCount == 2)
        let selected = await input.prepare(favourites: [local])
        #expect(selected.basis == .favourites)
        #expect(selected.picks.contains { $0.track == b && $0.anchor == a })
    }

    @Test func genuineHistoryAloneCanSeedWithoutQueueOrFavourites() async throws {
        let a = track("1"), b = track("2")
        let input = MacDailyListening(source: try plex(), tracks: [a, b], day: day)
        let plays = DiscoveryListening(qualifyingPlays: 4, lastPlayed: day.addingTimeInterval(-40 * 86_400))
        let selected = await input.prepare(history: [a.id: plays])
        #expect(selected.basis == .history)
        #expect(!selected.picks.isEmpty)
        let other = await input.prepare(history: [track("1", person: "33").id: plays])
        #expect(other.picks.isEmpty)
    }

    @Test func currentSongAndPlaylistSeedsExcludeQueuedOccurrences() async throws {
        let a = track("1"), b = track("2"), c = track("3")
        let entry = QueueEntry(track: a)
        var input = MacDailyListening(source: try plex(), tracks: [a, b, c], queue: [entry, QueueEntry(track: b)],
                                      currentOccurrence: entry.id, day: day)
        let current = await input.prepare()
        #expect(current.basis == .current)
        #expect(current.picks.map(\.id) == [c.id])
        input.currentOccurrence = UUID()
        input.savedPlaylists = [[PlaylistEntry(id: "one", track: a)]]
        let playlist = await input.prepare()
        #expect(playlist.basis == .playlists)
        #expect(playlist.picks.map(\.id) == [c.id])
    }

    @Test func unavailableSavedEditionAndAmbiguousMetadataFailClosed() async throws {
        var a = track("1")
        a.rating = Rating(halfStars: 10)
        let b = track("2"), c = track("3")
        var changed = c
        changed.parts = [.init(id: "old", path: "/synthetic/old")]
        var input = MacDailyListening(source: try plex(), tracks: [a, b, c], retained: [b, changed],
                                      downloadsOnly: true, day: day)
        let selected = await input.prepare()
        #expect(selected.basis == .ratings)
        #expect(selected.picks.map(\.id) == [b.id])
        #expect(selected.policy == .downloadedOnly)
        input.retained.append(b)
        #expect(await input.prepare().picks.isEmpty)
    }

    @Test func registeredDeviceRecordsOnly() async throws {
        let library = DeviceLibraryID(rawValue: UUID())
        func record(_ availability: LocalMusicAvailability) -> LocalMusicRecord {
            .init(id: .init(libraryID: library, rawValue: UUID()), artifactID: UUID(),
                  originalSHA256: String(repeating: "a", count: 64), bytes: 2048, displayFilename: "tone.wav",
                  metadata: .init(title: "Tone", artist: "Emitter"), sourceFormat: .init(codec: "PCM"),
                  decoder: .init(decodedFrames: 128, sampleRate: 48_000, channels: 1), availability: availability)
        }
        let a = record(.ready), b = record(.ready), c = record(.missing), d = record(.ready)
        let input = MacDailyListening(source: .device(library, session: UUID()),
            tracks: [a.track, b.track, c.track, d.track], records: [a, b, c], day: day)
        let selection = await input.prepare(favourites: [.device(a.id)])
        #expect(selection.eligibleCount == 2)
        #expect(selection.picks.contains { $0.track == b.track })
    }

    @Test func albumsAndCommandsShareAuthoredOrderAcrossMissingNumbersAndTies() throws {
        let identity = track("album").id
        func song(_ key: String, disc: Int?, number: Int?) -> Track {
            var row = track(key)
            row.albumID = identity
            row.title = "Same display title"
            row.discNumber = disc
            row.trackNumber = number
            return row
        }
        let unnumbered = song("u", disc: nil, number: nil)
        let first = song("a", disc: 1, number: 1), tied = song("b", disc: 1, number: 1)
        let end = song("end", disc: 1, number: nil), secondDisc = song("two", disc: 2, number: 1)
        let rows = [unnumbered, secondDisc, end, first, tied, first]
        let ordered = try #require(MacAlbum.grouped(rows).first?.tracks)
        #expect(ordered == MacAlbum.grouped(Array(rows.reversed())).first?.tracks)
        #expect(ordered == rows.sorted(by: MacAlbum.precedes))
        #expect(ordered.count == rows.count && ordered.filter { $0 == first }.count == 2)
        #expect(Array(ordered.suffix(3)) == [end, secondDisc, unnumbered])
        var other = unnumbered
        other.albumID = track("other").id
        #expect(MacAlbum.grouped([other, first]) == MacAlbum.grouped([first, other]))
        let stableID = MacMusicIdentity.mediaID(identity)
        #expect(!stableID.isEmpty && !stableID.contains("/") && !stableID.contains("="))
    }

    @Test func partialDeviceAlbumRespectsActualRecordAvailabilityAndAllRepeats() throws {
        let device = DeviceLibraryID(rawValue: UUID())
        func record(_ name: String, _ availability: LocalMusicAvailability) -> LocalMusicRecord {
            .init(id: .init(libraryID: device, rawValue: UUID()), artifactID: UUID(),
                  originalSHA256: String(repeating: "a", count: 64), bytes: 2048, displayFilename: "tone.wav",
                  metadata: .init(title: name, artist: "Emitter"), sourceFormat: .init(codec: "PCM"),
                  decoder: .init(decodedFrames: 128, sampleRate: 48_000, channels: 1), availability: availability)
        }
        let first = record("Z", .ready), last = record("A", .ready), missing = record("M", .missing)
        let records = macUniqueMediaIndex([first, missing, last], id: \.id.mediaID)
        let source = MacAlbumPlayback.Source.device(device, records: records)
        let tracks = [first.track, missing.track, last.track, missing.track, first.track]
        let session = UUID()
        let plan = MacAlbumPlayback(tracks, source: source, presentation: session)
        #expect(plan.isPartial && plan.totalCount == 5 && plan.missingCount == 2)
        let entries = try #require(plan.selection.entries(currentPresentation: session, retained: []))
        #expect(entries.map(\.track) == [first.track, last.track, first.track])
        #expect(Set(entries.map(\.id)).count == 3)
        #expect(!MacAlbumPlayback([missing.track], source: source, presentation: session).canPlay)
        let duplicate = macUniqueMediaIndex([first, first, first, last, missing], id: \.id.mediaID)
        #expect(duplicate[first.id.mediaID] == nil)
        #expect(!MacAlbumPlayback(tracks, source: .device(device, records: duplicate), presentation: session).isAuthorized)
        let wrong = MacAlbumPlayback.Source.device(.init(rawValue: UUID()), records: records)
        #expect(!MacAlbumPlayback(tracks, source: wrong, presentation: session).canPlay)
    }

    @Test func partialSavedAlbumRequiresExactOriginalAndCurrentPersonWithoutStreamingFallback() throws {
        let a = track("1"), b = track("2"), c = track("3"), session = UUID()
        var changed = b
        changed.parts = [.init(id: "other", path: "/synthetic/other")]
        let exact = macUniqueMediaIndex([a, changed, c], id: \.id)
        let source = MacAlbumPlayback.Source.saved(personID: "22", originals: exact)
        let plan = MacAlbumPlayback([c, a, b, a], source: source, presentation: session)
        #expect(plan.isPartial && plan.availableCount == 3 && plan.missingCount == 1)
        #expect(plan.selection.entries(currentPresentation: UUID(), retained: [a.id, c.id]) == nil)
        #expect(plan.selection.entries(currentPresentation: session, retained: [a.id]) == nil)
        let entries = try #require(plan.selection.entries(currentPresentation: session, retained: [a.id, c.id]))
        #expect(entries.map(\.track) == [c, a, a])
        #expect(entries.allSatisfy { $0.playbackPolicy == .downloadedOnly })
        #expect(!MacAlbumPlayback([a, track("9", person: "11")], source: source, presentation: session).canPlay)
        let locked = MacAlbumPlayback([a], source: .unavailable(.downloadedOnly), presentation: session)
        #expect(!locked.isAuthorized && !locked.canPlay && locked.selection.policy == .downloadedOnly)
        #expect(!MacAlbumPlayback([b], source: source, presentation: session).canPlay)
    }

    @Test func aMetadataEditKeepsOneSavedEditionEligibleAcrossDailyAlbumAndQueue() async throws {
        let a = track("1"), b = track("2")
        var edited = a
        edited.title = "Revised title"
        edited.rating = Rating(halfStars: 10)
        #expect(edited.matchesRetainedOriginal(a))
        #expect(!edited.matchesRetainedOriginal(b))
        var samePart = edited
        samePart.parts = [.init(id: "1", path: "/synthetic/1", size: 128, quality: .init(codec: "PCM"))]
        #expect(samePart.matchesRetainedOriginal(a, bytes: 128))
        #expect(!samePart.matchesRetainedOriginal(a, bytes: 127))
        var missingParts = edited
        missingParts.parts = []
        #expect(missingParts.matchesRetainedOriginal(a))
        var replaced = edited
        replaced.parts = [.init(id: "replacement", path: "/synthetic/replacement")]
        #expect(!replaced.matchesRetainedOriginal(a))
        let source = MacAlbumPlayback.Source.saved(personID: "22", originals: [a.id: a, b.id: b])
        let album = MacAlbumPlayback([edited, b, a], source: source, presentation: UUID())
        #expect(album.canPlay && album.missingCount == 0)
        let picks = await MacDailyListening(source: try plex(), tracks: [edited, b],
            retained: [a, b], downloadsOnly: true, day: day).prepare()
        #expect(picks.basis == .ratings && picks.eligibleCount == 2 && picks.policy == .downloadedOnly)
    }

    @Test func ordinaryAlbumAuthorizationCannotBeInferredFromPlayablePartsAlone() throws {
        let a = track("1"), b = track("2"), session = UUID()
        let source = MacAlbumPlayback.Source.library(try plex(), originals: [:])
        let valid = MacAlbumPlayback([a, b, a], source: source, presentation: session)
        #expect(valid.canPlay && !valid.isPartial && valid.selection.tracks == [a, b, a])
        let foreign = MacAlbumPlayback([a, track("2", library: "8")], source: source, presentation: session)
        #expect(!foreign.isAuthorized && foreign.selection.tracks.isEmpty)
        #expect(!MacAlbumPlayback([a], source: .unavailable(.automatic), presentation: session).canPlay)
    }

    @Test func repeatedSelectionsStayOfflineAndExpireWithTheWindow() throws {
        let a = track("1"), b = track("2"), session = UUID()
        let chosen = MacQueueSelection(tracks: [a, b, a], policy: .downloadedOnly, presentation: session)
        #expect(chosen.entries(currentPresentation: UUID(), retained: [a.id, b.id]) == nil)
        #expect(chosen.entries(currentPresentation: session, retained: [b.id]) == nil)
        let entries = try #require(chosen.entries(currentPresentation: session, retained: [a.id, b.id]))
        #expect(entries.map(\.track) == [a, b, a])
        #expect(entries.allSatisfy { $0.playbackPolicy == .downloadedOnly })
        #expect(Set(entries.map(\.id)).count == 3)
    }

    @Test func repeatedQueueRowsGetDistinctPositionsAfterReorderAndRemoval() {
        let song = track("a")
        let first = QueueEntry(track: song), second = QueueEntry(track: song, playbackPolicy: .downloadedOnly)
        let third = QueueEntry(track: song)
        let positions = MacQueuePositions([first, second, third])
        #expect(positions[first.id] == .init(number: 1, total: 3))
        #expect(positions[second.id] == .init(number: 2, total: 3))
        #expect(positions[third.id] == .init(number: 3, total: 3))
        let updated = MacQueuePositions([third, second])
        #expect(updated[first.id] == nil)
        #expect(updated[third.id] == .init(number: 1, total: 2))
        #expect(updated[second.id] == .init(number: 2, total: 2))
        let ambiguous = MacQueuePositions([first, second, first])
        #expect(ambiguous[first.id] == nil)
    }

    @Test func deletionOnlyReselectsAnUnchangedVisibleNeighbour() throws {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        let several = try #require(MacQueueRemovalFocus(visible: [a, b, c, d], removing: [b, c]))
        #expect(several.restoredID(visible: [a, d], selection: []) == d)
        #expect(several.restoredID(visible: [a, d], selection: [b, c]) == d)
        #expect(several.restoredID(visible: [a, d], selection: [a]) == nil)
        #expect(several.restoredID(visible: [d, a], selection: []) == nil)
        #expect(several.restoredID(visible: [a, b, d], selection: []) == nil)
        let tail = try #require(MacQueueRemovalFocus(visible: [a, b], removing: [b]))
        #expect(tail.restoredID(visible: [a], selection: []) == a)
        #expect(MacQueueRemovalFocus(visible: [a], removing: [a]) == nil)
        #expect(MacQueueRemovalFocus(visible: [a, b], removing: [c]) == nil)
    }

    @Test func sliderDragCannotJumpToAnotherOccurrenceOrBecomeAStaleKeyboardSeek() {
        let first = MacPlaybackScrub.Context(occurrence: UUID(), revision: UUID())
        let second = MacPlaybackScrub.Context(occurrence: UUID(), revision: UUID())
        var scrub = MacPlaybackScrub()
        scrub.begin(from: first, current: first, position: 8)
        #expect(scrub.update(120, from: first, current: first, duration: 300) == nil)
        #expect(scrub.display(current: first, live: 9, duration: 300) == 120)
        #expect(scrub.display(current: second, live: 1, duration: 300) == 1)
        scrub.cancelDrag()
        #expect(scrub.update(130, from: first, current: second, duration: 300) == nil)
        #expect(scrub.end(from: first, current: second, duration: 300) == nil)
        #expect(scrub.update(15, from: second, current: second, duration: 300) == 15)
        #expect(scrub.update(999, from: second, current: second, duration: 300) == 300)
        #expect(scrub.update(.nan, from: second, current: second, duration: 300) == nil)
        #expect(scrub.update(5, from: nil, current: nil, duration: 300) == nil)
        scrub.begin(from: second, current: second, position: 44)
        #expect(scrub.update(250, from: second, current: second, duration: 300) == nil)
        #expect(scrub.end(from: second, current: second, duration: 240) == 240)
        #expect(scrub.end(from: first, current: first, duration: 240) == nil)
    }

    @Test func restartedOccurrenceRejectsOldSliderCallbacksWithoutStealingTheNewDrag() {
        let first = MacPlaybackScrub.Context(occurrence: UUID(), revision: UUID())
        let restart = MacPlaybackScrub.Context(occurrence: first.occurrence, revision: UUID())
        var scrub = MacPlaybackScrub()
        scrub.begin(from: first, current: first, position: 0.01)
        #expect(scrub.update(0.12, from: first, current: first, duration: 0.17) == nil)
        #expect(scrub.display(current: restart, live: 0.02, duration: 0.17) == 0.02)
        #expect(scrub.end(from: first, current: restart, duration: 0.17) == nil)
        #expect(scrub.update(0.15, from: first, current: restart, duration: 0.17) == nil)
        #expect(scrub.update(0.04, from: restart, current: restart, duration: 0.17) == 0.04)

        scrub.begin(from: restart, current: restart, position: 0.04)
        #expect(scrub.update(0.08, from: restart, current: restart, duration: 0.17) == nil)
        scrub.begin(from: first, current: restart, position: 0.14)
        #expect(scrub.update(0.15, from: first, current: restart, duration: 0.17) == nil)
        #expect(scrub.end(from: first, current: restart, duration: 0.17) == nil)
        #expect(scrub.display(current: restart, live: 0.06, duration: 0.17) == 0.08)
        #expect(scrub.end(from: restart, current: restart, duration: 0.17) == 0.08)
        #expect(scrub.end(from: restart, current: restart, duration: 0.17) == nil)
    }

    @Test func disabledSliderDiscardsTheRemainingDragBeforeAcceptingKeys() {
        let current = MacPlaybackScrub.Context(occurrence: UUID(), revision: UUID())
        var scrub = MacPlaybackScrub()
        scrub.begin(from: current, current: current, position: 5)
        scrub.cancelDrag()
        #expect(scrub.update(12, from: current, current: current, duration: 60) == nil)
        #expect(scrub.display(current: current, live: 6, duration: 60) == 6)
        #expect(scrub.end(from: current, current: current, duration: 60) == nil)
        #expect(scrub.update(7, from: current, current: current, duration: 60) == 7)
    }

    private func checkNoOverlap(_ plan: MacPlayerLayoutPlan) {
        let area = CGRect(origin: .zero, size: plan.size)
        for (index, frame) in plan.frames.enumerated() {
            #expect(area.contains(frame))
            for other in plan.frames.dropFirst(index + 1) {
                #expect(frame.intersection(other).isEmpty)
            }
        }
    }

    @Test func longTimelineUsesMeasuredWidthsAndKeepsAUsableSliderAtLargeTextSizes() {
        #expect(MacTime.string(7_500) == "125:00")
        #expect(MacTime.string(60_002.9) == "1000:02")
        #expect(MacTime.string(.infinity) == "—")
        #expect(MacTime.string(-1) == "—")
        let short = CGSize(width: 42, height: 20), large = CGSize(width: 111, height: 28)
        let slider = CGSize(width: 128, height: 18)
        for width: CGFloat in [140, 210, 260, 372, 580] {
            let plan = MacPlayerLayoutPlan.timeline(width: width, controls: [short, slider, large])
            checkNoOverlap(plan)
            #expect(plan.size.width == width)
            #expect(plan.frames[1].width >= 104)
            #expect(plan.frames[2].width == large.width)
            // Crossing 99:59 changes elapsed width but leaves the thumb's coordinate system alone.
            let later = MacPlayerLayoutPlan.timeline(width: width, controls: [large, slider, large])
            #expect(plan.frames[1] == later.frames[1])
        }
    }

    @Test func compactFooterAndActionRowsReflowWithoutDroppingOrReorderingOutput() {
        let wide = [118, 82, 110, 58, 90].map { CGSize(width: $0, height: 32) }
        let doubled = wide.map { CGSize(width: $0.width * 2, height: $0.height * 1.25) }
        let normal = MacPlayerLayoutPlan.actions(width: 640 - 32, controls: wide)
        #expect(normal.size.height == 32)
        let compact = MacPlayerLayoutPlan.actions(width: 640 - 32, controls: doubled)
        #expect(compact.size.height > 40 && compact.size.height < 560 / 3)
        for plan in [normal, compact, MacPlayerLayoutPlan.actions(width: 960 - 48, controls: doubled)] {
            checkNoOverlap(plan)
            #expect(plan.frames.count == wide.count)
            let origins = plan.frames.map(\.origin)
            #expect(zip(origins, origins.dropFirst()).allSatisfy { previous, next in
                next.y > previous.y || (next.y == previous.y && next.x > previous.x)
            })
            // Reflect frames to exercise the leading/trailing geometry used by SwiftUI in RTL.
            let reflected = plan.frames.map { frame in
                CGRect(x: plan.size.width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
            }
            checkNoOverlap(.init(size: plan.size, frames: reflected))
        }
    }

    @Test func equalizerInactiveWindowsAvoidReadingAnotherWindowsLiveMeter() {
        var reads = 0
        func present(_ conditions: EQReactiveConditions) -> EQReactivePresentation {
            EQReactivePolicy.presentation(conditions: conditions) {
                reads += 1
                return EQReactiveSignal(playback: .playing)
            }
        }

        let suspended: [(EQReactiveConditions, EQReactiveQuietReason)] = [
            (.init(isVisible: false), .hidden),
            (.init(isWindowActive: false), .inactive),
            (.init(isAppActive: false), .inactive),
            (.init(lowPower: true), .lowPower),
            (.init(thermalLimited: true), .thermal),
            (.init(wantsDecoration: false, wantsMeasuredFeedback: false), .disabled),
            (.init(wantsMeasuredFeedback: false, reduceMotion: true), .disabled),
            (.init(wantsMeasuredFeedback: false, reduceTransparency: true), .disabled),
            (.init(wantsMeasuredFeedback: false, increasedContrast: true), .disabled)
        ]
        for (conditions, reason) in suspended {
            let result = present(conditions)
            #expect(result.status == .quiet(reason))
            #expect(!result.requestsLevels)
            #expect(result.rms == nil && result.peak == nil)
        }
        #expect(reads == 0)
        let visible = present(.init(wantsMeasuredFeedback: false))
        #expect(visible.requestsLevels)
        #expect(visible.status == .quiet(.missingIdentity))
        #expect(reads == 1)
        let hidden = present(.init(isVisible: false))
        #expect(!hidden.requestsLevels)
        #expect(reads == 1)
        for conditions in [EQReactiveConditions(reduceTransparency: true), .init(increasedContrast: true)] {
            let feedback = present(conditions)
            #expect(feedback.requestsLevels)
            #expect(feedback.status == .quiet(.missingIdentity))
        }
        #expect(reads == 3)
    }

    @Test func equalizerReduceMotionKeepsStationaryFeedbackAndExpiresStaleLevels() {
        let identity = EQReactiveIdentity(accountContextID: UUID(), occurrenceID: UUID(), playbackGenerationID: UUID())
        let stamp = EQMonotonicTime(clockDomainID: UUID(), seconds: 1)
        let frame = EQLevelObservation(identity: identity, sequence: 1, observedAt: stamp,
                                       rms: 0.25, peak: 0.5, isAvailable: true)
        var reads = 0
        func present(at seconds: Double, playback: EQReactiveSignal.PlaybackState = .playing) -> EQReactivePresentation {
            EQReactivePolicy.presentation(conditions: .init(wantsMeasuredFeedback: true, reduceMotion: true)) {
                reads += 1
                return EQReactiveSignal(currentIdentity: identity, frame: frame,
                    evaluationTime: .init(clockDomainID: stamp.clockDomainID, seconds: seconds), playback: playback)
            }
        }
        let deadline = stamp.seconds + EQReactivePolicy.maximumObservationAge
        let current = present(at: deadline)
        #expect(reads == 1)
        #expect(current.status == .measured && current.requestsLevels)
        #expect(current.rms == 0.25 && current.peak == 0.5)
        #expect(current.decorationMode == .still && current.decorationEnergy == 0 && current.peakAccent == 0)
        let expired = present(at: deadline.nextUp)
        #expect(expired.status == .quiet(.staleFrame) && expired.requestsLevels)
        #expect(expired.rms == nil && expired.peak == nil)
        let paused = present(at: deadline, playback: .paused)
        #expect(paused.status == .quiet(.paused) && !paused.requestsLevels)
        #expect(paused.rms == nil && paused.peak == nil)
    }

    @Test func timerLabelsRoundUpAndRejectInvalidValues() {
        #expect(MacSleepTimerAdmission.remainingLabel(60.1) == "1:01")
        #expect(MacSleepTimerAdmission.remainingLabel(3600) == "1:00:00")
        #expect(MacSleepTimerAdmission.remainingLabel(.nan) == nil)
        #expect(MacSleepTimerAdmission.remainingLabel(-1) == nil)
    }

    @Test func timerActionsRequireUnchangedSourceCommandOccurrenceAndRevision() {
        let source = UUID(), command = UUID(), occurrence = UUID(), revision = UUID()
        let original = MacSleepTimerAdmission(presentation: source, command: command, occurrence: occurrence, revision: revision)
        #expect(original != MacSleepTimerAdmission(presentation: UUID(), command: command, occurrence: occurrence, revision: revision))
        #expect(original != MacSleepTimerAdmission(presentation: source, command: UUID(), occurrence: occurrence, revision: revision))
        #expect(original != MacSleepTimerAdmission(presentation: source, command: command, occurrence: UUID(), revision: revision))
        #expect(original != MacSleepTimerAdmission(presentation: source, command: command, occurrence: occurrence, revision: UUID()))
    }
}
