import Foundation

/// Opaque current authority epochs; none is derived from a title or server resource URL.
public struct EQReactiveIdentity: Equatable, Sendable {
    public let accountContextID: UUID
    public let occurrenceID: UUID
    public let playbackGenerationID: UUID

    /// The existing account/playback authority supplies these identities.
    public init(accountContextID: UUID, occurrenceID: UUID, playbackGenerationID: UUID) {
        self.accountContextID = accountContextID
        self.occurrenceID = occurrenceID
        self.playbackGenerationID = playbackGenerationID
    }
}

/// Seconds from an authority-defined monotonic clock origin, never a wall-clock Date.
public struct EQMonotonicTime: Equatable, Sendable {
    public let clockDomainID: UUID
    public let seconds: Double

    /// Use the same ContinuousClock origin/domain for observation and evaluation.
    public init(clockDomainID: UUID, seconds: Double) {
        self.clockDomainID = clockDomainID
        self.seconds = seconds
    }
}

/// A coherent completed observation issued by the existing DSP/playback authority.
public struct EQLevelObservation: Equatable, Sendable {
    public let identity: EQReactiveIdentity?
    public let sequence: UInt64
    public let observedAt: EQMonotonicTime?
    public let rms: Double
    public let peak: Double
    public let isAvailable: Bool

    /// A UI must not refresh this timestamp merely by reading cached numbers.
    public init(identity: EQReactiveIdentity?, sequence: UInt64, observedAt: EQMonotonicTime?,
                rms: Double, peak: Double, isAvailable: Bool) {
        self.identity = identity
        self.sequence = sequence
        self.observedAt = observedAt
        self.rms = rms
        self.peak = peak
        self.isAvailable = isAvailable
    }
}

/// Current source facts, independent of EQ controls and artwork rendering.
public struct EQReactiveSignal: Equatable, Sendable {
    public enum PlaybackState: Equatable, Sendable { case idle, waiting, playing, paused }
    public let currentIdentity: EQReactiveIdentity?
    public let frame: EQLevelObservation?
    public let evaluationTime: EQMonotonicTime?
    public let playback: PlaybackState
    public let minimumFrameSequence: UInt64?

    /// Sequence validation applies only within the supplied current playback generation.
    /// While requested/playing, the existing sampler must publish observable evaluation ticks
    /// or an unavailable observation on expiry even if the completed block stops changing.
    /// A caller's cached value alone cannot invalidate a SwiftUI consumer after its deadline.
    public init(currentIdentity: EQReactiveIdentity? = nil, frame: EQLevelObservation? = nil,
                evaluationTime: EQMonotonicTime? = nil, playback: PlaybackState = .idle,
                minimumFrameSequence: UInt64? = nil) {
        self.currentIdentity = currentIdentity
        self.frame = frame
        self.evaluationTime = evaluationTime
        self.playback = playback
        self.minimumFrameSequence = minimumFrameSequence
    }
}

/// Live user/system conditions. Accessibility adapts decoration separately from measured facts.
public struct EQReactiveConditions: Equatable, Sendable {
    public let wantsDecoration: Bool
    public let wantsMeasuredFeedback: Bool
    public let isVisible: Bool
    public let isWindowActive: Bool
    public let isAppActive: Bool
    public let lowPower: Bool
    public let thermalLimited: Bool
    public let reduceMotion: Bool
    public let reduceTransparency: Bool
    public let increasedContrast: Bool

    /// Hidden/inactive/energy-limited surfaces never request or retain displayed audio levels.
    public init(wantsDecoration: Bool = true, wantsMeasuredFeedback: Bool = true,
                isVisible: Bool = true, isWindowActive: Bool = true, isAppActive: Bool = true,
                lowPower: Bool = false, thermalLimited: Bool = false, reduceMotion: Bool = false,
                reduceTransparency: Bool = false, increasedContrast: Bool = false) {
        self.wantsDecoration = wantsDecoration
        self.wantsMeasuredFeedback = wantsMeasuredFeedback
        self.isVisible = isVisible
        self.isWindowActive = isWindowActive
        self.isAppActive = isAppActive
        self.lowPower = lowPower
        self.thermalLimited = thermalLimited
        self.reduceMotion = reduceMotion
        self.reduceTransparency = reduceTransparency
        self.increasedContrast = increasedContrast
    }
}

/// Why no current measured feedback is admitted. Reasons contain no secret/media text.
public enum EQReactiveQuietReason: Equatable, Sendable {
    case disabled, idle, paused, waiting, hidden, inactive, lowPower, thermal
    case missingIdentity, mismatchedIdentity, missingFrame, unavailable, missingClock
    case differentClock, invalidClock, futureFrame, staleFrame, sequenceRegressed, invalidLevels
}

/// Aggregate level state, never band energy, beat detection or physical output fidelity.
public enum EQReactiveStatus: Equatable, Sendable {
    case measured, silence, quiet(EQReactiveQuietReason)
}

/// How optional content decoration adapts; the native glass material remains system controlled.
public enum EQDecorationMode: Equatable, Sendable { case fluid, restrained, still }

/// Narrow render facts for a decorative leaf and an accessible nonmoving level label.
public struct EQReactivePresentation: Equatable, Sendable {
    public let status: EQReactiveStatus
    public let rms: Double?
    public let peak: Double?
    public let decorationEnergy: Double
    public let peakAccent: Double
    public let decorationMode: EQDecorationMode
    public let requestsLevels: Bool
}

/// Pure bounded admission and decorative mapping; owns no sampler, gains, player or clock.
public enum EQReactivePolicy {
    /// Five nominal20Hz observation intervals; a design bound, not measured pipeline latency.
    public static let maximumObservationAge = 0.25

    /// Reject stale or unverified source facts, while adapting useful measured feedback.
    public static func presentation(signal: EQReactiveSignal, conditions: EQReactiveConditions) -> EQReactivePresentation {
        presentation(conditions: conditions) { signal }
    }

    /// Reading the shared meter registers a dependency in SwiftUI. Decide whether
    /// this window needs it first, even when another window keeps the meter live.
    static func presentation(conditions: EQReactiveConditions, readSignal: () -> EQReactiveSignal) -> EQReactivePresentation {
        let mode: EQDecorationMode = !conditions.wantsDecoration || conditions.reduceMotion ? .still
            : conditions.reduceTransparency || conditions.increasedContrast ? .restrained : .fluid
        // The contrast and transparency fallbacks paint an opaque background.
        // Only a visible level label can use measurements on those surfaces.
        let wantsLevels = conditions.wantsMeasuredFeedback || mode == .fluid
        func quiet(_ reason: EQReactiveQuietReason, requests: Bool = false) -> EQReactivePresentation {
            .init(status: .quiet(reason), rms: nil, peak: nil, decorationEnergy: 0, peakAccent: 0,
                  decorationMode: .still, requestsLevels: requests)
        }
        guard wantsLevels else { return quiet(.disabled) }
        guard conditions.isVisible else { return quiet(.hidden) }
        guard conditions.isAppActive, conditions.isWindowActive else { return quiet(.inactive) }
        guard !conditions.lowPower else { return quiet(.lowPower) }
        guard !conditions.thermalLimited else { return quiet(.thermal) }
        let signal = readSignal()
        switch signal.playback {
        case .idle: return quiet(.idle)
        case .paused: return quiet(.paused)
        case .waiting: return quiet(.waiting)
        case .playing: break
        }
        guard let current = signal.currentIdentity else { return quiet(.missingIdentity, requests: true) }
        guard let frame = signal.frame else { return quiet(.missingFrame, requests: true) }
        guard frame.isAvailable else { return quiet(.unavailable, requests: true) }
        guard let frameIdentity = frame.identity else { return quiet(.missingIdentity, requests: true) }
        guard current == frameIdentity else { return quiet(.mismatchedIdentity, requests: true) }
        guard let observed = frame.observedAt, let now = signal.evaluationTime else { return quiet(.missingClock, requests: true) }
        guard observed.clockDomainID == now.clockDomainID else { return quiet(.differentClock, requests: true) }
        guard observed.seconds.isFinite, now.seconds.isFinite, observed.seconds >= 0, now.seconds >= 0 else {
            return quiet(.invalidClock, requests: true)
        }
        let age = now.seconds - observed.seconds
        guard age >= 0 else { return quiet(.futureFrame, requests: true) }
        guard age <= maximumObservationAge else { return quiet(.staleFrame, requests: true) }
        if let minimum = signal.minimumFrameSequence, frame.sequence < minimum { return quiet(.sequenceRegressed, requests: true) }
        guard frame.rms.isFinite, frame.peak.isFinite, frame.rms >= 0, frame.peak >= 0,
              frame.rms <= frame.peak + max(1, frame.peak) * 1e-9 else { return quiet(.invalidLevels, requests: true) }
        let silent = frame.rms == 0 && frame.peak == 0
        let energy = mode == .still ? 0 : sqrt(min(1, frame.rms))
        let accent = mode == .still ? 0 : min(1, frame.peak)
        return .init(status: silent ? .silence : .measured, rms: frame.rms, peak: frame.peak,
                     decorationEnergy: mode == .restrained ? energy * 0.15 : energy,
                     peakAccent: mode == .restrained ? accent * 0.15 : accent,
                     decorationMode: mode, requestsLevels: true)
    }
}
