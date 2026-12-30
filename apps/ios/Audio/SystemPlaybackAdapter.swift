import AVFAudio
import Foundation
import MediaPlayer
import PlaybackKit
import RevAMPedDomain
import Synchronization
import UIKit

/// The native system presentation sends every command to the app's sole player.
@MainActor
final class SystemPlaybackAdapter {
    private let playback: PlaybackController
    private let admit: @MainActor @Sendable (SystemPlaybackUserCommand) -> MusicUserCommandClaim?
    private let isCurrent: @MainActor @Sendable (MusicUserCommandClaim) -> Bool
    private let retirePending: @MainActor @Sendable () -> Void
    private let activationFailed: @MainActor @Sendable () -> Void
    private let activated: @MainActor @Sendable () -> Void
    private let artworkData: (@Sendable (Track) async -> Data?)?
    private var observerID: UUID?
    private var commandTargets: [(MPRemoteCommand, Any)] = []
    private var notifications: [any NSObjectProtocol] = []
    private var artworkTask: Task<Void, Never>?
    private var artworkGeneration: UUID?
    private var artwork: MPMediaItemArtwork?
    private var sessionActive = false
    private var activationRevision = UUID()
    private var configured = false
    private var lifecycleGeneration: UUID?

    // MediaPlayer may deliver off the main actor. Capture only the occurrence
    // and intent shown at receipt, never a track or a reference to the model.
    private struct RemoteContext: Equatable, Sendable {
        let generation: UUID
        let activation: UUID
        let queue: UUID
        let entry: UUID
        let playbackRequested: Bool
    }
    private struct RemoteStamp: Sendable {
        let context: RemoteContext
        var revision = UUID()
        var seekRevision: UUID?
        var transportRevision: UUID?
    }
    private nonisolated let remoteStamp = Mutex<RemoteStamp?>(nil)
    private var admittingRemoteSeek = false

    private var remoteContext: RemoteContext? {
        guard let generation = lifecycleGeneration, let entry = playback.currentEntryID else { return nil }
        return RemoteContext(generation: generation, activation: activationRevision,
                             queue: playback.queueRevisionID, entry: entry, playbackRequested: playback.playbackRequested)
    }

    private func publishRemoteContext() {
        let context = remoteContext
        remoteStamp.withLock { stamp in
            // A clock tick can leave the context unchanged. A pause/resume
            // round trip must still invalidate a command captured before it.
            if stamp?.context != context { stamp = context.map { RemoteStamp(context: $0) } }
        }
    }

    /// Retire a queued callback even if the new phone action is still resolving.
    func retireQueuedControls() {
        // The remote seek's own claim must not erase a later scrub or Pause
        // already received from MediaPlayer. Its receipt is ordered separately.
        if admittingRemoteSeek {
            admittingRemoteSeek = false
            return
        }
        remoteStamp.withLock { $0?.revision = UUID() }
    }

    private nonisolated func captureCommand(_ command: SystemPlaybackUserCommand, generation: UUID) -> RemoteStamp? {
        remoteStamp.withLock { stamp in
            guard stamp?.context.generation == generation else { return nil }
            switch command {
            case .seek(let seconds):
                guard seconds.isFinite else { return nil }
                stamp?.seekRevision = UUID()
            case .play, .pause, .stop:
                // A later explicit choice supersedes an older pending control
                // even if both callbacks observed the same player state.
                stamp?.transportRevision = UUID()
            case .next, .previous, .toggle:
                break
            }
            return stamp
        }
    }

    init(playback: PlaybackController,
         admit: @escaping @MainActor @Sendable (SystemPlaybackUserCommand) -> MusicUserCommandClaim?,
         isCurrent: @escaping @MainActor @Sendable (MusicUserCommandClaim) -> Bool,
         retirePending: @escaping @MainActor @Sendable () -> Void,
         activationFailed: @escaping @MainActor @Sendable () -> Void,
         activated: @escaping @MainActor @Sendable () -> Void,
         artworkData: (@Sendable (Track) async -> Data?)? = nil) {
        self.playback = playback
        self.admit = admit
        self.isCurrent = isCurrent
        self.retirePending = retirePending
        self.activationFailed = activationFailed
        self.activated = activated
        self.artworkData = artworkData
    }
    isolated deinit { stop() }

    /// Before an asynchronous first Play, observe unplug and interruption
    /// without acquiring the audio session or registering remote commands.
    func observePendingPlayback() {
        guard lifecycleGeneration == nil else { return }
        let generation = UUID()
        lifecycleGeneration = generation
        observeSession(generation: generation)
    }

    func start() throws {
        observePendingPlayback()
        guard let generation = lifecycleGeneration else { return }
        if !configured {
            let session = AVAudioSession.sharedInstance()
            let revision = activationRevision
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
            guard generation == lifecycleGeneration, revision == activationRevision else { return }
            // This allows the system to choose a multichannel rendition. A
            // refused preference must leave ordinary playback available.
            try? session.setSupportsMultichannelContent(true)
            guard generation == lifecycleGeneration, revision == activationRevision else { return }
            configured = true
        }
        guard observerID == nil else { return }
        observerID = playback.addStateObserver { [weak self] in
            guard let self, self.lifecycleGeneration == generation else { return }
            self.update()
        }
        installCommands(generation: generation)
        updateRoute()
        update()
    }
    func stop() {
        guard lifecycleGeneration != nil else { return }
        lifecycleGeneration = nil
        remoteStamp.withLock { $0 = nil }
        configured = false
        if let observerID { playback.removeStateObserver(observerID) }; observerID = nil
        removeMediaBindings()
        sessionActive = false
        // Without a route observer we cannot attest the endpoint or accept
        // an assignment from an editor opened against the previous route.
        playback.updateOutput(description: "System output · format not verified", sampleRate: nil, identity: .systemDefault)
    }

    private func removeMediaBindings() {
        for (command, target) in commandTargets {
            command.isEnabled = false
            command.removeTarget(target)
        }
        commandTargets = []
        notifications.forEach { NotificationCenter.default.removeObserver($0) }; notifications = []
        artworkTask?.cancel(); artworkTask = nil; artwork = nil; artworkGeneration = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        if sessionActive { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }
    /// Explicit requests activate before replacing a queue, acquiring an
    /// original, or asking even an already attached item to play.
    func activateForPlayback() throws {
        let revision = activationRevision
        try start()
        guard let generation = lifecycleGeneration, activationRevision == revision else { return }
        if !sessionActive {
            try AVAudioSession.sharedInstance().setActive(true)
            // A synchronous interruption can retire this activation while
            // setActive is still on the stack. Leave the next Play a real retry.
            guard generation == lifecycleGeneration, activationRevision == revision else { return }
            sessionActive = true
            updateRoute()
        }
        guard generation == lifecycleGeneration, activationRevision == revision else { return }
        activated()
    }

    private func installCommands(generation: UUID) {
        let center = MPRemoteCommandCenter.shared()
        bind(center.playCommand, action: .play, generation: generation)
        bind(center.pauseCommand, action: .pause, generation: generation)
        bind(center.togglePlayPauseCommand, action: .toggle, generation: generation)
        bind(center.stopCommand, action: .stop, generation: generation)
        bind(center.nextTrackCommand, action: .next, generation: generation)
        bind(center.previousTrackCommand, action: .previous, generation: generation)
        let target = center.changePlaybackPositionCommand.addTarget { @Sendable [weak self] event in
            guard let position = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let action = SystemPlaybackUserCommand.seek(position.positionTime)
            guard let stamp = self?.captureCommand(action, generation: generation) else { return .commandFailed }
            Task { @MainActor [weak self] in await self?.perform(action, stamp: stamp) }
            return .success
        }
        commandTargets.append((center.changePlaybackPositionCommand, target))
    }

    private func bind(_ command: MPRemoteCommand, action: SystemPlaybackUserCommand, generation: UUID) {
        let target = command.addTarget { @Sendable [weak self] _ in
            guard let stamp = self?.captureCommand(action, generation: generation) else { return .commandFailed }
            Task { @MainActor [weak self] in await self?.perform(action, stamp: stamp) }
            return .success
        }
        commandTargets.append((command, target))
    }

    /// The OS callback enqueues a command. Validate and admit it on the
    /// same actor and in the same turn as its first transport operation.
    private func perform(_ command: SystemPlaybackUserCommand, stamp: RemoteStamp) async {
        let generation = stamp.context.generation
        guard stamp.context == remoteContext, let current = remoteStamp.withLock({ $0 }),
              current.revision == stamp.revision, playback.currentTrack != nil else { return }
        if case .seek = command {
            guard canSeek, stamp.seekRevision == current.seekRevision else { return }
            admittingRemoteSeek = true
        } else if stamp.transportRevision != current.transportRevision {
            return
        }
        if command == .next, !hasNextEntry { return }
        let admitted = admit(command)
        admittingRemoteSeek = false
        guard let claim = admitted else { return }
        switch command {
        case .pause: playback.pause()
        case .stop: playback.stop()
        case .seek(let seconds): playback.seek(to: seconds)
        case .toggle where playback.playbackRequested: playback.pause()
        case .play where playback.playbackRequested: break
        case .previous where playback.playhead.elapsed > 3: playback.seek(to: 0)
        case .play, .toggle, .next, .previous:
            do { try activateForPlayback() }
            catch {
                if generation == lifecycleGeneration, isCurrent(claim) { activationFailed() }
                return
            }
            // A later phone command or queue edit can keep this adapter alive.
            guard generation == lifecycleGeneration, isCurrent(claim) else { return }
            if command == .next { await playback.next() }
            else if command == .previous { await playback.previous() }
            else { playback.resume() }
        }
    }
    private var hasNextEntry: Bool {
        guard let index = playback.queue.firstIndex(where: { $0.id == playback.currentEntryID }) else { return false }
        return index + 1 < playback.queue.count || playback.repeatMode == .all
    }
    private var canSeek: Bool {
        playback.currentTrack != nil && playback.playhead.duration.isFinite && playback.playhead.duration > 0
    }
    private func update() {
        guard let generation = lifecycleGeneration else { return }
        if playback.playbackRequested, !sessionActive {
            do { try activateForPlayback() }
            catch {
                guard generation == lifecycleGeneration else { return }
                playback.pause()
                activationFailed()
                return
            }
        }
        guard generation == lifecycleGeneration else { return }
        refreshSpatialObservation()
        publishRemoteContext()
        let center = MPRemoteCommandCenter.shared()
        let hasTrack = playback.currentTrack != nil
        center.playCommand.isEnabled = hasTrack
        center.pauseCommand.isEnabled = hasTrack && playback.playbackRequested
        center.togglePlayPauseCommand.isEnabled = hasTrack
        center.stopCommand.isEnabled = hasTrack
        center.previousTrackCommand.isEnabled = hasTrack
        let index = playback.queue.firstIndex { $0.id == playback.currentEntryID }
        center.nextTrackCommand.isEnabled = hasNextEntry
        center.changePlaybackPositionCommand.isEnabled = canSeek
        guard let track = playback.currentTrack else {
            artworkTask?.cancel(); artworkTask = nil; artworkGeneration = nil; artwork = nil
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        if artworkGeneration != playback.currentEntryID {
            artworkTask?.cancel(); artwork = nil
            artworkGeneration = playback.currentEntryID
            let expected = artworkGeneration
            let expectedLifecycle = lifecycleGeneration
            if let artworkData {
                artworkTask = Task { [weak self] in
                    let data = await artworkData(track)
                    guard !Task.isCancelled, let self, lifecycleGeneration == expectedLifecycle, artworkGeneration == expected, let data,
                          let image = UIImage(data: data) else { return }
                    artwork = MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
                    update()
                }
            }
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: playback.playhead.elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: playback.phase == .playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackQueueCount: playback.queue.count
        ]
        if playback.playhead.duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = playback.playhead.duration }
        if let index { info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = index }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
    /// Invalidate held requests even before the first queue is installed.
    /// Only a deliberate play request can resume after an interruption.
    private func suspendPlayback(generation: UUID, reset: Bool = false) {
        guard generation == lifecycleGeneration else { return }
        activationRevision = UUID()
        retirePending()
        sessionActive = false
        if reset {
            configured = false
            playback.stop()
        } else { playback.pause() }
        // A playback observer may have retired this adapter synchronously.
        guard generation == lifecycleGeneration else { return }
        updateRoute()
    }

    private func observeSession(generation: UUID) {
        let center = NotificationCenter.default
        // These observers are explicitly scheduled on the main queue. Do not
        // defer suspension past a subsequent user action on that queue.
        notifications.append(center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.suspendPlayback(generation: generation) }
        })
        notifications.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  type == AVAudioSession.InterruptionType.began.rawValue else { return }
            MainActor.assumeIsolated { self?.suspendPlayback(generation: generation) }
        })
        notifications.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let removed = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            MainActor.assumeIsolated {
                guard let self, self.lifecycleGeneration == generation else { return }
                if removed {
                    self.activationRevision = UUID()
                    self.retirePending()
                    self.playback.pause()
                    guard self.lifecycleGeneration == generation else { return }
                }
                self.updateRoute()
            }
        })
        notifications.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.suspendPlayback(generation: generation, reset: true) }
        })
        // Read current facts on delivery. A rendering change alone must not
        // retire a prepared successor or change the listener's EQ profile.
        for name in [AVAudioSession.renderingModeChangeNotification,
                     AVAudioSession.renderingCapabilitiesChangeNotification,
                     AVAudioSession.spatialPlaybackCapabilitiesChangedNotification] {
            notifications.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.renderingChanged(generation: generation) }
            })
        }
    }

    private func updateRoute() {
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs
        let names = outputs.map(\.portName).joined(separator: ", ")
        // updateOutput synchronously invokes the playback state observer,
        // which samples the new route after the old observation is retired.
        playback.updateSpatialObservation(nil)
        playback.updateOutput(description: "\(names.isEmpty ? "System output" : names) · endpoint fidelity unverified",
                              sampleRate: sessionActive ? session.sampleRate : nil, identity: outputIdentity(outputs))
    }

    private func renderingChanged(generation: UUID) {
        guard lifecycleGeneration == generation else { return }
        refreshSpatialObservation()
    }

    private func refreshSpatialObservation() {
        guard lifecycleGeneration != nil, configured, sessionActive, playback.phase == .playing,
              playback.playbackRequested, playback.currentEntryID != nil else {
            playback.updateSpatialObservation(nil)
            return
        }
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs
        guard outputs.count == 1, let port = outputs.first else {
            playback.updateSpatialObservation(nil)
            return
        }
        let route: SpatialPlaybackObservation.Route = switch port.portType {
        case .airPlay: .airPlay
        case .carAudio: .carAudio
        default: .other
        }
        let mode: SpatialPlaybackObservation.Mode?
        switch route {
        case .airPlay, .carAudio:
            mode = switch session.renderingMode {
            case .monoStereo: .monoStereo
            case .surround: .surround
            case .spatialAudio: .spatialAudio
            case .dolbyAudio: .dolbyAudio
            case .dolbyAtmos: .dolbyAtmos
            case .notApplicable: nil
            @unknown default: nil
            }
        case .other:
            mode = nil
        }
        // The port flag is a preference. It cannot establish head tracking.
        playback.updateSpatialObservation(.init(route: route, mode: mode, spatialAudioEnabled: port.isSpatialAudioEnabled))
    }

    private func outputIdentity(_ outputs: [AVAudioSessionPortDescription]) -> EqualizerOutputIdentity {
        guard outputs.count == 1, let port = outputs.first else { return .systemDefault }
        let category: String
        switch port.portType {
        case .builtInSpeaker: category = "Built-in speaker"
        case .builtInReceiver: category = "Built-in receiver"
        case .headphones: category = "Wired headphones"
        case .bluetoothA2DP: category = "Bluetooth media audio"
        case .bluetoothLE: category = "Bluetooth LE audio"
        case .bluetoothHFP: category = "Bluetooth hands-free audio"
        case .airPlay: category = "AirPlay audio"
        case .usbAudio: category = "USB audio"
        case .carAudio: category = "CarPlay audio"
        case .HDMI: category = "HDMI audio"
        default: category = "Other audio output"
        }
        // A wired jack and built-in ports do not identify the attached headphone model.
        // CarPlay accessory identity is also deliberately category-scoped until physically verified.
        if [.headphones, .builtInSpeaker, .builtInReceiver, .carAudio].contains(port.portType) {
            return .category(port.portType.rawValue, name: category)
        }
        // AVAudioSessionRoute.h documents UID as a system-assigned port identifier.
        // Hash it for local matching; never display/log the raw value or promise persistence across OS changes.
        return .systemIdentifier(port.uid, name: port.portName, category: port.portType.rawValue, categoryName: category)
    }
}
