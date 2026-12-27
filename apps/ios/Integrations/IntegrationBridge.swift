#if canImport(AppIntents)
import AppIntents
#endif
import Foundation
import LibraryStore
import RevAMPedDomain

/// A credential-free projection whose identifier includes the owning account and server.
struct IntegrationTrack: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let artist: String
}

struct IntegrationPlaylist: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let trackCount: Int
}

extension MusicIntentCatalog {
    /// Read one display key instead of JSON-encoding every song on the main
    /// actor. Only the exact, current row from the active library can be used.
    static func selected<Row: Identifiable>(_ key: String, account: String?, in rows: [Row],
                                           fallback: [Row] = []) -> Row? where Row.ID == MediaID {
        guard let account, !key.isEmpty else { return nil }
        var encoded = key.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.utf8.count % 4) % 4)
        guard let bytes = Data(base64Encoded: encoded), let id = try? JSONDecoder().decode(MediaID.self, from: bytes),
              id.account == account else { return nil }
        func exact(_ row: Row) -> Bool { row.id == id && mediaID(row.id) == key }
        return rows.first(where: exact) ?? fallback.first(where: exact)
    }
}

/// This row is about a particular read of a saved playlist. It cannot
/// substitute for a live playlist with the same identifier or title.
struct IntegrationSavedPlaylist: Identifiable, Equatable, Sendable {
    let id: String
    let readID: UUID
    let title: String
    let availableCount: Int
    let totalCount: Int

    var isValid: Bool {
        !id.isEmpty && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            availableCount >= 0 && totalCount >= availableCount
    }
}

extension IntegrationSavedPlaylist {
    init(snapshot: DownloadedPlaylistSnapshot, readID: UUID) {
        self.init(id: snapshot.id, readID: readID, title: snapshot.collection.title,
                  availableCount: snapshot.availableOccurrenceCount, totalCount: snapshot.totalOccurrenceCount)
    }

    /// One Store turn compares the displayed order, including unavailable
    /// entries, with current membership and the retained originals. Losing a
    /// file after display requires a fresh choice, never a silent substitution.
    func verifiedTracks(in store: isolated LibraryStore, account: String,
                        expected: DownloadedPlaylistSnapshot) throws -> [Track] {
        try Task.checkCancellation()
        guard isValid, availableCount > 0, expected.collection.account == account,
              self == IntegrationSavedPlaylist(snapshot: expected, readID: readID) else {
            throw IntegrationError.contentUnavailable
        }
        let current = try store.downloadsSnapshot(account: account)
        var matches = current.collections.lazy.filter { $0.id == id }.makeIterator()
        guard let collection = matches.next(), matches.next() == nil,
              collection.kind == .playlist, collection.title == title,
              collection.playlistOrigin == expected.collection.playlistOrigin,
              collection.savedAt == expected.collection.savedAt,
              collection.playlistOccurrenceIDs == expected.occurrences.map(\.id),
              collection.tracks == expected.occurrences.map(\.track) else {
            throw IntegrationError.contentUnavailable
        }
        let required = Set(collection.tracks.map(\.id))
        var retained = [MediaID: OfflineTrack]()
        for item in current.offlineTracks where required.contains(item.id) {
            guard retained.updateValue(item, forKey: item.id) == nil else { throw IntegrationError.contentUnavailable }
        }
        var tracks = [Track]()
        for occurrence in expected.occurrences {
            try Task.checkCancellation()
            let track = occurrence.track
            let matches = retained[track.id].map {
                $0.quality == .original && track.matchesRetainedOriginal($0.track, bytes: $0.bytes)
            } ?? false
            guard track.id.account == account,
                  expected.availableOccurrenceIDs.contains(occurrence.id) == matches else {
                throw IntegrationError.contentUnavailable
            }
            if matches { tracks.append(track) }
        }
        // Check the first original before replacing the queue. The player
        // independently verifies and leases each item when it is needed.
        guard tracks.count == availableCount, let first = tracks.first,
              try store.localURL(for: first.id) != nil else { throw IntegrationError.contentUnavailable }
        try Task.checkCancellation()
        return tracks
    }
}

/// Value snapshots for the attached car display only. Never serialize this
/// input, publish play counts, or ask a server for the user's listening history.
struct CarPlayListening: Sendable {
    enum Source: Sendable {
        case device(DeviceLibraryID, DeviceMusicProjection)
        case plex(PlexListeningPrincipal, server: String, library: String)
    }

    struct Identity: Equatable, Sendable {
        let activation: UUID
        let favouritesRevision: UInt64?
        let historyRevision: UUID?
    }

    struct Highlights: Equatable, Sendable {
        var favourites: [IntegrationTrack] = []
        var recent: [IntegrationTrack] = []
    }

    let identity: Identity
    let source: Source
    let tracks: [Track]
    let favourites: Set<ListeningRecordingID>
    let history: [MediaID: DiscoveryListening]

    // Keep work on the concurrent executor, even when called from a scene.
    // Use a bounded top list rather than sorting the complete catalogue.
    @concurrent func highlights(now: Date = .now) async throws -> Highlights {
        try Task.checkCancellation()
        let limit = 6
        let allowed = identity.favouritesRevision == nil ? [] : favouriteIDs()
        let hasHistory = identity.historyRevision != nil && !history.isEmpty
        guard !allowed.isEmpty || hasHistory else { return .init() }
        var liked = [Track]()
        var recent = [(track: Track, date: Date)]()
        for track in tracks {
            try Task.checkCancellation()
            let favourite = liked.count < limit && allowed.contains(track.id)
            let event = hasHistory ? history[track.id] : nil
            guard favourite || event != nil, isAvailable(track) else { continue }
            if favourite, !liked.contains(where: { $0.id == track.id }) { liked.append(track) }
            if !hasHistory && liked.count == limit { break }
            guard let event, event.qualifyingPlays > 0, let date = event.lastPlayed, date <= now,
                  !recent.contains(where: { $0.track.id == track.id }) else { continue }
            let position = recent.firstIndex { $0.date < date } ?? recent.endIndex
            guard position < limit else { continue }
            recent.insert((track, date), at: position)
            if recent.count > limit { recent.removeLast() }
        }
        try Task.checkCancellation()
        func row(_ track: Track) -> IntegrationTrack {
            .init(id: MusicIntentCatalog.mediaID(track.id), title: track.title, artist: track.artist)
        }
        return .init(favourites: liked.map(row), recent: recent.map { row($0.track) })
    }

    private func isAvailable(_ track: Track) -> Bool {
        switch source {
        case .device(let library, let catalog):
            return catalog.libraryID == library && catalog.playableTrack(for: track.id) == track
        case .plex(let principal, let server, let library):
            return track.id.account == principal.personID && track.id.server == server &&
                track.id.library == library && !track.id.key.isEmpty && !track.parts.isEmpty
        }
    }

    private func favouriteIDs() -> Set<MediaID> {
        var result = Set<MediaID>()
        for item in favourites {
            if Task.isCancelled { break }
            switch (source, item) {
            case (.device(let library, _), .device(let id)) where id.libraryID == library:
                result.insert(id.mediaID)
            case (.plex(let person, let server, let library), .plex(let id))
                where id.principal == person && id.serverMachineID == server && id.libraryID == library:
                result.insert(.init(account: person.personID, server: server, library: library, key: id.recordingKey))
            default: continue
            }
        }
        return result
    }
}

enum IntegrationError: Error {
    case notReady
    case signInRequired
    case emptyQueue
    case contentUnavailable
    case playbackUnavailable

}

#if canImport(AppIntents)
extension IntegrationError: CustomLocalizedStringResourceConvertible {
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
#endif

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
        var routeRevision: (@MainActor () -> UUID?)? = nil
        var ensureReady: (@MainActor () async throws -> Void)? = nil
        var deviceLibraryContextID: (@MainActor () -> UUID?)? = nil
        var musicIntentCatalog: (@MainActor () async throws -> MusicIntentCatalog)? = nil
        var playScopedTrack: (@MainActor (String, UUID) async throws -> Void)? = nil
        var playAlbum: (@MainActor (String, UUID) async throws -> Void)? = nil
        var playDevicePlaylist: (@MainActor (String, UUID, UUID) async throws -> Void)? = nil
        var setEqualizerEnabled: (@MainActor (Bool, UUID) async throws -> Void)? = nil
        var previous: (@MainActor () async throws -> Void)? = nil
        var playDownloadedTrack: (@MainActor (String) async throws -> Void)? = nil
        var presentationID: (@MainActor () -> UUID?)? = nil
        var devicePlaylistSessionID: (@MainActor () -> UUID?)? = nil
        var browseRows: (@MainActor (Int) -> BrowseRows)? = nil
        var listeningSource: (@MainActor () -> CarPlayListening?)? = nil
        var playSavedPlaylist: (@MainActor (IntegrationSavedPlaylist) async throws -> Void)? = nil
    }

    private var configuration: Configuration?
    private var configurationID = UUID()
    private var observers: [UUID: @MainActor () -> Void] = [:]

    private struct HighlightRequest: Equatable {
        let scope: BrowseScope
        let identity: CarPlayListening.Identity
        let capture: UUID
    }

    private var highlightRequest: HighlightRequest?
    private var highlighted = CarPlayListening.Highlights()
    private var highlightTask: Task<Void, Never>?

    private func retireHighlights() {
        highlightTask?.cancel()
        highlightTask = nil
        highlightRequest = nil
        highlighted = .init()
    }

    private func updateHighlights() {
        guard !observers.isEmpty, let scope = browseScope,
              let source = configuration?.listeningSource?() else {
            retireHighlights()
            return
        }
        guard highlightRequest?.scope != scope || highlightRequest?.identity != source.identity else { return }
        retireHighlights()
        let request = HighlightRequest(scope: scope, identity: source.identity, capture: UUID())
        highlightRequest = request
        highlightTask = Task { [weak self] in
            guard let result = try? await source.highlights(), !Task.isCancelled, let self,
                  self.highlightRequest == request, self.browseScope == request.scope,
                  self.configuration?.listeningSource?()?.identity == request.identity else { return }
            self.highlightTask = nil
            self.highlighted = result
            for observer in Array(self.observers.values) { observer() }
        }
    }

    private func currentHighlights(for scope: BrowseScope) -> CarPlayListening.Highlights {
        guard let request = highlightRequest, request.scope == scope,
              configuration?.listeningSource?()?.identity == request.identity else { return .init() }
        return highlighted
    }

    /// The app can replace a catalogue without changing the selected person.
    /// An in-flight ranking of an older snapshot may never restore old titles.
    func listeningInputsChanged() {
        retireHighlights()
        notifyLibraryChanged()
    }

    func configure(_ configuration: Configuration) {
        configurationID = UUID()
        self.configuration = configuration
        notifyLibraryChanged()
    }

    #if canImport(AppIntents)
    /// Call from App.init, including cold launches for Shortcuts, before resolving intents.
    func registerAppDependencies() {
        let bridge = self
        AppDependencyManager.shared.add(dependency: bridge)
    }
    #endif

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

    /// A template may outlive its account, device selection or playlist session,
    /// including a switch away and back to equal identifiers. Carry this scope
    /// directly from list creation through preparation and command dispatch.
    struct BrowseScope: Equatable, Sendable {
        fileprivate let configuration: UUID
        fileprivate let presentation: UUID
        fileprivate let device: UUID?
        fileprivate let playlists: UUID?
    }

    var browseScope: BrowseScope? {
        guard let configuration, configuration.isAuthorized(),
              let presentation = configuration.presentationID?() else { return nil }
        let device = configuration.deviceLibraryContextID?()
        guard device == nil || device == presentation else { return nil }
        return .init(configuration: configurationID, presentation: presentation, device: device,
                     playlists: device == nil ? nil : configuration.devicePlaylistSessionID?())
    }

    /// A bounded projection for in-car lists. Voice resolution keeps access to
    /// the whole library without re-encoding it on each display refresh.
    struct BrowseRows: Equatable, Sendable {
        var tracks: [IntegrationTrack] = []
        var offline: [IntegrationTrack] = []
        var playlists: [IntegrationPlaylist] = []
        var saved: [IntegrationSavedPlaylist] = []
        var favourites: [IntegrationTrack] = []
        var recent: [IntegrationTrack] = []
    }

    struct BrowsePage: Equatable, Sendable {
        let scope: BrowseScope
        let rows: BrowseRows
        let hasQueue: Bool
    }

    nonisolated static let browseLimit = 100

    func browse(limit: Int) -> BrowsePage? {
        let count = min(limit, Self.browseLimit)
        guard count > 0, let scope = browseScope, let configuration else { return nil }
        let source = configuration.browseRows?(count) ??
            BrowseRows(tracks: tracks, offline: offlineTracks, playlists: playlists)
        func bounded<Row: Identifiable>(_ rows: [Row]) -> [Row] where Row.ID == String {
            var seen = Set<String>()
            return rows.prefix(count).filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
        }
        let personal = currentHighlights(for: scope)
        let rows = BrowseRows(tracks: bounded(source.tracks),
                              offline: scope.device == nil ? bounded(source.offline) : [],
                              playlists: bounded(source.playlists),
                              saved: scope.device == nil && configuration.playSavedPlaylist != nil
                                ? bounded(source.saved).filter(\.isValid) : [],
                              favourites: bounded(personal.favourites),
                              recent: bounded(personal.recent))
        let hasQueue = configuration.hasQueue()
        guard scope == browseScope else { return nil }
        return .init(scope: scope, rows: rows, hasQueue: hasQueue)
    }

    private func validateBrowser(_ scope: BrowseScope?) throws {
        try Task.checkCancellation()
        if let scope, browseScope != scope { throw IntegrationError.contentUnavailable }
    }

    func playTrack(id: String, offlineOnly: Bool = false, in scope: BrowseScope? = nil) async throws {
        try await playTrack(id: id, from: offlineOnly ? .offline : .library, in: scope)
    }

    func playTrack(id: String, from source: CarPlayNavigation.TrackSource, in scope: BrowseScope?) async throws {
        let offlineOnly = source == .offline
        try validateBrowser(scope)
        try await prepare()
        let configuration = try authorizedConfiguration()
        try validateBrowser(scope)
        let expectedConfigurationID = configurationID
        guard !id.isEmpty else { throw IntegrationError.contentUnavailable }
        if let scope {
            guard let page = browse(limit: Self.browseLimit), page.scope == scope else {
                throw IntegrationError.contentUnavailable
            }
            let offered: [IntegrationTrack] = switch source {
            case .library: page.rows.tracks
            case .offline: page.rows.offline
            case .recent: page.rows.recent
            case .favourites: page.rows.favourites
            }
            guard offered.contains(where: { $0.id == id }) else { throw IntegrationError.contentUnavailable }
        } else {
            guard source == .library || source == .offline,
                  (!offlineOnly && tracks.contains { $0.id == id }) || offlineTracks.contains(where: { $0.id == id }) else {
                throw IntegrationError.contentUnavailable
            }
        }
        try Task.checkCancellation()
        if let device = selectedDeviceContextID {
            guard scope?.device == device, !offlineOnly else { throw MusicIntentError.contextChanged }
            guard let play = configuration.playScopedTrack else { throw IntegrationError.notReady }
            try await play(id, device)
        } else if offlineOnly {
            // Membership is a presentation hint. A separate callback must require
            // a verified local acquisition for this exact queue occurrence.
            guard let play = configuration.playDownloadedTrack else { throw IntegrationError.contentUnavailable }
            try await play(id)
        } else {
            try await configuration.playTrack(id)
        }
        try validate(configurationID: expectedConfigurationID, deviceContextID: scope?.device)
        try validateBrowser(scope)
    }

    func playPlaylist(id: String, in scope: BrowseScope? = nil) async throws {
        try validateBrowser(scope)
        try await prepare()
        let configuration = try authorizedConfiguration()
        try validateBrowser(scope)
        let expectedConfigurationID = configurationID
        let available: [IntegrationPlaylist]
        if let scope {
            guard let page = browse(limit: Self.browseLimit), page.scope == scope else {
                throw IntegrationError.contentUnavailable
            }
            available = page.rows.playlists
        } else { available = playlists }
        guard !id.isEmpty, available.contains(where: { $0.id == id && $0.trackCount > 0 }) else {
            throw IntegrationError.contentUnavailable
        }
        try Task.checkCancellation()
        if let device = selectedDeviceContextID {
            guard scope?.device == device, let session = scope?.playlists else { throw MusicIntentError.contextChanged }
            guard let play = configuration.playDevicePlaylist else { throw IntegrationError.notReady }
            try await play(id, device, session)
        } else {
            try await configuration.playPlaylist(id)
        }
        try validate(configurationID: expectedConfigurationID, deviceContextID: scope?.device)
        try validateBrowser(scope)
    }

    func playSavedPlaylist(_ selection: IntegrationSavedPlaylist, in scope: BrowseScope) async throws {
        try validateBrowser(scope)
        guard selection.isValid, selection.availableCount > 0, scope.device == nil else {
            throw IntegrationError.contentUnavailable
        }
        try await prepare()
        try validateBrowser(scope)
        let configuration = try authorizedConfiguration()
        let expectedID = configurationID
        guard let play = configuration.playSavedPlaylist,
              let page = browse(limit: Self.browseLimit), page.scope == scope,
              page.rows.saved.contains(selection) else { throw IntegrationError.contentUnavailable }
        try Task.checkCancellation()
        // Only the offline route can dispatch this row. Missing local content
        // must never invoke a server playlist request, even with an equal ID.
        try await play(selection)
        try validate(configurationID: expectedID, deviceContextID: nil)
        try validateBrowser(scope)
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
        // A widget, a tab tap or a source choice can arrive during cold restore.
        // The user's newer destination takes precedence over this shortcut.
        let revision = configuration?.routeRevision?()
        try await prepare()
        guard let configuration else { throw IntegrationError.notReady }
        guard configuration.routeRevision?() == revision else { return }
        configuration.openDownloads()
    }

    /// Update after account, library, download, playlist, or queue changes, not playhead ticks.
    func notifyLibraryChanged() {
        updateHighlights()
        for observer in Array(observers.values) { observer() }
    }

    func observeLibrary(_ observer: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID()
        observers[id] = observer
        updateHighlights()
        return id
    }

    func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
        if observers.isEmpty { retireHighlights() }
    }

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

/// CarPlay caps items across the entire template. Reserve space for the
/// different listening choices before filling any one shelf. A small display
/// can merge sections while retaining each row's original action.
struct CarPlayNavigation: Equatable, Sendable {
    enum Tab: Hashable, Sendable { case listen, downloads, playlists, nowPlaying }
    enum Shelf: Equatable, Sendable { case recent, favourites, songs, offline, saved, playlists, nowPlaying }
    enum TrackSource: Equatable, Sendable { case library, recent, favourites, offline }
    enum Choice: Equatable, Sendable {
        case song(IntegrationTrack, TrackSource)
        case playlist(IntegrationPlaylist)
        case saved(IntegrationSavedPlaylist)
        case nowPlaying
    }
    struct Section: Equatable, Sendable {
        let shelf: Shelf?
        var choices: [Choice]
    }

    let tabs: [Tab]
    let maximumItems: Int
    let maximumSections: Int

    init(maximumTabs: Int, maximumItems: Int, maximumSections: Int) {
        // With no tab bar support the scene installs one list as its root.
        tabs = Array([Tab.listen, .downloads, .playlists, .nowPlaying].prefix(max(1, maximumTabs)))
        self.maximumItems = max(0, min(maximumItems, IntegrationBridge.browseLimit))
        self.maximumSections = max(0, maximumSections)
    }

    func sections(for tab: Tab, page: IntegrationBridge.BrowsePage?) -> [Section] {
        guard let page, tabs.contains(tab), maximumItems > 0, maximumSections > 0 else { return [] }
        var groups: [Section] = []
        let rows = page.rows
        func add(_ owner: Tab, _ shelf: Shelf, _ choices: @autoclosure () -> [Choice]) {
            guard tab == owner || (tab == .listen && !tabs.contains(owner)) else { return }
            let values = choices()
            if !values.isEmpty { groups.append(Section(shelf: shelf, choices: values)) }
        }
        if page.hasQueue { add(.nowPlaying, .nowPlaying, [.nowPlaying]) }
        add(.listen, .recent, rows.recent.map { .song($0, .recent) })
        add(.listen, .favourites, rows.favourites.map { .song($0, .favourites) })
        add(.downloads, .saved, rows.saved.map(Choice.saved))
        add(.downloads, .offline, rows.offline.map { .song($0, .offline) })
        add(.playlists, .playlists, rows.playlists.map(Choice.playlist))
        let featured = Set(rows.favourites.map(\.id)).union(rows.recent.map(\.id))
        add(.listen, .songs, rows.tracks.filter { !featured.contains($0.id) }.map { .song($0, .library) })

        var counts = Array(repeating: 0, count: groups.count)
        var remaining = maximumItems
        while remaining > 0 {
            let previous = remaining
            for index in groups.indices where remaining > 0 && counts[index] < groups[index].choices.count {
                counts[index] += 1
                remaining -= 1
            }
            if remaining == previous { break }
        }
        var output = [Section]()
        for index in groups.indices where counts[index] > 0 {
            let choices = Array(groups[index].choices.prefix(counts[index]))
            if output.count == maximumSections {
                let previous = output.removeLast()
                output.append(Section(shelf: nil, choices: previous.choices + choices))
            } else {
                output.append(Section(shelf: groups[index].shelf, choices: choices))
            }
        }
        return output
    }
}
