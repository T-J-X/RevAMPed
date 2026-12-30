#if canImport(AppIntents)
import AppIntents
#endif
import Foundation
import LibraryStore
import PlaybackKit
import RevAMPedDomain
import Synchronization

enum MusicIntentError: Error {
    case chooseDeviceLibrary, contextChanged, contentUnavailable, emptySelection, equalizerNotReady, playbackUnavailable

}

#if canImport(AppIntents)
extension MusicIntentError: CustomLocalizedStringResourceConvertible {
    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .chooseDeviceLibrary: "Choose On This Device and add music in RevAMPed before using this action."
        case .contextChanged: "Your music library or queue changed. Choose the music again in RevAMPed."
        case .contentUnavailable: "This music is unavailable in the selected library. Check its original files in RevAMPed."
        case .emptySelection: "This collection has no music. Add songs in RevAMPed."
        case .equalizerNotReady: "The equalizer is not ready. Open RevAMPed to finish loading its settings."
        case .playbackUnavailable: "RevAMPed could not start this music. Open the app for details."
        }
    }
}
#endif

/// An ephemeral projection of the actual selected registry, never another library authority.
struct MusicIntentCatalog: Sendable {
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
              Set(playlists.map(\.id)).count == playlists.count else { throw MusicIntentError.contentUnavailable }
        for playlist in playlists {
            try Task.checkCancellation()
            guard (try? playlist.validate()) != nil else { throw MusicIntentError.contentUnavailable }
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

    /// An offline row is pinned to one retained edition for the duration
    /// of a tap. Never encode its private artifact ID in a route or intent.
    static func selectedOriginalID(_ track: Track, in item: OfflineTrack?) -> UUID? {
        guard let item, item.id == track.id, item.retainedEdition == track else { return nil }
        return item.artifactID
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
              scope == library.rawValue else { throw MusicIntentError.contentUnavailable }
        let id = DevicePlaylistID(libraryID: library, rawValue: occurrence)
        guard playlistID(id) == value else { throw MusicIntentError.contentUnavailable }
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
            $0.artist.localizedStandardContains(query) || $0.album.localizedStandardContains(query) ||
            $0.originalFilename.localizedStandardContains(query) }.prefix(query.isEmpty ? 20 : 50))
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
        guard !tracks.isEmpty else { throw MusicIntentError.emptySelection }
        guard records.allSatisfy({ $0.id.libraryID == library && $0.isValid }),
              Set(records.map(\.id)).count == records.count else { throw MusicIntentError.contentUnavailable }
        let index = Dictionary(uniqueKeysWithValues: records.map { ($0.id.mediaID, $0) })
        return try tracks.map { track in
            try Task.checkCancellation()
            guard let record = index[track.id], record.isPlayable else { throw MusicIntentError.contentUnavailable }
            return record.track
        }
    }

    static func admittedPlaylist(_ snapshot: DevicePlaylistSnapshot, records: [LocalMusicRecord],
                                 in library: DeviceLibraryID) throws -> [Track] {
        guard (try? snapshot.playlist.validate()) != nil,
              records.allSatisfy({ $0.id.libraryID == library && $0.isValid }),
              Set(records.map(\.id)).count == records.count else { throw MusicIntentError.contentUnavailable }
        let index = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        guard snapshot.playlist.id.libraryID == library,
              snapshot.entries.count == snapshot.playlist.entries.count else { throw MusicIntentError.contentUnavailable }
        for (occurrence, resolved) in zip(snapshot.playlist.entries, snapshot.entries) {
            try Task.checkCancellation()
            guard occurrence.id == resolved.id, occurrence.recordingID == resolved.record.id,
                  resolved.record.id.libraryID == library, resolved.record.isValid, resolved.record.isPlayable,
                  index[resolved.record.id]?.artifactID == resolved.record.artifactID,
                  index[resolved.record.id]?.originalSHA256 == resolved.record.originalSHA256,
                  index[resolved.record.id]?.bytes == resolved.record.bytes
            else { throw MusicIntentError.contentUnavailable }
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


/// Actual model lifetimes; these ephemeral values never become saved entity identifiers.
struct MusicCommandContext: Equatable, Sendable {
    let contextID: UUID
    let profileGeneration: UUID
    let accountID: String?
    let authorizationAccountID: String?
    let deviceLibraryID: DeviceLibraryID?
    let devicePlaylistSessionID: UUID
    let collectionSessionID: UUID
    let systemPlaybackSessionID: UUID
}

/// App-owned command vocabulary, not a render/output generation or a native API type.
enum MusicUserCommand: Equatable, Sendable {
    case play(trackIDs: [MediaID], startingAtIndex: Int)
    case namedTrack(String), namedAlbum(String), namedPlaylist(String)
    case personalPlaylist(UUID)
    case toggle, pause, resume, stop, next, previous, seek(Double)
    case select(UUID), remove(Set<UUID>), move(UUID, before: UUID?), undo
    case append(trackIDs: [MediaID], playNext: Bool), shuffle(Bool), repeatMode(RepeatMode), equalizerEnabled(Bool)
}

/// The native remote controls and the app share command admission.
enum SystemPlaybackUserCommand: Equatable, Sendable {
    case play, pause, toggle, stop, next, previous, seek(Double)
}

/// The original synchronous admission must be carried unchanged into any deferred child.
struct MusicUserCommandClaim: Equatable, Sendable {
    let id: UUID
    let context: MusicCommandContext
    let command: MusicUserCommand
    let queueEntries: [QueueEntry]
    let queueRevisionID: UUID
    let currentID: UUID?
    let isShuffled: Bool
    /// Synchronous tap evidence for Downloads. Never persisted or included
    /// in a route. An empty selection is valid only for a local device or study.
    let downloadedOriginals: [MediaID: UUID]?

    func matchesQueue(revision: UUID, entries: [QueueEntry], currentID: UUID?, isShuffled: Bool) -> Bool {
        queueRevisionID == revision && self.currentID == currentID &&
            self.isShuffled == isShuffled && queueEntries == entries
    }
}

/// Pure bookkeeping used by the one real model. Eligibility remains the model's authority.
struct MusicIntentCommandFence: Sendable {
    /// A CarPlay tap can wait for launch before it has a claim. Keep an
    /// independent stamp so even an empty-to-empty retirement cancels it.
    private(set) var revision = UUID()
    private(set) var current: MusicUserCommandClaim?
    private var dispatchedID: UUID?

    mutating func admit(_ command: MusicUserCommand, context: MusicCommandContext,
                        snapshot: QueueSnapshot, queueRevisionID: UUID, isShuffled: Bool,
                        eligible: Bool, downloadedOriginals: [MediaID: UUID]? = nil) -> MusicUserCommandClaim? {
        guard eligible else { return nil }
        let claim = MusicUserCommandClaim(id: UUID(), context: context, command: command,
            queueEntries: snapshot.entries, queueRevisionID: queueRevisionID,
            currentID: snapshot.currentID, isShuffled: isShuffled, downloadedOriginals: downloadedOriginals)
        revision = claim.id
        current = claim
        dispatchedID = nil
        return claim
    }

    func isCurrent(_ claim: MusicUserCommandClaim) -> Bool { current == claim }

    /// A newer phone command owns feedback in the same library. A changed
    /// device, profile or playlist session still requires a fresh selection.
    func requireOwnership(of claim: MusicUserCommandClaim, in context: MusicCommandContext,
                          cancellation: MusicIntentCancellation) throws {
        try Task.checkCancellation()
        guard !cancellation.isCancelled else { throw CancellationError() }
        guard claim.context == context else { throw MusicIntentError.contextChanged }
        guard isCurrent(claim) else { throw CancellationError() }
    }

    @discardableResult mutating func recordDispatch(_ claim: MusicUserCommandClaim) -> Bool {
        guard isCurrent(claim) else { return false }
        dispatchedID = claim.id
        return true
    }

    func didDispatch(_ claim: MusicUserCommandClaim) -> Bool {
        isCurrent(claim) && dispatchedID == claim.id
    }

    mutating func retire() {
        revision = UUID()
        current = nil
        dispatchedID = nil
    }

    @discardableResult mutating func retire(ifCurrent claim: MusicUserCommandClaim) -> Bool {
        guard isCurrent(claim) else { return false }
        // Deferred cancellation only cleans up this claim. A newer tap
        // may already be waiting with the same command revision.
        current = nil
        dispatchedID = nil
        return true
    }
}

/// Cancellation crosses executors before the next actor hop; it never rolls back a committed queue.
final class MusicIntentCancellation: Sendable {
    private let state = Mutex(false)
    var isCancelled: Bool { state.withLock { $0 } }
    func cancel() { state.withLock { $0 = true } }
}
