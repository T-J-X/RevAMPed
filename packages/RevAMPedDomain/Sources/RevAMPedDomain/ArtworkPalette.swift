import Foundation

/// A finite, normalized sRGB swatch, independent of any platform UI framework.
public struct ArtworkColor: Codable, Hashable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = Self.normalized(red)
        self.green = Self.normalized(green)
        self.blue = Self.normalized(blue)
    }

    private static func normalized(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 0
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(red: try values.decode(Double.self, forKey: .red),
                  green: try values.decode(Double.self, forKey: .green),
                  blue: try values.decode(Double.self, forKey: .blue))
    }
}

/// Extracted artwork colors for decorative atmosphere, never semantic status or text.
/// The source is account scoped; the revision hashes the actual sampled image bytes.
public struct ArtworkPalette: Codable, Hashable, Sendable {
    public let primary: ArtworkColor
    public let secondary: ArtworkColor
    public let accent: ArtworkColor
    public let source: MediaID
    public let artworkRevision: String

    public init(primary: ArtworkColor, secondary: ArtworkColor, accent: ArtworkColor,
                source: MediaID, artworkRevision: String) {
        self.primary = primary
        self.secondary = secondary
        self.accent = accent
        self.source = source
        self.artworkRevision = artworkRevision
    }
}
