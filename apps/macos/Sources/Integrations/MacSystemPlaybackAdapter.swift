import AppKit
import Foundation
import MediaPlayer
import Observation
import PlaybackKit
import RevAMPedDomain
import Synchronization

/// The selected source, including its genuine Store and person lifetime.
enum MacSystemPlaybackSource: Equatable, Sendable {
    case personal(MacPersonalPlayback)
    case device(libraryID: DeviceLibraryID, librarySessionID: UUID,
                record: LocalMusicRecord, storeIdentity: ObjectIdentifier)
    case plex(accountID: String, authorizationAccountID: String, profileID: String?,
              serverID: String?, libraryID: String?, storeIdentity: ObjectIdentifier)
}

/// A callback must still name this exact source and occurrence when it executes.
struct MacSystemPlaybackContext: Equatable, Sendable {
    let presentationID: UUID
    let sourceGeneration: UUID
    let queueRevisionID: UUID
    let profileOperationID: UUID
    let source: MacSystemPlaybackSource
    let entry: QueueEntry
    let canResume: Bool
}

enum MacSystemPlaybackAction: Equatable, Sendable {
    case play, pause, toggle, stop, next, previous
    case seek(Double)
}

/// Eligibility mirrors the existing transport's request contract, not audible output proof.
struct MacSystemPlaybackCommandState: Sendable {
    let canPlay: Bool
    let canPause: Bool
    let canToggle: Bool
    let canStop: Bool
    let canNext: Bool
    let canPrevious: Bool
    let seekDuration: Double?

    func allows(_ action: MacSystemPlaybackAction) -> Bool {
        switch action {
        case .play: canPlay
        case .pause: canPause
        case .toggle: canToggle
        case .stop: canStop
        case .next: canNext
        case .previous: canPrevious
        case .seek(let seconds):
            if let seekDuration { seconds.isFinite && seconds >= 0 && seconds <= seekDuration }
            else { false }
        }
    }
}

/// MediaPlayer does not document a MainActor callback queue. Only immutable stamps
/// cross that boundary; the model is rechecked on MainActor before every action.
private final class MacSystemPlaybackAdmission: Sendable {
    private struct State: Sendable {
        var lifecycle: UUID?
        var context: MacSystemPlaybackContext?
        var commands: MacSystemPlaybackCommandState?
    }
    private let state = Mutex(State())

    func publish(lifecycle: UUID?, context: MacSystemPlaybackContext?,
                 commands: MacSystemPlaybackCommandState?) {
        state.withLock { $0 = .init(lifecycle: lifecycle, context: context, commands: commands) }
    }

    func capture(_ action: MacSystemPlaybackAction, lifecycle: UUID) -> MacSystemPlaybackContext? {
        state.withLock {
            guard $0.lifecycle == lifecycle, $0.commands?.allows(action) == true else { return nil }
            return $0.context
        }
    }
}

/// Publishes the app's existing player to native Mac media controls.
/// The injected model facade remains the sole authority for actual transport commands.
@MainActor
final class MacSystemPlaybackAdapter {
    typealias ContextProvider = @MainActor () -> MacSystemPlaybackContext?
    typealias CommandPerformer = @MainActor (MacSystemPlaybackAction, MacSystemPlaybackContext) -> Bool
    typealias ArtworkProvider = @MainActor (Track, MacSystemPlaybackContext) async -> Data?

    private let playback: PlaybackController
    private let contextProvider: ContextProvider
    private let performCommand: CommandPerformer
    private let artworkData: ArtworkProvider
    private let admission = MacSystemPlaybackAdmission()
    private var lifecycleGeneration: UUID?
    private var observerID: UUID?
    private var terminationObserver: (any NSObjectProtocol)?
    private var commandTargets: [(MPRemoteCommand, Any)] = []
    private var artworkTask: Task<Void, Never>?
    private var artworkRetryTask: Task<Void, Never>?
    private var artworkAttempts = 0
    private var artworkPhase: PlaybackPhase?
    private var artworkContext: MacSystemPlaybackContext?
    private var artwork: MPMediaItemArtwork?

    init(playback: PlaybackController, context: @escaping ContextProvider,
         perform: @escaping CommandPerformer, artworkData: @escaping ArtworkProvider) {
        self.playback = playback
        contextProvider = context
        performCommand = perform
        self.artworkData = artworkData
    }

    isolated deinit { stop() }

    /// Called once by the application model, independent of any window's lifetime.
    func start() {
        guard lifecycleGeneration == nil else { return }
        let lifecycle = UUID()
        lifecycleGeneration = lifecycle
        installCommands(lifecycle: lifecycle)
        observerID = playback.addStateObserver { [weak self] in self?.refresh() }
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // NotificationCenter's explicitly selected main queue is the isolation contract.
            MainActor.assumeIsolated { self?.stop() }
        }
        observeContext(lifecycle: lifecycle)
        refresh()
    }

    /// Retires even already queued callbacks and leaves the user's queue untouched.
    func stop() {
        guard lifecycleGeneration != nil else { return }
        lifecycleGeneration = nil
        admission.publish(lifecycle: nil, context: nil, commands: nil)
        if let observerID { playback.removeStateObserver(observerID) }
        observerID = nil
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
        terminationObserver = nil
        for (command, target) in commandTargets {
            command.isEnabled = false
            command.removeTarget(target)
        }
        commandTargets = []
        clearArtwork()
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
    }

    /// Context changes also retire metadata when no transport notification is emitted.
    private func observeContext(lifecycle: UUID) {
        withObservationTracking {
            _ = contextProvider()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, lifecycleGeneration == lifecycle else { return }
                refresh()
                observeContext(lifecycle: lifecycle)
            }
        }
    }

    func refresh() {
        guard let lifecycle = lifecycleGeneration else { return }
        let context = contextProvider()
        let commands = commandState(context: context)
        admission.publish(lifecycle: lifecycle, context: context, commands: commands)
        updateEnabledCommands(commands)
        let center = MPNowPlayingInfoCenter.default()
        guard let context, context.entry == playback.currentEntry else {
            clearArtwork()
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        refreshArtwork(context: context, lifecycle: lifecycle)
        let track = context.entry.track
        let elapsed = playback.playhead.elapsed
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed.isFinite ? max(0, elapsed) : 0,
            MPNowPlayingInfoPropertyPlaybackRate: playback.phase == .playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackQueueCount: playback.queue.count
        ]
        let duration = playback.playhead.duration
        if duration.isFinite, duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let index = playback.queue.firstIndex(where: { $0.id == context.entry.id }) {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = index
        }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        center.nowPlayingInfo = info
        switch playback.phase {
        case .playing, .buffering: center.playbackState = .playing
        case .paused, .preparing: center.playbackState = .paused
        case .idle, .ended, .failed: center.playbackState = .stopped
        }
    }

    private func commandState(context: MacSystemPlaybackContext?) -> MacSystemPlaybackCommandState? {
        guard let context, context.entry == playback.currentEntry,
              let index = playback.queue.firstIndex(where: { $0.id == context.entry.id }) else { return nil }
        let duration = playback.playhead.duration
        // This is the same bounded request as MacTransportModel.canSeek. Neither a
        // duration nor acceptance by seek(to:) certifies a codec/backend's measured seek.
        let canSeek = duration.isFinite && duration > 0 && playback.phase != .preparing
        let canPause = playback.playbackRequested
        return .init(canPlay: context.canResume,
            canPause: canPause,
            canToggle: canPause || context.canResume, canStop: playback.phase != .idle,
            canNext: index + 1 < playback.queue.count || playback.repeatMode == .all,
            canPrevious: index > 0 || (canSeek && playback.playhead.elapsed > 3),
            seekDuration: canSeek ? duration : nil)
    }

    private func updateEnabledCommands(_ state: MacSystemPlaybackCommandState?) {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = state?.canPlay == true
        center.pauseCommand.isEnabled = state?.canPause == true
        center.togglePlayPauseCommand.isEnabled = state?.canToggle == true
        center.stopCommand.isEnabled = state?.canStop == true
        center.nextTrackCommand.isEnabled = state?.canNext == true
        center.previousTrackCommand.isEnabled = state?.canPrevious == true
        center.changePlaybackPositionCommand.isEnabled = state?.seekDuration != nil
    }

    private func installCommands(lifecycle: UUID) {
        let center = MPRemoteCommandCenter.shared()
        bind(center.playCommand, action: .play, lifecycle: lifecycle)
        bind(center.pauseCommand, action: .pause, lifecycle: lifecycle)
        bind(center.togglePlayPauseCommand, action: .toggle, lifecycle: lifecycle)
        bind(center.stopCommand, action: .stop, lifecycle: lifecycle)
        bind(center.nextTrackCommand, action: .next, lifecycle: lifecycle)
        bind(center.previousTrackCommand, action: .previous, lifecycle: lifecycle)
        bind(center.changePlaybackPositionCommand, lifecycle: lifecycle) { event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent,
                  event.positionTime.isFinite else { return nil }
            return .seek(event.positionTime)
        }
        // No handlers exist for these operations; their system controls must not pretend otherwise.
        for command in [center.seekForwardCommand, center.seekBackwardCommand,
            center.skipForwardCommand, center.skipBackwardCommand, center.changePlaybackRateCommand,
            center.changeRepeatModeCommand, center.changeShuffleModeCommand, center.ratingCommand,
            center.likeCommand, center.dislikeCommand, center.bookmarkCommand,
            center.enableLanguageOptionCommand, center.disableLanguageOptionCommand] {
            command.isEnabled = false
        }
    }

    private func bind(_ command: MPRemoteCommand, action: MacSystemPlaybackAction, lifecycle: UUID) {
        bind(command, lifecycle: lifecycle) { _ in action }
    }

    private func bind(_ command: MPRemoteCommand, lifecycle: UUID,
                      action: @escaping @Sendable (MPRemoteCommandEvent) -> MacSystemPlaybackAction?) {
        let admission = admission
        let target = command.addTarget { @Sendable [weak self] event in
            guard let action = action(event) else { return .commandFailed }
            guard let context = admission.capture(action, lifecycle: lifecycle) else {
                return .noActionableNowPlayingItem
            }
            Task { @MainActor [weak self] in
                guard let self, lifecycleGeneration == lifecycle,
                      contextProvider() == context,
                      commandState(context: context)?.allows(action) == true else { return }
                _ = performCommand(action, context)
                refresh()
            }
            // Admission is synchronous; the subsequent guarded model command is not
            // a claim of decoded output, completed seek, or successful source loading.
            return .success
        }
        commandTargets.append((command, target))
    }

    private func clearArtwork() {
        artworkTask?.cancel()
        artworkTask = nil
        artworkRetryTask?.cancel()
        artworkRetryTask = nil
        artworkAttempts = 0
        artworkPhase = nil
        artworkContext = nil
        artwork = nil
    }

    private func refreshArtwork(context: MacSystemPlaybackContext, lifecycle: UUID) {
        if artworkContext != context {
            clearArtwork()
            artworkContext = context
        }
        if artworkPhase != playback.phase {
            artworkPhase = playback.phase
            artworkAttempts = 0
            artworkRetryTask?.cancel()
            artworkRetryTask = nil
        }
        guard artwork == nil, artworkTask == nil, artworkRetryTask == nil, artworkAttempts < 3 else { return }
        artworkAttempts += 1
        let provider = artworkData
        artworkTask = Task { [weak self] in
            // Do not keep the adapter alive while an injected provider is suspended.
            let data = await provider(context.entry.track, context)
            guard !Task.isCancelled, let self, lifecycleGeneration == lifecycle,
                  artworkContext == context, contextProvider() == context else { return }
            artworkTask = nil
            guard let data, let image = NSImage(data: data),
                  image.size.width.isFinite, image.size.height.isFinite,
                  image.size.width > 0, image.size.height > 0 else {
                scheduleArtworkRetry(context: context, lifecycle: lifecycle)
                return
            }
            // The provider returns bounded, validated cache/local-image bytes. Each
            // callback creates its own image rather than sharing mutable AppKit state.
            let size = image.size
            artwork = MPMediaItemArtwork(boundsSize: size) { @Sendable _ in
                NSImage(data: data) ?? NSImage(size: size)
            }
            refresh()
        }
    }

    private func scheduleArtworkRetry(context: MacSystemPlaybackContext, lifecycle: UUID) {
        guard artworkAttempts < 3 else { return }
        let delay = Double(artworkAttempts * 5)
        artworkRetryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, let self, lifecycleGeneration == lifecycle,
                  artworkContext == context, contextProvider() == context else { return }
            artworkRetryTask = nil
            refreshArtwork(context: context, lifecycle: lifecycle)
        }
    }
}
