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
    var queueEntries: [QueueEntry] { controller.queue }
    var isPlaying: Bool { controller.isPlaying }
    var isActivelyPlaying: Bool { controller.phase == .playing }
    var visualization: PlaybackVisualization { controller.visualization }
    var isPreparing: Bool { controller.phase == .preparing }
    var position: Double { controller.playhead.elapsed }
    var duration: Double { controller.playhead.duration }
    var error: String? { presentationError ?? controller.error }
    var sourceDescription: String { controller.sourceDescription }
    var processingDescription: String { controller.processingDescription }
    var outputDescription: String { controller.outputDescription }
    var canUndoQueue: Bool { controller.canUndoQueue }
    var equalizerSettings: EqualizerSettings { controller.equalizerSettings }
    var equalizerStatus: EqualizerProcessingStatus? { controller.equalizerStatus }
    var equalizerError: String? { controller.equalizerError }
    /// The observed PCM rate, independent of the source and physical output formats.
    var equalizerSampleRate: Double? { controller.equalizerStatus?.sampleRate }
    var sleepTimerDescription: String? { controller.sleepTimerDescription }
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
