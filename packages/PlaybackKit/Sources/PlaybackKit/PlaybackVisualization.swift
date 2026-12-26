import Foundation
import Observation

/// Real post-EQ sample levels from the latest completed PCM block.
/// This describes decoded playback data, not a spectrum or measured physical output.
public typealias PlaybackVisualizationSnapshot = PlaybackVisualizationLevels

/// Seconds relative to this visualization authority's one private ContinuousClock origin.
/// This is an authority observation/evaluation time, not a hardware capture timestamp.
public struct PlaybackVisualizationTime: Equatable, Sendable {
    /// Opaque clock identity shared by observation and evaluation within this authority.
    public let clockDomainID: UUID
    /// Finite nonnegative elapsed monotonic seconds from that private origin.
    public let seconds: Double
}

/// One completed block first observed by the existing playback sampler.
public struct PlaybackVisualizationFrame: Equatable, Sendable {
    /// Coherent actual DSP identity/aggregate levels; not frequency-band or output measurements.
    public let block: PlaybackVisualizationBlock
    /// First observation time; polling the same block never changes this value.
    public let observedAt: PlaybackVisualizationTime
}

/// One immutable coherent publication for narrow native visual consumers.
public struct PlaybackVisualizationState: Equatable, Sendable {
    /// Existing playback authority's source generation, absent when inactive.
    public let playbackGenerationID: UUID?
    /// Current actual queue occurrence, distinct from a track identity.
    public let occurrenceID: UUID?
    /// Updated by the existing sampler even when a block's levels/identity stop changing.
    public let evaluationTime: PlaybackVisualizationTime?
    /// Nil for unavailable or expired blocks; available zero is a valid silent frame.
    public let frame: PlaybackVisualizationFrame?
    /// Inactive state carries no previous playback metadata or measured data.
    public static let unavailable = Self(playbackGenerationID: nil, occurrenceID: nil,
                                        evaluationTime: nil, frame: nil)
}

/// Internal fence for the existing sampler; it does not start work or own another timer.
struct PlaybackVisualizationSession: Equatable, Sendable {
    let id: UUID
    let playbackGenerationID: UUID
    let occurrenceID: UUID
}

/// High-frequency visualization invalidation is isolated from queue and library state.
@MainActor @Observable
public final class PlaybackVisualization {
    public internal(set) var snapshot: PlaybackVisualizationSnapshot = .unavailable
    /// Narrow observable stamped state; consumers must observe this publication for expiry.
    public private(set) var state: PlaybackVisualizationState = .unavailable
    /// Five nominal 20Hz sampler intervals; expiry is evaluated on the existing sampler tick.
    public static let maximumObservationAge = 0.25
    @ObservationIgnored private let clock = ContinuousClock()
    @ObservationIgnored let clockOrigin = ContinuousClock.now
    @ObservationIgnored private let clockDomainID = UUID()
    @ObservationIgnored private var activeSession: PlaybackVisualizationSession?
    @ObservationIgnored private var lastObservation: PlaybackVisualizationFrame?
    public init() {}

    /// Called by the existing controller before its sole sampling task starts.
    func beginSession(playbackGenerationID: UUID, occurrenceID: UUID) -> PlaybackVisualizationSession {
        if let activeSession, activeSession.playbackGenerationID == playbackGenerationID,
           activeSession.occurrenceID == occurrenceID { return activeSession }
        clear()
        let session = PlaybackVisualizationSession(id: UUID(), playbackGenerationID: playbackGenerationID,
                                                   occurrenceID: occurrenceID)
        activeSession = session
        return session
    }

    /// Synchronously fences old tasks and removes both publication formats.
    func clear() {
        activeSession = nil
        lastObservation = nil
        state = .unavailable
        snapshot = .unavailable
    }

    /// Production calls this once from the existing task; injected instants permit offline tests.
    /// A stale session cannot change a newer publication. No render-thread clock call is added.
    @discardableResult
    func publish(block: PlaybackVisualizationBlock?, for session: PlaybackVisualizationSession,
                 at instant: ContinuousClock.Instant? = nil) -> Bool {
        guard activeSession == session else { return false }
        let duration = clockOrigin.duration(to: instant ?? clock.now).components
        let seconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        guard seconds.isFinite, seconds >= 0 else {
            state = .unavailable
            snapshot = .unavailable
            return true
        }
        let now = PlaybackVisualizationTime(clockDomainID: clockDomainID, seconds: seconds)
        var admitted: PlaybackVisualizationFrame?
        if let block {
            if let previous = lastObservation {
                if block.epoch > previous.block.epoch
                    || (block.epoch == previous.block.epoch && block.sequence > previous.block.sequence) {
                    lastObservation = .init(block: block, observedAt: now)
                }
                // Equal identities cannot change payload or timestamp; regressed identities and
                // complete integer wrap cannot become fresh without a new authority session.
            } else {
                lastObservation = .init(block: block, observedAt: now)
            }
            if let observation = lastObservation, observation.block == block {
                let age = now.seconds - observation.observedAt.seconds
                if (0...Self.maximumObservationAge).contains(age) { admitted = observation }
            }
        }
        state = .init(playbackGenerationID: session.playbackGenerationID, occurrenceID: session.occurrenceID,
                      evaluationTime: now, frame: admitted)
        let levels = admitted?.block.levels ?? .unavailable
        if snapshot != levels { snapshot = levels }
        return true
    }
}
