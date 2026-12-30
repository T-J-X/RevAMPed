/// Content presented beside the real transport controls in native Now Playing.
/// Presentation is transient; opening a new player starts with artwork.
public enum PrismPlayerPresentation: String, CaseIterable, Identifiable, Sendable {
    case artwork, visualizer, lyrics

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .artwork: "Artwork"
        case .visualizer: "Visualizer"
        case .lyrics: "Lyrics"
        }
    }

    public var systemImage: String {
        switch self {
        case .artwork: "photo"
        case .visualizer: "waveform.path"
        case .lyrics: "quote.bubble"
        }
    }
}

/// SwiftUI requires a nonempty slider range even when playback has no duration.
/// Keep that placeholder out of the displayed clock and every seek request.
public struct PlayerScrubRange: Equatable, Sendable {
    public let duration: Double

    public init(duration: Double) {
        self.duration = duration.isFinite && duration > 0 ? duration : 0
    }

    public var isAvailable: Bool { duration > 0 }
    public var bounds: ClosedRange<Double> { 0...(isAvailable ? duration : 1) }

    public func seekTarget(_ seconds: Double) -> Double? {
        guard isAvailable, seconds.isFinite else { return nil }
        return min(max(0, seconds), duration)
    }

    public func position(_ seconds: Double) -> Double {
        seekTarget(seconds) ?? 0
    }

    /// Retain each platform's usual clock. Whole seconds alone would label
    /// both ends of a short clip 0:00. Only the label rounds to milliseconds.
    public func timeLabel(_ seconds: Double, clock: (Double) -> String) -> String {
        guard isAvailable, seconds.isFinite else { return "–:––" }
        let time = position(seconds)
        guard time < Double(Int64.max) else { return "–:––" }
        if duration >= 1 { return clock(time) }
        if time > 0 && time < 0.001 { return "<1 ms" }
        return "\(Int((time * 1_000).rounded())) ms"
    }
}
