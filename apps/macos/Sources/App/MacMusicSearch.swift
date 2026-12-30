import Foundation
import LibraryStore
import Observation
import Synchronization
import RevAMPedDomain

private extension Set where Element == MediaID {
    /// Swift's lookup can find a canonically equivalent spelling. Verify the
    /// actual stored provider key before treating that row as ready.
    func containsSource(_ id: MediaID) -> Bool {
        guard let index = firstIndex(of: id) else { return false }
        return self[index].hasSameSource(as: id)
    }
}

struct MacArtist: Identifiable, Sendable {
    let id: MediaID
    let name: String
    let tracks: [Track]

    static func grouped(_ tracks: [Track]) -> [MacArtist] {
        Dictionary(grouping: tracks, by: { $0.artistID ?? $0.id }).map { id, members in
            MacArtist(id: id, name: members[0].artist.isEmpty ? "Unknown artist" : members[0].artist, tracks: members)
        }.sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            if comparison != .orderedSame { return comparison == .orderedAscending }
            return MacMusicIdentity.mediaID($0.id) < MacMusicIdentity.mediaID($1.id)
        }
    }
}

struct MacSongRow: Identifiable, Sendable {
    enum ID: Hashable, Sendable {
        case track(MediaID)
        case repeatTrack(MediaID, Int)
        case occurrence(String)
    }
    let id: ID
    let track: Track
    var title: String { track.title }
    var artist: String { track.artist }
    var album: String { track.album }
    var duration: Double {
        guard let duration = track.duration, duration.isFinite, duration > 0 else { return 0 }
        return duration
    }

    static func library(_ tracks: [Track]) -> [MacSongRow] {
        var seen: [MediaID: Int] = [:]
        return tracks.map { track in
            let index = seen[track.id, default: 0]
            seen[track.id] = index + 1
            return MacSongRow(id: index == 0 ? .track(track.id) : .repeatTrack(track.id, index), track: track)
        }
    }

    static func playlist(_ entries: [PlaylistEntry]) -> [MacSongRow] {
        entries.map { MacSongRow(id: .occurrence($0.id), track: $0.track) }
    }
}

/// Window-local boundaries. A new registry, assignment of loaded tracks, verified
/// person, selected library or retained inventory retires every previous result.
struct MacMusicSearchScope: Equatable, Sendable {
    enum Access: Equatable, Sendable {
        case locked
        case sample(String)
        case device(DeviceLibraryID, session: UUID)
        case server(person: String, server: String?, library: String?, savedSession: UUID?)

        // Search terms can fold accents. Identifiers that own a cached
        // catalogue or a pending command must retain their original bytes.
        static func == (lhs: Self, rhs: Self) -> Bool {
            func sameID(_ left: String?, _ right: String?) -> Bool {
                guard let left, let right else { return left == nil && right == nil }
                return left.utf8.elementsEqual(right.utf8)
            }
            switch (lhs, rhs) {
            case (.locked, .locked): return true
            case let (.sample(a), .sample(b)): return sameID(a, b)
            case let (.device(a, session), .device(b, other)): return a == b && session == other
            case let (.server(person, server, library, saved), .server(owner, host, section, session)):
                return saved == session && sameID(person, owner) && sameID(server, host) && sameID(library, section)
            default: return false
            }
        }
    }

    let presentation: UUID
    let revision: UUID
    let access: Access

    var canFilter: Bool {
        switch access {
        case .device: true
        case .server(_, .some, .some, .some): true
        default: false
        }
    }

    var requiresSavedOriginals: Bool {
        if case let .server(_, server, library, _) = access { return server == nil || library == nil }
        return false
    }
}

struct MacMusicSearchRequest: Equatable, Sendable {
    let scope: MacMusicSearchScope
    let query: MusicSearchQuery
    let onlyOnDisk: Bool

    init(_ term: String, scope: MacMusicSearchScope, onlyOnDisk: Bool) {
        self.scope = scope
        self.query = MusicSearchQuery(term)
        self.onlyOnDisk = onlyOnDisk || scope.requiresSavedOriginals
    }

    var policy: QueueEntryPlaybackPolicy {
        if onlyOnDisk, case .server = scope.access { return .downloadedOnly }
        return .automatic
    }
}

struct MacMusicSearchInventory: Sendable {
    let scope: MacMusicSearchScope
    let tracks: [Track]
    let records: [LocalMusicRecord]
    let retained: [Track]
    let ready: Set<MediaID>
    // Only the matching copy carries a measured size. The saved library
    // continues displaying the metadata captured with the original.
    var editions: [MediaID: Track]?
    var projection: DeviceMusicProjection?
}

struct MacBrowseIndex: Sendable {
    let id = UUID()
    fileprivate var sourceScope: MacMusicSearchScope?
    var albums: [MacAlbum] = []
    var artists: [MacArtist] = []
    var visibleAlbums: [MacAlbum] = []
    var visibleArtists: [MacArtist] = []
    var songs: [MacSongRow] = []
    var retainedAlbums: [MacAlbum] = []
    var matchingAlbumIDs: Set<MediaID> = []
    var playableIDs: Set<MediaID> = []
    var downloadedIDs: Set<MediaID> = []
    var searchedCount = 0
    var policy: QueueEntryPlaybackPolicy = .automatic

    /// Command Search uses the exact row that the listener saw, including a
    /// saved edition which may differ from the current online catalogue.
    func selection(_ row: MacSongRow, request: MacMusicSearchRequest,
                   current: MacMusicSearchScope) -> MacQueueSelection? {
        guard sourceScope == current, current == request.scope, policy == request.policy,
              playableIDs.containsSource(row.track.id),
              songs.contains(where: { $0.id == row.id && $0.track.matchesDisplayedTrack(row.track) }),
              policy == .automatic || downloadedIDs.containsSource(row.track.id) else { return nil }
        switch current.access {
        case .sample, .locked: return nil
        case .device: break
        case .server:
            // A repeated key can have a part on only one of the rows.
            guard !row.track.parts.isEmpty || downloadedIDs.containsSource(row.track.id) else { return nil }
        }
        return .init(tracks: [row.track], policy: policy, presentation: current.presentation)
    }
}

/// One actor per live search scope. The UI passes copy-on-write catalogue values.
/// Grouping, inspection, folding and matching never run on the window's actor.
actor MacMusicSearchWorker {
    private struct Catalog {
        var tracks: [Track] = []
        var records: [LocalMusicRecord] = []
        var retained: [Track] = []
        var editions: [Track] = []
        var groups: Groups?
        var projectionID: UUID?
    }

    private struct Groups {
        let albums: [MacAlbum]
        let artists: [MacArtist]
        let retainedArtists: [MacArtist]
        let retainedAlbums: [MacAlbum]
    }

    private let scope: MacMusicSearchScope
    private let index = MusicSearchIndex()
    private let catalogID = UUID()
    private let onDiskID = UUID()
    private var cache: Catalog?

    init(scope: MacMusicSearchScope) { self.scope = scope }

    func search(_ request: MacMusicSearchRequest, in inventory: MacMusicSearchInventory,
                groupCollections: Bool) async throws -> MacBrowseIndex {
        try Task.checkCancellation()
        guard request.scope == scope, inventory.scope == scope else { throw CancellationError() }
        var output = MacBrowseIndex()
        output.sourceScope = scope
        output.policy = request.policy
        guard !request.query.isTooLong, scope.access != .locked else { return output }

        var catalog = try cache ?? prepare(inventory)
        guard inventory.projection?.generation == catalog.projectionID else { throw CancellationError() }
        let library: MusicSearchLibrary
        switch scope.access {
        case .locked: return output
        case .sample(let account):
            guard !request.onlyOnDisk else { return output }
            library = .server(account: account, tracks: catalog.tracks, retained: [], downloadedOnly: false)
        case .device(let id, _):
            library = .device(library: id, tracks: catalog.tracks, records: catalog.records,
                              availableOnly: request.onlyOnDisk)
        case .server(let account, _, _, let savedSession):
            guard request.policy != .downloadedOnly || savedSession != nil else { return output }
            library = .server(account: account, tracks: catalog.tracks,
                              retained: request.policy == .downloadedOnly ? catalog.retained : catalog.editions,
                              downloadedOnly: request.policy == .downloadedOnly)
        }
        if groupCollections && catalog.groups == nil {
            catalog.groups = try groups(for: catalog)
        }
        try Task.checkCancellation()
        cache = catalog
        let matches = try await index.search(library, query: request.query,
                                            scope: request.onlyOnDisk ? onDiskID : catalogID)
        try Task.checkCancellation()
        guard matches.playbackPolicy == request.policy else { throw CancellationError() }
        output.searchedCount = matches.searchedCount
        output.downloadedIDs = matches.downloadedIDs
        if case .sample = scope.access {
            output.playableIDs = []
        } else {
            output.playableIDs = Set(matches.playableMatches.lazy.filter {
                if case .device = request.scope.access { return true }
                return !$0.parts.isEmpty || matches.downloadedIDs.containsSource($0.id)
            }.map(\.id))
        }
        output.songs = MacSongRow.library(matches.matches)
        output.matchingAlbumIDs = Set(matches.matches.map { $0.albumID ?? $0.id })
        if let groups = catalog.groups {
            output.albums = groups.albums
            // The detail route and visible cards must use the same inventory.
            // A saved artist owns only ready originals, even if catalog tracks
            // with the same artist are missing or have been replaced.
            output.artists = request.policy == .downloadedOnly ? groups.retainedArtists : groups.artists
            output.retainedAlbums = groups.retainedAlbums
            let visible = request.policy == .downloadedOnly ? groups.retainedAlbums : groups.albums
            output.visibleAlbums = visible.filter { output.matchingAlbumIDs.containsSource($0.id) }
            let artistIDs = Set(matches.matches.map { $0.artistID ?? $0.id })
            output.visibleArtists = output.artists.filter { artistIDs.containsSource($0.id) }
        }
        try Task.checkCancellation()
        return output
    }

    private func prepare(_ inventory: MacMusicSearchInventory) throws -> Catalog {
        var prepared = Catalog()
        switch scope.access {
        case .locked: break
        case .sample(let account):
            prepared.tracks = inventory.tracks.filter { !account.isEmpty && $0.id.account.utf8.elementsEqual(account.utf8) }
        case .device(let library, _):
            if let projection = inventory.projection {
                guard projection.libraryID == library, inventory.tracks.isEmpty, inventory.records.isEmpty,
                      inventory.retained.isEmpty, inventory.ready.isEmpty else { throw CancellationError() }
                prepared.projectionID = projection.generation
                prepared.records = projection.records
                prepared.tracks = projection.tracks
                break
            }
            // A duplicate registry row, an uninspected projection or a removed
            // recording cannot acquire search authority through a reused key.
            let unique = macUniqueMediaIndex(inventory.records, id: \.id.mediaID)
            var byID = [MediaID: Track]()
            for (i, record) in inventory.records.enumerated() {
                if i.isMultiple(of: 128) { try Task.checkCancellation() }
                guard record.id.libraryID == library, record.availability != .removed,
                      unique[record.id.mediaID] != nil, record.isValid else { continue }
                prepared.records.append(record)
                byID[record.id.mediaID] = record.track
            }
            prepared.tracks = inventory.tracks.filter { byID[$0.id] == $0 }
        case .server(let account, let server, let library, let savedSession):
            guard !account.isEmpty, inventory.projection == nil else { break }
            if let server, let library, !server.isEmpty, !library.isEmpty {
                let selected = MediaID(account: account, server: server, library: library, key: "")
                prepared.tracks = inventory.tracks.filter {
                    !$0.id.key.isEmpty && $0.id.hasSameScope(as: selected)
                }
            }
            if savedSession != nil {
                let saved = MusicSearchLibrary.downloadedIDs(in: inventory.retained,
                    retained: inventory.retained, account: account)
                for original in inventory.retained {
                    guard saved.containsSource(original.id), inventory.ready.containsSource(original.id) else { continue }
                    let edition: Track
                    if let measured = inventory.editions {
                        guard let index = measured.index(forKey: original.id),
                              measured[index].key.hasSameSource(as: original.id),
                              original.matchesRetainedOriginal(measured[index].value) else { continue }
                        edition = measured[index].value
                    } else {
                        edition = original
                    }
                    prepared.retained.append(original)
                    prepared.editions.append(edition)
                }
            }
        }
        try Task.checkCancellation()
        return prepared
    }

    private func groups(for catalog: Catalog) throws -> Groups {
        let albums = MacAlbum.grouped(catalog.tracks)
        try Task.checkCancellation()
        let artists = MacArtist.grouped(catalog.tracks)
        try Task.checkCancellation()
        // Albums keep their full authored context. Only a matching saved song
        // can surface a saved album or be admitted to its offline queue.
        let downloaded = Set(catalog.retained.map { $0.albumID ?? $0.id })
        let byID = macUniqueMediaIndex(catalog.retained, id: \.id)
        var included = Set<MediaID>()
        let members = catalog.tracks.compactMap { track -> Track? in
            let albumID = track.albumID ?? track.id
            guard downloaded.containsSource(albumID) else { return nil }
            if let saved = byID[track.id], saved.id.hasSameSource(as: track.id),
               (saved.albumID ?? saved.id).hasSameSource(as: albumID) {
                included.insert(track.id)
                return saved
            }
            return track
        }
        let orphans = catalog.retained.filter { !included.containsSource($0.id) }
        let retainedArtists = MacArtist.grouped(catalog.retained)
        try Task.checkCancellation()
        return Groups(albums: albums, artists: artists, retainedArtists: retainedArtists,
                      retainedAlbums: MacAlbum.grouped(members + orphans))
    }
}

/// Keeps menus from redirecting an action after a filter, window or registry
/// changes. The grant carries no search terms and never keeps the session alive.
struct MacMusicSearchAdmission: Equatable, Sendable {
    @MainActor final class Lifetime {
        private(set) var active = true
        func retire() { active = false }
    }

    let scope: MacMusicSearchScope
    let policy: QueueEntryPlaybackPolicy
    fileprivate let lifetime: Lifetime

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.lifetime === rhs.lifetime }

    @MainActor func accepts(_ current: MacMusicSearchScope, policy: QueueEntryPlaybackPolicy) -> Bool {
        lifetime.active && scope == current && self.policy == policy
    }
}

/// A late actor response must never repopulate a retired window, previous filter
/// or different person. This object does not retain a search after dismissal.
@MainActor @Observable
final class MacMusicSearchSession {
    private(set) var request: MacMusicSearchRequest?
    private(set) var result: MacBrowseIndex?
    private(set) var admission: MacMusicSearchAdmission?
    @ObservationIgnored private var ticket = UUID()
    @ObservationIgnored private var worker: MacMusicSearchWorker?

    func current(_ desired: MacMusicSearchRequest) -> MacBrowseIndex? {
        request == desired ? result : nil
    }

    func update(_ next: MacMusicSearchRequest, inventory: MacMusicSearchInventory,
                groupCollections: Bool, debounce: Bool = true) async {
        guard !Task.isCancelled, next.scope == inventory.scope else { return }
        let id = UUID()
        ticket = id
        admission?.lifetime.retire()
        admission = nil
        if request?.scope != next.scope { worker = nil }
        request = next
        result = nil
        if next.query.isTooLong || next.scope.access == .locked {
            worker = nil
            var empty = MacBrowseIndex()
            empty.policy = next.policy
            result = empty
            return
        }
        let actor = worker ?? MacMusicSearchWorker(scope: next.scope)
        worker = actor
        do {
            if debounce && !next.query.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
            guard ticket == id else { return }
            let value = try await actor.search(next, in: inventory, groupCollections: groupCollections)
            guard !Task.isCancelled, ticket == id, request == next else { return }
            admission = .init(scope: next.scope, policy: next.policy, lifetime: .init())
            result = value
        } catch {
            if ticket == id { retire() }
        }
    }

    func retire() {
        admission?.lifetime.retire()
        admission = nil
        ticket = UUID()
        result = nil
        request = nil
        worker = nil
    }
}

/// Filter the actual ordered occurrences, never a dictionary keyed by song.
/// Artwork, edit and playback actions keep their original occurrence identities.
@MainActor @Observable
final class MacOrderedSearch<Row: Sendable> {
    private(set) var rows: [Row] = []
    private(set) var isSearching = false
    @ObservationIgnored private var ticket = UUID()
    @ObservationIgnored private var operation: Task<Void, Never>?

    @discardableResult
    func update(_ source: [Row], term: String,
                accepts: @escaping @Sendable (Row, MusicSearchQuery) -> Bool,
                didFinish: (@MainActor ([Row]) -> Void)? = nil) -> Task<Void, Never>? {
        retire()
        let query = MusicSearchQuery(term)
        if query.isEmpty || query.isTooLong {
            rows = query.isTooLong ? [] : source
            didFinish?(rows)
            return nil
        }
        let owner = ticket
        isSearching = true
        operation = Task { [weak self] in
            let selected = await Self.matching(source, query: query, accepts: accepts)
            guard let self, !Task.isCancelled, self.ticket == owner else { return }
            self.rows = selected
            self.isSearching = false
            self.operation = nil
            didFinish?(selected)
        }
        return operation
    }

    @concurrent private static func matching(_ source: [Row], query: MusicSearchQuery,
        accepts: @Sendable (Row, MusicSearchQuery) -> Bool) async -> [Row] {
        var selected = [Row]()
        for (i, row) in source.enumerated() {
            if i.isMultiple(of: 128), Task.isCancelled { return [] }
            if accepts(row, query) { selected.append(row) }
        }
        return selected
    }

    func retire() {
        operation?.cancel()
        operation = nil
        ticket = UUID()
        isSearching = false
        rows = []
    }
}

struct MacNumberedPlaylistEntry: Identifiable, Sendable {
    let entry: PlaylistEntry
    let number: Int
    var id: String { entry.id }
}

/// Menus can outlive a view, and edits may queue behind another store task.
/// The store actor and the visible table consult the same revocable lifetime.
fileprivate final class MacPlaylistLifetime: Sendable {
    private let state = Mutex(true)
    var active: Bool { state.withLock { $0 } }
    func retire() { state.withLock { $0 = false } }
}

/// A local playlist is an ordered list of occurrences. The snapshot is
/// compared again at dispatch, including after any queued store operation.
struct MacLocalPlaylistAdmission: Equatable, Sendable {
    let snapshot: LocalPlaylist
    let ids: Set<String>
    let tracks: [Track]
    fileprivate let lifetime: MacPlaylistLifetime?
    let allowsReordering: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.lifetime === rhs.lifetime && lhs.snapshot == rhs.snapshot &&
        lhs.ids == rhs.ids && lhs.tracks == rhs.tracks && lhs.allowsReordering == rhs.allowsReordering
    }

    static func whole(_ playlist: LocalPlaylist) -> Self? {
        let ids = Set(playlist.entries.map(\.id))
        guard !ids.isEmpty, ids.count == playlist.entries.count else { return nil }
        return .init(snapshot: playlist, ids: ids, tracks: playlist.entries.map(\.track),
                     lifetime: nil, allowsReordering: false)
    }

    /// Header playback is deliberately the whole playlist. Row commands always
    /// carry a live table lifetime and the reviewed occurrence IDs.
    func selection(policy: QueueEntryPlaybackPolicy, presentation: UUID,
                   search: MacMusicSearchAdmission?) -> MacQueueSelection {
        .init(tracks: tracks, policy: policy, presentation: presentation, search: search, playlist: self)
    }

    func accepts(_ current: LocalPlaylist?) -> Bool {
        lifetime?.active != false && current == snapshot
    }

    func acceptsEdit(_ current: LocalPlaylist?) -> Bool {
        lifetime != nil && accepts(current)
    }

    enum Edit: Sendable {
        case remove
        case move(after: String?)
    }

    /// Compare and mutate in a single store turn, including after a queued edit.
    func apply(_ edit: Edit, in store: isolated LibraryStore, account: String) throws {
        try Task.checkCancellation()
        guard account == snapshot.account,
              acceptsEdit(store.localPlaylists(account: account).first { $0.id == snapshot.id })
        else { throw LibraryStoreError.invalidPlaylist }
        switch edit {
        case .remove:
            try store.editLocalPlaylist(snapshot.id, account: account, intent: .remove(ids.sorted()))
        case .move(let anchor):
            guard allowsReordering else { throw LibraryStoreError.invalidPlaylist }
            try store.editLocalPlaylist(snapshot.id, account: account, intent: .move(ids.sorted(), after: anchor))
        }
    }
}

/// Retire old menus synchronously on every change. The matching task owns a
/// new lifetime only after it has published the exact visible occurrences.
@MainActor @Observable
final class MacLocalPlaylistFilter {
    private let ordered = MacOrderedSearch<MacNumberedPlaylistEntry>()
    private var lifetime: MacPlaylistLifetime?
    private var source: LocalPlaylist?
    private var term = ""
    private var visible: [String: Track] = [:]
    var rows: [MacNumberedPlaylistEntry] { ordered.rows }
    var isSearching: Bool { ordered.isSearching }

    @discardableResult
    func update(_ playlist: LocalPlaylist, query: String,
                didFinish: (@MainActor (Set<String>) -> Void)? = nil) -> Task<Void, Never>? {
        retire()
        source = playlist
        term = query
        let numbered = playlist.entries.enumerated().map { index, entry in
            MacNumberedPlaylistEntry(entry: entry, number: index + 1)
        }
        return ordered.update(numbered, term: query, accepts: { row, query in
            query.matches(row.entry.track)
        }, didFinish: { [weak self] rows in
            guard let self else { return }
            let ids = Set(rows.map(\.id))
            // A malformed list with duplicate occurrence IDs cannot be edited.
            guard Set(playlist.entries.map(\.id)).count == playlist.entries.count else {
                didFinish?([])
                return
            }
            self.visible = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.entry.track) })
            self.lifetime = .init()
            didFinish?(ids)
        })
    }

    func isCurrent(_ playlist: LocalPlaylist, query: String) -> Bool {
        !ordered.isSearching && lifetime?.active == true && term == query && source == playlist
    }

    func capture(_ ids: Set<String>, in playlist: LocalPlaylist, query: String) -> MacLocalPlaylistAdmission? {
        guard !ids.isEmpty, isCurrent(playlist, query: query), ids.allSatisfy({ visible[$0] != nil }), let lifetime else { return nil }
        let tracks: [Track]
        if ids.count == 1, let id = ids.first, let track = visible[id] { tracks = [track] }
        else { tracks = playlist.entries.filter { ids.contains($0.id) }.map(\.track) }
        return .init(snapshot: playlist, ids: ids, tracks: tracks, lifetime: lifetime,
                     allowsReordering: query.isEmpty)
    }

    func retire() {
        lifetime?.retire()
        lifetime = nil
        visible = [:]
        source = nil
        term = ""
        ordered.retire()
    }
}
