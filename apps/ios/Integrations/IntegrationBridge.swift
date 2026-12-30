#if canImport(AppIntents)
import AppIntents
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import LibraryStore
import RevAMPedDomain

/// A credential-free projection whose identifier includes the owning account and server.
struct IntegrationTrack: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let artist: String
    // A retained original can be replaced under unchanged metadata. This
    // value stays in the car display snapshot and never enters a route ID.
    var offlineArtifactID: UUID? = nil
    private var displayedSource: Data?

    init(id: String, title: String, artist: String, offlineArtifactID: UUID? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.offlineArtifactID = offlineArtifactID
    }

    /// Only projected car rows carry this comparison value. A route still uses
    /// the stable media ID. Do not copy provider paths into the row or logs.
    init(displaying track: Track, original: LocalMusicRecord? = nil) {
        self.init(id: MusicIntentCatalog.mediaID(track.id), title: track.title, artist: track.artist)
        var digest = SHA256()
        func field(_ text: String?) {
            // Nil is distinct from empty. Compare opaque identifiers by their
            // original UTF-8 bytes, including canonically equivalent spellings.
            var length = (text.map { UInt64($0.utf8.count) } ?? UInt64.max).bigEndian
            withUnsafeBytes(of: &length) { digest.update(bufferPointer: $0) }
            if var text { text.withUTF8 { digest.update(bufferPointer: UnsafeRawBufferPointer($0)) } }
        }
        field("carplay-source-v1")
        field(track.advisory?.rawValue)
        field(original?.artifactID.uuidString)
        field(original?.originalSHA256)
        field(original.map { String($0.bytes) })
        field(String(track.parts.count))
        for part in track.parts {
            field(part.id)
            field(part.path)
            field(part.mediaVersionID)
            field(part.size.map { String($0) })
            field(part.quality.codec)
            field(part.quality.container)
            field(part.quality.sampleRate.map { String($0.bitPattern) })
            field(part.quality.bitDepth.map { String($0) })
            field(part.quality.channels.map { String($0) })
            field(part.quality.bitrateKbps.map { String($0) })
        }
        displayedSource = Data(digest.finalize())
    }

    func verifyOriginal(in store: isolated LibraryStore, account: String, matching track: Track) throws {
        try Task.checkCancellation()
        guard !account.isEmpty, track.id.account == account, !id.isEmpty,
              id == MusicIntentCatalog.mediaID(track.id), title == track.title, artist == track.artist,
              let offlineArtifactID else { throw IntegrationError.contentUnavailable }
        do {
            try store.verifyOriginal(track, expectedArtifactID: offlineArtifactID)
        } catch {
            try Task.checkCancellation()
            throw IntegrationError.contentUnavailable
        }
    }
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
        do {
            return try store.verifiedDownloadedPlaylist(expected, account: account)
        } catch {
            try Task.checkCancellation()
            throw IntegrationError.contentUnavailable
        }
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
        return .init(favourites: liked.map(row), recent: recent.map { row($0.track) })
    }

    private func row(_ track: Track) -> IntegrationTrack {
        switch source {
        case .device(_, let catalog): .init(displaying: track, original: catalog.record(for: track.id))
        case .plex: .init(displaying: track)
        }
    }

    // Ranking can still be displaying an older catalogue before the change
    // observer has run. Resolve only the chosen song against the live source.
    func stillOffers(_ choice: IntegrationTrack) -> Bool {
        let account = switch source {
        case .device(_, let catalog): catalog.tracks.first?.id.account
        case .plex(let person, _, _): Optional(person.personID)
        }
        guard let current = MusicIntentCatalog.selected(choice.id, account: account, in: tracks),
              isAvailable(current) else { return false }
        return row(current) == choice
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
        var commandRevision: (@MainActor () -> UUID?)? = nil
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
        // Page scopes bind even an ID-only tap to its original display. Rows are
        // bounded value snapshots and share storage with the page. Scope equality
        // identifies the session, while selection checks the individual row.
        fileprivate var displayed: BrowseRows?
        fileprivate var displayLayout: CarPlayNavigation?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.configuration == rhs.configuration && lhs.presentation == rhs.presentation
                && lhs.device == rhs.device && lhs.playlists == rhs.playlists
        }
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

        func songs(from source: CarPlayNavigation.TrackSource) -> [IntegrationTrack] {
            switch source {
            case .library: tracks
            case .offline: offline
            case .recent: recent
            case .favourites: favourites
            }
        }

        func contains(_ choice: CarPlayNavigation.Choice) -> Bool {
            switch choice {
            case .song(let row, let source): songs(from: source).contains(row)
            case .playlist(let row): playlists.contains(row)
            case .saved(let row): saved.contains(row)
            case .nowPlaying: false
            }
        }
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
        var issued = scope
        issued.displayed = rows
        return .init(scope: issued, rows: rows, hasQueue: hasQueue)
    }

    private func validateBrowser(_ scope: BrowseScope?) throws {
        try Task.checkCancellation()
        if let scope, browseScope != scope { throw IntegrationError.contentUnavailable }
    }

    /// Capture on the tap, before scheduling any work. A newer phone or
    /// vehicle command can supersede this selection even during cold restore.
    struct CarPlaySelection: Sendable {
        fileprivate let choice: CarPlayNavigation.Choice
        fileprivate let scope: BrowseScope
        fileprivate let revision: UUID?
        fileprivate let currentPage: (@MainActor @Sendable () -> BrowsePage?)?
    }

    func captureSelection(_ choice: CarPlayNavigation.Choice, in scope: BrowseScope) -> CarPlaySelection {
        .init(choice: choice, scope: scope, revision: configuration?.commandRevision?(), currentPage: nil)
    }

    /// Reject a delayed event from a replaced template before it can cancel
    /// another tap. Keep handlers for unchanged lists valid across refreshes.
    func captureDisplayedSelection(_ choice: CarPlayNavigation.Choice, in scope: BrowseScope,
                                   currentPage: @escaping @MainActor @Sendable () -> BrowsePage?) -> CarPlaySelection? {
        guard choice.isEnabled, choice != .nowPlaying, let layout = scope.displayLayout,
              scope.displayed?.contains(choice) == true, let page = currentPage(),
              page.scope == scope, page.scope.displayLayout == layout, page.rows.contains(choice) else { return nil }
        if case .song = choice {
            guard let live = layout.displayPage(from: self), live.scope == scope,
                  live.rows.contains(choice), matchesHighlight(choice) else { return nil }
        }
        return .init(choice: choice, scope: scope, revision: configuration?.commandRevision?(), currentPage: currentPage)
    }

    private func matchesHighlight(_ choice: CarPlayNavigation.Choice) -> Bool {
        switch choice {
        case .song(let row, .recent), .song(let row, .favourites):
            configuration?.listeningSource?()?.stillOffers(row) == true
        default: true
        }
    }

    @discardableResult
    private func checkPending(_ selection: CarPlaySelection) throws -> CarPlayNavigation? {
        guard configuration?.commandRevision?() == selection.revision else { throw CancellationError() }
        try validateBrowser(selection.scope)
        guard let currentPage = selection.currentPage else { return selection.scope.displayLayout }
        // An accepted tap survives a resize if its exact choice is still on screen.
        guard let page = currentPage(), page.scope == selection.scope, let layout = page.scope.displayLayout,
              page.rows.contains(selection.choice) else { throw CancellationError() }
        return layout
    }

    func playSelection(_ selection: CarPlaySelection) async throws {
        try checkPending(selection)
        let choice = selection.choice, scope = selection.scope
        guard choice.isEnabled, choice != .nowPlaying,
              scope.displayed?.contains(choice) != false else { throw IntegrationError.contentUnavailable }
        do { try await prepare() }
        catch { try checkPending(selection); throw error }
        let layout = try checkPending(selection)
        let configuration = try authorizedConfiguration()
        let expectedID = configurationID
        // A restore can move the chosen row outside the visible slots while
        // keeping its identity in the same account's bounded catalogue.
        let page = if let layout {
            layout.displayPage(from: self)
        } else {
            browse(limit: Self.browseLimit)
        }
        try checkPending(selection)
        guard let page, page.scope == scope, page.rows.contains(choice), matchesHighlight(choice) else {
            throw IntegrationError.contentUnavailable
        }
        // No suspension between the last revision check and the callback.
        // Admission itself changes the revision, so only session checks follow.
        switch choice {
        case .song(let track, let source):
            if let device = scope.device {
                guard source != .offline, let play = configuration.playScopedTrack else { throw IntegrationError.notReady }
                try await play(track.id, device)
            } else if source == .offline {
                guard let play = configuration.playDownloadedTrack else { throw IntegrationError.contentUnavailable }
                try await play(track.id)
            } else {
                try await configuration.playTrack(track.id)
            }
        case .playlist(let playlist):
            if let device = scope.device {
                guard let session = scope.playlists else { throw MusicIntentError.contextChanged }
                guard let play = configuration.playDevicePlaylist else { throw IntegrationError.notReady }
                try await play(playlist.id, device, session)
            } else {
                try await configuration.playPlaylist(playlist.id)
            }
        case .saved(let saved):
            guard scope.device == nil, let play = configuration.playSavedPlaylist else {
                throw IntegrationError.contentUnavailable
            }
            try await play(saved)
        case .nowPlaying:
            throw IntegrationError.contentUnavailable
        }
        try validate(configurationID: expectedID, deviceContextID: scope.device)
        try validateBrowser(scope)
    }

    // Older callers may supply a live scope without a page. Snapshot the
    // selected row before the first await, then use the same post-restore check.
    private func displayedRows(in scope: BrowseScope) throws -> BrowseRows {
        try validateBrowser(scope)
        if let displayed = scope.displayed { return displayed }
        guard let page = browse(limit: Self.browseLimit), page.scope == scope else {
            throw IntegrationError.contentUnavailable
        }
        return page.rows
    }

    func playTrack(id: String, offlineOnly: Bool = false, in scope: BrowseScope? = nil) async throws {
        try await playTrack(id: id, from: offlineOnly ? .offline : .library, in: scope)
    }

    func playTrack(id: String, from source: CarPlayNavigation.TrackSource, in scope: BrowseScope?) async throws {
        if let scope {
            guard let row = try displayedRows(in: scope).songs(from: source).first(where: { $0.id == id }) else {
                throw IntegrationError.contentUnavailable
            }
            return try await playSelection(captureSelection(.song(row, source), in: scope))
        }
        // Unscoped voice requests still resolve against the complete catalogue.
        try await prepare()
        let configuration = try authorizedConfiguration()
        let expectedID = configurationID
        guard !id.isEmpty, source == .library || source == .offline,
              (source == .library && tracks.contains { $0.id == id }) || offlineTracks.contains(where: { $0.id == id }) else {
            throw IntegrationError.contentUnavailable
        }
        try Task.checkCancellation()
        guard selectedDeviceContextID == nil else { throw MusicIntentError.contextChanged }
        if source == .offline {
            guard let play = configuration.playDownloadedTrack else { throw IntegrationError.contentUnavailable }
            try await play(id)
        } else {
            try await configuration.playTrack(id)
        }
        try validate(configurationID: expectedID, deviceContextID: nil)
    }

    func playPlaylist(id: String, in scope: BrowseScope? = nil) async throws {
        if let scope {
            guard let row = try displayedRows(in: scope).playlists.first(where: { $0.id == id }) else {
                throw IntegrationError.contentUnavailable
            }
            return try await playSelection(captureSelection(.playlist(row), in: scope))
        }
        try await prepare()
        let configuration = try authorizedConfiguration()
        let expectedID = configurationID
        guard !id.isEmpty, playlists.contains(where: { $0.id == id && $0.trackCount > 0 }) else {
            throw IntegrationError.contentUnavailable
        }
        try Task.checkCancellation()
        guard selectedDeviceContextID == nil else { throw MusicIntentError.contextChanged }
        try await configuration.playPlaylist(id)
        try validate(configurationID: expectedID, deviceContextID: nil)
    }

    func playSavedPlaylist(_ selection: IntegrationSavedPlaylist, in scope: BrowseScope) async throws {
        try await playSelection(captureSelection(.saved(selection), in: scope))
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

        var isEnabled: Bool {
            switch self {
            case .saved(let row): row.isValid && row.availableCount > 0
            case .playlist(let row): row.trackCount > 0
            case .song, .nowPlaying: true
            }
        }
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

    /// Apply the vehicle limit after sharing slots among actionable rows.
    /// A candidate outside the rendered sections must never authorize a tap.
    @MainActor func displayPage(from bridge: IntegrationBridge) -> IntegrationBridge.BrowsePage? {
        guard maximumItems > 0, maximumSections > 0,
              let candidates = bridge.browse(limit: IntegrationBridge.browseLimit) else { return nil }
        var rows = IntegrationBridge.BrowseRows()
        for tab in tabs {
            for section in sections(for: tab, page: candidates) {
                for choice in section.choices {
                    switch choice {
                    case .song(let row, .library): rows.tracks.append(row)
                    case .song(let row, .recent): rows.recent.append(row)
                    case .song(let row, .favourites): rows.favourites.append(row)
                    case .song(let row, .offline): rows.offline.append(row)
                    case .saved(let row): rows.saved.append(row)
                    case .playlist(let row): rows.playlists.append(row)
                    case .nowPlaying: break
                    }
                }
            }
        }
        var scope = candidates.scope
        scope.displayed = rows
        scope.displayLayout = self
        return .init(scope: scope, rows: rows, hasQueue: candidates.hasQueue)
    }

    func firstMusicTab(in page: IntegrationBridge.BrowsePage?) -> Tab? {
        tabs.first { tab in
            sections(for: tab, page: page).contains { section in
                section.choices.contains { $0.isEnabled && $0 != .nowPlaying }
            }
        }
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

        // Share the budget across actionable shelves first. Disabled rows
        // explain missing content when there is space, in their original order.
        var selected = Array(repeating: IndexSet(), count: groups.count)
        var remaining = maximumItems
        for enabled in [true, false] where remaining > 0 {
            let eligible = groups.map { group in
                group.choices.indices.filter { group.choices[$0].isEnabled == enabled }
            }
            var round = 0
            while remaining > 0 && eligible.contains(where: { round < $0.count }) {
                for index in groups.indices where remaining > 0 && round < eligible[index].count {
                    selected[index].insert(eligible[index][round])
                    remaining -= 1
                }
                round += 1
            }
        }
        var output = [Section]()
        for index in groups.indices where !selected[index].isEmpty {
            let choices = selected[index].map { groups[index].choices[$0] }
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
