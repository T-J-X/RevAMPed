import Foundation
import RevAMPedDomain

/// Only constructed by the model after device registration or verified person selection.
enum MacListeningSource: Hashable, Sendable {
    case device(DeviceLibraryID, session: UUID)
    case plex(PlexListeningPrincipal, server: String, library: String)

    func plexRecording(for id: MediaID) -> ListeningRecordingID? {
        guard case let .plex(principal, server, library) = self,
              id.account.utf8.elementsEqual(principal.personID.utf8),
              id.server.utf8.elementsEqual(server.utf8), id.library.utf8.elementsEqual(library.utf8),
              let recording = try? PlexListeningRecording(principal: principal, serverMachineID: server,
                                                          libraryID: library, recordingKey: id.key) else { return nil }
        return .plex(recording)
    }

    func mediaID(for id: ListeningRecordingID) -> MediaID? {
        switch (self, id) {
        case let (.device(library, _), .device(record)) where record.libraryID == library:
            return record.mediaID
        case let (.plex(principal, server, library), .plex(record))
            where record.principal == principal && record.serverMachineID.utf8.elementsEqual(server.utf8)
                && record.libraryID.utf8.elementsEqual(library.utf8):
            return .init(account: principal.personID, server: server, library: library, key: record.recordingKey)
        default: return nil
        }
    }
}

/// A value snapshot taken from one active catalogue. Ranking stays in the shared PersonalDiscovery.
struct MacDailyListening: Equatable, Sendable {
    struct Selection: Equatable, Sendable {
        struct Basis: OptionSet, Sendable {
            let rawValue: Int
            static let favourites = Self(rawValue: 1)
            static let ratings = Self(rawValue: 2)
            static let history = Self(rawValue: 4)
            static let current = Self(rawValue: 8)
            static let playlists = Self(rawValue: 16)
            static let songMix = Self(rawValue: 32)
        }

        let picks: [DiscoveryPick]
        let basis: Basis
        let hasDownloads: Bool
        let eligibleCount: Int
        let policy: QueueEntryPlaybackPolicy
    }

    let source: MacListeningSource
    // A refreshed catalogue can look equal even when an opaque key has
    // changed bytes. Check its revision before comparing the song arrays.
    var catalogRevision: UUID? = nil
    // Undo can restore every occurrence without restoring an older action.
    var queueRevision: UUID? = nil
    let tracks: [Track]
    var records: [LocalMusicRecord] = []
    var retained: [Track] = []
    var readyIDs: Set<MediaID>?
    var playlists: [MusicPlaylist] = []
    var savedPlaylists: [[PlaylistEntry]] = []
    var devicePlaylists: [DevicePlaylist] = []
    var queue: [QueueEntry] = []
    var currentOccurrence: UUID?
    var downloadsOnly = false
    var mixAnchor: Track?
    var day: Date
    var editions: [MediaID: Track]?
    var projection: DeviceMusicProjection?

    @concurrent
    func prepare(favourites: Set<ListeningRecordingID> = [],
                 history: [MediaID: DiscoveryListening] = [:]) async -> Selection {
        let policy: QueueEntryPlaybackPolicy = downloadsOnly ? .downloadedOnly : .automatic
        let empty = Selection(picks: [], basis: [], hasDownloads: false, eligibleCount: 0, policy: policy)
        guard !Task.isCancelled, tracks.count <= 250_000, records.count <= 250_000,
              retained.count <= 250_000, day.timeIntervalSince1970.isFinite else { return empty }

        var eligible = [MediaID: Track]()
        var ready = Set<MediaID>()
        var prepared: PersonalDiscovery.Catalog?
        let current = currentOccurrence.flatMap { id in queue.first(where: { $0.id == id })?.track }
        var retainedSeed: Track?
        switch source {
        case .device(let library, _):
            guard !downloadsOnly else { return empty }
            if let projection {
                guard projection.libraryID == library, tracks.isEmpty, records.isEmpty, retained.isEmpty,
                      readyIDs?.isEmpty != false, projection.playableCount > 0 else { return empty }
                guard mixAnchor != nil || !favourites.isEmpty || !history.isEmpty ||
                        currentOccurrence != nil || !devicePlaylists.isEmpty else {
                    return Selection(picks: [], basis: [], hasDownloads: false,
                                     eligibleCount: projection.playableCount, policy: policy)
                }
                guard let catalog = await projection.discoveryCatalog() else { return empty }
                prepared = catalog
                break
            }
            var registered: [MediaID: Track] = [:]
            var ids = Set<LocalMusicID>()
            for record in records where record.id.libraryID == library {
                guard !Task.isCancelled, ids.insert(record.id).inserted else { return empty }
                if record.isValid && record.isPlayable { registered[record.id.mediaID] = record.track }
            }
            for track in tracks where registered[track.id] == track {
                guard !Task.isCancelled, eligible.updateValue(track, forKey: track.id) == nil else { return empty }
            }
        case .plex:
            guard projection == nil else { return empty }
            // Saved copies may be the only playable records on a partially loaded library.
            var saved = [MediaID: Track]()
            for track in retained where source.plexRecording(for: track.id) != nil {
                guard !Task.isCancelled else { return empty }
                if let readyIDs {
                    guard let index = readyIDs.firstIndex(of: track.id),
                          readyIDs[index].hasSameSource(as: track.id) else { continue }
                }
                if let editions {
                    guard let edition = editions[track.id], track.matchesRetainedOriginal(edition) else { continue }
                }
                guard track.matchesRetainedOriginal(track), saved.updateValue(track, forKey: track.id) == nil
                else { return empty }
            }
            if let id = mixAnchor?.id ?? current?.id, let copy = saved[id] {
                retainedSeed = editions?[id] ?? copy
            }
            var loaded = Set<MediaID>()
            for track in tracks where source.plexRecording(for: track.id) != nil {
                guard !Task.isCancelled, loaded.insert(track.id).inserted else { return empty }
                if let copy = saved.removeValue(forKey: track.id), track.matchesRetainedOriginal(editions?[track.id] ?? copy) {
                    ready.insert(track.id)
                } else if !track.matchesRetainedOriginal(track) { continue }
                eligible[track.id] = track
            }
            guard eligible.count + saved.count <= 250_000 else { return empty }
            ready.formUnion(saved.keys)
            eligible.merge(saved, uniquingKeysWith: { lhs, _ in lhs })
        }
        guard !Task.isCancelled, let catalog = prepared ?? PersonalDiscovery.prepare(Array(eligible.values)) else {
            return empty
        }
        // Dynamic signals stay scoped to this request. Device metadata lives
        // in the immutable catalogue and is normalized once per generation.
        func candidate(_ id: MediaID) -> Track? {
            projection?.playableTrack(for: id) ?? eligible[id]
        }
        let liked: Set<MediaID>
        if let projection {
            liked = await projection.favouriteIDs(favourites)
        } else {
            liked = Set(favourites.compactMap(source.mediaID)).intersection(eligible.keys)
        }
        let rated = eligible.values.contains { ($0.rating?.halfStars ?? 0) >= 8 }
        let known = history.filter { id, fact in
            guard let track = candidate(id), track.id.hasSameSource(as: id) else { return false }
            return PersonalDiscovery.acceptsHistorySignal(for: track, fact: fact, favourite: liked.contains(id), day: day)
        }
        let excluded = Set(queue.map(\.track.id))
        func selection(_ picks: [DiscoveryPick], basis: Selection.Basis) -> Selection {
            Selection(picks: picks, basis: picks.isEmpty ? [] : basis, hasDownloads: !ready.isEmpty,
                      eligibleCount: downloadsOnly ? ready.count : catalog.tracks.count, policy: policy)
        }

        // A deliberate selection never falls back to an unrelated favourite or
        // playlist. It must still be the same edition of the selected recording.
        if let mixAnchor {
            guard !downloadsOnly || ready.contains(mixAnchor.id) else { return empty }
            let picks = PersonalDiscovery.songMix(around: mixAnchor, in: catalog,
                retainedAnchor: retainedSeed, favourites: liked,
                excluding: excluded, offlineReady: ready, offlineOnly: downloadsOnly, history: known, day: day)
            return selection(picks, basis: .songMix)
        }

        func rank(_ seeds: Set<MediaID>, basis: Selection.Basis) -> Selection {
            let picks = PersonalDiscovery.recommendations(
                in: catalog, favourites: liked, seeds: seeds, excluding: excluded,
                offlineReady: ready, offlineOnly: downloadsOnly, playlistOnly: !seeds.isEmpty,
                history: known, day: day)
            return selection(picks, basis: basis)
        }

        var basis: Selection.Basis = []
        if !liked.isEmpty { basis.insert(.favourites) }
        if rated { basis.insert(.ratings) }
        if !known.isEmpty { basis.insert(.history) }
        if !basis.isEmpty {
            let preferences = rank([], basis: basis)
            if !preferences.picks.isEmpty { return preferences }
        }

        guard !Task.isCancelled else { return empty }
        if let current, let row = candidate(current.id),
           row.matchesDiscoverySeed(current, retained: ready.contains(current.id) ? retainedSeed : nil) {
            let fromCurrent = rank([current.id], basis: .current)
            if !fromCurrent.picks.isEmpty { return fromCurrent }
        }

        // Only authored lists qualify. A dynamic server playlist or a matching
        // title cannot silently stand in for a selected library recording.
        var seeds = Set<MediaID>()
        switch source {
        case .device(let library, _):
            for playlist in devicePlaylists where playlist.id.libraryID == library {
                guard !Task.isCancelled else { return empty }
                for entry in playlist.entries where candidate(entry.recordingID.mediaID) != nil {
                    seeds.insert(entry.recordingID.mediaID)
                }
            }
        case .plex(let principal, let server, _):
            func collect(_ entries: [PlaylistEntry]) {
                for entry in entries {
                    guard let song = eligible[entry.track.id],
                          entry.track.matchesRetainedOriginal(ready.contains(song.id) ? (editions?[song.id] ?? song) : song)
                    else { continue }
                    seeds.insert(entry.track.id)
                }
            }
            for playlist in playlists where !playlist.isSmart &&
                playlist.id.account.utf8.elementsEqual(principal.personID.utf8) &&
                playlist.id.server.utf8.elementsEqual(server.utf8) {
                guard !Task.isCancelled else { return empty }
                collect(playlist.entries)
            }
            for playlist in savedPlaylists {
                guard !Task.isCancelled else { return empty }
                collect(playlist)
            }
        }
        guard !Task.isCancelled, !seeds.isEmpty else { return selection([], basis: []) }
        return rank(seeds, basis: .playlists)
    }
}

/// A local mix cannot borrow another profile, a replacement queue occurrence,
/// or a new edition that happens to have the same title.
struct MacSongMixSource: Equatable, Sendable {
    let owner: MacQueueSelection
    let scope: MacMusicSearchScope
    let source: MacListeningSource
    let anchor: Track
    let occurrence: UUID?

    init?(_ owner: MacQueueSelection, scope: MacMusicSearchScope, source: MacListeningSource,
          current: QueueEntry? = nil) {
        guard owner.presentation == scope.presentation, owner.tracks.count == 1,
              let track = owner.tracks.first else { return nil }
        if let current {
            guard current.track.matchesDiscoverySeed(track, retained: nil),
                  current.playbackPolicy == owner.policy else { return nil }
        }
        switch (source, scope.access) {
        case let (.device(library, session), .device(registered, epoch)):
            guard owner.policy == .automatic, library == registered, session == epoch else { return nil }
        case let (.plex(principal, server, library), .server(person, selectedServer, selectedLibrary, saved)):
            guard source.plexRecording(for: track.id) != nil, principal.personID.utf8.elementsEqual(person.utf8)
            else { return nil }
            if owner.policy == .downloadedOnly {
                guard saved != nil else { return nil }
            } else {
                guard let selectedServer, let selectedLibrary,
                      server.utf8.elementsEqual(selectedServer.utf8),
                      library.utf8.elementsEqual(selectedLibrary.utf8) else { return nil }
            }
        default: return nil
        }
        self.owner = owner
        self.scope = scope
        self.source = source
        anchor = track
        occurrence = current?.id
    }

    /// Only a displayed track or the complete ranked mix can enter the queue.
    /// A playlist admission pertains to the anchor, not the new occurrences.
    func queueChoice(_ tracks: [Track], from result: MacDailyListening.Selection) -> MacQueueSelection? {
        guard result.policy == owner.policy, result.basis == .songMix, !tracks.isEmpty,
              result.picks.allSatisfy({ $0.anchor.matchesDiscoverySeed(anchor, retained: nil) && $0.track.id != anchor.id }),
              tracks.elementsEqual(result.picks, by: { $0.matchesDiscoverySeed($1.track, retained: nil) }) ||
                (tracks.count == 1 && result.picks.contains(where: { $0.track.matchesDiscoverySeed(tracks[0], retained: nil) }))
        else { return nil }
        return .init(tracks: tracks, policy: owner.policy, presentation: owner.presentation, search: owner.search)
    }
}
