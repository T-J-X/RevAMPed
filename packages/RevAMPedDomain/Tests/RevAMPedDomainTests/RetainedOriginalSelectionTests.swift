import Foundation
import Testing
import RevAMPedDomain

@Suite("Retained edition selection")
struct RetainedOriginalSelectionTests {
    private let id = MediaID(account: "profile", server: "server", library: "music", key: "1")
    private let path = "/library/parts/1/Original.wav"
    private func track(id: MediaID? = nil, part: String = "1", path: String? = nil, size: Int64? = 512) -> Track {
        Track(id: id ?? self.id, title: "Synthetic", artist: "Study", album: "Session",
              parts: [.init(id: part, path: path ?? self.path, size: size)])
    }
    @Test func playlistListingAllowsANoteButKeepsTheListenerAndOrder() {
        let rows = [PlaylistEntry(id: "a", track: track()), PlaylistEntry(id: "b", track: track())]
        let list = MusicPlaylist(id: id, title: "Morning", entries: rows, totalCount: 2)
        var revised = list
        revised.summary = "A new note"
        #expect(list.hasSameListing(as: revised))
        revised.title = "Evening"
        #expect(!list.hasSameListing(as: revised))
        revised = list
        revised.entries.reverse()
        #expect(!list.hasSameListing(as: revised))
        revised = list
        revised.totalCount = nil
        #expect(!list.hasSameListing(as: revised))
        revised = list
        revised.isSmart.toggle()
        #expect(!list.hasSameListing(as: revised))
        let other = MediaID(account: "guest", server: id.server, library: id.library, key: id.key)
        #expect(!list.hasSameListing(as: .init(id: other, title: list.title, entries: rows, totalCount: 2)))
    }

    @Test func playlistRequiresCompleteOccurrencesButCanSpanSectionsOfOneServer() {
        let another = MediaID(account: id.account, server: id.server, library: "performances", key: "8")
        let a = PlaylistEntry(id: "a", track: track())
        let b = PlaylistEntry(id: "b", track: track(id: another))
        let again = PlaylistEntry(id: "c", track: a.track)
        let rows = [a, b, again]
        var playlist = MusicPlaylist(id: id, title: "Trip", totalCount: 3)
        #expect(playlist.matchesDisplayedEntries(rows, fetched: rows))
        #expect(!playlist.matchesDisplayedEntries(rows, fetched: [again, b, a]))
        #expect(!playlist.acceptsEntries([a, b]))
        #expect(!playlist.acceptsEntries([a, b, a]))
        #expect(!playlist.acceptsEntries([a, b, .init(id: "", track: a.track)]))
        #expect(!playlist.acceptsEntries([]))
        playlist.totalCount = 0
        #expect(playlist.acceptsEntries([]))
        #expect(!playlist.acceptsEntries(rows))
        playlist.totalCount = nil
        #expect(playlist.acceptsEntries([]))
        #expect(playlist.acceptsEntries(rows))
        #expect(!playlist.matchesDisplayedEntries(rows, fetched: [a, b]))
        for wrong in [MediaID(account: "guest", server: id.server, library: id.library, key: id.key),
                      MediaID(account: id.account, server: "changed", library: id.library, key: id.key),
                      MediaID(account: id.account, server: id.server, library: "", key: id.key),
                      MediaID(account: id.account, server: id.server, library: id.library, key: "")] {
            #expect(!playlist.acceptsEntries([.init(id: "a", track: track(id: wrong))]))
        }
    }

    @Test(arguments: ["row", "recording", "section", "part", "path", "version", "alternate", "artist", "title", "size"])
    func playlistRechecksTheDisplayedSourceAndMetadata(_ change: String) {
        let playlist = MusicPlaylist(id: id, title: "Playlist", totalCount: 1)
        func row(_ updating: Bool) -> PlaylistEntry {
            // The paired opaque strings are canonically equivalent as Swift text.
            func value(_ field: String) -> String { updating && change == field ? "e\u{301}" : "é" }
            var song = track(id: .init(account: id.account, server: id.server,
                                       library: value("section"), key: value("recording")))
            song.parts = [
                .init(id: value("part"), path: "/\(value("path"))", size: updating && change == "size" ? 51 : 50,
                      mediaVersionID: value("version")),
                .init(id: value("alternate"), path: "/other")
            ]
            if updating && change == "artist" { song.artist = "Other" }
            if updating && change == "title" { song.title = "Changed" }
            return .init(id: value("row"), track: song)
        }
        let seen = [row(false)], fetched = [row(true)]
        #expect(playlist.acceptsEntries(seen))
        #expect(playlist.acceptsEntries(fetched))
        #expect(playlist.matchesDisplayedEntries(seen, fetched: seen))
        #expect(!playlist.matchesDisplayedEntries(seen, fetched: fetched))
    }

    @Test func savedVersionSurvivesMeasuredEditionAndLegacyDecoding() throws {
        let old = Data(#"{"id":"1","path":"/library/parts/1/Original.wav","quality":{}}"#.utf8)
        let legacy = try JSONDecoder().decode(MediaPart.self, from: old)
        #expect(legacy.mediaVersionID == nil)
        let encoded = try JSONEncoder().encode(legacy)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("mediaVersionID"))
        var selected = track(size: nil)
        selected.parts = [.init(id: "1", path: path, mediaVersionID: "300")]
        let measured = try #require(selected.retainedEdition(bytes: 512))
        #expect(measured.parts.first?.mediaVersionID == "300")
        #expect(try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(measured)) == measured)
        #expect(selected.matchesRetainedOriginal(measured, bytes: 512))
        #expect(track().matchesRetainedOriginal(measured, bytes: 512))
        #expect(selected.matchesRetainedOriginal(track(), bytes: 512))
        var changed = selected
        changed.parts[0] = .init(id: "1", path: path, size: 512, mediaVersionID: "301")
        #expect(!changed.matchesRetainedOriginal(measured, bytes: 512))
        #expect(!measured.matchesRetainedOriginal(changed, bytes: 512))
        #expect(MusicSearchLibrary.downloadedIDs(in: [changed], retained: [measured], account: id.account).isEmpty)
    }

    @Test func discoveryAllowsOnlyTheMeasuredLengthToVary() throws {
        let listed = track(size: nil)
        let measured = try #require(listed.retainedEdition(bytes: 512))
        #expect(listed.matchesDiscoverySeed(listed, retained: nil))
        #expect(listed.matchesDiscoverySeed(measured, retained: measured))
        #expect(measured.matchesDiscoverySeed(listed, retained: measured))
        #expect(!listed.matchesDiscoverySeed(measured, retained: nil))
        #expect(!listed.matchesDiscoverySeed(measured, retained: listed))
        #expect(!listed.matchesDiscoverySeed(measured, retained: track(size: 513)))
        #expect(!listed.matchesDiscoverySeed(measured, retained: track(path: path.lowercased())))
        #expect(!listed.matchesDiscoverySeed(measured, retained: track(part: "2")))
        let other = MediaID(account: "other", server: id.server, library: id.library, key: id.key)
        #expect(!listed.matchesDiscoverySeed(measured, retained: track(id: other)))
        var missing = listed
        missing.parts = []
        var renamed = missing
        renamed.title = "Changed"
        #expect(!missing.matchesDiscoverySeed(renamed, retained: measured))
        #expect(!missing.matchesDiscoverySeed(measured, retained: measured))
        var versioned = measured
        versioned.parts[0] = .init(id: "1", path: path, size: 512, mediaVersionID: "300")
        #expect(!listed.matchesDiscoverySeed(versioned, retained: versioned))
        var rated = measured
        rated.rating = Rating(halfStars: 9)
        #expect(!listed.matchesDiscoverySeed(rated, retained: measured))
    }

    @Test func metadataDoesNotReplaceAStableEdition() {
        let original = track()
        var edited = track(size: nil)
        edited.title = "Corrected title"
        edited.rating = Rating(halfStars: 7)
        #expect(edited.matchesRetainedOriginal(original, bytes: 512))
        edited.parts = []
        #expect(edited.matchesRetainedOriginal(original))
        #expect(!original.matchesRetainedOriginal(edited))
        #expect(!edited.matchesRetainedOriginal(original, bytes: 511))
    }

    @Test func partAndScopedSourceMustAgree() {
        let saved = track()
        let values = [
            track(id: .init(account: "other", server: "server", library: "music", key: "1")),
            track(id: .init(account: "profile", server: "other", library: "music", key: "1")),
            track(id: .init(account: "profile", server: "server", library: "other", key: "1")),
            track(id: .init(account: "profile", server: "server", library: "music", key: "2")),
            track(part: "2"), track(path: path.lowercased()), track(part: ""), track(path: ""),
            track(size: 0), track(size: -1), track(size: 511)
        ]
        for changed in values {
            #expect(!changed.matchesRetainedOriginal(saved))
            #expect(!saved.matchesRetainedOriginal(changed, bytes: 512))
        }
        // The first part is selected. An older copy elsewhere in the list
        // must never shadow the user's currently selected representation.
        var replaced = track(part: "2")
        replaced.parts.append(saved.parts[0])
        #expect(!replaced.matchesRetainedOriginal(saved))
        #expect(!track(size: nil).matchesRetainedOriginal(track(size: nil), bytes: 0))
        #expect(!track(size: 1024).matchesRetainedOriginal(track(size: nil), bytes: 512))
    }

    @Test func encodedFilePathsRemainByteExact() {
        let composed = track(path: "/library/parts/1/Caf\u{e9}.wav")
        let decomposed = track(path: "/library/parts/1/Cafe\u{301}.wav")
        #expect(!composed.matchesRetainedOriginal(decomposed))
        #expect(PersonalDiscovery.prepare([composed, decomposed]) == nil)
        #expect(PersonalDiscovery.prepare([decomposed, composed]) == nil)
        #expect(PersonalDiscovery.prepare([composed, composed]) != nil)
        var partless = composed
        partless.parts = []
        #expect(PersonalDiscovery.prepare([partless, partless]) != nil)
        #expect(composed == decomposed)
        #expect(!composed.matchesDiscoverySeed(decomposed, retained: nil))
        #expect(!composed.matchesDiscoverySeed(decomposed, retained: composed))
        let first = track(part: "Caf\u{e9}")
        let second = track(part: "Cafe\u{301}")
        #expect(!first.matchesDiscoverySeed(second, retained: nil))
        var a = track(size: nil)
        var b = track()
        a.parts = [.init(id: "1", path: path, mediaVersionID: "Caf\u{e9}")]
        b.parts = [.init(id: "1", path: path, size: 512, mediaVersionID: "Cafe\u{301}")]
        #expect(!a.matchesDiscoverySeed(b, retained: track()))
        #expect(!b.matchesDiscoverySeed(a, retained: track()))
    }
}

extension RetainedOriginalSelectionTests {
    @Test func inspectedByteCountSurvivesCatalogueAndSearchProjection() throws {
        var original = track(size: nil)
        original.parts.append(.init(id: "second", path: "/unselected", size: 888))
        let edition = try #require(original.retainedEdition(bytes: 8_864))
        #expect(original.parts.first?.size == nil)
        #expect(edition.parts.first?.size == 8_864 && edition.parts.last == original.parts.last)
        var refreshed = track(size: 8_864)
        refreshed.title = "New title"
        #expect(refreshed.matchesRetainedOriginal(edition))
        let changed = track(size: 8_866)
        #expect(!changed.matchesRetainedOriginal(edition))
        #expect(MusicSearchLibrary.downloadedIDs(in: [changed], retained: [edition], account: id.account).isEmpty)
        #expect(MusicSearchLibrary.downloadedIDs(in: [refreshed], retained: [edition], account: id.account) == [id])
        #expect(changed.retainedEdition(bytes: 8_864) == nil)
        #expect(original.retainedEdition(bytes: 0) == nil)
    }
}
