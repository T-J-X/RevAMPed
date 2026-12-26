import AppIntents
import Foundation

struct MusicTrackEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Track"
    static let defaultQuery = MusicTrackQuery()
    let id: String
    let contextID: UUID?
    @Property(title: "Title") var title: String
    @Property(title: "Artist") var artist: String
    @Property(title: "Album") var album: String
    @Property(title: "Original Filename") var originalFilename: String
    @Property(title: "Available") var isAvailable: Bool

    init(_ track: IntegrationTrack) {
        id = track.id
        contextID = nil
        title = track.title
        artist = track.artist
        album = ""
        originalFilename = ""
        isAvailable = true
    }

    init(_ song: MusicIntentCatalog.Song, contextID: UUID) {
        id = song.id
        self.contextID = contextID
        title = song.title
        artist = song.artist
        album = song.album
        originalFilename = song.originalFilename
        isAvailable = song.isAvailable
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(artist)")
    }
}

struct MusicTrackQuery: EntityStringQuery {
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Dependency private var bridge: IntegrationBridge

    func entities(for identifiers: [String]) async throws -> [MusicTrackEntity] {
        MusicIntentCatalog.hydrate(identifiers, from: try await availableTracks())
    }

    func entities(matching string: String) async throws -> [MusicTrackEntity] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return try await suggestedEntities() }
        return Array(try await availableTracks().lazy.filter {
            $0.title.localizedStandardContains(query) || $0.artist.localizedStandardContains(query) ||
                $0.album.localizedStandardContains(query) || $0.originalFilename.localizedStandardContains(query)
        }.prefix(50))
    }

    func suggestedEntities() async throws -> [MusicTrackEntity] {
        Array(try await availableTracks().prefix(20))
    }

    @MainActor private func availableTracks() async throws -> [MusicTrackEntity] {
        try await bridge.prepare()
        if bridge.selectedDeviceContextID != nil {
            let catalog = try await bridge.catalog()
            return catalog.songs.map { MusicTrackEntity($0, contextID: catalog.contextID) }
        }
        var seen: Set<String> = []
        return (bridge.tracks + bridge.offlineTracks).filter { seen.insert($0.id).inserted }.map(MusicTrackEntity.init)
    }
}

struct MusicPlaylistEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Playlist"
    static let defaultQuery = MusicPlaylistQuery()
    let id: String
    let contextID: UUID?
    let playlistSessionID: UUID?
    @Property(title: "Title") var title: String
    @Property(title: "Track Count") var trackCount: Int

    init(_ playlist: IntegrationPlaylist) {
        id = playlist.id
        contextID = nil
        playlistSessionID = nil
        title = playlist.title
        trackCount = playlist.trackCount
    }

    init(_ playlist: MusicIntentCatalog.Playlist, contextID: UUID, playlistSessionID: UUID) {
        id = playlist.id
        self.contextID = contextID
        self.playlistSessionID = playlistSessionID
        title = playlist.title
        trackCount = playlist.trackCount
    }

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

struct MusicPlaylistQuery: EntityStringQuery {
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Dependency private var bridge: IntegrationBridge

    func entities(for identifiers: [String]) async throws -> [MusicPlaylistEntity] {
        MusicIntentCatalog.hydrate(identifiers, from: try await availablePlaylists())
    }

    func entities(matching string: String) async throws -> [MusicPlaylistEntity] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return try await suggestedEntities() }
        return Array(try await availablePlaylists().lazy.filter { $0.title.localizedStandardContains(query) }.prefix(50))
    }

    func suggestedEntities() async throws -> [MusicPlaylistEntity] {
        Array(try await availablePlaylists().prefix(20))
    }

    @MainActor private func availablePlaylists() async throws -> [MusicPlaylistEntity] {
        try await bridge.prepare()
        if bridge.selectedDeviceContextID != nil {
            let catalog = try await bridge.catalog()
            return catalog.playlists.map {
                MusicPlaylistEntity($0, contextID: catalog.contextID, playlistSessionID: catalog.playlistSessionID)
            }
        }
        return bridge.playlists.map(MusicPlaylistEntity.init)
    }
}

struct PlayTrackIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Track"
    static var supportedModes: IntentModes { .foreground }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Dependency private var bridge: IntegrationBridge
    @Parameter(title: "Track") var track: MusicTrackEntity

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$track)") }

    func perform() async throws -> some IntentResult {
        do {
            if let contextID = track.contextID {
                try await bridge.playTrack(id: track.id, contextID: contextID)
            } else {
                try await bridge.playTrack(id: track.id)
            }
        }
        catch let error as IntegrationError { throw error }
        catch let error as MusicIntentError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw IntegrationError.playbackUnavailable }
        return .result()
    }
}

struct PlayPlaylistIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Playlist"
    static var supportedModes: IntentModes { .foreground }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Dependency private var bridge: IntegrationBridge
    @Parameter(title: "Playlist") var playlist: MusicPlaylistEntity

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$playlist)") }

    func perform() async throws -> some IntentResult {
        do {
            if let contextID = playlist.contextID, let sessionID = playlist.playlistSessionID {
                try await bridge.playPlaylist(id: playlist.id, contextID: contextID, playlistSessionID: sessionID)
            } else if playlist.contextID != nil || playlist.playlistSessionID != nil {
                throw MusicIntentError.contextChanged
            } else {
                try await bridge.playPlaylist(id: playlist.id)
            }
        }
        catch let error as IntegrationError { throw error }
        catch let error as MusicIntentError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw IntegrationError.playbackUnavailable }
        return .result()
    }
}
