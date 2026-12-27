import Foundation
import RevAMPedDomain

@main enum LongCatalogue {
    @MainActor static func main() async throws {
        let principal = try PlexListeningPrincipal(bootstrapAccountID: "root", personID: "71")
        let favourite = try PlexListeningRecording(principal: principal, serverMachineID: "local", libraryID: "example",
                                                   recordingKey: "99999")
        let count = 100_000
        let songs: [Track] = (0..<count).map { i in
            let id = MediaID(account: "71", server: "local", library: "example", key: String(i))
            let part = MediaPart(id: String(i), path: "/library/parts/\(i)/local.wav", size: nil)
            return Track(id: id, title: "Study \(i)", artist: "Fixture", album: "Group \(i / 10)", parts: [part])
        }
        var history = [MediaID: DiscoveryListening]()
        for i in 0..<count where i % 4 == 0 {
            history[songs[i].id] = .init(qualifyingPlays: 1, lastPlayed: Date(timeIntervalSince1970: Double(i)))
        }
        let epoch = UUID()
        let source = CarPlayListening(identity: .init(activation: UUID(), favouritesRevision: 3, historyRevision: UUID()),
                                     source: .plex(principal, server: "local", library: "example"),
                                     tracks: songs, favourites: [.plex(favourite)], history: history)
        let bridge = IntegrationBridge()
        var plays = 0
        var offers = 0
        bridge.configure(.init(
            isAuthorized: { true }, hasQueue: { false }, tracks: { fatalError("unbounded") },
            offlineTracks: { fatalError("unbounded") }, playlists: { fatalError("unbounded") },
            playTrack: { key in
                guard MusicIntentCatalog.selected(key, account: "71", in: songs) == songs.last else {
                    fatalError("incorrect lookup")
                }
                plays += 1
            }, playPlaylist: { _ in fatalError("wrong action") }, pause: {}, resume: {}, next: {}, openDownloads: {},
            presentationID: { epoch }, browseRows: { limit in
                precondition(limit <= 100)
                offers += 1
                return .init(tracks: songs.prefix(limit).map {
                    IntegrationTrack(id: MusicIntentCatalog.mediaID($0.id), title: $0.title, artist: $0.artist)
                })
            }, listeningSource: { source }))
        let (updates, signal) = AsyncStream<IntegrationBridge.BrowsePage>.makeStream()
        let observer = bridge.observeLibrary {
            if let page = bridge.browse(limit: 500_000), !page.rows.favourites.isEmpty { signal.yield(page) }
        }
        var iterator = updates.makeAsyncIterator()
        guard let page = await iterator.next(), page.rows.tracks.count == 100,
              let selected = page.rows.favourites.first, page.rows.favourites.count == 1,
              page.rows.recent.map(\.id) == (1...6).map({ MusicIntentCatalog.mediaID(songs[count - $0 * 4].id) })
            else { fatalError("wrong results") }
        for maxTabs in 0...4 {
            let layout = CarPlayNavigation(maximumTabs: maxTabs, maximumItems: 12, maximumSections: 2)
            let sections = layout.sections(for: .listen, page: page)
            let choices = sections.flatMap(\.choices)
            precondition(choices.count == 12 && sections.count == 2 && choices.contains(.song(selected, .favourites)))
        }
        try await bridge.playTrack(id: selected.id, from: .favourites, in: page.scope)
        precondition(plays == 1 && offers == 2)
        bridge.removeObserver(observer)
        signal.finish()
        precondition(bridge.browse(limit: 100)?.rows.recent.isEmpty == true)
        print(#"{"case":"bounded_selection","result":"pass","songs":100000,"album_names":10000,"history_rows":25000,"max_browse":100,"played_callbacks":1}"#)
    }
}
