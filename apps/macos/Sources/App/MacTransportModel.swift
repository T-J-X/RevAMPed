import Foundation
import Observation
import PlaybackKit
import RevAMPedDomain

/// The Mac presentation of the one application playback authority.
/// Frequent playback updates stay separate from library browsing state.
@MainActor
@Observable
final class MacTransportModel {
    @ObservationIgnored private let controller: PlaybackController
    private var presentationError: String?

    var currentTrack: Track? { controller.currentTrack }
    var currentEntryID: UUID? { controller.currentEntryID }
    var scrubContext: MacPlaybackScrub.Context? {
        currentEntryID.map { .init(occurrence: $0, revision: controller.queueRevisionID) }
    }
    var currentPlaybackPolicy: QueueEntryPlaybackPolicy { controller.currentEntry?.playbackPolicy ?? .automatic }
    var queueEntries: [QueueEntry] { controller.queue }
    var isPersonalQueue: Bool { controller.isPersonalQueue }
    var isPlaying: Bool { controller.isPlaying }
    var playbackRequested: Bool { controller.playbackRequested }
    var isActivelyPlaying: Bool { controller.phase == .playing }
    var visualization: PlaybackVisualization { controller.visualization }
    var isPreparing: Bool { controller.phase == .preparing }
    var position: Double { controller.playhead.elapsed }
    var duration: Double { controller.playhead.duration }
    var error: String? { presentationError ?? controller.error }
    var sourceDescription: String { controller.sourceDescription }
    var processingDescription: String { controller.processingDescription }
    var spatialAudioPreference: SpatialAudioPreference { controller.spatialAudioPreference }
    func setSpatialAudioPreference(_ value: SpatialAudioPreference) {
        controller.setSpatialAudioPreference(value)
    }
    var spatialSourceSummary: String? { controller.spatialSourceSummary }
    var spatialRenderingSummary: String? { controller.spatialRenderingSummary }
    var spatialTrackingSummary: String { controller.spatialTrackingSummary }
    var systemAudioProcessingReason: String? { controller.systemAudioProcessingReason }
    var upcomingInspectionID: UUID? { controller.upcomingInspectionID }

    /// Inspect only the opening the playback authority has already validated.
    /// This path never resolves a source or prepares additional audio.
    func inspectUpcomingAudio(id: UUID) async -> UpcomingAudioInspection? {
        guard let occurrence = currentEntryID, !Task.isCancelled, upcomingInspectionID == id else { return nil }
        let result = await controller.inspectUpcomingAudio(id: id)
        guard !Task.isCancelled, occurrence == currentEntryID, upcomingInspectionID == id,
              let result, result.id == id else { return nil }
        return result
    }
    var outputDescription: String { controller.outputDescription }
    var canUndoQueue: Bool { controller.canUndoQueue }
    var equalizerSettings: EqualizerSettings { controller.equalizerSettings }
    var equalizerStatus: EqualizerProcessingStatus? { controller.equalizerStatus }
    var equalizerError: String? { controller.equalizerError }
    /// The observed PCM rate, independent of the source and physical output formats.
    var equalizerSampleRate: Double? {
        systemAudioProcessingReason == nil ? controller.equalizerStatus?.sampleRate : nil
    }
    var sleepTimer: PlaybackSleepTimer { controller.sleepTimer }
    var sleepTimerDescription: String? {
        switch sleepTimer.mode {
        case .off: return nil
        case .duration:
            guard let seconds = sleepTimer.remainingSeconds(),
                  let remaining = MacSleepTimerAdmission.remainingLabel(seconds) else { return nil }
            return String(localized: "\(remaining) remaining")
        case .endOfTrack, .endOfAlbum:
            let target = queueEntries.first { $0.id == sleepTimer.targetOccurrenceID }?.track
            if sleepTimer.mode == .endOfAlbum {
                if let target { return String(localized: "End of album after \(target.title)") }
                return String(localized: "At end of album")
            }
            if let target { return String(localized: "After \(target.title)") }
            return String(localized: "At end of song")
        }
    }
    var isSleepTimerActive: Bool { controller.isSleepTimerActive }

    var volume: Double = 0.7 {
        didSet {
            let bounded = volume.isFinite ? min(max(volume, 0), 1) : 0.7
            if bounded != volume { volume = bounded }
            volumeDidChange?(bounded)
        }
    }

    @ObservationIgnored var volumeDidChange: (@MainActor (Double) -> Void)?

    var canSeek: Bool { currentTrack != nil && duration > 0 && !isPreparing }

    init(controller: PlaybackController) { self.controller = controller }

    func report(_ message: String?) { presentationError = message }
}
