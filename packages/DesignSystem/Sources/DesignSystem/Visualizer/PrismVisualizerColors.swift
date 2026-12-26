import RevAMPedDomain

/// Decorative swatches chosen explicitly or copied from artwork; no extraction provenance is implied.
public struct PrismVisualizerColors: Codable, Hashable, Sendable {
    public let primary: ArtworkColor
    public let secondary: ArtworkColor
    public let accent: ArtworkColor

    public init(primary: ArtworkColor, secondary: ArtworkColor, accent: ArtworkColor) {
        self.primary = primary
        self.secondary = secondary
        self.accent = accent
    }

    /// Copies extracted swatches without creating or altering an artwork identity.
    public init(artworkPalette: ArtworkPalette) {
        self.init(primary: artworkPalette.primary, secondary: artworkPalette.secondary, accent: artworkPalette.accent)
    }
}
