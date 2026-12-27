import Foundation
import LibraryStore
import RevAMPedDomain
import Testing
@testable import ListeningBridge

/// No credentials, HTTP transport or UI framework. These drive the same bridge,
/// constrained navigation and offline Store turn selected by the car scene.
@MainActor private final class CarPlayFixture {
    let bridge = IntegrationBridge()
    var active = true
    var device = false
    var epoch = UUID()
    var restored: (() -> Void)?
    var calls = [String]()
    var personal: CarPlayListening?
    var saved = [IntegrationSavedPlaylist(id: "trip", readID: UUID(), title: "Trip", availableCount: 3, totalCount: 4)]
    var selected: (@MainActor (IntegrationSavedPlaylist) async throws -> Void)?
    var songs = [IntegrationTrack(id: "song", title: "Arrival", artist: "Fixture")]
    var hasQueue = true

    func install(savedPlayback: Bool = true) {
        var configuration = IntegrationBridge.Configuration(
            isAuthorized: { [unowned self] in active }, hasQueue: { [unowned self] in hasQueue },
            tracks: { Issue.record("CarPlay requested voice catalogue"); return [] },
            offlineTracks: { Issue.record("CarPlay requested all downloads"); return [] },
            playlists: { Issue.record("CarPlay requested all playlists"); return [] },
            playTrack: { [unowned self] _ in calls.append("library") },
            playPlaylist: { [unowned self] _ in calls.append("online") },
            pause: {}, resume: {}, next: {}, openDownloads: {},
            ensureReady: { [unowned self] in restored?() },
            deviceLibraryContextID: { [unowned self] in device ? epoch : nil },
            playScopedTrack: { [unowned self] _, _ in calls.append("device") },
            playDownloadedTrack: { [unowned self] _ in calls.append("offline") },
            presentationID: { [unowned self] in epoch },
            browseRows: { [unowned self] limit in
                .init(tracks: Array(songs.prefix(limit)), offline: Array(songs.prefix(limit)),
                      playlists: [.init(id: "trip", title: "Trip", trackCount: 4)], saved: saved)
            },
            listeningSource: { [unowned self] in personal }
        )
        if savedPlayback {
            configuration.playSavedPlaylist = { [unowned self] row in
                try await selected?(row)
                calls.append("saved")
            }
        }
        bridge.configure(configuration)
    }
}

private func song(_ index: Int, account: String = "71", section: String = "7") -> Track {
    .init(id: .init(account: account, server: "server", library: section, key: String(index)),
          title: "Study \(index)", artist: "Fixture", album: "Generated",
          parts: [.init(id: "part-\(index)", path: "/library/parts/\(index)/study.wav", size: nil)])
}

private func fixtureSource(allowHistory: Bool = true, count: Int = 200) throws -> CarPlayListening {
    let principal = try PlexListeningPrincipal(bootstrapAccountID: "parent", personID: "71")
    let other = try PlexListeningPrincipal(bootstrapAccountID: "other", personID: "71")
    let included = try PlexListeningRecording(principal: principal, serverMachineID: "server", libraryID: "7",
                                               recordingKey: String(count - 1))
    let excluded = try PlexListeningRecording(principal: other, serverMachineID: "server", libraryID: "7",
                                               recordingKey: "1")
    let source = (0..<count).map { song($0) }
    let outside = [song(1, account: "72"), song(1, section: "8")]
    let time = Date(timeIntervalSince1970: 1_760_000_000)
    var history = [MediaID: DiscoveryListening]()
    for index in 0..<12 { history[source[index].id] = .init(qualifyingPlays: 1, lastPlayed: time.addingTimeInterval(Double(index))) }
    history[source[2].id] = .init(qualifyingPlays: 0, lastPlayed: time.addingTimeInterval(30))
    history[source[3].id] = .init(qualifyingPlays: 1, lastPlayed: .distantFuture)
    for track in outside { history[track.id] = .init(qualifyingPlays: 1, lastPlayed: time.addingTimeInterval(40)) }
    return .init(identity: .init(activation: UUID(), favouritesRevision: 2, historyRevision: allowHistory ? UUID() : nil),
                 source: .plex(principal, server: "server", library: "7"), tracks: source + outside,
                 favourites: [.plex(included), .plex(excluded)], history: history)
}

@MainActor @Suite struct CarPlayLibraryTests {
    @Test func everyVehicleListSharesOneBoundAcrossSectionsAndPreservesActionType() throws {
        let fixture = CarPlayFixture()
        fixture.songs = (0..<200).map { IntegrationTrack(id: "song-\($0)", title: "Song \($0)", artist: "Fixture") }
        fixture.install()
        let page = try #require(fixture.bridge.browse(limit: 1_000))
        for tabs in [0, 1, 2, 3, 4, 8] {
            for maximum in [0, 1, 2, 3, 6, 12, 100, Int.max] {
                for sections in [0, 1, 2, 4, 10] {
                    let display = CarPlayNavigation(maximumTabs: tabs, maximumItems: maximum, maximumSections: sections)
                    #expect(display.tabs.count == max(1, min(4, tabs)))
                    var actions = [CarPlayNavigation.Choice]()
                    for tab in display.tabs {
                        let groups = display.sections(for: tab, page: page)
                        let items = groups.flatMap(\.choices)
                        #expect(groups.count <= sections)
                        #expect(items.count <= min(100, maximum))
                        #expect(!groups.contains { $0.choices.isEmpty })
                        #expect(display.sections(for: tab, page: nil).isEmpty)
                        actions.append(contentsOf: items)
                    }
                    if maximum >= 6 && sections >= 1 {
                        #expect(actions.contains(.nowPlaying))
                        #expect(actions.contains(.saved(fixture.saved[0])))
                        #expect(actions.contains(.playlist(page.rows.playlists[0])))
                        #expect(actions.contains(.song(fixture.songs[0], .offline)))
                        #expect(actions.contains(.song(fixture.songs[0], .library)))
                    }
                }
            }
        }
    }

    @Test func onlyAnIssuedAvailableDownloadUsesTheOfflinePlaylistCallback() async throws {
        let fixture = CarPlayFixture()
        fixture.install()
        let page = try #require(fixture.bridge.browse(limit: 10))
        let selected = try #require(page.rows.saved.first)
        let display = CarPlayNavigation(maximumTabs: 4, maximumItems: 2, maximumSections: 1)
        let alternatives = display.sections(for: .downloads, page: page)
        #expect(alternatives.count == 1 && alternatives[0].shelf == nil)
        #expect(alternatives[0].choices == [.saved(selected), .song(fixture.songs[0], .offline)])
        try await fixture.bridge.playSavedPlaylist(selected, in: page.scope)
        #expect(fixture.calls == ["saved"])
        try await fixture.bridge.playPlaylist(id: selected.id, in: page.scope)
        #expect(fixture.calls == ["saved", "online"])
        fixture.install(savedPlayback: false)
        let unsupported = try #require(fixture.bridge.browse(limit: 10))
        #expect(unsupported.rows.saved.isEmpty)
        await #expect(throws: IntegrationError.self) {
            try await fixture.bridge.playSavedPlaylist(selected, in: unsupported.scope)
        }
        #expect(fixture.calls == ["saved", "online"])
    }

    @Test(arguments: ["removed", "refreshed", "different-person", "locked", "changed-count", "device", "unavailable"])
    func staleRowsCannotFallThroughToAnEqualServerPlaylist(_ fault: String) async throws {
        let fixture = CarPlayFixture()
        fixture.install()
        let page = try #require(fixture.bridge.browse(limit: 10))
        let selected = try #require(page.rows.saved.first)
        fixture.restored = { [unowned fixture] in
            switch fault {
            case "removed": fixture.saved.removeAll()
            case "refreshed": fixture.saved = [.init(id: selected.id, readID: UUID(), title: selected.title,
                                                       availableCount: 3, totalCount: 4)]
            case "different-person": fixture.epoch = UUID()
            case "locked": fixture.active = false
            case "device": fixture.device = true
            default:
                fixture.saved = [.init(id: selected.id, readID: selected.readID, title: selected.title,
                                       availableCount: fault == "unavailable" ? 0 : 2, totalCount: 4)]
            }
        }
        await #expect(throws: IntegrationError.self) {
            try await fixture.bridge.playSavedPlaylist(selected, in: page.scope)
        }
        #expect(fixture.calls.isEmpty)
        if fault == "device" { #expect(fixture.bridge.browse(limit: 10)?.rows.saved.isEmpty == true) }
        if fault == "locked" { #expect(fixture.bridge.browse(limit: 10) == nil) }
    }

    @Test func badOrUnavailableRowsNeverStartAndEmptyPlayersHaveNoFakeControls() async throws {
        let f = CarPlayFixture()
        f.hasQueue = false
        f.saved = [.init(id: "", readID: UUID(), title: "Empty ID", availableCount: 2, totalCount: 2),
                   .init(id: "bad", readID: UUID(), title: "Invalid", availableCount: 3, totalCount: 2),
                   .init(id: "zero", readID: UUID(), title: "Missing", availableCount: 0, totalCount: 4)]
        f.install()
        let page = try #require(f.bridge.browse(limit: 10))
        #expect(page.rows.saved.map(\.id) == ["zero"])
        let layout = CarPlayNavigation(maximumTabs: 4, maximumItems: 10, maximumSections: 4)
        #expect(layout.sections(for: .nowPlaying, page: page).isEmpty)
        for row in f.saved {
            await #expect(throws: IntegrationError.self) { try await f.bridge.playSavedPlaylist(row, in: page.scope) }
        }
        #expect(f.calls.isEmpty)
    }

    @Test func highlightsUseQualifiedPlaysAndScopedFavouritesBeyondTheFirstHundred() async throws {
        let source = try fixtureSource()
        let result = try await source.highlights()
        #expect(result.recent.map(\.title) == ["Study 11", "Study 10", "Study 9", "Study 8", "Study 7", "Study 6"])
        #expect(result.favourites.map(\.title) == ["Study 199"])
        let disabled = try await fixtureSource(allowHistory: false).highlights()
        #expect(disabled.recent.isEmpty && disabled.favourites == result.favourites)
    }

    @Test func devicePersonalRowsExcludeMissingAndUnregisteredRecordings() async throws {
        let library = DeviceLibraryID(rawValue: UUID())
        func record(_ title: String, availability: LocalMusicAvailability) -> LocalMusicRecord {
            .init(id: LocalMusicID(libraryID: library, rawValue: UUID()), artifactID: UUID(),
                  originalSHA256: String(repeating: "a", count: 64), bytes: 320,
                  displayFilename: "\(title).wav", metadata: .init(title: title), sourceFormat: .init(),
                  decoder: .init(decodedFrames: 32, sampleRate: 44_100, channels: 1), availability: availability)
        }
        let present = record("Present", availability: .ready)
        let missing = record("Missing", availability: .missing)
        let other = record("Unregistered", availability: .ready)
        let all = [present, missing, other]
        let plays = Dictionary(uniqueKeysWithValues: all.map {
            ($0.id.mediaID, DiscoveryListening(qualifyingPlays: 1, lastPlayed: .now))
        })
        let source = CarPlayListening(
            identity: .init(activation: UUID(), favouritesRevision: 2, historyRevision: UUID()),
            source: .device(library, try await DeviceMusicProjection.prepare(library: library, records: [present, missing])),
            tracks: all.map(\.track), favourites: Set(all.map { .device($0.id) }), history: plays)
        let result = try await source.highlights()
        #expect(result.favourites.map(\.title) == ["Present"])
        #expect(result.recent == result.favourites)
    }

    @Test(.timeLimit(.minutes(1))) func highlightsRetireOnConsentLossAndRequireTheirOwnCurrentSelection() async throws {
        let f = CarPlayFixture()
        f.personal = try fixtureSource()
        f.install()
        let (updates, continuation) = AsyncStream<IntegrationBridge.BrowsePage>.makeStream()
        let id = f.bridge.observeLibrary { [weak f] in
            guard let page = f?.bridge.browse(limit: 100) else { return }
            continuation.yield(page)
        }
        defer { f.bridge.removeObserver(id); continuation.finish() }
        var iterator = updates.makeAsyncIterator()
        let view = try #require(await iterator.next())
        let favourite = try #require(view.rows.favourites.first)
        let recent = try #require(view.rows.recent.first)
        try await f.bridge.playTrack(id: favourite.id, from: .favourites, in: view.scope)
        try await f.bridge.playTrack(id: recent.id, from: .recent, in: view.scope)
        let small = CarPlayNavigation(maximumTabs: 4, maximumItems: 3, maximumSections: 3)
        let groups = small.sections(for: .listen, page: view)
        #expect(groups.map(\.shelf) == [.recent, .favourites, .songs])
        #expect(groups.map { $0.choices.count } == [1, 1, 1])
        f.personal = nil
        // No explicit observer signal yet. The old cache must already fail closed.
        #expect(f.bridge.browse(limit: 10)?.rows.recent.isEmpty == true)
        await #expect(throws: IntegrationError.self) {
            try await f.bridge.playTrack(id: recent.id, from: .recent, in: view.scope)
        }
        f.bridge.listeningInputsChanged()
        f.active = false
        #expect(f.bridge.browse(limit: 10) == nil)
        #expect(f.calls == ["library", "library"])
    }
}


/// A new 100 ms, 44.1 kHz mono silence file for the real managed-original importer.
private func silence(in directory: URL) throws -> URL {
    var bytes = Data()
    func little<T: FixedWidthInteger>(_ integer: T) {
        var value = integer.littleEndian
        withUnsafeBytes(of: &value) { bytes.append(contentsOf: $0) }
    }
    let length: UInt32 = 8_820
    bytes.append(contentsOf: "RIFF".utf8)
    little(UInt32(36) + length)
    bytes.append(contentsOf: "WAVEfmt ".utf8)
    little(UInt32(16))
    little(UInt16(1))
    little(UInt16(1))
    little(UInt32(44_100))
    little(UInt32(88_200))
    little(UInt16(2))
    little(UInt16(16))
    bytes.append(contentsOf: "data".utf8)
    little(length)
    bytes.append(Data(repeating: 0, count: Int(length)))
    let file = directory.appendingPathComponent("silence.wav")
    try bytes.write(to: file)
    return file
}

extension CarPlayLibraryTests {
    @Test(arguments: ["cold", "manual-release", "removed", "missing", "more-available", "changed-part", "replaced-after-display",
                       "wrong-size", "updated-rating", "corrupt", "foreign", "reordered"])
    func onDiskSavedOrderIsVerifiedBeforeTheOfflineCommand(_ scenario: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-CarPlay-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try silence(in: root)
        let store = try LibraryStore(root: root)
        let first = song(1), last = song(2), missing = song(3)
        for track in [first, last] {
            _ = try await store.importOriginalFile(source, track: track, part: track.parts[0], retentionID: track.id.key)
        }
        var savedFirst = first
        if scenario == "changed-part" {
            savedFirst.parts = [.init(id: "different", path: "/library/parts/different/study.wav", size: nil)]
        } else if scenario == "wrong-size" {
            let part = first.parts[0]
            savedFirst.parts = [.init(id: part.id, path: part.path, size: 4)]
        } else if scenario == "updated-rating" {
            savedFirst.rating = Rating(halfStars: 9)
            savedFirst.title += " (corrected)"
        }
        let saved = [savedFirst, missing, savedFirst, last].map { DownloadedPlaylistOccurrence(track: $0) }
        let previous = QueueSnapshot(entries: [QueueEntry(track: last)])
        try await store.saveQueue(previous, account: "71")
        try await store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: "71", title: "Trip",
            origin: .plex(.init(account: "71", server: "server", library: "playlists", key: "road")),
            occurrences: saved)
        let cold = try LibraryStore(root: root)
        let snapshot = try #require(try await cold.downloadedPlaylistSnapshots(account: "71").first)
        let row = IntegrationSavedPlaylist(snapshot: snapshot, readID: UUID())
        let partial = scenario == "changed-part" || scenario == "wrong-size"
        #expect(row.totalCount == 4 && row.availableCount == (partial ? 1 : 3))
        let f = CarPlayFixture()
        f.saved = [row]
        var checked = [Track]()
        f.selected = { selection in
            checked = try await selection.verifiedTracks(in: cold, account: scenario == "foreign" ? "72" : "71",
                                                         expected: snapshot)
        }
        f.install()
        let page = try #require(f.bridge.browse(limit: 10))
        switch scenario {
        case "manual-release":
            // The playlist retains its own reason. Removing another reference
            // must not remove the original or invalidate the saved playlist.
            try await cold.removeRetention(first.id.key, account: "71")
        case "removed":
            try await cold.removeRetention(row.id, account: "71")
        case "missing":
            let url = try #require(try await cold.localURL(for: first.id))
            try FileManager.default.moveItem(at: url, to: root.appendingPathComponent("unavailable.wav"))
        case "reordered":
            let reordered = [saved[2], saved[1], saved[0], saved[3]]
            try await cold.saveDownloadCollection(.init(id: row.id, account: "71", title: row.title, kind: .playlist,
                tracks: reordered.map(\.track), savedAt: snapshot.collection.savedAt,
                playlistOccurrenceIDs: reordered.map(\.id), playlistOrigin: snapshot.collection.playlistOrigin))
        case "replaced-after-display":
            var other = first
            other.parts = [.init(id: "next", path: "/library/parts/next/study.wav", size: nil)]
            _ = try await cold.importOriginalFile(source, track: other, part: other.parts[0], retentionID: first.id.key)
            let replacement = try await cold.acquirePlaybackLease(matching: first)
            #expect(replacement == nil)
        case "more-available":
            _ = try await cold.importOriginalFile(source, track: missing, part: missing.parts[0], retentionID: missing.id.key)
        case "corrupt":
            let url = try #require(try await cold.localURL(for: first.id))
            let stamp = try #require(url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            var bytes = try Data(contentsOf: url)
            bytes[bytes.count - 1] = 1
            try bytes.write(to: url)
            try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)
        default: break
        }
        if partial || scenario == "cold" || scenario == "manual-release" || scenario == "updated-rating" {
            try await f.bridge.playSavedPlaylist(row, in: page.scope)
            #expect(checked == (partial ? [last] : [savedFirst, savedFirst, last]))
            #expect(f.calls == ["saved"])
            let available = snapshot.makeAvailableQueueEntries()
            #expect(available.map(\.track) == checked)
            #expect(available.allSatisfy { $0.playbackPolicy == .downloadedOnly })
            #expect(Set(available.map(\.id)).count == row.availableCount)
            #expect(Set(available.map(\.id)).isDisjoint(with: saved.map(\.id)))
        } else {
            await #expect(throws: (any Error).self) { try await f.bridge.playSavedPlaylist(row, in: page.scope) }
            #expect(f.calls.isEmpty && checked.isEmpty)
        }
        #expect(await cold.queue(account: "71") == previous)
        let after = try await cold.downloadedPlaylistSnapshots(account: "71").first
        if scenario == "removed" { #expect(after == nil) }
        else if scenario == "reordered" { #expect(after?.occurrences == [saved[2], saved[1], saved[0], saved[3]]) }
        else { #expect(after?.occurrences == saved) }
    }

    @Test func cancelledAndLateSelectionsCannotPresentSuccessInAnotherLibrary() async throws {
        let f = CarPlayFixture()
        f.install()
        let initial = try #require(f.bridge.browse(limit: 10))
        let row = try #require(initial.rows.saved.first)
        let cancelled = Task {
            withUnsafeCurrentTask { task in task?.cancel() }
            try await f.bridge.playSavedPlaylist(row, in: initial.scope)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(f.calls.isEmpty)
        f.selected = { [unowned f] _ in f.epoch = UUID() }
        await #expect(throws: IntegrationError.self) { try await f.bridge.playSavedPlaylist(row, in: initial.scope) }
        #expect(f.calls == ["saved"])
    }
}


extension CarPlayLibraryTests {
    @Test func selectionMatchesOnlyTheExactLiveRowAndAccount() {
        let id = MediaID(account: "71", server: "north", library: "7", key: "été/東京 + 1")
        let key = MusicIntentCatalog.mediaID(id)
        let selected = Track(id: id, title: "This version", artist: "Fixture", album: "Study", parts: [])
        var other = selected
        other.title = "Old version"
        let playlist = MusicPlaylist(id: id, title: "Study")
        #expect(MusicIntentCatalog.selected(key, account: "71", in: [song(1), selected], fallback: [other]) == selected)
        #expect(MusicIntentCatalog.selected(key, account: "71", in: [song(1)], fallback: [other]) == other)
        #expect(MusicIntentCatalog.selected(key, account: "71", in: [playlist]) == playlist)
        #expect(MusicIntentCatalog.selected(key, account: "72", in: [selected]) == nil)
        #expect(MusicIntentCatalog.selected(key, account: nil, in: [selected]) == nil)
        #expect(MusicIntentCatalog.selected(key, account: "71", in: [song(1)]) == nil)
        for invalid in ["", "Z", "!", key + "=", key + "\n", Data("{}".utf8).base64EncodedString()] {
            #expect(MusicIntentCatalog.selected(invalid, account: "71", in: [selected]) == nil)
        }
    }

    @Test(.timeLimit(.minutes(1))) func replacingAnInFlightCatalogueCannotRestorePersonalRows() async throws {
        let f = CarPlayFixture()
        f.personal = try fixtureSource(count: 50_000)
        f.install()
        #expect(f.bridge.browse(limit: 6)?.rows.favourites.isEmpty == true)
        let (updates, continuation) = AsyncStream<IntegrationBridge.BrowseRows>.makeStream()
        let token = f.bridge.observeLibrary { [weak f] in
            guard let rows = f?.bridge.browse(limit: 6)?.rows, !rows.favourites.isEmpty else { return }
            continuation.yield(rows)
        }
        defer { f.bridge.removeObserver(token); continuation.finish() }
        f.personal = try fixtureSource(allowHistory: false, count: 12)
        f.bridge.listeningInputsChanged()
        var iterator = updates.makeAsyncIterator()
        let current = try #require(await iterator.next())
        #expect(current.favourites.map(\.title) == ["Study 11"])
        #expect(current.recent.isEmpty)
        f.bridge.removeObserver(token)
        #expect(f.bridge.browse(limit: 6)?.rows.favourites.isEmpty == true)
    }
}
