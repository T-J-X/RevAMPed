import AppKit
import ArtworkKit
import DesignSystem
import Foundation
import LibraryStore
import Observation
import PlaybackKit
import PlexKit
import RevAMPedDomain
import Synchronization

/// Orders admitted model commands without relying on a queue's final values.
/// Dispatch is recorded only by the named request's guarded child task.
struct MacMusicIntentCommandFence: Sendable {
    private(set) var current = UUID()
    private var dispatched: UUID?

    @discardableResult
    mutating func admit() -> UUID {
        current = UUID()
        dispatched = nil
        return current
    }

    func isCurrent(_ request: UUID) -> Bool { current == request }

    mutating func recordDispatch(_ request: UUID) {
        guard isCurrent(request) else { return }
        dispatched = request
    }

    func didDispatch(_ request: UUID) -> Bool { isCurrent(request) && dispatched == request }
}

/// A caller on another executor can withdraw its proposal until the last
/// dispatch check. After that the player owns the load, even if the caller exits.
private final class MacPlaybackCallerCancellation: Sendable {
    private let state = Mutex(false)
    var isCancelled: Bool { state.withLock { $0 } }
    func cancel() { state.withLock { $0 = true } }
}

/// A process-local selected-person lifetime; it contains no authorization material.
struct MacRemotePlaylistContext: Equatable, Sendable, Identifiable {
    let id: UUID
    let storeIdentity: ObjectIdentifier
    let presentationID: UUID
    let authorizationAccountID: String
    let accountID: String
    let profileID: String
    let serverID: String
    let libraryID: String

    func authorizes(_ scope: PlaylistMutationScope) -> Bool {
        scope.account == accountID && scope.server == serverID
    }
}

/// Tracks and queue occurrences are captured at intent, never after a sheet or await.
struct MacRemotePlaylistAdditionRequest: Equatable, Sendable, Identifiable {
    let id: UUID
    let context: MacRemotePlaylistContext
    let tracks: [Track]
    let queueEntryIDs: [UUID]?
    fileprivate init(context: MacRemotePlaylistContext, tracks: [Track], queueEntryIDs: [UUID]? = nil) {
        id = UUID(); self.context = context; self.tracks = tracks; self.queueEntryIDs = queueEntryIDs
    }
}

enum MacRemotePlaylistReadState: Equatable, Sendable {
    case savedLocally, loading, current, pendingChanges, notVisible
    case unavailable(PlaylistMutationIssue)
}

enum MacRemotePlaylistCommandState: Equatable, Sendable {
    case saving, undoing, synchronizing, checking, reviewing, resolving
}

struct MacRemotePlaylistPresentation: Equatable, Sendable, Identifiable {
    let context: MacRemotePlaylistContext
    let scope: PlaylistMutationScope
    let document: PlaylistMutationDocument?
    let journal: [PlaylistMutationRecord]
    let readState: MacRemotePlaylistReadState
    let commandState: MacRemotePlaylistCommandState?
    // A second publication can have the same logical revision, even if an
    // opaque resource path differs at the byte level. Never persist this ID.
    let savePublication: UUID?
    var id: PlaylistMutationScope { scope }
    var canEdit: Bool {
        guard let document, !document.acknowledgedMissing, !document.projection.isDeleted,
              document.conflictedCopy == nil else { return false }
        switch readState {
        case .loading, .notVisible, .unavailable: return false
        case .savedLocally, .current, .pendingChanges: break
        }
        return document.acknowledged.map { $0.canEdit && !$0.isSmart } ?? true
    }
}

/// This proves an accepted local transaction, never remote application.
struct MacRemotePlaylistCommandReceipt: Equatable, Sendable {
    let context: MacRemotePlaylistContext
    let scope: PlaylistMutationScope
    let revision: UUID
    let operationIDs: [UUID]
}

struct MacRemotePlaylistRecoveryReview: Equatable, Sendable, Identifiable {
    let context: MacRemotePlaylistContext
    let review: PlaylistRecoveryReview
    var id: UUID { review.id }
    fileprivate init(context: MacRemotePlaylistContext, review: PlaylistRecoveryReview) {
        self.context = context; self.review = review
    }
}

enum MacRemotePlaylistError: Error, Equatable, LocalizedError {
    case unavailable, contextChanged, staleRevision, invalidSelection
    var errorDescription: String? {
        switch self {
        case .unavailable: "Choose an available Plex music library before editing playlists."
        case .contextChanged: "The selected library changed. Any saved changes remain with their original playlist."
        case .staleRevision: "This playlist changed. Reload it before editing."
        case .invalidSelection: "Choose songs from this person’s Plex library. No playlist was changed."
        }
    }
}

/// A verified selected-person and Store lifetime, including optional offline navigation scope.
struct MacDownloadedPlaylistContext: Equatable, Sendable {
    let id: UUID
    let storeIdentity: ObjectIdentifier
    let presentationID: UUID
    let authorizationAccountID: String
    let accountID: String
    let profileID: String
    let serverID: String?
    let libraryID: String?
}

/// Evidence from the detail that offered Save. A gallery summary is never a selection.
enum MacPlaylistSaveReview: Sendable {
    case loaded(UUID)
    case readOnly(UUID, context: MacRemotePlaylistContext, publication: UUID)
    case editor(MacRemotePlaylistContext, revision: UUID, publication: UUID)
}

/// Presentation of a fixed saved copy, never a live remote playlist or a transfer result.
enum MacDownloadedPlaylistPhase: Equatable, Sendable {
    case readingMembership, savingSnapshot, retainingOriginals
    case downloading(track: MediaID, completed: Int, total: Int, bytes: Int64, expectedBytes: Int64?)
    case ready, partial, cancelling, cancelled, failed, removing
}

struct MacDownloadedPlaylistOperationState: Equatable, Sendable, Identifiable {
    let id: UUID
    var collectionID: String?
    var phase: MacDownloadedPlaylistPhase
}

private struct MacDownloadedPlaylistCaptureDraft: Sendable {
    let owner: UUID
    let context: MacDownloadedPlaylistContext
    let collectionID: String
    let title: String
    let origin: DownloadPlaylistOrigin
    let occurrences: [DownloadedPlaylistOccurrence]
    let savedAt: Date
}

enum MacDownloadedPlaylistError: Error, Equatable, LocalizedError {
    case unavailable, contextChanged, busy, removed, invalidSelection, playlistChanged, selectionChanged, verificationFailed, reopenLibrary
    var errorDescription: String? {
        switch self {
        case .unavailable: "Choose your Plex music library before saving a playlist."
        case .contextChanged: "The selected music library changed. Saved originals remain with their account."
        case .busy: "Let the current download finish, or cancel it before starting another."
        case .removed: "This saved copy was removed."
        case .invalidSelection: "Choose songs that are available on this Mac."
        case .playlistChanged: "This Plex playlist changed. Refresh your library and review the songs before saving again."
        case .selectionChanged: "This saved playlist changed. Refresh availability and review the songs before trying again."
        case .verificationFailed: "This Mac couldn’t verify a saved original. Refresh availability or download the missing song again."
        case .reopenLibrary: "Reopen your library to check the saved originals before trying again."
        }
    }
}

/// A short admission boundary. The Store transaction always runs outside this lock.
fileprivate final class MacRemotePlaylistAdmission: Sendable {
    private struct State: Sendable {
        var generation = UUID()
        var installed: MacRemotePlaylistContext?
    }
    private let state = Mutex(State())
    var generation: UUID { state.withLock { $0.generation } }
    func retire() {
        state.withLock { value in value.generation = UUID(); value.installed = nil }
    }
    func isCurrentGeneration(_ generation: UUID) -> Bool { state.withLock { $0.generation == generation } }
    func install(_ context: MacRemotePlaylistContext) -> Bool {
        state.withLock { value in
            guard value.generation == context.id else { return false }
            value.installed = context; return true
        }
    }
    func matches(_ context: MacRemotePlaylistContext) -> Bool { state.withLock { $0.installed == context } }
    func admit(_ context: MacRemotePlaylistContext, validation: () throws -> Void) throws {
        try state.withLock { value in
            try Task.checkCancellation()
            guard value.installed == context else { throw MacRemotePlaylistError.contextChanged }
            try validation()
        }
    }
}

/// App-owned composition shared by the library, Settings and mini-player windows.
@MainActor
@Observable
final class MacAppModel {
    typealias MusicImportOperation = @Sendable (LibraryStore, [URL], DeviceLibraryID, UUID,
        (@Sendable (LocalMusicImportProgress) -> Void)?) async throws -> LocalMusicImportBatch
    typealias MusicImportBatchReader = @Sendable (LibraryStore, DeviceLibraryID) async -> [LocalMusicImportBatch]
    typealias MusicCatalogReader = @Sendable (LibraryStore, DeviceLibraryID) async -> [LocalMusicRecord]
    /// Optional acquisition injection retains the genuine Store transaction; production delegates below.
    typealias OriginalDownloadOperation = @Sendable (LibraryStore, Track, MediaPart, AuthorizedRequest, String,
        (@Sendable (Int64, Int64?) -> Void)?) async throws -> OfflineTrack
    private var searchCatalogRevision = UUID()
    private(set) var tracks: [Track] = [] {
        didSet { searchCatalogRevision = UUID() }
    }
    private(set) var playlists: [MusicPlaylist] = []
    private(set) var playlistReadIDs: [MediaID: UUID] = [:]
    private(set) var localPlaylists: [LocalPlaylist] = []
    private var retainedMusic = MacRetainedMusic.empty {
        didSet { searchCatalogRevision = UUID() }
    }
    var downloadedIDs: Set<MediaID> { retainedMusic.ids }
    var downloadedTracks: [Track] { retainedMusic.tracks }
    var retainedOriginals: [MediaID: Track] { retainedMusic.editions }
    private(set) var downloadedPlaylistSnapshots: [DownloadedPlaylistSnapshot] = []
    private(set) var downloadedPlaylistPresentationContext: MacDownloadedPlaylistContext?
    private(set) var downloadedPlaylistRevision = UUID()
    @ObservationIgnored private var downloadedPlaylistPlaybackRequest = UUID()
    private(set) var downloadsRequireReopen = false
    private(set) var isLoadingDownloadedPlaylists = false
    private(set) var downloadedPlaylistError: String?
    private(set) var downloadedPlaylistOperation: MacDownloadedPlaylistOperationState?
    private(set) var isTransferringDownloads = false
    private(set) var isDemo = false {
        willSet { if isDemo != newValue { retireDeviceReceiverSourceOwner(); retirePersonalListening(); retireRemotePlaylistContext() } }
        didSet { if oldValue != isDemo { retireDeviceReceiverSourceOwner() } }
    }
    private(set) var isBusy = false
    var message: String?
    private(set) var signedIn = false {
        willSet { if signedIn != newValue { retirePersonalListening(); retireRemotePlaylistContext() } }
    }
    private(set) var servers: [PlexServer] = []
    private(set) var libraries: [MusicLibrary] = []
    private var libraryServerID: String?
    var catalogueVisit: MacCatalogueVisit {
        .init(presentation: contextID, operation: operationID, profile: profileOperationID, server: selectedServerID)
    }
    private var needsCatalogueReview: Bool {
        guard let accountID else { return false }
        return libraryDefaults.bool(forKey: Self.selectionKey("reviewLibrary", account: accountID))
    }
    private(set) var selectedServerID: String? {
        willSet { if selectedServerID != newValue { retirePersonalListening(); retireRemotePlaylistContext() } }
        didSet {
            if oldValue != selectedServerID {
                libraryServerID = nil
                libraries = []
                retireSystemAirPlaySource()
                retireLyrics()
            }
        }
    }
    private(set) var selectedLibraryID: String? {
        willSet { if selectedLibraryID != newValue { retirePersonalListening(); retireRemotePlaylistContext() } }
        didSet { if oldValue != selectedLibraryID { retireSystemAirPlaySource(); retireLyrics() } }
    }
    private(set) var catalogIsComplete = false
    private(set) var isRemovingDownloads = false
    private(set) var isRestoringAccount = false {
        willSet { if isRestoringAccount != newValue { retireDeviceReceiverSourceOwner(); retirePersonalListening(); retireRemotePlaylistContext() } }
        didSet { if oldValue != isRestoringAccount { retireDeviceReceiverSourceOwner() } }
    }
    var settingsCategory = MacSettingsCategory.appearance {
        willSet { if newValue != settingsCategory { retireMusicStorageReview() } }
    }
    private var storagePane = UUID()
    @ObservationIgnored private var storageWork: Task<OriginalStorageResult, any Error>?
    private(set) var serviceError: String?
    private(set) var isDisconnecting = false {
        willSet { if isDisconnecting != newValue { retirePersonalListening() } }
    }
    private(set) var disconnectFailed = false
    private(set) var connectionStage = MacConnectionStage.idle
    private(set) var connectionPollCount = 0
    private(set) var connectionStartedAt: Date?
    private(set) var lastConnectionPollAt: Date?
    private(set) var isEqualizerReady = false
    private(set) var equalizerPreferenceError: String?
    private(set) var selectedPalette: ArtworkPalette?
    private(set) var showProfilePicker = false {
        willSet { if showProfilePicker != newValue { retirePersonalListening(); retireRemotePlaylistContext() } }
    }
    private(set) var profilePickerPresentationID = UUID()
    private(set) var homeProfiles: [PlexHomeMember] = []
    private(set) var isLoadingHomeProfiles = false
    private(set) var isSelectingHomeProfile = false {
        willSet { if isSelectingHomeProfile != newValue { retirePersonalListening() } }
    }
    private(set) var homeProfileError: String?
    private(set) var currentProfileID: String? {
        willSet { if currentProfileID != newValue { retirePersonalListening(); retireRemotePlaylistContext() } }
        didSet { if oldValue != currentProfileID { retireSystemAirPlaySource(); retireLyrics() } }
    }
    private(set) var currentProfileDisplayName: String?
    private(set) var hasLinkedPlexAccount = false
    private(set) var isHomeProfileLocked = false {
        willSet { if isHomeProfileLocked != newValue { retirePersonalListening(); retireRemotePlaylistContext() } }
    }
    /// One presentation lifetime for device, person, demo and locked-context transitions.
    private(set) var libraryPresentationID = UUID() {
        willSet {
            if libraryPresentationID != newValue {
                retirePersonalListening()
                privateListening.activate(nil, store: nil)
                retireDeviceReceiverSourceOwner()
                retireRemotePlaylistContext()
            }
        }
        didSet { if oldValue != libraryPresentationID { retireDeviceReceiverSourceOwner(); retireLyrics() } }
    }
    private var systemAirPlaySourcePresentationID = UUID()
    private(set) var deviceLibraryID: DeviceLibraryID? {
        willSet { if deviceLibraryID != newValue { retireDeviceReceiverSourceOwner(); retirePersonalListening(); retireRemotePlaylistContext() } }
        didSet { if oldValue != deviceLibraryID { retireDeviceReceiverSourceOwner(); retireSystemAirPlaySource(); retireLyrics() } }
    }
    private(set) var deviceMusicProjection: DeviceMusicProjection? {
        willSet { if deviceMusicProjection != newValue { retireDeviceReceiverSourceOwner() } }
        didSet {
            if oldValue != deviceMusicProjection {
                searchCatalogRevision = UUID()
                retireDeviceReceiverSourceOwner()
                synchronizeLyrics()
            }
        }
    }
    var localMusicRecords: [LocalMusicRecord] { deviceMusicProjection?.records ?? [] }
    private(set) var isLoadingDeviceLibrary = false {
        willSet { if isLoadingDeviceLibrary != newValue { retireDeviceReceiverSourceOwner(); retirePersonalListening(); retireRemotePlaylistContext() } }
        didSet { if oldValue != isLoadingDeviceLibrary { retireDeviceReceiverSourceOwner(); synchronizeLyrics() } }
    }
    private(set) var isImportingMusic = false
    private(set) var isCancellingMusicImport = false
    private(set) var musicImportProgress: LocalMusicImportProgress?
    private(set) var musicImportBatch: LocalMusicImportBatch?
    private(set) var musicImportError: String?
    private var localPlaylistUndoIDs: Set<UUID> = []
    private var pendingLocalPlaylistOperations: Set<UUID> = []
    let transport: MacTransportModel
    let visualizerPreferences: PrismVisualizerPreferences
    let lyrics = LyricsSession()
    @ObservationIgnored private let lyricsProvider = LRCLIBLyricsProvider(identity: nil)
    var findsLyricsAutomatically = false {
        didSet {
            guard oldValue != findsLyricsAutomatically else { return }
            libraryDefaults.set(findsLyricsAutomatically, forKey: Self.automaticLyricsKey)
            configureLyricsLookup()
        }
    }
    private(set) var lyricsLocalResolutionError: String?

    @ObservationIgnored private var startupTask: Task<Void, Never>?
    @ObservationIgnored private var store: LibraryStore? {
        willSet {
            if store.map(ObjectIdentifier.init) != newValue.map(ObjectIdentifier.init) { retireDeviceReceiverSourceOwner(); retirePersonalListening(); retireRemotePlaylistContext() }
        }
        didSet {
            if oldValue !== store {
                downloadsRequireReopen = false
                pendingDeviceQueue = nil
                deviceQueueVisit = nil
                retireDeviceReceiverSourceOwner(); retireSystemAirPlaySource(); retireLyrics()
            }
            configureRemotePlaylistStore()
        }
    }
    @ObservationIgnored private var lyricsStore: LyricsStore? {
        didSet {
            if oldValue.map(ObjectIdentifier.init) != lyricsStore.map(ObjectIdentifier.init) {
                retireLyrics(); synchronizeLyrics()
            }
        }
    }
    @ObservationIgnored private var operationTask: Task<Void, Never>?
    @ObservationIgnored private var operationID = UUID()
    private var contextID: UUID { libraryPresentationID }
    @ObservationIgnored private var accountID: String? {
        willSet { if accountID != newValue { retirePersonalListening(); retireRemotePlaylistContext() } }
        didSet { if oldValue != accountID { retireSystemAirPlaySource(); retireLyrics() } }
    }
    @ObservationIgnored private let playback: PlaybackController
    @ObservationIgnored private var systemPlayback: MacSystemPlaybackAdapter?
    @ObservationIgnored private var playbackTask: Task<Void, Never>?
    @ObservationIgnored private var pendingPlaybackTask: Task<Void, Never>?
    @ObservationIgnored private var savedPlayCheck: Task<Void, Never>?
    @ObservationIgnored private var savedPlaylistCheck: Task<(entries: [QueueEntry], originals: [UUID: UUID]), any Error>?
    @ObservationIgnored private var savedPlayAdmission: MacQueueCommand?
    private(set) var pendingSavedPlayID: UUID?
    private var pendingSavedQueueAddition = false
    var pendingSavedPlayTitle: String { pendingSavedQueueAddition ? "Preparing your queue" : "Waiting to play" }
    @ObservationIgnored private var queueSaveTask: Task<Void, Never>?
    @ObservationIgnored private var lastSavedQueue: QueueSnapshot?
    @ObservationIgnored private var deviceQueueVisit: (context: UUID, library: DeviceLibraryID)?
    @ObservationIgnored private var pendingDeviceQueue: DeviceQueueWrite?
    @ObservationIgnored private var restoringQueue = false
    @ObservationIgnored private var playbackLeaseIDs: Set<UUID> = []
    private var sourceGeneration = UUID()
    @ObservationIgnored private var deviceReceiverSourceOperation = UUID()
    @ObservationIgnored private var deviceReceiverSourceOwner: MacReceiverDeliverySourceOwner?
    @ObservationIgnored private let plex: PlexClient
    @ObservationIgnored private var authCancellationTask: Task<Void, Never>?
    @ObservationIgnored private var transferTask: Task<DownloadCollection?, any Error>?
    @ObservationIgnored private var transferOwner: UUID?
    @ObservationIgnored private var transferRetirement: Task<Void, Never>?
    @ObservationIgnored private let originalDownloadOperation: OriginalDownloadOperation
    @ObservationIgnored private var downloadedPlaylistEpoch = UUID()
    @ObservationIgnored private var downloadedPlaylistReadOwner: UUID?
    @ObservationIgnored private var activeDownloadedPlaylistID: String?
    @ObservationIgnored private var originalDownloadProgressOwner: UUID?
    @ObservationIgnored private var downloadedPlaylistCaptureDraft: MacDownloadedPlaylistCaptureDraft?
    @ObservationIgnored private var removedDownloadedPlaylists: Set<String> = []
    private(set) var isSigningIn = false
    @ObservationIgnored private var artworkStore: ArtworkStore?
    @ObservationIgnored private var activeDownloadIDs: Set<MediaID> = []
    @ObservationIgnored private var localPlaylistTask: Task<Void, Never>?
    private(set) var outputRouting: MacOutputRoutingSession?
    @ObservationIgnored private var paletteTask: Task<Void, Never>?
    @ObservationIgnored private var paletteGeneration = UUID()
    @ObservationIgnored private var lastAtmosphereTrackID: MediaID?
    @ObservationIgnored private var lastAtmospherePolicy: QueueEntryPlaybackPolicy?
    @ObservationIgnored private var authorizationAccountID: String? {
        willSet { if authorizationAccountID != newValue { retirePersonalListening(); retireRemotePlaylistContext() } }
        didSet { if oldValue != authorizationAccountID, !isUsingDeviceLibrary { retireSystemAirPlaySource(); retireLyrics() } }
    }
    @ObservationIgnored private var profileOperationID = UUID()
    @ObservationIgnored private var profileTask: Task<Void, any Error>?
    @ObservationIgnored private var profileCancellationTask: Task<Void, Never>?
    @ObservationIgnored private var musicImportTask: Task<LocalMusicImportBatch, any Error>?
    @ObservationIgnored private var musicImportID: UUID?
    @ObservationIgnored private var acceptingMusicImportProgress = false
    @ObservationIgnored private var embeddedLyricsTask: Task<Void, Never>?
    private var lyricsProducerOperation = UUID()
    @ObservationIgnored private var lyricsProducerIdentity: MacLyricsProducerIdentity?
    @ObservationIgnored private var lyricsLocalDiscoveryResolution: LyricsLocalResolution?
    private(set) var isResolvingLocalLyrics = false

    struct MacLyricsActionStamp: Equatable, Sendable {
        let operation: UUID
        let sourceGeneration: UUID
    }
    private static let automaticLyricsKey = "com.revamped.mac.automatic-lyrics.v1"

    private struct MacLyricsProducerIdentity: Equatable, Sendable {
        let presentation: UUID
        let context: UUID
        let mediaStore: ObjectIdentifier?
        let lyricsStore: ObjectIdentifier?
        var occurrence: UUID?
        let recording: LyricsRecording?
        let deviceLibrary: DeviceLibraryID?
        let account: String?
        let authorization: String?
        let person: String?
        let server: String?
        let library: String?
        let title: String?
        let artist: String?
        let album: String?
        let durationBits: UInt64?
        let originalSHA: String?
        let embeddedReference: LocalMusicEmbeddedReference?
    }
    @ObservationIgnored private let libraryDefaults: UserDefaults
    @ObservationIgnored private let usesInjectedStorage: Bool
    @ObservationIgnored private let musicImportOperation: MusicImportOperation
    @ObservationIgnored private let musicImportBatchReader: MusicImportBatchReader
    @ObservationIgnored private let musicCatalogReader: MusicCatalogReader
    @ObservationIgnored private var deviceProjectionTask: Task<DeviceMusicProjection, any Error>?
    @ObservationIgnored private var localCatalogGeneration = UUID() {
        didSet {
            deviceProjectionTask?.cancel()
            deviceProjectionTask = nil
        }
    }
    private var musicIntentCommands = MacMusicIntentCommandFence() {
        didSet {
            if oldValue.current != musicIntentCommands.current {
                pendingPlaybackTask?.cancel()
                pendingPlaybackTask = nil
                retireSavedPlayCheck()
                if let check = personal.lists.verification { personal.lists.cancelVerification(check.id) }
            }
        }
    }

    private(set) var remotePlaylistContext: MacRemotePlaylistContext?
    private(set) var remotePlaylistPresentations: [MacRemotePlaylistPresentation] = []
    private(set) var remotePlaylistError: String?
    private var remotePlaylistCreationOwner: UUID?
    @ObservationIgnored private let remotePlaylistAdmission = MacRemotePlaylistAdmission()
    @ObservationIgnored private var remotePlaylistGateway: PlexPlaylistGateway?
    @ObservationIgnored private var remotePlaylistCoordinator: PlaylistSyncCoordinator?
    @ObservationIgnored private var remotePlaylistCoordinatorStore: ObjectIdentifier?
    @ObservationIgnored private var remotePlaylistLease: PlaylistMutationLease?
    @ObservationIgnored private var remotePlaylistActivation: Task<MacRemotePlaylistContext?, Never>?
    @ObservationIgnored private var remotePlaylistCancellations: [UUID: @MainActor () -> Void] = [:]
    @ObservationIgnored private var remotePlaylistReadOwners: [PlaylistMutationScope: UUID] = [:]
    @ObservationIgnored private var remotePlaylistReadCancellations: [PlaylistMutationScope: @MainActor () -> Void] = [:]
    @ObservationIgnored private var remotePlaylistCommandOwners: [PlaylistMutationScope: (UUID, MacRemotePlaylistCommandState)] = [:]
    @ObservationIgnored private var remotePlaylistReviews: [UUID: MacRemotePlaylistRecoveryReview] = [:]
    @ObservationIgnored private var remotePlaylistInventoryOwner: UUID?
    #if DEBUG
    /// Await-only fixture rendezvous after the genuine Store read; nil in ordinary execution.
    @ObservationIgnored var remotePlaylistInventoryPublicationGate: (@MainActor () async -> Void)?
    #endif

    private static let deviceSelectionKey = "com.revamped.mac.selected-device-library.v1"

    /// Profile lifetime is distinct from an obsolete server/library operation's UI lifetime.
    private struct PlexProfileRecoveryIdentity {
        let generation: UUID
        let authorizationAccountID: String
        let accountID: String
        let profileID: String?
    }

    var isUsingDeviceLibrary: Bool { deviceLibraryID != nil }
    var canUseSelectedLibrary: Bool {
        guard !isDemo, !isRestoringAccount, !isLoadingDeviceLibrary else { return false }
        if let deviceLibraryID { return store != nil && deviceMusicProjection?.libraryID == deviceLibraryID }
        return signedIn && accountID != nil && currentProfileID == accountID &&
            authorizationAccountID != nil && !isHomeProfileLocked
    }
    var canImportMusic: Bool { isUsingDeviceLibrary && canUseSelectedLibrary && !isImportingMusic }

    /// Membership comes from the selected registry, never from a MediaID prefix or filename.
    func localRecord(for track: Track) -> LocalMusicRecord? {
        guard let deviceLibraryID, let projection = deviceMusicProjection, projection.libraryID == deviceLibraryID,
              let record = projection.record(for: track.id), record.track == track else { return nil }
        return record
    }

    func albumPlayback(_ tracks: [Track], policy: QueueEntryPlaybackPolicy,
                       search: MacMusicSearchAdmission? = nil) -> MacAlbumPlayback {
        let source: MacAlbumPlayback.Source
        if !canUseSelectedLibrary {
            source = .unavailable(policy)
        } else if policy == .downloadedOnly {
            // A saved copy need not belong to the presently browsed server. It must
            // belong to the verified person and retain this exact original.
            if let context = captureDownloadedPlaylistContext() {
                source = .saved(personID: context.accountID, originals: retainedOriginals)
            } else { source = .unavailable(policy) }
        } else if let projection = deviceMusicProjection, projection.libraryID == deviceLibraryID {
            source = .projected(projection)
        } else if let listeningSource {
            source = .library(listeningSource, originals: retainedOriginals)
        } else { source = .unavailable(policy) }
        return MacAlbumPlayback(tracks, source: source, presentation: libraryPresentationID, search: search)
    }

    func hasRetainedOriginal(for track: Track) -> Bool {
        guard canUseSelectedLibrary, !isUsingDeviceLibrary, track.id.account == accountID,
              let retained = retainedOriginals[track.id] else { return false }
        return track.matchesRetainedOriginal(retained)
    }

    func canPlay(_ track: Track) -> Bool {
        guard canUseSelectedLibrary else { return false }
        if let deviceLibraryID { return deviceMusicProjection?.canPlay(track, in: deviceLibraryID) == true }
        guard track.id.account == accountID else { return false }
        return !track.parts.isEmpty || hasRetainedOriginal(for: track)
    }

    /// A verified library, never the set of every saved track for an account.
    var musicStorageSession: MacMusicStorageSession? {
        guard canUseSelectedLibrary, !isDemo, let store else { return nil }
        if let deviceLibraryID {
            guard deviceCollection.libraryID == deviceLibraryID else { return nil }
            return .init(presentation: libraryPresentationID, profile: deviceCollection.librarySessionID,
                         source: .device(deviceLibraryID), store: store, pane: storagePane)
        }
        guard !isSelectingHomeProfile, let context = captureDownloadedPlaylistContext(),
              let server = context.serverID, !server.isEmpty,
              let library = context.libraryID, !library.isEmpty else { return nil }
        return .init(presentation: context.presentationID, profile: context.id,
                     source: .plex(.init(account: context.accountID, server: server, library: library)), store: store, pane: storagePane)
    }

    func retireMusicStorageReview() {
        storageWork?.cancel()
        storagePane = UUID()
    }

    var musicStorageBusy: Bool {
        transport.isPlaying || transport.isPreparing || isImportingMusic || isTransferringDownloads || isRemovingDownloads
    }

    func reviewMusicStorage(session: MacMusicStorageSession, includeImports: Bool) async throws -> MacMusicStorageReview {
        guard settingsCategory == .musicStorage, musicStorageSession == session, let store else { throw CancellationError() }
        let review: MacMusicStorageReview
        do { review = try await session.review(in: store, includeImports: includeImports) }
        catch {
            _ = await hideRetiredDownloads(in: store)
            throw error
        }
        try Task.checkCancellation()
        guard settingsCategory == .musicStorage, musicStorageSession == session else { throw CancellationError() }
        return review
    }

    func optimizeMusicStorage(_ review: MacMusicStorageReview, confirmation: UUID,
                              includeImports: Bool) async throws -> OriginalStorageResult {
        try Task.checkCancellation()
        guard settingsCategory == .musicStorage, let store, let session = musicStorageSession,
              review.accepts(session, confirmation: confirmation, includeImports: includeImports)
        else { throw CancellationError() }
        guard storageWork == nil, !musicStorageBusy, playbackLeaseIDs.isEmpty else { throw OriginalStorageError.busy }
        let work = Task { @MainActor in
            guard self.settingsCategory == .musicStorage, self.musicStorageSession == session else {
                throw CancellationError()
            }
            guard !self.musicStorageBusy else { throw OriginalStorageError.busy }
            do {
                return try await review.optimize(in: store, current: session,
                                                 confirmation: confirmation, includeImports: includeImports)
            } catch {
                _ = await self.hideRetiredDownloads(in: store)
                throw error
            }
        }
        storageWork = work
        defer { storageWork = nil }
        let result = try await withTaskCancellationHandler {
            try await work.value
        } onCancel: { work.cancel() }
        try Task.checkCancellation()
        guard settingsCategory == .musicStorage, musicStorageSession == session else { throw CancellationError() }
        // The binding changed but logical track and playlist IDs remain stable.
        // Refresh only file readiness from the active local store, never Plex.
        if let context = captureDownloadedPlaylistContext() {
            let ready: MacRetainedMusic
            do { ready = try await MacRetainedMusic.read(in: store, account: context.accountID) }
            catch {
                _ = await hideRetiredDownloads(in: store)
                throw error
            }
            try Task.checkCancellation()
            guard settingsCategory == .musicStorage, musicStorageSession == session,
                  matchesDownloadedPlaylistContext(context) else { throw CancellationError() }
            if !isTransferringDownloads {
                publishRetainedFiles(ready)
            }
        }
        return result
    }

    private func publishRetainedFiles(_ ready: MacRetainedMusic) {
        guard retainedMusic != ready, !downloadsRequireReopen else { return }
        retainedMusic = ready
    }

    /// An ambiguous write retires this Store for every account until it is
    /// reopened. A delayed failure from a previous Store cannot retire its
    /// replacement. An ordinary failed write can leave the old manifest valid.
    private func hideRetiredDownloads(in store: LibraryStore) async -> Bool {
        guard await store.manifestRequiresReopen, self.store === store else { return false }
        if !downloadsRequireReopen {
            downloadsRequireReopen = true
            retainedMusic = .empty
            clearSavedListings()
            downloadedPlaylistOperation = nil
            downloadedPlaylistError = MacDownloadedPlaylistError.reopenLibrary.localizedDescription
        }
        return true
    }

    private func retainedFile(for track: Track) -> OfflineTrack? {
        guard canUseSelectedLibrary, !isUsingDeviceLibrary, track.id.account == accountID else { return nil }
        return retainedMusic.file(for: track)
    }

    func savedQuality(for track: Track) -> AudioQuality? { retainedFile(for: track)?.storedAudioQuality }

    func songLabels(for track: Track, preferences: MusicLabelPreferences, locale: Locale) -> MacSongLabels? {
        guard canUseSelectedLibrary else { return nil }
        if isUsingDeviceLibrary {
            guard let local = localRecord(for: track), local.track == track else { return nil }
            return MacSongLabels(track: track, preferences: preferences, locale: locale, device: local)
        }
        if let entry = playback.currentEntry, entry.track == track, entry.listeningReference != nil,
           let record = personal.recording(entry, current: personalPlaylistContext) {
            let origin: MacSongLabels.Origin = MacPersonalOrigin.imported.includes(record.id) ? .device : .saved
            return MacSongLabels(source: record.quality, origin: origin, track: track,
                                 preferences: preferences, locale: locale)
        }
        guard track.id.account == accountID else { return nil }
        let saved = preferences.showCodec || preferences.showQuality ? retainedFile(for: track) : nil
        return MacSongLabels(track: track, preferences: preferences, locale: locale, saved: saved)
    }

    func songMixSource(for selection: MacQueueSelection, occurrence: UUID? = nil) -> MacSongMixSource? {
        guard selection.tracks.count == 1, let anchor = selection.tracks.first, canQueue(selection) else { return nil }
        let current: QueueEntry?
        if let occurrence {
            guard let entry = playback.currentEntry, entry.id == occurrence else { return nil }
            current = entry
        } else { current = nil }

        let source: MacListeningSource
        if selection.policy == .downloadedOnly {
            // A verified person may browse saved music without choosing a server.
            // Restrict the mix to the saved anchor's own server and section.
            guard let context = captureDownloadedPlaylistContext(),
                  case .plex(let principal) = privateListening.scope,
                  principal.personID == context.accountID, principal.bootstrapAccountID == context.authorizationAccountID,
                  let file = retainedFile(for: anchor),
                  file.track.matchesDiscoverySeed(anchor, retained: file.retainedEdition) else { return nil }
            if let current, let expected = playback.selectedOriginalID(for: current), expected != file.artifactID {
                return nil
            }
            source = .plex(principal, server: anchor.id.server, library: anchor.id.library)
        } else if let listeningSource {
            source = listeningSource
            if isUsingDeviceLibrary, localRecord(for: anchor)?.track != anchor { return nil }
        } else { return nil }
        return .init(selection, scope: musicSearchScope, source: source, current: current)
    }

    /// Inspected source facts only; this does not establish the physical output format.
    func sourceQuality(for track: Track) -> AudioQuality? {
        if isUsingDeviceLibrary { return localRecord(for: track)?.sourceFormat }
        guard canUseSelectedLibrary, track.id.account == accountID else { return nil }
        return track.parts.first?.quality
    }

    let canRequestOfflineOriginals: Bool
    var canDownload: Bool {
        canRequestOfflineOriginals && !downloadsRequireReopen && !isBusy && !isRemovingDownloads && !isTransferringDownloads &&
            captureDownloadedPlaylistContext()?.serverID != nil
    }
    var canEditLocalPlaylists: Bool { signedIn && !isHomeProfileLocked && !isDemo && !isRestoringAccount && store != nil && accountID != nil }
    var isEditingLocalPlaylists: Bool { !pendingLocalPlaylistOperations.isEmpty }
    let deviceCollection: MacDeviceCollectionModel
    let personal = MacPersonalListening()
    let privateListening = MacPrivateListening()
    var listeningHistory: PrivateListeningHistory { privateListening.history }

    var listeningSource: MacListeningSource? {
        guard canUseSelectedLibrary else { return nil }
        switch privateListening.scope {
        case .device(let library):
            guard deviceLibraryID == library, deviceCollection.libraryID == library else { return nil }
            return .device(library, session: deviceCollection.librarySessionID)
        case .plex(let principal):
            guard !isUsingDeviceLibrary, signedIn, !isHomeProfileLocked, !showProfilePicker,
                  principal.bootstrapAccountID == authorizationAccountID,
                  principal.personID == accountID, currentProfileID == accountID,
                  let selectedServerID, let selectedLibraryID else { return nil }
            return .plex(principal, server: selectedServerID, library: selectedLibraryID)
        case nil: return nil
        }
    }

    var personalPlaylistContext: PersonalPlaylistContext? {
        guard case .plex(let principal, let server, let library) = listeningSource,
              let captured = captureDownloadedPlaylistContext() else { return nil }
        return personal.context(verified: principal, authorization: captured.authorizationAccountID,
            person: captured.accountID, profile: currentProfileID, server: server, library: library,
            presentation: libraryPresentationID, allowed: !isSelectingHomeProfile && !isDisconnecting)
    }

    var personalQueueStamp: MacPersonalQueueStamp {
        .init(command: musicIntentCommands.current, revision: playback.queueRevisionID)
    }

    func openPersonalPlaylists(_ context: PersonalPlaylistContext, window: UUID, refresh: Bool = false,
                               takeOwnership: Bool = false) async {
        guard context == personalPlaylistContext, let store else { return }
        await personal.open(context, in: store, window: window, refresh: refresh, takeOwnership: takeOwnership)
    }

    private var queueCommand: MacQueueCommand {
        .init(presentation: contextID, stamp: personalQueueStamp,
              binding: personal.active?.id, occurrence: playback.currentEntryID)
    }

    func playPersonalQueue(_ request: MacPersonalRequest) {
        guard let pending = personal.confirm(request, current: personalPlaylistContext, stamp: personalQueueStamp,
                                              reserve: { musicIntentCommands.admit() }) else {
            if personal.accepts(request.command, window: request.window, current: personalPlaylistContext) {
                personal.lists.message = "The queue changed. Choose a song again."
            }
            return
        }
        Task { [weak self] in await self?.preparePersonalQueue(pending) }
    }

    private func preparePersonalQueue(_ request: MacPersonalRequest) async {
        guard let store, let current = personalPlaylistContext,
              request.stamp == personalQueueStamp, current == request.command.context,
              let plan = await personal.prepare(request, current: current, stamp: personalQueueStamp, store: store),
              !Task.isCancelled, request.stamp == personalQueueStamp, current == personalPlaylistContext,
              self.store === store else { return }
        let restoringLive = request.restoresPaused && playback.isPersonalQueue && !request.resolvingConflict
        if !restoringLive && !(request.resolvingConflict && playback.isPersonalQueue) {
            // Observe the last position while the outgoing queue still owns
            // its writer. Do not create a blank save after a library reset.
            if playback.isPersonalQueue || !playback.queue.isEmpty || lastSavedQueue != nil { saveQueue() }
            let departure = playback.isPersonalQueue ? personal.lists.pendingSave : queueSaveTask
            await departure?.value
            guard !Task.isCancelled, current == personalPlaylistContext, request.stamp == personalQueueStamp,
                  self.store === store, personal.accepts(request.command, window: request.window, current: current)
            else { return }
            if playback.isPersonalQueue && (personal.saveError || personal.lists.queueSaveFailed) { return }
            if !playback.isPersonalQueue && !playback.queue.isEmpty && lastSavedQueue == nil { return }
        }
        guard let session = plan.sessionToInstall(personal: playback.isPersonalQueue && !request.resolvingConflict,
                                                   capture: { try playback.listeningSession(owner: $0) }) else { return }
        let retirement = retireDeviceReceiverSourceOwner()
        guard deviceReceiverSourceOperation == retirement, deviceReceiverSourceOwner == nil,
              current == personalPlaylistContext, self.store === store, request.stamp == personalQueueStamp else { return }
        let installed = personal.install(plan, current: current, stamp: personalQueueStamp, store: store) {
            playbackTask?.cancel()
            playbackTask = nil
            musicIntentCommands.recordDispatch(request.stamp.command)
            transport.report(nil)
            let prior = restoringQueue
            restoringQueue = true
            defer { restoringQueue = prior }
            playback.restoreListening(session, tracks: plan.tracks,
                                      acquisitionResolver: sourceResolver(personal: plan.playback))
            guard !Task.isCancelled, musicIntentCommands.isCurrent(request.stamp.command), personal.active == plan.playback,
                  personalPlaylistContext == current, playback.isPersonalQueue,
                  playback.queueRevisionID != request.stamp.revision, playback.currentEntryID == session.currentID,
                  playback.queue.map(\.id) == session.entries.map(\.id) else { return false }
            if let entry = playback.currentEntry {
                return personal.admits(entry, binding: plan.playback, current: current, store: store)
            }
            return request.restoresPaused && session.currentID == nil
        }
        guard installed else { return }
        saveQueue()
        synchronizeLyrics()
        scheduleCurrentAtmosphere()
        if request.restoresPaused {
            personal.lists.message = playback.currentEntry == nil
                ? "Queue restored and paused. Choose a song to play."
                : "Queue restored and paused. Press Play to resume."
        } else {
            playback.resume()
        }
    }

    private func retirePersonalListening() {
        let owned = personal.active != nil || playback.isPersonalQueue
        if owned, !restoringQueue { saveQueue() }
        personal.retire()
        guard owned else { return }
        musicIntentCommands.admit()
        playbackTask?.cancel()
        playbackTask = nil
        let prior = restoringQueue
        restoringQueue = true
        playback.clear()
        releaseLease()
        clearAtmosphere()
        restoringQueue = prior
    }

    var musicSearchScope: MacMusicSearchScope {
        let access: MacMusicSearchScope.Access
        let saved = captureDownloadedPlaylistContext()
        switch listeningSource {
        case .device(let library, let session):
            access = .device(library, session: session)
        case .plex(let principal, let server, let library):
            access = .server(person: principal.personID, server: server, library: library, savedSession: saved?.id)
        case nil:
            if isDemo {
                access = .sample(MacDemoLibrary.accountID)
            } else if let saved, canUseSelectedLibrary {
                // A verified person without a selected server can browse only
                // retained originals. Do not guess a server from cached rows.
                access = .server(person: saved.accountID, server: nil, library: nil, savedSession: saved.id)
            } else {
                access = .locked
            }
        }
        return .init(presentation: libraryPresentationID, revision: searchCatalogRevision, access: access)
    }

    var musicSearchInventory: MacMusicSearchInventory {
        .init(scope: musicSearchScope, tracks: deviceMusicProjection == nil ? tracks : [], records: [],
              retained: downloadedTracks, ready: downloadedIDs, editions: retainedOriginals,
              projection: deviceMusicProjection)
    }

    func favouriteRecording(for track: Track) -> ListeningRecordingID? {
        guard let source = listeningSource else { return nil }
        if case .device = source {
            guard let record = localRecord(for: track), record.track == track else { return nil }
            return .device(record.id)
        }
        guard let recording = source.plexRecording(for: track.id),
              canPlay(track) || privateListening.favourites.contains(recording) else { return nil }
        return recording
    }

    func setFavourite(_ value: Bool, track: Track, recording: ListeningRecordingID,
                      revision: UInt64, expectedContext: UUID) {
        guard expectedContext == contextID, favouriteRecording(for: track) == recording else { return }
        privateListening.setFavourite(value, recording: recording, revision: revision)
    }

    var equalizerProfiles: EqualizerProfiles { playback.equalizerProfiles }
    var equalizerPresets: [MacEqualizerPreset] { equalizerProfiles.presets }

    init(visualizerDefaults: UserDefaults = .standard, store: LibraryStore? = nil,
         lyricsStore: LyricsStore? = nil, observesAudioOutput: Bool = true,
         musicImportOperation: MusicImportOperation? = nil, musicImportBatchReader: MusicImportBatchReader? = nil,
         musicCatalogReader: MusicCatalogReader? = nil, plexClient: PlexClient? = nil,
         artworkStore: ArtworkStore? = nil, originalDownloadOperation: OriginalDownloadOperation? = nil) {
        let client = plexClient ?? PlexClient()
        plex = client
        canRequestOfflineOriginals = MacOfflineOperation.canAcquire(
            providerAllows: client.canRequestOfflineOriginals,
            injectedClient: plexClient != nil, injectedTransfer: originalDownloadOperation != nil)
        libraryDefaults = visualizerDefaults
        self.store = store
        deviceCollection = MacDeviceCollectionModel(store: store)
        self.lyricsStore = lyricsStore
        self.artworkStore = artworkStore
        self.originalDownloadOperation = originalDownloadOperation ?? { store, track, part, request, retention, progress in
            try await store.downloadOriginal(track: track, part: part, request: request,
                retentionID: retention, progress: progress)
        }
        usesInjectedStorage = store != nil
        self.musicImportOperation = musicImportOperation ?? { store, urls, library, batch, progress in
            try await store.importLocalMusic(urls, into: library, batchID: batch, progress: progress)
        }
        self.musicImportBatchReader = musicImportBatchReader ?? { store, library in
            await store.localMusicImportBatches(in: library)
        }
        self.musicCatalogReader = musicCatalogReader ?? { store, library in await store.localMusic(in: library) }
        visualizerPreferences = PrismVisualizerPreferences(defaults: visualizerDefaults)
        let playback = PlaybackController(spatialPreferences: visualizerDefaults)
        self.playback = playback
        transport = MacTransportModel(controller: playback)
        findsLyricsAutomatically = visualizerDefaults.object(forKey: Self.automaticLyricsKey) as? Bool ?? false
        playback.listeningObserver = { [weak self] observation in
            guard let self else { return }
            // A Plex history scope cannot report an imported recording.
            if case .device = self.playback.currentEntry?.listeningReference?.recordingID {
                self.listeningHistory.receive(.interrupted)
            } else {
                self.listeningHistory.receive(observation)
            }
        }
        _ = playback.addStateObserver { [weak self] in self?.playbackStateChanged() }
        if observesAudioOutput {
            outputRouting = MacOutputRoutingSession(controller: playback,
                context: .init(epoch: libraryPresentationID),
                desired: MacAudioOutputPreferences.load(from: libraryDefaults))
            outputRouting?.start()
            systemPlayback = MacSystemPlaybackAdapter(playback: playback,
                context: { [weak self] in self?.captureSystemPlaybackContext() },
                perform: { [weak self] action, context in
                    self?.performSystemPlaybackAction(action, expected: context) ?? false
                },
                artworkData: { [weak self] track, context in
                    await self?.systemPlaybackArtworkData(for: track, expected: context)
                })
        }
        configureRemotePlaylistStore()
    }

    var systemAirPlayAudioDestinationUnverified: Bool { playback.systemAirPlayAudioDestinationUnverified }

    /// Local hardware intent is available independently of media authorization.
    func captureAudioOutputIntent() -> MacAudioOutputIntentCapture? {
        guard let outputRouting, outputRouting.snapshot.context.epoch == libraryPresentationID else { return nil }
        return .init(context: outputRouting.snapshot.context,
            presentationID: systemAirPlaySourcePresentationID,
            accountID: accountID, authorizationAccountID: isUsingDeviceLibrary ? nil : authorizationAccountID,
            personID: currentProfileID, serverID: selectedServerID, libraryID: selectedLibraryID,
            deviceLibraryID: deviceLibraryID, storeIdentity: store.map(ObjectIdentifier.init))
    }

    func matchesAudioOutputIntent(_ capture: MacAudioOutputIntentCapture) -> Bool {
        capture == captureAudioOutputIntent()
    }

    func captureSystemAirPlaySource() -> MacAirPlaySourceCapture? {
        guard canUseSelectedLibrary, let outputRouting,
              outputRouting.snapshot.context.epoch == libraryPresentationID else { return nil }
        let library: MacAirPlayAuthorizedLibrary
        if let deviceLibraryID {
            guard let store else { return nil }
            library = .device(deviceLibraryID, storeIdentity: ObjectIdentifier(store))
        } else {
            guard let accountID, let authorizationAccountID, let currentProfileID,
                  currentProfileID == accountID, !isSelectingHomeProfile, !showProfilePicker,
                  let selectedServerID, servers.contains(where: { $0.id == selectedServerID }),
                  let selectedLibraryID, libraries.contains(where: { $0.id == selectedLibraryID }) else { return nil }
            library = .plex(account: accountID, authorizationAccount: authorizationAccountID,
                person: currentProfileID, server: selectedServerID, library: selectedLibraryID)
        }
        return .init(context: outputRouting.snapshot.context,
            presentationID: systemAirPlaySourcePresentationID, library: library)
    }

    func matchesSystemAirPlayCapture(_ capture: MacAirPlaySourceCapture) -> Bool {
        capture == captureSystemAirPlaySource()
    }

    /// Restricted app-internal capability; the mutable player/source never escapes.
    func systemAirPlayBinding(for capture: MacAirPlaySourceCapture) -> (any SystemAirPlayPickerBinding)? {
        guard matchesSystemAirPlayCapture(capture),
              outputRouting?.allowsNativePickerAttachment == true else { return nil }
        return playback
    }

    private func retireSystemAirPlaySource() {
        systemAirPlaySourcePresentationID = UUID()
        outputRouting?.retireSystemAirPlayMounts()
    }

    func selectAudioOutput(_ preference: OutputDevicePreference, in context: OutputRoutingContext) async {
        _ = await selectAudioOutput(preference, in: context, from: captureAudioOutputIntent())
    }

    func selectAudioOutput(_ preference: OutputDevicePreference, in context: OutputRoutingContext,
                           from capture: MacAudioOutputIntentCapture?) async -> OutputRouteSelectionResult {
        guard let capture, capture.context == context, matchesAudioOutputIntent(capture),
              let routing = outputRouting, routing.snapshot.context == context else { return .rejected(.admissionDenied) }
        let originalSettings = libraryDefaults
        return await routing.select(preference, in: context, admission: { [weak self, weak routing] in
            guard let self, let routing, self.outputRouting === routing else { return false }
            return self.matchesAudioOutputIntent(capture)
        }, persist: { preference in
            // Single synchronous accepted-intent save through the ORIGINAL settings owner.
            MacAudioOutputPreferences.save(preference, to: originalSettings)
        })
    }

    func refreshAudioOutputs(in context: OutputRoutingContext) async {
        await refreshAudioOutputs(in: context, from: captureAudioOutputIntent())
    }

    func refreshAudioOutputs(in context: OutputRoutingContext, from capture: MacAudioOutputIntentCapture?) async {
        guard let capture, capture.context == context, matchesAudioOutputIntent(capture) else { return }
        await outputRouting?.refresh(in: context)
    }

    /// Every caller has synchronously cleared old playback and installed its final library epoch.
    private func resetOutputRoutingContext() {
        retireSystemAirPlaySource()
        outputRouting?.replaceContext(.init(epoch: libraryPresentationID),
            desired: MacAudioOutputPreferences.load(from: libraryDefaults))
    }

    /// Opens local storage once per process. Restoring navigation never starts audio.
    func start() async {
        systemPlayback?.start()
        if let startupTask { await startupTask.value; return }
        let task = Task { await prepareStartup() }
        startupTask = task
        await task.value
    }

    private func prepareStartup() async {
        let expectedContext = contextID
        if usesInjectedStorage {
            guard !isLoadingDeviceLibrary else { return }
            _ = await restoreSavedDeviceChoice(context: expectedContext)
            return
        }
        do {
            let applicationSupport = try FileManager.default.url(for: .applicationSupportDirectory,
                                                                 in: .userDomainMask,
                                                                 appropriateFor: nil, create: true)
            do {
                try await MacEqualizerMigration.load(into: equalizerProfiles,
                    from: applicationSupport.appendingPathComponent("RevAMPedMac/EqualizerProfiles.json"))
                isEqualizerReady = true
                equalizerPreferenceError = nil
            } catch {
                equalizerPreferenceError = Self.safeMessage(for: error)
            }
            store = try await Self.openStore(at: applicationSupport.appendingPathComponent("RevAMPedMac", isDirectory: true))
            deviceCollection.configure(store: store)
            do {
                lyricsStore = try await Self.openLyricsStore(at: applicationSupport.appendingPathComponent("RevAMPedMac/Lyrics", isDirectory: true))
            } catch {
                transport.report("Lyrics storage could not be opened. Existing lyrics files have been preserved.")
            }
            artworkStore = ArtworkStore(root: applicationSupport.appendingPathComponent("RevAMPedMac/Artwork", isDirectory: true))
            guard contextID == expectedContext, !isSigningIn else { return }
            let recovery = await store?.recoveryMessages ?? []
            guard contextID == expectedContext, !isSigningIn else { return }
            if let warning = recovery.first { message = warning }
            // An explicit local choice restores only an existing registry, never creates one.
            // A pending user choice also prevents startup from presenting parked Plex Home.
            if isLoadingDeviceLibrary { return }
            if await restoreSavedDeviceChoice(context: expectedContext) { return }
            guard contextID == expectedContext, !isSigningIn, !isLoadingDeviceLibrary else { return }
            let authorization = try await plex.restoredAuthorizationAccountID()
            guard contextID == expectedContext, !isSigningIn, !showProfilePicker else { return }
            authorizationAccountID = authorization
            hasLinkedPlexAccount = authorizationAccountID != nil
            let needsProfileSelection = try await plex.homeSelectionRequired()
            let activeProfile = await plex.activeProfileSession()
            guard contextID == expectedContext, !isSigningIn, !showProfilePicker else { return }
            if authorization != nil && (needsProfileSelection || activeProfile == nil) {
                // Older browser authorization identifies the account, not an unlocked Home person.
                isHomeProfileLocked = true
                return
            }
            do {
                if let restored = try await plex.restoredAccountID() {
                    let profile = await plex.activeProfileSession()
                    guard contextID == expectedContext, !isSigningIn, !showProfilePicker else { return }
                    guard MacServicePolicy.canRestore(bootstrap: authorization,
                        verifiedBootstrap: profile?.authorizationAccountID, person: profile?.profileID,
                        account: restored, requiresSelection: needsProfileSelection) else {
                        isHomeProfileLocked = authorization != nil
                        return
                    }
                    isHomeProfileLocked = false
                    let restoredContext = await restoreAccount(restored)
                    if restoredContext == nil, signedIn, currentProfileID == nil, accountID == restored,
                       !showProfilePicker, !isSigningIn, !preservesDeviceSession {
                        isHomeProfileLocked = true
                        clearActiveAccountScope()
                        serviceError = "Your library couldn’t be restored. Choose a profile to try again."
                        return
                    }
                    // Startup may restore a person only while its original attempt still owns
                    // the process; an explicit source choice cancels that continuation.
                    guard restoredContext == contextID, accountID == restored, !isUsingDeviceLibrary, !isLoadingDeviceLibrary,
                          !isHomeProfileLocked, !showProfilePicker, !isSigningIn,
                          !Task.isCancelled else { return }
                    currentProfileID = profile?.profileID
                    currentProfileDisplayName = profile?.displayName
                    activateProfilePreferences(for: profile)
                    refresh()
                }
            } catch PlexError.homeProfileSelectionRequired {
                guard contextID == expectedContext, !isSigningIn else { return }
                isHomeProfileLocked = true
            }
        } catch {
            guard contextID == expectedContext, !isSigningIn else { return }
            if error is PlexError {
                connectionStage = .failed
                serviceError = Self.safeMessage(for: error)
                isHomeProfileLocked = hasLinkedPlexAccount
            } else {
                message = Self.safeMessage(for: error)
            }
        }
    }

    private func restoreSavedDeviceChoice(context expectedContext: UUID) async -> Bool {
        guard let savedChoice = libraryDefaults.object(forKey: Self.deviceSelectionKey) else { return false }
        guard contextID == expectedContext, !Task.isCancelled else { return true }
        guard let choice = savedChoice as? String, let uuid = UUID(uuidString: choice) else {
            message = "The saved device-library selection is unavailable. Choose On this Mac again."
            return true
        }
        clearActiveAccountScope()
        let context = contextID
        isLoadingDeviceLibrary = true
        await restoreDeviceLibrary(DeviceLibraryID(rawValue: uuid), context: context)
        return true
    }

    /// Explicit selection is the only creation path. Plex Home remains independently locked.
    func selectDeviceLibrary() async {
        guard !isLoadingDeviceLibrary else { return }
        if isUsingDeviceLibrary, canUseSelectedLibrary { return }
        let mustLockPlex = hasLinkedPlexAccount || isHomeProfileLocked || currentProfileID != nil || showProfilePicker
        profileOperationID = UUID()
        profileTask?.cancel()
        profileTask = nil
        showProfilePicker = false
        profilePickerPresentationID = UUID()
        homeProfiles = []
        homeProfileError = nil
        isLoadingHomeProfiles = false
        isSelectingHomeProfile = false
        clearActiveAccountScope()
        isHomeProfileLocked = mustLockPlex
        if mustLockPlex { _ = enqueueProfileCancellation() }
        let context = contextID
        isLoadingDeviceLibrary = true
        defer { if contextID == context { isLoadingDeviceLibrary = false } }
        await start()
        guard contextID == context, !Task.isCancelled else { return }
        guard let store else {
            isLoadingDeviceLibrary = false
            message = "Music storage could not be opened. Your originals have been preserved."
            return
        }
        do {
            let library = try await store.deviceLibrary()
            guard contextID == context, !Task.isCancelled else { return }
            await restoreDeviceLibrary(library, context: context)
            guard contextID == context, deviceLibraryID == library, !isLoadingDeviceLibrary else { return }
            libraryDefaults.set(library.rawValue.uuidString, forKey: Self.deviceSelectionKey)
        } catch {
            guard contextID == context else { return }
            isLoadingDeviceLibrary = false
            message = Self.safeMessage(for: error)
        }
    }

    /// The shared builder is @concurrent. Superseded builds are cancelled
    /// immediately and cannot publish into a later import, profile or refresh.
    private func prepareDeviceProjection(_ library: DeviceLibraryID, records: [LocalMusicRecord],
                                         generation: UUID) async -> DeviceMusicProjection? {
        guard generation == localCatalogGeneration else { return nil }
        let build = Task { try await DeviceMusicProjection.prepare(library: library, records: records) }
        deviceProjectionTask = build
        defer { if generation == localCatalogGeneration { deviceProjectionTask = nil } }
        let result = await build.result
        guard generation == localCatalogGeneration else { return nil }
        guard case .success(let projection) = result else {
            musicImportError = Self.safeMessage(for: LocalMusicImportError.invalidLibrary)
            return nil
        }
        return projection
    }

    private func publishDeviceMusic(_ projection: DeviceMusicProjection?) {
        deviceMusicProjection = projection
        tracks = projection?.tracks ?? []
        catalogIsComplete = projection != nil
    }

    private func restoreDeviceLibrary(_ library: DeviceLibraryID, context: UUID) async {
        defer { if contextID == context { isLoadingDeviceLibrary = false } }
        guard let store, contextID == context, !Task.isCancelled else { return }
        let valid = await store.validateDeviceLibrary(library)
        guard contextID == context, self.store === store, !Task.isCancelled else { return }
        guard valid else {
            if pendingDeviceQueue?.library == library { pendingDeviceQueue = nil }
            message = "This device library is unavailable. Choose On this Mac again; existing originals are preserved."
            return
        }
        await queueSaveTask?.value
        guard contextID == context, self.store === store, !Task.isCancelled else { return }
        let catalog = UUID()
        localCatalogGeneration = catalog
        let records = await store.localMusic(in: library)
        guard contextID == context, self.store === store, !Task.isCancelled, localCatalogGeneration == catalog else { return }
        let projection = await prepareDeviceProjection(library, records: records, generation: catalog)
        guard contextID == context, self.store === store, !Task.isCancelled, localCatalogGeneration == catalog else { return }
        guard let projection else {
            message = "This device library could not be verified. The original files are unchanged."
            return
        }
        let saved = await store.localMusicQueue(in: library)
        guard contextID == context, self.store === store, !Task.isCancelled else { return }
        let batches = await store.localMusicImportBatches(in: library)
        guard contextID == context, self.store === store, !Task.isCancelled, localCatalogGeneration == catalog else { return }
        // An awaited writer may have failed after departure. Only this Store's
        // current registry can validate the in-memory occurrences, including a clear.
        let recovery = pendingDeviceQueue?.validated(in: store, projection: projection)
        if recovery == nil { pendingDeviceQueue = nil }
        let snapshot = recovery ?? saved
        deviceLibraryID = library
        publishDeviceMusic(projection)
        musicImportBatch = batches.sorted { $0.createdAt > $1.createdAt }.first
        visualizerPreferences.switchScope(PrismVisualizerPreferences.deviceScopeID(libraryID: library.rawValue))
        restoringQueue = true
        let retirement = retireDeviceReceiverSourceOwner()
        guard contextID == context, self.store === store, !Task.isCancelled, deviceLibraryID == library,
              deviceReceiverSourceOperation == retirement, deviceReceiverSourceOwner == nil,
              restoreOrdinaryQueue(snapshot, in: context) else {
            if contextID == context { restoringQueue = false }
            return
        }
        restoringQueue = false
        isLoadingDeviceLibrary = false
        if recovery != nil {
            // Retry once after reattaching the exact queue, without starting playback.
            lastSavedQueue = nil
            saveQueue()
        } else if message == Self.unsavedDeviceQueueMessage {
            message = nil
        }
        synchronizeLyrics()
        await deviceCollection.activate(library: library, projection: projection)
        guard contextID == context, self.store === store, deviceLibraryID == library, !Task.isCancelled else { return }
        privateListening.activate(.device(library), store: store)
        scheduleCurrentAtmosphere()
    }

    /// The shared importer owns reads, probes, commits and durable per-file outcomes.
    func importMusic(_ urls: [URL]) async {
        guard canImportMusic, let library = deviceLibraryID, let store else {
            if !isImportingMusic { musicImportError = "Choose On this Mac and open music storage before importing." }
            return
        }
        let context = contextID, batchID = UUID()
        musicImportID = batchID
        localCatalogGeneration = UUID()
        acceptingMusicImportProgress = true
        isImportingMusic = true
        isCancellingMusicImport = false
        musicImportProgress = nil
        musicImportBatch = nil
        musicImportError = nil
        let importer = musicImportOperation, batchReader = musicImportBatchReader, catalogReader = musicCatalogReader
        let task = Task { [weak self] in try await importer(store, urls, library, batchID, { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self, self.contextID == context, self.deviceLibraryID == library,
                      self.musicImportID == batchID, self.isImportingMusic, self.acceptingMusicImportProgress,
                      progress.batchID == batchID else { return }
                let refreshCommitted = self.musicImportProgress == nil ||
                    progress.completedItems > (self.musicImportProgress?.completedItems ?? 0)
                if let previous = self.musicImportProgress {
                    guard progress.completedItems >= previous.completedItems else { return }
                    if progress.completedItems == previous.completedItems, progress.itemID == previous.itemID,
                       progress.bytesCopied < previous.bytesCopied { return }
                }
                self.musicImportProgress = progress
                guard refreshCommitted else { return }
                let catalog = UUID()
                self.localCatalogGeneration = catalog
                let records = await catalogReader(store, library)
                guard self.contextID == context, self.deviceLibraryID == library, self.musicImportID == batchID,
                      self.isImportingMusic, self.acceptingMusicImportProgress, self.localCatalogGeneration == catalog,
                      self.musicImportProgress?.completedItems == progress.completedItems else { return }
                let projection = await self.prepareDeviceProjection(library, records: records, generation: catalog)
                guard self.contextID == context, self.deviceLibraryID == library, self.musicImportID == batchID,
                      self.isImportingMusic, self.acceptingMusicImportProgress, self.localCatalogGeneration == catalog,
                      self.musicImportProgress?.completedItems == progress.completedItems else { return }
                self.publishDeviceMusic(projection)
                await self.deviceCollection.refresh(projection: projection)
                guard self.contextID == context, self.deviceLibraryID == library, self.musicImportID == batchID,
                      self.isImportingMusic, self.acceptingMusicImportProgress, self.localCatalogGeneration == catalog,
                      self.musicImportProgress?.completedItems == progress.completedItems else { return }
                let batches = await batchReader(store, library)
                guard self.contextID == context, self.deviceLibraryID == library, self.musicImportID == batchID,
                      self.isImportingMusic, self.acceptingMusicImportProgress, self.localCatalogGeneration == catalog,
                      self.musicImportProgress?.completedItems == progress.completedItems else { return }
                self.musicImportBatch = batches.first { $0.id == batchID }
            }
        }) }
        musicImportTask = task
        defer {
            if contextID == context, musicImportID == batchID {
                musicImportTask = nil
                musicImportID = nil
                isImportingMusic = false
                isCancellingMusicImport = false
            }
        }
        do {
            let batch = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard contextID == context, deviceLibraryID == library, musicImportID == batchID else { return }
            acceptingMusicImportProgress = false
            musicImportBatch = batch
        } catch {
            guard contextID == context, deviceLibraryID == library, musicImportID == batchID else { return }
            acceptingMusicImportProgress = false
            musicImportError = Self.safeMessage(for: error)
            let batches = await batchReader(store, library)
            guard contextID == context, deviceLibraryID == library, musicImportID == batchID else { return }
            musicImportBatch = batches.first { $0.id == batchID }
        }
        // Cancellation preserves completed files; reread committed state rather than inventing totals.
        let catalog = UUID()
        localCatalogGeneration = catalog
        let records = await catalogReader(store, library)
        guard contextID == context, deviceLibraryID == library, musicImportID == batchID,
              localCatalogGeneration == catalog else { return }
        let projection = await prepareDeviceProjection(library, records: records, generation: catalog)
        guard contextID == context, deviceLibraryID == library, musicImportID == batchID,
              localCatalogGeneration == catalog else { return }
        publishDeviceMusic(projection)
        synchronizeLyrics()
        await deviceCollection.refresh(projection: projection)
    }

    func cancelMusicImport() {
        guard let batchID = musicImportID, let store else { return }
        musicImportTask?.cancel()
        isCancellingMusicImport = true
        let context = contextID
        Task { [weak self] in
            do { try await store.cancelLocalMusicImport(batchID) }
            catch {
                guard let self, self.contextID == context, self.musicImportID == batchID else { return }
                self.musicImportError = Self.safeMessage(for: error)
            }
        }
    }

    /// Invalidates presentation work; already committed imports remain in their original registry.
    private func clearDevicePresentation() {
        retireDeviceReceiverSourceOwner()
        musicIntentCommands.admit()
        deviceCollection.deactivate()
        cancelMusicImport()
        musicImportTask = nil
        musicImportID = nil
        acceptingMusicImportProgress = false
        localCatalogGeneration = UUID()
        retireLyrics()
        deviceLibraryID = nil
        deviceMusicProjection = nil
        isLoadingDeviceLibrary = false
        isImportingMusic = false
        isCancellingMusicImport = false
        musicImportProgress = nil
        musicImportBatch = nil
        musicImportError = nil
    }

    /// Fixture browsing is explicitly separate from account metadata and retained music.
    func loadDemo() {
        retireRemotePlaylistContext()
        saveQueue()
        // A browsing study never replaces the listener’s preferred device registry.
        clearDevicePresentation()
        visualizerPreferences.switchScope(nil)
        let needsProfileLock = currentProfileID != nil || isHomeProfileLocked || showProfilePicker
        profileOperationID = UUID()
        profileTask?.cancel()
        profileTask = nil
        showProfilePicker = false
        isLoadingHomeProfiles = false
        isSelectingHomeProfile = false
        homeProfiles = []
        homeProfileError = nil
        currentProfileID = nil
        currentProfileDisplayName = nil
        if needsProfileLock { _ = enqueueProfileCancellation() }
        isHomeProfileLocked = false
        cancelConnection()
        saveQueue()
        retireDownloadedPlaylistContext()
        isRemovingDownloads = false
        restoringQueue = true
        playbackTask?.cancel()
        playback.clear()
        releaseLease()
        libraryPresentationID = UUID()
        resetOutputRoutingContext()
        clearAtmosphere()
        accountID = MacDemoLibrary.accountID
        isDemo = true
        signedIn = false
        isRestoringAccount = false
        servers = []
        libraries = []
        selectedServerID = nil
        selectedLibraryID = nil
        tracks = MacDemoLibrary.tracks
        playlists = MacDemoLibrary.playlists
        localPlaylists = []
        localPlaylistUndoIDs = []
        pendingLocalPlaylistOperations = []
        retainedMusic = .empty
        catalogIsComplete = true
        transport.report(nil)
        lastSavedQueue = nil
        restoringQueue = false
        connectionStage = .idle
        serviceError = nil
        message = nil
    }

    var servicePolicy: MacServicePolicy {
        MacServicePolicy(stage: connectionStage, linked: hasLinkedPlexAccount,
            verified: signedIn && !isRestoringAccount && !isHomeProfileLocked && currentProfileID != nil,
            disconnecting: isDisconnecting, disconnectFailed: disconnectFailed)
    }

    private var preservesDeviceSession: Bool {
        MacServicePolicy.preservesDeviceSession(deviceLibraryID, loading: isLoadingDeviceLibrary)
    }

    /// A check is a local view of past boundaries, never a probe or a grant.
    var connectionCheckScope: MacConnectionCheckScope? {
        guard settingsCategory == .connectedServices, !isDemo, !isBusy, !isSigningIn,
              !isDisconnecting, !isRestoringAccount, !showProfilePicker,
              !isSelectingHomeProfile, !isLoadingHomeProfiles else { return nil }
        return .init(presentation: libraryPresentationID, operation: operationID,
                     profile: profileOperationID, picker: profilePickerPresentationID)
    }

    func serviceChecks(_ request: MacConnectionReview<PlexConnectionChecks>.Request) async -> PlexConnectionChecks? {
        guard !Task.isCancelled, request.scope == connectionCheckScope else { return nil }
        let result: PlexConnectionChecks
        if let reviewed = request.clearing {
            result = await plex.clearConnectionChecks(reviewed)
        } else {
            result = await plex.connectionChecks()
        }
        guard !Task.isCancelled, request.scope == connectionCheckScope else { return nil }
        return result
    }

    /// A local launch never restores a dormant Plex person. Check only for a saved grant here.
    func inspectSavedService() async {
        await start()
        guard !Task.isCancelled, !isBusy, !showProfilePicker, !hasLinkedPlexAccount,
              !isDisconnecting, !disconnectFailed else { return }
        let expected = contextID, operation = operationID, profile = profileOperationID
        let cancellation = authCancellationTask
        await cancellation?.value
        guard !Task.isCancelled, expected == contextID, operation == operationID,
              profile == profileOperationID, !isDisconnecting else { return }
        do {
            let saved = try await plex.restoredAuthorizationAccountID()
            guard !Task.isCancelled, expected == contextID, operation == operationID,
                  profile == profileOperationID, !isDisconnecting, !showProfilePicker else { return }
            if let saved {
                authorizationAccountID = saved
                hasLinkedPlexAccount = true
                isHomeProfileLocked = true
                connectionStage = .idle
                serviceError = nil
            }
        } catch {
            guard !Task.isCancelled, expected == contextID, operation == operationID,
                  profile == profileOperationID, !isDisconnecting else { return }
            connectionStage = .failed
            serviceError = "This Mac couldn’t check the saved connection. Try again."
        }
    }

    /// A local presentation can outlive several dormant account operations. A confirmation
    /// belongs to one library, authorization attempt and person-selection operation.
    struct ServiceRemoval: Equatable, Sendable {
        fileprivate let presentation: UUID
        fileprivate let operation: UUID
        fileprivate let profile: UUID
    }

    var serviceRemoval: ServiceRemoval {
        .init(presentation: contextID, operation: operationID, profile: profileOperationID)
    }

    func disconnectPlex(_ expected: ServiceRemoval) async {
        guard expected == serviceRemoval, hasLinkedPlexAccount || disconnectFailed,
              !showProfilePicker, !isBusy, !isDisconnecting else { return }
        isDisconnecting = true
        defer { isDisconnecting = false }
        serviceError = nil
        profileOperationID = UUID()
        profileTask?.cancel()
        profileTask = nil
        profilePickerPresentationID = UUID()
        homeProfiles = []
        homeProfileError = nil
        isHomeProfileLocked = true
        if preservesDeviceSession || isDemo { cancelConnection() }
        else { clearActiveAccountScope() }
        hasLinkedPlexAccount = false
        authorizationAccountID = nil
        connectionStage = .idle
        await profileCancellationTask?.value
        await authCancellationTask?.value
        await transferRetirement?.value
        do {
            try await plex.signOut()
            isHomeProfileLocked = false
            disconnectFailed = false
        } catch {
            disconnectFailed = true
            serviceError = "This Mac couldn’t confirm removal of the saved connection. Retry disconnection."
        }
    }

    func presentProfilePicker() async {
        // A synthetic injected client and a reopened Settings scene both may start with a cold grant.
        if !hasLinkedPlexAccount { await inspectSavedService() }
        guard !Task.isCancelled, !showProfilePicker, !isBusy, hasLinkedPlexAccount, !isDisconnecting, !disconnectFailed,
              !isLoadingDeviceLibrary, !isImportingMusic else { return }
        serviceError = nil
        profilePickerPresentationID = UUID()
        showProfilePicker = true
        do { try await reloadHomeProfiles() } catch { /* The picker observes the sanitized error. */ }
    }

    func reloadHomeProfiles() async throws {
        guard showProfilePicker else { throw CancellationError() }
        if isLoadingHomeProfiles, let profileTask { try await profileTask.value; return }
        try await performHomeOperation(selecting: false) { attempt in
            let profiles = try await self.plex.homeMembers()
            try self.checkProfileOperation(attempt)
            self.homeProfiles = profiles
        }
    }

    func selectHomeProfile(id: String, pin: String? = nil) async throws {
        guard showProfilePicker, homeProfiles.contains(where: { $0.id == id }) else {
            throw MacHomeProfileError.message("Reload the profile list before choosing a profile.")
        }
        guard !isSelectingHomeProfile else { throw MacHomeProfileError.message("Wait for the current profile selection to finish.") }
        try await performHomeOperation(selecting: true) { attempt in
            // The PIN exists only in this transient call; the shared adapter owns request transport.
            let session = try await self.plex.selectHomeMember(id: id, pin: pin)
            try self.checkProfileOperation(attempt)
            guard session.authorizationAccountID == self.authorizationAccountID, session.profileID == id else {
                throw MacHomeProfileError.message("Plex could not verify the selected profile. Choose your profile again.")
            }
            guard !self.isLoadingDeviceLibrary, !self.isImportingMusic else {
                throw MacHomeProfileError.message("Wait for your music import to finish before switching libraries.")
            }
            let restored = await self.restoreAccount(session.profileID)
            try self.checkProfileOperation(attempt)
            guard restored == self.contextID, self.accountID == session.profileID else {
                throw MacHomeProfileError.message("Your library couldn’t be restored. Try again.")
            }
            self.currentProfileID = session.profileID
            self.currentProfileDisplayName = session.displayName
            self.isHomeProfileLocked = false
            self.activateProfilePreferences(for: session)
            self.showProfilePicker = false
            self.homeProfiles = []
            self.homeProfileError = nil
            self.refresh()
        }
    }

    /// Closing a successful or superseded presentation cannot lock a newly selected profile.
    func cancelProfileSelection(expectedPresentationID: UUID? = nil) async {
        guard showProfilePicker,
              expectedPresentationID == nil || expectedPresentationID == profilePickerPresentationID else { return }
        showProfilePicker = false
        profileOperationID = UUID()
        profileTask?.cancel()
        profileTask = nil
        isLoadingHomeProfiles = false
        isSelectingHomeProfile = false
        homeProfiles = []
        let lastError = homeProfileError
        homeProfileError = nil
        isHomeProfileLocked = hasLinkedPlexAccount
        if !preservesDeviceSession { clearActiveAccountScope() }
        serviceError = lastError
        let cancellation = enqueueProfileCancellation()
        await cancellation.value
    }

    private func performHomeOperation(selecting: Bool,
                                      _ operation: @escaping @MainActor (UUID) async throws -> Void) async throws {
        try Task.checkCancellation()
        profileTask?.cancel()
        let cancellation = enqueueProfileCancellation()
        let attempt = UUID()
        let presentation = profilePickerPresentationID
        profileOperationID = attempt
        isLoadingHomeProfiles = !selecting
        isSelectingHomeProfile = selecting
        homeProfileError = nil
        isHomeProfileLocked = true
        if !preservesDeviceSession { clearActiveAccountScope() }
        let authCancellation = authCancellationTask
        let task = Task { @MainActor in
            await cancellation.value
            await authCancellation?.value
            try self.checkProfileOperation(attempt)
            let authorization = try await self.plex.restoredAuthorizationAccountID()
            try self.checkProfileOperation(attempt)
            guard let authorization else { throw MacHomeProfileError.notLinked }
            self.authorizationAccountID = authorization
            self.hasLinkedPlexAccount = true
            try await self.plex.requireHomeProfileSelection()
            try self.checkProfileOperation(attempt)
            try await operation(attempt)
        }
        profileTask = task
        defer {
            if profileOperationID == attempt {
                profileTask = nil
                isLoadingHomeProfiles = false
                isSelectingHomeProfile = false
            }
        }
        do {
            try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
                Task { @MainActor [weak self] in
                    guard let self, self.profileOperationID == attempt else { return }
                    await self.cancelProfileSelection(expectedPresentationID: presentation)
                }
            }
        } catch {
            guard profileOperationID == attempt else { throw CancellationError() }
            if error is CancellationError { throw error }
            let safe = Self.safeMessage(for: error)
            homeProfileError = safe
            // Selection may have committed immediately before a later verification/cancellation
            // failure. Explicitly lock again; cancellation alone only invalidates pending requests.
            if selecting {
                if !preservesDeviceSession { clearActiveAccountScope() }
                await enqueueProfileCancellation().value
            }
            throw MacHomeProfileError.message(safe)
        }
    }

    private func checkProfileOperation(_ attempt: UUID) throws {
        try Task.checkCancellation()
        guard profileOperationID == attempt, showProfilePicker else { throw CancellationError() }
    }

    private func enqueueProfileCancellation() -> Task<Void, Never> {
        retireDownloadedPlaylistContext()
        let retirement = transferRetirement
        let previous = profileCancellationTask
        let client = plex
        let task = Task {
            await previous?.value
            await retirement?.value
            await client.cancelHomeSelection()
            // A failed Keychain write still clears effective credentials in the shared client.
            // A following selection must repeat and successfully persist this lock before loading.
            try? await client.requireHomeProfileSelection()
        }
        profileCancellationTask = task
        return task
    }

    /// Private preferences become visible only for this verified effective person.
    private func activateProfilePreferences(for profile: PlexProfileSession?) {
        guard let profile, profile.authorizationAccountID == authorizationAccountID,
              profile.profileID == accountID, currentProfileID == accountID, !isHomeProfileLocked,
              let principal = try? PlexListeningPrincipal(bootstrapAccountID: profile.authorizationAccountID,
                                                          personID: profile.profileID) else {
            retirePersonalListening()
            privateListening.activate(nil, store: nil)
            visualizerPreferences.switchScope(nil)
            return
        }
        if privateListening.scope != .plex(principal) { retirePersonalListening() }
        privateListening.activate(.plex(principal), store: store)
        visualizerPreferences.switchScope(PrismVisualizerPreferences.scopeID(
            authorizationAccountID: profile.authorizationAccountID, profileID: profile.profileID))
        synchronizeLyrics()
        scheduleCurrentAtmosphere()
    }

    private func clearActiveAccountScope() {
        retireRemotePlaylistContext()
        visualizerPreferences.switchScope(nil)
        retireLyrics()
        saveQueue()
        clearDevicePresentation()
        cancelConnection()
        libraryPresentationID = UUID()
        restoringQueue = true
        playbackTask?.cancel()
        playbackTask = nil
        retireDownloadedPlaylistContext()
        isRemovingDownloads = false
        playback.clear()
        resetOutputRoutingContext()
        releaseLease()
        accountID = nil
        signedIn = false
        isDemo = false
        isRestoringAccount = false
        tracks = []; playlists = []; localPlaylists = []
        localPlaylistUndoIDs = []; pendingLocalPlaylistOperations = []
        retainedMusic = .empty
        servers = []; libraries = []
        selectedServerID = nil; selectedLibraryID = nil
        catalogIsComplete = false
        currentProfileID = nil; currentProfileDisplayName = nil
        clearAtmosphere()
        lastSavedQueue = nil
        restoringQueue = false
        transport.report(nil)
        connectionStage = .idle
        serviceError = nil
        message = nil
    }

    func connect(reconnect: Bool = false) {
        guard !isBusy, !showProfilePicker, !isDisconnecting, !disconnectFailed, !signedIn else { return }
        // Reauthorization never drops a saved grant on cancellation. The browser result
        // still has to pass through an explicit Home profile choice in Settings.
        guard !reconnect || (hasLinkedPlexAccount && isHomeProfileLocked) else { return }
        retireDownloadedPlaylistContext()
        cancelConnection()
        let previousProfile = profileCancellationTask
        let cancellation = authCancellationTask
        let retirement = transferRetirement
        let initialRecovery = selectedPlexRecoveryIdentity()
        let attempt = UUID()
        operationID = attempt
        isBusy = true
        isSigningIn = true
        connectionPollCount = 0
        connectionStartedAt = .now
        lastConnectionPollAt = nil
        showConnectionStage(.restoringSession)
        operationTask = Task {
            var recovery = initialRecovery
            await previousProfile?.value
            await cancellation?.value
            await retirement?.value
            do {
                try checkOperation(attempt)
                if !reconnect {
                    let authorization = try await plex.restoredAuthorizationAccountID()
                    try checkOperation(attempt)
                    authorizationAccountID = authorization
                    hasLinkedPlexAccount = authorization != nil
                    let needsProfileSelection = try await plex.homeSelectionRequired()
                    let activeProfile = await plex.activeProfileSession()
                    try checkOperation(attempt)
                    if authorization != nil && (needsProfileSelection || activeProfile == nil || preservesDeviceSession) {
                        finishOperation(attempt)
                        isHomeProfileLocked = true
                        return
                    }
                    if let restored = try await plex.restoredAccountID() {
                        let profile = await plex.activeProfileSession()
                        try checkOperation(attempt)
                        guard !preservesDeviceSession, MacServicePolicy.canRestore(bootstrap: authorization,
                            verifiedBootstrap: profile?.authorizationAccountID, person: profile?.profileID,
                            account: restored, requiresSelection: needsProfileSelection) else {
                            isHomeProfileLocked = authorization != nil
                            finishOperation(attempt)
                            return
                        }
                        isHomeProfileLocked = false
                        let restoredContext = await restoreAccount(restored)
                        try checkOperation(attempt)
                        guard restoredContext == contextID else {
                            isHomeProfileLocked = true
                            clearActiveAccountScope()
                            serviceError = "Your library couldn’t be restored. Choose a profile to try again."
                            return
                        }
                        currentProfileID = profile?.profileID
                        currentProfileDisplayName = profile?.displayName
                        activateProfilePreferences(for: profile)
                        recovery = selectedPlexRecoveryIdentity()
                        try await discoverAndLoad(attempt: attempt)
                        finishOperation(attempt)
                        return
                    }
                }
                try checkOperation(attempt)
                showConnectionStage(.openingBrowser)
                let pin = try await plex.beginSignIn()
                try checkOperation(attempt)
                let browserURL = try MacPlexBrowserContext.macURL(for: pin.browserURL)
                guard NSWorkspace.shared.open(browserURL) else { throw MacConnectionError.browserUnavailable }
                showConnectionStage(.waitingForAuthorization)
                while Date.now < pin.expiresAt {
                    try Task.checkCancellation()
                    connectionPollCount += 1
                    lastConnectionPollAt = .now
                    if let account = try await plex.pollSignIn(pin) {
                        try checkOperation(attempt)
                        authorizationAccountID = account
                        hasLinkedPlexAccount = true
                        isHomeProfileLocked = true
                        try await plex.requireHomeProfileSelection()
                        try checkOperation(attempt)
                        finishOperation(attempt)
                        return
                    }
                    try await Task.sleep(for: .seconds(2))
                }
                throw PlexError.pinExpired
            } catch {
                if await recoverLockedPlexProfile(from: error, identity: recovery, operation: attempt) { return }
                guard operationID == attempt else { return }
                if let error = error as? PlexError, error == .homeProfileSelectionRequired {
                    finishOperation(attempt)
                    isHomeProfileLocked = true
                    if signedIn && !preservesDeviceSession { clearActiveAccountScope() }
                    return
                }
                if !(error is CancellationError) {
                    let explanation = connectionFailureMessage(for: error)
                    connectionStage = .failed
                    serviceError = explanation
                }
                finishOperation(attempt)
            }
        }
    }

    func cancelConnection() {
        let wasBusy = isBusy
        operationID = UUID()
        operationTask?.cancel()
        operationTask = nil
        isBusy = false
        if isSigningIn {
            let client = plex
            let previous = authCancellationTask, retirement = transferRetirement
            authCancellationTask = Task {
                await previous?.value
                await retirement?.value
                await client.cancelSignIn()
            }
        }
        isSigningIn = false
        if wasBusy {
            connectionStage = .cancelled
            serviceError = "Connection cancelled."
        }
    }

    func refresh() {
        if let library = deviceLibraryID, let store {
            let context = contextID
            let catalog = UUID()
            localCatalogGeneration = catalog
            let reader = musicCatalogReader
            Task { [weak self] in
                let records = await reader(store, library)
                guard let self, self.contextID == context, self.deviceLibraryID == library,
                      self.localCatalogGeneration == catalog, !Task.isCancelled else { return }
                let projection = await self.prepareDeviceProjection(library, records: records, generation: catalog)
                guard self.contextID == context, self.deviceLibraryID == library,
                      self.localCatalogGeneration == catalog, !Task.isCancelled else { return }
                self.publishDeviceMusic(projection)
                await self.deviceCollection.refresh(projection: projection)
            }
            return
        }
        guard !isBusy, !isDisconnecting, !showProfilePicker, !isRestoringAccount else { return }
        guard !isDemo, signedIn, canUseSelectedLibrary else {
            message = "Choose a music library in Settings."
            return
        }
        retireDownloadedPlaylistContext()
        beginOperation { attempt in try await self.discoverAndLoad(attempt: attempt) }
    }

    /// Leaving a catalogue never detaches the verified person, changes a
    /// provider account, or reassigns one library's automatic queue to another.
    private func leaveCatalogue(server: PlexServer?, available: [MusicLibrary]) {
        guard let accountID, !isUsingDeviceLibrary else { return }
        let verified = privateListening.scope
        saveQueue()
        personal.suppressRetirementSave()
        musicIntentCommands.admit()
        playbackTask?.cancel()
        playbackTask = nil
        let wasRestoring = restoringQueue
        restoringQueue = true
        retireRemotePlaylistContext()
        libraryPresentationID = UUID()
        playback.clear()
        releaseLease()
        clearAtmosphere()
        resetOutputRoutingContext()
        lastSavedQueue = nil
        selectedLibraryID = nil
        selectedServerID = server?.id
        libraryServerID = server?.id
        libraries = server == nil ? [] : available
        // clear() has retired the old resolver. Re-arm the ordinary queue
        // for a first Add to Queue without authorizing a blank persistence.
        playback.restore(entries: .init(), acquisitionResolver: sourceResolver())
        tracks = []
        playlists = []
        catalogIsComplete = false
        transport.report(nil)
        message = nil
        restoringQueue = wasRestoring
        if case .plex(let principal) = verified,
           principal.personID == accountID, currentProfileID == accountID,
           principal.bootstrapAccountID == authorizationAccountID, !isHomeProfileLocked {
            privateListening.activate(.plex(principal), store: store)
        }
        libraryDefaults.set(true, forKey: Self.selectionKey("reviewLibrary", account: accountID))
        libraryDefaults.set(server?.id, forKey: Self.selectionKey("server", account: accountID))
    }

    func selectServer(_ requested: PlexServer, expected: MacCatalogueVisit) {
        guard expected == catalogueVisit, !isBusy, !isDisconnecting,
              canUseSelectedLibrary, !isUsingDeviceLibrary, !showProfilePicker,
              let server = servers.first(where: { $0 == requested }) else { return }
        if selectedServerID == server.id {
            refresh()
            return
        }
        leaveCatalogue(server: server, available: [])
        beginOperation { attempt in try await self.loadLibraries(server: server, attempt: attempt) }
    }

    func selectLibrary(_ requested: MusicLibrary, expected: MacCatalogueVisit) {
        guard expected == catalogueVisit,
              !isDisconnecting, !isSigningIn, canUseSelectedLibrary, !isUsingDeviceLibrary, !showProfilePicker,
              let server = servers.first(where: { $0.id == selectedServerID }), libraryServerID == server.id,
              let library = libraries.first(where: { $0 == requested }), selectedLibraryID != library.id else { return }
        leaveCatalogue(server: server, available: libraries)
        selectedLibraryID = library.id
        beginOperation { attempt in try await self.loadLibrary(server: server, library: library, attempt: attempt) }
    }

    func play(_ tracks: [Track]) {
        play(MacQueueSelection(tracks: tracks, policy: .automatic, presentation: contextID))
    }

    private func playlistSnapshot(_ target: MacLocalPlaylistAdmission) -> LocalPlaylist? {
        localPlaylists.first { $0.id == target.snapshot.id }
    }

    func isSelectionCurrent(_ selection: MacQueueSelection) -> Bool {
        guard selection.presentation == libraryPresentationID,
              selection.search?.accepts(musicSearchScope, policy: selection.policy) != false else { return false }
        if let target = selection.devicePlaylist {
            return selection.playlist == nil && target.state(in: deviceCollection) == .ready
        }
        if let target = selection.playlist { return target.accepts(playlistSnapshot(target)) }
        return true
    }

    /// A library action may replace a personal queue. Appending ordinary
    /// entries would lose its managed source and undo identity, even if empty.
    var canAppendToQueue: Bool { canUseSelectedLibrary && !playback.isPersonalQueue }
    func canAppend(_ selection: MacQueueSelection) -> Bool {
        canAppendToQueue && canQueue(selection)
    }

    func canQueue(_ selection: MacQueueSelection) -> Bool {
        canUseSelectedLibrary && selection.accepts(scope: musicSearchScope, ready: downloadedIDs,
            originals: retainedOriginals, currentPlaylist: selection.playlist.flatMap { playlistSnapshot($0) },
            projection: deviceMusicProjection, deviceCollection: deviceCollection) &&
            selection.tracks.allSatisfy { canPlay($0) }
    }

    private func admitQueueAction(_ selection: MacQueueSelection) -> (MacQueueDispatch, [UUID: UUID])? {
        if selection.policy == .downloadedOnly, downloadsRequireReopen {
            transport.report(MacDownloadedPlaylistError.reopenLibrary.localizedDescription)
            return nil
        }
        guard isSelectionCurrent(selection) else {
            transport.report("This selection changed. Choose the songs again.")
            return nil
        }
        guard selection.presentation == contextID, playableSelection(selection.tracks) else { return nil }
        guard let dispatch = MacQueueDispatch(selection, scope: musicSearchScope, ready: downloadedIDs,
                originals: retainedOriginals, currentPlaylist: selection.playlist.flatMap { playlistSnapshot($0) },
                projection: deviceMusicProjection, deviceCollection: deviceCollection),
              let originals = retainedMusic.playbackOriginals(for: dispatch.entries) else {
            transport.report("A saved original is no longer available. Your queue is unchanged.")
            return nil
        }
        return (dispatch, originals)
    }

    private func canDispatchQueueAction(_ dispatch: MacQueueDispatch) -> Bool {
        if let source = dispatch.devicePlaylist {
            guard source.session == deviceCollection.librarySessionID else { return false }
            switch source.state(in: deviceCollection) {
            case .ready: break
            case .updating:
                transport.report("This playlist is updating. Try Play again when the update finishes.")
                return false
            case .changed:
                transport.report("This playlist changed. Review the order and choose Play again.")
                return false
            }
        }
        let current = dispatch.playlist.flatMap { snapshot in localPlaylists.first { $0.id == snapshot.id } }
        return canUseSelectedLibrary && dispatch.accepts(scope: musicSearchScope, ready: downloadedIDs,
            originals: retainedOriginals, currentPlaylist: current, projection: deviceMusicProjection, deviceCollection: deviceCollection) &&
            dispatch.entries.allSatisfy { canPlay($0.track) }
    }

    /// A button in another window may still refer to an earlier check.
    /// Withdraw only this proposed Play or queue addition. The current source
    /// and any independent download keep their own lifetimes.
    func cancelSavedPlayCheck(_ request: UUID) {
        guard pendingSavedPlayID == request else { return }
        retireSavedPlayCheck()
    }

    private func retireSavedPlayCheck() {
        guard let request = pendingSavedPlayID else { return }
        savedPlayCheck?.cancel()
        savedPlaylistCheck?.cancel()
        finishSavedPlayCheck(request)
    }

    private func finishSavedPlayCheck(_ request: UUID) {
        guard pendingSavedPlayID == request else { return }
        savedPlayAdmission = nil
        pendingSavedPlayID = nil
        pendingSavedQueueAddition = false
        savedPlayCheck = nil
        savedPlaylistCheck = nil
    }

    @discardableResult
    func play(_ selection: MacQueueSelection) -> Bool {
        guard !Task.isCancelled, let (dispatch, originals) = admitQueueAction(selection) else { return false }
        if selection.policy == .downloadedOnly {
            guard let store, let context = captureDownloadedPlaylistContext(),
                  let first = dispatch.entries.first, let expected = originals[first.id] else { return false }
            // A newer saved playlist or song supersedes this check. Wait to
            // admit a player command until the selected original is verified.
            let request = UUID(), capture = queueCommand
            downloadedPlaylistPlaybackRequest = request
            // Keep the live source and its preparation alive until the selected
            // original has passed the Store's integrity check off the main actor.
            retireSavedPlayCheck()
            savedPlayAdmission = capture
            pendingSavedPlayID = request
            savedPlayCheck = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.finishSavedPlayCheck(request) }
                guard !Task.isCancelled, self.downloadedPlaylistPlaybackRequest == request,
                      self.queueCommand == capture,
                      self.matchesDownloadedPlaylistContext(context) else { return }
                do {
                    try await store.verifyOriginal(first.track, expectedArtifactID: expected)
                } catch {
                    let reopen = await self.hideRetiredDownloads(in: store)
                    guard !Task.isCancelled, self.downloadedPlaylistPlaybackRequest == request,
                          self.queueCommand == capture,
                          self.matchesDownloadedPlaylistContext(context) else { return }
                    if reopen {
                        self.transport.report("Reopen your library to check the saved original. Your queue is unchanged.")
                    } else {
                        self.transport.report("The saved original changed or is unavailable. Review Downloads and try again.")
                        try? await self.refreshDownloadedPlaylists(expectedContext: context)
                    }
                    return
                }
                guard !Task.isCancelled, self.downloadedPlaylistPlaybackRequest == request,
                      self.queueCommand == capture, self.matchesDownloadedPlaylistContext(context) else { return }
                guard self.canDispatchQueueAction(dispatch) else {
                    self.transport.report("This selection changed. Choose the songs again.")
                    return
                }
                self.finishSavedPlayCheck(request)
                let command = self.musicIntentCommands.admit()
                self.startQueuePlay(dispatch, originals: originals, command: command)
            }
            return true
        }
        let command = musicIntentCommands.admit()
        startQueuePlay(dispatch, originals: originals, command: command)
        return true
    }

    private func startQueuePlay(_ dispatch: MacQueueDispatch, originals: [UUID: UUID], command: UUID) {
        transport.report(nil)
        let resolver = sourceResolver()
        let context = contextID, capture = queueCommand
        pendingPlaybackTask = Task {
            guard !Task.isCancelled, contextID == context, queueCommand == capture,
                  musicIntentCommands.isCurrent(command), canDispatchQueueAction(dispatch) else { return }
            let retirement = retireDeviceReceiverSourceOwner()
            guard !Task.isCancelled, contextID == context, queueCommand == capture,
                  deviceReceiverSourceOperation == retirement, deviceReceiverSourceOwner == nil,
                  musicIntentCommands.isCurrent(command), canDispatchQueueAction(dispatch) else { return }
            dispatchPlayback(command)
            if playback.isPersonalQueue { saveQueue() }
            await playback.play(entries: dispatch.entries, selectedOriginals: originals, acquisitionResolver: resolver)
        }
    }

    func playNext(_ tracks: [Track]) {
        append(MacQueueSelection(tracks: tracks, policy: .automatic, presentation: contextID), playNext: true)
    }

    func enqueue(_ tracks: [Track]) {
        append(MacQueueSelection(tracks: tracks, policy: .automatic, presentation: contextID))
    }

    @discardableResult
    func append(_ selection: MacQueueSelection, playNext: Bool = false) -> Bool {
        guard canAppendToQueue else {
            transport.report("Start a new queue to play songs outside this personal playlist.")
            return false
        }
        guard let (dispatch, originals) = admitQueueAction(selection) else { return false }
        musicIntentCommands.admit()
        return playback.append(entries: dispatch.entries, playNext: playNext, selectedOriginals: originals)
    }

    func togglePlayback() {
        guard canUseSelectedLibrary, playback.currentEntryID != nil else { return }
        musicIntentCommands.admit()
        transport.report(nil)
        playback.toggle()
    }

    // A proposed replacement can still lose to Pause or fail its final context
    // check. Until dispatch, the current load must be able to attach paused.
    private func dispatchPlayback(_ command: UUID, replacingSource: Bool = true) {
        musicIntentCommands.recordDispatch(command)
        let proposed = pendingPlaybackTask
        pendingPlaybackTask = nil
        guard replacingSource else { return }
        let previous = playbackTask
        playbackTask = proposed
        previous?.cancel()
    }

    private static func nextReplacesSource(_ playback: PlaybackController) -> Bool {
        playback.currentEntryID != playback.queue.last?.id || playback.repeatMode == .all
    }

    private static func previousReplacesSource(_ playback: PlaybackController) -> Bool {
        playback.playhead.elapsed <= 3
    }

    private func performQueueCommand(
        replacingSource: @escaping @MainActor @Sendable (PlaybackController) -> Bool = { _ in true },
        _ action: @escaping @MainActor @Sendable (PlaybackController) async -> Void
    ) {
        let command = musicIntentCommands.admit()
        let capture = queueCommand
        pendingPlaybackTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.canUseSelectedLibrary,
                  self.queueCommand == capture, self.musicIntentCommands.isCurrent(command) else { return }
            // The clock and repeat mode can change without a queue revision.
            self.dispatchPlayback(command, replacingSource: replacingSource(self.playback))
            await action(self.playback)
        }
    }

    func next() {
        guard canUseSelectedLibrary, !playback.queue.isEmpty else { return }
        // At the last occurrence only Repeat All can advance. Pause in this
        // turn so a source still preparing can attach without starting.
        if !Self.nextReplacesSource(playback) {
            musicIntentCommands.admit()
            playback.pause()
            return
        }
        performQueueCommand(replacingSource: Self.nextReplacesSource) { await $0.next() }
    }

    func previous() {
        guard canUseSelectedLibrary, playback.currentEntryID != nil else { return }
        // Undo can still be resolving the current occurrence at its saved
        // position. A restart only updates the target of that same load.
        if !Self.previousReplacesSource(playback) {
            seek(to: 0)
            return
        }
        performQueueCommand(replacingSource: Self.previousReplacesSource) { await $0.previous() }
    }

    func seek(to position: Double) {
        guard canUseSelectedLibrary, position.isFinite, playback.currentTrack != nil else { return }
        musicIntentCommands.admit()
        playback.seek(to: position)
    }

    private func captureSystemPlaybackContext() -> MacSystemPlaybackContext? {
        guard canUseSelectedLibrary, isUsingDeviceLibrary || (!showProfilePicker && !isSelectingHomeProfile),
              let store, let entry = playback.currentEntry else { return nil }
        let source: MacSystemPlaybackSource
        if entry.listeningReference != nil {
            guard let binding = personal.active,
                  personal.admits(entry, binding: binding, current: personalPlaylistContext, store: store) else { return nil }
            source = .personal(binding)
        } else if let library = deviceLibraryID {
            guard deviceCollection.libraryID == library,
                  let record = localRecord(for: entry.track), record.isValid,
                  record.availability != .removed else { return nil }
            source = .device(libraryID: library,
                librarySessionID: deviceCollection.librarySessionID,
                record: record, storeIdentity: ObjectIdentifier(store))
        } else {
            guard let accountID, let authorizationAccountID, let currentProfileID,
                  currentProfileID == accountID, entry.track.id.account == accountID,
                  !isHomeProfileLocked else { return nil }
            source = .plex(accountID: accountID, authorizationAccountID: authorizationAccountID,
                profileID: currentProfileID, serverID: selectedServerID,
                libraryID: selectedLibraryID, storeIdentity: ObjectIdentifier(store))
        }
        return .init(presentationID: libraryPresentationID, sourceGeneration: sourceGeneration,
            queueRevisionID: playback.queueRevisionID, profileOperationID: isUsingDeviceLibrary ? contextID : profileOperationID, source: source, entry: entry,
            canResume: entry.listeningReference != nil || canPlay(entry.track))
    }

    /// A true result means accepted command intent, never completed seek/audible output.
    private func performSystemPlaybackAction(_ action: MacSystemPlaybackAction,
                                            expected context: MacSystemPlaybackContext) -> Bool {
        guard captureSystemPlaybackContext() == context else { return false }
        let index = playback.queue.firstIndex { $0.id == context.entry.id }
        switch action {
        case .play:
            guard context.canResume else { return false }
        case .pause:
            guard playback.playbackRequested else { return false }
        case .toggle:
            guard context.canResume || playback.playbackRequested else { return false }
        case .stop:
            guard playback.phase != .idle else { return false }
        case .next:
            guard let index, index + 1 < playback.queue.count || playback.repeatMode == .all else { return false }
        case .previous:
            guard let index, index > 0 || (transport.canSeek && playback.playhead.elapsed > 3) else { return false }
        case .seek(let position):
            guard transport.canSeek, playback.playhead.duration.isFinite,
                  position.isFinite, position >= 0, position <= playback.playhead.duration else { return false }
        }
        let command = musicIntentCommands.admit()
        // Superseded children reject the named command before dispatch. An already
        // resolving source may finish paused instead of becoming a cancellation failure.
        transport.report(nil)
        switch action {
        case .play: playback.resume()
        case .pause: playback.pause()
        case .toggle: playback.toggle()
        case .stop:
            playback.stop()
            playbackTask?.cancel()
        case .seek(let position): playback.seek(to: position)
        case .next, .previous:
            pendingPlaybackTask = Task { [weak self] in
                guard let self, !Task.isCancelled, self.musicIntentCommands.isCurrent(command),
                      self.captureSystemPlaybackContext() == context else { return }
                let replaces = action == .next
                    ? Self.nextReplacesSource(self.playback) : Self.previousReplacesSource(self.playback)
                self.dispatchPlayback(command, replacingSource: replaces)
                if action == .next { await self.playback.next() }
                else { await self.playback.previous() }
            }
        }
        return true
    }

    /// Never falls through to Plex authorization/network artwork on a cache miss.
    private func systemPlaybackArtworkData(for track: Track,
                                           expected context: MacSystemPlaybackContext) async -> Data? {
        guard !Task.isCancelled, captureSystemPlaybackContext() == context,
              track == context.entry.track, let artworkStore else { return nil }
        let sizes = [2048, 1600, 1200, 1000, 800, 600, 400, 300]
        switch context.source {
        case .personal(let binding):
            guard let reference = context.entry.listeningReference else { return nil }
            let bytes = await personalArtwork(for: track, reference: reference, in: binding.context, pixels: 600)
            guard captureSystemPlaybackContext() == context else { return nil }
            return bytes
        case .device(let library, _, let expectedRecord, _):
            guard let record = await verifiedLocalRecord(for: track, library: library,
                                                        context: context.presentationID),
                  record == expectedRecord, !Task.isCancelled,
                  captureSystemPlaybackContext() == context, let reference = record.artwork,
                  let identity = LocalArtworkIdentity(libraryID: library.rawValue,
                    recordingID: record.id.rawValue, artworkRevision: reference.sha256),
                  let store else { return nil }
            for size in sizes {
                let data = await artworkStore.imageData(forLocal: identity, data: nil, pixelSize: size)
                guard !Task.isCancelled, captureSystemPlaybackContext() == context else { return nil }
                if let data { return data }
            }
            let bytes = try? await store.localMusicArtworkData(for: record.id, in: library)
            guard !Task.isCancelled, captureSystemPlaybackContext() == context, let bytes else { return nil }
            let data = await artworkStore.imageData(forLocal: identity, data: bytes, pixelSize: 2048)
            guard !Task.isCancelled, captureSystemPlaybackContext() == context else { return nil }
            return data
        case .plex:
            for size in sizes {
                let data = await artworkStore.imageData(for: track, request: nil, pixelSize: size)
                guard !Task.isCancelled, captureSystemPlaybackContext() == context else { return nil }
                if let data { return data }
            }
            return nil
        }
    }

    func setVisualizationEnabled(_ enabled: Bool) {
        playback.setVisualizationEnabled(enabled && canUseSelectedLibrary)
    }

    func setVisualizationEnabled(_ enabled: Bool, requester: UUID) {
        playback.setVisualizationEnabled(enabled && canUseSelectedLibrary, requester: requester)
    }

    /// Previews a session draft. Saving the default or an output profile is explicit.
    @discardableResult
    func setEqualizer(_ settings: EqualizerSettings) -> Bool {
        guard equalizerCanEdit() else { return false }
        playback.updateEqualizer(settings.normalized)
        equalizerPreferenceError = nil
        return true
    }

    @discardableResult
    func selectEqualizerPreset(id: String) -> Bool {
        guard equalizerCanEdit() else { return false }
        guard equalizerPresets.contains(where: { $0.id == id }) else {
            reportEqualizerError(EqualizerProfileError.missingPreset)
            return false
        }
        equalizerProfiles.selectPreset(id: id)
        equalizerPreferenceError = nil
        return true
    }

    @discardableResult
    func saveEqualizerPreset(name: String) async -> String? {
        guard equalizerCanEdit() else { return nil }
        do {
            let id = try await equalizerProfiles.savePreset(named: name)
            equalizerPreferenceError = nil
            return id
        } catch { reportEqualizerError(error); return nil }
    }

    @discardableResult
    func removeEqualizerPreset(id: String) async -> Bool {
        await performEqualizerChange { try await self.equalizerProfiles.deletePreset(id: id) }
    }

    @discardableResult
    func renameEqualizerPreset(id: String, name: String) async -> Bool {
        await performEqualizerChange { try await self.equalizerProfiles.renamePreset(id: id, to: name) }
    }

    @discardableResult
    func duplicateEqualizerPreset(id: String, name: String? = nil) async -> String? {
        guard equalizerCanEdit() else { return nil }
        guard let preset = equalizerPresets.first(where: { $0.id == id }) else {
            reportEqualizerError(EqualizerProfileError.missingPreset)
            return nil
        }
        do {
            let copied = try await equalizerProfiles.duplicatePreset(id: id,
                named: name ?? String(preset.name.prefix(75)) + " Copy")
            equalizerPreferenceError = nil
            return copied
        } catch { reportEqualizerError(error); return nil }
    }

    @discardableResult
    func updateEqualizerPreset(id: String) async -> Bool {
        guard equalizerProfiles.selectedPresetID == id else {
            reportEqualizerError(EqualizerProfileError.missingPreset)
            return false
        }
        return await performEqualizerChange { try await self.equalizerProfiles.saveChangesToSelectedPreset() }
    }

    @discardableResult
    func saveEqualizerAsDefault() async -> Bool {
        await performEqualizerChange { try await self.equalizerProfiles.useCurrentAsDefault() }
    }

    /// A cached label is not evidence that a pending route change succeeded.
    var canAssignEqualizerToOutput: Bool {
        guard isEqualizerReady, !equalizerProfiles.isSaving,
              equalizerProfiles.output.scope != .systemDefault, !playback.systemAirPlayAudioDestinationUnverified,
              let routing = outputRouting, !routing.isSelectingOutput, !routing.isRefreshingOutputs,
              !routing.nativePresentationIsOpen else { return false }
        let route = routing.snapshot
        guard route.context.epoch == libraryPresentationID, route.isComplete,
              let uid = route.configuredDevice?.uid, let requested = route.requestedDevice,
              requested.isSelectable, requested.uid == uid else { return false }
        return true
    }

    @discardableResult
    func assignEqualizerToOutput(useCategory: Bool = false, expectedOutputGeneration: UUID) async -> Bool {
        await performEqualizerChange {
            guard self.canAssignEqualizerToOutput else { throw EqualizerProfileError.outputChanged }
            try await self.equalizerProfiles.assignCurrentToOutput(
                useCategory: useCategory, expectedOutputGeneration: expectedOutputGeneration)
        }
    }

    @discardableResult
    func removeEqualizerOutputAssignment(id: String) async -> Bool {
        await performEqualizerChange { try await self.equalizerProfiles.removeOutputAssignment(id: id) }
    }

    func revertEqualizerChanges() {
        guard equalizerCanEdit() else { return }
        equalizerProfiles.revertChanges()
        equalizerPreferenceError = nil
    }

    func clearEqualizerOverride() {
        guard equalizerCanEdit() else { return }
        equalizerProfiles.clearSessionOverride()
        equalizerPreferenceError = nil
    }

    private func equalizerCanEdit() -> Bool {
        guard isEqualizerReady else { reportEqualizerError(EqualizerProfileError.notLoaded); return false }
        guard !equalizerProfiles.isSaving else { reportEqualizerError(EqualizerProfileError.busy); return false }
        return true
    }

    private func performEqualizerChange(_ operation: @MainActor () async throws -> Void) async -> Bool {
        guard equalizerCanEdit() else { return false }
        do {
            try await operation()
            equalizerPreferenceError = nil
            return true
        } catch { reportEqualizerError(error); return false }
    }

    private func reportEqualizerError(_ error: any Error) {
        equalizerPreferenceError = Self.safeMessage(for: error)
    }

    var sleepTimerAdmission: MacSleepTimerAdmission {
        .init(presentation: contextID, command: musicIntentCommands.current,
              occurrence: playback.currentEntryID, revision: playback.sleepTimer.revision)
    }

    @discardableResult
    func setSleepTimer(minutes: Double? = nil, endOfTrack: Bool = false, endOfAlbum: Bool = false,
                       expected: MacSleepTimerAdmission) -> Bool {
        guard expected == sleepTimerAdmission else { return false }
        if minutes != nil || endOfTrack || endOfAlbum {
            guard canUseSelectedLibrary, playback.currentTrack != nil else { return false }
        }
        if let minutes {
            guard minutes.isFinite, minutes > 0, minutes <= 1440 else { return false }
        }
        return playback.setSleepTimer(seconds: minutes.map { $0 * 60 }, endOfTrack: endOfTrack,
            endOfAlbum: endOfAlbum, expectedRevision: expected.revision)
    }

    /// Creates only a playlist on this Mac; the shared store commits its recovery journal atomically.
    func createLocalPlaylist(title: String, tracks: [Track] = []) async throws -> UUID {
        let title = try Self.validatedLocalPlaylistTitle(title)
        return try await withLocalPlaylistStore { store, account in
            guard tracks.allSatisfy({ $0.id.account == account }) else { throw MacLocalPlaylistError.invalidScope }
            return try await store.createLocalPlaylist(title: title, account: account, tracks: tracks).id
        }
    }

    func renameLocalPlaylist(id: UUID, title: String) async throws {
        let title = try Self.validatedLocalPlaylistTitle(title)
        try await withLocalPlaylistStore { store, account in
            _ = try await store.editLocalPlaylist(id, account: account, intent: .rename(title))
        }
    }

    func deleteLocalPlaylist(id: UUID) async throws {
        try await withLocalPlaylistStore { store, account in
            _ = try await store.editLocalPlaylist(id, account: account, intent: .delete)
        }
    }

    /// Every supplied occurrence gets a new identity, including deliberate repeated songs.
    func appendToLocalPlaylist(id: UUID, tracks: [Track]) async throws {
        guard !tracks.isEmpty else { return }
        let entries = tracks.map { PlaylistEntry(id: UUID().uuidString, track: $0) }
        try await withLocalPlaylistStore { store, account in
            guard tracks.allSatisfy({ $0.id.account == account }) else { throw MacLocalPlaylistError.invalidScope }
            _ = try await store.editLocalPlaylist(id, account: account, intent: .append(entries))
        }
    }

    func editVisibleLocalPlaylist(_ target: MacLocalPlaylistAdmission, edit: MacLocalPlaylistAdmission.Edit) async throws {
        guard !isEditingLocalPlaylists, canEditLocalPlaylists,
              target.acceptsEdit(playlistSnapshot(target)) else { throw MacLocalPlaylistError.invalidScope }
        try await withLocalPlaylistStore { store, account in
            try await target.apply(edit, in: store, account: account)
        }
    }

    func canUndoLocalPlaylist(_ id: UUID) -> Bool { canEditLocalPlaylists && localPlaylistUndoIDs.contains(id) }

    func undoLocalPlaylistEdit(id: UUID) async throws {
        try await withLocalPlaylistStore { store, account in
            try await store.undoLocalPlaylistEdit(id, account: account)
        }
    }

    /// Captures the canonical queue without altering playback or queue occurrence identities.
    func saveQueueAsLocalPlaylist(title: String) async throws -> UUID {
        guard playback.queue.allSatisfy({ $0.listeningReference == nil }) else { throw MacLocalPlaylistError.invalidScope }
        let snapshot = playback.queue.map(\.track)
        guard !snapshot.isEmpty else { throw MacLocalPlaylistError.emptyQueue }
        return try await createLocalPlaylist(title: title, tracks: snapshot)
    }

    /// The shared exporter strips media and artwork URLs from the portable JSON backup.
    func exportLocalPlaylist(id: UUID) async throws -> Data {
        try await withLocalPlaylistStore { store, account in
            try await store.exportLocalPlaylist(id, account: account)
        }
    }

    func previewLocalPlaylistImport(_ data: Data) async throws -> PlaylistImportPreview {
        guard data.count <= 5_242_880 else { throw MacLocalPlaylistError.invalidImport }
        return try await withLocalPlaylistStore { store, account in
            try await store.previewPlaylistImport(data, account: account)
        }
    }

    /// Resolves again when the user commits. Every occurrence must resolve; partial imports
    /// never silently drop songs, and the original backup remains unchanged.
    func importLocalPlaylist(_ data: Data, title: String) async throws -> UUID {
        guard data.count <= 5_242_880 else { throw MacLocalPlaylistError.invalidImport }
        let title = try Self.validatedLocalPlaylistTitle(title)
        return try await withLocalPlaylistStore { store, account in
            let preview = try await store.previewPlaylistImport(data, account: account)
            guard preview.unresolved.isEmpty else { throw MacLocalPlaylistError.unresolvedImport(preview.unresolved.count) }
            return try await store.createLocalPlaylist(title: title, account: account, tracks: preview.matched.map(\.track)).id
        }
    }

    func refreshLocalPlaylists() async throws {
        try await withLocalPlaylistStore { _, _ in () }
    }

    func playlistSuggestions(relatedTo seeds: [Track], excluding excludedIDs: Set<MediaID> = [],
                             limit: Int = 12) -> [MacPlaylistSuggestion] {
        if isUsingDeviceLibrary {
            guard canUseSelectedLibrary else { return [] }
            return MacPlaylistSuggestions.suggestions(from: tracks, relatedTo: seeds.filter { localRecord(for: $0) != nil },
                                                       excluding: excludedIDs, limit: limit)
        }
        guard !isDemo, let accountID else { return [] }
        return MacPlaylistSuggestions.suggestions(from: tracks + downloadedTracks,
                                                  relatedTo: seeds.filter { $0.id.account == accountID },
                                                  excluding: excludedIDs, limit: limit)
    }

    /// Calls are serialized in submission order, including export/refresh. Committed edits stay
    /// under their captured account even if the user changes accounts while disk work completes.
    private func withLocalPlaylistStore<Value: Sendable>(
        _ operation: @escaping @Sendable (LibraryStore, String) async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        guard canEditLocalPlaylists, let store, let account = accountID else {
            throw MacLocalPlaylistError.unavailable
        }
        let context = contextID
        let pendingID = UUID()
        let previous = localPlaylistTask
        pendingLocalPlaylistOperations.insert(pendingID)
        let task = Task { @MainActor [weak self] () throws -> Value in
            await previous?.value
            guard let self, self.contextID == context, self.accountID == account, !self.isDemo else {
                throw MacLocalPlaylistError.accountChanged
            }
            let value = try await operation(store, account)
            let lists = await store.localPlaylists(account: account)
            let journal = await store.playlistJournal(account: account)
            guard self.contextID == context, self.accountID == account, !self.isDemo else {
                throw MacLocalPlaylistError.accountChanged
            }
            self.localPlaylists = Self.sortedLocalPlaylists(lists)
            self.localPlaylistUndoIDs = Set(journal.map(\.playlistID))
            return value
        }
        localPlaylistTask = Task { _ = try? await task.value }
        defer { pendingLocalPlaylistOperations.remove(pendingID) }
        do { return try await task.value }
        catch {
            let failure = (error as? MacLocalPlaylistError) ?? .operationFailed(Self.safeMessage(for: error))
            if contextID == context { message = failure.localizedDescription }
            throw failure
        }
    }

    private static func sortedLocalPlaylists(_ playlists: [LocalPlaylist]) -> [LocalPlaylist] {
        playlists.sorted {
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    private static func validatedLocalPlaylistTitle(_ title: String) throws -> String {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let forbidden = CharacterSet.controlCharacters.union(.newlines)
        guard (1...200).contains(clean.count),
              title.unicodeScalars.allSatisfy({ !forbidden.contains($0) }) else {
            throw MacLocalPlaylistError.invalidTitle
        }
        return clean
    }

    func selectQueueEntry(_ id: UUID) {
        guard canUseSelectedLibrary, playback.queue.contains(where: { $0.id == id }) else { return }
        performQueueCommand { await $0.select(id) }
    }

    func removeQueueEntries(_ ids: Set<UUID>) {
        guard canUseSelectedLibrary else { return }
        let selected = Set(playback.queue.filter { ids.contains($0.id) }.map(\.id))
        guard !selected.isEmpty, selected == ids else { return }
        performQueueCommand(replacingSource: { _ in false }) { await $0.remove(selected) }
    }

    func moveQueueEntry(id: UUID, offset: Int) {
        guard canUseSelectedLibrary else { return }
        guard let index = playback.queue.firstIndex(where: { $0.id == id }), offset != 0 else { return }
        let target = min(max(0, index + offset), playback.queue.count - 1)
        guard target != index else { return }
        let destinationIndex = target > index ? target + 1 : target
        let destination = playback.queue.indices.contains(destinationIndex) ? playback.queue[destinationIndex].id : nil
        musicIntentCommands.admit()
        playback.move(id, before: destination)
    }

    func clearUpcoming() {
        guard canUseSelectedLibrary else { return }
        guard let index = playback.queue.firstIndex(where: { $0.id == playback.currentEntryID }) else { return }
        removeQueueEntries(Set(playback.queue.dropFirst(index + 1).map(\.id)))
    }

    func undoQueueEdit() {
        guard canUseSelectedLibrary, playback.canUndoQueue else { return }
        // The controller knows whether Undo restores a different source or just the order.
        performQueueCommand(replacingSource: { _ in false }) { await $0.undoQueue() }
    }

    /// Queries project only the explicitly selected device registry; parked Plex stays hidden.
    func musicIntentCatalog() async throws -> MacMusicIntentCatalog {
        await start()
        try Task.checkCancellation()
        guard canUseSelectedLibrary, let library = deviceLibraryID, let store,
              deviceCollection.libraryID == library else { throw MacMusicIntentError.chooseDeviceLibrary }
        let context = contextID, session = deviceCollection.librarySessionID
        let input = try await Self.readMusicIntentInput(store: store, library: library)
        try checkMusicIntentContext(context, library: library, session: session)
        let catalog = try await MacMusicIntentCatalog.project(contextID: context, libraryID: library,
            playlistSessionID: session, records: input.records, playlists: input.playlists,
            canSetEqualizer: isEqualizerReady && !equalizerProfiles.isSaving)
        try checkMusicIntentContext(context, library: library, session: session)
        return catalog
    }

    func intentPlayTrack(id: String, expectedContextID: UUID) async throws {
        try await performMusicIntent(.track(id), context: expectedContextID)
    }
    func intentPlayAlbum(id: String, expectedContextID: UUID) async throws {
        try await performMusicIntent(.album(id, availableOnly: nil), context: expectedContextID)
    }

    /// Command Search requires an explicit choice before skipping unavailable
    /// songs. The system Play Album intent continues to require the full album.
    func playAvailableDeviceAlbum(id: String, expected: MacAlbumPlayback, session: UUID) async throws {
        guard expected.isPartial, expected.selection.policy == .automatic else {
            throw MacMusicIntentError.contentUnavailable
        }
        try await performMusicIntent(.album(id, availableOnly: expected),
            context: expected.selection.presentation, session: session)
    }
    func intentPlayDevicePlaylist(id: String, expectedContextID: UUID,
                                 expectedPlaylistSessionID: UUID) async throws {
        try await performMusicIntent(.playlist(id), context: expectedContextID, session: expectedPlaylistSessionID)
    }
    func intentSetEqualizerEnabled(_ enabled: Bool, expectedContextID: UUID) throws {
        try Task.checkCancellation()
        guard contextID == expectedContextID else { throw MacMusicIntentError.contextChanged }
        guard canUseSelectedLibrary, deviceLibraryID != nil else { throw MacMusicIntentError.chooseDeviceLibrary }
        guard isEqualizerReady, !equalizerProfiles.isSaving else { throw MacMusicIntentError.equalizerNotReady }
        guard setEqualizer(MacMusicIntentCatalog.equalizerSettings(transport.equalizerSettings, enabled: enabled))
        else { throw MacMusicIntentError.equalizerNotReady }
    }

    private enum MusicIntentSelection: Sendable {
        case track(String), album(String, availableOnly: MacAlbumPlayback?), playlist(String)
    }
    private struct MusicIntentInput: Sendable {
        let records: [LocalMusicRecord]
        let playlists: [DevicePlaylist]
        let snapshot: DevicePlaylistSnapshot?
    }
    /// Registry and canonical playlist rows are captured together in one store visit.
    private static func readMusicIntentInput(store: isolated LibraryStore, library: DeviceLibraryID,
                                            playlist: DevicePlaylistID? = nil) throws -> MusicIntentInput {
        try Task.checkCancellation()
        guard store.validateDeviceLibrary(library) else { throw MacMusicIntentError.chooseDeviceLibrary }
        do {
            return try .init(records: store.localMusic(in: library), playlists: store.devicePlaylists(in: library),
                             snapshot: playlist.flatMap { try store.devicePlaylist($0, in: library) })
        } catch is CancellationError { throw CancellationError() }
        catch { throw MacMusicIntentError.contentUnavailable }
    }
    private func checkMusicIntentContext(_ context: UUID, library: DeviceLibraryID, session: UUID) throws {
        try Task.checkCancellation()
        guard contextID == context, canUseSelectedLibrary, deviceLibraryID == library,
              deviceCollection.libraryID == library, deviceCollection.librarySessionID == session
        else { throw MacMusicIntentError.contextChanged }
    }
    /// Selection and whole-registry admission occur in the same final store visit.
    private static func readMusicIntentSelection(store: isolated LibraryStore, library: DeviceLibraryID,
        selection: MusicIntentSelection, context: UUID, session: UUID) throws -> [Track] {
        let playlist: DevicePlaylistID?
        if case .playlist(let id) = selection { playlist = try MacMusicIntentCatalog.decodePlaylistID(id, in: library) }
        else { playlist = nil }
        let input = try readMusicIntentInput(store: store, library: library, playlist: playlist)
        switch selection {
        case .track(let id):
            guard let record = input.records.first(where: { MacMusicIntentCatalog.mediaID($0.id.mediaID) == id })
            else { throw MacMusicIntentError.contentUnavailable }
            return try MacMusicIntentCatalog.admittedTracks([record.track], records: input.records, in: library)
        case .album(let id, let expected):
            let catalog = try MacMusicIntentCatalog.make(contextID: context, libraryID: library,
                playlistSessionID: session, records: input.records, playlists: [], canSetEqualizer: false)
            guard let album = catalog.albums.first(where: { $0.id == id }) else { throw MacMusicIntentError.contentUnavailable }
            if let expected {
                let records = macUniqueMediaIndex(input.records, id: \.id.mediaID)
                let current = MacAlbumPlayback(album.tracks, source: .device(library, records: records), presentation: context)
                guard current.isPartial, expected == current else { throw MacMusicIntentError.contextChanged }
                return try MacMusicIntentCatalog.admittedTracks(current.selection.tracks, records: input.records, in: library)
            }
            return try MacMusicIntentCatalog.admittedTracks(album.tracks, records: input.records, in: library)
        case .playlist:
            guard let snapshot = input.snapshot else { throw MacMusicIntentError.contentUnavailable }
            return try MacMusicIntentCatalog.admittedPlaylist(snapshot, records: input.records, in: library)
        }
    }
    private func performMusicIntent(_ selection: MusicIntentSelection, context: UUID, session expectedSession: UUID? = nil) async throws {
        try Task.checkCancellation()
        guard contextID == context else { throw MacMusicIntentError.contextChanged }
        guard canUseSelectedLibrary, let library = deviceLibraryID, let store,
              deviceCollection.libraryID == library else { throw MacMusicIntentError.chooseDeviceLibrary }
        let session = deviceCollection.librarySessionID
        guard expectedSession == nil || expectedSession == session else { throw MacMusicIntentError.contextChanged }
        let command = musicIntentCommands.admit()
        let revision = playback.queueRevisionID
        let previousEntries = playback.queue.map(\.id), previousCurrent = playback.currentEntryID
        let selected = try await Self.readMusicIntentSelection(store: store, library: library,
            selection: selection, context: context, session: session)
        try checkMusicIntentContext(context, library: library, session: session)
        guard musicIntentCommands.isCurrent(command), playback.queueRevisionID == revision,
              playback.queue.map(\.id) == previousEntries,
              playback.currentEntryID == previousCurrent else { throw MacMusicIntentError.contextChanged }
        try checkMusicIntentContext(context, library: library, session: session)
        guard musicIntentCommands.isCurrent(command), playback.queueRevisionID == revision else { throw MacMusicIntentError.contextChanged }
        // Match the Store's current selection to the same immutable projection
        // used by the window and player, including any repeated occurrences.
        guard let projection = deviceMusicProjection, !selected.isEmpty,
              selected.allSatisfy({ projection.canPlay($0, in: library) }) else {
            throw MacMusicIntentError.contentUnavailable
        }
        transport.report(nil)
        let resolver = sourceResolver()
        let entries = selected.map { QueueEntry(track: $0) }
        let caller = MacPlaybackCallerCancellation()
        let task = Task { [weak self] in
            guard let self, !Task.isCancelled, !caller.isCancelled, self.contextID == context, self.canUseSelectedLibrary,
                  self.deviceLibraryID == library, self.deviceMusicProjection == projection,
                  self.deviceCollection.libraryID == library, self.deviceCollection.librarySessionID == session,
                  self.musicIntentCommands.isCurrent(command), self.playback.queueRevisionID == revision,
                  self.playback.queue.map(\.id) == previousEntries, self.playback.currentEntryID == previousCurrent else { return }
            let retirement = self.retireDeviceReceiverSourceOwner()
            guard !Task.isCancelled, self.contextID == context, self.canUseSelectedLibrary,
                  self.deviceLibraryID == library, self.deviceMusicProjection == projection,
                  self.deviceCollection.librarySessionID == session, self.musicIntentCommands.isCurrent(command), self.playback.queueRevisionID == revision,
                  self.playback.queue.map(\.id) == previousEntries,
                  self.playback.currentEntryID == previousCurrent, self.deviceReceiverSourceOperation == retirement,
                  self.deviceReceiverSourceOwner == nil, !caller.isCancelled else { return }
            self.dispatchPlayback(command)
            if self.playback.isPersonalQueue { self.saveQueue() }
            await self.playback.play(entries: entries, startingAtIndex: 0, acquisitionResolver: resolver)
        }
        pendingPlaybackTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { caller.cancel() }
        try checkMusicIntentContext(context, library: library, session: session)
        guard musicIntentCommands.isCurrent(command), musicIntentCommands.didDispatch(command)
        else { throw MacMusicIntentError.contextChanged }
        guard !task.isCancelled, playback.error == nil, playback.currentTrack?.id == selected.first?.id
        else { throw MacMusicIntentError.playbackUnavailable }
        await queueSaveTask?.value
        try checkMusicIntentContext(context, library: library, session: session)
        guard musicIntentCommands.isCurrent(command), musicIntentCommands.didDispatch(command)
        else { throw MacMusicIntentError.contextChanged }
    }

    /// Idempotent system commands use the same controller as every app window.
    func intentPause() async throws {
        guard canUseSelectedLibrary else { throw MacPlaybackActionError.noCurrentTrack }
        guard playback.currentEntryID != nil else { throw MacPlaybackActionError.noCurrentTrack }
        musicIntentCommands.admit()
        playback.pause()
    }

    func intentResume() async throws {
        guard canUseSelectedLibrary else { throw MacPlaybackActionError.noCurrentTrack }
        guard playback.currentEntryID != nil else { throw MacPlaybackActionError.noCurrentTrack }
        musicIntentCommands.admit()
        guard !playback.playbackRequested else { return }
        playback.resume()
    }

    func intentNext(expectedCurrentEntryID: UUID, stamp: MacPersonalQueueStamp) async throws {
        try Task.checkCancellation()
        guard canUseSelectedLibrary else { throw MacPlaybackActionError.noCurrentTrack }
        guard stamp == personalQueueStamp, playback.currentEntryID == expectedCurrentEntryID else {
            throw MacPlaybackActionError.queueChanged
        }
        guard let index = playback.queue.firstIndex(where: { $0.id == expectedCurrentEntryID }),
              index + 1 < playback.queue.count || playback.repeatMode == .all else {
            throw MacPlaybackActionError.noFollowingTrack
        }
        let command = musicIntentCommands.admit()
        let capture = queueCommand
        let caller = MacPlaybackCallerCancellation()
        let task = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.canUseSelectedLibrary,
                  self.queueCommand == capture, self.musicIntentCommands.isCurrent(command),
                  self.playback.queue.last?.id != expectedCurrentEntryID || self.playback.repeatMode == .all,
                  !caller.isCancelled else { return }
            self.dispatchPlayback(command)
            await self.playback.next()
        }
        pendingPlaybackTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { caller.cancel() }
        try Task.checkCancellation()
        guard musicIntentCommands.didDispatch(command) else { throw MacPlaybackActionError.queueChanged }
    }

    func download(_ tracks: [Track]) {
        guard !tracks.isEmpty, canDownload,
              let context = captureDownloadedPlaylistContext(), let store else { return }
        var seen: Set<MediaID> = []
        let unique = tracks.filter {
            $0.id.account == context.accountID && $0.id.server == context.serverID && seen.insert($0.id).inserted
        }
        guard !unique.isEmpty else { return }
        do {
            _ = try startDownloadOperation(.originals, context: context, collectionID: nil) { owner in
                self.activeDownloadIDs = Set(unique.map(\.id))
                for track in unique {
                    _ = try await self.acquireDownloadedOriginal(track, retentionID: Self.retentionID(for: track.id),
                        context: context, owner: owner, store: store, completed: 0, total: unique.count)
                    try await self.refreshDownloadedMusic(context: context, owner: owner, store: store)
                }
                self.message = "Your downloads are ready on this Mac."
                return nil
            }
        } catch { message = Self.safeMessage(for: error) }
    }

    /// Uses the same selected-person facts as remote editing, with an independent ABA epoch.
    /// Capturing this value neither requests a Client lease nor grants any new authorization.
    func captureDownloadedPlaylistContext() -> MacDownloadedPlaylistContext? {
        guard signedIn, !isDemo, !isRestoringAccount, !isHomeProfileLocked, !showProfilePicker,
              !isUsingDeviceLibrary, !isLoadingDeviceLibrary, let store,
              let authorizationAccountID, let accountID, let currentProfileID,
              currentProfileID == accountID else { return nil }
        return .init(id: downloadedPlaylistEpoch, storeIdentity: ObjectIdentifier(store),
            presentationID: libraryPresentationID, authorizationAccountID: authorizationAccountID,
            accountID: accountID, profileID: currentProfileID, serverID: selectedServerID, libraryID: selectedLibraryID)
    }

    func matchesDownloadedPlaylistContext(_ context: MacDownloadedPlaylistContext) -> Bool {
        context.id == downloadedPlaylistEpoch && captureDownloadedPlaylistContext() == context
    }

    private func checkDownloadedPlaylistContext(_ context: MacDownloadedPlaylistContext) throws {
        try Task.checkCancellation()
        guard matchesDownloadedPlaylistContext(context) else { throw MacDownloadedPlaylistError.contextChanged }
        guard !downloadsRequireReopen else { throw MacDownloadedPlaylistError.reopenLibrary }
    }

    private static func downloadedPlaylistRemovalKey(account: String, collectionID: String) -> String {
        Data(account.utf8).base64EncodedString() + ":" + Data(collectionID.utf8).base64EncodedString()
    }

    private func checkDownloadOperation(_ owner: UUID, context: MacDownloadedPlaylistContext) throws {
        try checkDownloadedPlaylistContext(context)
        guard transferOwner == owner else { throw CancellationError() }
        if let id = activeDownloadedPlaylistID,
           removedDownloadedPlaylists.contains(Self.downloadedPlaylistRemovalKey(account: context.accountID, collectionID: id)) {
            throw MacDownloadedPlaylistError.removed
        }
    }

    /// Admission is synchronous. The one handle includes retired work, membership and all nested awaits.
    private func startDownloadOperation(_ kind: MacOfflineOperation, context: MacDownloadedPlaylistContext, collectionID: String?,
        removalCollectionID: String? = nil,
        operation: @escaping @MainActor (UUID) async throws -> DownloadCollection?) throws -> Task<DownloadCollection?, any Error> {
        try checkDownloadedPlaylistContext(context)
        guard kind.permitsAcquisitionOrRemoval(canAcquire: canRequestOfflineOriginals) else {
            throw PlexError.downloadEligibilityUnverified
        }
        let isRemoval = kind == .removal
        guard !isBusy, (isRemoval || !isRemovingDownloads), transferTask == nil else { throw MacDownloadedPlaylistError.busy }
        if let collectionID,
           removedDownloadedPlaylists.contains(Self.downloadedPlaylistRemovalKey(account: context.accountID, collectionID: collectionID)) {
            throw MacDownloadedPlaylistError.removed
        }
        let owner = UUID(), retirement = transferRetirement, recovery = selectedPlexRecoveryIdentity()
        transferOwner = owner
        isTransferringDownloads = true
        activeDownloadedPlaylistID = collectionID
        downloadedPlaylistError = nil
        if isRemoval, let removalCollectionID {
            // Cancellation while waiting for old work still belongs to this removal lifetime.
            downloadedPlaylistOperation = .init(id: owner, collectionID: removalCollectionID, phase: .removing)
        }
        let task = Task { @MainActor [self] () throws -> DownloadCollection? in
            defer {
                if downloadedPlaylistCaptureDraft?.owner == owner { downloadedPlaylistCaptureDraft = nil }
                if transferOwner == owner {
                    transferTask = nil; transferOwner = nil; activeDownloadIDs = []; activeDownloadedPlaylistID = nil
                    isTransferringDownloads = false
                    if isRemoval { isRemovingDownloads = false }
                }
            }
            await retirement?.value
            do {
                try checkDownloadOperation(owner, context: context)
                return try await operation(owner)
            } catch {
                if await recoverLockedPlexProfile(from: error, identity: recovery) { throw error }
                if let store, matchesDownloadedPlaylistContext(context), await hideRetiredDownloads(in: store) {
                    throw MacDownloadedPlaylistError.reopenLibrary
                }
                if transferOwner == owner, matchesDownloadedPlaylistContext(context) {
                    let cancelled = Task.isCancelled || error is CancellationError || (error as? MusicError) == .cancelled
                    let text = Self.safeMessage(for: error)
                    message = text
                    if activeDownloadedPlaylistID != nil || downloadedPlaylistOperation?.id == owner {
                        downloadedPlaylistError = text
                        downloadedPlaylistOperation?.phase = cancelled ? .cancelled : .failed
                        // A failed acquisition keeps the durable full snapshot. A failed read never becomes [].
                        if let store {
                            do {
                                let snapshots: [DownloadedPlaylistSnapshot]
                                if isRemoval {
                                    // The cancelled caller cannot make a Store read succeed. A fresh read-only
                                    // task obtains genuine membership and is joined by this whole operation.
                                    let reconciliation = Task { try await store.downloadedPlaylistSnapshots(account: context.accountID) }
                                    snapshots = try await reconciliation.value
                                } else {
                                    snapshots = try await store.downloadedPlaylistSnapshots(account: context.accountID)
                                }
                                if transferOwner == owner, matchesDownloadedPlaylistContext(context) {
                                    if isRemoval, downloadedPlaylistOperation?.id == owner,
                                       let id = downloadedPlaylistOperation?.collectionID,
                                       snapshots.contains(where: { $0.id == id }) {
                                        // Only genuine surviving Store membership releases a failed removal's tombstone.
                                        removedDownloadedPlaylists.remove(Self.downloadedPlaylistRemovalKey(account: context.accountID, collectionID: id))
                                    }
                                    publishDownloadedPlaylists(snapshots, context: context)
                                    if !cancelled, let id = activeDownloadedPlaylistID,
                                       let saved = snapshots.first(where: { $0.id == id }),
                                       saved.availableOccurrenceCount < saved.totalOccurrenceCount {
                                        downloadedPlaylistOperation?.phase = .partial
                                    }
                                }
                            } catch {
                                if transferOwner == owner, matchesDownloadedPlaylistContext(context) {
                                    downloadedPlaylistError = text + " The saved playlist list could not be refreshed."
                                }
                            }
                        }
                    }
                }
                throw error
            }
        }
        transferTask = task
        return task
    }

    private func awaitDownloadOperation(_ task: Task<DownloadCollection?, any Error>) async throws -> DownloadCollection? {
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// Retired handles are kept until their entire operation settles, including noncooperative awaits.
    private func retireDownloadOperation() {
        let previous = transferRetirement, task = transferTask
        task?.cancel()
        transferTask = nil; transferOwner = nil; activeDownloadIDs = []; activeDownloadedPlaylistID = nil
        originalDownloadProgressOwner = nil
        isTransferringDownloads = false
        isRemovingDownloads = false
        if previous != nil || task != nil {
            transferRetirement = Task { await previous?.value; _ = try? await task?.value }
        }
    }

    private func retireDownloadedPlaylistContext() {
        storageWork?.cancel()
        retireSavedPlayCheck()
        downloadedPlaylistEpoch = UUID()
        playlistReadIDs.removeAll()
        retireDownloadOperation()
        clearSavedListings()
        downloadedPlaylistOperation = nil; downloadedPlaylistError = nil; isRemovingDownloads = false
    }

    private func clearSavedListings() {
        downloadedPlaylistReadOwner = nil
        downloadedPlaylistSnapshots = []; downloadedPlaylistPresentationContext = nil
        downloadedPlaylistRevision = UUID(); isLoadingDownloadedPlaylists = false
    }

    /// A smart playlist may contain thousands of loaded rows. Neither opening it
    /// nor checking a stale Save should compare those rows on the main actor.
    @concurrent
    private static func matchesPlaylistRead(_ playlist: MusicPlaylist, listing: MusicPlaylist,
                                            entries: [PlaylistEntry]? = nil) async -> Bool {
        guard playlist.hasSameListing(as: listing) else { return false }
        guard let entries else { return true }
        return playlist.acceptsEntries(entries)
    }

    /// Reject an earlier detail even if a later visit loaded the same songs again.
    private func reviewedPlaylistDocument(_ playlist: MusicPlaylist, review: MacPlaylistSaveReview) throws -> PlaylistMutationDocument? {
        let changed = MacDownloadedPlaylistError.playlistChanged
        guard !isBusy else { throw changed }
        let scope = PlaylistMutationScope(account: playlist.id.account, server: playlist.id.server,
            target: .playlist(playlist.id.key))
        switch review {
        case .loaded(let read):
            guard playlistReadIDs[playlist.id] == read else { throw changed }
            return nil
        case .readOnly(let read, let context, let publication):
            guard playlistReadIDs[playlist.id] == read, matchesRemotePlaylistContext(context),
                  let visible = remotePlaylistPresentations.first(where: { $0.context == context && $0.scope == scope }),
                  visible.savePublication == publication, visible.document == nil, visible.commandState == nil,
                  visible.readState == .unavailable(.readOnly) else { throw changed }
            return nil
        case .editor(let editor, let revision, let publication):
            guard matchesRemotePlaylistContext(editor),
                  let visible = remotePlaylistPresentations.first(where: {
                      $0.context == editor && ($0.scope == scope || $0.document?.acknowledged?.scope == scope)
                  }), visible.savePublication == publication, visible.readState == .current, visible.commandState == nil,
                  let document = visible.document, document.revision == revision,
                  !document.acknowledgedMissing, !document.projection.isDeleted, document.conflictedCopy == nil,
                  let snapshot = document.acknowledged, snapshot.scope == scope, snapshot.evidence == .stableComplete,
                  snapshot.title == document.projection.title, snapshot.title == playlist.title,
                  snapshot.isSmart == playlist.isSmart else { throw changed }
            return document
        }
    }

    /// Check all displayed occurrences off the UI actor. Repeats are distinguished
    /// by the server's occurrence IDs, never by song, title or position alone.
    @concurrent
    private static func reviewedOccurrences(_ playlist: MusicPlaylist, document: PlaylistMutationDocument?,
        entries: [PlaylistEntry], listings: [MusicPlaylist]) async throws -> [DownloadedPlaylistOccurrence] {
        try Task.checkCancellation()
        let changed = MacDownloadedPlaylistError.playlistChanged
        var summary = playlist
        summary.entries = []
        var matches = listings.lazy.filter { $0.id == playlist.id }.makeIterator()
        guard let fresh = matches.next(), matches.next() == nil, summary.hasSameListing(as: fresh) else { throw changed }
        if let document {
            let rows = try document.projection.entries.map { row in
                guard let occurrence = row.serverID else { throw changed }
                return PlaylistEntry(id: occurrence, track: row.track)
            }
            guard let snapshot = document.acknowledged,
                  playlist.matchesDisplayedEntries(rows, fetched: snapshot.entries),
                  playlist.matchesDisplayedEntries(rows, fetched: entries) else { throw changed }
        } else {
            guard playlist.matchesDisplayedEntries(playlist.entries, fetched: entries) else { throw changed }
        }
        try Task.checkCancellation()
        // One transfer per recording must be able to serve every occurrence.
        var originals: [MediaID: Track] = [:]
        return try entries.map { entry in
            if let previous = originals.updateValue(entry.track, forKey: entry.track.id),
               !previous.matchesDisplayedTrack(entry.track) { throw changed }
            return DownloadedPlaylistOccurrence(track: entry.track)
        }
    }

    /// Only a successful complete throwing Plex read may create a new fixed saved copy.
    @discardableResult
    func captureDownloadedPlaylist(_ playlist: MusicPlaylist, review: MacPlaylistSaveReview,
                                   expectedContext context: MacDownloadedPlaylistContext) async throws -> DownloadCollection {
        try checkDownloadedPlaylistContext(context)
        guard canRequestOfflineOriginals else { throw PlexError.downloadEligibilityUnverified }
        guard let store, playlist.id.account == context.accountID, playlist.id.server == context.serverID,
              !playlist.id.library.isEmpty, !playlist.id.key.isEmpty else { throw MacDownloadedPlaylistError.unavailable }
        let task = try startDownloadOperation(.capture, context: context, collectionID: nil) { owner in
            self.downloadedPlaylistOperation = .init(id: owner, collectionID: nil, phase: .readingMembership)
            guard playlist.id.library == context.libraryID,
                  let server = self.servers.first(where: { $0.id == context.serverID }),
                  let library = self.libraries.first(where: { $0.id == context.libraryID }),
                  let listing = self.playlists.first(where: { $0.id == playlist.id }),
                  await Self.matchesPlaylistRead(playlist, listing: listing) else { throw MacDownloadedPlaylistError.playlistChanged }
            try self.checkDownloadOperation(owner, context: context)
            let document = try self.reviewedPlaylistDocument(playlist, review: review)
            let entries = try await self.plex.playlistEntries(playlist: playlist)
            try self.checkDownloadOperation(owner, context: context)
            _ = try self.reviewedPlaylistDocument(playlist, review: review)
            // Membership pages do not carry a trustworthy title or declared count.
            let listings = try await self.plex.playlists(server: server, library: library)
            try self.checkDownloadOperation(owner, context: context)
            let occurrences = try await Self.reviewedOccurrences(playlist, document: document, entries: entries, listings: listings)
            try self.checkDownloadOperation(owner, context: context)
            _ = try self.reviewedPlaylistDocument(playlist, review: review)
            let draft = MacDownloadedPlaylistCaptureDraft(owner: owner, context: context,
                collectionID: "mac-playlist:" + UUID().uuidString.lowercased(), title: playlist.title,
                origin: .plex(playlist.id), occurrences: occurrences, savedAt: .now)
            self.downloadedPlaylistCaptureDraft = draft
            self.activeDownloadedPlaylistID = draft.collectionID
            self.downloadedPlaylistOperation = .init(id: owner, collectionID: draft.collectionID, phase: .savingSnapshot)
            try self.checkDownloadOperation(owner, context: context)
            let collection = try await store.saveDownloadedPlaylistSnapshot(collectionID: draft.collectionID,
                account: draft.context.accountID, title: draft.title, origin: draft.origin,
                occurrences: draft.occurrences, savedAt: draft.savedAt)
            try self.checkDownloadOperation(owner, context: context)
            try await self.retainDownloadedPlaylistOriginals(collection, context: context, owner: owner, store: store)
            return collection
        }
        guard let collection = try await awaitDownloadOperation(task) else { throw LibraryStoreError.invalidPlaylist }
        return collection
    }

    /// Retries the identical persisted copy; it never rereads or replaces remote membership.
    func retryDownloadedPlaylist(_ collectionID: String, expectedContext context: MacDownloadedPlaylistContext) async throws {
        guard let store else { throw MacDownloadedPlaylistError.unavailable }
        let task = try startDownloadOperation(.retry, context: context, collectionID: collectionID) { owner in
            self.downloadedPlaylistOperation = .init(id: owner, collectionID: collectionID, phase: .retainingOriginals)
            let snapshots = try await store.downloadedPlaylistSnapshots(account: context.accountID)
            try self.checkDownloadOperation(owner, context: context)
            guard let saved = snapshots.first(where: { $0.id == collectionID }) else { throw LibraryStoreError.missingPlaylist }
            try await self.retainDownloadedPlaylistOriginals(saved.collection, context: context, owner: owner, store: store)
            return saved.collection
        }
        _ = try await awaitDownloadOperation(task)
    }

    private func retainDownloadedPlaylistOriginals(_ collection: DownloadCollection,
        context: MacDownloadedPlaylistContext, owner: UUID, store: LibraryStore) async throws {
        var seen: Set<MediaID> = []
        let unique = collection.tracks.filter { seen.insert($0.id).inserted }
        activeDownloadIDs = Set(unique.map(\.id))
        try await refreshDownloadedMusic(context: context, owner: owner, store: store)
        for (index, track) in unique.enumerated() {
            try checkDownloadOperation(owner, context: context)
            downloadedPlaylistOperation?.phase = .retainingOriginals
            _ = try await acquireDownloadedOriginal(track, retentionID: collection.id, context: context,
                owner: owner, store: store, completed: index, total: unique.count)
            try await refreshDownloadedMusic(context: context, owner: owner, store: store)
        }
        try checkDownloadOperation(owner, context: context)
        guard let saved = downloadedPlaylistSnapshots.first(where: { $0.id == collection.id })
        else { throw LibraryStoreError.missingPlaylist }
        downloadedPlaylistOperation?.phase = saved.availableOccurrenceCount == saved.totalOccurrenceCount ? .ready : .partial
        if saved.occurrences.isEmpty { message = "An empty saved copy is available on this Mac." }
        else if saved.availableOccurrenceCount == saved.totalOccurrenceCount { message = "Your saved playlist is ready on this Mac." }
        else { message = "The saved playlist is incomplete. Retry to download its missing originals." }
    }

    /// Admits exact recorded sole-part Originals and verifies local bytes before any Client access.
    private func acquireDownloadedOriginal(_ track: Track, retentionID: String, context: MacDownloadedPlaylistContext,
        owner: UUID, store: LibraryStore, completed: Int, total: Int) async throws -> Bool {
        try checkDownloadOperation(owner, context: context)
        guard canRequestOfflineOriginals else { throw PlexError.downloadEligibilityUnverified }
        guard track.id.account == context.accountID, track.id.server == context.serverID else {
            throw LibraryStoreError.invalidScope
        }
        var reused = false
        let retained = await store.downloads(account: context.accountID)
        try checkDownloadOperation(owner, context: context)
        let candidates = retained.filter { $0.id == track.id }
        if track.parts.count == 1, candidates.count == 1, let candidate = candidates.first,
           track.matchesRetainedOriginal(candidate.track, bytes: candidate.bytes), candidate.quality == .original {
            do {
                let localURL = try await store.localURL(for: track.id)
                try checkDownloadOperation(owner, context: context)
                if localURL != nil {
                    try await store.retain(original: candidate, retentionID: retentionID)
                    try checkDownloadOperation(owner, context: context)
                    let current = await store.downloads(account: context.accountID)
                    try checkDownloadOperation(owner, context: context)
                    let currentCandidates = current.filter { $0.id == track.id }
                    reused = currentCandidates.count == 1 && currentCandidates.first == candidate
                }
            } catch LibraryStoreError.corruptFile { /* A genuinely authorized request is required below. */ }
        }
        try checkDownloadOperation(owner, context: context)
        if !reused {
            guard track.parts.count == 1, let part = track.parts.first else { throw MusicError.unsupportedMedia }
            let request = try await plex.mediaRequest(track: track, download: true)
            try checkDownloadOperation(owner, context: context)
            let progressOwner = UUID()
            originalDownloadProgressOwner = progressOwner
            defer { if originalDownloadProgressOwner == progressOwner { originalDownloadProgressOwner = nil } }
            let progress: @Sendable (Int64, Int64?) -> Void = { [weak self] bytes, expected in
                Task { @MainActor [weak self] in
                    guard let self, self.transferOwner == owner, self.transferTask?.isCancelled == false,
                          self.matchesDownloadedPlaylistContext(context),
                          self.originalDownloadProgressOwner == progressOwner,
                          self.activeDownloadedPlaylistID == retentionID,
                          !self.removedDownloadedPlaylists.contains(Self.downloadedPlaylistRemovalKey(account: context.accountID, collectionID: retentionID))
                    else { return }
                    self.downloadedPlaylistOperation?.phase = .downloading(track: track.id, completed: completed,
                        total: total, bytes: max(0, bytes), expectedBytes: expected)
                }
            }
            _ = try await originalDownloadOperation(store, track, part, request, retentionID, progress)
            try checkDownloadOperation(owner, context: context)
        }
        if let artworkStore {
            // A saved-byte reuse never makes an artwork authorization request.
            let request: AuthorizedRequest?
            if reused { request = nil }
            else { request = await plexArtworkRequest(for: track, recovery: selectedPlexRecoveryIdentity()) }
            try checkDownloadOperation(owner, context: context)
            _ = await artworkStore.retainArtwork(for: track, request: request, pixelSize: 1000)
            try checkDownloadOperation(owner, context: context)
        }
        return reused
    }

    private func publishDownloadedPlaylists(_ snapshots: [DownloadedPlaylistSnapshot], context: MacDownloadedPlaylistContext) {
        guard !downloadsRequireReopen, matchesDownloadedPlaylistContext(context) else { return }
        let activeRemovalID: String?
        if isRemovingDownloads, let state = downloadedPlaylistOperation,
           transferOwner == state.id, case .removing = state.phase {
            activeRemovalID = state.collectionID
        } else { activeRemovalID = nil }
        // All callers have joined retired work and read the genuine current Store. Reconcile
        // only observed retained IDs; absent/unknown copies and an active removal stay blocked.
        for snapshot in snapshots where snapshot.collection.account == context.accountID && snapshot.id != activeRemovalID {
            removedDownloadedPlaylists.remove(Self.downloadedPlaylistRemovalKey(account: context.accountID, collectionID: snapshot.id))
        }
        downloadedPlaylistReadOwner = nil; isLoadingDownloadedPlaylists = false
        downloadedPlaylistSnapshots = snapshots
        downloadedPlaylistPresentationContext = context
        downloadedPlaylistRevision = UUID()
    }

    private func refreshDownloadedMusic(context: MacDownloadedPlaylistContext, owner: UUID, store: LibraryStore) async throws {
        try checkDownloadOperation(owner, context: context)
        let saved = try await MacSavedMusicInventory.read(in: store, account: context.accountID)
        try checkDownloadOperation(owner, context: context)
        publishDownloadedPlaylists(saved.playlists, context: context)
        publishRetainedFiles(saved.retained)
    }

    /// This saved-list read is one genuine Store turn and never calls Plex.
    func refreshDownloadedPlaylists(expectedContext context: MacDownloadedPlaylistContext) async throws {
        try checkDownloadedPlaylistContext(context)
        guard let store else { throw MacDownloadedPlaylistError.unavailable }
        let owner = UUID(); downloadedPlaylistReadOwner = owner; isLoadingDownloadedPlaylists = true
        defer { if downloadedPlaylistReadOwner == owner { isLoadingDownloadedPlaylists = false } }
        do {
            let retirement = transferRetirement
            await retirement?.value
            try checkDownloadedPlaylistContext(context)
            let saved = try await MacSavedMusicInventory.read(in: store, account: context.accountID)
            try checkDownloadedPlaylistContext(context)
            guard downloadedPlaylistReadOwner == owner else { throw CancellationError() }
            publishDownloadedPlaylists(saved.playlists, context: context)
            publishRetainedFiles(saved.retained)
            downloadedPlaylistError = nil
        } catch {
            if await hideRetiredDownloads(in: store) { throw error }
            if !Task.isCancelled, downloadedPlaylistReadOwner == owner, matchesDownloadedPlaylistContext(context) {
                downloadedPlaylistError = Self.safeMessage(for: error)
            }
            throw error
        }
    }

    /// Saved-copy covers are cache-only. A miss never requests Plex artwork authorization.
    func downloadedPlaylistArtworkData(for track: Track, expectedContext context: MacDownloadedPlaylistContext,
                                      pixels: Int = 600) async throws -> Data? {
        try checkDownloadedPlaylistContext(context)
        guard track.id.account == context.accountID else { throw MacDownloadedPlaylistError.unavailable }
        let retirement = transferRetirement
        await retirement?.value
        try checkDownloadedPlaylistContext(context)
        guard let artworkStore else { return nil }
        let data = await artworkStore.imageData(for: track, request: nil, pixelSize: pixels)
        try checkDownloadedPlaylistContext(context)
        return data
    }

    /// Cancellation is awaitable; it does not delete the committed fixed snapshot.
    func cancelDownloadedPlaylistOperation(expectedContext context: MacDownloadedPlaylistContext) async throws {
        try checkDownloadedPlaylistContext(context)
        guard transferTask != nil else { return }
        let state = downloadedPlaylistOperation
        downloadedPlaylistOperation?.phase = .cancelling
        retireDownloadOperation()
        await transferRetirement?.value
        try checkDownloadedPlaylistContext(context)
        if transferOwner == nil, let state {
            downloadedPlaylistOperation = .init(id: state.id, collectionID: state.collectionID, phase: .cancelled)
            try await refreshDownloadedPlaylists(expectedContext: context)
        }
    }

    /// Tombstone BEFORE cancelling, drain the whole producer, then remove only this Mac's retention.
    func removeDownloadedPlaylist(_ collectionID: String, expectedContext context: MacDownloadedPlaylistContext) async throws {
        try checkDownloadedPlaylistContext(context)
        guard !isBusy, !isRemovingDownloads, let store,
              transferTask == nil || activeDownloadedPlaylistID == collectionID else { throw MacDownloadedPlaylistError.busy }
        removedDownloadedPlaylists.insert(Self.downloadedPlaylistRemovalKey(account: context.accountID, collectionID: collectionID))
        retireDownloadOperation()
        isRemovingDownloads = true
        let task: Task<DownloadCollection?, any Error>
        do {
            task = try startDownloadOperation(.removal, context: context, collectionID: nil, removalCollectionID: collectionID) { owner in
                let before = try await store.downloadedPlaylistSnapshots(account: context.accountID)
                try self.checkDownloadOperation(owner, context: context)
                guard let saved = before.first(where: { $0.id == collectionID }) else { throw LibraryStoreError.missingPlaylist }
                // Preserve artwork while any original still exists (including a decoder lease).
                var artworkOriginals: [MediaID: URL] = [:]
                if self.artworkStore != nil {
                    for track in saved.collection.tracks where artworkOriginals[track.id] == nil {
                        if let url = try? await store.localURL(for: track.id) { artworkOriginals[track.id] = url }
                        try self.checkDownloadOperation(owner, context: context)
                    }
                }
                try self.checkDownloadOperation(owner, context: context)
                try await store.removeRetention(collectionID, account: context.accountID)
                try self.checkDownloadOperation(owner, context: context)
                try await self.refreshDownloadedMusic(context: context, owner: owner, store: store)
                if let artworkStore = self.artworkStore {
                    var seen: Set<MediaID> = []
                    for track in saved.collection.tracks where !self.downloadedIDs.contains(track.id) && seen.insert(track.id).inserted {
                        guard self.playbackLeaseIDs.isEmpty, let original = artworkOriginals[track.id],
                              !FileManager.default.fileExists(atPath: original.path) else { continue }
                        await artworkStore.releaseArtwork(for: track)
                        try self.checkDownloadOperation(owner, context: context)
                    }
                }
                self.downloadedPlaylistOperation = nil
                return nil
            }
        } catch { isRemovingDownloads = false; throw error }
        _ = try await awaitDownloadOperation(task)
    }

    /// Non-dispatching projection for the currently presented saved copy.
    func downloadedPlaylistQueueEntries(_ collectionID: String, selectedOccurrenceIDs: Set<UUID>? = nil,
                                        expectedContext context: MacDownloadedPlaylistContext) async throws -> [QueueEntry] {
        try checkDownloadedPlaylistContext(context)
        guard let displayed = downloadedPlaylistSnapshots.first(where: { $0.id == collectionID }) else {
            throw MacDownloadedPlaylistError.removed
        }
        return try await downloadedPlaylistPlayback(displayed, selectedOccurrenceIDs: selectedOccurrenceIDs,
                                                    expectedContext: context).entries
    }

    /// Compare the actual click with the current listing and the Store in one actor turn.
    /// The artifact map lives only for the queue's lifetime, never in a saved queue or route.
    private static func checkedDownloadedPlaylist(_ displayed: DownloadedPlaylistSnapshot,
        listed: DownloadedPlaylistSnapshot, selected: Set<UUID>?, account: String, in store: isolated LibraryStore
    ) throws -> (entries: [QueueEntry], originals: [UUID: UUID]) {
        try Task.checkCancellation()
        guard displayed.hasSamePlaybackSelection(as: listed) else { throw MacDownloadedPlaylistError.selectionChanged }
        if let selected {
            guard !selected.isEmpty, selected.isSubset(of: displayed.occurrences.map(\.id)) else {
                throw MacDownloadedPlaylistError.invalidSelection
            }
            if selected.isDisjoint(with: displayed.availableOccurrenceIDs) { return ([], [:]) }
        }
        guard displayed.availableOccurrenceCount > 0 else { return ([], [:]) }
        do {
            let tracks = try store.verifiedDownloadedPlaylist(displayed, account: account, selectedOccurrenceIDs: selected)
            let entries = tracks.map { QueueEntry(track: $0, playbackPolicy: .downloadedOnly) }
            return (entries, try displayed.playbackOriginals(for: entries))
        } catch LibraryStoreError.missingPlaylist {
            throw MacDownloadedPlaylistError.removed
        } catch LibraryStoreError.missingOccurrence {
            throw MacDownloadedPlaylistError.selectionChanged
        } catch MusicError.storage {
            throw MacDownloadedPlaylistError.reopenLibrary
        } catch {
            try Task.checkCancellation()
            throw MacDownloadedPlaylistError.verificationFailed
        }
    }

    private func downloadedPlaylistPlayback(_ displayed: DownloadedPlaylistSnapshot, selectedOccurrenceIDs: Set<UUID>?,
        expectedContext context: MacDownloadedPlaylistContext, queueRequest: UUID? = nil
    ) async throws -> (entries: [QueueEntry], originals: [UUID: UUID]) {
        try checkDownloadedPlaylistContext(context)
        guard let store, downloadedPlaylistPresentationContext == context else { throw MacDownloadedPlaylistError.contextChanged }
        let key = Self.downloadedPlaylistRemovalKey(account: context.accountID, collectionID: displayed.id)
        guard !removedDownloadedPlaylists.contains(key),
              let listed = downloadedPlaylistSnapshots.first(where: { $0.id == displayed.id }) else {
            throw MacDownloadedPlaylistError.removed
        }
        let revision = downloadedPlaylistRevision
        let plan: (entries: [QueueEntry], originals: [UUID: UUID])
        do {
            let read = { @Sendable in
                try await Self.checkedDownloadedPlaylist(displayed, listed: listed, selected: selectedOccurrenceIDs,
                                                         account: context.accountID, in: store)
            }
            if let queueRequest {
                // Keep the file check cancellable across windows. Join it here
                // so listing and removal checks below still run after the wait.
                guard pendingSavedPlayID == queueRequest else { throw CancellationError() }
                let check = Task(operation: read)
                savedPlaylistCheck = check
                let result = await withTaskCancellationHandler {
                    await check.result
                } onCancel: { check.cancel() }
                try Task.checkCancellation()
                guard pendingSavedPlayID == queueRequest else { throw CancellationError() }
                plan = try result.get()
            } else {
                // A read-only projection never owns the player's Cancel button.
                plan = try await read()
            }
        } catch MacDownloadedPlaylistError.reopenLibrary {
            _ = await hideRetiredDownloads(in: store)
            throw MacDownloadedPlaylistError.reopenLibrary
        }
        try checkDownloadedPlaylistContext(context)
        // A second window may have republished exactly the same saved copy
        // during verification. Check that listing once without rehashing audio.
        if revision != downloadedPlaylistRevision {
            let refreshed = downloadedPlaylistRevision
            guard let latest = downloadedPlaylistSnapshots.first(where: { $0.id == displayed.id }) else {
                throw MacDownloadedPlaylistError.removed
            }
            let matches = await Self.sameDownloadedPlaylist(displayed, latest)
            if let queueRequest, pendingSavedPlayID != queueRequest { throw CancellationError() }
            try checkDownloadedPlaylistContext(context)
            guard matches, refreshed == downloadedPlaylistRevision else { throw MacDownloadedPlaylistError.selectionChanged }
        }
        guard !removedDownloadedPlaylists.contains(key) else { throw MacDownloadedPlaylistError.removed }
        return plan
    }

    @concurrent private static func sameDownloadedPlaylist(_ displayed: DownloadedPlaylistSnapshot,
                                                        _ latest: DownloadedPlaylistSnapshot) async -> Bool {
        displayed.hasSamePlaybackSelection(as: latest)
    }

    /// Claim the tap before scheduling its view task. A newer saved song or
    /// playlist can be checking a file without changing the queue or command.
    func reserveSavedPlaylistCheck(_ displayed: DownloadedPlaylistSnapshot, in context: MacDownloadedPlaylistContext,
                                   revision: UUID, allIDs: Set<UUID>?, selected: Set<UUID>?) throws -> UUID {
        try checkDownloadedPlaylistContext(context)
        guard downloadedPlaylistPresentationContext == context,
              displayed.collection.account.utf8.elementsEqual(context.accountID.utf8) else {
            throw MacDownloadedPlaylistError.contextChanged
        }
        let key = Self.downloadedPlaylistRemovalKey(account: context.accountID, collectionID: displayed.id)
        guard !removedDownloadedPlaylists.contains(key),
              let current = downloadedPlaylistSnapshots.first(where: { $0.id.utf8.elementsEqual(displayed.id.utf8) }) else {
            throw MacDownloadedPlaylistError.removed
        }
        // The table built its ID set off the main actor. A published revision
        // binds the displayed rows, even for an identical-looking replacement.
        // Retain the full edition and file comparisons during Store admission.
        guard revision == downloadedPlaylistRevision, current.collection.savedAt == displayed.collection.savedAt,
              current.totalOccurrenceCount == displayed.totalOccurrenceCount,
              current.availableOccurrenceCount == displayed.availableOccurrenceCount,
              allIDs == nil || allIDs?.count == displayed.totalOccurrenceCount else {
            throw MacDownloadedPlaylistError.selectionChanged
        }
        guard displayed.availableOccurrenceCount > 0 else { throw MacDownloadedPlaylistError.invalidSelection }
        if let selected {
            guard !selected.isEmpty, allIDs.map({ selected.isSubset(of: $0) }) != false,
                  !selected.isDisjoint(with: displayed.availableOccurrenceIDs) else {
                throw MacDownloadedPlaylistError.invalidSelection
            }
        }
        retireSavedPlayCheck()
        downloadedPlaylistPlaybackRequest = UUID()
        return downloadedPlaylistPlaybackRequest
    }

    /// An invalid click must not retire the active player or displace another queue command.
    private func prepareDownloadedPlaylist(_ displayed: DownloadedPlaylistSnapshot, selectedOccurrenceIDs: Set<UUID>?,
        expectedContext context: MacDownloadedPlaylistContext, stamp: MacPersonalQueueStamp?, reservation: UUID?, appending: Bool
    ) async throws -> (entries: [QueueEntry], originals: [UUID: UUID]) {
        try checkDownloadedPlaylistContext(context)
        guard !appending || canAppendToQueue, stamp == nil || stamp == personalQueueStamp else {
            throw CancellationError()
        }
        let request = try reservation ?? reserveSavedPlaylistCheck(displayed, in: context,
            revision: downloadedPlaylistRevision, allIDs: nil, selected: selectedOccurrenceIDs)
        guard request == downloadedPlaylistPlaybackRequest, pendingSavedPlayID == nil else {
            throw CancellationError()
        }
        let capture = queueCommand
        savedPlayAdmission = capture
        pendingSavedQueueAddition = appending
        pendingSavedPlayID = request
        defer { finishSavedPlayCheck(request) }
        let plan = try await downloadedPlaylistPlayback(displayed, selectedOccurrenceIDs: selectedOccurrenceIDs,
                                                        expectedContext: context, queueRequest: request)
        guard pendingSavedPlayID == request, request == downloadedPlaylistPlaybackRequest,
              queueCommand == capture, !appending || canAppendToQueue else { throw CancellationError() }
        guard !plan.entries.isEmpty else { throw MacDownloadedPlaylistError.invalidSelection }
        return plan
    }

    func playDownloadedPlaylist(_ displayed: DownloadedPlaylistSnapshot, selectedOccurrenceIDs: Set<UUID>? = nil,
                                expectedContext context: MacDownloadedPlaylistContext,
                                stamp: MacPersonalQueueStamp? = nil, reservation: UUID? = nil) async throws {
        let plan = try await prepareDownloadedPlaylist(displayed, selectedOccurrenceIDs: selectedOccurrenceIDs,
                                                       expectedContext: context, stamp: stamp,
                                                       reservation: reservation, appending: false)
        let command = musicIntentCommands.admit()
        let capture = queueCommand
        transport.report(nil)
        let resolver = sourceResolver()
        let caller = MacPlaybackCallerCancellation()
        let task = Task { @MainActor in
            guard !Task.isCancelled, !caller.isCancelled, self.matchesDownloadedPlaylistContext(context), self.queueCommand == capture,
                  self.musicIntentCommands.isCurrent(command) else { return }
            let retirement = self.retireDeviceReceiverSourceOwner()
            guard !Task.isCancelled, self.matchesDownloadedPlaylistContext(context), self.queueCommand == capture,
                  self.musicIntentCommands.isCurrent(command), self.deviceReceiverSourceOperation == retirement,
                  self.deviceReceiverSourceOwner == nil, !caller.isCancelled else { return }
            self.dispatchPlayback(command)
            if self.playback.isPersonalQueue { self.saveQueue() }
            await self.playback.play(entries: plan.entries, selectedOriginals: plan.originals, acquisitionResolver: resolver)
        }
        pendingPlaybackTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { caller.cancel() }
        try Task.checkCancellation()
        if musicIntentCommands.isCurrent(command), !musicIntentCommands.didDispatch(command) {
            throw MacDownloadedPlaylistError.contextChanged
        }
    }

    func enqueueDownloadedPlaylist(_ displayed: DownloadedPlaylistSnapshot, selectedOccurrenceIDs: Set<UUID>? = nil,
                                   playNext: Bool = false, expectedContext context: MacDownloadedPlaylistContext,
                                   stamp: MacPersonalQueueStamp? = nil, reservation: UUID? = nil) async throws {
        let plan = try await prepareDownloadedPlaylist(displayed, selectedOccurrenceIDs: selectedOccurrenceIDs,
                                                       expectedContext: context, stamp: stamp,
                                                       reservation: reservation, appending: true)
        let command = musicIntentCommands.admit()
        musicIntentCommands.recordDispatch(command)
        guard playback.append(entries: plan.entries, playNext: playNext, selectedOriginals: plan.originals) else {
            throw MacDownloadedPlaylistError.invalidSelection
        }
    }

    func downloadRemoval(for selection: MacQueueSelection) -> MacDownloadRemoval? {
        guard !isBusy, !isTransferringDownloads, !isRemovingDownloads, !musicStorageBusy,
              canUseSelectedLibrary, captureDownloadedPlaylistContext() != nil,
              isSelectionCurrent(selection) else { return nil }
        return MacDownloadRemoval(selection, scope: musicSearchScope, retained: retainedMusic)
    }

    private func acceptsRemoval(_ request: MacDownloadRemoval, confirmation: UUID) -> Bool {
        isSelectionCurrent(request.selection) &&
        request.accepts(musicSearchScope, retained: retainedMusic, confirmation: confirmation)
    }

    func removeDownloads(_ request: MacDownloadRemoval, confirmation: UUID) {
        guard let store, let context = captureDownloadedPlaylistContext(), !isRemovingDownloads,
              acceptsRemoval(request, confirmation: confirmation) else { return }
        guard transferTask == nil, !musicStorageBusy else {
            message = Self.safeMessage(for: MacDownloadedPlaylistError.busy); return
        }
        let retained = request.tracks
        retireDownloadOperation()
        isRemovingDownloads = true
        do {
            _ = try startDownloadOperation(.removal, context: context, collectionID: nil) { owner in
                self.downloadedPlaylistOperation = nil
                var artworkOriginals: [MediaID: URL] = [:]
                if self.artworkStore != nil {
                    for track in retained {
                        if let url = try? await store.localURL(for: track.id) { artworkOriginals[track.id] = url }
                        try self.checkDownloadOperation(owner, context: context)
                    }
                }
                try self.checkDownloadOperation(owner, context: context)
                guard self.acceptsRemoval(request, confirmation: confirmation) else { throw CancellationError() }
                do {
                    try await request.remove(in: store, current: self.musicSearchScope, confirmation: confirmation)
                } catch {
                    // Another owner can change a file while the dialog is open.
                    // Reconcile only this verified listener's inventory.
                    try? await self.refreshDownloadedMusic(context: context, owner: owner, store: store)
                    throw error
                }
                try await self.refreshDownloadedMusic(context: context, owner: owner, store: store)
                if let artworkStore = self.artworkStore {
                    for track in retained where !self.downloadedIDs.contains(track.id) {
                        guard self.playbackLeaseIDs.isEmpty, let original = artworkOriginals[track.id],
                              !FileManager.default.fileExists(atPath: original.path) else { continue }
                        await artworkStore.releaseArtwork(for: track)
                        try self.checkDownloadOperation(owner, context: context)
                    }
                }
                if retained.contains(where: { self.hasRetainedOriginal(for: $0) }) {
                    self.message = "Songs saved by a playlist stay available in Downloads."
                }
                return nil
            }
        } catch { isRemovingDownloads = false; message = Self.safeMessage(for: error) }
    }

    private func reportUnavailableAudio(for tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        transport.report(isDemo
            ? "These fictional albums are a browsing sample and contain no recordings. Connect to Plex to listen."
            : "This recording has no available playback source.")
    }

    private func playableSelection(_ selection: [Track]) -> Bool {
        guard !selection.isEmpty else { return false }
        guard !isDemo else { reportUnavailableAudio(for: selection); return false }
        guard canUseSelectedLibrary, selection.allSatisfy({ canPlay($0) }) else {
            transport.report("One or more recordings have no available audio file. Your queue is unchanged.")
            return false
        }
        return true
    }

    /// Capturing creates no route intent. A real route action retains its original occurrence
    /// and source context across dispatch, rather than sampling a replacement afterward.
    func captureDeviceReceiverUseCommand(occurrenceID: UUID) throws -> MacDeviceReceiverUseCommand {
        guard let entry = playback.currentEntry, entry.id == occurrenceID,
              let capture = captureDeviceReceiverSourceContext() else {
            throw MacReceiverDeliverySourceOwnerError.unavailable
        }
        guard playback.currentEntry == entry, captureDeviceReceiverSourceContext() == capture else {
            throw MacReceiverDeliverySourceOwnerError.staleSource
        }
        return .init(context: capture, entry: entry)
    }

    /// Future genuine native route action only: installs source callbacks, with no driver/UI.
    @discardableResult
    func beginDeviceReceiverUse(_ command: MacDeviceReceiverUseCommand) throws -> MacDeviceReceiverUseReceipt {
        let entry = command.entry, capture = command.context
        guard playback.currentEntry == entry, captureDeviceReceiverSourceContext() == capture, let store else {
            throw MacReceiverDeliverySourceOwnerError.staleSource
        }
        let owner: MacReceiverDeliverySourceOwner
        if let existing = deviceReceiverSourceOwner {
            guard existing.context == capture else {
                retireDeviceReceiverSourceOwner()
                throw MacReceiverDeliverySourceOwnerError.staleSource
            }
            owner = existing
        } else {
            owner = MacReceiverDeliverySourceOwner(store: store, context: capture,
                currentContext: { [weak self] in self?.captureDeviceReceiverSourceContext() },
                currentRecord: { [weak self] mediaID in
                    self?.deviceMusicProjection?.record(for: mediaID)
                }, currentEntry: { [weak self] in self?.playback.currentEntry })
            guard captureDeviceReceiverSourceContext() == capture, playback.currentEntry == entry else {
                owner.retire()
                throw MacReceiverDeliverySourceOwnerError.staleSource
            }
            deviceReceiverSourceOwner = owner
        }
        let receipt = try owner.beginCurrentUserRouteUse(for: entry)
        do {
            guard deviceReceiverSourceOwner === owner, captureDeviceReceiverSourceContext() == capture,
                  playback.currentEntry == entry, owner.isCurrentUserRouteUse(receipt) else {
                throw MacReceiverDeliverySourceOwnerError.staleSource
            }
            try playback.registerReceiverMediaDeliveryAdmission(owner.admission)
            guard deviceReceiverSourceOwner === owner, captureDeviceReceiverSourceContext() == capture,
                  playback.currentEntry == entry, owner.isCurrentUserRouteUse(receipt) else {
                throw MacReceiverDeliverySourceOwnerError.staleSource
            }
            return receipt
        } catch {
            let wasCurrent = deviceReceiverSourceOwner === owner && captureDeviceReceiverSourceContext() == capture
                && playback.currentEntry == entry && owner.isCurrentUserRouteUse(receipt)
            let cancellation = owner.cancel(receipt)
            guard wasCurrent, let cancellation, deviceReceiverSourceOwner === owner,
                  captureDeviceReceiverSourceContext() == capture, playback.currentEntry == entry,
                  owner.isCurrentCancellation(cancellation) else {
                throw MacReceiverDeliverySourceOwnerError.staleSource
            }
            throw error
        }
    }

    func cancelDeviceReceiverUse(_ receipt: MacDeviceReceiverUseReceipt) {
        deviceReceiverSourceOwner?.cancel(receipt)
    }

    private func captureDeviceReceiverSourceContext() -> MacDeviceReceiverSourceContext? {
        guard canUseSelectedLibrary, !isDemo, let library = deviceLibraryID, let store,
              deviceCollection.libraryID == library else { return nil }
        return .init(library: library, presentation: contextID,
            librarySession: deviceCollection.librarySessionID, operation: deviceReceiverSourceOperation,
            store: ObjectIdentifier(store))
    }

    @discardableResult
    private func retireDeviceReceiverSourceOwner() -> UUID {
        let retirement = UUID()
        deviceReceiverSourceOperation = retirement
        let previous = deviceReceiverSourceOwner
        deviceReceiverSourceOwner = nil
        previous?.retire()
        return retirement
    }

    private struct PlaybackAcquisitionContext {
        let presentationID: UUID
        let generation: UUID
        let profileOperationID: UUID
        let authorizationAccountID: String?
        let accountID: String?
        let profileID: String?
        let serverID: String?
        let libraryID: String?
        let deviceLibraryID: DeviceLibraryID?
        let deviceLibrarySessionID: UUID?
        let deviceReceiverOperationID: UUID
        let localCatalogGeneration: UUID
        let storeID: ObjectIdentifier?
        let localRecord: LocalMusicRecord?
    }

    private func sourceResolver(personal binding: MacPersonalPlayback? = nil) -> PlaybackQueueEntryAcquisitionResolver {
        let context = contextID
        return { [weak self] entry in
            guard let self else { throw CancellationError() }
            return try await self.resolveSource(for: entry, context: context, personal: binding)
        }
    }

    private func checkPlaybackAcquisition(_ context: PlaybackAcquisitionContext) throws {
        try Task.checkCancellation()
        guard context.presentationID == contextID, context.generation == sourceGeneration,
              isUsingDeviceLibrary || (context.profileOperationID == profileOperationID &&
                  context.authorizationAccountID == authorizationAccountID), context.accountID == accountID,
              context.profileID == currentProfileID, context.serverID == selectedServerID,
              context.libraryID == selectedLibraryID, context.deviceLibraryID == deviceLibraryID,
              context.deviceReceiverOperationID == deviceReceiverSourceOperation,
              context.localCatalogGeneration == localCatalogGeneration,
              canUseSelectedLibrary, isUsingDeviceLibrary || (!showProfilePicker && !isSelectingHomeProfile),
              context.storeID == store.map(ObjectIdentifier.init) else { throw CancellationError() }
        if let library = context.deviceLibraryID {
            guard deviceCollection.libraryID == library,
                  context.deviceLibrarySessionID == deviceCollection.librarySessionID,
                  let expected = context.localRecord, localRecord(for: expected.track) == expected else {
                throw CancellationError()
            }
        }
    }

    private func capturePlaybackLease(_ lease: (id: UUID, url: URL), store: LibraryStore,
                                      listeningReference: ListeningRecordingReference) -> PlaybackSourceAcquisition {
        PlaybackSourceAcquisition(source: .local(lease.url), listeningReference: listeningReference,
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
                                          context: PlaybackAcquisitionContext,
                                          entry: QueueEntry) async throws -> PlaybackSourceAcquisition {
        do {
            try checkPlaybackAcquisition(context)
            if entry.playbackPolicy == .downloadedOnly {
                guard case .local(let url) = acquisition.source, url.isFileURL else {
                    throw PlaybackSourceResolutionError.downloadedOnlyRequiresLocalFile
                }
            }
            return acquisition
        } catch {
            // Only this still-unused reference closes here. Preserve its artwork pin
            // if release fails, and propagate that terminal error without retrying.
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

    private func resolveSource(for entry: QueueEntry, context: UUID,
                               personal binding: MacPersonalPlayback? = nil) async throws -> PlaybackSourceAcquisition {
        guard contextID == context, !Task.isCancelled else { throw CancellationError() }
        guard canUseSelectedLibrary else { throw MusicError.authenticationRequired }
        // Authorized streaming remains available if local storage could not open.
        let store = self.store
        let track = entry.track
        let expectedArtifactID = playback.selectedOriginalID(for: entry)
        let expected = localRecord(for: track)
        if deviceLibraryID != nil {
            guard let expected, expected.isValid, expected.isPlayable, expected.track == track else {
                throw LocalMusicImportError.corruptOriginal
            }
        }
        let capture = PlaybackAcquisitionContext(presentationID: context, generation: sourceGeneration,
            profileOperationID: profileOperationID, authorizationAccountID: authorizationAccountID,
            accountID: accountID, profileID: currentProfileID, serverID: selectedServerID,
            libraryID: selectedLibraryID, deviceLibraryID: deviceLibraryID,
            deviceLibrarySessionID: deviceLibraryID == nil ? nil : deviceCollection.librarySessionID,
            deviceReceiverOperationID: deviceReceiverSourceOperation, localCatalogGeneration: localCatalogGeneration,
            storeID: store.map(ObjectIdentifier.init), localRecord: expected)
        let retirement = transferRetirement, recovery = selectedPlexRecoveryIdentity()
        await retirement?.value
        try checkPlaybackAcquisition(capture)
        // No implicit conversion to a regular Plex or device entry. The
        // one controller consumes and eventually closes this exact lease.
        if binding != nil || entry.listeningReference != nil {
            guard let binding, let reference = entry.listeningReference, let store,
                  personal.admits(entry, binding: binding, current: personalPlaylistContext, store: store) else {
                throw ListeningCollectionError.unavailable
            }
            let lease = try await store.acquireListeningLease(for: reference, matching: track, in: binding.access)
            let acquisition = capturePlaybackLease(lease, store: store, listeningReference: reference)
            guard personal.admits(entry, binding: binding, current: personalPlaylistContext, store: store) else {
                try await acquisition.close()
                throw CancellationError()
            }
            return try await admitPlaybackAcquisition(acquisition, context: capture, entry: entry)
        }
        if let library = capture.deviceLibraryID {
            guard let store, let expected = capture.localRecord else { throw LocalMusicImportError.corruptOriginal }
            let lease: OriginalPlaybackLease?
            do { lease = try await Self.acquireLocalPlaybackLease(store: store, expected: expected, library: library) }
            catch {
                try checkPlaybackAcquisition(capture)
                throw error
            }
            if let lease {
                let acquisition = capturePlaybackLease(lease, store: store)
                return try await admitPlaybackAcquisition(acquisition, context: capture, entry: entry)
            }
            try checkPlaybackAcquisition(capture)
            throw LocalMusicImportError.corruptOriginal
        }
        guard signedIn, !isHomeProfileLocked, track.id.account == capture.accountID,
              let recovery, matchesPlexRecoveryIdentity(recovery) else { throw MusicError.authenticationRequired }
        if let store {
            let lease: OriginalPlaybackLease?
            do { lease = try await store.acquireOriginalPlaybackLease(matching: track, expectedArtifactID: expectedArtifactID) }
            catch {
                _ = await hideRetiredDownloads(in: store)
                try checkPlaybackAcquisition(capture)
                throw error
            }
            if let lease {
                let acquisition = capturePlaybackLease(lease, store: store)
                return try await admitPlaybackAcquisition(acquisition, context: capture, entry: entry)
            }
        }
        try checkPlaybackAcquisition(capture)
        // Retain the legacy receiver helper's policy before Client access; its
        // PlaybackSource result cannot transfer this independent managed handle.
        guard entry.playbackPolicy == .automatic else {
            throw PlaybackSourceResolutionError.downloadedOnlyRequiresLocalFile
        }
        let request: AuthorizedRequest
        do { request = try await plex.mediaRequest(track: track, download: false) }
        catch {
            // A retired Play can still report a lock for this person. The
            // recovery helper confirms the lock and rechecks the profile
            // on both sides of the client read. Other errors remain local.
            if await recoverLockedPlexProfile(from: error, identity: recovery) { throw CancellationError() }
            try checkPlaybackAcquisition(capture)
            if (error as? MusicError) == .unsupportedMedia {
                throw PlaybackSourceResolutionError.directPlayUnavailable
            }
            throw error
        }
        try checkPlaybackAcquisition(capture)
        return PlaybackSourceAcquisition(source: .remote(request), release: {})
    }

    private func releaseLease() {
        // The sole controller drains and releases each consumed reference.
        // Source retirement invalidates pending producers without releasing peers.
        sourceGeneration = UUID()
    }

    private func playbackStateChanged() {
        // Natural advancement can change the queue without a user command.
        // Position and buffering updates leave the original admission intact.
        if let savedPlayAdmission, savedPlayAdmission != queueCommand { retireSavedPlayCheck() }
        personal.lists.cancelVerificationIfQueueChanged(playback.queueRevisionID)
        synchronizeLyrics()
        // Idle retires pending producers; the controller owns all reference drains.
        if playback.phase == .idle { releaseLease() }
        if !restoringQueue { scheduleCurrentAtmosphere() }
        saveQueue()
    }

    /// Restore callbacks can precede profile verification and local registry activation.
    /// Only an admitted source may start a palette task, with its original offline policy.
    private func scheduleCurrentAtmosphere() {
        guard canUseSelectedLibrary else { return }
        let track = playback.currentTrack, policy = playback.currentEntry?.playbackPolicy
        guard track?.id != lastAtmosphereTrackID || policy != lastAtmospherePolicy else { return }
        lastAtmosphereTrackID = track?.id
        lastAtmospherePolicy = policy
        paletteTask?.cancel()
        guard let track else { return }
        let context = contextID
        paletteTask = Task { [weak self] in
            guard let self, !Task.isCancelled, self.contextID == context,
                  self.playback.currentTrack?.id == track.id,
                  self.playback.currentEntry?.playbackPolicy == policy else { return }
            await self.selectAtmosphere(for: track, cacheOnly: policy == .downloadedOnly)
        }
    }

    var currentLyricsRecording: LyricsRecording? {
        guard canUseSelectedLibrary, let track = playback.currentTrack else { return nil }
        if isUsingDeviceLibrary { return localRecord(for: track)?.lyricsRecording }
        guard signedIn, !isHomeProfileLocked, track.id.account == accountID,
              track.id.server == selectedServerID, track.id.library == selectedLibraryID,
              let part = track.parts.first, !part.id.isEmpty else { return nil }
        return LyricsRecording(mediaID: track.id, sourcePartID: part.id)
    }

    var isAutomaticLyricsConfigured: Bool { lyricsProvider.isConfigured }

    var lyricsProducerOperationID: UUID { lyricsProducerOperation }

    /// Captures the existing source lifetime for actions only; discovery keeps its own native producer.
    var lyricsActionStamp: MacLyricsActionStamp {
        .init(operation: lyricsProducerOperationID, sourceGeneration: sourceGeneration)
    }

    func isCurrentLyricsAction(_ stamp: MacLyricsActionStamp, context: UUID) -> Bool {
        guard stamp.operation == lyricsProducerOperationID, stamp.sourceGeneration == sourceGeneration,
              context == lyrics.contextID, let identity = lyricsProducerIdentity,
              identity.context == context, lyricsProducerMatches(identity, operation: stamp.operation),
              let recording = identity.recording, recording == lyrics.recording,
              recording == currentLyricsRecording, lyricsStore != nil, lyrics.isStorageAvailable,
              lyrics.canImport, !lyrics.isLoading, !lyrics.isImporting else { return false }
        return true
    }

    private func configureLyricsLookup() {
        // Opt-in permits attempts; this is a network-use policy, not a reachability assertion.
        _ = lyrics.configureLookup(provider: lyricsProvider, enabled: findsLyricsAutomatically,
                                   online: findsLyricsAutomatically && playback.currentEntry?.playbackPolicy != .downloadedOnly,
                                   context: lyrics.contextID)
    }

    private func retireLyrics() {
        lyricsProducerOperation = UUID(); lyricsProducerIdentity = nil
        lyricsLocalDiscoveryResolution = nil
        embeddedLyricsTask?.cancel(); embeddedLyricsTask = nil
        isResolvingLocalLyrics = false
        lyricsLocalResolutionError = nil
        lyricsProvider.retire()
        lyrics.activate(nil, store: nil)
    }

    private func currentLyricsProducerIdentity() -> MacLyricsProducerIdentity {
        let track = playback.currentTrack
        let local = track.flatMap { localRecord(for: $0) }
        return MacLyricsProducerIdentity(presentation: libraryPresentationID, context: lyrics.contextID,
            mediaStore: store.map(ObjectIdentifier.init),
            lyricsStore: lyricsStore.map(ObjectIdentifier.init), occurrence: playback.currentEntryID,
            recording: currentLyricsRecording, deviceLibrary: deviceLibraryID, account: accountID,
            authorization: isUsingDeviceLibrary ? nil : authorizationAccountID, person: currentProfileID, server: selectedServerID,
            library: selectedLibraryID, title: isUsingDeviceLibrary ? local?.metadata.title : track?.title,
            artist: isUsingDeviceLibrary ? local?.metadata.artist : track?.artist,
            album: isUsingDeviceLibrary ? local?.metadata.album : track?.album,
            durationBits: (isUsingDeviceLibrary ? local?.duration : track?.duration).map(\.bitPattern),
            originalSHA: local?.originalSHA256, embeddedReference: local?.embeddedLyrics)
    }

    private func lyricsDescriptor(for identity: MacLyricsProducerIdentity) -> LyricsLookupDescriptor? {
        guard let recording = identity.recording, let title = identity.title,
              let artist = identity.artist, let durationBits = identity.durationBits else { return nil }
        let album: String?
        if !isUsingDeviceLibrary, identity.album?.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() == "unknown album" { album = nil }
        else { album = identity.album }
        return LyricsLookupDescriptor(recording: recording, title: title, artist: artist, album: album,
                                      durationSeconds: Double(bitPattern: durationBits))
    }

    private func lyricsProducerMatches(_ identity: MacLyricsProducerIdentity, operation: UUID) -> Bool {
        !Task.isCancelled && lyricsProducerOperation == operation && lyricsProducerIdentity == identity
            && currentLyricsProducerIdentity() == identity
    }

    private func synchronizeLyrics() {
        lyrics.activate(currentLyricsRecording, store: lyricsStore)
        let identity = currentLyricsProducerIdentity()
        guard lyricsProducerIdentity != identity else { return }
        var sameRecordingIdentity = lyricsProducerIdentity
        sameRecordingIdentity?.occurrence = identity.occurrence
        let reusesDiscovery = sameRecordingIdentity == identity
            && lyricsLocalDiscoveryResolution != nil
            && lyricsLocalDiscoveryResolution == lyrics.localResolution
            && !lyrics.isLoading && !lyrics.isImporting
        // Every occurrence/source change retires old native continuations and displayed actions.
        lyricsProducerOperation = UUID(); lyricsProducerIdentity = identity
        embeddedLyricsTask?.cancel(); embeddedLyricsTask = nil
        isResolvingLocalLyrics = false
        let operation = lyricsProducerOperation
        guard lyricsProducerMatches(identity, operation: operation) else { return }
        if !reusesDiscovery {
            lyricsLocalDiscoveryResolution = nil
            lyricsLocalResolutionError = nil
            _ = lyrics.setLookupDescriptor(lyricsDescriptor(for: identity), localResolutionSettled: false,
                                           context: identity.context)
        }
        configureLyricsLookup()
        guard identity.recording != nil, lyricsStore != nil else { return }
        // Session.activate owns the first real saved read. No competing native reload is started.
        observeLyricsSettlement(identity, operation: operation)
    }

    /// Observe actual successful-read evidence, not idle flags or provider/playhead revisions.
    private func observeLyricsSettlement(_ identity: MacLyricsProducerIdentity, operation: UUID) {
        guard lyricsProducerMatches(identity, operation: operation) else { return }
        _ = withObservationTracking {
            (lyrics.localResolution, lyrics.isLoading, lyrics.isImporting, lyrics.canImport)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.lyricsProducerMatches(identity, operation: operation) else { return }
                self.observeLyricsSettlement(identity, operation: operation)
            }
        }
        // Rearm first: a later genuine read/mutation must invalidate completion before reuse.
        continueLyricsSettlement(identity, operation: operation)
    }

    private func currentLyricsResolution(_ identity: MacLyricsProducerIdentity,
                                         operation: UUID) -> LyricsLocalResolution? {
        guard lyricsProducerMatches(identity, operation: operation),
              !lyrics.isLoading, !lyrics.isImporting, lyrics.canImport,
              let resolution = lyrics.localResolution, resolution.contextID == identity.context,
              resolution.recording == identity.recording, lyrics.recording == identity.recording else { return nil }
        return resolution
    }

    private func lyricsResolutionMatches(_ resolution: LyricsLocalResolution,
                                        identity: MacLyricsProducerIdentity, operation: UUID) -> Bool {
        currentLyricsResolution(identity, operation: operation) == resolution
    }

    private func continueLyricsSettlement(_ identity: MacLyricsProducerIdentity, operation: UUID) {
        guard lyricsProducerMatches(identity, operation: operation) else { return }
        guard let resolution = currentLyricsResolution(identity, operation: operation) else {
            lyricsLocalDiscoveryResolution = nil
            isResolvingLocalLyrics = false
            _ = lyrics.setLookupDescriptor(lyricsDescriptor(for: identity), localResolutionSettled: false,
                                           context: identity.context)
            return
        }
        guard lyricsLocalDiscoveryResolution != resolution else { return }
        switch resolution.outcome {
        case .document, .failed, .removed:
            lyricsLocalResolutionError = nil
            finishLyricsSettlement(identity, operation: operation, resolution: resolution)
            return
        case .savedAbsent:
            break
        }
        guard lyrics.document == nil, lyrics.error == nil, embeddedLyricsTask == nil,
              let recording = identity.recording, let lyricsStore else { return }
        guard let track = playback.currentTrack, let record = localRecord(for: track),
              record.embeddedLyrics != nil, let library = deviceLibraryID, let store else {
            finishLyricsSettlement(identity, operation: operation, resolution: resolution)
            return
        }
        lyricsLocalResolutionError = nil
        isResolvingLocalLyrics = true
        embeddedLyricsTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.lyricsProducerOperation == operation {
                    self.embeddedLyricsTask = nil
                    self.isResolvingLocalLyrics = false
                    if self.lyrics.localResolution != resolution {
                        Task { @MainActor [weak self] in
                            guard let self, self.lyricsProducerMatches(identity, operation: operation) else { return }
                            self.continueLyricsSettlement(identity, operation: operation)
                        }
                    }
                }
            }
            guard self.lyricsResolutionMatches(resolution, identity: identity, operation: operation) else { return }
            do {
                let text = try await store.localMusicEmbeddedLyrics(for: record.id, in: library)
                guard self.lyricsResolutionMatches(resolution, identity: identity, operation: operation),
                      self.lyrics.document == nil, self.lyrics.error == nil else { return }
                if let text {
                    // Create the commit on this actor before any scheduling point; a manual mutation
                    // invalidates the receipt synchronously before it can enqueue its own Store work.
                    let commit = Task { @MainActor [weak self] in
                        guard let self,
                              self.lyricsResolutionMatches(resolution, identity: identity, operation: operation),
                              self.lyrics.document == nil, self.lyrics.error == nil else { throw CancellationError() }
                        try Task.checkCancellation()
                        return try await lyricsStore.saveEmbedded(text: text, recording: recording, format: .plain)
                    }
                    _ = withObservationTracking {
                        (self.lyrics.localResolution, self.lyrics.isLoading, self.lyrics.isImporting, self.lyrics.canImport)
                    } onChange: {
                        commit.cancel()
                    }
                    guard self.lyricsResolutionMatches(resolution, identity: identity, operation: operation) else {
                        commit.cancel()
                        return
                    }
                    _ = try await withTaskCancellationHandler {
                        try await commit.value
                    } onCancel: {
                        commit.cancel()
                    }
                    // The one-shot callback retains only this completed child, never the final reload.
                    guard self.lyricsResolutionMatches(resolution, identity: identity, operation: operation) else { return }
                    await self.lyrics.reload()
                    // Reload invalidates the captured receipt; only its fresh genuine result may finish.
                    guard let fresh = self.currentLyricsResolution(identity, operation: operation) else { return }
                    self.finishLyricsSettlement(identity, operation: operation, resolution: fresh)
                    return
                }
                self.finishLyricsSettlement(identity, operation: operation, resolution: resolution)
            } catch is CancellationError {
                return
            } catch {
                guard self.lyricsResolutionMatches(resolution, identity: identity, operation: operation) else { return }
                // A non-overwriting save may find a competing durable document; read that actual result.
                await self.lyrics.reload()
                guard let fresh = self.currentLyricsResolution(identity, operation: operation) else { return }
                if fresh.outcome == .savedAbsent, self.lyrics.document == nil, self.lyrics.error == nil {
                    self.lyricsLocalResolutionError = "Embedded lyrics could not be read. Your saved lyrics and music are unchanged."
                }
                self.finishLyricsSettlement(identity, operation: operation, resolution: fresh)
            }
        }
    }

    private func finishLyricsSettlement(_ identity: MacLyricsProducerIdentity, operation: UUID,
                                        resolution: LyricsLocalResolution) {
        guard lyricsResolutionMatches(resolution, identity: identity, operation: operation) else { return }
        guard lyrics.setLookupDescriptor(lyricsDescriptor(for: identity), localResolutionSettled: true,
                                         context: identity.context) else { return }
        lyricsLocalDiscoveryResolution = resolution
        isResolvingLocalLyrics = false
    }

    @concurrent private static func openLyricsStore(at url: URL) async throws -> LyricsStore {
        try LyricsStore(root: url)
    }

    func playingPersonalReference(for track: Track?) -> ListeningRecordingReference? {
        guard let entry = playback.currentEntry, entry.track == track,
              let reference = entry.listeningReference,
              personal.recording(entry, current: personalPlaylistContext) != nil else { return nil }
        return reference
    }

    private func personalLocalArtwork(for track: Track, reference: ListeningRecordingReference,
                                       in current: PersonalPlaylistContext) async -> (LocalArtworkIdentity, Data)? {
        guard !Task.isCancelled, personalPlaylistContext == current, let store,
              personal.lists.access(for: current)?.includes(reference.recordingID) == true,
              case .device(let local) = reference.recordingID,
              case .originalContent(let content) = reference.representation.evidence,
              let record = await store.localMusicRecord(for: track.id, in: local.libraryID),
              !Task.isCancelled, personalPlaylistContext == current, record.track == track, record.id == local,
              record.isValid, record.isPlayable, record.bytes == content.bytes,
              record.originalSHA256 == content.sha256, let art = record.artwork,
              let identity = LocalArtworkIdentity(libraryID: local.libraryID.rawValue,
                  recordingID: local.rawValue, artworkRevision: art.sha256),
              let bytes = try? await store.localMusicArtworkData(for: local, in: local.libraryID),
              !Task.isCancelled, personalPlaylistContext == current,
              await store.localMusicRecord(for: track.id, in: local.libraryID) == record,
              !Task.isCancelled, personalPlaylistContext == current else { return nil }
        return (identity, bytes)
    }

    /// The personal shelf has no artwork request authority. Read only
    /// previously cached covers or the exact verified imported recording.
    func personalArtwork(for track: Track, reference: ListeningRecordingReference,
                         in current: PersonalPlaylistContext, pixels: Int) async -> Data? {
        guard !Task.isCancelled, let artworkStore, personalPlaylistContext == current,
              personal.lists.access(for: current)?.includes(reference.recordingID) == true,
              reference.representsRetainedEdition(of: track) else { return nil }
        let dimension = min(max(pixels, 32), 2_048)
        let data: Data?
        switch reference.recordingID {
        case .plex:
            data = await artworkStore.imageData(for: track, request: nil, pixelSize: dimension)
        case .device:
            guard let (identity, bytes) = await personalLocalArtwork(for: track, reference: reference, in: current)
            else { return nil }
            data = await artworkStore.imageData(forLocal: identity, data: bytes, pixelSize: dimension)
        }
        guard !Task.isCancelled, personalPlaylistContext == current else { return nil }
        return data
    }

    /// Atmosphere follows an intentional selection, never an individual thumbnail request.
    private func requiresCachedArtwork(_ track: Track) -> Bool {
        playback.currentEntry?.playbackPolicy == .downloadedOnly && playback.currentTrack?.id == track.id
    }

    func selectAtmosphere(for track: Track, cacheOnly: Bool = false) async {
        guard !Task.isCancelled, canUseSelectedLibrary, let artworkStore else { return }
        let context = contextID
        let recovery = selectedPlexRecoveryIdentity()
        let generation = UUID()
        paletteGeneration = generation
        if let current = personalPlaylistContext, let reference = playingPersonalReference(for: track),
           case .device = reference.recordingID {
            selectedPalette = nil
            guard let (identity, bytes) = await personalLocalArtwork(for: track, reference: reference, in: current),
                  paletteGeneration == generation, !Task.isCancelled else { return }
            let palette = await artworkStore.palette(forLocal: identity, source: track.id, data: bytes)
            guard personalPlaylistContext == current, paletteGeneration == generation, !Task.isCancelled else { return }
            selectedPalette = palette
            return
        }
        if let library = deviceLibraryID {
            guard let record = await verifiedLocalRecord(for: track, library: library, context: context),
                  contextID == context, paletteGeneration == generation, !Task.isCancelled,
                  let reference = record.artwork,
                  let identity = LocalArtworkIdentity(libraryID: library.rawValue, recordingID: record.id.rawValue,
                                                      artworkRevision: reference.sha256), let store else {
                if contextID == context, paletteGeneration == generation { selectedPalette = nil }
                return
            }
            if let cached = await artworkStore.palette(forLocal: identity, source: record.id.mediaID, data: nil) {
                guard contextID == context, paletteGeneration == generation, !Task.isCancelled else { return }
                selectedPalette = cached
                return
            }
            guard contextID == context, paletteGeneration == generation, !Task.isCancelled else { return }
            let bytes = try? await store.localMusicArtworkData(for: record.id, in: library)
            guard contextID == context, paletteGeneration == generation, !Task.isCancelled else { return }
            guard let bytes else { selectedPalette = nil; return }
            let palette = await artworkStore.palette(forLocal: identity, source: record.id.mediaID, data: bytes)
            guard contextID == context, paletteGeneration == generation, !Task.isCancelled else { return }
            selectedPalette = palette
            return
        }
        guard track.id.account == accountID else { return }
        if let cached = await artworkStore.palette(for: track, request: nil) {
            guard contextID == context, paletteGeneration == generation, !Task.isCancelled else { return }
            selectedPalette = cached
            return
        }
        guard contextID == context, paletteGeneration == generation, !Task.isCancelled else { return }
        guard !cacheOnly, !requiresCachedArtwork(track) else { selectedPalette = nil; return }
        let request = await plexArtworkRequest(for: track, recovery: recovery)
        guard contextID == context, paletteGeneration == generation, !Task.isCancelled else { return }
        guard let request else { selectedPalette = nil; return }
        let palette = await artworkStore.palette(for: track, request: request)
        guard contextID == context, paletteGeneration == generation, !Task.isCancelled else { return }
        selectedPalette = palette
    }

    private func clearAtmosphere() {
        paletteGeneration = UUID()
        paletteTask?.cancel()
        paletteTask = nil
        lastAtmosphereTrackID = nil
        lastAtmospherePolicy = nil
        selectedPalette = nil
    }

    /// Returns a bounded native image without exposing authorized URLs to views.
    /// Cache lookup happens before any request, allowing disconnected album browsing.
    func artwork(for track: Track, maxDimension: Int, cacheOnly: Bool = false) async -> NSImage? {
        guard canUseSelectedLibrary, let artworkStore else { return nil }
        let context = contextID
        let recovery = selectedPlexRecoveryIdentity()
        let pixels = min(max(maxDimension, 32), 2048)
        if let library = deviceLibraryID {
            guard let record = await verifiedLocalRecord(for: track, library: library, context: context),
                  contextID == context, !Task.isCancelled, let reference = record.artwork,
                  let identity = LocalArtworkIdentity(libraryID: library.rawValue, recordingID: record.id.rawValue,
                                                      artworkRevision: reference.sha256), let store else { return nil }
            if let cached = await artworkStore.imageData(forLocal: identity, data: nil, pixelSize: pixels) {
                guard contextID == context, !Task.isCancelled else { return nil }
                return NSImage(data: cached)
            }
            guard contextID == context, !Task.isCancelled else { return nil }
            let bytes = try? await store.localMusicArtworkData(for: record.id, in: library)
            guard contextID == context, !Task.isCancelled, let bytes else { return nil }
            let data = await artworkStore.imageData(forLocal: identity, data: bytes, pixelSize: pixels)
            guard contextID == context, !Task.isCancelled, let data else { return nil }
            return NSImage(data: data)
        }
        guard track.id.account == accountID else { return nil }
        if let cached = await artworkStore.imageData(for: track, request: nil, pixelSize: pixels) {
            guard contextID == context, !Task.isCancelled else { return nil }
            return NSImage(data: cached)
        }
        guard contextID == context, !Task.isCancelled, !cacheOnly, !requiresCachedArtwork(track),
              let request = await plexArtworkRequest(for: track, recovery: recovery) else { return nil }
        let data = await artworkStore.imageData(for: track, request: request, pixelSize: pixels)
        guard contextID == context, !Task.isCancelled, let data else { return nil }
        return NSImage(data: data)
    }

    /// Revalidate membership and immutable edition before asynchronous local artwork work.
    private func verifiedLocalRecord(for track: Track, library: DeviceLibraryID, context: UUID) async -> LocalMusicRecord? {
        guard contextID == context, deviceLibraryID == library, let expected = localRecord(for: track), let store else { return nil }
        let current = await store.localMusicRecord(for: track.id, in: library)
        guard contextID == context, deviceLibraryID == library, !Task.isCancelled,
              let current, current.id == expected.id, current.originalSHA256 == expected.originalSHA256,
              current.isValid, current.availability != .removed else { return nil }
        return current
    }

    /// One device registry per Store. Keep only its latest unsaved ordinary queue.
    private struct DeviceQueueWrite {
        let operation: UUID
        let store: LibraryStore
        let library: DeviceLibraryID
        let snapshot: QueueSnapshot

        func validated(in store: LibraryStore, projection: DeviceMusicProjection) -> QueueSnapshot? {
            guard self.store === store, library == projection.libraryID,
                  snapshot.entries.allSatisfy({ entry in
                      entry.listeningReference == nil && projection.record(for: entry.track.id)?.track == entry.track
                  }) else { return nil }
            return snapshot
        }
    }

    private static var unsavedDeviceQueueMessage: String {
        "This Mac couldn’t save Up Next. Your latest changes are still in the app."
    }

    /// A restore publishes while restoringQueue suppresses observer writes.
    /// Explicitly take ownership so removing the sole song persists an empty
    /// ordinary queue on both account and device-library paths.
    private func restoreOrdinaryQueue(_ snapshot: QueueSnapshot, in context: UUID) -> Bool {
        guard !Task.isCancelled, restoringQueue, context == contextID else { return false }
        let before = playback.queueRevisionID
        playback.restore(entries: snapshot, acquisitionResolver: sourceResolver())
        guard !Task.isCancelled, context == contextID, restoringQueue,
              personal.ordinaryRestored(snapshot, entries: playback.queue, isPersonalQueue: playback.isPersonalQueue,
                                        before: before, after: playback.queueRevisionID) else { return false }
        deviceQueueVisit = deviceLibraryID.map { (context, $0) }
        lastSavedQueue = snapshot
        return true
    }

    private func saveQueue() {
        guard !restoringQueue, !isDemo, let store else { return }
        if personal.ownsSave(entries: playback.queue, isPersonalQueue: playback.isPersonalQueue, current: personalPlaylistContext,
                             capture: { try playback.listeningSession(owner: $0) }) { return }
        let library = deviceLibraryID
        let account = accountID
        guard library != nil || account != nil else { return }
        let snapshot = playback.snapshot
        guard snapshot != lastSavedQueue else { return }
        let context = contextID, operation = UUID(), priorMessage = message
        if let library {
            // The teardown placeholder is never an edit. A real removal of
            // the last entry, even after a failed save, belongs to this visit.
            guard deviceQueueVisit?.context == context, deviceQueueVisit?.library == library else { return }
            pendingDeviceQueue = DeviceQueueWrite(operation: operation, store: store, library: library, snapshot: snapshot)
        }
        lastSavedQueue = snapshot
        let previous = queueSaveTask
        queueSaveTask = Task { [weak self] in
            await previous?.value
            do {
                if let library {
                    try await store.saveLocalMusicQueue(snapshot, in: library)
                    guard let self, self.store === store, self.pendingDeviceQueue?.operation == operation else { return }
                    self.pendingDeviceQueue = nil
                    if self.contextID == context, self.deviceLibraryID == library,
                       self.message == Self.unsavedDeviceQueueMessage { self.message = nil }
                } else if let account {
                    try await store.saveQueue(snapshot, account: account)
                }
            } catch {
                guard let self, self.store === store else { return }
                if library == nil {
                    _ = await self.hideRetiredDownloads(in: store)
                    guard self.store === store else { return }
                }
                let retryable = (error as? LocalMusicImportError) == .storageFailure
                if library != nil {
                    guard self.pendingDeviceQueue?.operation == operation else { return }
                    if !retryable { self.pendingDeviceQueue = nil }
                }
                guard self.contextID == context, self.deviceLibraryID == library,
                      self.lastSavedQueue == snapshot else { return }
                self.lastSavedQueue = nil
                // A later alert belongs to its own action, even in this window.
                guard library == nil || self.message == nil || self.message == priorMessage else { return }
                self.message = library != nil && retryable ? Self.unsavedDeviceQueueMessage : Self.safeMessage(for: error)
            }
        }
    }

    @discardableResult
    private func restoreAccount(_ account: String) async -> UUID? {
        retireRemotePlaylistContext()
        if accountID != account { visualizerPreferences.switchScope(nil) }
        saveQueue()
        clearDevicePresentation()
        libraryDefaults.removeObject(forKey: Self.deviceSelectionKey)
        playbackTask?.cancel()
        retireDownloadedPlaylistContext()
        isRemovingDownloads = false
        restoringQueue = true
        playback.clear()
        releaseLease()
        let context = UUID()
        libraryPresentationID = context
        resetOutputRoutingContext()
        clearAtmosphere()
        accountID = account
        isDemo = false
        signedIn = true
        isRestoringAccount = true
        tracks = []
        playlists = []
        localPlaylists = []
        localPlaylistUndoIDs = []
        pendingLocalPlaylistOperations = []
        servers = []
        libraries = []
        retainedMusic = .empty
        catalogIsComplete = false
        libraryServerID = nil
        selectedServerID = libraryDefaults.string(forKey: Self.selectionKey("server", account: account))
        selectedLibraryID = needsCatalogueReview ? nil : selectedServerID.flatMap {
            libraryDefaults.string(forKey: Self.selectionKey("library:\($0)", account: account))
        }
        transport.report(nil)
        defer {
            if contextID == context {
                restoringQueue = false
                isRestoringAccount = false
            }
        }
        guard let store else { return nil }
        await transferRetirement?.value
        guard contextID == context else { return nil }
        await localPlaylistTask?.value
        guard contextID == context else { return nil }
        let savedPlaylists = await store.localPlaylists(account: account)
        let playlistJournal = await store.playlistJournal(account: account)
        guard contextID == context else { return nil }
        localPlaylists = Self.sortedLocalPlaylists(savedPlaylists)
        localPlaylistUndoIDs = Set(playlistJournal.map(\.playlistID))
        let ready: MacRetainedMusic
        do { ready = try await MacRetainedMusic.read(in: store, account: account) }
        catch {
            _ = await hideRetiredDownloads(in: store)
            guard contextID == context, self.store === store else { return nil }
            downloadedPlaylistError = Self.safeMessage(for: error)
            ready = .empty
        }
        guard contextID == context, self.store === store else { return nil }
        publishRetainedFiles(ready)
        if let server = selectedServerID, let library = selectedLibraryID {
            let cached = await store.catalog(account: account, server: server, library: library)
            guard contextID == context else { return nil }
            tracks = cached
            catalogIsComplete = !cached.isEmpty
        }
        if tracks.isEmpty { tracks = ready.tracks }
        await queueSaveTask?.value
        guard contextID == context else { return nil }
        let snapshot = await store.queue(account: account)
        guard contextID == context else { return nil }
        let retirement = retireDeviceReceiverSourceOwner()
        guard contextID == context, deviceReceiverSourceOperation == retirement,
              deviceReceiverSourceOwner == nil else { return nil }
        if MacCatalogueChoice.canRestore(snapshot, account: account, server: selectedServerID, library: selectedLibraryID) {
            guard restoreOrdinaryQueue(snapshot, in: context) else { return nil }
        } else {
            personal.suppressRetirementSave()
            playback.restore(entries: .init(), acquisitionResolver: sourceResolver())
            lastSavedQueue = nil
        }
        restoringQueue = false
        isRestoringAccount = false
        if let savedContext = captureDownloadedPlaylistContext() {
            // Only the active read owner may publish an error.
            try? await refreshDownloadedPlaylists(expectedContext: savedContext)
            guard contextID == context else { return nil }
        }
        synchronizeLyrics()
        return context
    }

    private func selectedPlexRecoveryIdentity() -> PlexProfileRecoveryIdentity? {
        guard signedIn, !isDemo, !isUsingDeviceLibrary, !isLoadingDeviceLibrary, !isHomeProfileLocked,
              let authorizationAccountID, let accountID else { return nil }
        return PlexProfileRecoveryIdentity(generation: profileOperationID,
            authorizationAccountID: authorizationAccountID, accountID: accountID, profileID: currentProfileID)
    }

    private func matchesPlexRecoveryIdentity(_ identity: PlexProfileRecoveryIdentity) -> Bool {
        signedIn && !isDemo && !isUsingDeviceLibrary && !isLoadingDeviceLibrary &&
        profileOperationID == identity.generation && authorizationAccountID == identity.authorizationAccountID &&
        accountID == identity.accountID && currentProfileID == identity.profileID
    }

    /// An obsolete UI request can still revoke the same selected Client profile. Confirm that
    /// real lock before retiring it; a newer person/device lifetime and ordinary errors survive.
    @discardableResult
    private func recoverLockedPlexProfile(from error: any Error, identity: PlexProfileRecoveryIdentity?,
                                          operation: UUID? = nil) async -> Bool {
        guard let plexError = error as? PlexError, plexError == .homeProfileSelectionRequired,
              let identity, matchesPlexRecoveryIdentity(identity) else { return false }
        let requiresSelection = (try? await plex.homeSelectionRequired()) == true
        guard requiresSelection, matchesPlexRecoveryIdentity(identity) else { return false }
        if let operation { finishOperation(operation) }
        isHomeProfileLocked = true
        clearActiveAccountScope()
        // Recovery stays locked until the listener requests it in Settings.
        serviceError = "Your profile needs to be unlocked again."
        return true
    }

    private func plexArtworkRequest(for track: Track,
                                     recovery: PlexProfileRecoveryIdentity?) async -> AuthorizedRequest? {
        guard !Task.isCancelled, let recovery, matchesPlexRecoveryIdentity(recovery) else { return nil }
        do {
            return try await plex.artworkRequest(track: track)
        } catch {
            _ = await recoverLockedPlexProfile(from: error, identity: recovery)
            return nil
        }
    }

    private func beginOperation(_ operation: @escaping @MainActor (UUID) async throws -> Void) {
        cancelConnection()
        let retirement = transferRetirement
        let recovery = selectedPlexRecoveryIdentity()
        let attempt = UUID()
        operationID = attempt
        isBusy = true
        connectionStage = .connected
        serviceError = nil
        operationTask = Task {
            await retirement?.value
            do {
                try checkOperation(attempt)
                try await operation(attempt)
            } catch {
                if await recoverLockedPlexProfile(from: error, identity: recovery, operation: attempt) { return }
                guard operationID == attempt else { return }
                if !(error is CancellationError) {
                    let explanation = connectionFailureMessage(for: error)
                    connectionStage = .failed
                    serviceError = explanation
                }
            }
            finishOperation(attempt)
        }
    }

    private func finishOperation(_ attempt: UUID) {
        guard operationID == attempt else { return }
        operationTask = nil
        isBusy = false
        isSigningIn = false
        if connectionStage != .failed && connectionStage != .cancelled {
            connectionStage = signedIn && !isDemo ? .connected : .idle
            serviceError = nil
        }
    }

    private func checkOperation(_ attempt: UUID) throws {
        try Task.checkCancellation()
        guard operationID == attempt, signedIn || isSigningIn else { throw CancellationError() }
    }

    private func discoverAndLoad(attempt: UUID) async throws {
        try checkOperation(attempt)
        let visit = catalogueVisit
        showConnectionStage(.findingServers)
        let found = try await plex.servers()
        try checkOperation(attempt)
        guard visit == catalogueVisit else { throw CancellationError() }
        servers = found
        switch MacCatalogueChoice.resolve(selected: selectedServerID, candidates: found.map(\.id),
                                          review: needsCatalogueReview) {
        case .missing:
            leaveCatalogue(server: nil, available: [])
            connectionStage = .failed
            serviceError = "The selected server is no longer listed. Refresh or choose another server in Connected Services."
        case .empty:
            connectionStage = .failed
            serviceError = "No Plex music servers are available. Your saved originals remain on this Mac."
        case .choose:
            connectionStage = .connected
            serviceError = nil
        case .selected(let id):
            guard let server = found.first(where: { $0.id.utf8.elementsEqual(id.utf8) }) else {
                throw PlexError.incompatibleResponse
            }
            selectedServerID = server.id
            try await loadLibraries(server: server, attempt: attempt)
        }
    }

    private func loadLibraries(server: PlexServer, attempt: UUID) async throws {
        try checkOperation(attempt)
        guard server.id == selectedServerID, servers.contains(server) else { throw CancellationError() }
        let visit = catalogueVisit
        showConnectionStage(.loadingLibraries)
        let found = try await plex.libraries(server: server)
        try checkOperation(attempt)
        guard visit == catalogueVisit, server.id == selectedServerID else { throw CancellationError() }
        libraryServerID = server.id
        libraries = found
        switch MacCatalogueChoice.resolve(selected: selectedLibraryID, candidates: found.map(\.id),
                                          review: needsCatalogueReview) {
        case .missing:
            leaveCatalogue(server: server, available: found)
            connectionStage = .failed
            serviceError = "The selected music library is no longer listed. Refresh or choose another library in Connected Services."
        case .empty:
            connectionStage = .failed
            serviceError = "This server has no available music libraries."
        case .choose:
            connectionStage = .connected
            serviceError = nil
        case .selected(let id):
            guard let library = found.first(where: { $0.id.utf8.elementsEqual(id.utf8) }) else {
                throw PlexError.incompatibleResponse
            }
            selectedLibraryID = library.id
            try await loadLibrary(server: server, library: library, attempt: attempt)
        }
    }

    private func loadLibrary(server: PlexServer, library: MusicLibrary, attempt: UUID) async throws {
        let visit = catalogueVisit
        func checkCatalogue() throws {
            try checkOperation(attempt)
            guard visit == catalogueVisit, selectedServerID == server.id, libraryServerID == server.id,
                  selectedLibraryID == library.id, libraries.contains(library), servers.contains(server)
            else { throw CancellationError() }
        }
        try checkCatalogue()
        retireRemotePlaylistContext()
        let retirement = transferRetirement
        await retirement?.value
        try checkCatalogue()
        guard let accountID else { throw MusicError.authenticationRequired }
        showConnectionStage(.loadingMusic)
        if let savedContext = captureDownloadedPlaylistContext() {
            try? await refreshDownloadedPlaylists(expectedContext: savedContext)
            try checkCatalogue()
        }
        libraryDefaults.set(server.id, forKey: Self.selectionKey("server", account: accountID))
        libraryDefaults.set(library.id, forKey: Self.selectionKey("library:\(server.id)", account: accountID))
        libraryDefaults.removeObject(forKey: Self.selectionKey("reviewLibrary", account: accountID))
        if let store {
            let cached = await store.catalog(account: accountID, server: server.id, library: library.id)
            try checkCatalogue()
            if !cached.isEmpty { tracks = cached; catalogIsComplete = true }
            let cachedLists = await store.remotePlaylists(account: accountID, server: server.id, library: library.id)
            try checkCatalogue()
            if !cachedLists.isEmpty { playlists = cachedLists }
        }
        let hadCatalog = !tracks.isEmpty
        var refresh = TrackCatalogRefresh(account: accountID, server: server.id, library: library.id,
                                          maximumTracks: 100_000)
        while let offset = refresh.nextOffset {
            let page = try await plex.tracks(server: server, library: library, start: offset, count: 500)
            try checkCatalogue()
            try refresh.append(page, at: offset)
            if !hadCatalog {
                tracks = refresh.tracks
                catalogIsComplete = false
            }
        }
        if let store {
            try await store.saveCatalog(refresh.tracks, account: accountID, server: server.id, library: library.id)
            try checkCatalogue()
        }
        tracks = refresh.tracks
        catalogIsComplete = true
        message = nil
        let remoteContext = await activateRemotePlaylistContext()
        try checkCatalogue()
        let lists = try await plex.playlists(server: server, library: library)
        try checkCatalogue()
        playlists = lists
        if let remoteContext, let store, matchesRemotePlaylistContext(remoteContext) {
            try await store.macSaveRemotePlaylistIndex(lists, context: remoteContext, admission: remotePlaylistAdmission)
            try checkCatalogue()
        }
    }

    /// Loads only a playlist the user opened; large libraries do not eagerly load every membership.
    func loadPlaylist(_ playlist: MusicPlaylist) {
        guard !isDemo, playlist.id.account == accountID else { return }
        playlistReadIDs[playlist.id] = nil
        let reviewContext = canRequestOfflineOriginals ? captureDownloadedPlaylistContext() : nil
        if !playlist.isSmart, let context = remotePlaylistContext, playlist.id.server == context.serverID {
            let scope = PlaylistMutationScope(account: context.accountID, server: context.serverID, target: .playlist(playlist.id.key))
            Task {
                do { _ = try await self.openRemotePlaylist(scope, context: context) }
                catch { /* The facade retains the saved copy and its scoped recovery state. */ }
            }
        }
        beginOperation { attempt in
            let entries = try await self.plex.playlistEntries(playlist: playlist)
            try self.checkOperation(attempt)
            if let reviewContext, let listing = self.playlists.first(where: { $0.id == playlist.id }) {
                let complete = await Self.matchesPlaylistRead(playlist, listing: listing, entries: entries)
                try self.checkOperation(attempt)
                guard self.matchesDownloadedPlaylistContext(reviewContext) else { return }
                if complete { self.playlistReadIDs[playlist.id] = UUID() }
                else { self.message = MacDownloadedPlaylistError.playlistChanged.localizedDescription }
            }
            guard let index = self.playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
            self.playlists[index].entries = entries
        }
    }

    var remotePlaylistDrafts: [MacRemotePlaylistPresentation] {
        remotePlaylistPresentations.filter {
            if case .draft = $0.scope.target { return $0.document?.acknowledged == nil }
            return false
        }
    }
    var isCreatingRemotePlaylist: Bool { remotePlaylistCreationOwner != nil }

    func matchesRemotePlaylistContext(_ context: MacRemotePlaylistContext) -> Bool {
        remotePlaylistContext == context && currentRemotePlaylistTuple(generation: context.id) == context &&
        remotePlaylistAdmission.matches(context) && remotePlaylistLease?.account == context.accountID &&
        remotePlaylistLease?.server == context.serverID
    }

    func captureRemotePlaylistAddition(tracks selected: [Track]) -> MacRemotePlaylistAdditionRequest? {
        guard let context = remotePlaylistContext,
              isGenuineRemotePlaylistSelection(selected, context: context) else { return nil }
        return .init(context: context, tracks: selected)
    }

    func captureRemotePlaylistQueue() -> MacRemotePlaylistAdditionRequest? {
        let captured = playback.queue
        guard captured.allSatisfy({ $0.listeningReference == nil }), let context = remotePlaylistContext,
              isGenuineRemotePlaylistSelection(captured.map(\.track), context: context) else { return nil }
        return .init(context: context, tracks: captured.map(\.track), queueEntryIDs: captured.map(\.id))
    }

    private func isGenuineRemotePlaylistSelection(_ selected: [Track], context: MacRemotePlaylistContext) -> Bool {
        guard matchesRemotePlaylistContext(context), !selected.isEmpty else { return false }
        let known = tracks + downloadedTracks + playlists.flatMap { $0.entries.map(\.track) } +
            remotePlaylistPresentations.flatMap { $0.document?.projection.entries.map(\.track) ?? [] }
        return selected.allSatisfy { track in
            track.id.account == context.accountID && track.id.server == context.serverID &&
            !track.id.library.isEmpty && known.contains(track)
        }
    }

    private func currentRemotePlaylistTuple(generation: UUID) -> MacRemotePlaylistContext? {
        guard signedIn, !isDemo, !isRestoringAccount, !isHomeProfileLocked, !showProfilePicker,
              !isUsingDeviceLibrary, !isLoadingDeviceLibrary, let store,
              let authorizationAccountID, let accountID, let currentProfileID,
              let selectedServerID, let selectedLibraryID,
              servers.contains(where: { $0.id == selectedServerID }),
              libraries.contains(where: { $0.id == selectedLibraryID }) else { return nil }
        return .init(id: generation, storeIdentity: ObjectIdentifier(store), presentationID: libraryPresentationID,
            authorizationAccountID: authorizationAccountID, accountID: accountID, profileID: currentProfileID,
            serverID: selectedServerID, libraryID: selectedLibraryID)
    }

    private func configureRemotePlaylistStore() {
        if remotePlaylistGateway == nil { remotePlaylistGateway = PlexPlaylistGateway(client: plex) }
        let identity = store.map(ObjectIdentifier.init)
        guard remotePlaylistCoordinatorStore != identity else { return }
        remotePlaylistCoordinatorStore = identity
        if let store, let remotePlaylistGateway {
            remotePlaylistCoordinator = PlaylistSyncCoordinator(store: store, gateway: remotePlaylistGateway)
        } else { remotePlaylistCoordinator = nil }
    }

    /// Native admission retires before a source mutation or suspension; old durable intent remains.
    private func retireRemotePlaylistContext() {
        retireDownloadedPlaylistContext()
        remotePlaylistAdmission.retire()
        remotePlaylistGateway?.activate(nil)
        let coordinator = remotePlaylistCoordinator
        coordinator?.retireRecoveryAdmission()
        for cancel in remotePlaylistCancellations.values { cancel() }
        remotePlaylistCancellations.removeAll()
        remotePlaylistReadOwners.removeAll(); remotePlaylistReadCancellations.removeAll()
        remotePlaylistCommandOwners.removeAll(); remotePlaylistReviews.removeAll()
        remotePlaylistInventoryOwner = nil
        remotePlaylistCreationOwner = nil
        remotePlaylistContext = nil; remotePlaylistLease = nil
        remotePlaylistPresentations = []; remotePlaylistError = nil
        let previous = remotePlaylistActivation
        remotePlaylistActivation = Task { @MainActor in
            _ = await previous?.value
            await coordinator?.activate(nil)
            return nil
        }
    }

    /// This single chain exclusively issues Client leases and installs/clears coordinator leases.
    @discardableResult
    private func activateRemotePlaylistContext() async -> MacRemotePlaylistContext? {
        let generation = remotePlaylistAdmission.generation
        guard let captured = currentRemotePlaylistTuple(generation: generation), let coordinator = remotePlaylistCoordinator,
              let gateway = remotePlaylistGateway, let store else { return nil }
        let previous = remotePlaylistActivation
        let task = Task { @MainActor [weak self] () -> MacRemotePlaylistContext? in
            _ = await previous?.value
            guard let self, self.remotePlaylistAdmission.isCurrentGeneration(generation),
                  self.currentRemotePlaylistTuple(generation: generation) == captured else { return nil }
            let recovery = self.selectedPlexRecoveryIdentity()
            do {
                let person = await self.plex.activeProfileSession()
                guard person?.authorizationAccountID == captured.authorizationAccountID,
                      person?.profileID == captured.profileID,
                      self.remotePlaylistAdmission.isCurrentGeneration(generation),
                      self.currentRemotePlaylistTuple(generation: generation) == captured else { return nil }
                let lease = try await self.plex.makePlaylistMutationLease(serverID: captured.serverID)
                guard lease.account == captured.accountID, lease.server == captured.serverID,
                      self.remotePlaylistAdmission.isCurrentGeneration(generation),
                      self.currentRemotePlaylistTuple(generation: generation) == captured else { return nil }
                // Gateway remains nil throughout the actor/Store installation interval.
                await coordinator.activate(lease)
                guard self.remotePlaylistAdmission.isCurrentGeneration(generation),
                      self.currentRemotePlaylistTuple(generation: generation) == captured,
                      self.remotePlaylistAdmission.install(captured) else { return nil }
                gateway.activate(lease)
                self.remotePlaylistLease = lease
                self.remotePlaylistContext = captured
                await self.refreshRemotePlaylistInventory(context: captured, store: store)
                return self.matchesRemotePlaylistContext(captured) ? captured : nil
            } catch {
                guard self.remotePlaylistAdmission.isCurrentGeneration(generation) else { return nil }
                self.remotePlaylistError = Self.safeMessage(for: error)
                gateway.activate(nil); coordinator.retireRecoveryAdmission()
                await coordinator.activate(nil)
                _ = await self.recoverLockedPlexProfile(from: error, identity: recovery)
                return nil
            }
        }
        remotePlaylistActivation = task
        return await task.value
    }

    private func checkRemotePlaylistContext(_ context: MacRemotePlaylistContext) throws {
        try Task.checkCancellation()
        guard matchesRemotePlaylistContext(context) else { throw MacRemotePlaylistError.contextChanged }
    }

    private func canonicalRemotePlaylistScope(_ scope: PlaylistMutationScope) -> PlaylistMutationScope {
        remotePlaylistPresentations.first { $0.scope == scope || $0.document?.acknowledged?.scope == scope }?.scope ?? scope
    }

    private func publishRemotePlaylist(_ scope: PlaylistMutationScope, context: MacRemotePlaylistContext,
                                       document: PlaylistMutationDocument?, journal: [PlaylistMutationRecord],
                                       readState: MacRemotePlaylistReadState) {
        guard matchesRemotePlaylistContext(context) else { return }
        let canonical = document?.scope ?? scope
        let value = MacRemotePlaylistPresentation(context: context, scope: canonical, document: document,
            journal: journal.filter { $0.scope == canonical }, readState: readState,
            commandState: remotePlaylistCommandOwners[canonical]?.1, savePublication: canRequestOfflineOriginals ? UUID() : nil)
        remotePlaylistPresentations.removeAll { $0.scope == canonical || $0.scope == scope || $0.document?.acknowledged?.scope == scope }
        remotePlaylistPresentations.append(value)
        remotePlaylistPresentations.sort {
            let left = $0.document?.projection.title ?? "", right = $1.document?.projection.title ?? ""
            return left == right ? String(describing: $0.scope.target) < String(describing: $1.scope.target) :
                left.localizedStandardCompare(right) == .orderedAscending
        }
    }

    private func refreshRemotePlaylistInventory(context: MacRemotePlaylistContext, store: LibraryStore) async {
        guard matchesRemotePlaylistContext(context), !Task.isCancelled else { return }
        let owner = UUID()
        remotePlaylistInventoryOwner = owner
        let previousRevisions: [PlaylistMutationScope: UUID] = Dictionary(uniqueKeysWithValues:
            remotePlaylistPresentations.compactMap { presentation in
                presentation.document.map { (presentation.scope, $0.revision) }
            })
        do {
            let state = try await store.remotePlaylistState(account: context.accountID, server: context.serverID)
            #if DEBUG
            await remotePlaylistInventoryPublicationGate?()
            #endif
            guard matchesRemotePlaylistContext(context), !Task.isCancelled,
                  remotePlaylistInventoryOwner == owner else { return }
            for document in state.documents {
                let previous = remotePlaylistPresentations.first { $0.scope == document.scope }
                // A direct scoped read may also have published while this whole read awaited.
                // UUIDs are equality receipts, not timestamps or an inferred revision ordering.
                guard previous?.document?.revision == previousRevisions[document.scope] ||
                      previous?.document?.revision == document.revision else { continue }
                publishRemotePlaylist(document.scope, context: context, document: document, journal: state.records,
                    readState: previous?.readState ?? .savedLocally)
            }
        } catch {
            guard matchesRemotePlaylistContext(context), !Task.isCancelled,
                  remotePlaylistInventoryOwner == owner else { return }
            remotePlaylistError = Self.safeMessage(for: error)
        }
    }

    private func remotePlaylistCommand<Value: Sendable>(context: MacRemotePlaylistContext,
        scope: PlaylistMutationScope? = nil, state: MacRemotePlaylistCommandState = .saving,
        operation: @escaping @MainActor () async throws -> Value) async throws -> Value {
        try checkRemotePlaylistContext(context)
        let recovery = selectedPlexRecoveryIdentity()
        let id = UUID(), canonical = scope.map(canonicalRemotePlaylistScope)
        if let canonical {
            guard context.authorizes(canonical), remotePlaylistCommandOwners[canonical] == nil,
                  remotePlaylistReadOwners[canonical] == nil else { throw PlaylistMutationError.busy }
            remotePlaylistCommandOwners[canonical] = (id, state)
            if let previous = remotePlaylistPresentations.first(where: { $0.scope == canonical }) {
                publishRemotePlaylist(canonical, context: context, document: previous.document,
                    journal: previous.journal, readState: previous.readState)
            }
        }
        let child = Task { @MainActor in
            try self.checkRemotePlaylistContext(context)
            return try await operation()
        }
        // Registration precedes the child's first execution on this MainActor turn.
        remotePlaylistCancellations[id] = { child.cancel() }
        defer {
            remotePlaylistCancellations[id] = nil
            if let canonical, remotePlaylistCommandOwners[canonical]?.0 == id {
                remotePlaylistCommandOwners[canonical] = nil
                if let previous = remotePlaylistPresentations.first(where: { $0.scope == canonical }) {
                    publishRemotePlaylist(canonical, context: context, document: previous.document,
                        journal: previous.journal, readState: previous.readState)
                }
            }
        }
        do {
            return try await withTaskCancellationHandler {
                try await child.value
            } onCancel: { child.cancel() }
        } catch {
            if matchesRemotePlaylistContext(context) {
                _ = await recoverLockedPlexProfile(from: error, identity: recovery)
            }
            throw error
        }
    }

    @discardableResult
    func openRemotePlaylist(_ scope: PlaylistMutationScope, context: MacRemotePlaylistContext) async throws -> MacRemotePlaylistPresentation {
        try checkRemotePlaylistContext(context); try scope.validate()
        guard context.authorizes(scope), let store, let gateway = remotePlaylistGateway,
              let lease = remotePlaylistLease else { throw MacRemotePlaylistError.unavailable }
        let recovery = selectedPlexRecoveryIdentity()
        let canonical = canonicalRemotePlaylistScope(scope), owner = UUID()
        guard remotePlaylistCommandOwners[canonical] == nil else { throw PlaylistMutationError.busy }
        remotePlaylistReadCancellations[canonical]?()
        remotePlaylistReadOwners[canonical] = owner
        let previous = remotePlaylistPresentations.first { $0.scope == canonical }
        publishRemotePlaylist(canonical, context: context, document: previous?.document,
            journal: previous?.journal ?? [], readState: .loading)
        let child = Task { @MainActor in
            try self.checkRemotePlaylistContext(context)
            let saved = await store.playlistMutationDocument(scope)
            try self.checkRemotePlaylistContext(context)
            guard self.remotePlaylistReadOwners[canonical] == owner else { throw CancellationError() }
            let target = saved?.acknowledged?.scope ?? scope
            let result: PlaylistMutationRead
            if case .draft = target.target {
                guard let saved else { throw PlaylistMutationError.missingPlaylist }
                let journal = await store.remotePlaylistJournal(account: context.accountID, server: context.serverID)
                try self.checkRemotePlaylistContext(context)
                guard self.remotePlaylistReadOwners[canonical] == owner else { throw CancellationError() }
                self.publishRemotePlaylist(saved.scope, context: context, document: saved, journal: journal, readState: .savedLocally)
                return try self.currentRemotePlaylistPresentation(saved.scope, context: context)
            }
            result = try await gateway.read(target, lease: lease)
            try self.checkRemotePlaylistContext(context)
            guard self.remotePlaylistReadOwners[canonical] == owner else { throw CancellationError() }
            var readState: MacRemotePlaylistReadState
            switch result {
            case .snapshot(let snapshot):
                do {
                    guard snapshot.canEdit, !snapshot.isSmart else { throw PlaylistMutationError.readOnly }
                    try snapshot.validate()
                    try await store.macInstallRemotePlaylist(snapshot, context: context,
                        admission: self.remotePlaylistAdmission, expectedRevision: saved?.revision)
                    readState = .current
                } catch PlaylistMutationError.busy { readState = .pendingChanges }
                catch PlaylistMutationError.readOnly { readState = .unavailable(.readOnly) }
            case .missing, .notVisible: readState = .notVisible
            case .unavailable(let issue): readState = .unavailable(issue)
            }
            let inventory = try await store.remotePlaylistState(account: context.accountID, server: context.serverID)
            try self.checkRemotePlaylistContext(context)
            guard self.remotePlaylistReadOwners[canonical] == owner else { throw CancellationError() }
            let document = inventory.documents.first { $0.scope == scope || $0.scope == canonical || $0.acknowledged?.scope == scope }
            self.publishRemotePlaylist(canonical, context: context, document: document, journal: inventory.records, readState: readState)
            return try self.currentRemotePlaylistPresentation(document?.scope ?? canonical, context: context)
        }
        remotePlaylistReadCancellations[canonical] = { child.cancel() }
        remotePlaylistCancellations[owner] = { child.cancel() }
        defer {
            remotePlaylistCancellations[owner] = nil
            if remotePlaylistReadOwners[canonical] == owner {
                remotePlaylistReadOwners[canonical] = nil; remotePlaylistReadCancellations[canonical] = nil
            }
        }
        do {
            return try await withTaskCancellationHandler { try await child.value } onCancel: { child.cancel() }
        } catch {
            if matchesRemotePlaylistContext(context), remotePlaylistReadOwners[canonical] == owner {
                let retained = await store.playlistMutationDocument(scope)
                guard matchesRemotePlaylistContext(context), remotePlaylistReadOwners[canonical] == owner else { throw error }
                publishRemotePlaylist(canonical, context: context, document: retained ?? previous?.document,
                    journal: previous?.journal ?? [], readState: .unavailable(.invalidResponse))
                remotePlaylistError = Self.safeMessage(for: error)
                _ = await recoverLockedPlexProfile(from: error, identity: recovery)
            }
            throw error
        }
    }

    private func currentRemotePlaylistPresentation(_ scope: PlaylistMutationScope,
        context: MacRemotePlaylistContext) throws -> MacRemotePlaylistPresentation {
        try checkRemotePlaylistContext(context)
        guard let value = remotePlaylistPresentations.first(where: { $0.scope == scope }) else { throw PlaylistMutationError.missingPlaylist }
        return value
    }

    func createRemotePlaylist(title: String, addition: MacRemotePlaylistAdditionRequest? = nil,
        context: MacRemotePlaylistContext) async throws -> MacRemotePlaylistCommandReceipt {
        try checkRemotePlaylistContext(context)
        let title = try Self.validatedLocalPlaylistTitle(title)
        if let addition {
            guard addition.context == context, isGenuineRemotePlaylistSelection(addition.tracks, context: context) else {
                throw MacRemotePlaylistError.invalidSelection
            }
        }
        guard remotePlaylistCreationOwner == nil, let store else { throw PlaylistMutationError.busy }
        let owner = UUID(); remotePlaylistCreationOwner = owner
        defer { if remotePlaylistCreationOwner == owner { remotePlaylistCreationOwner = nil } }
        return try await remotePlaylistCommand(context: context) {
            let receipt = try await store.macCreateRemotePlaylist(title: title, tracks: addition?.tracks ?? [],
                context: context, admission: self.remotePlaylistAdmission)
            await self.refreshRemotePlaylistInventory(context: context, store: store)
            return receipt
        }
    }

    func editRemotePlaylist(_ scope: PlaylistMutationScope, intent: PlaylistMutationIntent,
        expectedRevision: UUID, context: MacRemotePlaylistContext) async throws -> MacRemotePlaylistCommandReceipt {
        try checkRemotePlaylistContext(context)
        let presentation = try currentRemotePlaylistPresentation(canonicalRemotePlaylistScope(scope), context: context)
        guard presentation.canEdit else { throw PlaylistMutationError.readOnly }
        if case .append(let entries) = intent {
            guard isGenuineRemotePlaylistSelection(entries.map(\.track), context: context) else { throw MacRemotePlaylistError.invalidSelection }
        }
        if case .create = intent { throw PlaylistMutationError.invalidIntent }
        guard let store else { throw MacRemotePlaylistError.unavailable }
        return try await remotePlaylistCommand(context: context, scope: presentation.scope) {
            let receipt = try await store.macEditRemotePlaylist(presentation.scope, intent: intent,
                expectedRevision: expectedRevision, context: context, admission: self.remotePlaylistAdmission)
            await self.refreshRemotePlaylistInventory(context: context, store: store)
            return receipt
        }
    }

    func appendRemotePlaylist(_ scope: PlaylistMutationScope, addition: MacRemotePlaylistAdditionRequest,
        expectedRevision: UUID) async throws -> MacRemotePlaylistCommandReceipt {
        guard isGenuineRemotePlaylistSelection(addition.tracks, context: addition.context) else { throw MacRemotePlaylistError.invalidSelection }
        return try await editRemotePlaylist(scope, intent: .append(addition.tracks.map { .init(track: $0) }),
            expectedRevision: expectedRevision, context: addition.context)
    }

    func undoRemotePlaylistChange(_ scope: PlaylistMutationScope, operationID: UUID,
        expectedRevision: UUID, context: MacRemotePlaylistContext) async throws -> MacRemotePlaylistCommandReceipt {
        guard let store else { throw MacRemotePlaylistError.unavailable }
        return try await remotePlaylistCommand(context: context, scope: canonicalRemotePlaylistScope(scope), state: .undoing) {
            let receipt = try await store.macUndoRemotePlaylist(scope, operationID: operationID, expectedRevision: expectedRevision,
                context: context, admission: self.remotePlaylistAdmission)
            await self.refreshRemotePlaylistInventory(context: context, store: store)
            return receipt
        }
    }

    func synchronizeRemotePlaylist(_ scope: PlaylistMutationScope, context: MacRemotePlaylistContext) async throws {
        guard let coordinator = remotePlaylistCoordinator, let store else { throw MacRemotePlaylistError.unavailable }
        try await remotePlaylistCommand(context: context, scope: canonicalRemotePlaylistScope(scope), state: .synchronizing) {
            try await coordinator.synchronize(scope, maximumSteps: 32)
            await self.refreshRemotePlaylistInventory(context: context, store: store)
        }
    }

    func checkRemotePlaylistOutcome(_ scope: PlaylistMutationScope, operationID: UUID? = nil,
        context: MacRemotePlaylistContext) async throws -> PlaylistOutcomeCheck {
        guard let coordinator = remotePlaylistCoordinator, let store else { throw MacRemotePlaylistError.unavailable }
        return try await remotePlaylistCommand(context: context, scope: canonicalRemotePlaylistScope(scope), state: .checking) {
            let outcome = try await coordinator.checkOutcome(scope, operationID: operationID)
            await self.refreshRemotePlaylistInventory(context: context, store: store)
            return outcome
        }
    }

    func prepareRemotePlaylistRecovery(_ scope: PlaylistMutationScope, expectedRevision: UUID,
        context: MacRemotePlaylistContext) async throws -> MacRemotePlaylistRecoveryReview {
        guard let coordinator = remotePlaylistCoordinator else { throw MacRemotePlaylistError.unavailable }
        return try await remotePlaylistCommand(context: context, scope: canonicalRemotePlaylistScope(scope), state: .reviewing) {
            let review = try await coordinator.prepareRecovery(scope, expectedRevision: expectedRevision)
            try self.checkRemotePlaylistContext(context)
            let captured = MacRemotePlaylistRecoveryReview(context: context, review: review)
            if self.remotePlaylistReviews.count >= 16 { self.remotePlaylistReviews.removeAll() }
            self.remotePlaylistReviews[captured.id] = captured
            return captured
        }
    }

    func resolveRemotePlaylistRecovery(_ review: MacRemotePlaylistRecoveryReview,
        choice: PlaylistRecoveryChoice) async throws -> PlaylistRecoveryResolution {
        try checkRemotePlaylistContext(review.context)
        if case .rebase(let intents) = choice {
            for intent in intents {
                if case .append(let entries) = intent,
                   !isGenuineRemotePlaylistSelection(entries.map(\.track), context: review.context) {
                    throw MacRemotePlaylistError.invalidSelection
                }
            }
        }
        guard remotePlaylistReviews[review.id] == review, let coordinator = remotePlaylistCoordinator,
              let store else { throw PlaylistRecoveryError.staleReview }
        remotePlaylistReviews[review.id] = nil
        return try await remotePlaylistCommand(context: review.context, scope: review.review.scope, state: .resolving) {
            let resolution = try await coordinator.resolveRecovery(ticketID: review.id, choice: choice)
            await self.refreshRemotePlaylistInventory(context: review.context, store: store)
            return resolution
        }
    }

    func discardUnsentRemotePlaylistChanges(_ scope: PlaylistMutationScope, operationIDs: [UUID],
        expectedRevision: UUID, context: MacRemotePlaylistContext) async throws -> PlaylistRecoveryResolution {
        guard let coordinator = remotePlaylistCoordinator, let store else { throw MacRemotePlaylistError.unavailable }
        return try await remotePlaylistCommand(context: context, scope: canonicalRemotePlaylistScope(scope), state: .resolving) {
            let resolution = try await coordinator.discardUnsentPlaylistChanges(scope, operationIDs: operationIDs,
                expectedRevision: expectedRevision)
            await self.refreshRemotePlaylistInventory(context: context, store: store)
            return resolution
        }
    }

    #if DEBUG
    /// Fixture observability only: no fabricated context, authorization, lease or private Store data.
    var remotePlaylistFlowCommandCount: Int { remotePlaylistCancellations.count }
    func settleRemotePlaylistFlowChecks() async {
        await operationTask?.value
        _ = await remotePlaylistActivation?.value
    }
    /// Joins the actual transfer/retirement and queue-save handles; it does not fabricate completion.
    func settleDownloadedPlaylistFlowChecks() async {
        _ = try? await transferTask?.value
        await transferRetirement?.value
        await queueSaveTask?.value
        await profileCancellationTask?.value
        await authCancellationTask?.value
    }
    var downloadedPlaylistFlowHasTransfer: Bool { transferTask != nil || transferOwner != nil }

    #endif

    private static func selectionKey(_ field: String, account: String) -> String {
        "revamped.mac.selection." + Data(account.utf8).base64EncodedString() + "." + field
    }

    private func showConnectionStage(_ stage: MacConnectionStage) {
        connectionStage = stage
        serviceError = switch stage {
        case .restoringSession: "Checking this Mac’s Plex connection…"
        case .openingBrowser: "Opening Plex in your browser…"
        case .waitingForAuthorization: "Waiting for Plex authorization for this Mac."
        case .findingServers: "Finding your Plex music servers…"
        case .loadingLibraries: "Finding music libraries on your server…"
        case .loadingMusic: "Loading your music library…"
        case .idle, .connected, .failed, .cancelled: nil
        }
    }

    private func connectionFailureMessage(for error: any Error) -> String {
        if signedIn, let failure = error as? PlexError, failure == .serverAccessRejected {
            if servers.count > 1 {
                return "Plex is linked to this Mac, but this server rejected access. Choose another server or refresh to try again. Your saved music is preserved."
            }
            return "Plex is linked to this Mac, but your server rejected access. Check this account’s library access in Plex, then refresh to retry. Your saved music is preserved."
        }
        if signedIn, let failure = error as? MusicError,
           failure == .authenticationRequired || failure == .forbidden {
            switch connectionStage {
            case .loadingLibraries, .loadingMusic:
                return "Plex is linked to this Mac, but this server rejected access. Choose another server or refresh to try again. Your saved music is preserved."
            case .findingServers:
                return "Plex could not confirm access to your servers. Your saved session and downloads are preserved; refresh to try again."
            default: break
            }
        }
        return Self.safeMessage(for: error)
    }

    private static func retentionID(for id: MediaID) -> String {
        MacRetainedMusic.retentionID(for: id)
    }

    private static func safeMessage(for error: any Error) -> String {
        if let error = error as? MacDownloadedPlaylistError { return error.localizedDescription }
        if let error = error as? MacDownloadRemovalError { return error.localizedDescription }
        if let error = error as? LocalMusicImportError { return error.localizedDescription }
        if let error = error as? MusicError { return error.localizedDescription }
        if let error = error as? LibraryStoreError { return error.localizedDescription }
        if let error = error as? PlexError { return error.localizedDescription }
        if let error = error as? MacConnectionError { return error.localizedDescription }
        if let error = error as? MacEqualizerPreferenceError { return error.localizedDescription }
        if let error = error as? EqualizerProfileError { return error.localizedDescription }
        if let error = error as? MacHomeProfileError { return error.localizedDescription }
        if error is CancellationError { return "The action was cancelled." }
        return "The action could not be completed. Your saved music remains on this Mac."
    }

    @concurrent
    private static func openStore(at url: URL) async throws -> LibraryStore {
        try LibraryStore(root: url)
    }
}

enum MacPlaybackActionError: LocalizedError {
    case noCurrentTrack, queueChanged, noFollowingTrack

    var errorDescription: String? {
        switch self {
        case .noCurrentTrack: "Choose music in RevAMPed first."
        case .queueChanged: "The current song changed before this command arrived."
        case .noFollowingTrack: "There is no next song in the queue."
        }
    }
}

enum MacLocalPlaylistError: LocalizedError {
    case unavailable, accountChanged, invalidScope, invalidTitle, emptyQueue
    case invalidImport, unresolvedImport(Int)
    case operationFailed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: "Connect to Plex before creating playlists on this Mac. Sample music cannot be saved to your library."
        case .accountChanged: "The active account changed. Any completed edit remains with its original account."
        case .invalidScope: "Choose songs from the active Plex account. The playlist has not been changed."
        case .invalidTitle: "Use a playlist name of 1–200 characters without line breaks or control characters."
        case .emptyQueue: "Add music to the queue before saving it as a playlist."
        case .invalidImport: "Choose a RevAMPed playlist backup no larger than 5 MB."
        case .unresolvedImport(let count): "\(count) playlist entries could not be matched in this account’s saved library. Refresh the library and try again. No playlist was created."
        case .operationFailed(let explanation): explanation
        }
    }
}

enum MacHomeProfileError: LocalizedError {
    case notLinked
    case message(String)

    var errorDescription: String? {
        switch self {
        case .notLinked: "Connect this Mac to Plex before choosing a Home profile."
        case .message(let explanation): explanation
        }
    }
}

private enum MacConnectionError: LocalizedError {
    case browserUnavailable, invalidBrowserDestination

    var errorDescription: String? {
        switch self {
        case .browserUnavailable: "Your browser could not open Plex sign-in. Try connecting again."
        case .invalidBrowserDestination: "The Plex sign-in page could not be verified. Try connecting again."
        }
    }
}

/// Changes only the product label in Plex's hosted authorization fragment.
/// The PIN and client fields stay in memory and are never printed or persisted.
private enum MacPlexBrowserContext {
    static func macURL(for original: URL) throws -> URL {
        guard var destination = URLComponents(url: original, resolvingAgainstBaseURL: false),
              destination.scheme == "https", destination.host == "app.plex.tv",
              destination.path == "/auth", destination.user == nil, destination.password == nil,
              destination.port == nil, destination.query == nil,
              let fragment = destination.percentEncodedFragment, fragment.hasPrefix("?") else {
            throw MacConnectionError.invalidBrowserDestination
        }
        var fields = URLComponents()
        fields.percentEncodedQuery = String(fragment.dropFirst())
        guard var items = fields.queryItems,
              items.contains(where: { $0.name == "clientID" && !($0.value ?? "").isEmpty }),
              items.contains(where: { $0.name == "code" && !($0.value ?? "").isEmpty }) else {
            throw MacConnectionError.invalidBrowserDestination
        }
        items.removeAll { $0.name == "context[device][product]" }
        items.append(URLQueryItem(name: "context[device][product]", value: "RevAMPed for Mac"))
        fields.queryItems = items
        guard let query = fields.percentEncodedQuery else { throw MacConnectionError.invalidBrowserDestination }
        destination.percentEncodedFragment = "?" + query
        guard let url = destination.url else { throw MacConnectionError.invalidBrowserDestination }
        return url
    }
}

extension LibraryStore {
    /// Actor entry is the local commit linearization point, not a remote success proof.
    fileprivate func macCreateRemotePlaylist(title: String, tracks: [Track], context: MacRemotePlaylistContext,
        admission: MacRemotePlaylistAdmission) throws -> MacRemotePlaylistCommandReceipt {
        try admission.admit(context) {
            guard ObjectIdentifier(self) == context.storeIdentity,
                  tracks.allSatisfy({ $0.id.account == context.accountID && $0.id.server == context.serverID }) else {
                throw MacRemotePlaylistError.invalidSelection
            }
        }
        let scope = try createRemotePlaylistDraft(account: context.accountID, server: context.serverID, title: title, tracks: tracks)
        guard let document = playlistMutationDocument(scope) else { throw PlaylistMutationError.missingPlaylist }
        let records = remotePlaylistJournal(account: context.accountID, server: context.serverID).filter { $0.scope == document.scope }
        return .init(context: context, scope: document.scope, revision: document.revision, operationIDs: records.map(\.id))
    }

    fileprivate func macEditRemotePlaylist(_ scope: PlaylistMutationScope, intent: PlaylistMutationIntent,
        expectedRevision: UUID, context: MacRemotePlaylistContext, admission: MacRemotePlaylistAdmission) throws -> MacRemotePlaylistCommandReceipt {
        try admission.admit(context) {
            guard ObjectIdentifier(self) == context.storeIdentity, context.authorizes(scope),
                  let document = playlistMutationDocument(scope) else { throw MacRemotePlaylistError.contextChanged }
            guard document.revision == expectedRevision else { throw MacRemotePlaylistError.staleRevision }
            // Uses the real canonical occurrence/anchor validator, never displayed indices.
            _ = try document.projection.applying(intent, scope: document.scope)
        }
        let operation = try enqueuePlaylistMutation(scope, intent: intent)
        guard let document = playlistMutationDocument(operation.scope) else { throw PlaylistMutationError.missingPlaylist }
        return .init(context: context, scope: document.scope, revision: document.revision, operationIDs: [operation.id])
    }

    fileprivate func macUndoRemotePlaylist(_ scope: PlaylistMutationScope, operationID: UUID, expectedRevision: UUID,
        context: MacRemotePlaylistContext, admission: MacRemotePlaylistAdmission) throws -> MacRemotePlaylistCommandReceipt {
        try admission.admit(context) {
            guard ObjectIdentifier(self) == context.storeIdentity, context.authorizes(scope),
                  let document = playlistMutationDocument(scope) else { throw MacRemotePlaylistError.contextChanged }
            guard document.revision == expectedRevision else { throw MacRemotePlaylistError.staleRevision }
            guard remotePlaylistJournal(account: context.accountID, server: context.serverID).contains(where: {
                $0.id == operationID && $0.scope == document.scope
            }) else { throw PlaylistMutationError.missingPlaylist }
        }
        let compensation = try undoPlaylistMutation(operationID)
        guard let document = playlistMutationDocument(scope) else { throw PlaylistMutationError.missingPlaylist }
        return .init(context: context, scope: document.scope, revision: document.revision,
            operationIDs: [operationID] + compensation)
    }

    fileprivate func macInstallRemotePlaylist(_ snapshot: PlaylistServerSnapshot, context: MacRemotePlaylistContext,
        admission: MacRemotePlaylistAdmission, expectedRevision: UUID?) throws {
        try admission.admit(context) {
            guard ObjectIdentifier(self) == context.storeIdentity, context.authorizes(snapshot.scope) else {
                throw MacRemotePlaylistError.contextChanged
            }
            guard playlistMutationDocument(snapshot.scope)?.revision == expectedRevision else { throw MacRemotePlaylistError.staleRevision }
            try snapshot.validate()
        }
        try installPlaylistMutationSnapshot(snapshot)
    }

    fileprivate func macSaveRemotePlaylistIndex(_ playlists: [MusicPlaylist], context: MacRemotePlaylistContext,
        admission: MacRemotePlaylistAdmission) throws {
        try admission.admit(context) {
            guard ObjectIdentifier(self) == context.storeIdentity else { throw MacRemotePlaylistError.contextChanged }
        }
        try saveRemotePlaylists(playlists, account: context.accountID, server: context.serverID, library: context.libraryID)
    }
}
