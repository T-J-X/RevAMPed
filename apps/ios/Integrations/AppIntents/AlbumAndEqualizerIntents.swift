import AppIntents
import Foundation

struct MusicAlbumEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Album"
    static let defaultQuery = MusicAlbumQuery()
    let id: String
    let contextID: UUID
    @Property(title: "Title") var title: String
    @Property(title: "Artist") var artist: String
    @Property(title: "Year") var year: Int?
    @Property(title: "Track Count") var trackCount: Int

    init(_ album: MusicIntentCatalog.Album, contextID: UUID) {
        id = album.id
        self.contextID = contextID
        title = album.title
        artist = album.artist
        year = album.year
        trackCount = album.tracks.count
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(artist)")
    }
}

struct MusicAlbumQuery: EntityStringQuery {
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Dependency private var bridge: IntegrationBridge

    func entities(for identifiers: [String]) async throws -> [MusicAlbumEntity] {
        let catalog = try await bridge.catalog()
        return MusicIntentCatalog.hydrate(identifiers, from: catalog.albums).map {
            MusicAlbumEntity($0, contextID: catalog.contextID)
        }
    }

    func entities(matching string: String) async throws -> [MusicAlbumEntity] {
        let catalog = try await bridge.catalog()
        return catalog.matchingAlbums(string).map { MusicAlbumEntity($0, contextID: catalog.contextID) }
    }

    func suggestedEntities() async throws -> [MusicAlbumEntity] {
        try await entities(matching: "")
    }
}

struct PlayAlbumIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Album"
    static let description = IntentDescription("Play an album from the selected On This Device library in its track order.")
    static var supportedModes: IntentModes { .foreground }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Dependency private var bridge: IntegrationBridge
    @Parameter(title: "Album") var album: MusicAlbumEntity

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$album)") }

    func perform() async throws -> some IntentResult {
        do { try await bridge.playAlbum(id: album.id, contextID: album.contextID) }
        catch let error as IntegrationError { throw error }
        catch let error as MusicIntentError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw IntegrationError.playbackUnavailable }
        return .result()
    }
}

struct EnableEqualizerIntent: AppIntent {
    static let title: LocalizedStringResource = "Enable Equalizer"
    static let description = IntentDescription("Enable your current equalizer settings without changing the bands or preamp.")
    static var supportedModes: IntentModes { .foreground }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Dependency private var bridge: IntegrationBridge

    func perform() async throws -> some IntentResult {
        let catalog = try await bridge.catalog()
        guard catalog.canSetEqualizer else { throw MusicIntentError.equalizerNotReady }
        do { try await bridge.setEqualizerEnabled(true, contextID: catalog.contextID) }
        catch let error as IntegrationError { throw error }
        catch let error as MusicIntentError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw MusicIntentError.equalizerNotReady }
        return .result()
    }
}

struct BypassEqualizerIntent: AppIntent {
    static let title: LocalizedStringResource = "Bypass Equalizer"
    static let description = IntentDescription("Bypass equalizer processing while keeping your current bands and preamp settings.")
    static var supportedModes: IntentModes { .foreground }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    @Dependency private var bridge: IntegrationBridge

    func perform() async throws -> some IntentResult {
        let catalog = try await bridge.catalog()
        guard catalog.canSetEqualizer else { throw MusicIntentError.equalizerNotReady }
        do { try await bridge.setEqualizerEnabled(false, contextID: catalog.contextID) }
        catch let error as IntegrationError { throw error }
        catch let error as MusicIntentError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw MusicIntentError.equalizerNotReady }
        return .result()
    }
}
