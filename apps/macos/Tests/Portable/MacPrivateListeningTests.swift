import Foundation
import LibraryStore
import RevAMPedDomain
import Testing
@testable import MacListening

/// Exercise the same observable store adapter as the Mac scenes, using only isolated metadata.
@MainActor @Suite(.serialized)
struct MacPrivateListeningTests {
    private func withFixture(_ work: (LibraryStore, MacPrivateListening) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-MacListening-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root)
        let state = MacPrivateListening()
        defer { state.activate(nil, store: nil) }
        try await work(store, state)
    }

    private func loaded(_ state: MacPrivateListening, playCount: Int? = nil) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while state.isUpdating || state.history.isLoading || playCount.map({ $0 != state.history.playCount }) == true {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func bootstrapAndRegistrySwitchesNeverMixFavouritesOrConsent() async throws {
        try await withFixture { store, state in
            let owner = try PlexListeningPrincipal(bootstrapAccountID: "owner-A", personID: "person")
            let other = try PlexListeningPrincipal(bootstrapAccountID: "owner-B", personID: "person")
            let recording = ListeningRecordingID.plex(try .init(principal: owner, serverMachineID: "server",
                                                              libraryID: "music", recordingKey: "recording"))
            state.activate(.plex(owner), store: store)
            try await loaded(state)
            #expect(state.history.isAvailable && !state.history.isEnabled)
            let oldSession = state.history.sessionID
            let revision = try #require(state.favouriteRevision)
            state.setFavourite(true, recording: recording, revision: revision)
            state.history.setEnabled(true, in: oldSession)
            try await loaded(state)
            #expect(state.favourites == [recording])
            #expect(state.history.isEnabled)
            state.setFavourite(false, recording: recording, revision: revision)
            #expect(!state.isUpdating && state.favourites == [recording])

            state.activate(.plex(other), store: store)
            #expect(state.favourites.isEmpty && !state.history.isEnabled)
            try await loaded(state)
            #expect(state.favourites.isEmpty && state.history.sessionID != oldSession)
            state.history.setEnabled(true, in: oldSession)
            #expect(!state.history.isEnabled)
            let device = try await store.deviceLibrary()
            state.activate(.device(device), store: store)
            try await loaded(state)
            #expect(state.favourites.isEmpty && !state.history.isEnabled)
            state.activate(.plex(owner), store: store)
            try await loaded(state)
            #expect(state.favourites == [recording] && state.history.isEnabled)
            state.activate(nil, store: nil)
            #expect(state.scope == nil && state.favourites.isEmpty && state.favouriteRevision == nil)
            #expect(!state.history.isAvailable && !state.history.isEnabled)
        }
    }

    @Test func lateReadFromRetiredPersonCannotPublishAfterLock() async throws {
        try await withFixture { store, state in
            let person = try PlexListeningPrincipal(bootstrapAccountID: "owner", personID: "listener")
            state.activate(.plex(person), store: store)
            let session = state.history.sessionID
            state.activate(nil, store: nil)
            state.history.clear(in: session)
            state.history.reload(in: session)
            state.history.refreshOnForeground()
            #expect(!state.isUpdating && state.favouriteRevision == nil && state.scope == nil)
            do {
                _ = try await state.history.export(in: session)
                Issue.record("A retired library exported history")
            } catch {
                #expect(!state.history.isAvailable && state.history.history.isEmpty)
            }
            #expect(state.favouriteError == nil && state.favourites.isEmpty)
        }
    }

    @Test func pausedHistoryCannotDrivePicksAndExplicitClearKeepsFavourites() async throws {
        try await withFixture { store, state in
            let person = try PlexListeningPrincipal(bootstrapAccountID: "owner", personID: "listener")
            let source = MacListeningSource.plex(person, server: "server", library: "music")
            func song(_ key: String) -> Track {
                let id = MediaID(account: "listener", server: "server", library: "music", key: key)
                return Track(id: id, title: "Test signal \(key)", artist: "Fixture", album: "Test",
                             artistID: .init(account: id.account, server: id.server, library: id.library, key: "author"),
                             parts: [.init(id: key, path: "/fixture/\(key)")])
            }
            let first = song("a"), next = song("b")
            try await store.saveCatalog([first, next], account: "listener", server: "server", library: "music")
            state.activate(.plex(person), store: store)
            try await loaded(state)
            let session = state.history.sessionID
            state.history.setEnabled(true, in: session)
            try await loaded(state)
            let occurrence = UUID(), base = ContinuousClock.now
            for second in 0...6 {
                state.history.receive(.progress(occurrence: occurrence, recording: first.id,
                    position: Double(second), duration: 6), at: base.advanced(by: .seconds(second)))
            }
            try await loaded(state, playCount: 1)
            let firstRevision = state.history.changeID
            state.history.refreshOnForeground()
            _ = try await state.history.export(in: session) // joins the refresh
            #expect(state.history.changeID != firstRevision)
            #expect(state.history.sessionID == session && state.history.playCount == 1)
            let input = MacDailyListening(source: source, tracks: [first, next], day: .now)
            let personalized = await input.prepare(history: state.history.history)
            #expect(personalized.basis == .history)
            #expect(personalized.picks.contains { $0.track.id == next.id })
            let data = try await state.history.export(in: session)
            let document = String(decoding: data, as: UTF8.self)
            #expect(!document.contains("listener") && !document.contains("Test signal"))
            state.history.setEnabled(false, in: session)
            #expect(state.history.history.isEmpty)
            try await loaded(state)
            state.history.refreshOnForeground()
            _ = try await state.history.export(in: session)
            #expect(!state.history.isEnabled && state.history.history.isEmpty)
            let paused = await input.prepare(history: state.history.history)
            #expect(paused.picks.isEmpty && state.history.playCount == 1)
            let recording = try #require(source.plexRecording(for: next.id))
            let revision = try #require(state.favouriteRevision)
            state.setFavourite(true, recording: recording, revision: revision)
            state.history.clear(in: session)
            try await loaded(state, playCount: 0)
            #expect(!state.history.isEnabled && state.favourites == [recording])
        }
    }

    @Test func musicStorageReviewsDoNotCreateDeviceLibrariesOrAcceptReplacedSessions() async throws {
        try await withFixture { store, _ in
            let scope = MusicLibraryContext.plex(.init(account: "person", server: "fixture", library: "music"))
            let session = MacMusicStorageSession(presentation: UUID(), profile: UUID(), source: scope, store: store)
            let review = try await session.review(in: store, includeImports: false)
            #expect(review.summary.files == 0 && !review.canIncludeImports && !review.includesImports)
            #expect(!review.accepts(session, confirmation: review.id, includeImports: false))
            #expect(await store.savedDeviceLibraryID() == nil)
            await #expect(throws: OriginalStorageError.changed) {
                _ = try await session.review(in: store, includeImports: true)
            }
            #expect(await store.savedDeviceLibraryID() == nil)
            #expect(!String(reflecting: session).contains("person"))
            #expect(!String(reflecting: review).contains("fixture"))
            let local = try await store.deviceLibrary()
            let registry = MacMusicStorageSession(presentation: UUID(), profile: UUID(), source: .device(local), store: store)
            let localOnly = try await registry.review(in: store, includeImports: false)
            #expect(!localOnly.canIncludeImports && !localOnly.includesImports && localOnly.summary.songs == 0)
            await #expect(throws: OriginalStorageError.changed) {
                _ = try await registry.review(in: store, includeImports: true)
            }
        }
    }

    /// 0.1 seconds of digital silence, generated inside this test's private directory.
    private func silentWave() -> Data {
        var data = Data()
        func text(_ value: String) { data.append(contentsOf: value.utf8) }
        func little<T: FixedWidthInteger>(_ value: T) {
            var word = value.littleEndian
            withUnsafeBytes(of: &word) { data.append(contentsOf: $0) }
        }
        let length: UInt32 = 8_820
        text("RIFF")
        little(36 + length)
        text("WAVEfmt ")
        little(UInt32(16))
        little(UInt16(1))
        little(UInt16(1))
        little(UInt32(44_100))
        little(UInt32(88_200))
        little(UInt16(2))
        little(UInt16(16))
        text("data")
        little(length)
        data.append(Data(repeating: 0, count: Int(length)))
        return data
    }


    private func withSavedSong(_ work: (LibraryStore, URL, OfflineTrack, MacMusicSearchScope) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacSavedSong-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("silence.wav")
        try silentWave().write(to: source, options: .withoutOverwriting)
        let store = try LibraryStore(root: root)
        let id = MediaID(account: "person", server: "fixture", library: "music", key: "1")
        let part = MediaPart(id: "1", path: "/library/parts/1/audio.wav", quality: .init(codec: "flac"))
        let song = Track(id: id, title: "Saved original", artist: "Fixture", album: "Silence", parts: [part])
        let file = try await store.importOriginalFile(source, track: song, part: part,
                                                       retentionID: MacRetainedMusic.retentionID(for: id))
        let scope = MacMusicSearchScope(presentation: UUID(), revision: UUID(),
            access: .server(person: id.account, server: nil, library: nil, savedSession: UUID()))
        try await work(store, source, file, scope)
        #expect(try Data(contentsOf: source) == silentWave())
    }

    private func refreshed(_ track: Track, bytes: Int64?) throws -> Track {
        var result = track
        let part = try #require(track.parts.first)
        result.title = "Refreshed title"
        result.parts = [.init(id: part.id, path: part.path, size: bytes, quality: part.quality)]
        return result
    }

    @Test func measuredOriginalControlsSavedPlaylistCommandsAndDeferredAdmission() async throws {
        try await withSavedSong { store, _, file, scope in
            let retained = try await MacRetainedMusic.read(in: store, account: file.id.account)
            #expect(file.bytes == 8_864 && file.track.parts.first?.size == nil)
            #expect(retained.tracks == [file.track] && retained.editions[file.id]?.parts.first?.size == file.bytes)
            let refreshed = try self.refreshed(file.track, bytes: file.bytes)
            let conflicting = try self.refreshed(file.track, bytes: file.bytes + 2)
            let lease = try #require(try await store.acquirePlaybackLease(matching: refreshed))
            try await store.releasePlaybackLease(lease.id)
            #expect(try await store.acquirePlaybackLease(matching: conflicting) == nil)
            for item in [file.track, refreshed, conflicting] {
                let expected = item != conflicting
                #expect((retained.file(for: item) != nil) == expected)
                let choice = MacAlbumPlayback([item], source: .saved(personID: file.id.account, originals: retained.editions),
                                               presentation: scope.presentation)
                #expect(choice.canPlay == expected)
                let created = try await store.createLocalPlaylist(title: UUID().uuidString, account: file.id.account,
                                                                  tracks: [item, item])
                let current = await store.localPlaylists(account: file.id.account)
                let list = try #require(current.first { $0.id == created.id })
                let filter = MacLocalPlaylistFilter()
                filter.update(list, query: "")
                let first = try #require(list.entries.first)
                let row = try #require(filter.capture([first.id], in: list, query: ""))
                let header = try #require(MacLocalPlaylistAdmission.whole(list))
                for target in [row, header] {
                    let selection = target.selection(policy: .downloadedOnly, presentation: scope.presentation, search: nil)
                    #expect(selection.accepts(scope: scope, ready: retained.ids, originals: retained.editions,
                                              currentPlaylist: list) == expected)
                    let dispatch = MacQueueDispatch(selection, scope: scope, ready: retained.ids,
                                                    originals: retained.editions, currentPlaylist: list)
                    #expect((dispatch != nil) == expected)
                    if let dispatch {
                        #expect(dispatch.entries.allSatisfy { $0.track == item && $0.playbackPolicy == .downloadedOnly })
                        #expect(dispatch.accepts(scope: scope, ready: retained.ids, originals: retained.editions,
                                                 currentPlaylist: list))
                    }
                }
            }
        }
    }

    @Test func searchDisplaysOriginalMetadataAndExcludesConflictingSizesAfterDismissal() async throws {
        try await withSavedSong { store, _, file, scope in
            let retained = try await MacRetainedMusic.read(in: store, account: file.id.account)
            let exact = try self.refreshed(file.track, bytes: file.bytes)
            let conflict = try self.refreshed(file.track, bytes: file.bytes + 2)
            let locale = Locale(identifier: "en_US")
            let labels = MusicLabelPreferences(showQuality: true, showCodec: true)
            for item in [exact, conflict] {
                let online = MacMusicSearchScope(presentation: scope.presentation, revision: UUID(),
                    access: .server(person: item.id.account, server: item.id.server, library: item.id.library, savedSession: UUID()))
                let inventory = MacMusicSearchInventory(scope: online, tracks: [item], records: [],
                    retained: retained.tracks, ready: retained.ids, editions: retained.editions)
                let worker = MacMusicSearchWorker(scope: online)
                let results = try await worker.search(.init("", scope: online, onlyOnDisk: false),
                                                       in: inventory, groupCollections: true)
                #expect(results.songs.map(\.track) == [item])
                #expect(results.downloadedIDs.contains(item.id) == (item == exact))
                let saved = try await worker.search(.init("", scope: online, onlyOnDisk: true),
                                                    in: inventory, groupCollections: true)
                #expect(saved.songs.map(\.track) == [file.track] && saved.downloadedIDs == [item.id])
                #expect(saved.visibleAlbums.first?.tracks == [file.track])
                let details = MacSongLabels(track: item, preferences: labels, locale: locale, saved: retained.file(for: item))
                #expect((details.origin == .library) == (item == conflict))
            }

            let request = MacMusicSearchRequest("", scope: scope, onlyOnDisk: true)
            let input = MacMusicSearchInventory(scope: scope, tracks: [], records: [], retained: retained.tracks,
                                                 ready: retained.ids, editions: retained.editions)
            let window = MacMusicSearchSession()
            await window.update(request, inventory: input, groupCollections: true, debounce: false)
            let admission = try #require(window.admission)
            let selection = MacQueueSelection(tracks: [exact], policy: .downloadedOnly,
                                               presentation: scope.presentation, search: admission)
            let dispatch = try #require(MacQueueDispatch(selection, scope: scope, ready: retained.ids,
                                                          originals: retained.editions, currentPlaylist: nil))
            window.retire()
            #expect(dispatch.accepts(scope: scope, ready: retained.ids, originals: retained.editions, currentPlaylist: nil))
            let resized = try #require(file.track.retainedEdition(bytes: file.bytes + 2))
            #expect(!dispatch.accepts(scope: scope, ready: retained.ids, originals: [file.id: resized], currentPlaylist: nil))
            #expect(!selection.accepts(scope: scope, ready: retained.ids, originals: retained.editions))
        }
    }

    @Test func staleRemovalCannotAffectAReplacementEvenAtTheSameSizeAndPath() async throws {
        try await withSavedSong { store, source, file, scope in
            let before = try await MacRetainedMusic.read(in: store, account: file.id.account)
            let choice = MacQueueSelection(tracks: [file.track, file.track], policy: .downloadedOnly,
                                            presentation: scope.presentation)
            let removal = try #require(MacDownloadRemoval(choice, scope: scope, retained: before))
            #expect(removal.count == 1 && !String(reflecting: removal).contains(file.id.account))
            let changed = MacMusicSearchScope(presentation: scope.presentation, revision: UUID(), access: scope.access)
            #expect(!removal.accepts(changed, retained: before, confirmation: removal.id))
            await #expect(throws: CancellationError.self) {
                try await removal.remove(in: store, current: scope, confirmation: UUID())
            }
            let reason = MacRetainedMusic.retentionID(for: file.id)
            try await store.removeRetention(reason, account: file.id.account, matching: file)
            let part = try #require(file.track.parts.first)
            let replacement = try await store.importOriginalFile(source, track: file.track, part: part, retentionID: reason)
            #expect(file.artifactID != replacement.artifactID && file.track == replacement.track)
            let current = try await MacRetainedMusic.read(in: store, account: file.id.account)
            #expect(!removal.accepts(scope, retained: current, confirmation: removal.id))
            await #expect(throws: MacDownloadRemovalError.changed) {
                try await removal.remove(in: store, current: scope, confirmation: removal.id)
            }
            #expect(await store.downloads(account: file.id.account) == [replacement])
            let fresh = try #require(MacDownloadRemoval(choice, scope: scope, retained: current))
            try await fresh.remove(in: store, current: scope, confirmation: fresh.id)
            #expect(await store.downloads(account: file.id.account).isEmpty)
        }
    }

    @Test func manualRemovalPreservesPlaylistOwnershipAndOffersNoPlaylistOnlyAction() async throws {
        try await withSavedSong { store, _, file, scope in
            let owner = file.id.account
            let collection = try await store.saveDownloadedPlaylistSnapshot(collectionID: "mac-playlist:" + UUID().uuidString.lowercased(),
                account: owner, title: "Repeated", origin: .plex(.init(account: owner, server: "fixture", library: "playlists", key: "9")),
                occurrences: [.init(track: file.track), .init(track: file.track)])
            let before = try await MacRetainedMusic.read(in: store, account: owner)
            let choice = MacQueueSelection(tracks: [file.track], policy: .downloadedOnly, presentation: scope.presentation)
            let conflict = MacQueueSelection(tracks: [try self.refreshed(file.track, bytes: file.bytes + 2)], policy: .downloadedOnly,
                             presentation: scope.presentation)
            #expect(MacDownloadRemoval(conflict, scope: scope, retained: before) == nil)
            let removal = try #require(MacDownloadRemoval(choice, scope: scope, retained: before))
            try await removal.remove(in: store, current: scope, confirmation: removal.id)
            let after = try await MacSavedMusicInventory.read(in: store, account: owner)
            #expect(after.playlists.first?.availableOccurrenceCount == 2)
            #expect(after.retained.file(for: file.track) == file)
            #expect(MacDownloadRemoval(choice, scope: scope, retained: after.retained) == nil)
            let snapshot = try await store.downloadsSnapshot(account: owner)
            #expect(snapshot.retains(file.artifactID, for: collection.id))
            #expect(!snapshot.retains(file.artifactID, for: MacRetainedMusic.retentionID(for: file.id)))
            await #expect(throws: MacDownloadRemovalError.changed) {
                try await removal.remove(in: store, current: scope, confirmation: removal.id)
            }
        }
    }


    @Test func devicePlayRechecksOccurrencesBeforeDispatchEvenWhenEveryRecordingStillMatches() async throws {
        try await withSavedSong { store, source, _, _ in
            let library = try await store.deviceLibrary()
            _ = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: .init(minimumFreeBytes: 0))
            let records = await store.localMusic(in: library)
            let track = try #require(records.first?.track)
            let projection = try await DeviceMusicProjection.prepare(library: library, records: records)
            let collection = MacDeviceCollectionModel(store: store)
            await collection.activate(library: library, projection: projection)
            let session = collection.librarySessionID
            let scope = MacMusicSearchScope(presentation: UUID(), revision: UUID(),
                                            access: .device(library, session: session))
            let playlist = try #require(await collection.create(title: "Repeat", tracks: [track, track]))
            let snapshot = try #require(await collection.snapshot(playlist.id))
            let ids = snapshot.entries.map(\.id)
            try #require(ids.count == 2)
            let first = try #require(MacDevicePlaylistAdmission(snapshot, session: session, selecting: [ids[0]]))
            let last = try #require(MacDevicePlaylistAdmission(snapshot, session: session, selecting: [ids[1]]))
            #expect(first != last && first.tracks == last.tracks)
            #expect(last.occurrenceIDs == [ids[1]])
            let selected = last.selection(presentation: scope.presentation)
            let action = try #require(MacQueueDispatch(selected, scope: scope, ready: [], originals: [:],
                currentPlaylist: nil, projection: projection, deviceCollection: collection))
            #expect(action.entries.map(\.track) == [track])
            #expect(action.accepts(scope: scope, ready: [], originals: [:], currentPlaylist: nil,
                                   projection: projection, deviceCollection: collection))
            #expect(!action.accepts(scope: scope, ready: [], originals: [:], currentPlaylist: nil, projection: projection))
            let unrelated = try #require(await collection.create(title: "Other"))
            #expect(unrelated.id != playlist.id)
            #expect(action.accepts(scope: scope, ready: [], originals: [:], currentPlaylist: nil,
                                   projection: projection, deviceCollection: collection))
            try #require(await collection.remove([ids[1]], from: playlist))
            #expect(collection.librarySessionID == session && projection.canPlay(track, in: library))
            #expect(!action.accepts(scope: scope, ready: [], originals: [:], currentPlaylist: nil,
                                    projection: projection, deviceCollection: collection))
            #expect(!selected.accepts(scope: scope, ready: [], originals: [:], projection: projection,
                                      deviceCollection: collection))
            let current = try #require(await collection.snapshot(playlist.id))
            let remaining = try #require(MacDevicePlaylistAdmission(current, session: session, selecting: [ids[0]]))
            #expect(remaining.selection(presentation: scope.presentation).accepts(scope: scope, ready: [],
                     originals: [:], projection: projection, deviceCollection: collection))
        }
    }

    @Test func deviceRemovalRechecksPlaylistOrderAtCommitWithoutBlockingUnrelatedChanges() async throws {
        try await withSavedSong { store, source, _, _ in
            let library = try await store.deviceLibrary()
            _ = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: .init(minimumFreeBytes: 0))
            let record = try #require(await store.localMusic(in: library).first)
            let copies = [record.id, record.id]
            for samePlaylist in [true, false] {
                let reviewed = try await store.createDevicePlaylist(title: "Reviewed", recordings: copies, in: library)
                let other = try await store.createDevicePlaylist(title: "Other", recordings: copies, in: library)
                let target = samePlaylist ? reviewed : other
                let model = MacDeviceCollectionModel(store: store, beforeCommit: {
                    // The IDs survive this edit, but the second copy now comes first.
                    _ = try? await store.editDevicePlaylist(target.id, in: library,
                                                           intent: .move([target.entries[1].id], after: nil))
                })
                await model.activate(library: library, records: [record])
                let prior = model.journal.count
                let removed = await model.remove([reviewed.entries[1].id], from: reviewed,
                                                 expectedSessionID: model.librarySessionID)
                #expect(removed == !samePlaylist)
                let changed = try await store.devicePlaylist(target.id, in: library)
                #expect(changed?.playlist.entries == Array(target.entries.reversed()))
                let current = try await store.devicePlaylist(reviewed.id, in: library)
                #expect(current?.playlist.entries == (samePlaylist ? Array(reviewed.entries.reversed()) : [reviewed.entries[0]]))
                let journal = try await store.devicePlaylistJournal(in: library)
                #expect(journal.count == prior + (samePlaylist ? 1 : 2))
                #expect((model.error != nil) == samePlaylist)
            }
        }
    }

    @Test(arguments: [true, false])
    func deviceMoveRechecksTheAnchorOrderAtCommit(samePlaylist: Bool) async throws {
        try await withSavedSong { store, source, _, _ in
            let library = try await store.deviceLibrary()
            _ = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: .init(minimumFreeBytes: 0))
            let record = try #require(await store.localMusic(in: library).first)
            let copies = Array(repeating: record.id, count: 3)
            let reviewed = try await store.createDevicePlaylist(title: "Reviewed", recordings: copies, in: library)
            let other = try await store.createDevicePlaylist(title: "Other", recordings: copies, in: library)
            let target = samePlaylist ? reviewed : other
            let ids = reviewed.entries.map(\.id), order = target.entries.map(\.id)
            let model = MacDeviceCollectionModel(store: store, beforeCommit: {
                // Swap the last two copies. Every ID survives, but the reviewed end anchor is now in the middle.
                _ = try? await store.editDevicePlaylist(target.id, in: library, intent: .move([order[2]], after: order[0]))
            })
            await model.activate(library: library, records: [record])
            let prior = model.journal
            let moved = await model.move([ids[0]], in: reviewed, after: ids[2], expectedSessionID: model.librarySessionID)
            #expect(moved == !samePlaylist)
            #expect((model.error != nil) == samePlaylist)
            let changed = try await store.devicePlaylist(target.id, in: library)
            #expect(changed?.playlist.entries.map(\.id) == [order[0], order[2], order[1]])
            let current = try await store.devicePlaylist(reviewed.id, in: library)
            let expected = samePlaylist ? [ids[0], ids[2], ids[1]] : [ids[1], ids[2], ids[0]]
            #expect(current?.playlist.entries.map(\.id) == expected)
            let journal = try await store.devicePlaylistJournal(in: library)
            #expect(Array(journal.prefix(prior.count)) == prior)
            #expect(journal.dropFirst(prior.count).map(\.playlistID) == (samePlaylist ? [target.id] : [target.id, reviewed.id]))
        }
    }

    @Test func deviceSelectionRequiresAnExactAndCompleteMappingOfEntries() async throws {
        try await withSavedSong { store, source, _, _ in
            let library = try await store.deviceLibrary()
            _ = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: .init(minimumFreeBytes: 0))
            let record = try #require(await store.localMusic(in: library).first)
            let list = try await store.createDevicePlaylist(title: "Two", recordings: [record.id, record.id], in: library)
            let snapshot = try #require(await store.devicePlaylist(list.id, in: library))
            let entries = snapshot.entries
            try #require(entries.count == 2)
            let session = UUID()
            let all = try #require(MacDevicePlaylistAdmission(snapshot, session: session, selecting: nil))
            #expect(all.tracks == [record.track, record.track] && all.occurrenceIDs == entries.map(\.id))
            #expect(MacDevicePlaylistAdmission(snapshot, session: session, selecting: []) == nil)
            #expect(MacDevicePlaylistAdmission(snapshot, session: session, selecting: [entries[0].id, UUID()]) == nil)
            for invalid in [[entries[0]], [entries[0], entries[0]], [entries[1], entries[0]]] {
                let stale = DevicePlaylistSnapshot(playlist: list, entries: invalid, canUndo: false)
                #expect(MacDevicePlaylistAdmission(stale, session: session, selecting: [entries[0].id]) == nil)
            }
            var duplicate = list
            duplicate.entries[1] = duplicate.entries[0]
            let broken = DevicePlaylistSnapshot(playlist: duplicate, entries: [entries[0], entries[0]], canUndo: false)
            #expect(MacDevicePlaylistAdmission(broken, session: session, selecting: nil) == nil)
        }
    }

    private actor DelayedPlaylistRead {
        private var reads = 0
        private var waiting: CheckedContinuation<Void, Never>?
        var hasPaused: Bool { waiting != nil }
        func delaySecondRead() async {
            reads += 1
            if reads == 2 { await withCheckedContinuation { waiting = $0 } }
        }
        func resume() {
            waiting?.resume()
            waiting = nil
        }
    }

    @Test func devicePlaylistRefreshRejectsEarlierRowsDuringAReadWithoutLosingTheCurrentVersion() async throws {
        try await withSavedSong { store, source, _, _ in
            let library = try await store.deviceLibrary()
            _ = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: .init(minimumFreeBytes: 0))
            let records = await store.localMusic(in: library)
            let actual = try #require(records.first)
            let prior = LocalMusicRecord(id: actual.id, artifactID: actual.artifactID, originalSHA256: actual.originalSHA256,
                bytes: actual.bytes, displayFilename: actual.displayFilename,
                metadata: .init(title: "Earlier title"), sourceFormat: actual.sourceFormat, decoder: actual.decoder,
                duration: actual.duration, addedAt: actual.addedAt)
            let previous = try await DeviceMusicProjection.prepare(library: library, records: [prior])
            let current = try await DeviceMusicProjection.prepare(library: library, records: records)
            let gate = DelayedPlaylistRead()
            let model = MacDeviceCollectionModel(store: store, stateReader: { store, library in
                await gate.delaySecondRead()
                return try await MacDeviceCollectionModel.readState(store: store, library: library)
            })
            await model.activate(library: library, projection: previous)
            let session = model.librarySessionID
            #expect(model.canEdit && previous.canPlay(prior.track, in: library))
            let refresh = Task { await model.refresh(projection: current) }
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while await !gate.hasPaused {
                try #require(ContinuousClock.now < deadline)
                await Task.yield()
            }
            #expect(model.isLoading)
            #expect(!current.canPlay(prior.track, in: library))
            #expect(current.canPlay(actual.track, in: library))
            let stale = await model.create(title: "Older row", tracks: [prior.track], expectedSessionID: session)
            #expect(stale == nil)
            await gate.resume()
            await refresh.value
            #expect(model.playlists.isEmpty && model.librarySessionID == session && model.canEdit)
            let saved = await model.create(title: "Current row", tracks: [actual.track, actual.track], expectedSessionID: session)
            #expect(saved?.entries.map(\.recordingID) == [actual.id, actual.id])
            await model.refresh(projection: nil)
            #expect(!model.canEdit)
            #expect(await model.create(title: "Unverified", tracks: [actual.track], expectedSessionID: session) == nil)
            #expect(model.playlists.count == 1)
        }
    }

    @Test func musicStorageRequiresAConfirmedCurrentReviewAndPreservesScopedRecordings() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-MacStorage-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("silence.wav")
        let audio = silentWave()
        try audio.write(to: source, options: .withoutOverwriting)
        let store = try LibraryStore(root: root)
        let scope = MusicLibraryContext.plex(.init(account: "person", server: "fixture", library: "music"))
        let session = MacMusicStorageSession(presentation: UUID(), profile: UUID(), source: scope, store: store)
        let local = try await store.deviceLibrary()
        _ = try await store.importLocalMusic([source], into: local, batchID: UUID(), policy: .init(minimumFreeBytes: 0))
        let deviceIDs = await store.localMusic(in: local).map(\.id)
        #expect(deviceIDs.count == 1)
        var songs: [Track] = []
        for key in ["1","2","3"] {
            let id = MediaID(account: key == "3" ? "excluded" : "person", server: "fixture", library: "music", key: key)
            let part = MediaPart(id: key, path: "/library/parts/\(key)/audio.wav", size: Int64(audio.count))
            let song = Track(id: id, title: "Synthetic \(key)", artist: "Fixture", album: "Silence", parts: [part])
            _ = try await store.importOriginalFile(source, track: song, part: part, retentionID: key)
            songs.append(song)
        }
        _ = try await store.saveDownloadedPlaylistSnapshot(
            collectionID: "mac-playlist:" + UUID().uuidString.lowercased(), account: "person", title: "Fixture",
            origin: .plex(.init(account: "person", server: "fixture", library: "playlists", key: "9")),
            occurrences: [.init(track: songs[0]), .init(track: songs[1]), .init(track: songs[0])])
        let inventory = try await MacSavedMusicInventory.read(in: store, account: "person")
        #expect(inventory.playlists.first?.availableOccurrenceCount == 3)
        #expect(Set(inventory.originals.map(\.id)) == Set(songs.prefix(2).map(\.id)))
        let excluded = try await MacSavedMusicInventory.read(in: store, account: "excluded")
        #expect(excluded.playlists.isEmpty && excluded.originals.map(\.id) == [songs[2].id])
        let saved = try #require(await store.downloads(account: "person").first { $0.id == songs[0].id })
        let labels = MusicLabelPreferences(showQuality: true, showCodec: true)
        let locale = Locale(identifier: "en_US")
        let actual = MacSongLabels(track: songs[0], preferences: labels, locale: locale, saved: saved)
        #expect(actual.origin == .saved && actual.facts == labels.labels(advisory: nil, source: saved.storedAudioQuality, locale: locale))
        var changed = songs[0]
        changed.parts = [.init(id: "other", path: "/synthetic/replacement", quality: .init(codec: "AAC"))]
        let reported = MacSongLabels(track: changed, preferences: labels, locale: locale, saved: saved)
        #expect(reported.origin == .library && reported.facts.sourceText == "AAC")
        let single = try await session.review(in: store, includeImports: false)
        #expect(single.summary.songs == 2 && single.summary.files == 2 && single.canIncludeImports)
        #expect(single.summary.possibleDuplicateFiles == 1 && !single.includesImports)
        let combined = try await session.review(in: store, includeImports: true)
        #expect(combined.summary.songs == 3 && combined.summary.possibleDuplicateFiles == 2)
        #expect(combined.summary.possibleDuplicateBytes == Int64(audio.count * 2) && combined.includesImports)
        let different = MacMusicStorageSession(presentation: session.presentation, profile: UUID(), source: scope, store: store)
        let switched = MacMusicStorageSession(presentation: UUID(), profile: session.profile, source: scope, store: store)
        let reopenedPane = MacMusicStorageSession(presentation: session.presentation, profile: session.profile,
                                                  source: scope, store: store, pane: UUID())
        #expect(!combined.accepts(reopenedPane, confirmation: combined.id, includeImports: true))
        #expect(!combined.accepts(different, confirmation: combined.id, includeImports: true))
        #expect(!combined.accepts(switched, confirmation: combined.id, includeImports: true))
        #expect(!combined.accepts(session, confirmation: single.id, includeImports: true))
        #expect(!combined.accepts(session, confirmation: combined.id, includeImports: false))
        await #expect(throws: CancellationError.self) {
            _ = try await combined.optimize(in: store, current: different, confirmation: combined.id, includeImports: true)
        }
        let lease = try #require(try await store.acquirePlaybackLease(matching: songs[0]))
        await #expect(throws: OriginalStorageError.busy) {
            _ = try await combined.optimize(in: store, current: session, confirmation: combined.id, includeImports: true)
        }
        try await store.releasePlaybackLease(lease.id)
        _ = try await store.createLocalPlaylist(title: "New revision", account: "person", tracks: [songs[0],songs[0]])
        await #expect(throws: OriginalStorageError.changed) {
            _ = try await combined.optimize(in: store, current: session, confirmation: combined.id, includeImports: true)
        }
        let latest = try await session.review(in: store, includeImports: true)
        let result = try await latest.optimize(in: store, current: session, confirmation: latest.id, includeImports: true)
        #expect(result.verifiedFiles == 3 && result.removedFiles == 2)
        #expect(result.removedFileBytes == Int64(audio.count * 2) && result.after.fileBytes == Int64(audio.count))
        #expect(result.after.files == 1 && result.after.songs == 3 && result.after.possibleDuplicateFiles == 0)
        #expect(try Data(contentsOf: source) == audio)
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.localPlaylists(account: "person").first?.entries.map(\.track) == [songs[0],songs[0]])
        #expect(await reopened.localMusic(in: local).map(\.id) == deviceIDs)
        let first = try #require(try await reopened.localURL(for: songs[0].id))
        let second = try #require(try await reopened.localURL(for: songs[1].id))
        let foreign = try #require(try await reopened.localURL(for: songs[2].id))
        #expect(first == second && first != foreign)
        #expect(try Data(contentsOf: first) == audio)
        #expect(try Data(contentsOf: foreign) == audio)
    }

}
