import Foundation

/// Only the live playback owner emits these. An observation has no URL, path,
/// credential, playlist title, device route, or remote reporting authority.
public enum ListeningObservation: Sendable {
    case progress(occurrence: UUID, recording: MediaID, position: Double, duration: Double)
    case interrupted
    case finished
}

public struct QualifiedListen: Hashable, Sendable {
    public let id: UUID
    public let recording: MediaID
    public let observedSeconds: Double
}

/// A play qualifies once per pass at half its duration or four minutes, whichever
/// comes first. Seeking, buffering, suspended callbacks and a retry of the same
/// occurrence contribute no jump. The user may pause collection independently.
public struct ListeningProgress: Sendable {
    private struct Pass: Sendable {
        let id = UUID()
        let occurrence: UUID
        let recording: MediaID
        var lastPosition: Double?
        var lastTime: ContinuousClock.Instant?
        var observed: Double = 0
        var counted = false
    }
    private var pass: Pass?
    public init() {}

    public mutating func receive(_ observation: ListeningObservation,
                                 at now: ContinuousClock.Instant = .now) -> QualifiedListen? {
        switch observation {
        case .finished:
            pass = nil
        case .interrupted:
            pass?.lastPosition = nil
            pass?.lastTime = nil
        case let .progress(occurrence, recording, position, duration):
            guard duration.isFinite, duration > 0, position.isFinite,
                  position >= 0, position <= duration + 0.25 else {
                pass?.lastPosition = nil
                pass?.lastTime = nil
                return nil
            }
            if pass?.occurrence != occurrence || pass?.recording != recording {
                pass = .init(occurrence: occurrence, recording: recording)
            }
            guard var current = pass, !current.counted else { return nil }
            let previous = current.lastPosition, previousTime = current.lastTime
            current.lastPosition = min(position, duration)
            current.lastTime = now
            defer { pass = current }
            guard let previous, let previousTime else { return nil }
            let components = previousTime.duration(to: now).components
            let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
            let movement = min(position, duration) - previous
            guard seconds > 0, seconds <= 2, movement > 0, movement <= seconds + 0.15 else { return nil }
            current.observed += min(seconds, movement)
            guard current.observed >= min(duration / 2, 240) else { return nil }
            current.counted = true
            return .init(id: current.id, recording: recording, observedSeconds: current.observed)
        }
        return nil
    }
}
