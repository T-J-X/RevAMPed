// Linux source fixture. The assembler inserts the actual queue methods at
// these markers. The native controller, view state, and output are *not*
// simulated audio devices. Any attempt to access Plex fails the run.
import Foundation
import Observation
@testable import PlexKit
import RevAMPedDomain
import Synchronization

@testable import LibraryStore
@testable import PlaybackKit

@MainActor
final class HarnessController {
  struct Head {
    var elapsed: Double = 0
    var duration: Double = 0
  }
  var model = PlaybackQueue()
  var playhead = Head()
  var queue: [QueueEntry] { model.snapshot.entries }
  var currentEntryID: UUID? { model.snapshot.currentID }
  var isShuffled: Bool { model.isShuffled }
  var canUndoQueue: Bool { model.canUndo }
  var repeatMode: RepeatMode = .off
  var isPlaying = false
  // Queue-only checks never deliver an end. TransportOrdering replaces
  // this pair with its real controller cycles and callback factory.
  let completionCycle = UUID()
  let consumedCompletionCycle: UUID? = nil
  var wantsPlayback = false
  var error: String?
  var sourceDescription = ""
  var resolver: PlaybackSourceResolver?
  var preparationTask: Task<Void, Never>?
  var starts = 0
  func finishRestoring(sourceResolver: PlaybackSourceResolver, restoredRepeat: RepeatMode? = nil) {
    resolver = sourceResolver
    playhead.elapsed = model.snapshot.position
    repeatMode = restoredRepeat ?? repeatMode
    isPlaying = false
    wantsPlayback = false
  }
  func replaceSourceResolver(_ resolver: PlaybackSourceResolver) -> Bool {
    self.resolver = resolver
    return true
  }
  func clear() {
    model.clear()
    resolver = nil
    playhead = Head()
    isPlaying = false
    wantsPlayback = false
  }
  func notify() {}
  func reconcileSleepTimer(replacing: Bool) {}
  func publishQueue() -> Bool { true }
  var afterLoad: (() -> Void)?
  var holdLoad: AppModel.LeaseGate?
  var loadWasCancelled = false
  func loadCurrent(autoplay: Bool, position: Double = 0) async {
    playhead.elapsed = position
    isPlaying = autoplay && currentEntryID != nil
    wantsPlayback = isPlaying
    afterLoad?()
    if let holdLoad {
      await holdLoad.wait()
      loadWasCancelled = Task.isCancelled
    }
  }
  func resume() {
    starts += 1
    isPlaying = true
    wantsPlayback = true
  }
  func pause() {
    isPlaying = false
    wantsPlayback = false
  }
  func seek(to value: Double) {
    model.setPosition(value)
    playhead.elapsed = value
  }
  var isPersonalQueue: Bool { model.isPersonalQueue }
  // INSERT controller
}
@MainActor
final class NeverNetwork {
  // A distinct, inert catalogue fixture. The production media method below
  // is never allowed to run for a local or retained original.
  enum Stage { case servers, libraries, songs, playlists, locked, cancelled, offline }
  var total: Int?
  var discovered = [PlexServer]()
  var sections = [MusicLibrary]()
  var songs = [Track]()
  var lists = [MusicPlaylist]()
  var pageStarts = [Int]()
  var playlistRequests = 0
  var discoveryRequests = 0
  var beforePlaylists: (@MainActor () -> Void)?
  var noticesAtPage = 0
  var queriedServers = [PlexServer]()
  var next: Int?
  var fault: Stage?
  var hold: Stage = .songs
  var suspend: (@MainActor () async -> Void)?
  func servers() async throws -> [PlexServer] {
    discoveryRequests += 1
    if hold == .servers { await suspend?() }
    if fault == .servers { throw PlexError.serverAccessRejected }
    return discovered
  }
  func libraries(server: PlexServer) async throws -> [MusicLibrary] {
    queriedServers.append(server)
    if hold == .libraries { await suspend?() }
    if fault == .libraries { throw PlexError.incompatibleResponse }
    return sections
  }
  func tracks(server: PlexServer, library: MusicLibrary, start: Int, count: Int) async throws
    -> TrackPage
  {
    pageStarts.append(start)
    noticesAtPage = LibraryPublications.shared.notices
    let result = TrackPage(items: songs, total: total, nextOffset: next)
    if hold == .songs { await suspend?() }
    if fault == .offline { throw MusicError.serverUnavailable }
    if fault == .songs { throw PlexError.paginationChanged }
    if fault == .locked { throw PlexError.homeProfileSelectionRequired }
    if fault == .cancelled { throw MusicError.cancelled }
    return result
  }
  func playlists(server: PlexServer, library: MusicLibrary) async throws -> [MusicPlaylist] {
    playlistRequests += 1
    if hold == .playlists { await suspend?() }
    beforePlaylists?()
    if fault == .playlists { throw PlexError.incompatibleResponse }
    return lists
  }
  var requestedLists: [MediaID] = []
  var members: [PlaylistEntry] = []
  var readMembers: (@MainActor () async throws -> Void)?
  func playlistEntries(playlist: MusicPlaylist) async throws -> [PlaylistEntry] {
    requestedLists.append(playlist.id)
    try await readMembers?()
    return members
  }
  var canRequestOfflineOriginals = false
  var artworkSelections: [MediaID] = []
  var prepareArtwork: (@MainActor () async throws -> Void)?
  func artworkRequest(track: Track) async throws -> AuthorizedRequest? {
    artworkSelections.append(track.id)
    try await prepareArtwork?()
    return nil
  }
  var attempts = 0
  // Only an explicitly armed stream fixture may deliver a simulated error.
  // Keep unexpected media requests in the original zero-tolerance count.
  var simulatePlayback: (@MainActor () async throws -> AuthorizedRequest)?
  var simulatedPlaybackRequests = 0
  func mediaRequest(track: Track, download: Bool) async throws -> AuthorizedRequest {
    if !download, track.id.key == "stream", let simulatePlayback {
      simulatedPlaybackRequests += 1
      return try await simulatePlayback()
    }
    attempts += 1
    throw CancellationError()
  }
}
@MainActor
final class LibraryPublications {
  static let shared = LibraryPublications()
  private(set) var notices = 0
  var onChange: (@MainActor () -> Void)?
  private init() {
    _ = IntegrationBridge.shared.observeLibrary { [weak self] in
      guard let self else { return }
      self.notices += 1
      self.onChange?()
    }
  }
}

@MainActor
final class AppModel {
  struct DeviceScope {
    var librarySessionID = UUID()
    var libraryID: DeviceLibraryID?
    var isLoading = false
    var playlists: [DevicePlaylist] = []
  }
  @MainActor final class LibraryScope {
    var accountSessionID = UUID()
    var activatedTracks: [Track] = []
    func deactivate() {
      accountSessionID = UUID()
      activatedTracks = []
    }
    func activate(account: String?, tracks: [Track]) async { activatedTracks = tracks }
  }
  @MainActor final class Preferences {
    var values: [String: Any] = [:]
    func set(_ value: Any, forKey key: String) { values[key] = value }
    func bool(forKey key: String) -> Bool { values[key] as? Bool == true }
    func removeObject(forKey key: String) { values[key] = nil }
  }
  var preferences = Preferences()
  var offlineTracks: [Track] = []
  var servers: [PlexServer] = []
  var status: String?
  func restoreDownloads() async { await reloadOffline() }
  func prepareCurrentSavedMusic() async -> Bool { await prepareSavedMusic(epoch: epoch) }
  func refreshDeviceCatalog(_ id: DeviceLibraryID, context: UUID) async {}
  var deviceCollection = DeviceScope()
  var collection = LibraryScope()
  var storageWork: Task<Void, Never>?
  var isDesignStudy = false
  @MainActor final class LeaseGate {
    var pending: CheckedContinuation<Void, Never>?
    var started = false
    func wait() async { await withCheckedContinuation { pending = $0 } }
    func release() {
      pending?.resume()
      pending = nil
    }
  }
  func interrupt(_ row: QueueEntry, cancel: Bool = false, during: @MainActor () async -> Void) async
    -> Bool
  {
    let gate = LeaseGate()
    let lifetime = epoch
    let identity = personalQueue?.id
    downloadRetirementTask = Task { @MainActor in await gate.wait() }
    while gate.pending == nil { await Task.yield() }
    let attempt = Task { @MainActor in
      gate.started = true
      do {
        let source = try await self.resolveSource(for: row, context: lifetime, personalID: identity)
        try await source.close()
        return false
      } catch is CancellationError { return true } catch { return false }
    }
    while !gate.started { await Task.yield() }
    if cancel { attempt.cancel() }
    await during()
    gate.release()
    let clean = await attempt.value
    downloadRetirementTask = nil
    return clean && playbackLeaseIDs.isEmpty
  }
  var store: LibraryStore?
  var accountID: String?
  var authorizationAccountID: String?
  var selectedServer: PlexServer?
  var selectedLibrary: MusicLibrary?
  var libraryPresentationID = UUID()
  var deviceLibraryID: DeviceLibraryID?
  var requiresProfileSelection = false
  var isLoadingDeviceLibrary = false
  var deviceRegistryValidated = false
  var verifiedFavouritePrincipal: PlexListeningPrincipal?
  var favouritePrincipalGeneration: UUID?
  var favouritesStoreID: ObjectIdentifier?
  var profileGeneration = UUID()
  var sourceGeneration = UUID()
  var systemPlaybackSessionID = UUID()
  var downloadRetirementTask: Task<Void, Never>?
  var playbackLeaseIDs: Set<UUID> = []
  var musicIntentCommands = MusicIntentCommandFence()
  var persistenceTask: Task<Void, Never>?
  var restoringQueue = false
  var lastSavedQueue: QueueSnapshot?
  var favouritesReadID: UUID?
  var favouritesRefreshing = false
  var favouritesError: String?
  var favouritesRevisionFloor: UInt64?
  var storedFavouritesSnapshot: FavouriteTrackSnapshot?
  enum LoadState { case unavailable }
  var favouritesLoadState: LoadState = .unavailable
  var pendingFavouriteRecords: [ListeningRecordingID: UUID] = [:]
  var favouriteRecordErrors: [ListeningRecordingID: String] = [:]
  struct History { func activate(_ scope: FavouriteTrackScope?, store: LibraryStore?) {} }
  var listeningHistory = History()
  func enqueueFavouriteRead(context: FavouritesContext) -> Task<Void, Never>? { nil }
  var isLoading = false
  var libraries: [MusicLibrary] = []
  var connectionError: String?
  var tracks: [Track] = []
  var playlists: [MusicPlaylist] = []
  var embeddedLyricsTask: Task<Void, Never>?
  var lyricsProducerID = UUID()
  var lyricsProducerCapture: UUID?
  var completedLyricsReceipt: UUID?
  var lyricsWorkID: UUID?
  var lyricsEmbeddedAttempted = false
  enum Phase { case waitingForSaved }
  var lyricsDiscoveryPhase: Phase = .waitingForSaved
  struct PositionOnly {
    func retire() {}
    func activate(_ id: UUID?, store: LibraryStore?) {}
    func stop() {}
  }
  let lyricsProvider = PositionOnly()
  let lyrics = PositionOnly()
  var ambientPalette: UUID?
  var paletteGeneration = UUID()
  var systemPlayback: PositionOnly?
  func synchronizeLyrics() {}
  var allowAudio = true
  var prepareHook: (() -> Void)?
  var hasPendingEmptyWrite: Bool {
    guard let accountID else { return false }
    return pendingQueueWrites[.plex(accountID)]?.snapshot.entries.isEmpty == true
  }
  let playback = HarnessController()
  let plex = NeverNetwork()
  var deviceMusicProjection: DeviceMusicProjection?
  var storedDownloadsSnapshot: DownloadsSnapshot?
  var onSavedRead: (() -> Void)?
  var storedDownloadedPlaylists: DownloadedPlaylistsPresentation? {
    didSet { if storedDownloadedPlaylists?.isRefreshing == true { onSavedRead?() } }
  }
  var storedDownloadedPlaylistOperation: DownloadedPlaylistOperation?
  var downloadsReadID = UUID()
  var downloadedPlaylistsReadID = UUID()
  var downloadGeneration = UUID()
  var transferSummary: String?
  private var activeDownloadID: UUID?
  private var storedDownloadOperation: DownloadOperationSnapshot?
  private var cancellationRequestedDownloadID: UUID?
  private var downloadCancellation: MusicIntentCancellation?
  private var downloadTask: Task<OfflineTrack, any Error>?
  private var downloadLifetimeTask: Task<Void, Never>?
  private var pendingPlaylistDrafts: [MediaID: DownloadedPlaylistDraft] = [:]
  private var retiredPlaylists: Set<RetiredPlaylist> = []
  // No external provider or artwork bytes are available in this host.
  private let originalAcquisition: OriginalAcquisition = { _, _, _, _, _, _ in throw MusicError.unsupportedMedia }
  struct NoArtwork {
    func retainArtwork(for track: Track, request: AuthorizedRequest?, pixelSize: Int) async -> Bool { false }
  }
  private let artwork: NoArtwork? = nil
  var downloadedBytes: Int64 = 0
  var storedFavouritesContext: FavouritesContext?
  private var pendingQueueWrites:
    [QueueSaveDestination: (operation: UUID, snapshot: QueueSnapshot)] = [:]
  private var personalQueue: PersonalQueue?
  let personalPlaylists = PersonalPlaylists()
  // Replay the validation part of the state observer on a real queue revision.
  func observeQueueChange() {
    // INSERT queueObservation
  }
  func observePendingPlayback() {}
  // INSERT phoneTransport
  func prepareAudioSession() -> Bool {
    prepareHook?()
    return allowAudio
  }
  // INSERT dashboard
  // INSERT homeLock
  var profileTask: Task<Void, Never>?
  var homeRequestID = UUID()
  var homeMembers: [String] = []
  var isUnlockingProfile = false
  var isLoadingProfiles = false
  var profileError: String?
  var chooserContinuations = 0

  // The actual lock decision and start of the transition run here. Stop
  // before directory access and reuse the existing retirement boundary.
  private func resetSelectedMusicContext() -> Task<Void, Never>? {
    let save = leaveProfile()
    isLoading = false
    return save
  }
  private func finishHomeProfileSelection(generation: UUID, departingSave: Task<Void, Never>?) async {
    await departingSave?.value
    guard generation == homeRequestID, !Task.isCancelled else { return }
    chooserContinuations += 1
  }
  func enter(store: LibraryStore, principal: PlexListeningPrincipal, key: MediaID) {
    self.store = store
    epoch = UUID()
    accountID = principal.personID
    authorizationAccountID = principal.bootstrapAccountID
    selectedServer = .init(id: key.server, name: "Fixture", connections: [])
    selectedLibrary = .init(id: key.library, title: "Fixture")
    verifiedFavouritePrincipal = principal
    profileGeneration = UUID()
    favouritePrincipalGeneration = profileGeneration
    favouritesStoreID = ObjectIdentifier(store)
    storedFavouritesContext = .init(
      scope: .plex(principal), presentationID: epoch,
      profileGeneration: profileGeneration, activationID: UUID(), deviceSessionID: nil)
  }
  func registerLegacy(_ snapshot: QueueSnapshot) {
    playback.restore(entries: snapshot, acquisitionResolver: sourceResolver(context: epoch))
  }
  func suspendedLeaseGeneration() { releaseDetachedPlaybackLease() }
  func leaveProfile() -> Task<Void, Never>? {
    // INSERT departure
    return departingSave
  }

  func restoreSavedLegacy(heldBy gate: LeaseGate? = nil) async {
    guard let accountID else { return }
    let restoringEpoch = epoch
    // INSERT restoration
    // Hold the same visit between admission and its first cache read.
    await gate?.wait()
    guard restoringEpoch == epoch, !Task.isCancelled else { return }
    // INSERT resume
  }
  // INSERT model
}
// INSERT privateTypes
extension AppModel {
  // INSERT personal
}
#if os(Linux)
  extension String { init(localized fixture: String) { self = fixture } }
#endif
@propertyWrapper final class FixtureState<T> {
  var wrappedValue: T
  init(wrappedValue: T) { self.wrappedValue = wrappedValue }
}
@MainActor struct QueueFixture {
  let model: AppModel
  @FixtureState var mountID: UUID? = UUID()
  @FixtureState var actionError: String? = nil
  @FixtureState var actions: [UUID: Task<Void, Never>] = [:]
  @FixtureState var showsSaveQueue = false
  @FixtureState var deviceSaveRequest: UUID? = nil
  init(model: AppModel) { self.model = model }
  func undo() { undoQueue(context: ActionContext(model: model), mount: mountID) }
  func select(_ row: QueueEntry) {
    selectEntry(row, context: ActionContext(model: model), mount: mountID)
  }
  func remove(_ row: QueueEntry) {
    removeEntry(row, context: ActionContext(model: model), mount: mountID)
  }
  func captureRemove(_ row: QueueEntry) -> @MainActor () -> Void {
    let context = ActionContext(model: model)
    let mount = mountID
    return { removeEntry(row, context: context, mount: mount) }
  }
  var isVisible: Bool { mountID != nil }
  func captureScrub(_ position: Double) -> @MainActor () -> Void {
    let context = playbackContext
    return { if let context { commitSeek(to: position, context: context) } }
  }
  func wait() async { for task in Array(actions.values) { await task.value } }

  // INSERT controls
}
@MainActor final class PlaylistReadFixture {
  let model: AppModel
  let playlist: MusicPlaylist
  var retry = UUID()
  private var response: (request: Request, read: AppModel.PlaylistRead)?
  init(_ model: AppModel, _ playlist: MusicPlaylist) { self.model = model; self.playlist = playlist }
  var entries: [PlaylistEntry]? {
    guard let response, case .loaded(let page) = response.read else { return nil }
    return page.entries
  }
  // INSERT detailTask
}
@MainActor struct PlaylistDetailFixture {
  let model: AppModel
  let page: AppModel.PlaylistPage
  var entries: [PlaylistEntry] { page.entries }
  static func read(_ model: AppModel, _ playlist: MusicPlaylist) async -> (state: String, controls: Self?) {
    switch await model.loadPlaylist(playlist) {
    case .loaded(let page): ("loaded", Self(model: model, page: page))
    case .changed: ("changed", nil)
    case .failed: ("failed", nil)
    }
  }
  // INSERT detailControls
}
@MainActor struct SavedPlaylistRetryFixture {
  let model: AppModel
  let read: AppModel.DownloadedPlaylistsPresentation
  // INSERT savedRetry
}
@MainActor struct SavedSongFixture {
  let model: AppModel
  let track: Track
  let context: UUID
  let playbackPolicy: QueueEntryPlaybackPolicy = .downloadedOnly
  // INSERT songControl
}

// An opt-in hold at the Store boundary, inherited by the tapped action only.
// Releasing it never throws or cancels. The real Store must see cancellation
// on the caller's task and report it itself.
@MainActor final class SavedReadHold {
  enum Route { case song, playlist }
  @TaskLocal static var current: SavedReadHold?
  let gate = AppModel.LeaseGate()
  private(set) var route: Route?
  private(set) var taskCancelled = false
  private(set) var storeCancelled = false
  private(set) var verified = false

  static func run<Value: Sendable>(_ route: Route, _ read: @MainActor () async throws -> Value) async throws -> Value {
    guard let hold = current else { return try await read() }
    hold.route = route
    await hold.gate.wait()
    hold.taskCancelled = Task.isCancelled
    do {
      let result = try await read()
      hold.verified = true
      return result
    } catch MusicError.cancelled {
      hold.storeCancelled = true
      throw MusicError.cancelled
    }
  }
}
@MainActor struct SavedPlaylistFixture {
  let model: AppModel
  let snapshot: DownloadedPlaylistSnapshot
  let context: AppModel.DownloadsContext
  // INSERT savedControls
}
@main @MainActor enum QueueLifetime {
  // INSERT silence
}
