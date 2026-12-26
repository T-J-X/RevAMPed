import AVFAudio
import Foundation
import MediaPlayer
import PlaybackKit
import RevAMPedDomain
import UIKit

/// The native system presentation sends every command to the app's sole player.
@MainActor
final class SystemPlaybackAdapter {
    private let playback: PlaybackController
    private let artworkData: (@Sendable (Track) async -> Data?)?
    private var observerID: UUID?
    private var commandTargets: [(MPRemoteCommand, Any)] = []
    private var notifications: [any NSObjectProtocol] = []
    private var artworkTask: Task<Void, Never>?
    private var artworkGeneration: UUID?
    private var artwork: MPMediaItemArtwork?
    private var sessionActive = false
    private var lifecycleGeneration: UUID?

    init(playback: PlaybackController, artworkData: (@Sendable (Track) async -> Data?)? = nil) {
        self.playback = playback; self.artworkData = artworkData
    }
    isolated deinit { stop() }

    /// Registers commands without interrupting other audio until playback is requested.
    func start() throws {
        guard lifecycleGeneration == nil else { return }
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
        let generation = UUID()
        lifecycleGeneration = generation
        observerID = playback.addStateObserver { [weak self] in self?.update() }
        installCommands(generation: generation)
        observeSession(generation: generation)
        updateRoute()
        update()
    }
    func stop() {
        guard lifecycleGeneration != nil else { return }
        lifecycleGeneration = nil
        if let observerID { playback.removeStateObserver(observerID) }; observerID = nil
        for (command, target) in commandTargets {
            command.isEnabled = false
            command.removeTarget(target)
        }
        commandTargets = []
        notifications.forEach { NotificationCenter.default.removeObserver($0) }; notifications = []
        artworkTask?.cancel(); artworkTask = nil; artwork = nil; artworkGeneration = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        if sessionActive { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        sessionActive = false
    }
    private func installCommands(generation: UUID) {
        let center = MPRemoteCommandCenter.shared()
        bind(center.playCommand, generation: generation) { [weak playback] in playback?.resume() }
        bind(center.pauseCommand, generation: generation) { [weak playback] in
            guard let playback, playback.isPlaying || playback.phase == .preparing else { return }
            playback.pause()
        }
        bind(center.togglePlayPauseCommand, generation: generation) { [weak playback] in playback?.toggle() }
        bind(center.stopCommand, generation: generation) { [weak playback] in playback?.stop() }
        bind(center.nextTrackCommand, generation: generation) { [weak self] in
            guard let self, hasNextEntry else { return }
            await playback.next()
        }
        bind(center.previousTrackCommand, generation: generation) { [weak playback] in await playback?.previous() }
        let target = center.changePlaybackPositionCommand.addTarget { @Sendable [weak self] event in
            guard let position = event as? MPChangePlaybackPositionCommandEvent, position.positionTime.isFinite else { return .commandFailed }
            let seconds = position.positionTime
            Task { @MainActor [weak self] in
                guard let self, lifecycleGeneration == generation, canSeek else { return }
                playback.seek(to: seconds)
            }
            return .success
        }
        commandTargets.append((center.changePlaybackPositionCommand, target))
    }
    private func bind(_ command: MPRemoteCommand, generation: UUID, action: @escaping @MainActor @Sendable () async -> Void) {
        let target = command.addTarget { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in
                // Removing a target cannot retract a callback already queued on the main actor.
                guard let self, lifecycleGeneration == generation, playback.currentTrack != nil else { return }
                await action()
            }
            return .success
        }
        commandTargets.append((command, target))
    }
    private var hasNextEntry: Bool {
        guard let index = playback.queue.firstIndex(where: { $0.id == playback.currentEntryID }) else { return false }
        return index + 1 < playback.queue.count || playback.repeatMode == .all
    }
    private var canSeek: Bool {
        playback.currentTrack != nil && playback.playhead.duration.isFinite && playback.playhead.duration > 0
    }
    private func update() {
        guard lifecycleGeneration != nil else { return }
        if (playback.isPlaying || playback.phase == .preparing), !sessionActive {
            do {
                try AVAudioSession.sharedInstance().setActive(true)
                sessionActive = true
                updateRoute()
            } catch {
                playback.pause()
                return
            }
        }
        let center = MPRemoteCommandCenter.shared()
        let hasTrack = playback.currentTrack != nil
        center.playCommand.isEnabled = hasTrack
        center.pauseCommand.isEnabled = playback.isPlaying || playback.phase == .preparing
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
    private func observeSession(generation: UUID) {
        let center = NotificationCenter.default
        notifications.append(center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, lifecycleGeneration == generation else { return }
                // Require deliberate resume after an interruption, preserving any subsequent user pause.
                sessionActive = false; playback.pause()
            }
        })
        notifications.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] notification in
            let removed = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            Task { @MainActor [weak self] in
                guard let self, lifecycleGeneration == generation else { return }
                if removed { playback.pause() }
                updateRoute()
            }
        })
        notifications.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, lifecycleGeneration == generation else { return }
                playback.stop(); sessionActive = false
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
                updateRoute()
            }
        })
    }
    private func updateRoute() {
        let session = AVAudioSession.sharedInstance()
        let names = session.currentRoute.outputs.map(\.portName).joined(separator: ", ")
        playback.updateOutput(description: "\(names.isEmpty ? "System output" : names) · endpoint fidelity unverified",
                              sampleRate: sessionActive ? session.sampleRate : nil, identity: outputIdentity(session.currentRoute.outputs))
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
