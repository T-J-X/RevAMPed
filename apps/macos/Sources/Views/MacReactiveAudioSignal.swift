import Foundation
import PlaybackKit

/// Maps the existing audio authority's completed measurement without running a UI clock.
enum MacReactiveAudioSignal {
    static func make(
        state: PlaybackVisualizationState,
        libraryContextID: UUID,
        currentOccurrenceID: UUID?,
        playback: EQReactiveSignal.PlaybackState,
        canUseLibrary: Bool
    ) -> EQReactiveSignal {
        guard canUseLibrary else { return .init() }
        guard let occurrence = currentOccurrenceID,
              state.occurrenceID == occurrence,
              let generation = state.playbackGenerationID else {
            return .init(playback: playback)
        }
        let identity = EQReactiveIdentity(accountContextID: libraryContextID,
                                          occurrenceID: occurrence,
                                          playbackGenerationID: generation)
        let frame = state.frame.map { frame in
            EQLevelObservation(identity: identity, sequence: frame.block.sequence,
                               observedAt: time(frame.observedAt),
                               rms: Double(frame.block.levels.rms),
                               peak: Double(frame.block.levels.peak),
                               isAvailable: frame.block.levels.isAvailable)
        }
        return .init(currentIdentity: identity, frame: frame,
                     evaluationTime: state.evaluationTime.map(time), playback: playback)
    }

    private static func time(_ time: PlaybackVisualizationTime) -> EQMonotonicTime {
        .init(clockDomainID: time.clockDomainID, seconds: time.seconds)
    }
}
