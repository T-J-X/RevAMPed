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
