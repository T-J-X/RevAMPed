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
            let ordered = members.sorted(by: albumPrecedes)
            let first = ordered[0]
            return Album(id: "album-v1:" + mediaID(identity), title: first.album,
                         artist: first.artist, year: first.year, tracks: ordered)
        }.sorted { titlePrecedes($0.title, $0.id, $1.title, $1.id) }
        let choices = playlists.map { Playlist(id: playlistID($0.id), title: $0.title, trackCount: $0.entries.count) }
            .sorted { titlePrecedes($0.title, $0.id, $1.title, $1.id) }
        try Task.checkCancellation()
        return .init(contextID: contextID, libraryID: libraryID, playlistSessionID: playlistSessionID,
                     songs: songs, albums: albums, playlists: choices, canSetEqualizer: canSetEqualizer)
    }

    static func mediaID(_ id: MediaID) -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        // MediaID contains only strings; encoding failure produces no eligible identifier.
        guard let data = try? encoder.encode(id) else { return "" }
        return data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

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

    func matchingSongs(_ string: String) -> [Song] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return Array(songs.lazy.filter { query.isEmpty || $0.title.localizedStandardContains(query) ||
            $0.artist.localizedStandardContains(query) || $0.album.localizedStandardContains(query) }.prefix(query.isEmpty ? 20 : 50))
    }
    func matchingAlbums(_ string: String) -> [Album] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return Array(albums.lazy.filter { query.isEmpty || $0.title.localizedStandardContains(query) ||
            $0.artist.localizedStandardContains(query) }.prefix(query.isEmpty ? 20 : 50))
    }
    func matchingPlaylists(_ string: String) -> [Playlist] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return Array(playlists.lazy.filter { query.isEmpty || $0.title.localizedStandardContains(query) }.prefix(query.isEmpty ? 20 : 50))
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

    private static func albumPrecedes(_ first: Track, _ second: Track) -> Bool {
        let firstDisc = first.discNumber ?? .max, secondDisc = second.discNumber ?? .max
        if firstDisc != secondDisc { return firstDisc < secondDisc }
        let firstTrack = first.trackNumber ?? .max, secondTrack = second.trackNumber ?? .max
        if firstTrack != secondTrack { return firstTrack < secondTrack }
        return titlePrecedes(first.title, mediaID(first.id), second.title, mediaID(second.id))
    }
    private static func titlePrecedes(_ first: String, _ firstID: String, _ second: String, _ secondID: String) -> Bool {
        let comparison = first.localizedStandardCompare(second)
        return comparison == .orderedSame ? firstID < secondID : comparison == .orderedAscending
    }
}
