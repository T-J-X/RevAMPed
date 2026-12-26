import AppIntents
import Foundation

struct MacMusicTrackEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Song"
    static let defaultQuery = MacMusicTrackQuery()
    let id: String
    let contextID: UUID
    @Property(title: "Title") var title: String
    @Property(title: "Artist") var artist: String
    @Property(title: "Album") var album: String
    @Property(title: "Original Filename") var originalFilename: String
    @Property(title: "Library") var source: String
    @Property(title: "Available") var isAvailable: Bool
    init(_ value: MacMusicIntentCatalog.Song, contextID: UUID) {
        id = value.id; self.contextID = contextID
        title = value.title; artist = value.artist; album = value.album
        originalFilename = value.originalFilename
        source = "On This Mac"; isAvailable = value.isAvailable
    }
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(artist) · \(album) · \(originalFilename) · On This Mac")
    }
}
struct MacMusicAlbumEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Album"
    static let defaultQuery = MacMusicAlbumQuery()
    let id: String
    let contextID: UUID
    @Property(title: "Title") var title: String
    @Property(title: "Artist") var artist: String
    @Property(title: "Year") var year: Int?
    @Property(title: "Library") var source: String
    init(_ value: MacMusicIntentCatalog.Album, contextID: UUID) {
        id = value.id; self.contextID = contextID
        title = value.title; artist = value.artist; year = value.year; source = "On This Mac"
    }
    var displayRepresentation: DisplayRepresentation {
        if let year { return DisplayRepresentation(title: "\(title)", subtitle: "\(artist) · \(year) · On This Mac") }
        return DisplayRepresentation(title: "\(title)", subtitle: "\(artist) · On This Mac")
    }
}
struct MacMusicPlaylistEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Playlist"
    static let defaultQuery = MacMusicPlaylistQuery()
    let id: String
    let contextID: UUID
    let playlistSessionID: UUID
    @Property(title: "Title") var title: String
    @Property(title: "Songs") var trackCount: Int
    @Property(title: "Library") var source: String
    init(_ value: MacMusicIntentCatalog.Playlist, contextID: UUID, playlistSessionID: UUID) {
        id = value.id; self.contextID = contextID; self.playlistSessionID = playlistSessionID
        title = value.title; trackCount = value.trackCount; source = "On This Mac"
    }
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(trackCount) songs · On This Mac")
    }
}

struct MacMusicTrackQuery: EntityStringQuery {
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Dependency private var model: MacAppModel
    func entities(for identifiers: [String]) async throws -> [MacMusicTrackEntity] {
        let catalog = try await model.musicIntentCatalog()
        return MacMusicIntentCatalog.hydrate(identifiers, from: catalog.songs).map { .init($0, contextID: catalog.contextID) }
    }
    func entities(matching string: String) async throws -> [MacMusicTrackEntity] {
        let catalog = try await model.musicIntentCatalog()
        return catalog.matchingSongs(string).map { .init($0, contextID: catalog.contextID) }
    }
    func suggestedEntities() async throws -> [MacMusicTrackEntity] { try await entities(matching: "") }
}
struct MacMusicAlbumQuery: EntityStringQuery {
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Dependency private var model: MacAppModel
    func entities(for identifiers: [String]) async throws -> [MacMusicAlbumEntity] {
        let catalog = try await model.musicIntentCatalog()
        return MacMusicIntentCatalog.hydrate(identifiers, from: catalog.albums).map { .init($0, contextID: catalog.contextID) }
    }
    func entities(matching string: String) async throws -> [MacMusicAlbumEntity] {
        let catalog = try await model.musicIntentCatalog()
        return catalog.matchingAlbums(string).map { .init($0, contextID: catalog.contextID) }
    }
    func suggestedEntities() async throws -> [MacMusicAlbumEntity] { try await entities(matching: "") }
}
struct MacMusicPlaylistQuery: EntityStringQuery {
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Dependency private var model: MacAppModel
    func entities(for identifiers: [String]) async throws -> [MacMusicPlaylistEntity] {
        let catalog = try await model.musicIntentCatalog()
        return MacMusicIntentCatalog.hydrate(identifiers, from: catalog.playlists).map {
            .init($0, contextID: catalog.contextID, playlistSessionID: catalog.playlistSessionID)
        }
    }
    func entities(matching string: String) async throws -> [MacMusicPlaylistEntity] {
        let catalog = try await model.musicIntentCatalog()
        return catalog.matchingPlaylists(string).map {
            .init($0, contextID: catalog.contextID, playlistSessionID: catalog.playlistSessionID)
        }
    }
    func suggestedEntities() async throws -> [MacMusicPlaylistEntity] { try await entities(matching: "") }
}
