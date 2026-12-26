import AppIntents
import Foundation

/// A credential-free projection whose identifier includes the owning account and server.
struct IntegrationTrack: Identifiable, Sendable {
    let id: String
    let title: String
    let artist: String
}

struct IntegrationPlaylist: Identifiable, Sendable {
    let id: String
    let title: String
    let trackCount: Int
}

enum IntegrationError: Error, CustomLocalizedStringResourceConvertible {
    case notReady
    case signInRequired
    case emptyQueue
    case contentUnavailable
    case playbackUnavailable

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady: "Open RevAMPed to finish loading your library."
        case .signInRequired: "Open RevAMPed and connect your music library."
        case .emptyQueue: "Choose some music in RevAMPed first."
        case .contentUnavailable: "This music is no longer available in the current library."
        case .playbackUnavailable: "RevAMPed could not play this music. Open the app for details."
        }
    }
}

/// Routes system commands to the app's existing authority; it owns no player or queue.
@MainActor
final class IntegrationBridge {
    static let shared = IntegrationBridge()

    struct Configuration {
        var isAuthorized: @MainActor () -> Bool
        var hasQueue: @MainActor () -> Bool
        var tracks: @MainActor () -> [IntegrationTrack]
        var offlineTracks: @MainActor () -> [IntegrationTrack]
        var playlists: @MainActor () -> [IntegrationPlaylist]
        var playTrack: @MainActor (String) async throws -> Void
        var playPlaylist: @MainActor (String) async throws -> Void
        var pause: @MainActor () async throws -> Void
        var resume: @MainActor () async throws -> Void
        var next: @MainActor () async throws -> Void
        var openDownloads: @MainActor () -> Void
        var ensureReady: (@MainActor () async throws -> Void)? = nil
        var deviceLibraryContextID: (@MainActor () -> UUID?)? = nil
        var musicIntentCatalog: (@MainActor () async throws -> MusicIntentCatalog)? = nil
        var playScopedTrack: (@MainActor (String, UUID) async throws -> Void)? = nil
        var playAlbum: (@MainActor (String, UUID) async throws -> Void)? = nil
        var playDevicePlaylist: (@MainActor (String, UUID, UUID) async throws -> Void)? = nil
        var setEqualizerEnabled: (@MainActor (Bool, UUID) async throws -> Void)? = nil
        var previous: (@MainActor () async throws -> Void)? = nil
    }

    private var configuration: Configuration?
    private var configurationID = UUID()
    private var observers: [UUID: @MainActor () -> Void] = [:]

    func configure(_ configuration: Configuration) {
        configurationID = UUID()
        self.configuration = configuration
        notifyLibraryChanged()
    }

    /// Call from App.init, including cold launches for Shortcuts, before resolving intents.
    func registerAppDependencies() {
        let bridge = self
        AppDependencyManager.shared.add(dependency: bridge)
    }

    var isAuthorized: Bool { configuration?.isAuthorized() ?? false }
    var hasQueue: Bool { isAuthorized && (configuration?.hasQueue() ?? false) }
    var tracks: [IntegrationTrack] { isAuthorized ? configuration?.tracks() ?? [] : [] }
    var offlineTracks: [IntegrationTrack] { isAuthorized ? configuration?.offlineTracks() ?? [] : [] }
    var playlists: [IntegrationPlaylist] { isAuthorized ? configuration?.playlists() ?? [] : [] }
    var selectedDeviceContextID: UUID? { configuration?.deviceLibraryContextID?() }

    /// Awaits the app's coalesced local bootstrap on cold system launches.
    func prepare() async throws {
        guard let configuration else { throw IntegrationError.notReady }
        let expectedConfigurationID = configurationID
        try Task.checkCancellation()
        do { try await configuration.ensureReady?() }
        catch let error as IntegrationError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw IntegrationError.notReady }
        try Task.checkCancellation()
        guard configurationID == expectedConfigurationID else { throw IntegrationError.notReady }
    }

    func playTrack(id: String, offlineOnly: Bool = false) async throws {
        try await prepare()
        let configuration = try authorizedConfiguration()
        guard selectedDeviceContextID == nil else { throw MusicIntentError.contextChanged }
        let expectedConfigurationID = configurationID
        let available = offlineOnly ? offlineTracks : tracks + offlineTracks
        guard available.contains(where: { $0.id == id }) else { throw IntegrationError.contentUnavailable }
        try Task.checkCancellation()
        try await configuration.playTrack(id)
        try validate(configurationID: expectedConfigurationID, deviceContextID: nil)
    }

    func playPlaylist(id: String) async throws {
        try await prepare()
        let configuration = try authorizedConfiguration()
        guard selectedDeviceContextID == nil else { throw MusicIntentError.contextChanged }
        let expectedConfigurationID = configurationID
        guard playlists.contains(where: { $0.id == id && $0.trackCount > 0 }) else {
            throw IntegrationError.contentUnavailable
        }
        try Task.checkCancellation()
        try await configuration.playPlaylist(id)
        try validate(configurationID: expectedConfigurationID, deviceContextID: nil)
    }

    /// Returns only the app's genuine, current selected-device projection.
    func catalog() async throws -> MusicIntentCatalog {
        try await prepare()
        let configuration = try authorizedConfiguration()
        guard let catalog = configuration.musicIntentCatalog else { throw IntegrationError.notReady }
        guard let contextID = selectedDeviceContextID else { throw MusicIntentError.chooseDeviceLibrary }
        let expectedConfigurationID = configurationID
        try Task.checkCancellation()
        let result = try await catalog()
        try validate(configurationID: expectedConfigurationID, deviceContextID: contextID)
        guard result.contextID == contextID else { throw MusicIntentError.contextChanged }
        return result
    }

    func playTrack(id: String, contextID: UUID) async throws {
        try await prepare()
        let configuration = try authorizedConfiguration()
        guard let play = configuration.playScopedTrack else { throw IntegrationError.notReady }
        let expectedConfigurationID = configurationID
        try validate(configurationID: expectedConfigurationID, deviceContextID: contextID)
        try await play(id, contextID)
        try validate(configurationID: expectedConfigurationID, deviceContextID: contextID)
    }

    func playAlbum(id: String, contextID: UUID) async throws {
        try await prepare()
        let configuration = try authorizedConfiguration()
        guard let play = configuration.playAlbum else { throw IntegrationError.notReady }
        let expectedConfigurationID = configurationID
        try validate(configurationID: expectedConfigurationID, deviceContextID: contextID)
        try await play(id, contextID)
        try validate(configurationID: expectedConfigurationID, deviceContextID: contextID)
    }

    func playPlaylist(id: String, contextID: UUID, playlistSessionID: UUID) async throws {
        try await prepare()
        let configuration = try authorizedConfiguration()
        guard let play = configuration.playDevicePlaylist else { throw IntegrationError.notReady }
        let expectedConfigurationID = configurationID
        try validate(configurationID: expectedConfigurationID, deviceContextID: contextID)
        try await play(id, contextID, playlistSessionID)
        try validate(configurationID: expectedConfigurationID, deviceContextID: contextID)
    }

    func setEqualizerEnabled(_ enabled: Bool, contextID: UUID) async throws {
        try await prepare()
        let configuration = try authorizedConfiguration()
        guard let setEnabled = configuration.setEqualizerEnabled else { throw IntegrationError.notReady }
        let expectedConfigurationID = configurationID
        try validate(configurationID: expectedConfigurationID, deviceContextID: contextID)
        try await setEnabled(enabled, contextID)
        try validate(configurationID: expectedConfigurationID, deviceContextID: contextID)
    }

    func pause() async throws {
        try Task.checkCancellation()
        if configuration?.hasQueue() != true { try await prepare() }
        let configuration = try pauseConfiguration()
        let expectedConfigurationID = configurationID, contextID = selectedDeviceContextID
        try Task.checkCancellation()
        try await configuration.pause()
        try validateAttachedPause(configurationID: expectedConfigurationID, deviceContextID: contextID)
    }

    func resume() async throws {
        try await prepare()
        let configuration = try queueConfiguration()
        let expectedConfigurationID = configurationID, contextID = selectedDeviceContextID
        try Task.checkCancellation()
        try await configuration.resume()
        try validate(configurationID: expectedConfigurationID, deviceContextID: contextID)
    }

    func next() async throws {
        try await prepare()
        let configuration = try queueConfiguration()
        let expectedConfigurationID = configurationID, contextID = selectedDeviceContextID
        try Task.checkCancellation()
        try await configuration.next()
        try validate(configurationID: expectedConfigurationID, deviceContextID: contextID)
    }

    func previous() async throws {
        try await prepare()
        let configuration = try queueConfiguration()
        guard let previous = configuration.previous else { throw IntegrationError.notReady }
        let expectedConfigurationID = configurationID, contextID = selectedDeviceContextID
        try Task.checkCancellation()
        try await previous()
        try validate(configurationID: expectedConfigurationID, deviceContextID: contextID)
    }

    func openDownloads() async throws {
        try await prepare()
        guard let configuration else { throw IntegrationError.notReady }
        configuration.openDownloads()
    }

    /// Update after account, library, download, playlist, or queue changes, not playhead ticks.
    func notifyLibraryChanged() {
        for observer in Array(observers.values) { observer() }
    }

    func observeLibrary(_ observer: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID()
        observers[id] = observer
        return id
    }

    func removeObserver(_ id: UUID) { observers.removeValue(forKey: id) }

    private func authorizedConfiguration() throws -> Configuration {
        guard let configuration else { throw IntegrationError.notReady }
        guard configuration.isAuthorized() else { throw IntegrationError.signInRequired }
        return configuration
    }

    private func validate(configurationID expectedID: UUID, deviceContextID: UUID?) throws {
        try Task.checkCancellation()
        guard configurationID == expectedID else { throw IntegrationError.notReady }
        _ = try authorizedConfiguration()
        guard selectedDeviceContextID == deviceContextID else { throw MusicIntentError.contextChanged }
    }

    private func queueConfiguration() throws -> Configuration {
        let configuration = try authorizedConfiguration()
        guard configuration.hasQueue() else { throw IntegrationError.emptyQueue }
        return configuration
    }

    private func pauseConfiguration() throws -> Configuration {
        guard let configuration else { throw IntegrationError.notReady }
        guard configuration.hasQueue() else { throw IntegrationError.emptyQueue }
        return configuration
    }

    private func validateAttachedPause(configurationID expectedID: UUID, deviceContextID: UUID?) throws {
        try Task.checkCancellation()
        guard configurationID == expectedID else { throw IntegrationError.notReady }
        guard selectedDeviceContextID == deviceContextID else { throw MusicIntentError.contextChanged }
    }
}
