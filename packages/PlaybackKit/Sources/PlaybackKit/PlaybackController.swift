import AVFoundation
#if os(macOS)
import AVKit
#endif
import Foundation
import Observation
import RevAMPedDomain

/// High frequency progress observation is isolated from library and queue state.
@MainActor @Observable
public final class PlaybackPlayhead {
    public fileprivate(set) var elapsed: Double = 0
    public fileprivate(set) var duration: Double = 0
    public init() {}
}

/// One instance owns all transport commands and queue occurrences in an app process.
@MainActor @Observable
public final class PlaybackController {
    public private(set) var queue: [QueueEntry] = []
    public private(set) var currentEntryID: UUID?
    public private(set) var phase: PlaybackPhase = .idle
    public private(set) var error: String?
    public private(set) var sourceDescription = "No audio selected"
    public private(set) var outputDescription = "System output · format not verified"
    public private(set) var outputSampleRate: Double?
    public private(set) var history: [QueueEntry] = []
    public private(set) var canUndoQueue = false
    public var repeatMode: RepeatMode = .off { didSet { notify() } }
    public private(set) var isShuffled = false
    public private(set) var isPersonalQueue = false
    public private(set) var equalizerSettings = EqualizerSettings()
    public private(set) var equalizerStatus: EqualizerProcessingStatus?
    public private(set) var equalizerError: String?
    @ObservationIgnored private let spatialPreferences: UserDefaults?
    public private(set) var spatialAudioPreference: SpatialAudioPreference = .systemDefault
    private var installedSignalPath: PlaybackSignalPath?
    private var spatialState = SpatialPlaybackState()
    @ObservationIgnored private var itemSpatialDefault: AVAudioSpatializationFormats?
    public var spatialSourceSummary: String? { installedSignalPath?.sourceSummary }
    public var systemAudioProcessingReason: String? { installedSignalPath?.systemProcessingReason }
    private var canObserveRendering: Bool {
        guard phase == .playing, wantsPlayback, installedSignalPath != nil,
              !player.isMuted, player.volume > 0, player.timeControlStatus == .playing,
              player.currentItem?.status == .readyToPlay else { return false }
        return true
    }
    private var spatialObservation: SpatialPlaybackObservation? {
        spatialState.current(source: generation, route: lookaheadOutputGeneration, active: canObserveRendering)
    }
    public var spatialRenderingSummary: String? { spatialObservation?.renderingSummary }
    public var spatialTrackingSummary: String {
        SpatialPlaybackState.trackingSummary(spatialObservation, preference: spatialAudioPreference,
                                            binaural: installedSignalPath == .binaural)
    }

    /// Render callbacks do not retire lookahead or trigger an audio-session observer loop.
    public func updateSpatialObservation(_ value: SpatialPlaybackObservation?) {
        var next = spatialState
        next.publish(value, source: generation, route: lookaheadOutputGeneration, active: canObserveRendering)
        if next != spatialState { spatialState = next }
    }

    public func setSpatialAudioPreference(_ value: SpatialAudioPreference) {
        guard spatialAudioPreference != value else { return }
        spatialState = SpatialPlaybackState()
        spatialAudioPreference = value
        value.persist(to: spatialPreferences)
        if let item = player.currentItem, let path = installedSignalPath, let itemSpatialDefault {
            PlaybackSpatialItem.apply(value, path: path, to: item, systemFormats: itemSpatialDefault)
        }
    }
    public let equalizerProfiles = EqualizerProfiles()
    public let visualization = PlaybackVisualization()
    public private(set) var sleepTimerDescription: String?
    public private(set) var sleepTimer = PlaybackSleepTimer()
    public var isSleepTimerActive: Bool { sleepTimer.isActive }
    public let playhead = PlaybackPlayhead()
    /// Consumed only by the active app-local history coordinator. This never
    /// reports to a server or infers a listen from a completion notification.
    @ObservationIgnored public var listeningObserver: (@MainActor (ListeningObservation) -> Void)?
    /// Compare captured commands across suspension even when the visible
    /// order has changed and returned to the same sequence. A playing tick
    /// alone does not change this identity.
    public var queueRevisionID: UUID { model.revisionID }
    /// Read the choice before suspending acquisition. This is never part of
    /// the queue snapshot sent to persistence, display or remote control.
    public func selectedOriginalID(for entry: QueueEntry) -> UUID? { model.selectedOriginalID(for: entry) }
    public var currentEntry: QueueEntry? { queue.first { $0.id == currentEntryID } }
    public var currentTrack: Track? { currentEntry?.track }
    public var isPlaying: Bool { phase == .playing || phase == .buffering }
    /// A paused queue edit can prepare its successor without starting it.
    /// Controls must also allow Pause before a requested load has attached.
    public var playbackRequested: Bool { wantsPlayback }
    /// The last audible tick can precede the actual end by several frames.
    /// Retain it for display, but resume a completed occurrence at the start,
    /// including after Stop, restoration or Undo. A seek resets the cycle.
    private var recoveryPosition: Double {
        consumedCompletionCycle == completionCycle ? 0 : playhead.elapsed
    }
    public var snapshot: QueueSnapshot { .init(entries: queue, currentID: currentEntryID, position: recoveryPosition) }
    public var processingDescription: String {
        let eq = equalizerStatus?.isProcessing == true ? "10-band EQ applied" : (equalizerSettings.enabled ? "EQ requested · awaiting supported PCM" : "EQ bypassed")
        let overlap: String
        if let capture = currentLookaheadCapture(),
           TransitionPolicy.preservesAlbumOrder(from: capture.outgoing.track, to: capture.incoming.track) {
            overlap = "Album order preserved. Tracks play without a fade."
        } else {
            overlap = "Tracks play without a fade."
        }
        let processing = systemAudioProcessingReason ?? equalizerError ?? "\(eq)."
        return "\(processing) Native decoding with system output conversion. \(overlap) There may be a gap between tracks."
    }

    /// No request, seek or source resolution. The UI invalidates results on
    /// retirement, navigation, account changes and route changes.
    public var upcomingInspectionID: UUID? {
        guard let capture = currentLookaheadCapture() else { return nil }
        return transitionCoordinator.preparedWindow(for: capture)?.receipt
    }

    public func inspectUpcomingAudio(id: UUID) async -> UpcomingAudioInspection? {
        guard let capture = currentLookaheadCapture() else { return nil }
        return await transitionCoordinator.inspectUpcomingAudio(id: id, capture: capture) { [weak self] in
            self?.currentLookaheadCapture()
        }
    }
    @ObservationIgnored private let player = AVPlayer()
    // Observe structural changes even if the same occurrence IDs are
    // restored. Periodic progress is kept on the separate playhead.
    private var model = PlaybackQueue()
    @ObservationIgnored private var resolver: PlaybackSourceResolver?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private let networkReceiverAuthorityID = UUID()
    @ObservationIgnored private var networkReceiverEpoch: UInt64 = 0
    @ObservationIgnored private var networkReceiverSequence: UInt64 = 0
    @ObservationIgnored private var receiverSourceRegistrationID = UUID()
    @ObservationIgnored private var receiverPublishedQueueRevision: UUID?
    @ObservationIgnored private lazy var receiverProducer = NetworkReceiverProducer(
        authorityID: networkReceiverAuthorityID,
        canonical: { [unowned self] in receiverCanonicalState },
        issueCommand: { [unowned self] in
            guard networkReceiverSequence < UInt64.max - 1 else { throw NetworkReceiverProducerIssue.clockExhausted }
            networkReceiverSequence += 1
            return .init(sequence: networkReceiverSequence, operationID: UUID())
        })
    private var wantsPlayback = false
    #if os(macOS)
    /// Observable lifetime snapshots, derived only from this controller's receipt ledger.
    public private(set) var systemAirPlayPickerPresentationState: SystemAirPlayPickerPresentationState = .idle
    public private(set) var systemAirPlayAudioDestinationUnverified = false
    @ObservationIgnored private var macOutputContext: OutputRoutingContext?
    @ObservationIgnored private var macOutputRouteGeneration = UUID()
    @ObservationIgnored private var macOutputRouteAvailable = true
    @ObservationIgnored private var macAirPlaySourceActive = false
    @ObservationIgnored private lazy var systemAirPlayLedger = SystemAirPlayPickerLedger { [weak self] object, attach in
        guard let self, let picker = object as? AVRoutePickerView else { return }
        if attach { picker.player = self.player }
        else if picker.player === self.player { picker.player = nil }
    }
    #endif
    @ObservationIgnored private var completionCycle = UUID()
    @ObservationIgnored private var consumedCompletionCycle: UUID?
    @ObservationIgnored private var pendingSeekCycle: UUID?
    @ObservationIgnored private var seekCompleted = false
    @ObservationIgnored private var pendingEndCompletion: CompletionTicket?
    @ObservationIgnored private var loader: AuthorizedMediaLoader?
    @ObservationIgnored private var sourceLifetime = PlaybackSourceLifecycle()
    @ObservationIgnored private let preparedAssetFactory: PreparedPlaybackAssetFactory
    @ObservationIgnored private let transitionCoordinator: PlaybackTransitionCoordinator
    @ObservationIgnored private var preparedCurrentAsset: (receipt: UUID, asset: PreparedPlaybackAsset)?
    @ObservationIgnored private var lookaheadOutputGeneration = UUID()
    @ObservationIgnored private var periodicObserver: Any?
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var failureObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?
    @ObservationIgnored private var stateObservers: [UUID: @MainActor () -> Void] = [:]
    @ObservationIgnored private var lastPublishedElapsed: Double = 0
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var equalizerTap: EqualizerTap?
    @ObservationIgnored private var preparationTask: Task<Void, Never>?
    @ObservationIgnored private var preparingGeneration: UUID?
    // Resume waits for the latest seek after attachment, pause or EOF.
    // A live seek can keep playing until the listener explicitly pauses.
    @ObservationIgnored private var positioningGeneration: UUID?
    @ObservationIgnored private var legacyVisualizationRequested = false
    @ObservationIgnored private var visualizationRequesters: Set<UUID> = []
    @ObservationIgnored private var visualizationTask: Task<Void, Never>?

    /// Hosts supply their existing preferences domain, including isolated study
    /// and test suites. Standalone controllers keep the preference in memory.
    public init(spatialPreferences: UserDefaults? = nil) {
        self.spatialPreferences = spatialPreferences
        let factory = PreparedPlaybackAssetFactory()
        preparedAssetFactory = factory
        transitionCoordinator = PlaybackTransitionCoordinator(factory: factory)
        spatialAudioPreference = .load(from: spatialPreferences)
        equalizerProfiles.applySettings = { [weak self] in self?.applyEqualizerSettings($0) }
        // Apple requires this setting for assets supplied by a resource-loader delegate.
        player.automaticallyWaitsToMinimizeStalling = false
        periodicObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            let elapsed = time.seconds
            // The callback queue is explicitly the main queue.
            MainActor.assumeIsolated { self?.tick(elapsed: elapsed) }
        }
    }
    isolated deinit {
        if let periodicObserver { player.removeTimeObserver(periodicObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
        statusObserver?.invalidate()
        sleepTask?.cancel(); preparationTask?.cancel(); visualizationTask?.cancel(); loader?.cancel()
        sourceLifetime.retireCurrent()
        transitionCoordinator.retireIncoming()
    }
    public func addStateObserver(_ observer: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID(); stateObservers[id] = observer; return id
    }
    public func removeStateObserver(_ id: UUID) { stateObservers.removeValue(forKey: id) }
    public func play(tracks: [Track], startingAt: MediaID? = nil, resolver: @escaping @Sendable (Track) async throws -> PlaybackSource) async {
        guard !model.isRevisionExhausted else { return }
        preparationTask?.cancel(); preparationTask = nil
        guard replaceSourceResolver(.legacyTrack(resolver)) else { return }
        model.setPosition(recoveryPosition)
        model.replace(tracks: tracks, startingAt: startingAt)
        reconcileSleepTimer(replacing: true)
        guard publishQueue() else { return }
        await loadCurrent(autoplay: true)
    }
    /// The index identifies the selected occurrence even when the input contains duplicates.
    public func play(tracks: [Track], startingAtIndex: Int, resolver: @escaping @Sendable (Track) async throws -> PlaybackSource) async {
        guard tracks.indices.contains(startingAtIndex), !model.isRevisionExhausted else { return }
        preparationTask?.cancel(); preparationTask = nil
        guard replaceSourceResolver(.legacyTrack(resolver)) else { return }
        model.setPosition(recoveryPosition)
        let entries = tracks.map { QueueEntry(track: $0) }
        model.replace(entries: entries, startingAt: entries[startingAtIndex].id)
        reconcileSleepTimer(replacing: true)
        guard publishQueue() else { return }; await loadCurrent(autoplay: true)
    }
    /// Play exact occurrences and source policies through the existing entry-aware source owner.
    public func play(entries: [QueueEntry], startingAt: UUID? = nil,
                     entryResolver: @escaping PlaybackQueueEntrySourceResolver) async {
        guard !Task.isCancelled, !model.isRevisionExhausted, entries.allSatisfy({ $0.listeningReference == nil }),
              PlaybackQueue.acceptsReplacement(entries, startingAt: startingAt) else { return }
        preparationTask?.cancel(); preparationTask = nil
        guard replaceSourceResolver(.queueEntry(entryResolver)) else { return }
        model.setPosition(recoveryPosition)
        model.replace(entries: entries, startingAt: startingAt)
        reconcileSleepTimer(replacing: true)
        guard publishQueue() else { return }; await loadCurrent(autoplay: true)
    }
    /// An index selects an exact caller-supplied occurrence, including duplicate songs.
    public func play(entries: [QueueEntry], startingAtIndex: Int,
                     entryResolver: @escaping PlaybackQueueEntrySourceResolver) async {
        guard entries.indices.contains(startingAtIndex) else { return }
        await play(entries: entries, startingAt: entries[startingAtIndex].id, entryResolver: entryResolver)
    }
    /// Play exact occurrences using independent managed references. Every resolver
    /// invocation must acquire a fresh handle; the single controller owns retirement.
    public func play(entries: [QueueEntry], startingAt: UUID? = nil,
                     selectedOriginals: [UUID: UUID] = [:],
                     acquisitionResolver: @escaping PlaybackQueueEntryAcquisitionResolver) async {
        guard !Task.isCancelled, !model.isRevisionExhausted,
              PlaybackQueue.acceptsReplacement(entries, startingAt: startingAt, selectedOriginals: selectedOriginals) else { return }
        preparationTask?.cancel(); preparationTask = nil
        guard replaceSourceResolver(.acquisition(acquisitionResolver)) else { return }
        model.setPosition(recoveryPosition)
        model.replace(entries: entries, startingAt: startingAt, selectedOriginals: selectedOriginals)
        reconcileSleepTimer(replacing: true)
        guard publishQueue() else { return }; await loadCurrent(autoplay: true)
    }
    /// Selects the exact caller-supplied occurrence, including repeated recordings.
    public func play(entries: [QueueEntry], startingAtIndex: Int,
                     selectedOriginals: [UUID: UUID] = [:],
                     acquisitionResolver: @escaping PlaybackQueueEntryAcquisitionResolver) async {
        guard entries.indices.contains(startingAtIndex) else { return }
        await play(entries: entries, startingAt: entries[startingAtIndex].id,
                   selectedOriginals: selectedOriginals, acquisitionResolver: acquisitionResolver)
    }
    /// Restoring metadata never starts playback or resolves a remote URL. Downloaded-only
    /// occurrences fail before invoking this legacy automatic resolver if subsequently played.
    public func restore(_ snapshot: QueueSnapshot, resolver: @escaping @Sendable (Track) async throws -> PlaybackSource) {
        restore(snapshot, sourceResolver: .legacyTrack(resolver))
    }
    /// Restore exact saved occurrence policies without resolving media or implying autoplay.
    public func restore(entries snapshot: QueueSnapshot, entryResolver: @escaping PlaybackQueueEntrySourceResolver) {
        guard !Task.isCancelled else { return }
        restore(snapshot, sourceResolver: .queueEntry(entryResolver))
    }
    /// Restore managed resolver registration without acquiring bytes or autoplay.
    public func restore(entries snapshot: QueueSnapshot, acquisitionResolver: @escaping PlaybackQueueEntryAcquisitionResolver) {
        guard !Task.isCancelled else { return }
        restore(snapshot, sourceResolver: .acquisition(acquisitionResolver))
    }
    private func restore(_ snapshot: QueueSnapshot, sourceResolver: PlaybackSourceResolver) {
        guard snapshot.entries.allSatisfy({ $0.listeningReference == nil }), model.restore(snapshot) else { return }
        finishRestoring(sourceResolver: sourceResolver)
    }

    public func listeningSession(owner: ListeningCollectionOwner) throws -> ListeningSession {
        try model.listeningSession(owner: owner, position: recoveryPosition, repeatMode: repeatMode)
    }

    /// This never fetches or starts media. Use a freshly verified Store selection
    /// and the sole managed resolver, then request playback explicitly.
    public func restoreListening(_ session: ListeningSession, tracks: [Track],
                                 acquisitionResolver: @escaping PlaybackQueueEntryAcquisitionResolver) {
        guard !Task.isCancelled, let mode = RepeatMode(rawValue: session.repeatMode.rawValue),
              model.restore(listening: session, tracks: tracks) else { return }
        finishRestoring(sourceResolver: .acquisition(acquisitionResolver), restoredRepeat: mode)
    }

    private func finishRestoring(sourceResolver: PlaybackSourceResolver, restoredRepeat: RepeatMode? = nil) {
        reconcileSleepTimer(replacing: true)
        let detached = stopTransport()
        guard receiverStateIsUnchanged(detached), replaceSourceResolver(sourceResolver) else { return }
        guard publishQueue() else { return }
        playhead.elapsed = model.snapshot.position
        playhead.duration = PlaybackPositionClock.secondsOrZero(currentTrack?.duration)
        phase = currentTrack == nil ? .idle : .paused
        sourceDescription = "Queue restored · source resolves when played"
        if let restoredRepeat { repeatMode = restoredRepeat }
        else { notify() }
    }
    public func pause() {
        transitionCoordinator.retireIncoming()
        // A seek issued while playing can still be pending when Pause arrives.
        // A later Play must not restart at the previous sample.
        if pendingSeekCycle == completionCycle, player.currentItem != nil, phase != .failed {
            positioningGeneration = generation
        }
        wantsPlayback = false
        player.pause()
        if currentTrack != nil, phase != .failed { phase = .paused }
        listeningObserver?(.interrupted)
        notify()
    }
    public func resume() {
        guard !model.isRevisionExhausted else { return }
        guard !receiverProducer.blocksLocalPlayback else {
            error = "External receiver ownership must be reconciled before local playback."
            notify(); return
        }
        #if os(macOS)
        guard macOutputRouteAvailable else { return }
        #endif
        guard currentTrack != nil else { return }
        // Terminal/sleep EOF may keep the attached item. An explicit replay rearms
        // completion and starts at zero rather than trying to play an ended item.
        let replayFromStart = phase == .ended || consumedCompletionCycle == completionCycle
        if let item = player.currentItem, phase == .failed || item.status == .failed {
            // Invalidate both failure observers before scheduling this retry.
            // A delayed notification for the old item must not cancel Play.
            let detached = stopTransport()
            guard receiverStateIsUnchanged(detached), !receiverProducer.blocksLocalPlayback else { return }
        }
        if replayFromStart { seek(to: 0) }
        transitionCoordinator.permitNewAttempt()
        wantsPlayback = true
        // A paused edit or an interruption can leave the current source
        // resolving. That one load will honor the updated intent itself.
        if preparingGeneration == generation || positioningGeneration == generation, phase != .failed {
            phase = .preparing
            notify()
            return
        }
        if player.currentItem == nil || phase == .failed {
            preparationTask?.cancel()
            let expected = generation
            preparationTask = Task { [weak self] in
                guard !Task.isCancelled, let self, generation == expected, wantsPlayback,
                      preparingGeneration != expected || phase == .failed,
                      player.currentItem == nil || phase == .failed else { return }
                await loadCurrent(autoplay: true, position: playhead.elapsed)
            }
        } else {
            player.play(); phase = .buffering; notify()
        }
    }
    public func toggle() { playbackRequested ? pause() : resume() }
    public func next() async {
        guard let id = model.following(repeatMode: repeatMode) else { pause(); return }
        await select(id)
    }
    public func previous() async {
        if playhead.elapsed > 3 { seek(to: 0); return }
        guard let id = model.preceding() else { return }
        await select(id)
    }
    public func select(_ id: UUID) async {
        guard !model.isRevisionExhausted, queue.contains(where: { $0.id == id }) else { return }
        preparationTask?.cancel(); preparationTask = nil
        model.select(id); guard publishQueue() else { return }; await loadCurrent(autoplay: true)
    }
    public func seek(to time: Double) {
        guard !receiverProducer.blocksLocalPlayback, time.isFinite, currentTrack != nil else { return }
        let clamped = max(0, min(time, playhead.duration > 0 ? playhead.duration : time))
        guard let target = Self.seekTarget(clamped) else { return }
        #if os(macOS)
        if !macOutputRouteAvailable {
            // The paused item still belongs to the lost route. Its completion
            // cannot authorize playback on the next one. Retire it now and
            // let explicit Play resolve the selected occurrence at this time.
            let detached = stopTransport()
            guard receiverStateIsUnchanged(detached) else { return }
            pauseWithoutOutput(at: clamped)
            return
        }
        #endif
        listeningObserver?(.interrupted)
        let completion: (@MainActor @Sendable (Bool) async -> Void)?
        if player.currentItem != nil, phase != .failed {
            // A paused item needs the same start guard as a rewind at EOF.
            // Arm it before the new seek resets the previous completion ticket.
            if !wantsPlayback || consumedCompletionCycle == completionCycle {
                positioningGeneration = generation
            }
            completion = beginSeekCompletion()
        } else {
            resetCompletionCycle()
            completion = nil
        }
        if phase == .ended { phase = .paused }
        playhead.elapsed = clamped; model.setPosition(clamped)
        if let completion {
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { finished in
                Task { @MainActor in await completion(finished) }
            }
        }
        notify()
    }
    /// One clock for scrub and resume. A 600 Hz target can round a
    /// valid position past the last frame of a short item.
    static func seekTarget(_ seconds: Double) -> CMTime? {
        guard let ticks = PlaybackPositionClock.ticks(seconds) else { return nil }
        return CMTime(value: ticks, timescale: PlaybackPositionClock.scale)
    }
    #if os(macOS)
    /// Publish the requested position only after the previous item is detached.
    /// The public snapshot and the next Play both read this playhead.
    private func pauseWithoutOutput(at position: Double) {
        let empty = model.current == nil
        model.setPosition(empty ? 0 : position)
        playhead.elapsed = model.snapshot.position
        phase = empty ? .idle : .paused
        sourceDescription = empty ? "No audio selected" : "No audio delivered"
        error = empty ? nil : "Your chosen output is unavailable. Reconnect it or choose another output, then play."
        notify()
    }
    #endif
    /// Stops audio but keeps the queue and its recoverable position.
    public func stop() {
        // Detaching erases the completion cycle. Preserve the intended replay
        // position first, without seeking an item that is about to be removed.
        if consumedCompletionCycle == completionCycle {
            model.setPosition(0)
            playhead.elapsed = 0
        }
        let detached = stopTransport()
        guard receiverStateIsUnchanged(detached) else { return }
        phase = .idle; notify()
    }
    /// Account transitions clear all account-scoped playback metadata.
    public func clear() {
        listeningObserver?(.finished)
        #if os(macOS)
        macAirPlaySourceActive = false
        systemAirPlayLedger.retireSource()
        publishSystemAirPlayState()
        #endif
        legacyVisualizationRequested = false
        visualizationRequesters.removeAll()
        synchronizeVisualization()
        setSleepTimer()
        stopTransport(); replaceSourceResolver(nil); receiverProducer.retireReceiver()
        // Privacy clearing does not depend on queue-clock or receiver admission success.
        resolver = nil
        model.clear(); publishQueue()
        history = []; error = nil; phase = .idle
        playhead.elapsed = 0; playhead.duration = 0; sourceDescription = "No audio selected"
        notify()
    }
    public func append(_ tracks: [Track], playNext: Bool = false) {
        model.setPosition(recoveryPosition); model.append(tracks, next: playNext); guard publishQueue() else { return }; notify()
    }
    /// Append exact mixed-policy occurrences; empty/colliding edits do not alter the queue.
    @discardableResult
    public func append(entries: [QueueEntry], playNext: Bool = false, selectedOriginals: [UUID: UUID] = [:]) -> Bool {
        guard !Task.isCancelled, !model.isRevisionExhausted,
              model.acceptsAddition(entries, selectedOriginals: selectedOriginals) else { return false }
        model.setPosition(recoveryPosition)
        model.append(entries: entries, next: playNext, selectedOriginals: selectedOriginals)
        guard publishQueue() else { return false }; notify()
        return true
    }
    public func remove(_ entryID: UUID) async {
        await remove(Set([entryID]))
    }
    /// Removes a selection with one undo record and publishes only the final queue.
    /// Unselected playback continues unchanged; a removed current occurrence continues once.
    public func remove(_ entryIDs: Set<UUID>) async {
        guard !Task.isCancelled, !model.isRevisionExhausted, queue.contains(where: { entryIDs.contains($0.id) }) else { return }
        let wasCurrent = currentEntryID.map(entryIDs.contains) ?? false
        let resumeAfterRemoval = wantsPlayback
        model.setPosition(recoveryPosition); model.remove(entryIDs)
        guard publishQueue() else { return }
        if wasCurrent {
            preparationTask?.cancel(); preparationTask = nil
            playhead.elapsed = model.snapshot.position
            playhead.duration = PlaybackPositionClock.secondsOrZero(currentTrack?.duration)
            if currentEntryID == nil { error = nil; sourceDescription = "No audio selected" }
            await loadCurrent(autoplay: resumeAfterRemoval, position: model.snapshot.position)
        } else { notify() }
    }
    public func move(_ entryID: UUID, before destination: UUID?) {
        model.setPosition(recoveryPosition); model.move(entryID, before: destination); guard publishQueue() else { return }; notify()
    }
    public func setShuffled(_ enabled: Bool) {
        model.setPosition(recoveryPosition); model.setShuffled(enabled); guard publishQueue() else { return }; notify()
    }
    public func undoQueue() async {
        guard model.canUndo, !model.isRevisionExhausted else { return }
        let keepPlaying = wantsPlayback
        model.setPosition(recoveryPosition)
        let retireCurrentSource = model.undoRequiringSourceRetirement()
        guard publishQueue() else { return }
        if retireCurrentSource {
            preparationTask?.cancel(); preparationTask = nil
            await loadCurrent(autoplay: keepPlaying, position: model.snapshot.position)
        } else { notify() }
    }
    public func updateOutput(description: String, sampleRate: Double?, identity: EqualizerOutputIdentity? = nil) {
        transitionCoordinator.retireIncoming()
        lookaheadOutputGeneration = UUID()
        spatialState = SpatialPlaybackState()
        #if os(macOS)
        if systemAirPlayLedger.audioDestinationUnverified {
            outputDescription = "System audio destination unverified after native picker use"
            outputSampleRate = nil
            equalizerProfiles.updateOutput(.systemDefault)
            notify()
            return
        }
        #endif
        outputDescription = description
        outputSampleRate = sampleRate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        if let identity { equalizerProfiles.updateOutput(identity) }
        notify()
    }
    public func updateEqualizer(_ settings: EqualizerSettings) {
        equalizerProfiles.edit(settings)
    }
    private func applyEqualizerSettings(_ settings: EqualizerSettings) {
        guard equalizerSettings != settings.normalized else { return }
        equalizerSettings = settings.normalized
        equalizerTap?.update(settings: equalizerSettings)
        notify()
    }
    /// Controls the compatibility request without changing requests held by identified surfaces.
    /// Metering stays off while paused/buffering and never exports PCM or invents spectrum data.
    public func setVisualizationEnabled(_ enabled: Bool) {
        legacyVisualizationRequested = enabled
        synchronizeVisualization()
    }
    /// Sets one surface's request; each surface must release its stable ID on disappearance,
    /// backgrounding or energy-policy restriction. Other surfaces' requests remain enabled.
    public func setVisualizationEnabled(_ enabled: Bool, requester: UUID) {
        if enabled { visualizationRequesters.insert(requester) }
        else { visualizationRequesters.remove(requester) }
        synchronizeVisualization()
    }
    var isVisualizationRequested: Bool {
        legacyVisualizationRequested || !visualizationRequesters.isEmpty
    }
    private func synchronizeVisualization() {
        guard isVisualizationRequested, phase == .playing, let equalizerTap, let currentEntryID else {
            visualizationTask?.cancel(); visualizationTask = nil
            equalizerTap?.setVisualizationEnabled(false)
            visualization.clear()
            return
        }
        equalizerTap.setVisualizationEnabled(true)
        guard visualizationTask == nil else { return }
        let expectedGeneration = generation
        let session = visualization.beginSession(playbackGenerationID: expectedGeneration, occurrenceID: currentEntryID)
        visualizationTask = Task { [weak self] in
            while !Task.isCancelled {
                guard self?.publishVisualizationSnapshot(generation: expectedGeneration, occurrenceID: currentEntryID,
                                                        tap: equalizerTap, session: session) == true else { return }
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
        }
    }
    private func publishVisualizationSnapshot(generation expectedGeneration: UUID, occurrenceID: UUID,
                                              tap: EqualizerTap, session: PlaybackVisualizationSession) -> Bool {
        guard !Task.isCancelled, isVisualizationRequested, phase == .playing,
              generation == expectedGeneration, currentEntryID == occurrenceID, equalizerTap === tap else { return false }
        return visualization.publish(block: tap.visualizationBlock, for: session)
    }
    @discardableResult
    public func setSleepTimer(seconds: Double? = nil, endOfTrack: Bool = false, endOfAlbum: Bool = false,
                              expectedRevision: UUID? = nil) -> Bool {
        var timer = sleepTimer
        guard timer.configure(queue: model, seconds: seconds, endOfTrack: endOfTrack,
                              endOfAlbum: endOfAlbum, expectedRevision: expectedRevision) else { return false }
        transitionCoordinator.retireIncoming()
        transitionCoordinator.permitNewAttempt()
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimer = timer
        switch timer.mode {
        case .off: sleepTimerDescription = nil
        case .endOfTrack: sleepTimerDescription = "At end of track"
        case .endOfAlbum: sleepTimerDescription = "At end of album"
        case .duration:
            if let deadline = timer.deadline {
                let wallDeadline = Date().addingTimeInterval(timer.remainingSeconds() ?? 0)
                sleepTimerDescription = "Stops at \(wallDeadline.formatted(date: .omitted, time: .shortened))"
                let revision = timer.revision
                sleepTask = Task { [weak self] in
                    do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                    guard let self, !Task.isCancelled, self.sleepTimer.revision == revision else { return }
                    self.pause()
                    self.setSleepTimer(expectedRevision: revision)
                }
            }
        }
        notify()
        return true
    }

    private func reconcileSleepTimer(replacing: Bool = false) {
        guard sleepTimer.mode == .endOfTrack || sleepTimer.mode == .endOfAlbum else { return }
        var adjusted = sleepTimer
        adjusted.reconcile(model, replacing: replacing)
        guard adjusted.revision != sleepTimer.revision else { return }
        sleepTimer = adjusted
        if !adjusted.isActive { sleepTimerDescription = nil }
    }

    private func loadCurrent(autoplay: Bool, position: Double = 0,
                             promotion: PlaybackTransitionCoordinator.Promotion? = nil,
                             promotedRevision: UUID? = nil) async {
        var adoptedPromotion = false
        defer { if let promotion, !adoptedPromotion { transitionCoordinator.discard(promotion) } }
        if let promotion {
            guard transitionCoordinator.canAdopt(promotion), model.revisionID == promotedRevision,
                  generation == promotion.capture.generation,
                  receiverSourceRegistrationID == promotion.capture.registrationID,
                  completionCycle == promotion.capture.completionCycle,
                  lookaheadOutputGeneration == promotion.capture.outputGeneration,
                  model.current == promotion.capture.incoming, repeatMode == promotion.capture.repeatMode else { return }
            #if os(macOS)
            guard macOutputRouteGeneration == promotion.capture.routeGeneration,
                  macOutputContext?.epoch == promotion.capture.routeContext else { return }
            #else
            guard lookaheadOutputGeneration == promotion.capture.routeGeneration else { return }
            #endif
        }
        guard !model.isRevisionExhausted else {
            wantsPlayback = false; player.pause()
            phase = currentTrack == nil ? .idle : .paused
            error = "The queue revision limit was reached. Restart the app before playing."
            notify(); return
        }
        guard !receiverProducer.blocksLocalPlayback else {
            phase = currentTrack == nil ? .idle : .paused
            error = "External receiver ownership must be reconciled before local playback."
            notify(); return
        }
        let detached = stopTransport(cancelPreparation: false, keeping: promotion)
        guard receiverStateIsUnchanged(detached) else { return }
        #if os(macOS)
        guard macOutputRouteAvailable else {
            // Selection starts at zero. Undo can restore a saved position.
            playhead.duration = PlaybackPositionClock.secondsOrZero(model.current?.track.duration)
            pauseWithoutOutput(at: position)
            return
        }
        let expectedOutputGeneration = macOutputRouteGeneration
        #endif
        guard let entry = model.current, let resolver else { phase = .idle; notify(); return }
        if let promotion {
            guard transitionCoordinator.adopt(promotion, retiring: sourceLifetime) else { return }
            sourceLifetime = promotion.lifetime
            adoptedPromotion = true
        }
        let track = entry.track
        wantsPlayback = autoplay
        let expectedGeneration = generation
        preparingGeneration = expectedGeneration
        defer {
            if preparingGeneration == expectedGeneration { preparingGeneration = nil }
        }
        let sourceTicket = PlaybackSourceResolutionTicket(generation: expectedGeneration, entry: entry)
        playhead.duration = PlaybackPositionClock.secondsOrZero(track.duration)
        guard PlaybackPositionClock.ticks(position) != nil else {
            playhead.elapsed = 0
            model.setPosition(0)
            wantsPlayback = false
            phase = .failed
            sourceDescription = "No audio delivered"
            error = PlaybackSourceResolutionError.invalidPlaybackPosition.localizedDescription
            notify()
            return
        }
        phase = .preparing; error = nil; sourceDescription = "Preparing audio"
        playhead.elapsed = position; notify()
        var installedClaim: PlaybackSourceClaim?
        do {
            let claim: PlaybackSourceClaim
            let prepared: (asset: AVURLAsset, description: String)
            if let promotion {
                claim = promotion.claim
                prepared = (promotion.asset.asset, promotion.asset.description)
                preparedCurrentAsset = (claim.receipt, promotion.asset)
            } else {
                let acquired = try await sourceLifetime.prepare(ticket: sourceTicket, using: resolver, currentTicket: { [weak self] in
                    guard let self, let current = self.model.current else { return nil }
                    return PlaybackSourceResolutionTicket(generation: self.generation, entry: current)
                }) { claim in
                    try Task.checkCancellation()
                    guard sourceTicket.isCurrent(generation: generation, entry: model.current) else { throw CancellationError() }
                    #if os(macOS)
                    guard macOutputRouteAvailable, macOutputRouteGeneration == expectedOutputGeneration else { throw CancellationError() }
                    #endif
                    if claim.acquisition.isManaged {
                        let prepared = try await preparedAssetFactory.prepare(claim: claim, isCurrent: { [weak self] in
                            guard let self, sourceTicket.isCurrent(generation: self.generation, entry: self.model.current) else { return false }
                            #if os(macOS)
                            return self.macOutputRouteAvailable && self.macOutputRouteGeneration == expectedOutputGeneration
                            #else
                            return true
                            #endif
                        })
                        preparedCurrentAsset = (claim.receipt, prepared)
                        return (asset: prepared.asset, description: prepared.description)
                    }
                    let asset: AVURLAsset
                    let description: String
                    switch claim.acquisition.source {
                    case .local(let url):
                        guard url.isFileURL else { throw MusicError.unsafeURL }
                        // Compatibility callers still own any external local reference.
                        asset = AVURLAsset(url: url)
                        description = "Local file · unmanaged reference · native decoder"
                    case .remote(let request):
                        let newLoader = try AuthorizedMediaLoader(authorization: request)
                        try claim.acquisition.register(newLoader, receipt: claim.receipt)
                        loader = newLoader
                        asset = newLoader.makeAsset()
                        description = "Direct authenticated stream · native decoder"
                    }
                    return (asset: asset, description: description)
                }
                claim = acquired.0; prepared = acquired.1
            }
            installedClaim = claim
            // The only asset is the one already retained by this occurrence. Selection,
            // route, lease and positioning may change during metadata loading.
            let path = try await PlaybackSpatialProbe.inspect(prepared.asset) {
                guard sourceTicket.isCurrent(generation: generation, entry: model.current),
                      sourceLifetime.active?.receipt == claim.receipt,
                      claim.acquisition.state == .consumed else { return false }
                #if os(macOS)
                return macOutputRouteAvailable && macOutputRouteGeneration == expectedOutputGeneration
                #else
                return true
                #endif
            }
            try Task.checkCancellation()
            guard sourceTicket.isCurrent(generation: generation, entry: model.current) else { throw CancellationError() }
            #if os(macOS)
            guard macOutputRouteAvailable, macOutputRouteGeneration == expectedOutputGeneration else { throw CancellationError() }
            #endif
            // A scrub during source resolution has no AVPlayerItem yet.
            // Honor the latest position before installing observers or playing.
            let requestedPosition = playhead.elapsed
            guard let requestedTime = Self.seekTarget(requestedPosition) else {
                playhead.elapsed = 0
                model.setPosition(0)
                throw PlaybackSourceResolutionError.invalidPlaybackPosition
            }
            sourceDescription = prepared.description
            let attachment = PlaybackSpatialItem(asset: prepared.asset, path: path,
                preference: spatialAudioPreference, settings: equalizerSettings)
            let item = attachment.item
            installedSignalPath = path
            itemSpatialDefault = attachment.systemFormats
            equalizerTap = attachment.tap
            equalizerError = attachment.tapFailed
                ? "Equalizer processing could not be attached to this representation." : nil
            item.preferredForwardBufferDuration = 8
            installObservers(item: item, generation: expectedGeneration)
            player.replaceCurrentItem(with: item)
            // This load owns resolution only. A later scrub can finish before
            // the original seek returns, and must then be free to resume.
            preparingGeneration = nil
            if requestedPosition > 0, let completeSeek = beginSeekCompletion() {
                positioningGeneration = expectedGeneration
                let finished = await player.seek(to: requestedTime, toleranceBefore: .zero, toleranceAfter: .zero)
                try Task.checkCancellation()
                await completeSeek(finished)
                return
            }
            guard sourceTicket.isCurrent(generation: generation, entry: model.current), player.currentItem === item else { return }
            #if os(macOS)
            guard macOutputRouteAvailable, macOutputRouteGeneration == expectedOutputGeneration else { return }
            #endif
            finishAttachment(positioned: true)
        } catch {
            if let installedClaim, sourceLifetime.active?.receipt == installedClaim.receipt {
                player.pause(); player.replaceCurrentItem(with: nil)
                retireItemProcessing()
                if preparedCurrentAsset?.receipt == installedClaim.receipt { preparedCurrentAsset = nil }
                sourceLifetime.retire(installedClaim)
                loader?.cancel(); loader = nil
            }
            if let preparedCurrentAsset,
               sourceLifetime.active?.receipt != preparedCurrentAsset.receipt
                || sourceLifetime.active?.acquisition.state != .consumed { self.preparedCurrentAsset = nil }
            guard sourceTicket.isCurrent(generation: generation, entry: model.current) else { return }
            #if os(macOS)
            guard macOutputRouteGeneration == expectedOutputGeneration else { return }
            #endif
            positioningGeneration = nil
            phase = .failed; wantsPlayback = false
            sourceDescription = "No audio delivered"
            self.error = (error as? MusicError)?.localizedDescription
                ?? (error as? PlaybackSourceResolutionError)?.localizedDescription
                ?? (error as? PlaybackSourceAcquisitionError)?.localizedDescription
                ?? "Audio could not be prepared. Retry this track or choose another representation."
            notify()
        }
    }
    private func finishAttachment(positioned: Bool) {
        guard let item = player.currentItem, phase != .failed, phase != .ended,
              consumedCompletionCycle != completionCycle else { return }
        guard positioned, item.status != .failed else {
            player.pause()
            wantsPlayback = false
            phase = .failed
            error = item.status == .failed
                ? "The native decoder could not play this representation. Your queue is preserved."
                : "Couldn’t resume at the requested position. Try again or choose another position."
            notify()
            return
        }
        if wantsPlayback { player.play(); phase = .buffering }
        else { phase = .paused }
        notify()
    }

    private func installObservers(item: AVPlayerItem, generation expected: UUID) {
        statusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let failed = item.status == .failed
            Task { @MainActor [weak self] in
                guard let self, self.generation == expected, failed else { return }
                self.wantsPlayback = false; self.phase = .failed
                self.error = "The native decoder could not play this representation. Your queue is preserved."
                self.notify()
            }
        }
        installEndObserver(item: item)
        failureObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == expected else { return }
                self.wantsPlayback = false; self.phase = .failed
                self.error = "Playback was interrupted by an audio or connection failure. Retry to continue."
                self.notify()
            }
        }
    }
    private struct CompletionTicket: Sendable {
        let generation: UUID
        let occurrence: UUID
        let cycle: UUID
        let item: ObjectIdentifier?
        let requiresSeekEndProof: Bool
        #if os(macOS)
        let routeGeneration: UUID
        #endif
    }
    /// Internal observation/delivery seam: fixtures capture the same native callback
    /// without installing media or changing the user's actual playback intent.
    func captureEndCompletion() -> (@MainActor @Sendable () async -> Void)? { captureEndObserverDelivery()?() }
    var isPlaybackRequested: Bool { wantsPlayback }

    /// Native installation and fixtures share this factory. The returned listener
    /// already owns its immutable ticket before notification delivery is queued.
    func captureEndObserverDelivery() -> (@MainActor @Sendable () -> (@MainActor @Sendable () async -> Void))? {
        makeEndObserverDelivery(item: player.currentItem.map(ObjectIdentifier.init))
    }
    private func makeEndObserverDelivery(item: ObjectIdentifier?) -> (@MainActor @Sendable () -> (@MainActor @Sendable () async -> Void))? {
        guard let ticket = completionTicket(item: item) else { return nil }
        return { [weak self] in { [weak self] in await self?.didEnd(ticket) } }
    }
    private func completionTicket(item: ObjectIdentifier?) -> CompletionTicket? {
        guard let entry = model.current else { return nil }
        #if os(macOS)
        return .init(generation: generation, occurrence: entry.id, cycle: completionCycle,
                     item: item, requiresSeekEndProof: pendingSeekCycle == completionCycle,
                     routeGeneration: macOutputRouteGeneration)
        #else
        return .init(generation: generation, occurrence: entry.id, cycle: completionCycle,
                     item: item, requiresSeekEndProof: pendingSeekCycle == completionCycle)
        #endif
    }
    private func installEndObserver(item: AVPlayerItem) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }; endObserver = nil
        guard let delivery = makeEndObserverDelivery(item: ObjectIdentifier(item)) else { return }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { _ in
            MainActor.assumeIsolated {
                let completion = delivery()
                Task { @MainActor in await completion() }
            }
        }
    }
    private func resetCompletionCycle(keeping promotion: PlaybackTransitionCoordinator.Promotion? = nil) {
        transitionCoordinator.retireIncoming(preserving: promotion)
        completionCycle = UUID(); consumedCompletionCycle = nil
        pendingSeekCycle = nil; seekCompleted = false; pendingEndCompletion = nil
    }
    /// Internal production seek-completion seam; no media, intent or position is
    /// supplied by fixtures. Native callers carry only a scalar ticket across queues.
    func beginSeekCompletion() -> (@MainActor @Sendable (Bool) async -> Void)? {
        resetCompletionCycle(); pendingSeekCycle = completionCycle
        let item = player.currentItem
        guard let ticket = completionTicket(item: item.map(ObjectIdentifier.init)) else { return nil }
        if let item { installEndObserver(item: item) }
        return { [weak self] finished in await self?.completeSeek(ticket, finished: finished) }
    }
    private func matchesCurrent(_ ticket: CompletionTicket) -> Bool {
        generation == ticket.generation && completionCycle == ticket.cycle
            && model.current?.id == ticket.occurrence
            && player.currentItem.map(ObjectIdentifier.init) == ticket.item
    }
    private func completeSeek(_ ticket: CompletionTicket, finished: Bool) async {
        guard !Task.isCancelled, matchesCurrent(ticket), pendingSeekCycle == ticket.cycle else { return }
        pendingSeekCycle = nil; seekCompleted = finished
        let deferred = pendingEndCompletion; pendingEndCompletion = nil
        if let item = player.currentItem { installEndObserver(item: item) }
        // Interrupted/unknown seeks cannot prove a pending event is a new EOF.
        // The freshly installed ready listener still accepts legitimate later EOF.
        if finished, phase != .failed, let deferred { await didEnd(deferred) }
        // An accepted scrub during playback needs no second Play. A rejected
        // one must stop the old audio before a tick can overwrite the target.
        // A deferred end, later scrub or replacement may have retired this item.
        guard !Task.isCancelled, matchesCurrent(ticket),
              !finished || positioningGeneration == ticket.generation else { return }
        #if os(macOS)
        guard macOutputRouteAvailable, ticket.routeGeneration == macOutputRouteGeneration else { return }
        #endif
        positioningGeneration = nil
        finishAttachment(positioned: finished)
    }
    static func provesNativeEnd(position: CMTime, duration: CMTime) -> Bool {
        position.seconds.isFinite && duration.seconds.isFinite && duration.seconds > 0
            && position.epoch == duration.epoch
            && CMTimeCompare(position, duration) >= 0
    }
    private func provesCurrentSeekEnd(_ ticket: CompletionTicket) -> Bool {
        guard seekCompleted, let item = player.currentItem, ObjectIdentifier(item) == ticket.item else { return false }
        return Self.provesNativeEnd(position: item.currentTime(), duration: item.duration)
    }
    private func didEnd(_ ticket: CompletionTicket) async {
        guard !receiverProducer.blocksLocalPlayback else { return }
        #if os(macOS)
        guard ticket.routeGeneration == macOutputRouteGeneration,
              macOutputContext == nil || macOutputRouteAvailable else { return }
        #endif
        guard !Task.isCancelled, phase != .failed, matchesCurrent(ticket),
              consumedCompletionCycle != ticket.cycle,
              let entry = model.current, entry.id == ticket.occurrence else { return }
        // A failure can reach the item before its status callback runs on the
        // main actor. It cannot finish this occurrence or consume its timer.
        guard player.currentItem?.status != .failed else { return }
        if pendingSeekCycle == ticket.cycle { pendingEndCompletion = ticket; return }
        guard !ticket.requiresSeekEndProof || provesCurrentSeekEnd(ticket) else { return }
        consumedCompletionCycle = ticket.cycle
        listeningObserver?(.finished)
        let continuePlayback = wantsPlayback
        // A repeated completion is a new history occurrence, even for repeat-one.
        history.append(entry.repeatedOccurrence()); if history.count > 100 { history.removeFirst() }
        let nextID: UUID
        switch sleepTimer.action(in: model, repeatMode: repeatMode) {
        case .sleep:
            // Quiesce playback and lookahead before disarming. A synchronous
            // observer may have already armed a new timer in response to pause.
            let revision = sleepTimer.revision
            pause()
            setSleepTimer(expectedRevision: revision)
            return
        case .finish:
            wantsPlayback = false; phase = .ended; notify(); return
        case .advance(let id):
            nextID = id
        }
        guard !model.isRevisionExhausted else { wantsPlayback = false; phase = .ended; notify(); return }
        let capture = currentLookaheadCapture()
        let prepared = capture.flatMap { transitionCoordinator.takeForPromotion(capture: $0, currentCapture: { currentLookaheadCapture() }) }
        model.select(nextID)
        guard publishQueue(keeping: prepared) else {
            if let prepared { transitionCoordinator.discard(prepared) }; return
        }
        await loadCurrent(autoplay: continuePlayback, promotion: prepared, promotedRevision: model.revisionID)
    }
    private func tick(elapsed: Double) {
        guard !receiverProducer.blocksLocalPlayback, let item = player.currentItem else { return }
        // A periodic callback can already be queued when an item or seek changes.
        // Consult the live item before attributing any of its movement.
        // Keep the recovery position intact while a failure callback waits.
        guard item.status != .failed else { return }
        let position = item.currentTime().seconds
        if let listeningObserver {
            if wantsPlayback, phase != .failed, phase != .preparing, phase != .ended,
               player.timeControlStatus == .playing, player.rate > 0, item.status == .readyToPlay,
               pendingSeekCycle == nil, abs(position - elapsed) <= 0.35,
               let entry = model.current, entry.id == currentEntryID {
                listeningObserver(.progress(occurrence: entry.id, recording: entry.track.id,
                                            position: position, duration: item.duration.seconds))
            } else {
                listeningObserver(.interrupted)
            }
        }
        equalizerStatus = equalizerTap?.status
        if pendingSeekCycle == nil, phase != .failed, position.isFinite {
            playhead.elapsed = PlaybackPositionClock.secondsOrZero(position)
        }
        if let duration = player.currentItem?.duration.seconds, duration > 0,
           PlaybackPositionClock.ticks(duration) != nil { playhead.duration = duration }
        if wantsPlayback, phase != .failed, phase != .preparing {
            let newPhase: PlaybackPhase = player.timeControlStatus == .playing ? .playing : .buffering
            if newPhase != phase { phase = newPhase; notify() }
        }
        if abs(playhead.elapsed - lastPublishedElapsed) >= 5 { lastPublishedElapsed = playhead.elapsed; notify() }
    }
    private struct ReceiverContinuationStamp {
        let source: NetworkReceiverCanonicalState
        let receiverEpoch: UInt64
        let producerMutationID: UUID
    }
    @discardableResult
    private func stopTransport(cancelPreparation: Bool = true,
                               keeping promotion: PlaybackTransitionCoordinator.Promotion? = nil) -> ReceiverContinuationStamp {
        transitionCoordinator.retireIncoming(preserving: promotion)
        visualizationTask?.cancel(); visualizationTask = nil
        equalizerTap?.setVisualizationEnabled(false); visualization.clear()
        if cancelPreparation { preparationTask?.cancel(); preparationTask = nil }
        generation = UUID(); wantsPlayback = false
        positioningGeneration = nil
        listeningObserver?(.interrupted)
        resetCompletionCycle(keeping: promotion)
        player.pause(); player.replaceCurrentItem(with: nil)
        preparedCurrentAsset = nil
        sourceLifetime.retireCurrent()
        statusObserver?.invalidate(); statusObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }; endObserver = nil
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }; failureObserver = nil
        loader?.cancel(); loader = nil
        retireItemProcessing()
        let source = receiverCanonicalState, epoch = networkReceiverEpoch
        let mutation = receiverProducer.retireSource()
        return ReceiverContinuationStamp(source: source, receiverEpoch: epoch, producerMutationID: mutation)
    }
    @discardableResult
    private func publishQueue(keeping promotion: PlaybackTransitionCoordinator.Promotion? = nil) -> Bool {
        let source = receiverCanonicalState, epoch = networkReceiverEpoch
        var mutation = receiverProducer.lifetimeMutationID
        if receiverPublishedQueueRevision != model.revisionID {
            transitionCoordinator.retireIncoming(preserving: promotion)
            mutation = receiverProducer.retireSource()
            let expected = ReceiverContinuationStamp(source: source, receiverEpoch: epoch, producerMutationID: mutation)
            guard receiverStateIsUnchanged(expected) else { return false }
            receiverPublishedQueueRevision = model.revisionID
        }
        let expected = ReceiverContinuationStamp(source: source, receiverEpoch: epoch, producerMutationID: mutation)
        reconcileSleepTimer()
        guard receiverStateIsUnchanged(expected) else { return false }
        queue = model.snapshot.entries
        guard receiverStateIsUnchanged(expected) else { return false }
        currentEntryID = model.snapshot.currentID
        guard receiverStateIsUnchanged(expected) else { return false }
        canUndoQueue = model.canUndo
        guard receiverStateIsUnchanged(expected) else { return false }
        isShuffled = model.isShuffled
        isPersonalQueue = model.isPersonalQueue
        return receiverStateIsUnchanged(expected)
    }
    private func retireItemProcessing() {
        equalizerTap = nil; equalizerStatus = nil; equalizerError = nil
        installedSignalPath = nil; itemSpatialDefault = nil
        spatialState = SpatialPlaybackState()
    }
    private func notify() {
        if phase != .playing, spatialState.observation != nil { spatialState = SpatialPlaybackState() }
        synchronizeLookahead()
        synchronizeVisualization()
        for observer in stateObservers.values { observer() }
    }

    /// Read next intent without selecting it or changing the current source ticket.
    /// An attached current item and accepted playback intent are mandatory; queue
    /// restoration, paused/cold launch and legacy ownership resolve no lookahead.
    private func currentLookaheadCapture() -> PlaybackLookaheadCapture? {
        guard wantsPlayback, phase == .playing || phase == .buffering,
              player.currentItem != nil, player.currentItem?.status != .failed,
              !model.isRevisionExhausted, !receiverProducer.blocksLocalPlayback,
              case .acquisition? = resolver,
              sourceLifetime.active?.acquisition.isManaged == true,
              sourceLifetime.active?.acquisition.state == .consumed,
              let outgoing = model.current,
              case .advance(let next) = sleepTimer.action(in: model, repeatMode: repeatMode),
              let incoming = model.snapshot.entries.first(where: { $0.id == next }) else { return nil }
        #if os(macOS)
        guard macOutputRouteAvailable else { return nil }
        let route = macOutputRouteGeneration, context = macOutputContext?.epoch
        #else
        let route = lookaheadOutputGeneration
        let context: UUID? = nil
        #endif
        return .init(generation: generation, registrationID: receiverSourceRegistrationID,
                     queueRevision: model.revision, queueRevisionID: model.revisionID,
                     completionCycle: completionCycle, outgoing: outgoing, incoming: incoming,
                     repeatMode: repeatMode, outputGeneration: lookaheadOutputGeneration,
                     routeGeneration: route, routeContext: context)
    }
    private func synchronizeLookahead() {
        guard let capture = currentLookaheadCapture(), let resolver else {
            transitionCoordinator.retireIncoming(); return
        }
        transitionCoordinator.prepare(capture: capture, using: resolver,
                                      currentCapture: { [weak self] in self?.currentLookaheadCapture() })
    }

    private var receiverCanonicalState: NetworkReceiverCanonicalState {
        .init(queue: model.snapshot, revision: model.revision, revisionID: model.revisionID,
              sourceGeneration: generation, sourceRegistrationID: receiverSourceRegistrationID,
              isRevisionExhausted: model.isRevisionExhausted)
    }
    /// UI publication/privacy clearing still works at queue-clock exhaustion; effect captures
    /// continue using B1's stricter non-exhausted matches predicate.
    private func receiverStateIsUnchanged(_ stamp: ReceiverContinuationStamp) -> Bool {
        guard stamp.receiverEpoch == networkReceiverEpoch,
              stamp.producerMutationID == receiverProducer.lifetimeMutationID else { return false }
        let expected = stamp.source
        let current = receiverCanonicalState
        return expected.revision == current.revision && expected.revisionID == current.revisionID
            && expected.sourceGeneration == current.sourceGeneration
            && expected.sourceRegistrationID == current.sourceRegistrationID
            && expected.isRevisionExhausted == current.isRevisionExhausted
            && expected.queue.entries == current.queue.entries && expected.queue.currentID == current.queue.currentID
    }
    @discardableResult
    private func replaceSourceResolver(_ sourceResolver: PlaybackSourceResolver?) -> Bool {
        transitionCoordinator.retireIncoming()
        receiverSourceRegistrationID = UUID()
        let source = receiverCanonicalState, epoch = networkReceiverEpoch
        receiverProducer.registerSourceOwner(nil, id: receiverSourceRegistrationID)
        guard receiverProducer.registrationIsCurrent(source.sourceRegistrationID) else { return false }
        let expected = ReceiverContinuationStamp(source: source, receiverEpoch: epoch, producerMutationID: receiverProducer.lifetimeMutationID)
        guard receiverStateIsUnchanged(expected) else { return false }
        resolver = sourceResolver
        return true
    }

    /// Register genuine entry-aware native owner callbacks with the existing receiver producer.
    /// Metadata construction is not permission. This does not enable a receiver/driver or URL API.
    public func registerReceiverMediaDeliveryAdmission(_ admission: ReceiverMediaDeliveryAdmission?) throws {
        switch resolver {
        case .queueEntry?, .acquisition?: break
        default: throw ReceiverMediaDeliveryAdmissionError.unavailable
        }
        let expected = receiverCanonicalState
        let epoch = networkReceiverEpoch, mutation = receiverProducer.lifetimeMutationID
        let registration = admission?.makeRegistration()
        guard epoch == networkReceiverEpoch, mutation == receiverProducer.lifetimeMutationID,
              expected.matches(receiverCanonicalState) else { throw ReceiverMediaDeliveryAdmissionError.staleOwner }
        do { try registerNetworkReceiverSourceOwner(registration) }
        catch { throw ReceiverMediaDeliveryAdmissionError.capacity }
    }

    /// Internal, explicit owner adoption. Legacy Track resolution cannot supply occurrence permission.
    func registerNetworkReceiverSourceOwner(_ registration: NetworkReceiverSourceRegistration?) throws {
        transitionCoordinator.retireIncoming()
        switch resolver {
        case .queueEntry?, .acquisition?: break
        default: throw NetworkReceiverProducerIssue.sourceOwnerUnavailable
        }
        receiverSourceRegistrationID = UUID()
        let expected = receiverCanonicalState
        let epoch = networkReceiverEpoch
        let installed = receiverProducer.registerSourceOwner(registration, id: receiverSourceRegistrationID)
        guard installed, receiverProducer.registrationIsCurrent(expected.sourceRegistrationID),
              epoch == networkReceiverEpoch, expected.matches(receiverCanonicalState) else {
            throw NetworkReceiverProducerIssue.staleCapture
        }
    }

    /// Only this existing controller issues route/application/command lifetimes. The callback must
    /// provide actual driver facts for that original lifetime; no installed driver exists in B2.
    func selectNetworkReceiver(receiverID: UUID, provider: NetworkReceiverProvider,
        evidence: @MainActor (NetworkReceiverLifetime) throws -> NetworkReceiverProducerEvidence) throws -> NetworkReceiverLifetime {
        transitionCoordinator.retireIncoming()
        guard networkReceiverEpoch < .max else { throw NetworkReceiverProducerIssue.clockExhausted }
        let previousEpoch = networkReceiverEpoch
        let previousSource = receiverCanonicalState
        let retiredMutation = receiverProducer.retireReceiver()
        guard retiredMutation == receiverProducer.lifetimeMutationID,
              previousEpoch == networkReceiverEpoch, previousSource.matches(receiverCanonicalState) else {
            throw NetworkReceiverProducerIssue.staleCapture
        }
        networkReceiverEpoch += 1
        let epoch = networkReceiverEpoch
        let expected = receiverCanonicalState
        let lifetime = try NetworkReceiverLifetime(authorityID: networkReceiverAuthorityID, receiverID: receiverID,
            routeID: UUID(), sessionID: UUID(), epoch: epoch, provider: provider)
        let incoming = try evidence(lifetime)
        guard epoch == networkReceiverEpoch, expected.matches(receiverCanonicalState), incoming.lifetime == lifetime else {
            throw NetworkReceiverProducerIssue.staleCapture
        }
        try receiverProducer.activate(incoming)
        return lifetime
    }

    /// Preparation detaches through the same transport and waits its real byte borrowers. This
    /// does not prove audible silence. Source/correlation are rechecked before permission capture.
    func prepareNetworkReceiver(_ command: NetworkReceiverCommand, offerNext: UUID? = nil,
        refresh: @escaping @MainActor @Sendable (NetworkReceiverLifetime) async throws -> NetworkReceiverProducerEvidence) async throws -> NetworkReceiverPreparedCommand {
        try receiverProducer.requirePreparationOwner(for: command)
        switch command {
        case .load, .resume, .next, .previous:
            model.setPosition(playhead.elapsed)
            let epoch = networkReceiverEpoch
            let detached = stopTransport()
            guard epoch == networkReceiverEpoch, receiverStateIsUnchanged(detached) else {
                throw NetworkReceiverProducerIssue.staleCapture
            }
            let context = sourceLifetime.contextID
            let lookaheadContext = transitionCoordinator.contextID
            try await sourceLifetime.waitUntilAvailable(context: context)
            guard epoch == networkReceiverEpoch, receiverStateIsUnchanged(detached) else {
                throw NetworkReceiverProducerIssue.staleCapture
            }
            try await transitionCoordinator.waitUntilRetired(context: lookaheadContext)
            guard epoch == networkReceiverEpoch, receiverStateIsUnchanged(detached) else {
                throw NetworkReceiverProducerIssue.staleCapture
            }
            phase = currentTrack == nil ? .idle : .paused
            guard epoch == networkReceiverEpoch, receiverStateIsUnchanged(detached) else {
                throw NetworkReceiverProducerIssue.staleCapture
            }
        default: break
        }
        return try await receiverProducer.prepare(command, offerNext: offerNext, refresh: refresh)
    }

    func dispatchNetworkReceiver(_ command: NetworkReceiverPreparedCommand,
                                 enqueue: @MainActor (NetworkReceiverCommandReceipt) throws -> Void) throws {
        guard !command.mayStartPlayback || player.currentItem == nil else { throw NetworkReceiverProducerIssue.staleCapture }
        try receiverProducer.dispatch(command, enqueue: enqueue)
    }
    func acknowledgeNetworkReceiver(_ command: NetworkReceiverPreparedCommand) throws -> NetworkReceiverCommandOutcome {
        try receiverProducer.acknowledge(command)
    }
    func abandonNetworkReceiver(_ command: NetworkReceiverPreparedCommand) throws -> NetworkReceiverCommandOutcome {
        try receiverProducer.abandon(command)
    }
    func observeNetworkReceiver(_ observation: NetworkReceiverCommandObservation, for command: NetworkReceiverPreparedCommand,
                                evidence: NetworkReceiverProducerEvidence) throws -> NetworkReceiverCommandOutcome {
        try receiverProducer.observe(observation, for: command, evidence: evidence)
    }
    func promoteNetworkReceiver(_ promotion: NetworkReceiverInitialLoadPromotion, for command: NetworkReceiverPreparedCommand,
                                evidence: NetworkReceiverProducerEvidence) throws -> NetworkReceiverCommandOutcome {
        try receiverProducer.promote(promotion, for: command, evidence: evidence)
    }
    func retireNetworkReceiver() { receiverProducer.retireReceiver() }
}

#if os(macOS)
/// macOS routing stays inside the existing private AVPlayer transport authority.
extension PlaybackController: SystemAirPlayPickerBinding {
    /// Call from the single process facade after clearing previous-scope playback/navigation.
    public func installMacOutputContext(_ context: OutputRoutingContext) {
        macAirPlaySourceActive = true
        macOutputContext = context
        MacRouteAuthority(controller: self).macOutputSuspendForChange()
        outputDescription = "App output awaiting configuration"
        outputSampleRate = nil
        notify()
    }
    /// A context-fenced native configuration transaction; no player/raw setter is publicly exposed.
    public func configureMacOutputRoute(_ command: OutputRouteCommand,
                                        inventory: any MacOutputInventoryReading) -> OutputRouteApplyResult {
        synchronizeSystemAirPlayLifetime()
        let result = systemAirPlayLedger.configureIfIdle(reason: command.reason) {
            MacOutputRouteTransaction.configure(command, authority: MacRouteAuthority(controller: self), inventory: inventory)
        }
        publishSystemAirPlayState()
        return result
    }
    /// Refresh reported facts for the accepted app route without another setter or changed playing intent.
    public func updateMacOutputPresentation(_ device: OutputDeviceDescriptor, in context: OutputRoutingContext) {
        guard macOutputContext == context, macOutputRouteAvailable else { return }
        let current = MacRouteAuthority(controller: self).macOutputConfiguredPreference
        guard current == .systemDefault || device.uid.map({ current == .device($0) }) == true else { return }
        _ = MacRouteAuthority(controller: self).macOutputAcceptConfiguration(device)
    }
    /// A missing/unconfirmed route pauses safely while retaining queue, playhead and desired preference.
    public func pauseMacOutputForSafety(issue: OutputRouteIssue, in context: OutputRoutingContext) {
        MacRouteAuthority(controller: self).macOutputBlockPlayback(issue: issue, in: context)
    }
    public func attachSystemAirPlayPicker(_ picker: AVRoutePickerView, expectedContext: OutputRoutingContext,
                                         mountID: UUID) -> SystemAirPlayPickerAttachmentResult {
        synchronizeSystemAirPlayLifetime()
        let result = systemAirPlayLedger.attach(picker, expectedContext: expectedContext, mountID: mountID,
            sourceGeneration: generation, occurrenceID: currentEntryID, recordingID: currentTrack?.id)
        publishSystemAirPlayState()
        return result
    }
    public func detachSystemAirPlayPicker(_ picker: AVRoutePickerView, receipt: SystemAirPlayPickerReceipt) {
        systemAirPlayLedger.detach(picker, receipt: receipt)
        publishSystemAirPlayState()
    }
    public func beginSystemAirPlayPickerPresentation(_ picker: AVRoutePickerView,
        receipt: SystemAirPlayPickerReceipt) -> SystemAirPlayPickerPresentationReceipt {
        synchronizeSystemAirPlayLifetime()
        let presentation = systemAirPlayLedger.begin(picker, receipt: receipt)
        if systemAirPlayLedger.audioDestinationUnverified {
            updateOutput(description: "System audio destination unverified after native picker use", sampleRate: nil)
        }
        publishSystemAirPlayState()
        return presentation
    }
    public func endSystemAirPlayPickerPresentation(_ picker: AVRoutePickerView, receipt: SystemAirPlayPickerReceipt,
        presentation: SystemAirPlayPickerPresentationReceipt) -> Bool {
        let admitted = systemAirPlayLedger.end(picker, receipt: receipt, presentation: presentation)
        publishSystemAirPlayState()
        return admitted
    }
    private func publishSystemAirPlayState() {
        systemAirPlayPickerPresentationState = systemAirPlayLedger.presentationState
        systemAirPlayAudioDestinationUnverified = systemAirPlayLedger.audioDestinationUnverified
    }
    private func synchronizeSystemAirPlayLifetime() {
        systemAirPlayLedger.updateLifetime(context: macAirPlaySourceActive ? macOutputContext : nil,
            routeGeneration: macOutputRouteGeneration, available: macOutputRouteAvailable,
            preference: MacRouteAuthority(controller: self).macOutputConfiguredPreference)
    }
    /// Ephemeral capability wrapper over this controller's state, never another playback authority.
    private final class MacRouteAuthority: MacOutputPlaybackAuthority {
        unowned let controller: PlaybackController
        init(controller: PlaybackController) { self.controller = controller }
        var macOutputPlaybackState: MacOutputPlaybackState {
            .init(context: controller.macOutputContext, sourceGeneration: controller.generation,
                  routeGeneration: controller.macOutputRouteGeneration, hasPlaybackIntent: controller.wantsPlayback,
                  isAlreadyPlaying: controller.isPlaying)
        }
        var macOutputConfiguredPreference: OutputDevicePreference? {
            guard let value = controller.player.audioOutputDeviceUniqueID else { return .systemDefault }
            return OutputDeviceUID(value).map(OutputDevicePreference.device)
        }
        func macOutputSuspendForChange() {
            controller.transitionCoordinator.retireIncoming()
            controller.receiverProducer.retireReceiver()
            controller.systemAirPlayLedger.retireRoute()
            controller.publishSystemAirPlayState()
            // Retire assignment authority before any delayed action can use the old label.
            controller.equalizerProfiles.updateOutput(.systemDefault)
            controller.macOutputRouteGeneration = UUID(); controller.macOutputRouteAvailable = false
            // The old load is bound to the retired route. Let Play on the
            // accepted output resolve again, even before that load unwinds.
            controller.preparingGeneration = nil
            controller.wantsPlayback = false; controller.player.pause()
            // Rebind EOF delivery without erasing an in-flight native seek proof.
            if let item = controller.player.currentItem { controller.installEndObserver(item: item) }
            // A live scrub becomes a paused seek when the output is suspended.
            // Its old-route callback cannot authorize playback on the new route.
            if controller.positioningGeneration == controller.generation ||
                (controller.pendingSeekCycle == controller.completionCycle &&
                 controller.player.currentItem != nil && controller.phase != .failed) {
                controller.positioningGeneration = nil
                controller.phase = .failed
                controller.error = "The output changed while positioning. Play again to resume."
            } else if controller.currentTrack != nil && controller.phase != .failed {
                controller.phase = .paused
            }
            controller.notify()
        }
        func macOutputAssignPreference(_ preference: OutputDevicePreference) {
            switch preference {
            case .systemDefault: controller.player.audioOutputDeviceUniqueID = nil
            case .device(let uid): controller.player.audioOutputDeviceUniqueID = uid.privateCoreAudioValue
            }
        }
        func macOutputAcceptConfiguration(_ device: OutputDeviceDescriptor) -> Bool {
            if controller.systemAirPlayLedger.audioDestinationUnverified {
                controller.macOutputRouteAvailable = true
                controller.updateOutput(description: "System audio destination unverified after native picker use", sampleRate: nil)
                return true
            }
            guard let uid = device.uid,
                  let category = NativeCoreAudioFacts().currentEqualizerCategory(for: device) else { return false }
            controller.macOutputRouteAvailable = true
            let scalars = device.displayName.unicodeScalars.prefix(512).map { scalar -> UnicodeScalar in
                CharacterSet.controlCharacters.contains(scalar) ? " " : scalar
            }
            let name = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
            let identity = EqualizerOutputIdentity.systemIdentifier(uid.privateCoreAudioValue,
                name: name.isEmpty ? "Audio output" : name, category: category.key, categoryName: category.name)
            let description = "App output configured: \(identity.displayName). Endpoint format and wireless link unverified."
            guard controller.outputDescription != description || controller.outputSampleRate != device.nominalPCMRate
                || controller.equalizerProfiles.output != identity else { return true }
            controller.updateOutput(description: description, sampleRate: device.nominalPCMRate, identity: identity)
            return true
        }
        func macOutputRestoreExistingPlayback() {
            // A switch can interrupt a live seek after playing intent was captured.
            // Leave that failure and its retry position intact for the next Play.
            guard !controller.receiverProducer.blocksLocalPlayback, controller.macOutputRouteAvailable,
                  controller.phase == .paused, controller.currentTrack != nil, controller.player.currentItem != nil,
                  controller.pendingSeekCycle == nil, controller.positioningGeneration == nil,
                  controller.consumedCompletionCycle != controller.completionCycle else { return }
            controller.wantsPlayback = true
            controller.finishAttachment(positioned: true)
        }
        func macOutputBlockPlayback(issue: OutputRouteIssue, in context: OutputRoutingContext) {
            guard controller.macOutputContext == context else { return }
            macOutputSuspendForChange()
            controller.outputDescription = "Chosen app output unavailable; playback paused"
            controller.outputSampleRate = nil
            // Preserve configured EQ identity; never substitute the Mac's default profile.
            controller.notify()
        }
    }
}
#endif
