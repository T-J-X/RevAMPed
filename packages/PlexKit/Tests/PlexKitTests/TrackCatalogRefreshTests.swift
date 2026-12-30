import RevAMPedDomain
import Testing
@testable import PlexKit

@Suite("Plex track catalogue refresh")
struct TrackCatalogRefreshTests {
    private func track(_ key: String, _ title: String = "Study", account: String = "listener",
                       server: String = "source", library: String = "music") -> Track {
        Track(id: MediaID(account: account, server: server, library: library, key: key),
              title: title, artist: "Fixture", album: "Collection")
    }

    private func refresh(cached: [Track] = [], maximum: Int? = nil) -> TrackCatalogRefresh {
        TrackCatalogRefresh(account: "listener", server: "source", library: "music",
                            cached: cached, maximumTracks: maximum)
    }

    private func page(_ rows: [Track], total: Int? = nil, next: Int? = nil) -> TrackPage {
        TrackPage(items: rows, total: total, nextOffset: next)
    }

    private func reject(_ page: TrackPage, at offset: Int, in catalogue: inout TrackCatalogRefresh,
                        with error: PlexError = .paginationChanged) {
        let before = catalogue.tracks
        let next = catalogue.nextOffset
        #expect(throws: error) { try catalogue.append(page, at: offset) }
        #expect(catalogue.tracks == before)
        #expect(catalogue.nextOffset == next)
    }

    @Test func cachedRowsUseScopedIdentityAndKeepTheirOrder() {
        let b = track("b"), a = track("a")
        let catalogue = refresh(cached: [
            track("a", "Other listener", account: "other"), b, track("c", server: "other"),
            b, a, track("d", library: "other"), a,
        ])
        #expect(catalogue.tracks == [b, a])
        #expect(catalogue.nextOffset == 0)
    }

    @Test(arguments: ["account", "server", "library"])
    func visuallyIdenticalScopesCannotReplaceCachedRowsOrCommitAPage(_ field: String) throws {
        let exact = "Caf\u{e9}", other = "Cafe\u{301}"
        func row(_ key: String, _ title: String, foreign: Bool = false) -> Track {
            func value(_ component: String) -> String { foreign && field == component ? other : exact }
            return track(key, title, account: value("account"), server: value("server"), library: value("library"))
        }
        let cached = row("b", "Cached"), a = row("a", "First"), b = row("b", "Updated")
        let alias = row("b", "Other scope", foreign: true)
        #expect(alias.id == cached.id)
        var catalogue = TrackCatalogRefresh(account: exact, server: exact, library: exact, cached: [alias, cached])
        #expect(catalogue.tracks == [cached])
        try catalogue.append(page([a], next: 1), at: 0)
        reject(page([b, row("c", "Other scope", foreign: true)], total: 3), at: 1,
               in: &catalogue, with: .incompatibleResponse)
        #expect(catalogue.tracks == [a, cached])
        try catalogue.append(page([b], total: 2), at: 1)
        #expect(catalogue.tracks == [a, b])
        #expect(catalogue.nextOffset == nil)
    }

    @Test func missingRecordingKeyCannotEnterTheCacheOrAdvanceTheScan() throws {
        let malformed = track(""), current = track("a")
        var catalogue = refresh(cached: [malformed, current])
        #expect(catalogue.tracks == [current])
        reject(page([malformed], total: 1), at: 0, in: &catalogue, with: .incompatibleResponse)
        try catalogue.append(page([current], total: 1), at: 0)
        #expect(catalogue.tracks == [current])
    }

    @Test func serverOrderAndFreshMetadataReplaceTheCacheAcrossShortPages() throws {
        let a = track("a"), b = track("b"), c = track("c"), d = track("d")
        let oldB = track("b", "Old B"), oldC = track("c", "Old C"), removed = track("gone")
        var catalogue = refresh(cached: [oldB, removed, oldC, a])
        try catalogue.append(page([d, c], next: 2), at: 0)
        #expect(catalogue.tracks == [d, c, oldB, removed, a])
        #expect(catalogue.nextOffset == 2)
        try catalogue.append(page([a], total: 4, next: 3), at: 2)
        #expect(catalogue.tracks == [d, c, a, oldB, removed])
        #expect(catalogue.nextOffset == 3)
        try catalogue.append(page([b], total: 4), at: 3)
        #expect(catalogue.tracks == [d, c, a, b])
        #expect(catalogue.nextOffset == nil)
    }

    @Test func foreignRowsCannotPublishAPrefixOrBindTheFirstReportedTotal() throws {
        let a = track("a"), b = track("b")
        var catalogue = refresh(cached: [track("b", "Old B")])
        try catalogue.append(page([a], next: 1), at: 0)
        for other in [track("z", account: "other"), track("z", server: "other"), track("z", library: "other")] {
            reject(page([b, other], total: 4, next: 3), at: 1, in: &catalogue, with: .incompatibleResponse)
        }
        try catalogue.append(page([b], total: 2), at: 1)
        #expect(catalogue.tracks == [a, b])
        #expect(catalogue.nextOffset == nil)
    }

    @Test func repeatedIDsWithinAndAcrossPagesAreRejectedEvenWhenMetadataDiffers() throws {
        let a = track("a"), b = track("b"), c = track("c")
        var catalogue = refresh()
        try catalogue.append(page([a], total: 3, next: 1), at: 0)
        reject(page([b, track("a", "Renamed")], total: 3), at: 1, in: &catalogue)
        reject(page([b, track("b", "Renamed")], total: 3), at: 1, in: &catalogue)
        try catalogue.append(page([b, c], total: 3), at: 1)
        #expect(catalogue.tracks == [a, b, c])
    }

    @Test func bothRequestAndContinuationMustAdvanceByTheAcceptedCount() throws {
        let a = track("a"), b = track("b")
        var catalogue = refresh()
        try catalogue.append(page([a], next: 1), at: 0)
        for offset in [-1, 0, 2, Int.max] {
            reject(page([b]), at: offset, in: &catalogue)
        }
        for next in [0, 1, 3] {
            reject(page([b], next: next), at: 1, in: &catalogue)
        }
        reject(page([], next: 1), at: 1, in: &catalogue)
        try catalogue.append(page([b], total: 2), at: 1)
        #expect(catalogue.tracks == [a, b])
    }

    @Test func aKnownTotalCannotGrowShrinkOrFinishEarly() throws {
        let a = track("a"), b = track("b"), c = track("c")
        var catalogue = refresh()
        try catalogue.append(page([a], total: 3, next: 1), at: 0)
        reject(page([b], total: 2), at: 1, in: &catalogue)
        reject(page([b], total: 4, next: 2), at: 1, in: &catalogue)
        reject(page([b], total: 3), at: 1, in: &catalogue)
        try catalogue.append(page([b, c], total: 3), at: 1)
        #expect(catalogue.tracks == [a, b, c])
        #expect(catalogue.nextOffset == nil)
    }

    @Test func anEmptyProofPageIsAllowedAtTheLimitAfterAnOversizedPageFails() throws {
        let a = track("a"), b = track("b")
        var catalogue = refresh(maximum: 2)
        reject(page([a, b, track("c")], total: 3), at: 0, in: &catalogue, with: .incompatibleResponse)
        try catalogue.append(page([a, b], next: 2), at: 0)
        reject(page([track("c")], next: 3), at: 2, in: &catalogue, with: .incompatibleResponse)
        try catalogue.append(page([]), at: 2)
        #expect(catalogue.tracks == [a, b])
        #expect(catalogue.nextOffset == nil)
    }

    @Test func anEmptyLibraryDropsTheEntireCacheAndCannotRestartInPlace() throws {
        var catalogue = refresh(cached: [track("old")])
        try catalogue.append(page([], total: 0), at: 0)
        #expect(catalogue.tracks.isEmpty)
        #expect(catalogue.nextOffset == nil)
        reject(page([], total: 0), at: 0, in: &catalogue)
        reject(page([track("new")], total: 1), at: 0, in: &catalogue)
    }
}
