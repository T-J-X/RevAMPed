// Linux source fixture. The assembler inserts the actual queue methods at
// these markers. The native controller, view state, and output are *not*
// simulated audio devices. Any attempt to access Plex fails the run.
import Foundation
import PlexKit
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
  func loadCurrent(autoplay: Bool, position: Double = 0) async {
    playhead.elapsed = position
    isPlaying = autoplay && currentEntryID != nil
    wantsPlayback = isPlaying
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
  enum Stage { case servers, libraries, songs, playlists }
  struct Page {
    let items: [Track]
    let nextOffset: Int?
  }
  var discovered = [PlexServer]()
  var sections = [MusicLibrary]()
  var songs = [Track]()
  var lists = [MusicPlaylist]()
  var pageStarts = [Int]()
  var queriedServers = [PlexServer]()
  var next: Int?
  var fault: Stage?
  var suspend: (@MainActor () async -> Void)?
  func servers() async throws -> [PlexServer] {
    if fault == .servers { throw PlexError.serverAccessRejected }
    return discovered
  }
  func libraries(server: PlexServer) async throws -> [MusicLibrary] {
    queriedServers.append(server)
    if fault == .libraries { throw PlexError.incompatibleResponse }
    return sections
  }
  func tracks(server: PlexServer, library: MusicLibrary, start: Int, count: Int) async throws
    -> Page
  {
    pageStarts.append(start)
    let result = Page(items: songs, nextOffset: next)
    if let suspend { await suspend() }
    if fault == .songs { throw PlexError.paginationChanged }
    return result
  }
  func playlists(server: PlexServer, library: MusicLibrary) async throws -> [MusicPlaylist] {
    if fault == .playlists { throw PlexError.incompatibleResponse }
    return lists
  }
  var attempts = 0
  func mediaRequest(track: Track, download: Bool) async throws -> AuthorizedRequest {
    attempts += 1
    throw CancellationError()
  }
}
@MainActor
final class IntegrationBridge {
  static let shared = IntegrationBridge()
  func notifyLibraryChanged() {}
}

@MainActor
final class AppModel {
  struct DeviceScope {
    var librarySessionID = UUID()
    var libraryID: DeviceLibraryID?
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
  var refreshedIDs = Set<MediaID>()
  var status: String?
  func reloadOffline() async {}
  func refreshDeviceCatalog(_ id: DeviceLibraryID, context: UUID) async {}
  var deviceCollection = DeviceScope()
  var collection = LibraryScope()
  var storageWork: Task<Void, Never>?
  func retireDownloadLifetime(hidePresentation: Bool) {}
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
  var hasMoreTracks = false
  var nextOffset: Int?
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
  struct Retained { var byRecording: [MediaID: OfflineTrack] }
  var downloadsSnapshot: Retained?
  var storedFavouritesContext: FavouritesContext?
  private var pendingQueueWrites:
    [QueueSaveDestination: (operation: UUID, snapshot: QueueSnapshot)] = [:]
  private var personalQueue: PersonalQueue?
  let personalPlaylists = PersonalPlaylists()
  func observePendingPlayback() {}
  func prepareAudioSession() -> Bool {
    prepareHook?()
    return allowAudio
  }
  private func recoverLockedHomeProfile(_ error: any Error, context: PlexProfileContext) -> Bool {
    false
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

  func restoreSavedLegacy() async {
    guard let accountID else { return }
    let restoringEpoch = epoch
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
@main @MainActor enum QueueLifetime {
  // INSERT silence
}
