import AppIntents
import Foundation
import PlaybackKit
import RevAMPedDomain

enum MacMusicIntentError: Error, CustomLocalizedStringResourceConvertible {
    case chooseDeviceLibrary, contextChanged, contentUnavailable, emptySelection, equalizerNotReady, playbackUnavailable

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .chooseDeviceLibrary: "Choose On This Mac and add music in RevAMPed before using this action."
        case .contextChanged: "Your music library or queue changed. Choose the music again in RevAMPed."
        case .contentUnavailable: "This music is unavailable in the selected library. Check its original files in RevAMPed."
        case .emptySelection: "This collection has no music. Add songs in RevAMPed."
        case .equalizerNotReady: "The equalizer is not ready. Open RevAMPed to finish loading its settings."
        case .playbackUnavailable: "RevAMPed could not start this music. Open the app for details."
        }
    }
}

/// An ephemeral projection of the actual selected registry, never another library authority.
struct MacMusicIntentCatalog: Sendable {
    struct Song: Identifiable, Sendable {
        let id: String
        let title: String
        let artist: String
        let album: String
        let originalFilename: String
        let isAvailable: Bool
    }
    struct Album: Identifiable, Sendable {
        let id: String
        let title: String
        let artist: String
        let year: Int?
        let tracks: [Track]
    }
    struct Playlist: Identifiable, Sendable {
        let id: String
        let title: String
        let trackCount: Int
    }
    let contextID: UUID
    let libraryID: DeviceLibraryID
    let playlistSessionID: UUID
    let songs: [Song]
    private let searchableTracks: [String: Track]
    private let inspected: [MediaID: AudioQuality]
    private let excludedTitles: Set<MediaID>
    let albums: [Album]
    let playlists: [Playlist]
    let canSetEqualizer: Bool

    @concurrent static func project(contextID: UUID, libraryID: DeviceLibraryID, playlistSessionID: UUID,
                                    records: [LocalMusicRecord], playlists: [DevicePlaylist],
                                    canSetEqualizer: Bool) async throws -> Self {
        try make(contextID: contextID, libraryID: libraryID, playlistSessionID: playlistSessionID,
                 records: records, playlists: playlists, canSetEqualizer: canSetEqualizer)
    }

    static func make(contextID: UUID, libraryID: DeviceLibraryID, playlistSessionID: UUID,
                     records: [LocalMusicRecord], playlists: [DevicePlaylist], canSetEqualizer: Bool) throws -> Self {
        try Task.checkCancellation()
        guard records.allSatisfy({ $0.id.libraryID == libraryID && $0.isValid }),
              Set(records.map(\.id)).count == records.count,
              playlists.allSatisfy({ $0.id.libraryID == libraryID }),
              Set(playlists.map(\.id)).count == playlists.count else { throw MacMusicIntentError.contentUnavailable }
        for playlist in playlists {
            try Task.checkCancellation()
            guard (try? playlist.validate()) != nil else { throw MacMusicIntentError.contentUnavailable }
        }
        let visible = records.filter { $0.availability != .removed }
        let tracks = visible.map(\.track)
        let songs = visible.map { record in
            let track = record.track
            return Song(id: mediaID(track.id), title: track.title, artist: track.artist,
                        album: track.album, originalFilename: record.displayFilename, isAvailable: record.isPlayable)
        }.sorted { titlePrecedes($0.title, $0.id, $1.title, $1.id) }
        let albums = try Dictionary(grouping: tracks, by: { $0.albumID ?? $0.id }).map { identity, members in
            try Task.checkCancellation()
            let ordered = members.sorted(by: MacAlbum.precedes)
            let first = ordered[0]
            return Album(id: "album-v1:" + mediaID(identity), title: first.album,
                         artist: first.artist, year: first.year, tracks: ordered)
        }.sorted { titlePrecedes($0.title, $0.id, $1.title, $1.id) }
        let choices = playlists.map { Playlist(id: playlistID($0.id), title: $0.title, trackCount: $0.entries.count) }
            .sorted { titlePrecedes($0.title, $0.id, $1.title, $1.id) }
        try Task.checkCancellation()
        return .init(contextID: contextID, libraryID: libraryID, playlistSessionID: playlistSessionID,
                     songs: songs, searchableTracks: Dictionary(uniqueKeysWithValues: tracks.map { (mediaID($0.id), $0) }),
                     inspected: Dictionary(uniqueKeysWithValues: visible.map { ($0.id.mediaID, $0.sourceFormat) }),
                     excludedTitles: Set(visible.compactMap { $0.metadata.title == nil ? $0.id.mediaID : nil }),
                     albums: albums, playlists: choices, canSetEqualizer: canSetEqualizer)
    }

    static func mediaID(_ id: MediaID) -> String { MacMusicIdentity.mediaID(id) }

    static func playlistID(_ id: DevicePlaylistID) -> String {
        "device-playlist-v1:" + id.libraryID.rawValue.uuidString.lowercased() + ":" + id.rawValue.uuidString.lowercased()
    }

    static func decodePlaylistID(_ value: String, in library: DeviceLibraryID) throws -> DevicePlaylistID {
        let fields = value.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 3, fields[0] == "device-playlist-v1",
              let scope = UUID(uuidString: String(fields[1])), let occurrence = UUID(uuidString: String(fields[2])),
              scope == library.rawValue else { throw MacMusicIntentError.contentUnavailable }
        let id = DevicePlaylistID(libraryID: library, rawValue: occurrence)
        guard playlistID(id) == value else { throw MacMusicIntentError.contentUnavailable }
        return id
    }

    /// Hydrates requested IDs in order. Distinct recordings with the same title stay distinct.
    static func hydrate<Value: Identifiable>(_ identifiers: [String], from values: [Value]) -> [Value] where Value.ID == String {
        let index = Dictionary(values.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.compactMap { index[$0] }
    }

    struct SearchMatches: Sendable {
        var albums: [Album] = []
        var playlists: [Playlist] = []
    }

    /// Respect the keyboard selection across a refresh only when that item
    /// still satisfies the same query. Keep the native result caps.
    @concurrent func commandMatches(_ query: MusicSearchQuery, albumIDs: Set<MediaID>,
                                    selectedAlbum: String?, selectedPlaylist: String?) async -> SearchMatches {
        var output = SearchMatches()
        guard !query.isTooLong, !query.isEmpty else { return output }
        for album in albums {
            if Task.isCancelled { return .init() }
            guard let first = album.tracks.first, albumIDs.contains(first.albumID ?? first.id) else { continue }
            if output.albums.count < 50 || album.id == selectedAlbum { output.albums.append(album) }
            if output.albums.count >= 50, selectedAlbum == nil { break }
        }
        for playlist in playlists {
            if Task.isCancelled { return .init() }
            guard query.matches(playlistTitle: playlist.title) else { continue }
            if output.playlists.count < 50 || playlist.id == selectedPlaylist { output.playlists.append(playlist) }
            if output.playlists.count >= 50, selectedPlaylist == nil { break }
        }
        return output
    }

    func matchingSongs(_ string: String) -> [Song] {
        let query = MusicSearchQuery(string)
        guard !query.isTooLong else { return [] }
        return Array(songs.lazy.filter { song in
            guard let track = searchableTracks[song.id] else { return false }
            return query.matches(track, quality: inspected[track.id], excludingDisplayTitle: excludedTitles.contains(track.id))
        }.prefix(query.isEmpty ? 20 : 50))
    }
    func matchingAlbums(_ string: String) -> [Album] {
        let query = MusicSearchQuery(string)
        guard !query.isTooLong else { return [] }
        return Array(albums.lazy.filter { album in
            album.tracks.contains { query.matches($0, quality: inspected[$0.id], excludingDisplayTitle: excludedTitles.contains($0.id)) }
        }.prefix(query.isEmpty ? 20 : 50))
    }
    func matchingPlaylists(_ string: String) -> [Playlist] {
        let query = MusicSearchQuery(string)
        guard !query.isTooLong else { return [] }
        return Array(playlists.lazy.filter { query.matches(playlistTitle: $0.title) }.prefix(query.isEmpty ? 20 : 50))
    }

    /// Resolves all requested rows against a genuine current registry before queue mutation.
    static func admittedTracks(_ tracks: [Track], records: [LocalMusicRecord], in library: DeviceLibraryID) throws -> [Track] {
        try Task.checkCancellation()
        guard !tracks.isEmpty else { throw MacMusicIntentError.emptySelection }
        guard records.allSatisfy({ $0.id.libraryID == library && $0.isValid }),
              Set(records.map(\.id)).count == records.count else { throw MacMusicIntentError.contentUnavailable }
        let index = Dictionary(uniqueKeysWithValues: records.map { ($0.id.mediaID, $0) })
        return try tracks.map { track in
            try Task.checkCancellation()
            guard let record = index[track.id], record.isPlayable else { throw MacMusicIntentError.contentUnavailable }
            return record.track
        }
    }

    static func admittedPlaylist(_ snapshot: DevicePlaylistSnapshot, records: [LocalMusicRecord],
                                 in library: DeviceLibraryID) throws -> [Track] {
        guard (try? snapshot.playlist.validate()) != nil,
              records.allSatisfy({ $0.id.libraryID == library && $0.isValid }),
              Set(records.map(\.id)).count == records.count else { throw MacMusicIntentError.contentUnavailable }
        let index = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        guard snapshot.playlist.id.libraryID == library,
              snapshot.entries.count == snapshot.playlist.entries.count else { throw MacMusicIntentError.contentUnavailable }
        for (occurrence, resolved) in zip(snapshot.playlist.entries, snapshot.entries) {
            try Task.checkCancellation()
            guard occurrence.id == resolved.id, occurrence.recordingID == resolved.record.id,
                  resolved.record.id.libraryID == library, resolved.record.isValid, resolved.record.isPlayable,
                  index[resolved.record.id]?.originalSHA256 == resolved.record.originalSHA256
            else { throw MacMusicIntentError.contentUnavailable }
        }
        return try admittedTracks(snapshot.entries.map { $0.record.track }, records: records, in: library)
    }

    static func equalizerSettings(_ current: EqualizerSettings, enabled: Bool) -> EqualizerSettings {
        var settings = current; settings.enabled = enabled; return settings
    }

    private static func titlePrecedes(_ first: String, _ firstID: String, _ second: String, _ secondID: String) -> Bool {
        let comparison = first.localizedStandardCompare(second)
        return comparison == .orderedSame ? firstID < secondID : comparison == .orderedAscending
    }
}
