import Foundation
import Observation
import RevAMPedDomain
import PlexKit
import PlaybackKit
import LibraryStore
import ArtworkKit
import DesignSystem

/// Owns the process services. Scenes and integrations send commands through this instance.
@MainActor @Observable
final class AppModel {
    private(set) var accountID: String?
    private(set) var authorizationAccountID: String?
    private(set) var homeMembers: [PlexHomeMember] = []
    private(set) var requiresProfileSelection = false
    private(set) var isLoadingProfiles = false
    private(set) var isUnlockingProfile = false
    private(set) var profileError: String?
    private(set) var selectedProfileName: String?
    private(set) var servers: [PlexServer] = []
    private(set) var libraries: [MusicLibrary] = []
    private(set) var selectedServer: PlexServer?
    private(set) var selectedLibrary: MusicLibrary?
    // A catalogue can change and return to the same visible rows during
    // one visit. An older recommendation action belongs to its own read.
    private(set) var listeningCatalogRevision = UUID()
    private(set) var tracks: [Track] = [] {
        didSet { listeningCatalogRevision = UUID() }
    }
    private(set) var offlineTracks: [Track] = []
    private(set) var playlists: [MusicPlaylist] = [] {
        didSet { listeningCatalogRevision = UUID() }
    }
    private(set) var isLoading = false
    // Cached selection arrives before its songs. Keep recovery actions out
    // of that interval, including when a newer profile has taken over.
    private var libraryRestoration: (presentation: UUID, request: UUID)?
    var isRestoringLibrary: Bool { libraryRestoration?.presentation == libraryPresentationID }
    private(set) var connectionError: String?
    private(set) var isConnecting = false
    private(set) var isDisconnecting = false
    /// Authentication can run alongside the independent device library.
    @ObservationIgnored private var connectionAttempt = UUID()
    private(set) var signInTicket: PlexSignInTicket?
    @ObservationIgnored private var homeRequestID = UUID()
    private(set) var status: String?
    private var transientError: String?
    private var storageFailure: String?
    private var queueSaveIssue: QueueSaveDestination?
    private var audioIssueSession: UUID?
    var error: String? {
        get {
            if let storageFailure { return storageFailure }
            if audioIssueSession == systemPlaybackSessionID {
                return "Audio is unavailable on the current output. Try playing again."
            }
            return transientError
        }
        set {
            audioIssueSession = nil
            queueSaveIssue = nil
            transientError = newValue
        }
    }
    private(set) var pinCode: String?
    private(set) var authURL: URL?
    private(set) var downloadedBytes: Int64 = 0
    private(set) var transferSummary: String?

    /// A displayed Plex Downloads context; values alone do not establish a new session.
    struct DownloadsContext: Equatable, Sendable {
        let presentationID: UUID
        let profileGeneration: UUID
        let authorizationAccountID: String?
        let accountID: String
        let serverID: String?
        let libraryID: String?
    }

    /// Actual Store values from one non-suspending actor read, scoped for this presentation.
    /// Files can change afterwards; this is neither an OS-file snapshot nor a playback receipt.
    struct DownloadsSnapshot: Sendable {
        let context: DownloadsContext
        let readID: UUID
        let records: [OfflineTrack]
        let byRecording: [MediaID: OfflineTrack]
        let individualArtifacts: Set<UUID>
        let jobs: [DownloadJob]
        let collections: [DownloadCollection]
        /// Unique available protected-original bytes reported by the same Store snapshot.
        let protectedBytes: Int64
        var retainedBytes: Int64 { protectedBytes }
    }

    /// Ephemeral progress for this model's one foreground operation. No authorized URL is exposed.
    struct DownloadOperationSnapshot: Sendable {
        enum Phase: Sendable {
            case requestingOriginal, transferringOrVerifying, savingArtwork, cancellationRequested
        }
        let id: UUID
        let context: DownloadsContext
        let trackID: MediaID
        let title: String
        let phase: Phase
        let receivedBytes: Int64
        let expectedBytes: Int64?
        var fraction: Double? {
            guard let expectedBytes, expectedBytes > 0 else { return nil }
            return min(1, max(0, Double(receivedBytes) / Double(expectedBytes)))
        }
    }

    private var storedDownloadsSnapshot: DownloadsSnapshot?
    private var storedDownloadOperation: DownloadOperationSnapshot?

    /// A separate Store read: this does not extend DownloadsSnapshot's one-read contract.
    struct DownloadedPlaylistsPresentation: Sendable {
        let context: DownloadsContext
        let readID: UUID
        let snapshots: [DownloadedPlaylistSnapshot]
        let isRefreshing: Bool
        let error: String?
        var playbackNotice: (collectionID: String, text: String)?
        /// An empty loading placeholder cannot confirm an empty library, even
        /// when it is the previous value seen by a second window.
        var hasConfirmedListing = true
        var canShowEmptyState: Bool { hasConfirmedListing && !isRefreshing && error == nil }
    }

    struct DownloadedPlaylistOperation: Sendable {
        enum Phase: Equatable, Sendable {
            case readingMembership, savingSnapshot, transferring, savingArtwork
            case cancellationRequested, removing, removed, partial, complete, failed, cancelled
        }
        struct ItemOutcome: Sendable, Identifiable {
            enum Result: Sendable { case verifiedLocal, acquiredOriginal, unavailable }
            let id: MediaID
            let result: Result
            let message: String?
            let artworkSaved: Bool
        }
        let id: UUID
        let context: DownloadsContext
        let sourceID: MediaID?
        let collectionID: String?
        let title: String
        let phase: Phase
        let totalDistinctItems: Int
        let outcomes: [ItemOutcome]
        let message: String?
    }

    private struct DownloadedPlaylistDraft: Sendable {
        let id: String
        let context: DownloadsContext
        let page: PlaylistPage
        var sourceID: MediaID { page.playlist.id }
        var title: String { page.playlist.title }
        let occurrences: [DownloadedPlaylistOccurrence]
        let savedAt: Date
    }
    private struct RetiredPlaylist: Hashable, Sendable {
        let account: String
        let collectionID: String
    }
    private struct DownloadClaim: Sendable {
        let id: UUID
        let context: DownloadsContext
        let generation: UUID
        let collectionID: String?
        let permitsRetiredCollection: Bool
        let cancellation: MusicIntentCancellation
    }

    private var storedDownloadedPlaylists: DownloadedPlaylistsPresentation?
    private var storedDownloadedPlaylistOperation: DownloadedPlaylistOperation?

    var downloadedPlaylists: DownloadedPlaylistsPresentation? {
        guard let presentation = storedDownloadedPlaylists,
              presentation.context == downloadsContext else { return nil }
        return presentation
    }

    var downloadedPlaylistOperation: DownloadedPlaylistOperation? {
        guard let operation = storedDownloadedPlaylistOperation,
              operation.context == downloadsContext else { return nil }
        return operation
    }

    /// Nil in the device library, a design study, or before the selected Plex person is ready.
    var downloadsContext: DownloadsContext? {
        guard !isDesignStudy, !isUsingDeviceLibrary, !requiresProfileSelection,
              store != nil, let accountID else { return nil }
        return DownloadsContext(presentationID: epoch, profileGeneration: profileGeneration,
            authorizationAccountID: authorizationAccountID, accountID: accountID,
            serverID: selectedServer?.id, libraryID: selectedLibrary?.id)
    }

    /// Context changes synchronously hide a previous person's/source's displayed data.
    var downloadsSnapshot: DownloadsSnapshot? {
        guard let snapshot = storedDownloadsSnapshot, snapshot.context == downloadsContext else { return nil }
        return snapshot
    }

    /// The serial transfer slot remains occupied while a requested cancellation settles.
    var downloadOperation: DownloadOperationSnapshot? {
        guard let operation = storedDownloadOperation, operation.context == downloadsContext else { return nil }
        return operation
    }
    /// A model-issued lifetime; its values are not Plex or registry authorization.
    struct FavouritesContext: Equatable, Sendable {
        let scope: FavouriteTrackScope
        let presentationID: UUID
        let profileGeneration: UUID
        let activationID: UUID
        let deviceSessionID: UUID?
        fileprivate init(scope: FavouriteTrackScope, presentationID: UUID, profileGeneration: UUID,
                         activationID: UUID, deviceSessionID: UUID?) {
            self.scope = scope; self.presentationID = presentationID
            self.profileGeneration = profileGeneration; self.activationID = activationID
            self.deviceSessionID = deviceSessionID
        }
    }
    enum FavouritesLoadState: Equatable, Sendable { case unavailable, loading, loaded, failed }
    struct FavouritesPresentation: Sendable {
        let context: FavouritesContext?
        let state: FavouritesLoadState
        let snapshot: FavouriteTrackSnapshot?
        let isRefreshing: Bool
        let error: String?
    }
    struct FavouriteState: Equatable, Sendable {
        let confirmedValue: Bool?
        let isPending: Bool
        let canChange: Bool
        let error: String?
    }
    /// Derived filter input. Keep original track/occurrence order when applying membership.
    struct FavouritesProjection: Equatable, Sendable {
        let context: FavouritesContext
        let revision: UInt64
        let memberTrackIDs: Set<MediaID>
    }
    private var storedFavouritesContext: FavouritesContext?
    private var storedFavouritesSnapshot: FavouriteTrackSnapshot?
    private var favouritesLoadState: FavouritesLoadState = .unavailable
    private var favouritesRefreshing = false
    private var favouritesError: String?
    private var pendingFavouriteRecords: [ListeningRecordingID: UUID] = [:]
    private var favouriteRecordErrors: [ListeningRecordingID: String] = [:]

    var favouritesContext: FavouritesContext? {
        guard let context = storedFavouritesContext, isCurrentFavouritesContext(context),
              !isLoadingDeviceLibrary else { return nil }
        return context
    }
    var favouritesPresentation: FavouritesPresentation {
        guard let context = favouritesContext else {
            return .init(context: nil, state: .unavailable, snapshot: nil, isRefreshing: false, error: nil)
        }
        return .init(context: context, state: favouritesLoadState, snapshot: storedFavouritesSnapshot,
                     isRefreshing: favouritesRefreshing, error: favouritesError)
    }

    private(set) var ambientPalette: ArtworkPalette?
    private(set) var libraryPresentationID = UUID()
    private(set) var deviceLibraryID: DeviceLibraryID?
    private(set) var deviceMusicProjection: DeviceMusicProjection?
    var localMusicRecords: [LocalMusicRecord] { deviceMusicProjection?.records ?? [] }
    private(set) var isLoadingDeviceLibrary = false
    private(set) var isImportingMusic = false
    private(set) var isCancellingMusicImport = false
    private(set) var musicImportProgress: LocalMusicImportProgress?
    private(set) var musicImportBatch: LocalMusicImportBatch?
    private(set) var musicImportError: String?
    private var deviceRegistryValidated = false
    let navigation = MusicNavigation()
    var initialDestination: MusicDestination = .listen
    var appearance: String = "system" {
        didSet { preferences.set(appearance, forKey: "appearance") }
    }

    /// Opt-in network permission, persisted through the same injected preferences as appearance.
    var findLyricsAutomatically = false {
        didSet {
            preferences.set(findLyricsAutomatically, forKey: "lyrics.automatic.enabled")
            configureLyricsLookup()
        }
    }

    var isDesignStudy: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--design-study")
        #else
        false
        #endif
    }
    var isSignedOutStudy: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--signed-out-study")
        #else
        false
        #endif
    }

    let playback: PlaybackController
    let personalPlaylists = PersonalPlaylists()
    private var personalQueue: PersonalQueue?
    let listeningHistory = PrivateListeningHistory()
    let visualizerPreferences: PrismVisualizerPreferences
    let lyrics = LyricsSession()
    let collection: LocalCollectionModel
    let deviceCollection: DeviceCollectionModel
    @ObservationIgnored private let preferences: UserDefaults
    @ObservationIgnored private let plex: PlexClient
    @ObservationIgnored private let audioSessionAdmission: (@MainActor () -> Bool)?
    @ObservationIgnored private var store: LibraryStore?
    @ObservationIgnored private var artwork: ArtworkStore?
    @ObservationIgnored private var lyricsStore: LyricsStore?
    @ObservationIgnored private var equalizerProfileURL: URL?
    @ObservationIgnored private var authenticationTask: Task<Void, Never>?
    @ObservationIgnored private var authenticationCancellationTask: Task<Void, Never>?
    @ObservationIgnored private var profileTask: Task<Void, Never>?
    @ObservationIgnored private var profileCancellationTask: Task<Void, Never>?
    @ObservationIgnored private var profileGeneration = UUID()
    private struct PlexProfileContext {
        let generation: UUID
        let authorizationAccountID: String?
        let accountID: String?
    }
    @ObservationIgnored private var activeDownloadID: UUID?
    @ObservationIgnored private var downloadTask: Task<OfflineTrack, any Error>?
    @ObservationIgnored private var downloadsReadID = UUID()
    @ObservationIgnored private var cancellationRequestedDownloadID: UUID?
    @ObservationIgnored private var downloadCancellation: MusicIntentCancellation?
    /// Owns the entire request/Store/artwork/batch lifetime, not just its Store child.
    @ObservationIgnored private var downloadLifetimeTask: Task<Void, Never>?
    @ObservationIgnored private var downloadRetirementTask: Task<Void, Never>?
    @ObservationIgnored private var downloadGeneration = UUID()
    @ObservationIgnored private var downloadedPlaylistsReadID = UUID()
    @ObservationIgnored private var pendingPlaylistDrafts: [MediaID: DownloadedPlaylistDraft] = [:]
    @ObservationIgnored private var retiredPlaylists: Set<RetiredPlaylist> = []
    typealias OriginalAcquisition = @Sendable (LibraryStore, Track, MediaPart, AuthorizedRequest,
        String, (@Sendable (Int64, Int64?) -> Void)?) async throws -> OfflineTrack
    @ObservationIgnored private let originalAcquisition: OriginalAcquisition
    @ObservationIgnored private var verifiedFavouritePrincipal: PlexListeningPrincipal?
    @ObservationIgnored private var favouritePrincipalGeneration: UUID?
    @ObservationIgnored private var favouritesStoreID: ObjectIdentifier?
    @ObservationIgnored private var favouritesReadID: UUID?
    @ObservationIgnored private var favouritesTail: Task<Void, Never>?
    @ObservationIgnored private var favouritesTailID: UUID?
    @ObservationIgnored private var favouritesRevisionFloor: UInt64?
    @ObservationIgnored private var signOutTask: Task<Void, Never>?
    @ObservationIgnored private var persistenceTask: Task<Void, Never>?
    @ObservationIgnored private var playbackObserverID: UUID?
    @ObservationIgnored private var libraryObservationID = UUID()
    @ObservationIgnored private var lastIntegratedQueueAvailability = false
    @ObservationIgnored private var storageWork: Task<OriginalStorageResult, Error>?
    private var epoch: UUID {
        get { libraryPresentationID }
        set {
            storageWork?.cancel()
            cancelSavedValidation()
            personalQueue = nil
            personalPlaylists.retire()
            retireDownloadLifetime(hidePresentation: true)
            catalogueFailure = nil
            pendingMusicPage = nil
            libraryPresentationID = newValue
        }
    }
    @ObservationIgnored private var paletteGeneration = UUID()
    @ObservationIgnored private var restored = false
    @ObservationIgnored private var restoreTask: Task<Void, Never>?
    @ObservationIgnored private var systemPlayback: SystemPlaybackAdapter?
    @ObservationIgnored private var systemPlaybackSessionID = UUID()
    @ObservationIgnored private var musicIntentCommands = MusicIntentCommandFence() {
        didSet {
            if oldValue.revision != musicIntentCommands.revision { systemPlayback?.retireQueuedControls() }
        }
    }
    @ObservationIgnored private var musicImportTask: Task<LocalMusicImportBatch, any Error>?
    @ObservationIgnored private var musicCancellationTask: Task<Void, Never>?
    @ObservationIgnored private var musicImportOperation: UUID?
    @ObservationIgnored private var musicImportBatchID: UUID?
    @ObservationIgnored private var acceptsMusicImportProgress = false
    @ObservationIgnored private var deviceProjectionTask: Task<DeviceMusicProjection, any Error>?
    @ObservationIgnored private var musicCatalogGeneration = UUID() {
        didSet { deviceProjectionTask?.cancel(); deviceProjectionTask = nil }
    }
    private var sourceGeneration = UUID()
    @ObservationIgnored private var playbackLeaseIDs: Set<UUID> = []
    @ObservationIgnored private var restoringQueue = false
    @ObservationIgnored private var lastSavedQueue: QueueSnapshot?
    @ObservationIgnored private var pendingQueueWrites: [QueueSaveDestination: (operation: UUID, snapshot: QueueSnapshot)] = [:]
    @ObservationIgnored private var embeddedLyricsTask: Task<Void, Never>?
    /// Read-only presentation fence for this same producer, including observed A–B–A changes.
    private(set) var lyricsProducerID = UUID()
    // A genuine operational contact has not been supplied. Nil identity cannot send requests.
    @ObservationIgnored private let lyricsProvider = LRCLIBLyricsProvider(identity: nil)
    /// Raw authority values, including invalid duration bit patterns; no display fallbacks.
    private struct LyricsProducerCapture: Equatable, Sendable {
        let presentation: UUID
        let profile: UUID
        let sourceGeneration: UUID
        let authorizationAccount: String?
        let account: String?
        let server: String?
        let library: String?
        let deviceLibrary: DeviceLibraryID?
        let musicStore: ObjectIdentifier?
        let suppliedStore: ObjectIdentifier?
        let context: UUID
        let recording: LyricsRecording
        let occurrence: UUID?
        let title: String?
        let artist: String?
        let album: String?
        let durationBits: UInt64?
        let localID: LocalMusicID?
        let originalSHA256: String?
        let embeddedReference: LocalMusicEmbeddedReference?

        var descriptor: LyricsLookupDescriptor? {
            guard let title, let artist, let durationBits else { return nil }
            return LyricsLookupDescriptor(recording: recording, title: title, artist: artist,
                                          album: album, durationSeconds: Double(bitPattern: durationBits))
        }

    }
    @ObservationIgnored private var lyricsProducerCapture: LyricsProducerCapture?
    private enum LyricsDiscoveryPhase: Equatable {
        case waitingForSaved, readingEmbedded(UUID), committingEmbedded(UUID)
        case waitingForFinalSaved, settled(UUID), failed(UUID)
    }
    @ObservationIgnored private var lyricsDiscoveryPhase: LyricsDiscoveryPhase = .waitingForSaved
    @ObservationIgnored private var lyricsWorkID: UUID?
    @ObservationIgnored private var lyricsEmbeddedAttempted = false
    @ObservationIgnored private var completedLyricsReceipt: UUID?
    #if DEBUG
    @ObservationIgnored private var studyMediaURL: URL?
    #endif

    var currentTrack: Track? { playback.currentTrack }
    var isPlaying: Bool { playback.playbackRequested }
    var playbackStatus: String { String(describing: playback.phase).capitalized }
    var playbackError: String? { playback.error }
    var queue: [QueueEntry] { playback.queue }
    var elapsed: Double { playback.playhead.elapsed }
    var duration: Double { playback.playhead.duration }
    var deliveryDescription: String { playback.sourceDescription }

    var isUsingDeviceLibrary: Bool { deviceLibraryID != nil }

    /// New transfers need separate approval. Stored music keeps its existing
    /// account, profile and playback checks, even when new transfers are unavailable.
    var canRequestOfflineOriginals: Bool {
        !isDesignStudy && !isUsingDeviceLibrary && !requiresProfileSelection && !musicNeedsReopen &&
            accountID != nil && plex.canRequestOfflineOriginals
    }
    var canUseSelectedLibrary: Bool {
        guard store != nil else { return false }
        if isUsingDeviceLibrary { return deviceRegistryValidated && !isLoadingDeviceLibrary }
        return accountID != nil && !requiresProfileSelection
    }
    var canImportMusic: Bool {
        isUsingDeviceLibrary && canUseSelectedLibrary && !isImportingMusic && !isCancellingMusicImport && !isDesignStudy
    }

    func localRecord(for track: Track) -> LocalMusicRecord? {
        guard deviceRegistryValidated, let library = deviceLibraryID,
              let record = deviceMusicProjection?.record(for: track.id), record.id.libraryID == library else { return nil }
        return record
    }

    func canPlay(_ track: Track) -> Bool {
        guard canUseSelectedLibrary else { return false }
        if isUsingDeviceLibrary {
            return deviceMusicProjection?.libraryID == deviceLibraryID &&
                deviceMusicProjection?.playableTrack(for: track.id) == track
        }
        return track.id.account == accountID
    }

    /// Preflight only. Each accepted occurrence still needs a new verified
    /// Store lease before the player may open a retained file.
    func hasSavedOriginal(_ track: Track) -> Bool {
        guard !isUsingDeviceLibrary, track.id.account == accountID, !requiresProfileSelection else { return false }
        #if DEBUG
        if isDesignStudy { return offlineTracks.contains { track.matchesRetainedOriginal($0) } }
        #endif
        guard let item = downloadsSnapshot?.byRecording[track.id], item.quality == .original else { return false }
        return track.matchesRetainedOriginal(item.track, bytes: item.bytes)
    }

    func canStart(_ track: Track, policy: QueueEntryPlaybackPolicy) -> Bool {
        canPlay(track) && (policy == .automatic || isUsingDeviceLibrary || hasSavedOriginal(track))
    }

    func removableArtifact(for track: Track) -> UUID? {
        guard let snapshot = downloadsSnapshot, let item = snapshot.byRecording[track.id],
              snapshot.individualArtifacts.contains(item.artifactID), hasSavedOriginal(track) else { return nil }
        return item.artifactID
    }

    struct MusicStorageReview: Sendable {
        fileprivate let source: MusicLibraryContext
        fileprivate let session: UUID
        fileprivate let profile: UUID
        fileprivate let ticket: OriginalStorageReview
        let canIncludeImports: Bool
        var summary: OriginalStorageSummary { ticket.summary }
        var includesImports: Bool { ticket.includesDevice }
    }

    private var storageSource: MusicLibraryContext? {
        guard canUseSelectedLibrary, !isDesignStudy, !musicNeedsReopen else { return nil }
        if let deviceLibraryID { return .device(deviceLibraryID) }
        guard let context = downloadsContext, let server = context.serverID,
              let library = context.libraryID else { return nil }
        return .plex(.init(account: context.accountID, server: server, library: library))
    }

    var canReviewMusicStorage: Bool { storageSource != nil }

    func reviewMusicStorage(session: UUID, includeImports: Bool) async throws -> MusicStorageReview {
        guard let store, let source = storageSource, epoch == session else { throw CancellationError() }
        let profile = profileGeneration
        let imported: DeviceLibraryID?
        if case .plex = source { imported = await store.savedDeviceLibraryID() }
        else { imported = nil }
        try Task.checkCancellation()
        guard epoch == session, storageSource == source, profileGeneration == profile else { throw CancellationError() }
        guard !includeImports || imported != nil else { throw OriginalStorageError.changed }
        let ticket = try await store.reviewOriginalStorage(for: source, includingDevice: includeImports ? imported : nil)
        try Task.checkCancellation()
        guard epoch == session, storageSource == source, profileGeneration == profile else { throw CancellationError() }
        return .init(source: source, session: session, profile: profile, ticket: ticket, canIncludeImports: imported != nil)
    }

    func optimizeMusicStorage(_ review: MusicStorageReview) async throws -> OriginalStorageResult {
        func current() -> Bool {
            epoch == review.session && profileGeneration == review.profile && storageSource == review.source
        }
        try Task.checkCancellation()
        guard current(), let store else { throw CancellationError() }
        guard storageWork == nil, !isPlaying, !isImportingMusic, activeDownloadID == nil else {
            throw OriginalStorageError.busy
        }
        let task = Task { try await store.optimizeOriginalStorage(review.ticket) }
        storageWork = task
        defer { storageWork = nil }
        let result = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
        guard current() else { throw CancellationError() }
        if let context = downloadsContext { await readDownloads(context: context, store: store) }
        guard current(), !Task.isCancelled else { throw CancellationError() }
        return result
    }

    /// Settings samples the existing, bounded service journal. This must not
    /// issue a network request, trigger credential restore or probe a server.
    func serviceChecks(contextID: UUID, clearing reviewed: PlexConnectionChecks? = nil) async -> PlexConnectionChecks? {
        guard !Task.isCancelled, !isDesignStudy, libraryPresentationID == contextID else { return nil }
        let snapshot: PlexConnectionChecks
        if let reviewed { snapshot = await plex.clearConnectionChecks(reviewed) }
        else { snapshot = await plex.connectionChecks() }
        guard !Task.isCancelled, libraryPresentationID == contextID else { return nil }
        return snapshot
    }

    /// A matching retained representation was inspected on this device.
    /// A changed server part must never inherit a previous edition’s facts.
    func savedQuality(for track: Track) -> AudioQuality? {
        guard let item = downloadsSnapshot?.byRecording[track.id],
              track.matchesRetainedOriginal(item.track, bytes: item.bytes) else { return nil }
        return item.storedAudioQuality
    }

    func sourceQuality(for track: Track) -> AudioQuality? {
        guard canUseSelectedLibrary else { return nil }
        if isUsingDeviceLibrary { return localRecord(for: track)?.sourceFormat }
        if let current = playback.currentEntry, current.track == track, let ref = current.listeningReference,
           canControl(current) { return personalQueue?.bindings[ref]?.quality }
        return track.id.account == accountID ? track.parts.first?.quality : nil
    }

    /// Defaults retain production authorities; isolated fixtures pass every external dependency.
    init(preferences suppliedPreferences: UserDefaults? = nil, plex: PlexClient = PlexClient(),
         storageRoot: URL? = nil, libraryStore suppliedStore: LibraryStore? = nil,
         audioSessionAdmission: (@MainActor () -> Bool)? = nil,
         originalAcquisition: OriginalAcquisition? = nil) {
        #if DEBUG
        let study = ProcessInfo.processInfo.arguments.contains("--design-study")
        #else
        let study = false
        #endif
        let defaults = suppliedPreferences ?? (study ? (UserDefaults(suiteName: "dev.revamped.design-study") ?? .standard) : .standard)
        preferences = defaults
        playback = PlaybackController(spatialPreferences: defaults)
        self.plex = plex
        self.audioSessionAdmission = audioSessionAdmission
        self.originalAcquisition = originalAcquisition ?? { store, track, part, request, retention, progress in
            try await store.downloadOriginal(track: track, part: part, request: request,
                retentionID: retention, progress: progress)
        }
        visualizerPreferences = PrismVisualizerPreferences(defaults: preferences)
        var libraryStore = suppliedStore
        do {
            let root: URL
            if let storageRoot {
                root = storageRoot
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            } else {
                root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appending(path: study ? "RevAMPed-DesignStudy" : "RevAMPed", directoryHint: .isDirectory)
            }
            if libraryStore == nil { libraryStore = try LibraryStore(root: root.appending(path: "Library", directoryHint: .isDirectory)) }
            artwork = ArtworkStore(root: root.appending(path: "Artwork", directoryHint: .isDirectory))
            do {
                lyricsStore = try LyricsStore(root: root.appending(path: "Lyrics", directoryHint: .isDirectory))
            } catch {
                // A lyrics-store failure does not disable the independent music library.
                self.error = "Lyrics storage could not be opened. Existing lyrics files have been preserved."
            }
            equalizerProfileURL = root.appending(path: "equalizer-profiles.json")
        } catch {
            self.storageFailure = "Local storage could not be opened. Playback and downloads are unavailable until you restart the app."
        }
        store = libraryStore
        collection = LocalCollectionModel(store: libraryStore, listeningHistory: listeningHistory)
        deviceCollection = DeviceCollectionModel(store: libraryStore)
        appearance = preferences.string(forKey: "appearance") ?? "system"
        findLyricsAutomatically = preferences.bool(forKey: "lyrics.automatic.enabled")
        playback.listeningObserver = { [weak self] observation in
            self?.listeningHistory.receive(observation)
        }
    }

    isolated deinit {
        authenticationTask?.cancel(); profileTask?.cancel(); musicImportTask?.cancel(); embeddedLyricsTask?.cancel()
        lyricsProvider.retire()
        downloadTask?.cancel()
        downloadCancellation?.cancel(); downloadLifetimeTask?.cancel()
        playback.clear(); systemPlayback?.stop()
        // Captured queue destinations continue saving; they own no playback or UI state.
    }

    /// Explicit selection is the only path that may create the device registry.
    func selectDeviceLibrary(onOpen: @MainActor () -> Void = {}) async {
        guard !isDesignStudy, !isLoadingDeviceLibrary else { return }
        guard let store else {
            musicImportError = "Music storage on this device is unavailable. Existing originals have been preserved."
            return
        }
        if isUsingDeviceLibrary, canUseSelectedLibrary { onOpen(); return }
        let departingSave = resetSelectedMusicContext()
        let context = epoch
        restored = true
        isLoadingDeviceLibrary = true
        defer {
            if context == epoch {
                isLoadingDeviceLibrary = false
                synchronizeLyrics()
                IntegrationBridge.shared.notifyLibraryChanged()
            }
        }
        guard context == epoch, !Task.isCancelled else { return }
        await profileCancellationTask?.value
        guard context == epoch, !Task.isCancelled else { return }
        await authenticationCancellationTask?.value
        guard context == epoch, !Task.isCancelled else { return }
        await musicCancellationTask?.value
        guard context == epoch, !Task.isCancelled else { return }
        await departingSave?.value
        guard context == epoch, !Task.isCancelled else { return }
        do {
            let library = try await store.deviceLibrary()
            guard context == epoch, !Task.isCancelled else { return }
            try await loadDeviceLibrary(library, context: context, restoreQueue: true)
            guard context == epoch, !Task.isCancelled else { return }
            preferences.set(library.rawValue.uuidString, forKey: "selectedDeviceLibraryID")
            onOpen()
        } catch {
            if context == epoch { musicImportError = safeMessage(error) }
        }
    }

    func importMusic(_ urls: [URL]) async {
        guard canImportMusic, let library = deviceLibraryID, let store else { return }
        let context = epoch, operation = UUID(), batchID = UUID()
        musicCatalogGeneration = UUID()
        musicImportOperation = operation; musicImportBatchID = batchID
        acceptsMusicImportProgress = true
        isImportingMusic = true; isCancellingMusicImport = false
        musicImportProgress = nil; musicImportBatch = nil; musicImportError = nil
        let task = Task { [weak self] in
            try Task.checkCancellation()
            return try await store.importLocalMusic(urls, into: library, batchID: batchID) { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self, self.matchesImport(context: context, operation: operation, batchID: batchID),
                          self.acceptsMusicImportProgress, progress.batchID == batchID,
                          !self.isCancellingMusicImport, progress.totalItems == urls.count,
                          progress.completedItems >= 0, progress.completedItems < progress.totalItems,
                          progress.bytesCopied >= 0 else { return }
                    if let previous = self.musicImportProgress {
                        guard progress.completedItems >= previous.completedItems else { return }
                        if progress.completedItems == previous.completedItems {
                            guard progress.itemID == previous.itemID, progress.bytesCopied >= previous.bytesCopied else { return }
                        }
                    }
                    let completed = self.musicImportProgress?.completedItems ?? 0
                    self.musicImportProgress = progress
                    if progress.completedItems > completed {
                        await self.refreshDeviceCatalog(library, context: context, operation: operation, batchID: batchID)
                    }
                }
            }
        }
        musicImportTask = task
        defer {
            if matchesImport(context: context, operation: operation, batchID: batchID) {
                musicImportTask = nil; musicImportOperation = nil; musicImportBatchID = nil
                acceptsMusicImportProgress = false
                isImportingMusic = false; isCancellingMusicImport = false
            }
        }
        do {
            let batch = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard matchesImport(context: context, operation: operation, batchID: batchID) else { return }
            acceptsMusicImportProgress = false
            musicCatalogGeneration = UUID()
            musicImportBatch = batch
        } catch {
            guard matchesImport(context: context, operation: operation, batchID: batchID) else { return }
            acceptsMusicImportProgress = false
            musicCatalogGeneration = UUID()
            musicImportError = safeMessage(error)
            let batches = await store.localMusicImportBatches(in: library)
            guard matchesImport(context: context, operation: operation, batchID: batchID) else { return }
            musicImportBatch = batches.first { $0.id == batchID }
            if musicImportBatch?.state == .running {
                musicImportError = "The unfinished import could not be finalized. Try adding music again after storage recovers; completed originals are preserved."
            }
        }
        guard matchesImport(context: context, operation: operation, batchID: batchID) else { return }
        await refreshDeviceCatalog(library, context: context, operation: operation, batchID: batchID)
    }

    func cancelMusicImport() {
        guard isImportingMusic, !isCancellingMusicImport, let batchID = musicImportBatchID, let store else { return }
        isCancellingMusicImport = true
        acceptsMusicImportProgress = false
        musicCatalogGeneration = UUID()
        musicImportTask?.cancel()
        let context = epoch, operation = musicImportOperation
        musicCancellationTask = Task { [weak self] in
            do { try await store.cancelLocalMusicImport(batchID) }
            catch {
                guard let self, context == self.epoch, operation == self.musicImportOperation,
                      self.musicImportBatchID == batchID else { return }
                self.musicImportError = self.safeMessage(error)
            }
        }
    }

    private func matchesImport(context: UUID, operation: UUID, batchID: UUID) -> Bool {
        context == epoch && musicImportOperation == operation && musicImportBatchID == batchID && isImportingMusic
    }

    private func refreshDeviceCatalog(_ library: DeviceLibraryID, context: UUID,
                                      operation: UUID? = nil, batchID: UUID? = nil) async {
        guard let store, context == epoch, deviceLibraryID == library else { return }
        let generation = UUID()
        musicCatalogGeneration = generation
        let records = await store.localMusic(in: library)
        // A cancelled import still publishes its genuinely committed partial catalog.
        guard context == epoch, deviceLibraryID == library, musicCatalogGeneration == generation else { return }
        if let operation, let batchID, !matchesImport(context: context, operation: operation, batchID: batchID) { return }
        // An import can be cancelled after a file has committed. Its final
        // refresh still reads that committed snapshot. The next generation
        // explicitly cancels any older projection, even during tag grouping.
        let build = Task { try await DeviceMusicProjection.prepare(library: library, records: records) }
        deviceProjectionTask = build
        defer { if musicCatalogGeneration == generation { deviceProjectionTask = nil } }
        let result = await build.result
        guard context == epoch, deviceLibraryID == library, musicCatalogGeneration == generation else { return }
        if let operation, let batchID, !matchesImport(context: context, operation: operation, batchID: batchID) { return }
        guard case .success(let projection) = result else {
            deviceRegistryValidated = false
            publishLocalMusic(nil)
            musicImportError = safeMessage(LocalMusicImportError.invalidLibrary)
            return
        }
        publishLocalMusic(projection)
        await deviceCollection.activate(library: library, records: records)
        guard context == epoch, deviceLibraryID == library, musicCatalogGeneration == generation else { return }
        if let operation, let batchID, !matchesImport(context: context, operation: operation, batchID: batchID) { return }
        IntegrationBridge.shared.notifyLibraryChanged()
    }

    private func publishLocalMusic(_ projection: DeviceMusicProjection?) {
        deviceMusicProjection = projection
        tracks = projection?.tracks ?? []
        synchronizeLyrics()
    }

    private func loadDeviceLibrary(_ library: DeviceLibraryID, context: UUID, restoreQueue: Bool) async throws {
        guard let store, context == epoch, !Task.isCancelled else { throw CancellationError() }
        retireFavourites()
        let previousRestoring = restoringQueue
        if restoreQueue { restoringQueue = true }
        defer { if context == epoch { restoringQueue = previousRestoring } }
        let valid = await store.validateDeviceLibrary(library)
        guard context == epoch, !Task.isCancelled else { throw CancellationError() }
        guard valid else { throw LocalMusicImportError.invalidLibrary }
        let generation = UUID()
        musicCatalogGeneration = generation
        deviceLibraryID = library; deviceRegistryValidated = false
        let records = await store.localMusic(in: library)
        guard context == epoch, !Task.isCancelled, deviceLibraryID == library,
              musicCatalogGeneration == generation else { throw CancellationError() }
        let projection = try await DeviceMusicProjection.prepare(library: library, records: records)
        guard context == epoch, !Task.isCancelled, deviceLibraryID == library,
              musicCatalogGeneration == generation else { throw CancellationError() }
        deviceRegistryValidated = true
        publishLocalMusic(projection)
        await deviceCollection.activate(library: library, records: records)
        guard context == epoch, !Task.isCancelled, deviceLibraryID == library else { throw CancellationError() }
        visualizerPreferences.switchScope(PrismVisualizerPreferences.deviceScopeID(libraryID: library.rawValue))
        if restoreQueue {
            await persistenceTask?.value
            guard context == epoch, !Task.isCancelled else { throw CancellationError() }
            let storedSnapshot = await store.localMusicQueue(in: library)
            guard context == epoch, !Task.isCancelled, deviceLibraryID == library else { throw CancellationError() }
            let pending = pendingQueueWrites[.device(library)]?.snapshot
            let snapshot = pending ?? storedSnapshot
            retireMusicCommands()
            playback.restore(entries: snapshot, acquisitionResolver: sourceResolver(context: context))
            lastSavedQueue = pending == nil ? snapshot : nil
            if pending != nil { error = "Your latest queue changes are preserved in the app but still need to be saved on this device." }
            synchronizeLyrics()
        }
        let batches = await store.localMusicImportBatches(in: library)
        guard context == epoch, !Task.isCancelled, deviceLibraryID == library else { throw CancellationError() }
        musicImportBatch = batches.first
        activateDeviceFavourites(library: library, presentation: context)
        status = records.isEmpty ? "On This Device is ready. Add music from Files to begin." : "Imported originals are ready on this device."
        IntegrationBridge.shared.notifyLibraryChanged()
    }

    /// Captures the departing queue before clearing privacy-sensitive presentation state.
    @discardableResult
    private func resetSelectedMusicContext(retainingVerifiedProfile: Bool = false) -> Task<Void, Never>? {
        retireMusicCommands()
        systemPlaybackSessionID = UUID()
        // The writer distinguishes a new blank scope from an explicit clear,
        // including a failed clear that must be retried before retirement.
        let departingSave = enqueueQueueSave()
        retireFavourites()
        epoch = UUID(); profileGeneration = UUID(); paletteGeneration = UUID(); sourceGeneration = UUID()
        musicCatalogGeneration = UUID()
        collection.deactivate()
        deviceCollection.deactivate()
        authenticationTask?.cancel(); authenticationTask = nil
        if !retainingVerifiedProfile {
            homeRequestID = UUID()
            profileTask?.cancel(); profileTask = nil
            let hasPlexAuthorization = authorizationAccountID != nil
            let priorProfileCancellation = profileCancellationTask
            let downloadRetirement = downloadRetirementTask
            profileCancellationTask = Task {
                await downloadRetirement?.value
                await priorProfileCancellation?.value
                await plex.cancelHomeSelection()
                if hasPlexAuthorization { try? await plex.requireHomeProfileSelection() }
            }
        }
        cancelPendingAuthentication()
        cancelPendingMusicImport()
        embeddedLyricsTask?.cancel(); embeddedLyricsTask = nil; lyricsProducerID = UUID()
        lyricsProducerCapture = nil; completedLyricsReceipt = nil
        lyricsWorkID = nil; lyricsEmbeddedAttempted = false; lyricsDiscoveryPhase = .waitingForSaved
        lyricsProvider.retire()
        // epoch's setter already captured the entire retiring lifetime before hiding it.
        visualizerPreferences.switchScope(nil); lyrics.activate(nil, store: nil)
        restoringQueue = true; playback.clear(); restoringQueue = false
        releaseDetachedPlaybackLease()
        systemPlayback?.stop(); systemPlayback = nil
        accountID = nil; selectedProfileName = nil; requiresProfileSelection = false
        homeMembers = []; profileError = nil; isLoadingProfiles = false; isUnlockingProfile = false
        servers = []; libraries = []; selectedServer = nil; selectedLibrary = nil
        tracks = []; offlineTracks = []; playlists = []; downloadedBytes = 0
        deviceLibraryID = nil; deviceRegistryValidated = false; publishLocalMusic(nil)
        musicImportBatch = nil; musicImportProgress = nil; musicImportError = nil
        lastSavedQueue = nil; ambientPalette = nil; pinCode = nil; authURL = nil
        isLoading = false
        isLoadingDeviceLibrary = false; status = nil; error = nil
        IntegrationBridge.shared.notifyLibraryChanged()
        return departingSave
    }

    private func cancelPendingMusicImport() {
        let task = musicImportTask, batch = musicImportBatchID, libraryStore = store
        task?.cancel()
        musicImportTask = nil; musicImportOperation = nil; musicImportBatchID = nil
        acceptsMusicImportProgress = false
        isImportingMusic = false; isCancellingMusicImport = false
        let previous = musicCancellationTask
        musicCancellationTask = Task {
            await previous?.value
            if let batch, let libraryStore { try? await libraryStore.cancelLocalMusicImport(batch) }
            _ = try? await task?.value
        }
    }

    private func cancelPendingAuthentication() {
        connectionAttempt = UUID()
        signInTicket = nil
        isConnecting = false
        authenticationTask?.cancel(); authenticationTask = nil
        let previous = authenticationCancellationTask, client = plex, downloadRetirement = downloadRetirementTask
        authenticationCancellationTask = Task {
            await downloadRetirement?.value
            await previous?.value
            await client.cancelSignIn()
        }
    }

    func restore() async {
        if let restoreTask { await restoreTask.value; return }
        guard !restored else { return }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.restoreState()
        }
        restoreTask = task
        await task.value
        restoreTask = nil
    }

    private func restoreState() async {
        guard !restored else { return }
        let restoringEpoch = epoch
        let favouriteGeneration = profileGeneration
        var profileContext = plexProfileContext()
        let request = UUID()
        libraryRestoration = (restoringEpoch, request)
        restoringQueue = true
        defer {
            if libraryRestoration?.request == request {
                if restoringEpoch == epoch { restoringQueue = false }
                libraryRestoration = nil
            }
        }
        if !playback.equalizerProfiles.isLoaded, let equalizerProfileURL {
            do {
                let legacy = preferences.data(forKey: "equalizer").flatMap { try? JSONDecoder().decode(EqualizerSettings.self, from: $0) }
                try await playback.equalizerProfiles.load(from: equalizerProfileURL, migrating: legacy)
                preferences.removeObject(forKey: "equalizer")
            } catch {
                self.error = "Saved equalizer settings could not be opened. Your existing settings file has been preserved."
            }
        }
        guard restoringEpoch == epoch, !Task.isCancelled else { return }
        #if DEBUG
        if isDesignStudy { await loadDesignStudy(); return }
        if isSignedOutStudy { restored = true; return }
        #endif
        if preferences.bool(forKey: "logoutPending") {
            isDisconnecting = true
            defer { isDisconnecting = false }
            authorizationAccountID = nil
            do {
                try await plex.signOut()
                guard restoringEpoch == epoch, !Task.isCancelled else { return }
                preferences.set(false, forKey: "logoutPending")
            } catch {
                guard restoringEpoch == epoch, !Task.isCancelled else { return }
                connectionError = Self.pendingRemovalMessage
                self.error = connectionError
            }
        }
        if let savedID = preferences.string(forKey: "selectedDeviceLibraryID") {
            guard let uuid = UUID(uuidString: savedID), let store else {
                musicImportError = "The selected device library could not be opened. Choose On This Device to recover; existing originals are preserved."
                restored = true
                return
            }
            let library = DeviceLibraryID(rawValue: uuid)
            let registered = await store.savedDeviceLibraryID()
            guard restoringEpoch == epoch, !Task.isCancelled else { return }
            guard registered == library else {
                musicImportError = "The selected device library is unavailable. Choose On This Device to recover; existing originals are preserved."
                restored = true
                return
            }
            isLoadingDeviceLibrary = true
            defer {
                if restoringEpoch == epoch {
                    isLoadingDeviceLibrary = false
                    synchronizeLyrics()
                    IntegrationBridge.shared.notifyLibraryChanged()
                }
            }
            do {
                try await loadDeviceLibrary(library, context: restoringEpoch, restoreQueue: true)
                guard restoringEpoch == epoch, !Task.isCancelled else { return }
                // Pending removal is independent of device access and blocks bootstrap reuse.
                if !preferences.bool(forKey: "logoutPending") {
                    let bootstrap = try? await plex.restoredAuthorizationAccountID()
                    guard restoringEpoch == epoch, !Task.isCancelled,
                          !preferences.bool(forKey: "logoutPending") else { return }
                    authorizationAccountID = bootstrap
                }
                restored = true
            } catch {
                if restoringEpoch == epoch { musicImportError = safeMessage(error); restored = true }
            }
            return
        }
        guard !preferences.bool(forKey: "logoutPending") else { restored = true; return }
        do {
            let authorization = try await plex.restoredAuthorizationAccountID()
            guard restoringEpoch == epoch else { return }
            authorizationAccountID = authorization
            profileContext = plexProfileContext()
            let isLocked = try await plex.homeSelectionRequired()
            guard restoringEpoch == epoch, !Task.isCancelled else { return }
            let activeProfile = await plex.activeProfileSession()
            guard restoringEpoch == epoch else { return }
            if authorization != nil && (isLocked || activeProfile == nil) {
                // This Plex Home app also migrates sessions linked before profile selection existed.
                // A retained browser authorization never proves the protected profile was unlocked.
                restored = true
                await beginHomeProfileSelection()
                return
            }
            let restoredAccount = try await plex.restoredAccountID()
            guard restoringEpoch == epoch else { return }
            accountID = restoredAccount
            profileContext = plexProfileContext()
            guard let accountID else { restored = true; return }
            if let activeProfile {
                activatePlexFavourites(profile: activeProfile, presentation: restoringEpoch,
                                       generation: favouriteGeneration)
            }
            activateVisualizerPreferences(for: activeProfile)
            if !needsLibraryChoice, let data = preferences.data(forKey: "selection.\(accountID)") ?? preferences.data(forKey: "selection"),
               let selection = try? JSONDecoder().decode(SavedSelection.self, from: data), selection.account == accountID {
                selectedServer = selection.server; selectedLibrary = selection.library
                if let store {
                    let savedTracks = await store.catalog(account: accountID, server: selection.server.id, library: selection.library.id)
                    guard restoringEpoch == epoch else { return }
                    tracks = savedTracks
                    let savedPlaylists = await store.remotePlaylists(account: accountID, server: selection.server.id, library: selection.library.id)
                    guard restoringEpoch == epoch else { return }
                    playlists = savedPlaylists
                }
            }
            await reloadOffline()
            guard restoringEpoch == epoch else { return }
            if let store, !needsLibraryChoice {
                await persistenceTask?.value
                guard restoringEpoch == epoch, !Task.isCancelled else { return }
                let storedSnapshot = await store.queue(account: accountID)
                guard restoringEpoch == epoch else { return }
                let pending = pendingQueueWrites[.plex(accountID)]?.snapshot
                let snapshot = pending ?? storedSnapshot
                retireMusicCommands()
                playback.restore(entries: snapshot, acquisitionResolver: sourceResolver(context: restoringEpoch))
                releaseDetachedPlaybackLease()
                lastSavedQueue = pending == nil ? snapshot : nil
                if pending != nil { error = "Your latest queue changes are preserved in the app but still need to be saved on this device." }
                synchronizeLyrics()
            }
            await collection.activate(account: accountID, tracks: tracks + offlineTracks)
            guard restoringEpoch == epoch else { return }
            IntegrationBridge.shared.notifyLibraryChanged()
            status = "Saved music is ready. Refresh to connect to your server."
            restored = true
        } catch {
            if recoverLockedHomeProfile(error, context: profileContext) { return }
            if restoringEpoch == epoch {
                connectionError = safeMessage(error)
                self.error = connectionError
            }
        }
    }

    func signIn(from window: UUID = UUID()) async {
        guard !isDesignStudy else { return }
        guard !isSignedOutStudy else {
            connectionError = "Connections are disabled in this study. You can still explore music on this device."
            return
        }
        guard !isDisconnecting, !isConnecting, !isLoadingDeviceLibrary, admitPlexContextChange() else { return }
        if isUsingDeviceLibrary, authorizationAccountID != nil { await beginHomeProfileSelection(); return }
        guard authenticationTask == nil, authorizationAccountID == nil, accountID == nil, !isLoading else { return }
        connectionError = nil
        isConnecting = true
        let attempt = UUID()
        connectionAttempt = attempt
        signInTicket = PlexSignInTicket(window: window, attempt: attempt)
        let presentation = epoch
        func stillCurrent() -> Bool { connectionAttempt == attempt && presentation == epoch }
        defer {
            if stillCurrent(), authenticationTask == nil {
                isConnecting = false
                signInTicket = nil
            }
        }
        do {
            await authenticationCancellationTask?.value
            guard stillCurrent(), !Task.isCancelled else { return }
            let pin = try await plex.beginSignIn()
            guard stillCurrent() else { return }
            guard !Task.isCancelled else { cancelSignIn(); return }
            pinCode = pin.code
            authURL = pin.browserURL
            authenticationTask = Task { [weak self] in
                guard let self else { return }
                defer {
                    if self.connectionAttempt == attempt {
                        self.authenticationTask = nil
                        self.pinCode = nil
                        self.authURL = nil
                        self.signInTicket = nil
                        self.isConnecting = false
                    }
                }
                do {
                    while Date() < pin.expiresAt {
                        try Task.checkCancellation()
                        if let account = try await self.plex.pollSignIn(pin) {
                            guard self.connectionAttempt == attempt, presentation == self.epoch, !Task.isCancelled else { return }
                            self.authorizationAccountID = account
                            self.authenticationTask = nil
                            self.pinCode = nil
                            self.authURL = nil
                            self.signInTicket = nil
                            self.isConnecting = false
                            await self.beginHomeProfileSelection()
                            return
                        }
                        try await Task.sleep(for: .seconds(2))
                    }
                    guard self.connectionAttempt == attempt, presentation == self.epoch, !Task.isCancelled else { return }
                    self.connectionError = "This sign-in request expired. Connect to Plex again."
                } catch is CancellationError { }
                catch {
                    if self.connectionAttempt == attempt, presentation == self.epoch {
                        self.connectionError = self.safeMessage(error)
                    }
                }
            }
        } catch is CancellationError { }
        catch {
            guard stillCurrent() else { return }
            connectionError = safeMessage(error)
        }
    }

    func cancelSignIn(_ ticket: PlexSignInTicket, in window: UUID) {
        guard ticket.belongs(to: window, current: signInTicket) else { return }
        cancelSignIn()
    }

    func cancelSignIn() {
        guard authenticationTask != nil || pinCode != nil || isConnecting else { return }
        cancelPendingAuthentication()
        pinCode = nil
        authURL = nil
        connectionError = nil
    }

    /// Stops and hides the previous person's state before displaying another profile.
    func beginHomeProfileSelection() async {
        guard !isDesignStudy, !isSignedOutStudy, !isDisconnecting, !isUnlockingProfile, !isLoadingProfiles,
              admitPlexContextChange(), authorizationAccountID != nil else { return }
        let transition = startHomeProfileSelection()
        await finishHomeProfileSelection(generation: transition.generation, departingSave: transition.departingSave)
    }

    private func startHomeProfileSelection() -> (generation: UUID, departingSave: Task<Void, Never>?) {
        // Local music remains playable while Plex verifies a different authority.
        // Only a successful verification can replace it. A previous Plex person,
        // in contrast, must be fully retired before exposing a new chooser.
        let departingSave = isUsingDeviceLibrary ? nil : resetSelectedMusicContext()
        if !isUsingDeviceLibrary { preferences.removeObject(forKey: "selectedDeviceLibraryID") }
        homeRequestID = UUID()
        requiresProfileSelection = true
        homeMembers = []
        profileError = nil
        connectionError = nil
        isUnlockingProfile = false
        isLoadingProfiles = false
        IntegrationBridge.shared.notifyLibraryChanged()
        return (homeRequestID, departingSave)
    }

    private func finishHomeProfileSelection(generation: UUID, departingSave: Task<Void, Never>?) async {
        guard generation == homeRequestID, !Task.isCancelled else { return }
        await departingSave?.value
        guard generation == homeRequestID, !Task.isCancelled else { return }
        await musicCancellationTask?.value
        guard generation == homeRequestID, !Task.isCancelled else { return }
        await authenticationCancellationTask?.value
        guard generation == homeRequestID, !Task.isCancelled else { return }
        do {
            await profileCancellationTask?.value
            guard generation == homeRequestID, !Task.isCancelled else { return }
            try await plex.requireHomeProfileSelection()
            guard generation == homeRequestID, !Task.isCancelled else { return }
            await reloadHomeMembers()
        } catch {
            if generation == homeRequestID { profileError = safeMessage(error) }
        }
    }

    private func plexProfileContext() -> PlexProfileContext {
        PlexProfileContext(generation: profileGeneration, authorizationAccountID: authorizationAccountID, accountID: accountID)
    }

    /// Client revocation applies to a person, even when an older library request reports it.
    /// The typed Client error already means its selected Home authorization is locked.
    @discardableResult
    private func recoverLockedHomeProfile(_ error: any Error, context: PlexProfileContext) -> Bool {
        guard let error = error as? PlexError, case .homeProfileSelectionRequired = error,
              context.generation == profileGeneration,
              context.authorizationAccountID == authorizationAccountID,
              context.accountID == accountID, authorizationAccountID != nil,
              !isUsingDeviceLibrary, !requiresProfileSelection else { return false }
        let transition = startHomeProfileSelection()
        // Reset cancels the failing profileTask. Its directory continuation must own a fresh task.
        profileTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.homeRequestID == transition.generation { self.profileTask = nil } }
            await self.finishHomeProfileSelection(generation: transition.generation, departingSave: transition.departingSave)
        }
        return true
    }

    func reloadHomeMembers() async {
        guard requiresProfileSelection, authorizationAccountID != nil, !isLoadingProfiles, !isUnlockingProfile else { return }
        let generation = homeRequestID
        isLoadingProfiles = true; profileError = nil
        defer { if generation == homeRequestID { isLoadingProfiles = false } }
        do {
            let members = try await plex.homeMembers()
            guard generation == homeRequestID else { return }
            homeMembers = members
        } catch {
            if generation == homeRequestID { profileError = safeMessage(error) }
        }
    }

    func unlockHomeProfile(_ member: PlexHomeMember, pin: String?) async {
        guard requiresProfileSelection, homeMembers.contains(where: { $0.id == member.id }), !isUnlockingProfile, !isLoadingProfiles else { return }
        let request = UUID()
        homeRequestID = request
        if !isUsingDeviceLibrary { profileGeneration = UUID() }
        isUnlockingProfile = true
        profileError = nil
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.homeRequestID == request {
                    self.isUnlockingProfile = false
                    self.profileTask = nil
                }
            }
            do {
                await self.profileCancellationTask?.value
                guard self.homeRequestID == request, !Task.isCancelled else { return }
                let session = try await self.plex.selectHomeMember(id: member.id, pin: pin)
                guard self.homeRequestID == request, !Task.isCancelled,
                      session.authorizationAccountID == self.authorizationAccountID else { return }
                if self.isUsingDeviceLibrary {
                    // The verified session already belongs to this request. Retire only
                    // device playback and persistence, never lock the new session again.
                    _ = self.resetSelectedMusicContext(retainingVerifiedProfile: true)
                    self.preferences.removeObject(forKey: "selectedDeviceLibraryID")
                }
                self.accountID = session.profileID
                self.selectedProfileName = session.displayName
                self.requiresProfileSelection = false
                self.homeMembers = []
                self.activatePlexFavourites(profile: session, presentation: self.epoch,
                                            generation: self.profileGeneration)
                self.activateVisualizerPreferences(for: session)
                self.restored = false
                await self.restoreState()
                guard self.homeRequestID == request, self.accountID == session.profileID else { return }
                await self.refresh()
            } catch is CancellationError { }
            catch {
                if self.homeRequestID == request { self.profileError = self.safeMessage(error) }
            }
        }
        profileTask = task
        await task.value
    }

    func cancelProfileUnlock() {
        guard requiresProfileSelection else { return }
        homeRequestID = UUID()
        let mustLock = authorizationAccountID != nil
        if isUsingDeviceLibrary {
            requiresProfileSelection = false
            homeMembers = []
            profileError = nil
        } else {
            retireFavourites()
            retireDownloadLifetime(hidePresentation: true)
            profileGeneration = UUID()
        }
        profileTask?.cancel()
        profileTask = nil
        isUnlockingProfile = false
        isLoadingProfiles = false
        let previous = profileCancellationTask, client = plex, downloadRetirement = downloadRetirementTask
        profileCancellationTask = Task {
            await downloadRetirement?.value
            await previous?.value
            await client.cancelHomeSelection()
            // The Client may have committed while the MainActor has not published that person.
            if mustLock { try? await client.requireHomeProfileSelection() }
        }
    }

    // Server and section identifiers are a pair. The same numeric section
    // can appear on different servers, even for the same Plex person.
    private enum CatalogueFailure: Equatable {
        case music
        case playlists
    }
    private var catalogueFailure: CatalogueFailure?

    /// A rendered button can only request the exact page it represented.
    /// A retry, a new first page or a different visit retires that button.
    struct MusicPageAction: Equatable, Sendable {
        enum Problem: Equatable, Sendable { case request, save, changed, refresh, reopen }
        static let reopenMessage = "The last save couldn’t be confirmed. Close and reopen RevAMPed to continue."
        private let id = UUID()
        let problem: Problem?
        fileprivate init(_ problem: Problem? = nil) { self.problem = problem }
        var needsRefresh: Bool { problem == .changed || problem == .refresh }
    }

    private struct PendingMusicPage {
        let scan: TrackCatalogRefresh?
        var action = MusicPageAction()
    }
    private var pendingMusicPage: PendingMusicPage?
    var musicPageAction: MusicPageAction? { pendingMusicPage?.action }
    var hasMoreTracks: Bool { pendingMusicPage?.scan?.nextOffset != nil }
    var musicNeedsReopen: Bool { musicPageAction?.problem == .reopen }
    // The confirmed cache remains intact. Every playlist entry point must
    // withdraw its actions together while the local manifest is uncertain.
    var libraryPlaylistChoices: [MusicPlaylist] {
        guard canUseSelectedLibrary, !isUsingDeviceLibrary, !musicNeedsReopen else { return [] }
        return playlists
    }

    private func publishSongs(_ scan: TrackCatalogRefresh) {
        tracks = scan.tracks
        pendingMusicPage = scan.nextOffset == nil ? nil : PendingMusicPage(scan: scan)
    }

    /// A failed replacement can still have changed the manifest. Both saves
    /// use the same file. Discard the cursor until the store has reopened.
    private func requiresCatalogReopen(_ store: LibraryStore, epoch token: UUID) async -> Bool {
        guard await store.manifestRequiresReopen else { return false }
        if token == epoch, self.store === store, canUseSelectedLibrary, !musicNeedsReopen {
            var withdrewChoices = !libraryPlaylistChoices.isEmpty
            pendingMusicPage = PendingMusicPage(scan: nil, action: MusicPageAction(.reopen))
            // The same manifest backs songs, jobs and saved playlists. Retire
            // both reads together, including results still on their way back.
            if let context = downloadsContext {
                withdrewChoices = withdrewChoices || downloadsSnapshot != nil || downloadedPlaylists?.snapshots.isEmpty == false
                downloadsReadID = UUID()
                downloadedPlaylistsReadID = UUID()
                storedDownloadsSnapshot = nil
                offlineTracks = []
                downloadedBytes = 0
                storedDownloadedPlaylists = .init(context: context, readID: downloadedPlaylistsReadID,
                    snapshots: [], isRefreshing: false, error: MusicPageAction.reopenMessage,
                    hasConfirmedListing: false)
            }
            if withdrewChoices { IntegrationBridge.shared.notifyLibraryChanged() }
        }
        return true
    }

    /// Cancellation can stop acquisition. Once the store confirms the write,
    /// retire this cursor and publish it to the same visit, even if its tab closed.
    private func saveSongs(_ scan: TrackCatalogRefresh, store: LibraryStore, account: String,
                           server: String, library: String, epoch token: UUID,
                           action: MusicPageAction? = nil) async throws -> Bool {
        func isCurrent() -> Bool {
            epoch == token && self.store === store && accountID == account && canUseSelectedLibrary && !musicNeedsReopen
                && selectedServer?.id == server && selectedLibrary?.id == library
                && (action == nil || action == musicPageAction)
        }
        guard !Task.isCancelled, isCurrent() else { return false }
        do {
            try await store.saveCatalog(scan.tracks, account: account, server: server, library: library)
        } catch {
            guard await requiresCatalogReopen(store, epoch: token) else { throw error }
            return false
        }
        guard isCurrent() else { return false }
        publishSongs(scan)
        return true
    }

    var musicRefreshMessage: String? {
        guard !isLoading, !isUsingDeviceLibrary, canUseSelectedLibrary, selectedLibrary != nil else { return nil }
        if musicNeedsReopen { return MusicPageAction.reopenMessage }
        guard catalogueFailure == .music else { return nil }
        return tracks.isEmpty ? "Music couldn’t be loaded. Try refreshing your library."
            : "Music couldn’t be refreshed. Showing the last available songs."
    }

    var playlistRefreshMessage: String? {
        guard !isLoading, !isUsingDeviceLibrary, canUseSelectedLibrary, selectedLibrary != nil else { return nil }
        if musicNeedsReopen { return MusicPageAction.reopenMessage }
        guard catalogueFailure != nil else { return nil }
        return playlists.isEmpty ? "Playlists couldn’t be loaded. Try again."
            : "Playlists couldn’t be refreshed. Showing the last available playlists."
    }

    // Keep the last saved selection intact for recovery. A confirmed loss
    // of scope must survive relaunch without silently opening a replacement.
    private var needsLibraryChoice: Bool {
        guard let accountID else { return false }
        return preferences.bool(forKey: "reviewLibrary.\(accountID)")
    }

    private func leaveCurrentCatalogue() {
        enqueueQueueSave()
        retireFavourites(preservingPrincipal: true)
        epoch = UUID()
        collection.deactivate()
        activatePlexFavouriteSource()
        clearSelectedPlayback()
        selectedLibrary = nil
        tracks = []
        playlists = []
        catalogueFailure = nil
        connectionError = nil
        status = nil
        error = nil
    }

    private func requireLibraryChoice(server: PlexServer?, available: [MusicLibrary]) async {
        guard let accountID else { return }
        leaveCurrentCatalogue()
        selectedServer = server
        libraries = available
        preferences.set(true, forKey: "reviewLibrary.\(accountID)")
        isLoading = false
        connectionError = server == nil
            ? "The selected server is no longer listed. Refresh or choose another server."
            : "The selected music library is no longer listed. Refresh or choose another library."
        await reloadOffline()
    }

    private func shouldReportCatalogueFailure(_ failure: any Error, epoch token: UUID, profile: PlexProfileContext) -> Bool {
        // The client has already locked this person. A dismissed or cancelled
        // library request cannot keep that person's saved rows accessible.
        if failure as? PlexError == .homeProfileSelectionRequired {
            _ = recoverLockedHomeProfile(failure, context: profile)
            return false
        }
        return token == epoch && !musicNeedsReopen && !Task.isCancelled && !(failure is CancellationError)
            && failure as? MusicError != .cancelled
    }

    private func reportRefreshFailure(_ failure: any Error, epoch token: UUID, profile: PlexProfileContext) {
        guard shouldReportCatalogueFailure(failure, epoch: token, profile: profile) else { return }
        connectionError = safeMessage(failure)
        if selectedLibrary != nil, catalogueFailure == nil {
            catalogueFailure = .music
            pendingMusicPage?.action = MusicPageAction(.refresh)
        }
    }

    // A server or library changes the Downloads context even within one visit.
    // Restore the saved rows before a network request can stall or be cancelled.
    private func prepareSavedMusic(epoch token: UUID) async -> Bool {
        guard token == epoch, !Task.isCancelled, !musicNeedsReopen, let context = downloadsContext else { return false }
        if downloadsSnapshot == nil { await refreshDownloads(context: context) }
        guard context == downloadsContext, !Task.isCancelled, !musicNeedsReopen else { return false }
        if downloadedPlaylists?.isRefreshing != false || downloadedPlaylists?.error != nil {
            await refreshDownloadedPlaylists(context: context)
        }
        return context == downloadsContext && !Task.isCancelled && !musicNeedsReopen
    }

    func refresh() async {
        guard !isDesignStudy, !Task.isCancelled else { return }
        if let library = deviceLibraryID {
            guard canUseSelectedLibrary else { return }
            await refreshDeviceCatalog(library, context: epoch)
            return
        }
        guard canUseSelectedLibrary, !isLoading, !musicNeedsReopen else { return }
        let token = epoch
        let profileContext = plexProfileContext()
        isLoading = true; connectionError = nil; catalogueFailure = nil; error = nil
        defer { if token == epoch { isLoading = false } }
        do {
            guard await prepareSavedMusic(epoch: token) else { return }
            let discovered = try await plex.servers()
            guard token == epoch, !Task.isCancelled, !musicNeedsReopen else { return }
            servers = discovered
            status = discovered.isEmpty ? "No Plex music servers are available for this account." : nil
            let server: PlexServer
            if let selectedServer {
                guard let refreshed = discovered.first(where: { $0.id == selectedServer.id }) else {
                    await requireLibraryChoice(server: nil, available: [])
                    return
                }
                server = refreshed
            } else {
                guard !needsLibraryChoice, discovered.count == 1, let only = discovered.first else { return }
                server = only
            }
            selectedServer = server
            guard await prepareSavedMusic(epoch: token) else { return }
            let available = try await plex.libraries(server: server)
            guard token == epoch, !Task.isCancelled, !musicNeedsReopen else { return }
            libraries = available
            let library: MusicLibrary
            if let selectedLibrary {
                guard let refreshed = available.first(where: { $0.id == selectedLibrary.id }) else {
                    await requireLibraryChoice(server: server, available: available)
                    return
                }
                library = refreshed
            } else {
                guard !needsLibraryChoice, available.count == 1, let only = available.first else { return }
                library = only
            }
            selectedLibrary = library
            guard await prepareSavedMusic(epoch: token) else { return }
            try await fetchFirstPage(server: server, library: library, epoch: token)
        } catch {
            reportRefreshFailure(error, epoch: token, profile: profileContext)
        }
    }

    func chooseServer(_ requested: PlexServer) async {
        guard !isDesignStudy, !Task.isCancelled, !isUsingDeviceLibrary, canUseSelectedLibrary, !isLoading, !musicNeedsReopen,
              let server = servers.first(where: { $0.id == requested.id }) else { return }
        leaveCurrentCatalogue()
        let token = epoch, profile = plexProfileContext()
        if let accountID { preferences.set(true, forKey: "reviewLibrary.\(accountID)") }
        selectedServer = server; libraries = []; isLoading = true
        defer { if token == epoch { isLoading = false } }
        do {
            guard await prepareSavedMusic(epoch: token) else { return }
            let fetched = try await plex.libraries(server: server)
            guard token == epoch, !Task.isCancelled, !musicNeedsReopen else { return }
            libraries = fetched
            if fetched.count == 1, let library = fetched.first {
                selectedLibrary = library
                guard await prepareSavedMusic(epoch: token) else { return }
                try await fetchFirstPage(server: server, library: library, epoch: token)
            }
        } catch {
            reportRefreshFailure(error, epoch: token, profile: profile)
        }
    }

    func chooseLibrary(_ requested: MusicLibrary) async {
        guard !isDesignStudy, !Task.isCancelled, !isUsingDeviceLibrary, canUseSelectedLibrary, !isLoading, !musicNeedsReopen,
              let library = libraries.first(where: { $0.id == requested.id }), let selectedServer else { return }
        leaveCurrentCatalogue()
        let token = epoch, profile = plexProfileContext()
        if let accountID { preferences.set(true, forKey: "reviewLibrary.\(accountID)") }
        selectedLibrary = library; isLoading = true
        defer { if token == epoch { isLoading = false } }
        do {
            guard await prepareSavedMusic(epoch: token) else { return }
            try await fetchFirstPage(server: selectedServer, library: library, epoch: token)
        } catch {
            reportRefreshFailure(error, epoch: token, profile: profile)
        }
    }

    private func fetchFirstPage(server: PlexServer, library: MusicLibrary, epoch token: UUID) async throws {
        guard let accountID, let store else { return }
        let page = try await plex.tracks(server: server, library: library, start: 0, count: 200)
        guard token == epoch, !Task.isCancelled, !musicNeedsReopen, selectedServer?.id == server.id,
              selectedLibrary?.id == library.id, self.accountID == accountID else { return }
        var scan = TrackCatalogRefresh(account: accountID, server: server.id, library: library.id, cached: tracks)
        try scan.append(page, at: 0)
        let saved = try JSONEncoder().encode(SavedSelection(account: accountID, server: server, library: library))
        guard try await saveSongs(scan, store: store, account: accountID, server: server.id,
                                  library: library.id, epoch: token) else { return }
        preferences.set(saved, forKey: "selection.\(accountID)")
        preferences.removeObject(forKey: "reviewLibrary.\(accountID)")
        // New songs remain usable even if the separate playlist request fails.
        await collection.activate(account: accountID, tracks: tracks + offlineTracks)
        guard token == epoch, !musicNeedsReopen else { return }
        IntegrationBridge.shared.notifyLibraryChanged()
        guard !Task.isCancelled else { return }
        do {
            let fetchedPlaylists = try await plex.playlists(server: server, library: library)
            guard token == epoch, !Task.isCancelled, !musicNeedsReopen else { return }
            do {
                try await store.saveRemotePlaylists(fetchedPlaylists, account: accountID,
                                                    server: server.id, library: library.id)
            } catch {
                guard await requiresCatalogReopen(store, epoch: token) else { throw error }
                return
            }
            guard token == epoch, self.store === store, canUseSelectedLibrary, !musicNeedsReopen else { return }
            playlists = fetchedPlaylists
            IntegrationBridge.shared.notifyLibraryChanged()
        } catch {
            if token == epoch, !musicNeedsReopen, !Task.isCancelled, !(error is CancellationError),
               error as? MusicError != .cancelled, error as? PlexError != .homeProfileSelectionRequired {
                catalogueFailure = .playlists
            }
            throw error
        }
    }

    func loadMore() async {
        guard let action = musicPageAction else { return }
        await loadMore(action)
    }

    func loadMore(_ action: MusicPageAction) async {
        guard !Task.isCancelled, !isLoading, !isDesignStudy, canUseSelectedLibrary, !isUsingDeviceLibrary,
              musicPageAction == action, var scan = pendingMusicPage?.scan, let start = scan.nextOffset,
              let selectedServer, let selectedLibrary, let accountID, let store else { return }
        if action.needsRefresh {
            await refresh()
            return
        }
        let token = epoch
        let profile = plexProfileContext()
        isLoading = true
        defer { if token == epoch { isLoading = false } }
        do {
            let page = try await plex.tracks(server: selectedServer, library: selectedLibrary, start: start, count: 200)
            guard token == epoch, !Task.isCancelled, musicPageAction == action else { return }
            try scan.append(page, at: start)
        } catch {
            guard shouldReportCatalogueFailure(error, epoch: token, profile: profile),
                  musicPageAction == action else { return }
            let changed = error as? PlexError == .paginationChanged || error as? PlexError == .incompatibleResponse
            pendingMusicPage?.action = MusicPageAction(changed ? .changed : .request)
            return
        }
        // Saving can fail independently of fetching. Leave both the displayed
        // list and the cursor intact until this exact page is durable.
        do {
            guard try await saveSongs(scan, store: store, account: accountID, server: selectedServer.id,
                                      library: selectedLibrary.id, epoch: token, action: action) else { return }
        } catch {
            if shouldReportCatalogueFailure(error, epoch: token, profile: profile), musicPageAction == action {
                let invalid = error as? LibraryStoreError
                pendingMusicPage?.action = MusicPageAction(invalid == .unsafeMetadata || invalid == .invalidScope ? .changed : .save)
            }
            return
        }
        await collection.activate(account: accountID, tracks: tracks + offlineTracks)
        guard token == epoch, !musicNeedsReopen else { return }
        IntegrationBridge.shared.notifyLibraryChanged()
    }

    func play(_ tracks: [Track], startingAt: Track? = nil,
              playbackPolicy: QueueEntryPlaybackPolicy = .automatic) async {
        let index = startingAt.flatMap { selected in tracks.firstIndex(where: { $0.id == selected.id }) } ?? 0
        await play(tracks, startingAtIndex: index, playbackPolicy: playbackPolicy)
    }

    func play(_ tracks: [Track], startingAtIndex: Int,
              playbackPolicy: QueueEntryPlaybackPolicy = .automatic) async {
        guard let claim = admitPlay(tracks, startingAtIndex: startingAtIndex, playbackPolicy: playbackPolicy) else { return }
        _ = await playFromListing(tracks, startingAtIndex: startingAtIndex, claim: claim, playbackPolicy: playbackPolicy)
    }

    /// Scenes admit synchronously before creating a deferred task, then carry this exact claim.
    func admitPlay(_ tracks: [Track], startingAtIndex: Int = 0,
                   expectedContextID: UUID? = nil,
                   playbackPolicy: QueueEntryPlaybackPolicy = .automatic) -> MusicUserCommandClaim? {
        guard !Task.isCancelled, expectedContextID == nil || expectedContextID == epoch,
              tracks.indices.contains(startingAtIndex),
              tracks.allSatisfy({ canStart($0, policy: playbackPolicy) }) else { return nil }
        var choices = [MediaID: UUID]()
        if playbackPolicy == .downloadedOnly, !isUsingDeviceLibrary, !isDesignStudy {
            guard let listing = downloadsSnapshot else { return nil }
            for track in tracks {
                guard let item = listing.byRecording[track.id] else { return nil }
                choices[track.id] = item.artifactID
            }
        }
        return admitMusicCommand(.play(trackIDs: tracks.map(\.id), startingAtIndex: startingAtIndex),
            eligible: true, downloadedOriginals: playbackPolicy == .downloadedOnly ? choices : nil)
    }

    func play(_ tracks: [Track], startingAtIndex: Int, admitted claim: MusicUserCommandClaim,
              playbackPolicy: QueueEntryPlaybackPolicy = .automatic,
              revalidate: @MainActor () -> Bool = { true }) async {
        guard claim.command == .play(trackIDs: tracks.map(\.id), startingAtIndex: startingAtIndex) else { return }
        _ = await playFromListing(tracks, startingAtIndex: startingAtIndex, claim: claim,
                                  playbackPolicy: playbackPolicy, revalidate: revalidate)
    }

    // Own only the Store check. After validation the playback coordinator
    // owns preparation, even when the next tap immediately pauses its queue.
    @ObservationIgnored private var savedValidation: (claimID: UUID, queueRevisionID: UUID, cancel: @Sendable () -> Void)?

    private func cancelSavedValidation() {
        let previous = savedValidation
        savedValidation = nil
        previous?.cancel()
    }

    private func validateSavedSelection<Value: Sendable>(for claim: MusicUserCommandClaim,
        _ read: @escaping @Sendable () async throws -> Value) async throws -> Value {
        guard savedValidation == nil, isCurrentMusicCommand(claim, unchangedQueue: true) else { throw CancellationError() }
        let task = Task {
            try Task.checkCancellation()
            return try await read()
        }
        savedValidation = (claim.id, claim.queueRevisionID, { task.cancel() })
        defer {
            if savedValidation?.claimID == claim.id { savedValidation = nil }
        }
        return try await withTaskCancellationHandler {
            let result = try await task.value
            guard !task.isCancelled else { throw CancellationError() }
            return result
        } onCancel: { task.cancel() }
    }

    /// Capture the user's request before deferring a SwiftUI button action.
    /// A newer command owns the next turn even if this task runs later.
    @discardableResult
    func requestPlayback(_ tracks: [Track], startingAtIndex index: Int = 0, expectedContextID: UUID,
                         playbackPolicy: QueueEntryPlaybackPolicy = .automatic) -> Task<Bool, Never>? {
        guard let claim = admitPlay(tracks, startingAtIndex: index, expectedContextID: expectedContextID,
                                    playbackPolicy: playbackPolicy) else { return nil }
        return Task { @MainActor [weak self] in
            guard let self else { return false }
            return await self.playFromListing(tracks, startingAtIndex: index, claim: claim, playbackPolicy: playbackPolicy)
        }
    }

    /// Downloads, Search and listening mixes all defer their button action.
    /// Reject a refreshed replacement even when the Track value is identical.
    private func playFromListing(_ tracks: [Track], startingAtIndex index: Int, claim: MusicUserCommandClaim,
                                 playbackPolicy: QueueEntryPlaybackPolicy,
                                 revalidate: @MainActor () -> Bool = { true }) async -> Bool {
        guard isCurrentMusicCommand(claim, unchangedQueue: true),
              (claim.downloadedOriginals != nil) == (playbackPolicy == .downloadedOnly), revalidate() else { return false }
        if let choices = claim.downloadedOriginals, !choices.isEmpty {
            guard tracks.indices.contains(index), let expected = choices[tracks[index].id],
                  let context = downloadsContext, let store else { return false }
            do {
                try await validateSavedSelection(for: claim) {
                    try await store.verifyOriginal(tracks[index], expectedArtifactID: expected)
                }
            } catch is CancellationError, MusicError.cancelled {
                return false
            } catch {
                guard revalidate() else { return false }
                await refreshRejectedSelection(in: context, store: store, claim: claim)
                return false
            }
            guard self.store === store, downloadsContext == context,
                  isCurrentMusicCommand(claim, unchangedQueue: true), revalidate() else { return false }
        }
        // Session activation can publish a new catalogue after the listing check.
        return await playAdmitted(tracks, startingAtIndex: index, claim: claim,
                                  playbackPolicy: playbackPolicy, revalidate: revalidate)
    }

    enum SavedPlaylistAction: Sendable {
        case play(startingAt: UUID?)
        case append(playNext: Bool)
    }

    func acceptsSavedPlaylistActions(_ id: String, context: DownloadsContext) -> Bool {
        guard context == downloadsContext, let view = downloadedPlaylists, !view.isRefreshing, view.error == nil else { return false }
        if let work = downloadedPlaylistOperation, work.collectionID == id,
           work.phase == .removing || work.phase == .removed { return false }
        return true
    }

    private func displaysSavedPlaylist(_ expected: DownloadedPlaylistSnapshot, in context: DownloadsContext) -> Bool {
        guard acceptsSavedPlaylistActions(expected.id, context: context), expected.collection.account == context.accountID,
              let current = downloadedPlaylists?.snapshots.first(where: { $0.id == expected.id }) else { return false }
        return current.hasSamePlaybackSelection(as: expected)
    }

    private func matchesSavedOriginals(_ tracks: [Track], in expected: DownloadedPlaylistSnapshot) -> Bool {
        guard let snapshot = downloadsSnapshot else { return false }
        return tracks.allSatisfy { track in
            guard let item = snapshot.byRecording[track.id] else { return false }
            return expected.containsOriginal(item) && track.matchesRetainedOriginal(item.track, bytes: item.bytes)
        }
    }

    /// Claim the tap before the Store read. A newer transport command, library
    /// visit or queue edit wins even if its visible values are identical.
    @discardableResult
    func requestSavedPlaylist(_ expected: DownloadedPlaylistSnapshot, context: DownloadsContext,
                              action: SavedPlaylistAction) -> Task<Bool, Never>? {
        guard !Task.isCancelled, context == downloadsContext, let store,
              expected.collection.account == context.accountID,
              acceptsSavedPlaylistActions(expected.id, context: context) else { return nil }
        guard displaysSavedPlaylist(expected, in: context) else {
            storedDownloadedPlaylists?.playbackNotice = (expected.id, "Review the saved songs and try again.")
            return nil
        }
        let rows = expected.occurrences.filter { expected.availableOccurrenceIDs.contains($0.id) }
        let tracks = rows.map(\.track)
        guard !tracks.isEmpty, tracks.allSatisfy(canPlay) else { return nil }
        guard matchesSavedOriginals(tracks, in: expected) else {
            storedDownloadedPlaylists?.playbackNotice = (expected.id, "Pull down to refresh your downloads, then try again.")
            return nil
        }
        let start: UUID?
        let index: Int
        let command: MusicUserCommand
        switch action {
        case .play(let occurrence):
            guard let selected = rows.firstIndex(where: { occurrence == nil || $0.id == occurrence }) else { return nil }
            start = occurrence
            index = selected
            command = .play(trackIDs: tracks.map(\.id), startingAtIndex: selected)
        case .append(let playNext):
            guard !isPersonalQueue else { return nil }
            start = nil
            index = 0
            command = .append(trackIDs: tracks.map(\.id), playNext: playNext)
        }
        guard let claim = admitMusicCommand(command, eligible: true) else { return nil }
        return Task { @MainActor [weak self] in
            guard let self, self.store === store, context == self.downloadsContext,
                  self.isCurrentMusicCommand(claim, unchangedQueue: true) else { return false }
            do {
                let verified = try await self.validateSavedSelection(for: claim) {
                    try await store.verifiedDownloadedPlaylist(expected, account: context.accountID, startingAt: start)
                }
                guard self.store === store, context == self.downloadsContext,
                      self.isCurrentMusicCommand(claim, unchangedQueue: true) else { return false }
                guard verified == tracks, self.displaysSavedPlaylist(expected, in: context),
                      self.matchesSavedOriginals(verified, in: expected) else { throw LibraryStoreError.missingOccurrence }
                self.storedDownloadedPlaylists?.playbackNotice = nil
                switch action {
                case .play:
                    return await self.playAdmitted(verified, startingAtIndex: index, claim: claim, playbackPolicy: .downloadedOnly)
                case .append(let playNext):
                    return self.appendAdmitted(verified, playNext: playNext, claim: claim, playbackPolicy: .downloadedOnly)
                }
            } catch is CancellationError, MusicError.cancelled {
                return false
            } catch {
                await self.refreshRejectedSelection(in: context, store: store, claim: claim, playlistID: expected.id)
                return false
            }
        }
    }

    private func refreshRejectedSelection(in context: DownloadsContext, store: LibraryStore,
                                          claim: MusicUserCommandClaim, playlistID: String? = nil) async {
        func current() -> Bool {
            self.store === store && context == downloadsContext && isCurrentMusicCommand(claim, unchangedQueue: true)
        }
        guard current() else { return }
        let reopen = await requiresCatalogReopen(store, epoch: context.presentationID)
        guard current() else { return }
        await refreshDownloads(context: context)
        guard current() else { return }
        await refreshDownloadedPlaylists(context: context)
        guard current() else { return }
        let message = reopen ? "Reopen your library to check the last save." : Self.savedCopyUnavailable
        if let playlistID {
            storedDownloadedPlaylists?.playbackNotice = (playlistID, message)
        } else if transientError == nil {
            transientError = message
        }
    }

    private static let savedCopyUnavailable = "The saved copy changed or couldn’t be verified. Review the available songs and try again."

    /// Carry the listing choice through playback and future queue edits.
    /// The controller owns these transient bindings for the undo lifetime.
    private func selectedOriginals(for entries: [QueueEntry]) -> [UUID: UUID]? {
        guard entries.first?.playbackPolicy == .downloadedOnly, !isUsingDeviceLibrary, !isDesignStudy else { return [:] }
        guard let snapshot = downloadsSnapshot else { return nil }
        var originals = [UUID: UUID](minimumCapacity: entries.count)
        for entry in entries {
            guard let item = snapshot.byRecording[entry.track.id], item.quality == .original,
                  entry.track.matchesRetainedOriginal(item.track, bytes: item.bytes) else { return nil }
            originals[entry.id] = item.artifactID
        }
        return originals
    }

    /// The child records a positive receipt only at the guarded canonical queue/player call.
    private func playAdmitted(_ tracks: [Track], startingAtIndex: Int, claim: MusicUserCommandClaim,
                              playbackPolicy: QueueEntryPlaybackPolicy = .automatic,
                              cancellation: MusicIntentCancellation? = nil,
                              revalidate: @MainActor () -> Bool = { true }) async -> Bool {
        guard cancellation?.isCancelled != true, isCurrentMusicCommand(claim, unchangedQueue: true), !tracks.isEmpty,
              tracks.indices.contains(startingAtIndex), tracks.allSatisfy({ canStart($0, policy: playbackPolicy) }) else { return false }
        let entries = tracks.map { QueueEntry(track: $0, playbackPolicy: playbackPolicy) }
        guard let originals = selectedOriginals(for: entries) else { return false }
        if let choices = claim.downloadedOriginals {
            guard playbackPolicy == .downloadedOnly,
                  entries.allSatisfy({ choices[$0.track.id] == originals[$0.id] }) else { return false }
        }
        // Session activation can deliver other main-actor work before it returns.
        guard prepareAudioSession(),
              cancellation?.isCancelled != true, isCurrentMusicCommand(claim, unchangedQueue: true),
              revalidate(), musicIntentCommands.recordDispatch(claim) else { return false }
        if !originals.isEmpty, transientError == Self.savedCopyUnavailable { transientError = nil }
        if isPersonalQueue {
            // Capture the departing position before publication switches the
            // observer back to the ordinary queue's save destination.
            enqueueQueueSave()
        }
        #if DEBUG
        if isDesignStudy, let studyMediaURL {
            await playback.play(entries: entries, startingAtIndex: startingAtIndex,
                                entryResolver: { _ in .local(studyMediaURL) })
            return isCurrentMusicCommand(claim) && musicIntentCommands.didDispatch(claim) && playback.error == nil
        }
        #endif
        // After this call the coordinator owns preparation. A newer pause may keep the
        // committed occurrence paused; retiring a Siri claim must not cancel that preparation.
        await playback.play(entries: entries, startingAtIndex: startingAtIndex,
                            selectedOriginals: originals, acquisitionResolver: sourceResolver(context: claim.context.contextID))
        guard isCurrentMusicCommand(claim), musicIntentCommands.didDispatch(claim), playback.error == nil else { return false }
        await persistQueue()
        return isCurrentMusicCommand(claim) && musicIntentCommands.didDispatch(claim) && playback.error == nil
    }

    private struct PlaybackAcquisitionContext {
        let presentationID: UUID
        let generation: UUID
        let profileGeneration: UUID
        let authorizationAccountID: String?
        let accountID: String?
        let serverID: String?
        let libraryID: String?
        let deviceLibraryID: DeviceLibraryID?
        let storeID: ObjectIdentifier
    }

    private func sourceResolver(context: UUID, personalID: UUID? = nil) -> PlaybackQueueEntryAcquisitionResolver {
        { [weak self] entry in
            guard let self else { throw CancellationError() }
            return try await self.resolveSource(for: entry, context: context, personalID: personalID)
        }
    }

    /// Device playback, lyrics and pending commands have no Plex principal.
    /// Clearing a dormant browser grant must not cancel their existing authority.
    private var playbackAuthorization: String? { isUsingDeviceLibrary ? nil : authorizationAccountID }

    private func checkPlaybackAcquisition(_ context: PlaybackAcquisitionContext) throws {
        guard !Task.isCancelled, context.presentationID == epoch,
              context.generation == sourceGeneration, context.profileGeneration == profileGeneration,
              context.authorizationAccountID == playbackAuthorization, context.accountID == accountID,
              context.serverID == selectedServer?.id, context.libraryID == selectedLibrary?.id,
              context.deviceLibraryID == deviceLibraryID, canUseSelectedLibrary,
              let store, context.storeID == ObjectIdentifier(store) else { throw CancellationError() }
    }

    private func capturePlaybackLease(_ lease: (id: UUID, url: URL), store: LibraryStore,
                                      reference: ListeningRecordingReference) -> PlaybackSourceAcquisition {
        PlaybackSourceAcquisition(source: .local(lease.url), listeningReference: reference,
                                  release: playbackLeaseRelease(lease.id, store: store))
    }

    private func capturePlaybackLease(_ lease: OriginalPlaybackLease, store: LibraryStore) -> PlaybackSourceAcquisition {
        PlaybackSourceAcquisition(localFile: lease.url, expectedOriginal: lease.content,
                                  release: playbackLeaseRelease(lease.id, store: store))
    }

    private func playbackLeaseRelease(_ leaseID: UUID, store: LibraryStore) -> @Sendable () async throws -> Void {
        let captureID = UUID()
        playbackLeaseIDs.insert(captureID)
        return { [weak self] in
            try await store.releasePlaybackLease(leaseID)
            await self?.finishPlaybackLease(captureID)
        }
    }

    private func finishPlaybackLease(_ captureID: UUID) {
        playbackLeaseIDs.remove(captureID)
    }

    private func admitPlaybackAcquisition(_ acquisition: PlaybackSourceAcquisition,
                                          context: PlaybackAcquisitionContext) async throws -> PlaybackSourceAcquisition {
        do {
            try checkPlaybackAcquisition(context)
            return acquisition
        } catch {
            // This still-unused handle owns only its own reference. A failed close
            // propagates and retains the conservative artwork pin; never retry it.
            try await acquisition.close()
            throw error
        }
    }

    private static func acquireLocalPlaybackLease(store: isolated LibraryStore,
        expected: LocalMusicRecord, library: DeviceLibraryID) throws -> OriginalPlaybackLease? {
        try Task.checkCancellation()
        guard store.validateDeviceLibrary(library), expected.id.libraryID == library,
              let current = store.localMusicRecord(for: expected.id.mediaID, in: library),
              current == expected, current.isValid, current.isPlayable else {
            throw LocalMusicImportError.corruptOriginal
        }
        // One Store actor turn binds the entire edition to the acquired artifact.
        return try store.acquireLocalOriginalPlaybackLease(for: current.id, in: library)
    }

    private func resolveSource(for entry: QueueEntry, context: UUID, personalID: UUID? = nil) async throws -> PlaybackSourceAcquisition {
        guard context == epoch, !Task.isCancelled else { throw CancellationError() }
        guard canUseSelectedLibrary, let store else { throw MusicError.authenticationRequired }
        let track = entry.track
        let expectedArtifactID = playback.selectedOriginalID(for: entry)
        let capture = PlaybackAcquisitionContext(presentationID: context, generation: sourceGeneration,
            profileGeneration: profileGeneration, authorizationAccountID: playbackAuthorization,
            accountID: accountID, serverID: selectedServer?.id, libraryID: selectedLibrary?.id,
            deviceLibraryID: deviceLibraryID, storeID: ObjectIdentifier(store))
        let retirement = downloadRetirementTask
        await retirement?.value
        try checkPlaybackAcquisition(capture)
        if let reference = entry.listeningReference {
            guard let active = personalQueue, active.id == personalID, canControl(entry),
                  queue.contains(entry), capture.deviceLibraryID == nil else { throw CancellationError() }
            let lease: (id: UUID, url: URL)
            do { lease = try await store.acquireListeningLease(for: reference, matching: entry.track, in: active.access) }
            catch {
                try checkPlaybackAcquisition(capture)
                guard personalQueue?.id == active.id, canControl(entry) else { throw CancellationError() }
                throw PlaybackSourceResolutionError.downloadedOnlyRequiresLocalFile
            }
            let acquisition = capturePlaybackLease(lease, store: store, reference: reference)
            guard personalQueue?.id == active.id, canControl(entry), queue.contains(entry) else {
                try await acquisition.close()
                throw CancellationError()
            }
            return try await admitPlaybackAcquisition(acquisition, context: capture)
        }
        guard personalID == nil else { throw CancellationError() }
        if let library = capture.deviceLibraryID {
            let valid = await store.validateDeviceLibrary(library)
            try checkPlaybackAcquisition(capture)
            guard valid else { throw MusicError.storage(LocalMusicImportError.invalidLibrary.localizedDescription) }
            let record = await store.localMusicRecord(for: track.id, in: library)
            try checkPlaybackAcquisition(capture)
            guard let record, record.id.libraryID == library, record.id.mediaID == track.id,
                  record.isPlayable, record.track == track else {
                error = LocalMusicImportError.corruptOriginal.localizedDescription
                throw MusicError.storage(LocalMusicImportError.corruptOriginal.localizedDescription)
            }
            let lease: OriginalPlaybackLease?
            do { lease = try await Self.acquireLocalPlaybackLease(store: store, expected: record, library: library) }
            catch {
                try checkPlaybackAcquisition(capture)
                self.error = safeMessage(error)
                throw MusicError.storage(safeMessage(error))
            }
            if let lease {
                let acquisition = capturePlaybackLease(lease, store: store)
                return try await admitPlaybackAcquisition(acquisition, context: capture)
            }
            try checkPlaybackAcquisition(capture)
            throw MusicError.storage(LocalMusicImportError.corruptOriginal.localizedDescription)
        }
        guard track.id.account == capture.accountID, !requiresProfileSelection else { throw MusicError.authenticationRequired }
        let lease: OriginalPlaybackLease?
        do { lease = try await store.acquireOriginalPlaybackLease(matching: track, expectedArtifactID: expectedArtifactID) }
        catch {
            try checkPlaybackAcquisition(capture)
            throw error
        }
        if let lease {
            let acquisition = capturePlaybackLease(lease, store: store)
            return try await admitPlaybackAcquisition(acquisition, context: capture)
        }
        try checkPlaybackAcquisition(capture)
        guard entry.playbackPolicy != .downloadedOnly else {
            throw PlaybackSourceResolutionError.downloadedOnlyRequiresLocalFile
        }
        let profileContext = plexProfileContext()
        let request: AuthorizedRequest
        do { request = try await plex.mediaRequest(track: track, download: false) }
        catch {
            // The client may have locked this person while the listener
            // skipped the song. Match the captured profile before testing
            // whether the individual playback request is still current.
            if recoverLockedHomeProfile(error, context: profileContext) { throw CancellationError() }
            try checkPlaybackAcquisition(capture)
            if (error as? MusicError) == .unsupportedMedia {
                throw PlaybackSourceResolutionError.directPlayUnavailable
            }
            throw error
        }
        try checkPlaybackAcquisition(capture)
        return PlaybackSourceAcquisition(source: .remote(request), release: {})
    }

    private func releaseDetachedPlaybackLease() {
        // The controller drains each consumed acquisition before its exact release.
        // Context retirement invalidates pending producers without releasing peers.
        sourceGeneration = UUID()
    }

    private func clearSelectedPlayback() {
        retireMusicCommands()
        systemPlaybackSessionID = UUID()
        restoringQueue = true; playback.clear(); restoringQueue = false
        releaseDetachedPlaybackLease()
        embeddedLyricsTask?.cancel(); embeddedLyricsTask = nil; lyricsProducerID = UUID()
        lyricsProducerCapture = nil; completedLyricsReceipt = nil
        lyricsWorkID = nil; lyricsEmbeddedAttempted = false; lyricsDiscoveryPhase = .waitingForSaved
        lyricsProvider.retire()
        lyrics.activate(nil, store: nil)
        ambientPalette = nil; paletteGeneration = UUID(); lastSavedQueue = nil
        systemPlayback?.stop(); systemPlayback = nil
    }

    private func observePendingPlayback() {
        if systemPlayback == nil {
            let context = epoch
            let session = systemPlaybackSessionID
            systemPlayback = SystemPlaybackAdapter(playback: playback, admit: { [weak self] command in
                self?.claimSystemPlaybackCommand(command, expectedContextID: context, expectedSessionID: session)
            }, isCurrent: { [weak self] claim in
                self?.isCurrentMusicCommand(claim, unchangedQueue: true) == true
            }, retirePending: { [weak self] in
                guard let self, self.epoch == context, self.systemPlaybackSessionID == session else { return }
                self.retireMusicCommands()
                if let check = self.personalPlaylists.verification { self.personalPlaylists.cancelVerification(check.id) }
            }, activationFailed: { [weak self] in
                guard let self, self.epoch == context, self.systemPlaybackSessionID == session else { return }
                self.audioIssueSession = session
            }, activated: { [weak self] in
                guard let self, self.epoch == context, self.systemPlaybackSessionID == session,
                      self.audioIssueSession == session else { return }
                self.audioIssueSession = nil
            }, artworkData: { [weak self] track in
                await self?.artworkData(for: track, pixels: 1000)
            })
        }
        systemPlayback?.observePendingPlayback()
    }

    private func prepareAudioSession() -> Bool {
        guard canUseSelectedLibrary else { return false }
        let session = systemPlaybackSessionID
        if let audioSessionAdmission, !audioSessionAdmission() {
            if systemPlaybackSessionID == session { audioIssueSession = session }
            return false
        }
        guard systemPlaybackSessionID == session else { return false }
        observePendingPlayback()
        guard let systemPlayback else { return false }
        do {
            try systemPlayback.activateForPlayback()
            return systemPlaybackSessionID == session
        } catch {
            if systemPlaybackSessionID == session { audioIssueSession = session }
            return false
        }
    }

    private var musicCommandContext: MusicCommandContext {
        .init(contextID: epoch, profileGeneration: profileGeneration, accountID: accountID,
              authorizationAccountID: playbackAuthorization, deviceLibraryID: deviceLibraryID,
              devicePlaylistSessionID: deviceCollection.librarySessionID,
              collectionSessionID: collection.accountSessionID, systemPlaybackSessionID: systemPlaybackSessionID)
    }

    private func retireMusicCommands() {
        musicIntentCommands.retire()
        cancelSavedValidation()
    }

    private func admitMusicCommand(_ command: MusicUserCommand, eligible: Bool,
                                   downloadedOriginals: [MediaID: UUID]? = nil) -> MusicUserCommandClaim? {
        let claim = musicIntentCommands.admit(command, context: musicCommandContext, snapshot: playback.snapshot,
                                              queueRevisionID: playback.queueRevisionID, isShuffled: playback.isShuffled,
                                              eligible: eligible && !Task.isCancelled, downloadedOriginals: downloadedOriginals)
        if claim != nil {
            cancelSavedValidation()
            if let check = personalPlaylists.verification { personalPlaylists.cancelVerification(check.id) }
            switch command {
            case .play, .namedTrack, .namedAlbum, .namedPlaylist, .personalPlaylist, .select, .next, .previous, .resume:
                observePendingPlayback()
            case .toggle where !playback.playbackRequested:
                observePendingPlayback()
            default: break
            }
        }
        return claim
    }

    private func isCurrentMusicCommand(_ claim: MusicUserCommandClaim, unchangedQueue: Bool = false) -> Bool {
        guard !Task.isCancelled, musicIntentCommands.isCurrent(claim), claim.context == musicCommandContext else { return false }
        switch claim.command {
        case .pause, .stop: break
        case .toggle where playback.playbackRequested: break
        default: guard canUseSelectedLibrary else { return false }
        }
        // A next/previous round trip restores the same values but invalidates an old tap.
        return !unchangedQueue || claim.matchesQueue(revision: playback.queueRevisionID, entries: queue,
                                                      currentID: playback.currentEntryID, isShuffled: playback.isShuffled)
    }

    /// Invalid commands leave an existing named request admitted. Same-value valid commands retire it.
    func admitQueueCommand(_ command: MusicUserCommand, expectedContextID: UUID? = nil) -> MusicUserCommandClaim? {
        guard expectedContextID == nil || expectedContextID == epoch else { return nil }
        switch command {
        case .pause, .stop: break
        case .toggle where playback.playbackRequested: break
        default: guard canUseSelectedLibrary else { return nil }
        }
        let eligible: Bool
        switch command {
        case .toggle: eligible = playback.currentEntry.map { playback.playbackRequested || canControl($0) } ?? false
        case .pause, .stop: eligible = currentTrack != nil
        case .resume: eligible = playback.currentEntry.map { canControl($0) } ?? false
        case .seek(let seconds): eligible = seconds.isFinite && (playback.currentEntry.map { canControl($0) } ?? false)
        case .select(let id): eligible = queue.first(where: { $0.id == id }).map { canControl($0) } ?? false
        case .next:
            if let index = queue.firstIndex(where: { $0.id == playback.currentEntryID }) {
                let following = index + 1 < queue.count ? index + 1 : (playback.repeatMode == .all ? 0 : nil)
                eligible = following.map { canControl(queue[$0]) } ?? false
            } else { eligible = false }
        case .previous:
            if let index = queue.firstIndex(where: { $0.id == playback.currentEntryID }) {
                eligible = elapsed > 3 ? canControl(queue[index]) : (index > 0 && canControl(queue[index - 1]))
            } else { eligible = false }
        case .remove(let ids): eligible = !ids.isEmpty && queue.contains { ids.contains($0.id) }
        case .move(let id, let before):
            eligible = id != before && queue.contains { $0.id == id } &&
                (before == nil || queue.contains { $0.id == before })
        case .undo: eligible = playback.canUndoQueue
        case .shuffle, .repeatMode: eligible = !queue.isEmpty
        case .play, .append, .namedTrack, .namedAlbum, .namedPlaylist, .personalPlaylist, .equalizerEnabled: eligible = false
        }
        return admitMusicCommand(command, eligible: eligible)
    }

    func togglePlayback() {
        guard let claim = admitQueueCommand(.toggle), isCurrentMusicCommand(claim, unchangedQueue: true) else { return }
        if playback.playbackRequested { playback.pause(); return }
        guard prepareAudioSession(), isCurrentMusicCommand(claim, unchangedQueue: true) else { return }
        playback.toggle()
    }

    func selectQueueEntry(_ id: UUID) async {
        guard let claim = admitQueueCommand(.select(id)) else { return }
        await selectQueueEntry(id, admitted: claim)
    }
    func selectQueueEntry(_ id: UUID, admitted claim: MusicUserCommandClaim) async {
        guard claim.command == .select(id), isCurrentMusicCommand(claim, unchangedQueue: true),
              queue.first(where: { $0.id == id }).map({ canControl($0) }) == true,
              prepareAudioSession(), isCurrentMusicCommand(claim, unchangedQueue: true),
              musicIntentCommands.recordDispatch(claim) else { return }
        await playback.select(id)
        guard isCurrentMusicCommand(claim) else { return }
        await persistQueue()
        guard isCurrentMusicCommand(claim) else { return }
    }

    /// Admit a button press in its own turn. An older deferred Next cannot
    /// take playback back from a later Pause, Stop, or scene change.
    @discardableResult
    func requestAdvance(previous: Bool, expectedContextID: UUID, expectedRevision: UUID) -> Task<Void, Never>? {
        guard expectedContextID == epoch, expectedRevision == playback.queueRevisionID else { return nil }
        if !previous, playback.currentEntryID != nil, playback.currentEntryID == queue.last?.id,
           playback.repeatMode != .all {
            try? intentPause()
            return nil
        }
        guard let claim = admitQueueCommand(previous ? .previous : .next, expectedContextID: expectedContextID) else {
            return nil
        }
        return Task { @MainActor [weak self] in
            _ = await self?.advanceMusic(claim)
        }
    }

    func next() async {
        if let index = queue.firstIndex(where: { $0.id == playback.currentEntryID }),
           index == queue.count - 1, playback.repeatMode != .all {
            // Preserve the existing explicit UI Next-at-end pause.
            try? intentPause()
            return
        }
        guard let claim = admitQueueCommand(.next) else { return }
        _ = await advanceMusic(claim)
    }
    func previous() async {
        guard let claim = admitQueueCommand(.previous) else { return }
        _ = await advanceMusic(claim)
    }
    private func advanceMusic(_ claim: MusicUserCommandClaim, cancellation: MusicIntentCancellation? = nil) async -> Bool {
        guard claim.command == .next || claim.command == .previous, cancellation?.isCancelled != true,
              isCurrentMusicCommand(claim, unchangedQueue: true), prepareAudioSession(),
              cancellation?.isCancelled != true, isCurrentMusicCommand(claim, unchangedQueue: true),
              musicIntentCommands.recordDispatch(claim) else { return false }
        if claim.command == .next { await playback.next() } else { await playback.previous() }
        guard isCurrentMusicCommand(claim), musicIntentCommands.didDispatch(claim), playback.error == nil else { return false }
        await persistQueue()
        return isCurrentMusicCommand(claim) && musicIntentCommands.didDispatch(claim) && playback.error == nil
    }
    func seek(to seconds: Double) {
        guard let claim = admitQueueCommand(.seek(seconds)), isCurrentMusicCommand(claim, unchangedQueue: true) else { return }
        playback.seek(to: seconds)
    }

    @discardableResult
    func appendToQueue(_ tracks: [Track], playNext: Bool = false, expectedContextID: UUID? = nil,
                       playbackPolicy: QueueEntryPlaybackPolicy = .automatic) -> Bool {
        guard !isPersonalQueue else {
            error = "Edit this queue from Personal playlists, or start a new queue first."
            return false
        }
        guard expectedContextID == nil || expectedContextID == epoch,
              let claim = admitMusicCommand(.append(trackIDs: tracks.map(\.id), playNext: playNext),
                eligible: canUseSelectedLibrary && !tracks.isEmpty &&
                    tracks.allSatisfy { canStart($0, policy: playbackPolicy) }) else { return false }
        return appendAdmitted(tracks, playNext: playNext, claim: claim, playbackPolicy: playbackPolicy)
    }
    private func appendAdmitted(_ tracks: [Track], playNext: Bool, claim: MusicUserCommandClaim,
                                playbackPolicy: QueueEntryPlaybackPolicy) -> Bool {
        guard !isPersonalQueue, !tracks.isEmpty, isCurrentMusicCommand(claim, unchangedQueue: true),
              claim.command == .append(trackIDs: tracks.map(\.id), playNext: playNext),
              tracks.allSatisfy({ canStart($0, policy: playbackPolicy) }) else { return false }
        let entries = tracks.map { QueueEntry(track: $0, playbackPolicy: playbackPolicy) }
        guard let originals = selectedOriginals(for: entries) else { return false }
        return playback.append(entries: entries, playNext: playNext, selectedOriginals: originals)
    }
    @discardableResult
    func moveQueueEntry(_ id: UUID, before destination: UUID?, expectedContextID: UUID? = nil) -> Bool {
        guard let claim = admitQueueCommand(.move(id, before: destination), expectedContextID: expectedContextID),
              isCurrentMusicCommand(claim, unchangedQueue: true) else { return false }
        playback.move(id, before: destination)
        return true
    }
    func removeQueueEntries(_ ids: Set<UUID>, admitted claim: MusicUserCommandClaim) async {
        guard claim.command == .remove(ids), isCurrentMusicCommand(claim, unchangedQueue: true),
              musicIntentCommands.recordDispatch(claim) else { return }
        await playback.remove(ids)
        guard isCurrentMusicCommand(claim) else { return }
        await persistQueue()
        guard isCurrentMusicCommand(claim) else { return }
    }
    func removeQueueEntries(_ ids: Set<UUID>) async {
        guard let claim = admitQueueCommand(.remove(ids)) else { return }
        await removeQueueEntries(ids, admitted: claim)
    }
    func undoQueue(admitted claim: MusicUserCommandClaim) async {
        guard claim.command == .undo, isCurrentMusicCommand(claim, unchangedQueue: true), playback.canUndoQueue,
              musicIntentCommands.recordDispatch(claim) else { return }
        await playback.undoQueue()
        guard isCurrentMusicCommand(claim) else { return }
        await persistQueue()
        guard isCurrentMusicCommand(claim) else { return }
    }
    func undoQueue() async {
        guard let claim = admitQueueCommand(.undo) else { return }
        await undoQueue(admitted: claim)
    }
    @discardableResult
    func setQueueShuffled(_ enabled: Bool, expectedContextID: UUID? = nil) -> Bool {
        guard let claim = admitQueueCommand(.shuffle(enabled), expectedContextID: expectedContextID),
              isCurrentMusicCommand(claim, unchangedQueue: true) else { return false }
        playback.setShuffled(enabled)
        return true
    }
    @discardableResult
    func setQueueRepeatMode(_ mode: RepeatMode, expectedContextID: UUID? = nil) -> Bool {
        guard let claim = admitQueueCommand(.repeatMode(mode), expectedContextID: expectedContextID),
              isCurrentMusicCommand(claim, unchangedQueue: true) else { return false }
        playback.repeatMode = mode
        return true
    }

    /// An old remote target cannot admit a command into a different audio session.
    @discardableResult
    func admitSystemPlaybackCommand(_ command: SystemPlaybackUserCommand, expectedContextID: UUID,
                                    expectedSessionID: UUID? = nil) -> Bool {
        claimSystemPlaybackCommand(command, expectedContextID: expectedContextID, expectedSessionID: expectedSessionID) != nil
    }

    private func claimSystemPlaybackCommand(_ command: SystemPlaybackUserCommand, expectedContextID: UUID,
                                            expectedSessionID: UUID?) -> MusicUserCommandClaim? {
        guard expectedSessionID == nil || expectedSessionID == systemPlaybackSessionID else { return nil }
        let userCommand: MusicUserCommand
        switch command {
        case .play: userCommand = .resume
        case .pause: userCommand = .pause
        case .toggle: userCommand = .toggle
        case .stop: userCommand = .stop
        case .next: userCommand = .next
        case .previous: userCommand = .previous
        case .seek(let seconds): userCommand = .seek(seconds)
        }
        return admitQueueCommand(userCommand, expectedContextID: expectedContextID)
    }

    private struct MusicIntentInput: Equatable, Sendable {
        let records: [LocalMusicRecord]
        let playlists: [DevicePlaylist]
        let playlist: DevicePlaylistSnapshot?
    }

    /// One visit to the real Store actor prevents mixing registry and playlist generations.
    private static func readMusicIntentInput(store: isolated LibraryStore, library: DeviceLibraryID,
                                                        playlist: DevicePlaylistID? = nil) throws -> MusicIntentInput {
        try Task.checkCancellation()
        guard store.validateDeviceLibrary(library) else { throw MusicIntentError.chooseDeviceLibrary }
        let records = store.localMusic(in: library)
        let playlists = try store.devicePlaylists(in: library)
        let selected = try playlist.flatMap { try store.devicePlaylist($0, in: library) }
        try Task.checkCancellation()
        return .init(records: records, playlists: playlists, playlist: selected)
    }

    func musicIntentCatalog() async throws -> MusicIntentCatalog {
        try Task.checkCancellation()
        guard canUseSelectedLibrary, let library = deviceLibraryID, let store,
              deviceCollection.libraryID == library, !deviceCollection.isLoading else { throw MusicIntentError.chooseDeviceLibrary }
        let context = musicCommandContext
        do {
            let input = try await Self.readMusicIntentInput(store: store, library: library)
            try Task.checkCancellation()
            guard context == musicCommandContext, canUseSelectedLibrary else { throw MusicIntentError.contextChanged }
            let catalog = try await MusicIntentCatalog.project(contextID: context.contextID, libraryID: library,
                playlistSessionID: context.devicePlaylistSessionID, records: input.records, playlists: input.playlists,
                canSetEqualizer: playback.equalizerProfiles.isLoaded)
            try Task.checkCancellation()
            guard context == musicCommandContext, canUseSelectedLibrary else { throw MusicIntentError.contextChanged }
            return catalog
        } catch {
            try Task.checkCancellation()
            guard context == musicCommandContext, canUseSelectedLibrary else { throw MusicIntentError.contextChanged }
            throw error
        }
    }

    func playScopedTrack(id: String, contextID: UUID) async throws {
        try await performNamedMusic(.namedTrack(id), contextID: contextID)
    }
    func playScopedAlbum(id: String, contextID: UUID) async throws {
        try await performNamedMusic(.namedAlbum(id), contextID: contextID)
    }
    func playScopedDevicePlaylist(id: String, contextID: UUID, playlistSessionID: UUID) async throws {
        try await performNamedMusic(.namedPlaylist(id), contextID: contextID, playlistSessionID: playlistSessionID)
    }

    private func performNamedMusic(_ command: MusicUserCommand, contextID: UUID, playlistSessionID: UUID? = nil) async throws {
        try Task.checkCancellation()
        guard contextID == epoch else { throw MusicIntentError.contextChanged }
        guard canUseSelectedLibrary, let library = deviceLibraryID, let store,
              deviceCollection.libraryID == library, !deviceCollection.isLoading else { throw MusicIntentError.chooseDeviceLibrary }
        guard playlistSessionID == nil || playlistSessionID == deviceCollection.librarySessionID else { throw MusicIntentError.contextChanged }
        // Synchronous eligibility precedes retirement. Unknown, empty or known-unavailable
        // choices cannot cancel valid pending music merely by entering this method.
        let cached = try MusicIntentCatalog.make(contextID: epoch, libraryID: library,
            playlistSessionID: deviceCollection.librarySessionID, records: localMusicRecords,
            playlists: deviceCollection.playlists, canSetEqualizer: playback.equalizerProfiles.isLoaded)
        let playlistID: DevicePlaylistID?
        switch command {
        case .namedTrack(let id):
            guard cached.songs.contains(where: { $0.id == id && $0.isAvailable }) else { throw MusicIntentError.contentUnavailable }
            playlistID = nil
        case .namedAlbum(let id):
            guard let album = cached.albums.first(where: { $0.id == id }), !album.tracks.isEmpty,
                  album.tracks.allSatisfy(canPlay) else { throw MusicIntentError.contentUnavailable }
            playlistID = nil
        case .namedPlaylist(let id):
            let selected = try MusicIntentCatalog.decodePlaylistID(id, in: library)
            guard let playlist = deviceCollection.playlist(selected), !playlist.entries.isEmpty,
                  playlist.entries.allSatisfy({ entry in localMusicRecords.contains { $0.id == entry.recordingID && $0.isPlayable } })
            else { throw MusicIntentError.contentUnavailable }
            playlistID = selected
        default: throw MusicIntentError.contentUnavailable
        }
        guard let claim = admitMusicCommand(command, eligible: true) else { throw CancellationError() }
        let cancellation = MusicIntentCancellation()
        // An unstructured child keeps a committed coordinator preparation independent of
        // caller cancellation. Every pre-dispatch suspension checks the original claim/token.
        let child = Task { [weak self] in
            guard let self else { throw CancellationError() }
            try self.requireNamedCommand(claim, cancellation: cancellation)
            let input: MusicIntentInput
            let catalog: MusicIntentCatalog
            do {
                input = try await Self.readMusicIntentInput(store: store, library: library, playlist: playlistID)
                try self.requireNamedCommand(claim, cancellation: cancellation)
                catalog = try await MusicIntentCatalog.project(contextID: contextID, libraryID: library,
                    playlistSessionID: claim.context.devicePlaylistSessionID, records: input.records,
                    playlists: input.playlists, canSetEqualizer: self.playback.equalizerProfiles.isLoaded)
                try self.requireNamedCommand(claim, cancellation: cancellation)
                let finalInput = try await Self.readMusicIntentInput(store: store, library: library, playlist: playlistID)
                try self.requireNamedCommand(claim, cancellation: cancellation)
                guard finalInput == input else { throw MusicIntentError.contextChanged }
            } catch {
                try self.requireNamedCommand(claim, cancellation: cancellation)
                throw error
            }
            let requested: [Track]
            switch command {
            case .namedTrack(let id):
                guard let record = input.records.first(where: { MusicIntentCatalog.mediaID($0.track.id) == id }) else { throw MusicIntentError.contentUnavailable }
                requested = [record.track]
            case .namedAlbum(let id):
                guard let album = catalog.albums.first(where: { $0.id == id }) else { throw MusicIntentError.contentUnavailable }
                requested = album.tracks
            case .namedPlaylist:
                guard let snapshot = input.playlist else { throw MusicIntentError.contentUnavailable }
                requested = try MusicIntentCatalog.admittedPlaylist(snapshot, records: input.records, in: library)
            default: throw MusicIntentError.contentUnavailable
            }
            let tracks = try MusicIntentCatalog.admittedTracks(requested, records: input.records, in: library)
            // The displayed registry must still name the same protected original; a pending
            // refresh does not authorize a stale cache to dispatch another artifact.
            guard tracks.allSatisfy({ track in
                guard let canonical = input.records.first(where: { $0.track.id == track.id }),
                      let displayed = self.localRecord(for: track) else { return false }
                return canonical.artifactID == displayed.artifactID && canonical.originalSHA256 == displayed.originalSHA256 &&
                    canonical.bytes == displayed.bytes && displayed.isPlayable
            }) else { throw MusicIntentError.contentUnavailable }
            try self.requireNamedCommand(claim, cancellation: cancellation)
            let dispatched = await self.playAdmitted(tracks, startingAtIndex: 0, claim: claim, cancellation: cancellation)
            try self.requireNamedCommand(claim, cancellation: cancellation, unchangedQueue: false)
            guard dispatched, self.musicIntentCommands.didDispatch(claim) else { throw MusicIntentError.playbackUnavailable }
        }
        try await withTaskCancellationHandler {
            try await child.value
            try Task.checkCancellation()
        } onCancel: { [weak self] in
            cancellation.cancel()
            Task { @MainActor in self?.musicIntentCommands.retire(ifCurrent: claim) }
        }
    }

    // CarPlay suppresses cancellation. A newer command owns the queued
    // action and any feedback, even if the original task was never cancelled.
    private func requireCurrentPlayback(_ claim: MusicUserCommandClaim, unchangedQueue: Bool = true) throws {
        guard isCurrentMusicCommand(claim, unchangedQueue: unchangedQueue) else { throw CancellationError() }
    }

    private func performLegacyIntentTracks(_ tracks: [Track], claim: MusicUserCommandClaim,
                                           playbackPolicy: QueueEntryPlaybackPolicy = .automatic,
                                           revalidate: @escaping @MainActor () -> Bool = { true }) async throws {
        let cancellation = MusicIntentCancellation()
        let child = Task { [weak self] in
            guard let self else { throw CancellationError() }
            guard !cancellation.isCancelled else { throw CancellationError() }
            try self.requireCurrentPlayback(claim)
            guard revalidate() else { throw IntegrationError.contentUnavailable }
            let dispatched = await self.playAdmitted(tracks, startingAtIndex: 0, claim: claim,
                                                     playbackPolicy: playbackPolicy, cancellation: cancellation,
                                                     revalidate: revalidate)
            if cancellation.isCancelled { throw CancellationError() }
            try self.requireCurrentPlayback(claim, unchangedQueue: false)
            if !self.musicIntentCommands.didDispatch(claim), !revalidate() { throw IntegrationError.contentUnavailable }
            guard dispatched, self.musicIntentCommands.didDispatch(claim) else { throw IntegrationError.playbackUnavailable }
        }
        try await withTaskCancellationHandler {
            try await child.value
            try Task.checkCancellation()
        } onCancel: { [weak self] in
            cancellation.cancel()
            Task { @MainActor in self?.musicIntentCommands.retire(ifCurrent: claim) }
        }
    }

    private func requireNamedCommand(_ claim: MusicUserCommandClaim, cancellation: MusicIntentCancellation,
                                     unchangedQueue: Bool = true) throws {
        try musicIntentCommands.requireOwnership(of: claim, in: musicCommandContext, cancellation: cancellation)
        guard isCurrentMusicCommand(claim, unchangedQueue: unchangedQueue) else { throw MusicIntentError.contextChanged }
    }

    func setIntentEqualizerEnabled(_ enabled: Bool, contextID: UUID) throws {
        try Task.checkCancellation()
        guard contextID == epoch else { throw MusicIntentError.contextChanged }
        guard canUseSelectedLibrary, deviceLibraryID != nil else { throw MusicIntentError.chooseDeviceLibrary }
        guard playback.equalizerProfiles.isLoaded,
              let claim = admitMusicCommand(.equalizerEnabled(enabled), eligible: true),
              isCurrentMusicCommand(claim, unchangedQueue: true) else { throw MusicIntentError.equalizerNotReady }
        playback.updateEqualizer(MusicIntentCatalog.equalizerSettings(playback.equalizerSettings, enabled: enabled))
    }

    private func intentPause() throws {
        guard let claim = admitQueueCommand(.pause), isCurrentMusicCommand(claim, unchangedQueue: true) else { throw IntegrationError.playbackUnavailable }
        playback.pause()
    }
    private func intentResume() throws {
        guard let claim = admitQueueCommand(.resume), isCurrentMusicCommand(claim, unchangedQueue: true),
              prepareAudioSession(), isCurrentMusicCommand(claim, unchangedQueue: true) else { throw IntegrationError.playbackUnavailable }
        if playback.playbackRequested { return }
        playback.resume()
    }
    private func intentAdvance(previous: Bool) async throws {
        guard let claim = admitQueueCommand(previous ? .previous : .next) else { throw IntegrationError.playbackUnavailable }
        let cancellation = MusicIntentCancellation()
        let child = Task { [weak self] in
            guard let self, !cancellation.isCancelled else { throw CancellationError() }
            guard self.isCurrentMusicCommand(claim, unchangedQueue: true) else { throw MusicIntentError.contextChanged }
            let dispatched = await self.advanceMusic(claim, cancellation: cancellation)
            if cancellation.isCancelled { throw CancellationError() }
            guard self.isCurrentMusicCommand(claim) else { throw IntegrationError.contentUnavailable }
            guard dispatched, self.musicIntentCommands.didDispatch(claim) else { throw IntegrationError.playbackUnavailable }
        }
        try await withTaskCancellationHandler {
            try await child.value
            try Task.checkCancellation()
        } onCancel: { [weak self] in
            cancellation.cancel()
            Task { @MainActor in self?.musicIntentCommands.retire(ifCurrent: claim) }
        }
    }

    /// The complete order and the library presentation the listener saw.
    /// Only a successful read can produce a page, including an empty one.
    struct PlaylistPage: Sendable {
        fileprivate let contextID: UUID
        let playlist: MusicPlaylist
        let entries: [PlaylistEntry]
    }

    enum PlaylistRead: Sendable {
        case loaded(PlaylistPage)
        case changed
        case failed(String)
    }

    /// A list may change while its membership is paged or a playback task
    /// waits for the main actor. Reordering other lists or editing a note is safe.
    func stillLists(_ selected: MusicPlaylist) -> Bool {
        guard selected.id.account == accountID else { return false }
        var found = false
        for item in libraryPlaylistChoices where item.id == selected.id {
            guard !found, item.hasSameListing(as: selected) else { return false }
            found = true
        }
        return found
    }

    /// A repeat has a new occurrence ID. A Plex playlist can span music
    /// sections of one server, but cannot change its server or listener.
    private func matchesPlaylistRows(_ entries: [PlaylistEntry], in selected: MusicPlaylist) -> Bool {
        selected.acceptsEntries(entries) && entries.allSatisfy { canPlay($0.track) }
    }

    func loadPlaylist(_ playlist: MusicPlaylist, for command: MusicUserCommandClaim? = nil) async -> PlaylistRead {
        guard !Task.isCancelled, stillLists(playlist) else { return .changed }
        let token = epoch
        let profileContext = plexProfileContext()
        do {
            let entries: [PlaylistEntry]
            if isDesignStudy {
                entries = playlist.entries
            } else {
                await downloadRetirementTask?.value
                guard token == epoch, !Task.isCancelled, stillLists(playlist) else { return .changed }
                if let command { try requireCurrentPlayback(command) }
                entries = try await plex.playlistEntries(playlist: playlist)
            }
            guard token == epoch, !Task.isCancelled, stillLists(playlist),
                  matchesPlaylistRows(entries, in: playlist) else { return .changed }
            return .loaded(.init(contextID: token, playlist: playlist, entries: entries))
        } catch {
            // Authentication revocation still belongs to the original profile.
            if recoverLockedHomeProfile(error, context: profileContext) { return .changed }
            guard token == epoch, !Task.isCancelled, stillLists(playlist) else { return .changed }
            return .failed(safeMessage(error))
        }
    }

    /// A row identifies a playlist occurrence, even if the recording appears twice.
    @discardableResult
    func requestPlaylistPlayback(_ page: PlaylistPage, startingAt row: PlaylistEntry? = nil) -> Task<Bool, Never>? {
        guard page.contextID == epoch, stillLists(page.playlist) else { return nil }
        let index: Int
        if let row {
            guard let position = page.entries.firstIndex(of: row) else { return nil }
            index = position
        } else {
            index = 0
        }
        let tracks = page.entries.map(\.track)
        guard let claim = admitPlay(tracks, startingAtIndex: index, expectedContextID: page.contextID) else { return nil }
        return Task { @MainActor [weak self] in
            guard let self, self.stillLists(page.playlist) else { return false }
            return await self.playAdmitted(tracks, startingAtIndex: index, claim: claim) {
                self.stillLists(page.playlist)
            }
        }
    }

    /// Captures old handles before clearing presentation. A new context waits this complete drain.
    private func retireDownloadLifetime(hidePresentation: Bool) {
        if !hidePresentation, let operation = storedDownloadedPlaylistOperation,
           operation.id == activeDownloadID {
            storedDownloadedPlaylistOperation = .init(id: operation.id, context: operation.context,
                sourceID: operation.sourceID, collectionID: operation.collectionID, title: operation.title,
                phase: .cancelled, totalDistinctItems: operation.totalDistinctItems,
                outcomes: operation.outcomes, message: "Cancelled. Any originals already saved remain available.")
        }
        downloadGeneration = UUID()
        downloadCancellation?.cancel()
        let lifetime = downloadLifetimeTask, child = downloadTask, previous = downloadRetirementTask
        lifetime?.cancel(); child?.cancel()
        downloadRetirementTask = Task {
            await previous?.value
            await lifetime?.value
            _ = try? await child?.value
        }
        downloadLifetimeTask = nil; downloadTask = nil; downloadCancellation = nil
        activeDownloadID = nil; cancellationRequestedDownloadID = nil; transferSummary = nil
        storedDownloadOperation = nil
        if hidePresentation {
            downloadsReadID = UUID(); downloadedPlaylistsReadID = UUID()
            storedDownloadsSnapshot = nil; storedDownloadedPlaylists = nil
            storedDownloadedPlaylistOperation = nil; pendingPlaylistDrafts = [:]
        }
    }

    private func beginDownload(context: DownloadsContext, collectionID: String? = nil,
                               permitsRetiredCollection: Bool = false, title: String) -> DownloadClaim? {
        guard context == downloadsContext, canUseSelectedLibrary, !musicNeedsReopen, activeDownloadID == nil,
              transferSummary == nil, !Task.isCancelled,
              permitsRetiredCollection || collectionID.map({
                  !retiredPlaylists.contains(.init(account: context.accountID, collectionID: $0))
              }) != false else { return nil }
        let claim = DownloadClaim(id: UUID(), context: context, generation: downloadGeneration,
            collectionID: collectionID, permitsRetiredCollection: permitsRetiredCollection,
            cancellation: MusicIntentCancellation())
        activeDownloadID = claim.id; downloadCancellation = claim.cancellation
        cancellationRequestedDownloadID = nil; transferSummary = title
        return claim
    }

    private func matchesDownload(_ claim: DownloadClaim, allowCancellation: Bool = false) -> Bool {
        guard activeDownloadID == claim.id, claim.generation == downloadGeneration,
              claim.context == downloadsContext,
              claim.permitsRetiredCollection || claim.collectionID.map({
                  !retiredPlaylists.contains(.init(account: claim.context.accountID, collectionID: $0))
              }) != false else { return false }
        return allowCancellation || (!Task.isCancelled && !claim.cancellation.isCancelled &&
            cancellationRequestedDownloadID != claim.id)
    }

    private func checkDownload(_ claim: DownloadClaim) throws {
        guard matchesDownload(claim) else { throw CancellationError() }
    }

    private func finishDownload(_ claim: DownloadClaim) {
        guard activeDownloadID == claim.id else { return }
        activeDownloadID = nil; transferSummary = nil; downloadTask = nil; downloadLifetimeTask = nil
        cancellationRequestedDownloadID = nil; storedDownloadOperation = nil; downloadCancellation = nil
    }

    private func awaitDownload(_ task: Task<Void, Never>, claim: DownloadClaim) async {
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            claim.cancellation.cancel(); task.cancel()
        }
    }

    /// Cancellation is an intent. The slot is not released until its entire lifetime settles.
    @discardableResult
    func cancelDownload(operation: DownloadOperationSnapshot) -> Bool {
        guard operation.context == downloadsContext, activeDownloadID == operation.id,
              let current = storedDownloadOperation, current.id == operation.id,
              current.context == operation.context else { return false }
        requestDownloadCancellation(operationID: operation.id)
        return true
    }

    @discardableResult
    func cancelDownloadedPlaylist(operation: DownloadedPlaylistOperation) -> Bool {
        guard operation.context == downloadsContext, activeDownloadID == operation.id,
              storedDownloadedPlaylistOperation?.id == operation.id else { return false }
        requestDownloadCancellation(operationID: operation.id)
        return true
    }

    private func requestDownloadCancellation(operationID: UUID) {
        guard activeDownloadID == operationID else { return }
        cancellationRequestedDownloadID = operationID
        downloadCancellation?.cancel(); downloadLifetimeTask?.cancel(); downloadTask?.cancel()
        if let operation = storedDownloadOperation { publishDownloadOperation(operation, phase: .cancellationRequested) }
        if let operation = storedDownloadedPlaylistOperation, operation.id == operationID {
            publishPlaylistOperation(operation, phase: .cancellationRequested)
        }
    }

    private static let downloadedPlaylistPrefix = "downloaded-playlist:"

    /// Producer jobs can only retry their surviving whole capture, never become manual retentions.
    func canRetryDownload(jobID: UUID, context: DownloadsContext) -> Bool {
        guard canRequestOfflineOriginals, context == downloadsContext, transferSummary == nil,
              let job = downloadsSnapshot?.jobs.first(where: { $0.id == jobID }) else { return false }
        if job.retentionID.hasPrefix(Self.downloadedPlaylistPrefix) {
            guard [.failed, .cancelled].contains(job.state),
                  !retiredPlaylists.contains(.init(account: context.accountID, collectionID: job.retentionID)),
                  let saved = downloadedPlaylists?.snapshots.first(where: { $0.id == job.retentionID }) else { return false }
            return mayRetryPlaylist(saved, context: context)
        }
        return DownloadsFacadeAdmission.canonicalRetryTrack(job: job, tracks: tracks,
            account: context.accountID, server: context.serverID, library: context.libraryID) != nil
    }

    func retryDownload(jobID: UUID, context: DownloadsContext) async {
        guard canRequestOfflineOriginals else { return }
        guard context == downloadsContext, transferSummary == nil, let store, !Task.isCancelled else { return }
        await downloadRetirementTask?.value
        guard context == downloadsContext, transferSummary == nil, !Task.isCancelled else { return }
        let jobs = await store.downloadJobs(account: context.accountID)
        guard context == downloadsContext, transferSummary == nil, !Task.isCancelled,
              let job = jobs.first(where: { $0.id == jobID }), job.track.id.account == context.accountID else { return }
        if job.retentionID.hasPrefix(Self.downloadedPlaylistPrefix) {
            guard [.failed, .cancelled].contains(job.state) else { return }
            await retryDownloadedPlaylist(collectionID: job.retentionID, context: context)
            return
        }
        guard let canonical = DownloadsFacadeAdmission.canonicalRetryTrack(job: job, tracks: tracks,
            account: context.accountID, server: context.serverID, library: context.libraryID) else {
            error = "This transfer cannot be retried from the current music selection. Open its original library and refresh the song first."
            return
        }
        await download(canonical)
    }

    func download(_ track: Track) async {
        guard canRequestOfflineOriginals else { return }
        guard !isUsingDeviceLibrary, let store, track.id.account == accountID, !track.parts.isEmpty,
              let context = downloadsContext,
              let claim = beginDownload(context: context, title: "Downloading \(track.title)") else { return }
        let profile = plexProfileContext(), retirement = downloadRetirementTask
        let task = Task {
            defer { finishDownload(claim) }
            await retirement?.value
            do {
                try checkDownload(claim)
                _ = try await acquireOriginal(track, retention: retentionID(track.id), store: store, claim: claim)
            } catch {
                if recoverLockedHomeProfile(error, context: profile) { return }
                if matchesDownload(claim, allowCancellation: true), !Self.isDownloadCancellation(error) {
                    self.error = safeMessage(error)
                }
            }
            await reconcileDownloadFacts(claim)
        }
        downloadLifetimeTask = task
        await awaitDownload(task, claim: claim)
    }

    /// Both producers use the same Store, Original path and foreground slot. Local reuse verifies
    /// the digest and commits the requested reason before any Plex media request is issued.
    private func acquireOriginal(_ track: Track, retention: String, store: LibraryStore,
                                 claim: DownloadClaim) async throws -> DownloadedPlaylistOperation.ItemOutcome {
        try checkDownload(claim)
        guard track.id.account == claim.context.accountID, !track.parts.isEmpty else {
            throw LibraryStoreError.unplayable
        }
        storedDownloadOperation = .init(id: claim.id, context: claim.context, trackID: track.id,
            title: track.title, phase: .requestingOriginal, receivedBytes: 0, expectedBytes: nil)
        let records = await store.downloads(account: claim.context.accountID)
        try checkDownload(claim)
        var reused = false
        // Check the captured artifact and its digest in one Store turn. A replacement
        // must never gain this reason while we wait to resume on the main actor.
        let local = records.filter { $0.id == track.id }
        guard local.count <= 1 else { throw LibraryStoreError.invalidManifest }
        if track.parts.count == 1, let original = local.first, original.quality == .original,
           track.matchesDisplayedTrack(original.track), track.matchesRetainedOriginal(original.track, bytes: original.bytes) {
            do {
                try await store.retain(original: original, retentionID: retention)
                try checkDownload(claim)
                reused = true
            } catch LibraryStoreError.corruptFile {
                // An unchanged, damaged copy can still be repaired by an approved
                // download. A different or removed artifact needs a new action.
                let current = try await store.downloadsSnapshot(account: claim.context.accountID)
                try checkDownload(claim)
                guard current.offlineTracks.filter({ $0.id == track.id }) == [original] else {
                    throw LibraryStoreError.corruptFile
                }
            }
        }
        if !reused {
            let request = try await plex.mediaRequest(track: track, download: true)
            try checkDownload(claim)
            let part = track.parts[0], acquisition = originalAcquisition, cancellation = claim.cancellation
            let task = Task { [weak self] in
                try Task.checkCancellation()
                guard let self else { throw CancellationError() }
                try self.checkDownload(claim)
                return try await acquisition(store, track, part, request, retention, { [weak self] received, expected in
                    guard !cancellation.isCancelled else { return }
                    Task { @MainActor [weak self] in
                        guard !cancellation.isCancelled else { return }
                        self?.receiveDownloadProgress(received, expected: expected,
                            operationID: claim.id, context: claim.context)
                    }
                })
            }
            downloadTask = task
            if let operation = storedDownloadOperation { publishDownloadOperation(operation, phase: .transferringOrVerifying) }
            _ = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            if activeDownloadID == claim.id { downloadTask = nil }
            try checkDownload(claim)
        }
        if let operation = storedDownloadOperation { publishDownloadOperation(operation, phase: .savingArtwork) }
        if let operation = storedDownloadedPlaylistOperation, operation.id == claim.id {
            publishPlaylistOperation(operation, phase: .savingArtwork)
        }
        let imageRequest: AuthorizedRequest?
        do { imageRequest = try await plex.artworkRequest(track: track) }
        catch {
            try checkDownload(claim)
            if let failure = error as? PlexError, case .homeProfileSelectionRequired = failure { throw error }
            imageRequest = nil
        }
        try checkDownload(claim)
        let cover = await artwork?.retainArtwork(for: track, request: imageRequest, pixelSize: 1000) ?? false
        try checkDownload(claim)
        if !cover { status = "Music downloaded. The cover could not be saved for offline use." }
        return .init(id: track.id, result: reused ? .verifiedLocal : .acquiredOriginal,
            message: cover ? nil : "The cover could not be saved for offline use.", artworkSaved: cover)
    }

    private static func isDownloadCancellation(_ error: any Error) -> Bool {
        error is CancellationError || error as? MusicError == .cancelled
    }

    /// A cancelled caller still waits an uncancelled, read-only reconciliation child. Retirement
    /// owns that wait too; a retired context cannot start or publish these reads.
    private func reconcileDownloadFacts(_ claim: DownloadClaim) async {
        guard matchesDownload(claim, allowCancellation: true) else { return }
        let read = Task { @MainActor in
            guard self.matchesDownload(claim, allowCancellation: true) else { return }
            await self.readDownloads(context: claim.context)
            guard self.matchesDownload(claim, allowCancellation: true) else { return }
            await self.readDownloadedPlaylists(context: claim.context)
        }
        await read.value
    }

    /// Save only the order shown on this page. A completed empty read can be
    /// saved, but an interrupted read never produces a page.
    func captureDownloadedPlaylist(page: PlaylistPage, context: DownloadsContext) async {
        let playlist = page.playlist
        guard canRequestOfflineOriginals, page.contextID == epoch, stillLists(playlist),
              context == downloadsContext, playlist.id.account == context.accountID,
              playlist.id.server == context.serverID, playlist.id.library == context.libraryID, let store,
              let claim = beginDownload(context: context, title: "Saving \(playlist.title) for offline use") else { return }
        let profile = plexProfileContext(), retirement = downloadRetirementTask
        storedDownloadedPlaylistOperation = .init(id: claim.id, context: context, sourceID: playlist.id,
            collectionID: nil, title: playlist.title, phase: .readingMembership,
            totalDistinctItems: 0, outcomes: [], message: nil)
        let task = Task {
            defer { finishDownload(claim) }
            await retirement?.value
            do {
                try checkDownload(claim)
                let changed = MusicError.storage("This playlist changed. Open it again to review the new order before saving.")
                guard canRequestOfflineOriginals else { throw MusicError.forbidden }
                guard page.contextID == epoch, stillLists(playlist) else { throw changed }
                let draft: DownloadedPlaylistDraft
                // A cleanup error can follow publication. Reconciliation may already
                // show that copy even though the original Store call threw.
                if let pending = pendingPlaylistDrafts[playlist.id], pending.context == context,
                   downloadedPlaylists?.snapshots.contains(where: { $0.id == pending.id }) != true,
                   pending.page.contextID == page.contextID, playlist.hasSameListing(as: pending.page.playlist),
                   playlist.matchesDisplayedEntries(page.entries, fetched: pending.page.entries),
                   !retiredPlaylists.contains(.init(account: context.accountID, collectionID: pending.id)) {
                    // Retry the same unpublished capture with its original occurrence IDs.
                    draft = pending
                } else {
                    let entries = try await plex.playlistEntries(playlist: playlist)
                    try checkDownload(claim)
                    guard canRequestOfflineOriginals else { throw MusicError.forbidden }
                    guard page.contextID == epoch, stillLists(playlist),
                          playlist.matchesDisplayedEntries(page.entries, fetched: entries) else { throw changed }
                    var identities: [MediaID: Track] = [:]
                    for entry in page.entries {
                        guard entry.track.id.account == context.accountID,
                              entry.track.id.server == playlist.id.server,
                              !entry.track.id.library.isEmpty,
                              identities[entry.track.id].map({ $0.matchesDisplayedTrack(entry.track) }) != false else {
                            throw LibraryStoreError.invalidPlaylist
                        }
                        identities[entry.track.id] = entry.track
                    }
                    draft = .init(id: Self.downloadedPlaylistPrefix + UUID().uuidString, context: context,
                        page: page, occurrences: page.entries.map { .init(track: $0.track) }, savedAt: .now)
                    pendingPlaylistDrafts[playlist.id] = draft
                }
                let bound = DownloadClaim(id: claim.id, context: claim.context, generation: claim.generation,
                    collectionID: draft.id, permitsRetiredCollection: false, cancellation: claim.cancellation)
                try checkDownload(bound)
                storedDownloadedPlaylistOperation = .init(id: bound.id, context: context, sourceID: draft.sourceID,
                    collectionID: draft.id, title: draft.title, phase: .savingSnapshot,
                    totalDistinctItems: Set(draft.occurrences.map { $0.track.id }).count, outcomes: [], message: nil)
                _ = try await store.saveDownloadedPlaylistSnapshot(collectionID: draft.id, account: context.accountID,
                    title: draft.title, origin: .plex(draft.sourceID), occurrences: draft.occurrences, savedAt: draft.savedAt)
                // The snapshot is durable even when cancellation lands during the
                // write. A subsequent explicit capture must create its own copy.
                if let pending = pendingPlaylistDrafts[playlist.id], pending.id == draft.id, pending.context == context {
                    pendingPlaylistDrafts[playlist.id] = nil
                }
                try checkDownload(bound)
                await acquirePlaylist(draft.occurrences, store: store, claim: bound, profile: profile)
            } catch {
                if recoverLockedHomeProfile(error, context: profile) { return }
                publishPlaylistFailure(error, claim: claim)
            }
            await reconcileDownloadFacts(claim)
        }
        downloadLifetimeTask = task
        await awaitDownload(task, claim: claim)
    }

    private func mayRetryPlaylist(_ saved: DownloadedPlaylistSnapshot, context: DownloadsContext) -> Bool {
        guard saved.id.hasPrefix(Self.downloadedPlaylistPrefix), saved.collection.account == context.accountID,
              let origin = saved.collection.playlistOrigin, case .plex(let source) = origin,
              source.account == context.accountID, source.server == context.serverID,
              context.libraryID != nil else { return false }
        return saved.occurrences.allSatisfy { $0.track.id.account == context.accountID && $0.track.id.server == source.server }
    }

    func retryDownloadedPlaylist(collectionID: String, context: DownloadsContext) async {
        guard canRequestOfflineOriginals else { return }
        guard let store, collectionID.hasPrefix(Self.downloadedPlaylistPrefix),
              let claim = beginDownload(context: context, collectionID: collectionID, title: "Retrying saved playlist") else { return }
        let profile = plexProfileContext(), retirement = downloadRetirementTask
        let task = Task {
            defer { finishDownload(claim) }
            await retirement?.value
            do {
                try checkDownload(claim)
                let snapshots = try await store.downloadedPlaylistSnapshots(account: context.accountID)
                try checkDownload(claim)
                guard let saved = snapshots.first(where: { $0.id == collectionID }), mayRetryPlaylist(saved, context: context) else {
                    throw LibraryStoreError.missingPlaylist
                }
                let source: MediaID?
                if let origin = saved.collection.playlistOrigin, case .plex(let id) = origin { source = id } else { source = nil }
                storedDownloadedPlaylistOperation = .init(id: claim.id, context: context, sourceID: source,
                    collectionID: collectionID, title: saved.collection.title, phase: .transferring,
                    totalDistinctItems: Set(saved.occurrences.map { $0.track.id }).count, outcomes: [], message: nil)
                // Saved UUIDs/membership are authoritative. There is no remote membership refetch.
                await acquirePlaylist(saved.occurrences, store: store, claim: claim, profile: profile)
            } catch {
                if recoverLockedHomeProfile(error, context: profile) { return }
                publishPlaylistFailure(error, claim: claim)
            }
            await reconcileDownloadFacts(claim)
        }
        downloadLifetimeTask = task
        await awaitDownload(task, claim: claim)
    }

    private func acquirePlaylist(_ occurrences: [DownloadedPlaylistOccurrence], store: LibraryStore,
                                 claim: DownloadClaim, profile: PlexProfileContext) async {
        var seen: Set<MediaID> = []
        for occurrence in occurrences where seen.insert(occurrence.track.id).inserted {
            do {
                try checkDownload(claim)
                guard let collectionID = claim.collectionID else { throw LibraryStoreError.invalidScope }
                if let operation = storedDownloadedPlaylistOperation { publishPlaylistOperation(operation, phase: .transferring) }
                let outcome = try await acquireOriginal(occurrence.track, retention: collectionID, store: store, claim: claim)
                try checkDownload(claim)
                appendPlaylistOutcome(outcome, claim: claim)
            } catch {
                if recoverLockedHomeProfile(error, context: profile) { return }
                guard matchesDownload(claim, allowCancellation: true) else { return }
                if Self.isDownloadCancellation(error) || claim.cancellation.isCancelled {
                    publishPlaylistFailure(CancellationError(), claim: claim)
                    return
                }
                appendPlaylistOutcome(.init(id: occurrence.track.id, result: .unavailable,
                    message: safeMessage(error), artworkSaved: false), claim: claim)
            }
        }
        guard matchesDownload(claim), let operation = storedDownloadedPlaylistOperation else { return }
        let failed = operation.outcomes.contains { if case .unavailable = $0.result { return true }; return false }
        publishPlaylistOperation(operation, phase: failed ? .partial : .complete,
            message: failed ? "The playlist is saved. Some originals are unavailable; retry keeps its saved order." : nil)
    }

    private func appendPlaylistOutcome(_ outcome: DownloadedPlaylistOperation.ItemOutcome, claim: DownloadClaim) {
        guard matchesDownload(claim), let operation = storedDownloadedPlaylistOperation,
              operation.id == claim.id else { return }
        storedDownloadedPlaylistOperation = .init(id: operation.id, context: operation.context,
            sourceID: operation.sourceID, collectionID: operation.collectionID, title: operation.title,
            phase: operation.phase, totalDistinctItems: operation.totalDistinctItems,
            outcomes: operation.outcomes + [outcome], message: operation.message)
    }

    private func publishPlaylistOperation(_ operation: DownloadedPlaylistOperation,
                                          phase: DownloadedPlaylistOperation.Phase, message: String? = nil) {
        guard activeDownloadID == operation.id, operation.context == downloadsContext else { return }
        storedDownloadedPlaylistOperation = .init(id: operation.id, context: operation.context,
            sourceID: operation.sourceID, collectionID: operation.collectionID, title: operation.title,
            phase: phase, totalDistinctItems: operation.totalDistinctItems, outcomes: operation.outcomes,
            message: message)
    }

    private func publishPlaylistFailure(_ error: any Error, claim: DownloadClaim) {
        guard matchesDownload(claim, allowCancellation: true), let operation = storedDownloadedPlaylistOperation,
              operation.id == claim.id else { return }
        let cancelled = Self.isDownloadCancellation(error) || claim.cancellation.isCancelled
        publishPlaylistOperation(operation, phase: cancelled ? .cancelled : .failed,
            message: cancelled ? "Cancelled. Any originals already saved remain available." : safeMessage(error))
    }

    func retrySavedPlaylistRead(_ read: DownloadedPlaylistsPresentation) async {
        func eligible() -> Bool {
            guard !Task.isCancelled, !musicNeedsReopen, read.context == downloadsContext,
                  let current = downloadedPlaylists, current.readID == read.readID else { return false }
            return current.error != nil && !current.isRefreshing
        }
        guard eligible() else { return }
        await refreshDownloads(context: read.context)
        guard eligible() else { return }
        await refreshDownloadedPlaylists(context: read.context)
    }

    func refreshDownloadedPlaylists(context: DownloadsContext) async {
        guard context == downloadsContext, let store, !Task.isCancelled else { return }
        let retirement = downloadRetirementTask, generation = downloadGeneration
        await retirement?.value
        guard context == downloadsContext, generation == downloadGeneration, !Task.isCancelled else { return }
        await readDownloadedPlaylists(context: context, store: store)
    }

    private func readDownloadedPlaylists(context: DownloadsContext, store suppliedStore: LibraryStore? = nil) async {
        guard context == downloadsContext, let store = suppliedStore ?? store,
              !Task.isCancelled, !musicNeedsReopen else { return }
        let readID = UUID()
        downloadedPlaylistsReadID = readID
        let previous = downloadedPlaylists
        let snapshots = previous?.snapshots ?? []
        let confirmed = previous?.hasConfirmedListing == true
        storedDownloadedPlaylists = .init(context: context, readID: readID, snapshots: snapshots, isRefreshing: true,
            error: previous?.error, playbackNotice: previous?.playbackNotice, hasConfirmedListing: confirmed)
        defer {
            // A cancelled view task can leave the current read suspended at
            // the Store. Settle only this read and keep the last known facts.
            if context == downloadsContext, self.store === store, downloadedPlaylistsReadID == readID,
               storedDownloadedPlaylists?.readID == readID, storedDownloadedPlaylists?.isRefreshing == true {
                storedDownloadedPlaylists = .init(context: context, readID: readID, snapshots: snapshots, isRefreshing: false,
                    error: previous?.error ?? (confirmed ? nil : "Saved playlists didn’t finish loading."),
                    playbackNotice: previous?.playbackNotice, hasConfirmedListing: confirmed)
            }
        }
        do {
            let saved = try await store.downloadedPlaylistSnapshots(account: context.accountID)
            guard context == downloadsContext, self.store === store, downloadedPlaylistsReadID == readID,
                  !Task.isCancelled else { return }
            storedDownloadedPlaylists = .init(context: context, readID: readID, snapshots: saved, isRefreshing: false, error: nil)
        } catch {
            guard context == downloadsContext, self.store === store, downloadedPlaylistsReadID == readID,
                  !Task.isCancelled else { return }
            guard !(await requiresCatalogReopen(store, epoch: context.presentationID)),
                  context == downloadsContext, self.store === store, downloadedPlaylistsReadID == readID,
                  !Task.isCancelled else { return }
            storedDownloadedPlaylists = .init(context: context, readID: readID, snapshots: snapshots,
                isRefreshing: false, error: safeMessage(error), hasConfirmedListing: confirmed)
        }
    }

    func removeDownloadedPlaylist(collectionID: String, context: DownloadsContext) async {
        guard context == downloadsContext, !musicNeedsReopen, let store, collectionID.hasPrefix(Self.downloadedPlaylistPrefix), !Task.isCancelled else { return }
        // Permanent for this process; cold retry also requires a surviving Store collection.
        retiredPlaylists.insert(.init(account: context.accountID, collectionID: collectionID))
        pendingPlaylistDrafts = pendingPlaylistDrafts.filter { $0.value.id != collectionID }
        let previousOperation = downloadedPlaylistOperation
        retireDownloadLifetime(hidePresentation: false)
        guard let claim = beginDownload(context: context, collectionID: collectionID,
            permitsRetiredCollection: true, title: "Removing saved playlist") else { return }
        let retirement = downloadRetirementTask
        storedDownloadedPlaylistOperation = .init(id: claim.id, context: context,
            sourceID: previousOperation?.sourceID, collectionID: collectionID,
            title: previousOperation?.title ?? "Saved playlist", phase: .removing,
            totalDistinctItems: 0, outcomes: [], message: nil)
        let task = Task {
            defer { finishDownload(claim) }
            await retirement?.value
            do {
                try checkDownload(claim)
                let saved = try await store.downloadedPlaylistSnapshots(account: context.accountID)
                try checkDownload(claim)
                let removedTracks = saved.first(where: { $0.id == collectionID })?.collection.tracks ?? []
                let originalURLs = try await verifiedOriginalURLs(removedTracks, store: store, claim: claim)
                try checkDownload(claim)
                try await store.removeRetention(collectionID, account: context.accountID)
                try checkDownload(claim)
                try await releaseUnprotectedArtwork(removedTracks, originalURLs: originalURLs, store: store, claim: claim)
                try checkDownload(claim)
                if let operation = storedDownloadedPlaylistOperation { publishPlaylistOperation(operation, phase: .removed) }
            } catch {
                // A failed collector can follow committed removal. Fresh snapshots below are facts,
                // never a fabricated rollback or permission to restart this retired capture.
                publishPlaylistFailure(error, claim: claim)
            }
            await reconcileDownloadFacts(claim)
        }
        downloadLifetimeTask = task
        await awaitDownload(task, claim: claim)
    }

    private func verifiedOriginalURLs(_ tracks: [Track], store: LibraryStore, claim: DownloadClaim) async throws -> [MediaID: URL] {
        var result: [MediaID: URL] = [:]
        for track in tracks where result[track.id] == nil {
            try checkDownload(claim)
            if let url = try? await store.localURL(for: track.id) { result[track.id] = url }
            try checkDownload(claim)
        }
        return result
    }

    private func releaseUnprotectedArtwork(_ candidates: [Track], originalURLs: [MediaID: URL],
                                          store: LibraryStore, claim: DownloadClaim) async throws {
        let remaining = try await store.downloadsSnapshot(account: claim.context.accountID)
        try checkDownload(claim)
        let protected = Set(remaining.offlineTracks.map(\.id))
            .union(remaining.collections.flatMap { $0.tracks.map(\.id) })
        var seen: Set<MediaID> = []
        for track in candidates where seen.insert(track.id).inserted {
            try checkDownload(claim)
            // The current player and its real Store lease remain the existing pin authority.
            guard !protected.contains(track.id), currentTrack?.id != track.id, playbackLeaseIDs.isEmpty else { continue }
            // A leased unretained Original remains on disk. Unknown/missing pre-removal identity
            // is conservative too; a cached listing's absence never proves no remaining reason.
            guard let priorURL = originalURLs[track.id], !FileManager.default.fileExists(atPath: priorURL.path) else { continue }
            do {
                let retained = try await store.localURL(for: track.id)
                try checkDownload(claim)
                guard retained == nil else { continue }
            } catch {
                try checkDownload(claim)
                continue
            }
            await artwork?.releaseArtwork(for: track)
            try checkDownload(claim)
        }
    }

    private func mayContinueDownload(_ operationID: UUID, context: DownloadsContext) -> Bool {
        DownloadsFacadeAdmission.isCurrentOperation(operationID: operationID, activeOperationID: activeDownloadID,
            context: context, currentContext: downloadsContext,
            cancellationRequestedID: cancellationRequestedDownloadID,
            cancelled: Task.isCancelled || downloadCancellation?.isCancelled == true)
    }

    private func receiveDownloadProgress(_ received: Int64, expected: Int64?, operationID: UUID,
                                         context: DownloadsContext) {
        guard mayContinueDownload(operationID, context: context),
              let operation = storedDownloadOperation, operation.id == operationID,
              operation.context == context, case .transferringOrVerifying = operation.phase,
              DownloadsFacadeAdmission.acceptsProgress(received: received, expected: expected, previousReceived: operation.receivedBytes) else { return }
        storedDownloadOperation = DownloadOperationSnapshot(id: operation.id, context: operation.context,
            trackID: operation.trackID, title: operation.title, phase: operation.phase,
            receivedBytes: received, expectedBytes: expected)
    }

    private func publishDownloadOperation(_ operation: DownloadOperationSnapshot,
                                          phase: DownloadOperationSnapshot.Phase) {
        guard activeDownloadID == operation.id, operation.context == downloadsContext else { return }
        storedDownloadOperation = DownloadOperationSnapshot(id: operation.id, context: operation.context,
            trackID: operation.trackID, title: operation.title, phase: phase,
            receivedBytes: operation.receivedBytes, expectedBytes: operation.expectedBytes)
    }

    func removeDownload(_ track: Track, artifactID: UUID) async {
        guard !isUsingDeviceLibrary, let store, let context = downloadsContext,
              track.id.account == context.accountID, !Task.isCancelled,
              removableArtifact(for: track) == artifactID,
              let expected = downloadsSnapshot?.byRecording[track.id], expected.artifactID == artifactID else { return }
        if currentTrack?.id == track.id { error = "Choose another track before removing its downloaded file."; return }
        retireDownloadLifetime(hidePresentation: false)
        guard let claim = beginDownload(context: context, title: "Removing \(track.title)") else { return }
        let retirement = downloadRetirementTask
        let task = Task {
            defer { finishDownload(claim) }
            await retirement?.value
            do {
                try checkDownload(claim)
                let originalURLs = try await verifiedOriginalURLs([track], store: store, claim: claim)
                try checkDownload(claim)
                guard removableArtifact(for: track) == artifactID else { throw CancellationError() }
                try await store.removeRetention(retentionID(track.id), account: context.accountID, matching: expected)
                try checkDownload(claim)
                try await releaseUnprotectedArtwork([track], originalURLs: originalURLs, store: store, claim: claim)
            } catch {
                if matchesDownload(claim, allowCancellation: true), !Self.isDownloadCancellation(error) {
                    self.error = safeMessage(error)
                }
            }
            await reconcileDownloadFacts(claim)
        }
        downloadLifetimeTask = task
        await awaitDownload(task, claim: claim)
    }

    func artworkData(for track: Track, pixels: Int = 600) async -> Data? {
        if isDesignStudy { return nil }
        guard canUseSelectedLibrary else { return nil }
        let token = epoch
        await downloadRetirementTask?.value
        guard token == epoch, !Task.isCancelled else { return nil }
        if let library = deviceLibraryID {
            guard let record = localRecord(for: track), let identity = localArtworkIdentity(record), let artwork, let store else { return nil }
            if let cached = await artwork.imageData(forLocal: identity, data: nil, pixelSize: pixels) {
                return token == epoch && deviceLibraryID == library && !Task.isCancelled ? cached : nil
            }
            guard token == epoch, deviceLibraryID == library, !Task.isCancelled else { return nil }
            let embedded = try? await store.localMusicArtworkData(for: record.id, in: library)
            guard token == epoch, deviceLibraryID == library, !Task.isCancelled else { return nil }
            let data = await artwork.imageData(forLocal: identity, data: embedded, pixelSize: pixels)
            return token == epoch && deviceLibraryID == library && !Task.isCancelled ? data : nil
        }
        if let current = playback.currentEntry, current.track == track,
           let reference = current.listeningReference, let active = personalQueue, canControl(current) {
            return await personalArtwork(reference: reference, track: track, context: active.context, pixels: pixels)
        }
        guard track.id.account == accountID else { return nil }
        if let data = await artwork?.imageData(for: track, request: nil, pixelSize: pixels) { return token == epoch ? data : nil }
        guard !offlineTracks.contains(where: { $0.id == track.id }) else { return nil }
        let profileContext = plexProfileContext()
        let request: AuthorizedRequest?
        do { request = try await plex.artworkRequest(track: track) }
        catch {
            if recoverLockedHomeProfile(error, context: profileContext) { return nil }
            request = nil
        }
        guard token == epoch else { return nil }
        let data = await artwork?.imageData(for: track, request: request, pixelSize: pixels)
        return token == epoch ? data : nil
    }

    /// Downloads browsing never authorizes image HTTP, including unavailable saved occurrences.
    func downloadedPlaylistArtworkData(for track: Track, context: DownloadsContext, pixels: Int = 600) async -> Data? {
        guard context == downloadsContext, track.id.account == context.accountID, !Task.isCancelled else { return nil }
        let retirement = downloadRetirementTask, generation = downloadGeneration
        await retirement?.value
        guard context == downloadsContext, generation == downloadGeneration, !Task.isCancelled else { return nil }
        let data = await artwork?.imageData(for: track, request: nil, pixelSize: pixels)
        guard context == downloadsContext, generation == downloadGeneration,
              track.id.account == context.accountID, !Task.isCancelled else { return nil }
        return data
    }

    /// Selection owns the atmosphere; a slow cover from a previous album cannot replace it.
    func selectArtwork(for track: Track) async {
        guard canUseSelectedLibrary, !Task.isCancelled else { return }
        if let entry = playback.currentEntry, entry.track == track, let reference = entry.listeningReference {
            let generation = UUID()
            paletteGeneration = generation
            // An imported song in a personal queue is deliberately outside
            // the signed-in catalogue. Use only its verified local artwork.
            ambientPalette = nil
            guard let active = personalQueue, canControl(entry),
                  let data = await personalArtwork(reference: reference, track: track, context: active.context, pixels: 360),
                  !Task.isCancelled, generation == paletteGeneration,
                  personalQueue?.id == active.id, playback.currentEntry == entry else { return }
            let palette = await ArtworkPaletteExtractor.extract(from: data, source: track.id)
            guard !Task.isCancelled, generation == paletteGeneration,
                  personalQueue?.id == active.id, playback.currentEntry == entry, canControl(entry) else { return }
            ambientPalette = palette
            return
        }
        guard isUsingDeviceLibrary ? localRecord(for: track) != nil : track.id.account == accountID else { return }
        let generation = UUID()
        paletteGeneration = generation
        let accountEpoch = epoch
        let palette: ArtworkPalette?
        #if DEBUG
        if isDesignStudy, let data = DesignStudy.artworkData(for: track) {
            palette = await ArtworkPaletteExtractor.extract(from: data, source: track.id)
        } else {
            palette = await loadPalette(for: track)
        }
        #else
        palette = await loadPalette(for: track)
        #endif
        guard generation == paletteGeneration, accountEpoch == epoch, !Task.isCancelled,
              isUsingDeviceLibrary ? localRecord(for: track) != nil : track.id.account == accountID else { return }
        ambientPalette = palette
    }

    private func loadPalette(for track: Track) async -> ArtworkPalette? {
        guard let artwork else { return nil }
        let context = epoch
        if let library = deviceLibraryID {
            guard let record = localRecord(for: track), let identity = localArtworkIdentity(record), let store else { return nil }
            if let palette = await artwork.palette(forLocal: identity, source: track.id, data: nil) {
                return context == epoch && deviceLibraryID == library && !Task.isCancelled ? palette : nil
            }
            guard context == epoch, deviceLibraryID == library, !Task.isCancelled else { return nil }
            let embedded = try? await store.localMusicArtworkData(for: record.id, in: library)
            guard context == epoch, deviceLibraryID == library, !Task.isCancelled else { return nil }
            let palette = await artwork.palette(forLocal: identity, source: track.id, data: embedded)
            return context == epoch && deviceLibraryID == library && !Task.isCancelled ? palette : nil
        }
        guard track.id.account == accountID, !requiresProfileSelection else { return nil }
        if let cached = await artwork.palette(for: track, request: nil) { return cached }
        guard context == epoch, !Task.isCancelled else { return nil }
        guard !offlineTracks.contains(where: { $0.id == track.id }) else { return nil }
        let profileContext = plexProfileContext()
        let request: AuthorizedRequest?
        do { request = try await plex.artworkRequest(track: track) }
        catch {
            if recoverLockedHomeProfile(error, context: profileContext) { return nil }
            request = nil
        }
        guard context == epoch, !Task.isCancelled else { return nil }
        return await artwork.palette(for: track, request: request)
    }

    private func localArtworkIdentity(_ record: LocalMusicRecord) -> LocalArtworkIdentity? {
        guard let revision = record.artwork?.sha256 else { return nil }
        return LocalArtworkIdentity(libraryID: record.id.libraryID.rawValue,
                                    recordingID: record.id.rawValue, artworkRevision: revision)
    }

    private static let pendingRemovalMessage = "Plex could not be disconnected. Device music is still available. Retry removing the saved connection before signing in again."

    func signOut() {
        guard !isDesignStudy, !isSignedOutStudy, !isDisconnecting, signOutTask == nil else { return }
        let priorAccount = accountID
        if isUsingDeviceLibrary {
            if requiresProfileSelection { cancelProfileUnlock() }
            cancelSignIn()
        } else {
            _ = resetSelectedMusicContext()
            preferences.removeObject(forKey: "selectedDeviceLibraryID")
        }
        authorizationAccountID = nil
        homeMembers = []
        selectedProfileName = nil
        requiresProfileSelection = false
        profileError = nil
        connectionError = nil
        preferences.removeObject(forKey: "selection")
        isDisconnecting = true
        preferences.set(true, forKey: "logoutPending")
        IntegrationBridge.shared.notifyLibraryChanged()
        let profileCancellation = profileCancellationTask
        let authenticationCancellation = authenticationCancellationTask
        signOutTask = Task { [plex, artwork] in
            defer { self.isDisconnecting = false; self.signOutTask = nil }
            await profileCancellation?.value
            await authenticationCancellation?.value
            do {
                try await plex.signOut()
                preferences.set(false, forKey: "logoutPending")
                if self.transientError == Self.pendingRemovalMessage { self.transientError = nil }
            } catch {
                self.connectionError = Self.pendingRemovalMessage
            }
            if let priorAccount { await artwork?.clear(account: priorAccount) }
        }
    }

    var removalNeedsRetry: Bool {
        !isDisconnecting && preferences.bool(forKey: "logoutPending")
    }

    /// A failed credential-removal intent cannot authorize leaving a working device library.
    private func admitPlexContextChange() -> Bool {
        guard !preferences.bool(forKey: "logoutPending") else {
            authorizationAccountID = nil
            connectionError = Self.pendingRemovalMessage
            return false
        }
        return !Task.isCancelled
    }

    /// Uses only an already verified Plex Home identity; persisted selection is insufficient.
    private func activateVisualizerPreferences(for profile: PlexProfileSession?) {
        guard let profile, profile.authorizationAccountID == authorizationAccountID,
              profile.profileID == accountID, !requiresProfileSelection else {
            visualizerPreferences.switchScope(nil)
            return
        }
        visualizerPreferences.switchScope(PrismVisualizerPreferences.scopeID(
            authorizationAccountID: profile.authorizationAccountID, profileID: profile.profileID))
    }

    /// Refreshes retained records, jobs and ordered collections from one Store manifest read.
    func refreshDownloads(context: DownloadsContext) async {
        guard context == downloadsContext, let store, !Task.isCancelled else { return }
        let retirement = downloadRetirementTask, generation = downloadGeneration
        await retirement?.value
        guard context == downloadsContext, generation == downloadGeneration, !Task.isCancelled else { return }
        await readDownloads(context: context, store: store)
    }

    private func readDownloads(context: DownloadsContext, store suppliedStore: LibraryStore? = nil) async {
        guard context == downloadsContext, let store = suppliedStore ?? store,
              !Task.isCancelled, !musicNeedsReopen else { return }
        let readID = UUID()
        downloadsReadID = readID
        do {
            let stored = try await store.downloadsSnapshot(account: context.accountID)
            guard isCurrentDownloadsRead(readID, context: context) else { return }
            guard stored.account == context.accountID,
                  stored.offlineTracks.allSatisfy({ $0.id.account == context.accountID }),
                  stored.jobs.allSatisfy({ $0.track.id.account == context.accountID }),
                  stored.collections.allSatisfy({ collection in
                      collection.account == context.accountID &&
                          collection.tracks.allSatisfy { $0.id.account == context.accountID }
                  }) else { return }
            var byRecording = [MediaID: OfflineTrack](minimumCapacity: stored.offlineTracks.count)
            var individual = Set<UUID>()
            for item in stored.offlineTracks {
                guard byRecording.updateValue(item, forKey: item.id) == nil else { return }
                if stored.retains(item.artifactID, for: retentionID(item.id)) { individual.insert(item.artifactID) }
            }
            let snapshot = DownloadsSnapshot(context: context, readID: readID,
                records: stored.offlineTracks, byRecording: byRecording, individualArtifacts: individual,
                jobs: stored.jobs, collections: stored.collections,
                protectedBytes: stored.protectedBytes)
            // One actor read; files can still change and playback still needs a verified Store lease.
            storedDownloadsSnapshot = snapshot
            offlineTracks = snapshot.records.compactMap(\.retainedEdition)
            downloadedBytes = snapshot.retainedBytes
            IntegrationBridge.shared.notifyLibraryChanged()
        } catch {
            guard isCurrentDownloadsRead(readID, context: context), self.store === store,
                  !(error is CancellationError), error as? MusicError != .cancelled,
                  !(await requiresCatalogReopen(store, epoch: context.presentationID)),
                  isCurrentDownloadsRead(readID, context: context), self.store === store else { return }
            self.error = safeMessage(error)
        }
    }

    private func isCurrentDownloadsRead(_ readID: UUID, context: DownloadsContext) -> Bool {
        DownloadsFacadeAdmission.isCurrentRead(readID: readID, latestReadID: downloadsReadID,
            context: context, currentContext: downloadsContext, cancelled: Task.isCancelled)
    }

    private func reloadOffline() async {
        #if DEBUG
        if isDesignStudy {
            // Preserve the existing labelled study's retained flat list. It is not a Plex-job facade.
            guard !isUsingDeviceLibrary, !requiresProfileSelection, let accountID, let store else { return }
            let context = epoch, profile = profileGeneration, readID = UUID()
            downloadsReadID = readID
            let records = await store.downloads(account: accountID)
            guard isDesignStudy, context == epoch, profile == profileGeneration,
                  downloadsReadID == readID, self.accountID == accountID, !Task.isCancelled else { return }
            offlineTracks = records.map(\.track)
            downloadedBytes = records.reduce(0) { $0 + $1.bytes }
            IntegrationBridge.shared.notifyLibraryChanged()
            return
        }
        #endif
        guard let context = downloadsContext else { return }
        await refreshDownloads(context: context)
        guard context == downloadsContext, !Task.isCancelled else { return }
        await refreshDownloadedPlaylists(context: context)
    }

    func persistQueue() async {
        await enqueueQueueSave()?.value
    }

    @discardableResult
    private func enqueueQueueSave() -> Task<Void, Never>? {
        guard !restoringQueue, canUseSelectedLibrary, let store else { return persistenceTask }
        if let active = personalQueue, isPersonalQueue {
            guard active.context == personalPlaylistContext else { return persistenceTask }
            do {
                let session = queue.isEmpty ? nil : try playback.listeningSession(owner: active.context.owner)
                let write = personalPlaylists.save(session, in: active.context)
                if let write { persistenceTask = write }
                return write ?? persistenceTask
            } catch {
                personalPlaylists.recordCaptureFailure(in: active.context)
                self.error = "Couldn’t save this queue. Review the songs in Personal playlists."
                return persistenceTask
            }
        }
        guard !isPersonalQueue else { return persistenceTask }
        personalQueue = nil
        let destination: QueueSaveDestination
        if let library = deviceLibraryID, deviceRegistryValidated {
            destination = .device(library)
        } else if let accountID, !requiresProfileSelection {
            destination = .plex(accountID)
        } else { return persistenceTask }
        let snapshot = playback.snapshot
        // A newly selected library has no queue until playback starts or
        // restoration completes. Never overwrite the account's departing
        // queue with that placeholder. A deliberate clear (or a retry of
        // that clear) must still reach storage.
        guard !snapshot.entries.isEmpty || lastSavedQueue != nil ||
                pendingQueueWrites[destination]?.snapshot.entries.isEmpty == true,
              snapshot != lastSavedQueue else { return persistenceTask }
        lastSavedQueue = snapshot
        let previous = persistenceTask, context = epoch
        let operation = UUID()
        pendingQueueWrites[destination] = (operation, snapshot)
        let task = Task { [weak self] in
            await previous?.value
            do {
                switch destination {
                case .device(let library): try await store.saveLocalMusicQueue(snapshot, in: library)
                case .plex(let account): try await store.saveQueue(snapshot, account: account)
                }
                guard let self, self.pendingQueueWrites[destination]?.operation == operation else { return }
                self.pendingQueueWrites[destination] = nil
                // Retire only the banner from this queue. A later alert, a new
                // library visit or another writer owns its own notification.
                if self.epoch == context, self.queueSaveIssue == destination { self.error = nil }
            } catch {
                guard let self, self.pendingQueueWrites[destination]?.operation == operation else { return }
                let scopeFailure = error as? LocalMusicImportError == .invalidLibrary ||
                    error as? LibraryStoreError == .invalidScope || error as? LibraryStoreError == .unsafeMetadata
                if scopeFailure { self.pendingQueueWrites[destination] = nil }
                guard context == self.epoch else { return }
                if self.lastSavedQueue == snapshot { self.lastSavedQueue = nil }
                self.error = "Your queue could not be saved on this device. Its current order is preserved in the app."
                self.queueSaveIssue = destination
            }
        }
        persistenceTask = task
        return task
    }

    private func retentionID(_ id: MediaID) -> String {
        "track:" + Self.stableID(id)
    }

    func configureSystemIntegrations() {
        IntegrationBridge.shared.configure(.init(
            isAuthorized: { [weak self] in self?.canUseSelectedLibrary ?? false },
            hasQueue: { [weak self] in !(self?.queue.isEmpty ?? true) },
            tracks: { [weak self] in
                guard let self else { return [] }
                return self.tracks.filter { self.canPlay($0) }.map(Self.integrationTrack)
            },
            offlineTracks: { [weak self] in self?.offlineTracks.map(Self.integrationTrack) ?? [] },
            playlists: { [weak self] in
                guard let self else { return [] }
                if let library = self.deviceLibraryID {
                    guard self.deviceCollection.libraryID == library, !self.deviceCollection.isLoading else { return [] }
                    return self.deviceCollection.playlists.compactMap { playlist in
                        guard playlist.id.libraryID == library else { return nil }
                        return IntegrationPlaylist(id: MusicIntentCatalog.playlistID(playlist.id),
                                                   title: playlist.title, trackCount: playlist.entries.count)
                    }
                }
                return self.libraryPlaylistChoices.map {
                    IntegrationPlaylist(id: Self.stableID($0.id), title: $0.title, trackCount: $0.totalCount ?? $0.entries.count)
                }
            },
            playTrack: { [weak self] id in
                guard let self, !self.isUsingDeviceLibrary else { throw IntegrationError.contentUnavailable }
                let libraryTrack = MusicIntentCatalog.selected(id, account: self.accountID, in: self.tracks)
                guard let track = libraryTrack ?? MusicIntentCatalog.selected(id, account: self.accountID, in: self.offlineTracks),
                      let claim = self.admitPlay([track]) else { throw IntegrationError.contentUnavailable }
                let selected = IntegrationTrack(displaying: track)
                try await self.performLegacyIntentTracks([track], claim: claim) { [weak self] in
                    guard let self, !self.isUsingDeviceLibrary, self.canPlay(track) else { return false }
                    // A library row cannot become a Downloads choice during audio activation.
                    let source = libraryTrack == nil ? self.offlineTracks : self.tracks
                    guard let current = source.first(where: { $0.id == track.id }) else { return false }
                    return IntegrationTrack(displaying: current) == selected
                }
            },
            playPlaylist: { [weak self] id in
                guard let self, !self.isUsingDeviceLibrary, self.canUseSelectedLibrary,
                      let playlist = MusicIntentCatalog.selected(id, account: self.accountID, in: self.playlists),
                      (playlist.totalCount ?? playlist.entries.count) > 0, self.stillLists(playlist),
                      let claim = self.admitMusicCommand(.namedPlaylist(id), eligible: true) else { throw IntegrationError.contentUnavailable }
                let read = await self.loadPlaylist(playlist, for: claim)
                try self.requireCurrentPlayback(claim)
                guard case let .loaded(page) = read, self.stillLists(playlist), !page.entries.isEmpty,
                      page.entries.count == (playlist.totalCount ?? playlist.entries.count) else {
                    throw IntegrationError.contentUnavailable
                }
                try await self.performLegacyIntentTracks(page.entries.map(\.track), claim: claim) { [weak self] in
                    self?.stillLists(playlist) == true
                }
            },
            pause: { [weak self] in
                guard let self else { throw IntegrationError.notReady }
                try self.intentPause()
            },
            resume: { [weak self] in
                guard let self else { throw IntegrationError.notReady }
                try self.intentResume()
            },
            next: { [weak self] in
                guard let self else { throw IntegrationError.notReady }
                try await self.intentAdvance(previous: false)
            },
            openDownloads: { [weak self] in self?.navigation.openDownloads() },
            routeRevision: { [weak self] in self?.navigation.routeRevision },
            ensureReady: { [weak self] in
                guard let self else { throw IntegrationError.notReady }
                await self.restore()
            },
            deviceLibraryContextID: { [weak self] in
                guard let self, self.isUsingDeviceLibrary else { return nil }
                return self.epoch
            },
            musicIntentCatalog: { [weak self] in
                guard let self else { throw IntegrationError.notReady }
                return try await self.musicIntentCatalog()
            },
            playScopedTrack: { [weak self] id, context in
                guard let self else { throw IntegrationError.notReady }
                try await self.playScopedTrack(id: id, contextID: context)
            },
            playAlbum: { [weak self] id, context in
                guard let self else { throw IntegrationError.notReady }
                try await self.playScopedAlbum(id: id, contextID: context)
            },
            playDevicePlaylist: { [weak self] id, context, session in
                guard let self else { throw IntegrationError.notReady }
                try await self.playScopedDevicePlaylist(id: id, contextID: context, playlistSessionID: session)
            },
            setEqualizerEnabled: { [weak self] enabled, context in
                guard let self else { throw IntegrationError.notReady }
                try self.setIntentEqualizerEnabled(enabled, contextID: context)
            },
            previous: { [weak self] in
                guard let self else { throw IntegrationError.notReady }
                try await self.intentAdvance(previous: true)
            },
            playDownloadedTrack: { [weak self] id in
                guard let self, !self.isUsingDeviceLibrary, self.canUseSelectedLibrary,
                      let track = MusicIntentCatalog.selected(id, account: self.accountID, in: self.offlineTracks),
                      let row = self.carPlayOfflineTrack(track),
                      let claim = self.admitPlay([track], playbackPolicy: .downloadedOnly) else {
                    throw IntegrationError.contentUnavailable
                }
                if !self.isDesignStudy {
                    guard let context = self.downloadsContext, let store = self.store else {
                        throw IntegrationError.contentUnavailable
                    }
                    do {
                        try await row.verifyOriginal(in: store, account: context.accountID, matching: track)
                    } catch {
                        try self.requireCurrentPlayback(claim)
                        await self.refreshRejectedSelection(in: context, store: store, claim: claim)
                        try self.requireCurrentPlayback(claim)
                        throw IntegrationError.contentUnavailable
                    }
                    try self.requireCurrentPlayback(claim)
                    guard self.store === store, context == self.downloadsContext else {
                        throw IntegrationError.contentUnavailable
                    }
                }
                try await self.performLegacyIntentTracks([track], claim: claim, playbackPolicy: .downloadedOnly) { [weak self] in
                    self?.carPlayOfflineTrack(track) == row
                }
            },
            presentationID: { [weak self] in self?.epoch },
            devicePlaylistSessionID: { [weak self] in self?.deviceCollection.librarySessionID },
            browseRows: { [weak self] limit in self?.carPlayRows(limit: limit) ?? .init() },
            listeningSource: { [weak self] in self?.carPlayListening() },
            playSavedPlaylist: { [weak self] row in
                guard let self else { throw IntegrationError.notReady }
                try await self.playCarPlayPlaylist(row)
            },
            commandRevision: { [weak self] in self?.musicIntentCommands.revision }
        ))
        libraryObservationID = UUID()
        observeCarPlayCatalogue(libraryObservationID)
        observeCarPlayLibrary(libraryObservationID)
        lastIntegratedQueueAvailability = !queue.isEmpty
        if let playbackObserverID { playback.removeStateObserver(playbackObserverID) }
        playbackObserverID = playback.addStateObserver { [weak self] in
            guard let self else { return }
            self.personalPlaylists.cancelVerificationIfQueueChanged(self.playback.queueRevisionID)
            if let validation = self.savedValidation, validation.queueRevisionID != self.playback.queueRevisionID {
                self.cancelSavedValidation()
            }
            if self.playback.phase == .idle { self.releaseDetachedPlaybackLease() }
            self.synchronizeLyrics()
            self.enqueueQueueSave()
            let available = !self.queue.isEmpty
            if available != self.lastIntegratedQueueAvailability {
                self.lastIntegratedQueueAvailability = available
                IntegrationBridge.shared.notifyLibraryChanged()
            }
        }
    }

    private func observeCarPlayLibrary(_ observation: UUID) {
        withObservationTracking {
            _ = canUseSelectedLibrary
            _ = libraryPlaylistChoices
            _ = offlineTracks
            _ = downloadedPlaylists
            _ = downloadedPlaylistOperation?.phase
            _ = favouritesContext
            _ = storedFavouritesSnapshot?.revision
            _ = favouritesLoadState
            _ = listeningHistory.changeID
            _ = listeningHistory.isEnabled
            _ = listeningHistory.isAvailable
            _ = listeningHistory.isLoading
            _ = deviceCollection.playlists
            _ = deviceCollection.libraryID
            _ = deviceCollection.librarySessionID
            _ = deviceCollection.isLoading
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.libraryObservationID == observation else { return }
                self.observeCarPlayLibrary(observation)
                IntegrationBridge.shared.notifyLibraryChanged()
            }
        }
    }

    /// Invalidate only on catalogue changes. Playback position, meter levels and
    /// artwork updates must never trigger a catalogue scan or rebuild templates.
    private func observeCarPlayCatalogue(_ observation: UUID) {
        withObservationTracking {
            _ = tracks
            _ = deviceMusicProjection
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.libraryObservationID == observation else { return }
                self.observeCarPlayCatalogue(observation)
                IntegrationBridge.shared.listeningInputsChanged()
            }
        }
    }

    private func carPlayListening() -> CarPlayListening? {
        guard canUseSelectedLibrary, let context = favouritesContext else { return nil }
        let source: CarPlayListening.Source
        let historyAllowed: Bool
        switch context.scope {
        case .device(let library):
            guard library == deviceLibraryID, let projection = deviceMusicProjection,
                  projection.libraryID == library else { return nil }
            source = .device(library, projection)
            historyAllowed = listeningHistory.isEnabled && listeningHistory.isAvailable && !listeningHistory.isLoading
        case .plex(let person):
            guard !requiresProfileSelection, let server = selectedServer?.id, let library = selectedLibrary?.id else { return nil }
            source = .plex(person, server: server, library: library)
            historyAllowed = listeningHistory.hasPermission(for: person.personID)
        }
        let snapshot = favouritesLoadState == .loaded && storedFavouritesSnapshot?.scope == context.scope
            ? storedFavouritesSnapshot : nil
        guard snapshot?.recordingIDs.isEmpty == false || (historyAllowed && !listeningHistory.history.isEmpty) else { return nil }
        let identity = CarPlayListening.Identity(activation: context.activationID, favouritesRevision: snapshot?.revision,
                                                 historyRevision: historyAllowed ? listeningHistory.changeID : nil)
        return .init(identity: identity, source: source, tracks: tracks, favourites: snapshot?.recordingIDs ?? [],
                     history: historyAllowed ? listeningHistory.history : [:])
    }

    private func carPlayPlaylistRow(_ snapshot: DownloadedPlaylistSnapshot,
                                    in view: DownloadedPlaylistsPresentation) -> IntegrationSavedPlaylist? {
        guard acceptsSavedPlaylistActions(snapshot.id, context: view.context),
              snapshot.collection.account == view.context.accountID else { return nil }
        return .init(snapshot: snapshot, readID: view.readID)
    }

    private func carPlayCurrentPlaylist(_ row: IntegrationSavedPlaylist) -> DownloadedPlaylistSnapshot? {
        guard canUseSelectedLibrary, let view = downloadedPlaylists, view.readID == row.readID,
              let snapshot = view.snapshots.first(where: { $0.id == row.id }),
              carPlayPlaylistRow(snapshot, in: view) == row else { return nil }
        return snapshot
    }

    private func playCarPlayPlaylist(_ row: IntegrationSavedPlaylist) async throws {
        guard row.isValid, row.availableCount > 0, let store, let context = downloadsContext,
              let expected = carPlayCurrentPlaylist(row),
              matchesSavedOriginals(expected.occurrences.filter { expected.availableOccurrenceIDs.contains($0.id) }.map(\.track),
                                    in: expected),
              let claim = admitMusicCommand(.namedPlaylist(row.id), eligible: true) else {
            throw IntegrationError.contentUnavailable
        }
        let tracks: [Track]
        do {
            tracks = try await row.verifiedTracks(in: store, account: context.accountID, expected: expected)
        } catch {
            try requireCurrentPlayback(claim)
            if carPlayCurrentPlaylist(row) != nil {
                await refreshRejectedSelection(in: context, store: store, claim: claim, playlistID: row.id)
                try requireCurrentPlayback(claim)
            }
            throw IntegrationError.contentUnavailable
        }
        try requireCurrentPlayback(claim)
        guard context == downloadsContext, tracks.allSatisfy(canPlay) else { throw IntegrationError.contentUnavailable }
        try await performLegacyIntentTracks(tracks, claim: claim, playbackPolicy: .downloadedOnly) { [weak self] in
            guard let self else { return false }
            return self.store === store && context == self.downloadsContext && self.carPlayCurrentPlaylist(row) != nil
                && self.matchesSavedOriginals(tracks, in: expected)
        }
    }

    private func carPlayRows(limit: Int) -> IntegrationBridge.BrowseRows {
        guard canUseSelectedLibrary, limit > 0 else { return .init() }
        var rows = IntegrationBridge.BrowseRows()
        for track in tracks where canPlay(track) && (isUsingDeviceLibrary || !track.parts.isEmpty) {
            let original = isUsingDeviceLibrary ? deviceMusicProjection?.record(for: track.id) : nil
            rows.tracks.append(.init(displaying: track, original: original))
            if rows.tracks.count == limit { break }
        }
        if let library = deviceLibraryID {
            guard deviceCollection.libraryID == library, !deviceCollection.isLoading else { return rows }
            rows.playlists = deviceCollection.playlists.prefix(limit).compactMap { playlist in
                guard playlist.id.libraryID == library else { return nil }
                return .init(id: MusicIntentCatalog.playlistID(playlist.id),
                             title: playlist.title, trackCount: playlist.entries.count)
            }
        } else {
            if let view = downloadedPlaylists {
                rows.saved = view.snapshots.prefix(limit).compactMap { carPlayPlaylistRow($0, in: view) }
            }
            rows.offline = offlineTracks.prefix(limit).compactMap { carPlayOfflineTrack($0) }
            rows.playlists = libraryPlaylistChoices.prefix(limit).compactMap { playlist in
                guard playlist.id.account == accountID else { return nil }
                return .init(id: Self.stableID(playlist.id), title: playlist.title,
                             trackCount: playlist.totalCount ?? playlist.entries.count)
            }
        }
        return rows
    }

    private func carPlayOfflineTrack(_ track: Track) -> IntegrationTrack? {
        guard track.id.account == accountID else { return nil }
        #if DEBUG
        if isDesignStudy { return Self.integrationTrack(track) }
        #endif
        guard let artifactID = MusicIntentCatalog.selectedOriginalID(
            track, in: downloadsSnapshot?.byRecording[track.id]) else { return nil }
        var row = Self.integrationTrack(track)
        row.offlineArtifactID = artifactID
        return row
    }

    private static func integrationTrack(_ track: Track) -> IntegrationTrack {
        .init(id: stableID(track.id), title: track.title, artist: track.artist)
    }

    var currentLyricsRecording: LyricsRecording? {
        guard canUseSelectedLibrary, let track = currentTrack else { return nil }
        if isUsingDeviceLibrary { return localRecord(for: track)?.lyricsRecording }
        guard !requiresProfileSelection,
              track.id.account == accountID, let part = track.parts.first, !part.id.isEmpty else { return nil }
        return LyricsRecording(mediaID: track.id, sourcePartID: part.id)
    }

    var isLyricsLookupConfigured: Bool { lyricsProvider.isConfigured }

    /// Current authority may change before the playback observer publishes a new producer UUID.
    /// Native actions check this fresh projection as well as their captured producer identity.
    var isLyricsProducerCurrent: Bool {
        guard let capture = lyricsProducerCapture else { return false }
        return capture == currentLyricsCapture() && lyrics.contextID == capture.context
            && lyrics.recording == capture.recording
    }

    private func configureLyricsLookup() {
        _ = lyrics.configureLookup(provider: lyricsProvider, enabled: findLyricsAutomatically,
                                   online: findLyricsAutomatically, context: lyrics.contextID)
    }

    private func currentLyricsCapture() -> LyricsProducerCapture? {
        guard let recording = currentLyricsRecording, let track = currentTrack else { return nil }
        let local = isUsingDeviceLibrary ? localRecord(for: track) : nil
        return LyricsProducerCapture(presentation: epoch, profile: profileGeneration,
            sourceGeneration: sourceGeneration, authorizationAccount: playbackAuthorization,
            account: accountID, server: selectedServer?.id, library: selectedLibrary?.id,
            deviceLibrary: deviceLibraryID, musicStore: store.map(ObjectIdentifier.init),
            suppliedStore: lyricsStore.map(ObjectIdentifier.init), context: lyrics.contextID,
            recording: recording, occurrence: playback.currentEntryID,
            title: isUsingDeviceLibrary ? local?.metadata.title : track.title,
            artist: isUsingDeviceLibrary ? local?.metadata.artist : track.artist,
            album: isUsingDeviceLibrary ? local?.metadata.album : track.album,
            durationBits: (isUsingDeviceLibrary ? local?.duration : track.duration)?.bitPattern,
            localID: local?.id, originalSHA256: local?.originalSHA256,
            embeddedReference: local?.embeddedLyrics)
    }

    private func isCurrentLyricsProducer(_ capture: LyricsProducerCapture, operation: UUID) -> Bool {
        !Task.isCancelled && lyricsProducerID == operation
            && lyricsProducerCapture == capture && isLyricsProducerCurrent
    }

    private func synchronizeLyrics() {
        let recording = currentLyricsRecording
        lyrics.activate(recording, store: recording == nil ? nil : lyricsStore)
        configureLyricsLookup()
        let capture = currentLyricsCapture()
        guard capture != lyricsProducerCapture else { return }
        embeddedLyricsTask?.cancel(); embeddedLyricsTask = nil
        lyricsProducerID = UUID()
        lyricsProducerCapture = capture
        lyricsWorkID = nil; completedLyricsReceipt = nil; lyricsEmbeddedAttempted = false
        lyricsDiscoveryPhase = .waitingForSaved
        guard let capture else {
            _ = lyrics.setLookupDescriptor(nil, localResolutionSettled: false, context: lyrics.contextID)
            lyricsProvider.retire()
            return
        }
        _ = lyrics.setLookupDescriptor(capture.descriptor, localResolutionSettled: false,
                                       context: capture.context)
        let operation = lyricsProducerID
        observeLyricsLocalAuthority(capture, operation: operation)
        let work = UUID()
        lyricsWorkID = work
        embeddedLyricsTask = Task { [weak self] in
            guard let self, self.isCurrentLyricsProducer(capture, operation: operation) else { return }
            defer { self.finishLyricsWork(capture, operation: operation, work: work) }
            await self.lyrics.reload()
            guard self.isCurrentLyricsProducer(capture, operation: operation) else { return }
            // Only a genuine current receipt can resume discovery; a cancelled read stays nil.
        }
    }

    /// Watches local authority only. Provider arrival, display revision and elapsed time are not clocks.
    private func observeLyricsLocalAuthority(_ capture: LyricsProducerCapture, operation: UUID) {
        guard isCurrentLyricsProducer(capture, operation: operation) else { return }
        withObservationTracking {
            _ = sourceGeneration
            _ = lyrics.localResolution
            _ = lyrics.isLoading; _ = lyrics.isImporting; _ = lyrics.canImport
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !Task.isCancelled, self.lyricsProducerID == operation else { return }
                self.synchronizeLyrics()
                guard self.isCurrentLyricsProducer(capture, operation: operation) else { return }
                self.observeLyricsLocalAuthority(capture, operation: operation)
                self.resumeLyricsDiscovery(capture, operation: operation)
            }
        }
    }

    private func currentLyricsReceipt(_ capture: LyricsProducerCapture, operation: UUID) -> LyricsLocalResolution? {
        guard isCurrentLyricsProducer(capture, operation: operation),
              lyrics.canImport, !lyrics.isLoading, !lyrics.isImporting,
              let receipt = lyrics.localResolution, receipt.contextID == capture.context,
              receipt.recording == capture.recording else { return nil }
        return receipt
    }

    private func matchesLyricsReceipt(_ receipt: LyricsLocalResolution, capture: LyricsProducerCapture,
                                      operation: UUID) -> Bool {
        currentLyricsReceipt(capture, operation: operation) == receipt
    }

    private func resumeLyricsDiscovery(_ capture: LyricsProducerCapture, operation: UUID) {
        guard isCurrentLyricsProducer(capture, operation: operation) else { return }
        guard let receipt = currentLyricsReceipt(capture, operation: operation) else {
            completedLyricsReceipt = nil
            // An own final reload follows an already attempted embedded phase; do not repeat it.
            if lyricsDiscoveryPhase != .waitingForFinalSaved {
                lyricsEmbeddedAttempted = false
                lyricsDiscoveryPhase = .waitingForSaved
            }
            _ = lyrics.setLookupDescriptor(capture.descriptor, localResolutionSettled: false,
                                           context: capture.context)
            return
        }
        guard embeddedLyricsTask == nil else { return }
        if completedLyricsReceipt == receipt.revision { return }
        switch receipt.outcome {
        case .failed:
            // Failure is not saved absence. Keep the genuine error and forbid either fallback.
            completedLyricsReceipt = nil; lyricsDiscoveryPhase = .failed(receipt.revision)
            _ = lyrics.setLookupDescriptor(capture.descriptor, localResolutionSettled: false,
                                           context: capture.context)
        case .document:
            guard lyrics.document?.recording == capture.recording else { return }
            settleLyricsDiscovery(receipt, capture: capture, operation: operation)
        case .removed:
            guard lyrics.document == nil, lyrics.error == nil else { return }
            // Explicit removal is activation-local intent; never resurrect embedded text here.
            settleLyricsDiscovery(receipt, capture: capture, operation: operation)
        case .savedAbsent:
            guard lyrics.document == nil, lyrics.error == nil else { return }
            if capture.embeddedReference == nil || lyricsEmbeddedAttempted {
                settleLyricsDiscovery(receipt, capture: capture, operation: operation)
            } else {
                beginEmbeddedLyricsDiscovery(receipt, capture: capture, operation: operation)
            }
        }
    }

    private func settleLyricsDiscovery(_ receipt: LyricsLocalResolution, capture: LyricsProducerCapture,
                                       operation: UUID) {
        guard receipt.outcome != .failed, matchesLyricsReceipt(receipt, capture: capture, operation: operation),
              lyrics.error == nil else { return }
        completedLyricsReceipt = receipt.revision
        lyricsDiscoveryPhase = .settled(receipt.revision)
        _ = lyrics.setLookupDescriptor(capture.descriptor, localResolutionSettled: true,
                                       context: capture.context)
    }

    private func finishLyricsWork(_ capture: LyricsProducerCapture, operation: UUID, work: UUID) {
        guard isCurrentLyricsProducer(capture, operation: operation), lyricsWorkID == work else { return }
        lyricsWorkID = nil; embeddedLyricsTask = nil
        switch lyricsDiscoveryPhase {
        case .readingEmbedded, .committingEmbedded: lyricsDiscoveryPhase = .waitingForSaved
        default: break
        }
        resumeLyricsDiscovery(capture, operation: operation)
    }

    private func canCommitEmbeddedLyrics(_ receipt: LyricsLocalResolution, capture: LyricsProducerCapture,
                                        operation: UUID, work: UUID) -> Bool {
        matchesLyricsReceipt(receipt, capture: capture, operation: operation)
            && receipt.outcome == .savedAbsent && lyrics.document == nil && lyrics.error == nil
            && lyricsWorkID == work && lyricsDiscoveryPhase == .committingEmbedded(receipt.revision)
    }

    private func beginEmbeddedLyricsDiscovery(_ receipt: LyricsLocalResolution, capture: LyricsProducerCapture,
                                             operation: UUID) {
        guard matchesLyricsReceipt(receipt, capture: capture, operation: operation),
              receipt.outcome == .savedAbsent, let id = capture.localID, let library = capture.deviceLibrary,
              let store, let lyricsStore, embeddedLyricsTask == nil else { return }
        let work = UUID()
        lyricsWorkID = work; lyricsDiscoveryPhase = .readingEmbedded(receipt.revision)
        embeddedLyricsTask = Task { [weak self] in
            guard let self, self.isCurrentLyricsProducer(capture, operation: operation) else { return }
            defer { self.finishLyricsWork(capture, operation: operation, work: work) }
            do {
                let text = try await store.localMusicEmbeddedLyrics(for: id, in: library)
                guard self.matchesLyricsReceipt(receipt, capture: capture, operation: operation),
                      self.lyricsWorkID == work,
                      self.lyricsDiscoveryPhase == .readingEmbedded(receipt.revision) else { return }
                self.lyricsEmbeddedAttempted = true
                guard let text else {
                    self.settleLyricsDiscovery(receipt, capture: capture, operation: operation)
                    return
                }
                self.lyricsDiscoveryPhase = .committingEmbedded(receipt.revision)
                // This child owns only the Store commit, not the subsequent Session reload.
                // MainActor does not yield between creation and installing its invalidation fence.
                let commit = Task { [weak self] in
                    guard let self, self.canCommitEmbeddedLyrics(receipt, capture: capture,
                                                                operation: operation, work: work) else {
                        throw CancellationError()
                    }
                    try Task.checkCancellation()
                    return try await lyricsStore.saveEmbedded(text: text, recording: capture.recording, format: .plain)
                }
                withObservationTracking {
                    _ = self.lyrics.localResolution
                    _ = self.lyrics.canImport; _ = self.lyrics.isLoading; _ = self.lyrics.isImporting
                    _ = self.lyrics.contextID; _ = self.lyricsProducerID
                } onChange: {
                    // Will-change cancels synchronously BEFORE a manual mutation enqueues Store work.
                    // Captures only this Sendable handle; it never reads actor state or cancels a new phase.
                    commit.cancel()
                }
                _ = try await withTaskCancellationHandler {
                    try await commit.value
                } onCancel: { commit.cancel() }
                guard !commit.isCancelled,
                      self.canCommitEmbeddedLyrics(receipt, capture: capture, operation: operation, work: work) else { return }
            } catch is CancellationError {
                // Cancellation never certifies successful absence; a new genuine receipt may resume.
                return
            } catch {
                guard self.matchesLyricsReceipt(receipt, capture: capture, operation: operation),
                      self.lyricsWorkID == work else { return }
                // Invalid/missing embedded material or a concurrent saved-file collision requires
                // a genuine saved read; no supplied error is flattened and no import is overwritten.
                self.lyricsEmbeddedAttempted = true
            }
            guard self.matchesLyricsReceipt(receipt, capture: capture, operation: operation),
                  self.lyricsWorkID == work else { return }
            self.lyricsDiscoveryPhase = .waitingForFinalSaved
            await self.lyrics.reload()
            guard self.isCurrentLyricsProducer(capture, operation: operation),
                  self.lyricsWorkID == work else { return }
            // finishLyricsWork consumes the actual final receipt, or keeps nil unresolved.
        }
    }

    // MARK: - Favourites: one typed authority and ordered Store lane

    private func retireFavourites(preservingPrincipal: Bool = false) {
        storedFavouritesContext = nil; storedFavouritesSnapshot = nil
        favouritesReadID = nil; favouritesRefreshing = false
        favouritesLoadState = .unavailable; favouritesError = nil
        pendingFavouriteRecords = [:]; favouriteRecordErrors = [:]
        if !preservingPrincipal {
            personalQueue = nil
            personalPlaylists.retire()
            listeningHistory.activate(nil, store: nil)
            verifiedFavouritePrincipal = nil; favouritePrincipalGeneration = nil
        }
        // Do not cancel/drop the tail: an old dispatched Store commit must finish before a new read.
    }

    private func activateDeviceFavourites(library: DeviceLibraryID, presentation: UUID) {
        guard !Task.isCancelled, !isDesignStudy, presentation == epoch, deviceRegistryValidated,
              deviceLibraryID == library, deviceCollection.libraryID == library, store != nil else { return }
        installFavouritesContext(.device(library), deviceSession: deviceCollection.librarySessionID)
    }

    private func activatePlexFavourites(profile: PlexProfileSession, presentation: UUID, generation: UUID) {
        guard !Task.isCancelled, !isDesignStudy, !isUsingDeviceLibrary, !requiresProfileSelection,
              presentation == epoch, generation == profileGeneration,
              profile.authorizationAccountID == authorizationAccountID, profile.profileID == accountID,
              let principal = try? PlexListeningPrincipal(bootstrapAccountID: profile.authorizationAccountID,
                                                          personID: profile.profileID), store != nil else { return }
        verifiedFavouritePrincipal = principal; favouritePrincipalGeneration = generation
        activatePlexFavouriteSource()
    }

    private func activatePlexFavouriteSource() {
        guard !Task.isCancelled, !isDesignStudy, !isUsingDeviceLibrary, !requiresProfileSelection,
              let principal = verifiedFavouritePrincipal, favouritePrincipalGeneration == profileGeneration,
              principal.bootstrapAccountID == authorizationAccountID, principal.personID == accountID,
              store != nil else { return }
        if let current = storedFavouritesContext, isCurrentFavouritesContext(current) { return }
        installFavouritesContext(.plex(principal), deviceSession: nil)
    }

    private func installFavouritesContext(_ scope: FavouriteTrackScope, deviceSession: UUID?) {
        guard let store else { return }
        retireFavourites(preservingPrincipal: true)
        switch scope {
        case .device(let library): listeningHistory.activate(.device(library), store: store)
        case .plex(let person): listeningHistory.activate(.plex(person), store: store)
        }
        let storeID = ObjectIdentifier(store)
        if favouritesStoreID != storeID { favouritesRevisionFloor = nil }
        favouritesStoreID = storeID
        let context = FavouritesContext(scope: scope, presentationID: epoch, profileGeneration: profileGeneration,
                                        activationID: UUID(), deviceSessionID: deviceSession)
        storedFavouritesContext = context
        _ = enqueueFavouriteRead(context: context)
    }

    private func isCurrentFavouritesContext(_ context: FavouritesContext) -> Bool {
        guard !isDesignStudy, context == storedFavouritesContext, context.presentationID == epoch,
              context.profileGeneration == profileGeneration, let store,
              favouritesStoreID == ObjectIdentifier(store) else { return false }
        switch context.scope {
        case .device(let library):
            return deviceRegistryValidated && deviceLibraryID == library
                && deviceCollection.libraryID == library && context.deviceSessionID == deviceCollection.librarySessionID
        case .plex(let principal):
            return !isUsingDeviceLibrary && !requiresProfileSelection
                && principal == verifiedFavouritePrincipal && favouritePrincipalGeneration == profileGeneration
                && principal.bootstrapAccountID == authorizationAccountID && principal.personID == accountID
        }
    }

    private func favouriteRecording(for track: Track, context: FavouritesContext) -> ListeningRecordingID? {
        guard isCurrentFavouritesContext(context) else { return nil }
        switch context.scope {
        case .device(let library):
            guard let record = localRecord(for: track), record.id.libraryID == library else { return nil }
            return .device(record.id)
        case .plex(let principal):
            guard track.id.account.utf8.elementsEqual(principal.personID.utf8),
                  let recording = try? PlexListeningRecording(principal: principal, serverMachineID: track.id.server,
                      libraryID: track.id.library, recordingKey: track.id.key) else { return nil }
            return .plex(recording)
        }
    }

    private func favouriteScope(_ scope: FavouriteTrackScope, contains recording: ListeningRecordingID) -> Bool {
        switch (scope, recording) {
        case (.device(let library), .device(let id)): id.libraryID == library
        case (.plex(let principal), .plex(let id)): id.principal == principal
        default: false
        }
    }

    func favouriteState(for track: Track, context: FavouritesContext) -> FavouriteState {
        guard favouritesContext == context, let recording = favouriteRecording(for: track, context: context) else {
            return .init(confirmedValue: nil, isPending: false, canChange: false, error: nil)
        }
        let confirmed = storedFavouritesSnapshot.map { $0.recordingIDs.contains(recording) }
        let pending = pendingFavouriteRecords[recording] != nil
        let admitsAddition = !isUsingDeviceLibrary || localRecord(for: track)?.availability != .removed
        return .init(confirmedValue: confirmed, isPending: pending,
                     canChange: confirmed != nil && !pending && (confirmed == true || admitsAddition),
                     error: favouriteRecordErrors[recording])
    }

    /// Bool reports synchronous admission only; confirmed membership changes after the Store receipt.
    @discardableResult
    func toggleTrackFavourite(_ track: Track, expectedContext: FavouritesContext) -> Bool {
        let state = favouriteState(for: track, context: expectedContext)
        guard !Task.isCancelled, state.canChange, let confirmed = state.confirmedValue,
              let recording = favouriteRecording(for: track, context: expectedContext) else { return false }
        return enqueueFavouriteWrite(!confirmed, recording: recording, context: expectedContext)
    }

    /// Unavailable saved IDs can be removed without inventing a Track or resolving media.
    @discardableResult
    func removeUnavailableFavourite(_ recording: ListeningRecordingID, expectedContext: FavouritesContext) -> Bool {
        guard !Task.isCancelled, favouritesContext == expectedContext,
              favouriteScope(expectedContext.scope, contains: recording),
              storedFavouritesSnapshot?.recordingIDs.contains(recording) == true,
              pendingFavouriteRecords[recording] == nil else { return false }
        return enqueueFavouriteWrite(false, recording: recording, context: expectedContext)
    }

    func refreshFavourites(context: FavouritesContext) async {
        guard !Task.isCancelled, favouritesContext == context,
              let task = enqueueFavouriteRead(context: context) else { return }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func favouritesProjection(for tracks: [Track], context: FavouritesContext) -> FavouritesProjection? {
        guard favouritesContext == context, let snapshot = storedFavouritesSnapshot else { return nil }
        var members: Set<MediaID> = []
        for track in tracks {
            if let recording = favouriteRecording(for: track, context: context), snapshot.recordingIDs.contains(recording) {
                members.insert(track.id)
            }
        }
        return .init(context: context, revision: snapshot.revision, memberTrackIDs: members)
    }

    private enum FavouriteRequest {
        case read(UUID)
        case set(Bool, ListeningRecordingID, UUID)
    }
    private enum FavouriteReceiptError: Error { case inconsistentSnapshot }

    private func enqueueFavouriteRead(context: FavouritesContext) -> Task<Void, Never>? {
        guard isCurrentFavouritesContext(context) else { return nil }
        let read = UUID(); favouritesReadID = read
        favouritesRefreshing = true; favouritesError = nil
        if storedFavouritesSnapshot == nil { favouritesLoadState = .loading }
        return enqueueFavouriteRequest(.read(read), context: context)
    }

    private func enqueueFavouriteWrite(_ value: Bool, recording: ListeningRecordingID,
                                       context: FavouritesContext) -> Bool {
        guard isCurrentFavouritesContext(context), favouriteScope(context.scope, contains: recording),
              pendingFavouriteRecords[recording] == nil, storedFavouritesSnapshot != nil else { return false }
        let operation = UUID(); pendingFavouriteRecords[recording] = operation
        favouriteRecordErrors[recording] = nil
        _ = enqueueFavouriteRequest(.set(value, recording, operation), context: context)
        return true
    }

    private func ownsFavouriteRequest(_ request: FavouriteRequest, context: FavouritesContext) -> Bool {
        guard isCurrentFavouritesContext(context) else { return false }
        switch request {
        case .read(let id): return favouritesReadID == id
        case .set(_, let recording, let id): return pendingFavouriteRecords[recording] == id
        }
    }

    private func enqueueFavouriteRequest(_ request: FavouriteRequest, context: FavouritesContext) -> Task<Void, Never> {
        let previous = favouritesTail
        let tailID = UUID()
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            defer {
                self.finishFavouriteRequest(request, context: context)
                if self.favouritesTailID == tailID { self.favouritesTail = nil; self.favouritesTailID = nil }
            }
            guard !Task.isCancelled, self.ownsFavouriteRequest(request, context: context), let store = self.store else { return }
            do {
                let snapshot: FavouriteTrackSnapshot
                switch request {
                case .read: snapshot = try await store.favouriteTracks(in: context.scope)
                case .set(let value, let recording, _):
                    snapshot = try await store.setTrackFavourite(value, recordingID: recording, in: context.scope)
                }
                guard !Task.isCancelled, self.ownsFavouriteRequest(request, context: context) else { return }
                try self.admitFavouriteSnapshot(snapshot, context: context)
            } catch {
                guard !Task.isCancelled, self.ownsFavouriteRequest(request, context: context) else { return }
                if let musicError = error as? MusicError, case .cancelled = musicError { return }
                switch request {
                case .read:
                    self.favouritesError = "Saved Favourites could not be refreshed. Existing confirmed choices are preserved."
                    self.favouritesLoadState = self.storedFavouritesSnapshot == nil ? .failed : .loaded
                case .set(_, let recording, _):
                    self.favouriteRecordErrors[recording] = "This Favourite could not be saved. Your confirmed choice is preserved."
                }
            }
        }
        favouritesTailID = tailID; favouritesTail = task
        return task
    }

    private func admitFavouriteSnapshot(_ snapshot: FavouriteTrackSnapshot, context: FavouritesContext) throws {
        guard isCurrentFavouritesContext(context), snapshot.scope == context.scope,
              favouritesRevisionFloor.map({ snapshot.revision >= $0 }) != false else {
            throw FavouriteReceiptError.inconsistentSnapshot
        }
        if let confirmed = storedFavouritesSnapshot,
           snapshot.revision < confirmed.revision
            || (snapshot.revision == confirmed.revision && snapshot.recordingIDs != confirmed.recordingIDs) {
            throw FavouriteReceiptError.inconsistentSnapshot
        }
        favouritesRevisionFloor = snapshot.revision
        storedFavouritesSnapshot = snapshot; favouritesLoadState = .loaded
        favouritesError = nil
    }

    private func finishFavouriteRequest(_ request: FavouriteRequest, context: FavouritesContext) {
        guard ownsFavouriteRequest(request, context: context) else { return }
        switch request {
        case .read:
            favouritesReadID = nil; favouritesRefreshing = false
            if favouritesLoadState == .loading { favouritesLoadState = .unavailable }
        case .set(_, let recording, _): pendingFavouriteRecords[recording] = nil
        }
    }

    private static func stableID(_ id: MediaID) -> String {
        MusicIntentCatalog.mediaID(id)
    }

    #if DEBUG
    private func loadDesignStudy() async {
        guard let store else { return }
        do {
            let root = FileManager.default.temporaryDirectory.appending(path: "RevAMPed-DesignStudy", directoryHint: .isDirectory)
            let media = try DesignStudy.makeMedia(at: root)
            studyMediaURL = media.url
            accountID = DesignStudy.account
            visualizerPreferences.switchScope(PrismVisualizerPreferences.scopeID(
                authorizationAccountID: "design-study", profileID: DesignStudy.account))
            servers = [DesignStudy.server]; selectedServer = DesignStudy.server
            libraries = [DesignStudy.library]; selectedLibrary = DesignStudy.library
            tracks = media.tracks
            try await store.saveCatalog(tracks, account: DesignStudy.account, server: DesignStudy.server.id, library: DesignStudy.library.id)
            for track in tracks.prefix(9) {
                if try await store.localURL(for: track.id) == nil, let part = track.parts.first {
                    _ = try await store.importOriginalFile(media.url, track: track, part: part, retentionID: retentionID(track.id))
                }
            }
            await reloadOffline()
            await collection.activate(account: DesignStudy.account, tracks: tracks)
            let entries = [tracks[0], tracks[3], tracks[0], tracks[6]].map { PlaylistEntry(id: UUID().uuidString, track: $0) }
            playlists = [MusicPlaylist(id: .init(account: DesignStudy.account, server: DesignStudy.server.id, library: DesignStudy.library.id, key: "study-playlist"), title: "The long way home", summary: "A synthetic collection for interface studies", entries: entries, totalCount: entries.count)]
            let queue = tracks.prefix(3).map { QueueEntry(track: $0) }
            retireMusicCommands()
            playback.restore(.init(entries: queue, currentID: queue.first?.id)) { _ in .local(media.url) }
            status = nil; error = nil; restored = true
            IntegrationBridge.shared.notifyLibraryChanged()
        } catch { self.error = "The synthetic design study could not be loaded." }
    }
    #endif

    private func safeMessage(_ error: any Error) -> String {
        if let known = error as? LocalMusicImportError { return known.localizedDescription }
        if let known = error as? MusicError { return known.localizedDescription }
        if let known = error as? PlexError { return known.localizedDescription }
        if let known = error as? LibraryStoreError { return known.localizedDescription }
        if error is CancellationError { return "The action was cancelled." }
        return "This action could not finish. Check your connection and try again."
    }
}

private enum QueueSaveDestination: Hashable {
    case device(DeviceLibraryID)
    case plex(String)
}

private struct SavedSelection: Codable {
    let account: String
    let server: PlexServer
    let library: MusicLibrary
}

// BEGIN ACTUAL DOWNLOADS ADMISSION HELPER — CPU verification extracts this exact production block.
/// Pure admission decisions used by the one AppModel download authority, not another scheduler.
enum DownloadsFacadeAdmission {
    static func isCurrentRead<Context: Equatable>(readID: UUID, latestReadID: UUID,
        context: Context, currentContext: Context?, cancelled: Bool) -> Bool {
        readID == latestReadID && context == currentContext && !cancelled
    }

    static func isCurrentOperation<Context: Equatable>(operationID: UUID, activeOperationID: UUID?,
        context: Context, currentContext: Context?, cancellationRequestedID: UUID?, cancelled: Bool) -> Bool {
        operationID == activeOperationID && context == currentContext &&
            operationID != cancellationRequestedID && !cancelled
    }

    static func acceptsProgress(received: Int64, expected: Int64?, previousReceived: Int64) -> Bool {
        received >= 0 && received >= previousReceived && (expected.map { $0 >= 0 } ?? true)
    }

    static func canonicalRetryTrack(job: DownloadJob, tracks: [Track], account: String,
                                    server: String?, library: String?) -> Track? {
        guard [.failed, .cancelled].contains(job.state), job.track.id.account == account,
              job.track.id.server == server, job.track.id.library == library,
              let canonical = tracks.first(where: { $0.id == job.track.id }),
              !canonical.parts.isEmpty else { return nil }
        return canonical
    }
}
// END ACTUAL DOWNLOADS ADMISSION HELPER

// MARK: - Personal playlists. One Store and the existing playback owner.

extension AppModel {
    struct PersonalPlaybackRequest: Sendable {
        fileprivate let button: PersonalPlaylistCommand
        fileprivate let claim: MusicUserCommandClaim
        fileprivate let revision: UUID
        fileprivate let resolvingConflict: Bool
    }

    private struct PersonalQueue {
        let id = UUID()
        let context: PersonalPlaylistContext
        let access: ListeningAccess
        let bindings: [ListeningRecordingReference: ListeningCandidate]
    }

    var personalPlaylistContext: PersonalPlaylistContext? {
        guard !isDesignStudy, !isUsingDeviceLibrary, !requiresProfileSelection,
              canUseSelectedLibrary, let server = selectedServer?.id, let library = selectedLibrary?.id,
              let person = verifiedFavouritePrincipal, person.personID == accountID,
              person.bootstrapAccountID == authorizationAccountID, favouritePrincipalGeneration == profileGeneration,
              favouritesContext?.scope == .plex(person) else { return nil }
        return .init(presentationID: epoch, profileID: profileGeneration, principal: person,
                     library: .init(account: person.personID, server: server, library: library))
    }

    func openPersonalPlaylists(in expected: PersonalPlaylistContext, refresh: Bool = false) async {
        guard expected == personalPlaylistContext, let store, !Task.isCancelled else { return }
        await personalPlaylists.open(expected, store: store, refresh: refresh)
        if expected != personalPlaylistContext, personalPlaylists.context == expected {
            personalPlaylists.retire()
        }
    }

    var isPersonalQueue: Bool { playback.isPersonalQueue }

    /// Do not expand ordinary account, album or playlist commands to accept
    /// another source. Transport controls address the actual typed occurrence.
    func canControl(_ entry: QueueEntry) -> Bool {
        guard let ref = entry.listeningReference else { return canPlay(entry.track) }
        guard let active = personalQueue, active.context == personalPlaylistContext,
              active.access.includes(ref.recordingID), active.bindings[ref]?.track == entry.track,
              entry.playbackPolicy == .downloadedOnly else { return false }
        return true
    }

    func admitPersonalPlayback(_ button: PersonalPlaylistCommand, revision: UUID,
                               resolvingConflict: Bool = false) -> PersonalPlaybackRequest? {
        guard button.context == personalPlaylistContext,
              personalPlaylists.canInstall(button, resolvingConflict: resolvingConflict),
              personalPlaylists.isReady, revision == playback.queueRevisionID,
              button.restoreRevision != nil || (button.occurrence != nil && personalPlaylists.selected?.canPlayAll == true),
              let claim = admitMusicCommand(.personalPlaylist(button.id), eligible: true) else { return nil }
        return .init(button: button, claim: claim, revision: revision, resolvingConflict: resolvingConflict)
    }

    @discardableResult
    func playPersonal(_ request: PersonalPlaybackRequest) async -> Bool {
        let context = request.button.context
        func current() -> Bool {
            context == personalPlaylistContext
                && personalPlaylists.canInstall(request.button, resolvingConflict: request.resolvingConflict)
                && request.revision == playback.queueRevisionID
                && isCurrentMusicCommand(request.claim, unchangedQueue: true)
        }
        guard current(), let selection = await personalPlaylists.prepare(request.button, queueRevision: request.revision,
                                                                           resolvingConflict: request.resolvingConflict), current(),
              selection.session.owner == context.owner,
              let access = personalPlaylists.access(for: context),
              selection.recordings.allSatisfy({ access.includes($0.id) }) else { return false }
        let tracks = selection.recordings.map(\.track)
        var session = selection.session
        // Resuming the active saved occurrences must not invalidate its
        // own restore revision by first saving a few more milliseconds.
        let sameQueue = isPersonalQueue && request.button.restoreRevision != nil && !request.resolvingConflict
        if sameQueue {
            guard let live = try? playback.listeningSession(owner: context.owner),
                  live.entries == session.entries, live.currentID == session.currentID,
                  live.originalOrder == session.originalOrder, live.repeatMode == session.repeatMode else { return false }
            session = live
        }
        guard let checked = try? session.snapshot(matching: tracks) else { return false }
        var bindings = [ListeningRecordingReference: ListeningCandidate]()
        for value in selection.recordings { bindings[value.reference] = value }
        // Persist the departing queue in its own namespace. Cancellation, a
        // later command or a reorder-and-return during the read revokes it.
        if !sameQueue && !(request.resolvingConflict && isPersonalQueue) {
            let departingPersonal = isPersonalQueue
            await enqueueQueueSave()?.value
            guard current() else { return false }
            if departingPersonal ? personalPlaylists.queueSaveFailed : (!queue.isEmpty && lastSavedQueue == nil) {
                personalPlaylists.message = "Couldn’t save the current queue. Try again before replacing it."
                return false
            }
        }
        guard current() else { return false }
        if checked.currentID != nil && !prepareAudioSession() {
            if current() { personalPlaylists.message = "Audio is unavailable on the current output. Try playing again." }
            return false
        }
        guard current(), musicIntentCommands.recordDispatch(request.claim) else { return false }
        let previous = personalQueue
        let next = PersonalQueue(context: context, access: access, bindings: bindings)
        restoringQueue = true
        personalQueue = next
        playback.restoreListening(session, tracks: tracks,
            acquisitionResolver: sourceResolver(context: context.presentationID, personalID: next.id))
        restoringQueue = false
        guard playback.queueRevisionID != request.revision, playback.queue == checked.entries,
              playback.currentEntryID == checked.currentID,
              context == personalPlaylistContext, isCurrentMusicCommand(request.claim),
              musicIntentCommands.didDispatch(request.claim) else {
            if personalQueue?.id == next.id { personalQueue = previous }
            return false
        }
        personalPlaylists.installed(request.button, resolvingConflict: request.resolvingConflict)
        lastSavedQueue = nil
        if checked.currentID != nil { playback.resume() }
        _ = enqueueQueueSave()
        return true
    }

    /// Guard all presentation inputs and request only the original embedded
    /// cover or a previously cached library cover. No network or re-identification.
    func personalArtwork(reference: ListeningRecordingReference, track: Track,
                         context: PersonalPlaylistContext, pixels: Int) async -> Data? {
        guard context == personalPlaylistContext, let access = personalPlaylists.access(for: context),
              access.includes(reference.recordingID), reference.representsRetainedEdition(of: track),
              let artwork, let store, !Task.isCancelled else { return nil }
        func current() -> Bool {
            !Task.isCancelled && context == personalPlaylistContext && access == personalPlaylists.access(for: context)
        }
        switch reference.recordingID {
        case .device(let local):
            guard let actual = await store.localMusicRecord(for: local.mediaID, in: local.libraryID), current(),
                  actual.isPlayable, actual.id == local, actual.track == track,
                  case .originalContent(let proof) = reference.representation.evidence,
                  proof.bytes == actual.bytes, proof.sha256 == actual.originalSHA256,
                  let identity = localArtworkIdentity(actual) else { return nil }
            if let cached = await artwork.imageData(forLocal: identity, data: nil, pixelSize: pixels) {
                return current() ? cached : nil
            }
            guard current() else { return nil }
            let data = try? await store.localMusicArtworkData(for: local, in: local.libraryID)
            guard current() else { return nil }
            let cover = await artwork.imageData(forLocal: identity, data: data, pixelSize: pixels)
            return current() ? cover : nil
        case .plex:
            let cover = await artwork.imageData(for: track, request: nil, pixelSize: pixels)
            return current() ? cover : nil
        }
    }
}
