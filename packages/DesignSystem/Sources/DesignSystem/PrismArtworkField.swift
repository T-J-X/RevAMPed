import Foundation
import RevAMPedDomain
#if canImport(SwiftUI)
import SwiftUI

/// A static, opaque artwork-colour atmosphere for white foreground content.
///
/// Every colour has linear sRGB luminance below 0.10. Normal compositing and
/// device-space gradients preserve that bound; callers control safe-area coverage.
public struct PrismArtworkField: View {
    @Environment(\.prismPalette) private var palette
    @AppStorage("useArtworkColors") private var useArtworkColors = true
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    /// Creates a field using the selected artwork palette, or the Prism seed colours.
    public init() {}

    public var body: some View {
        let colours = ArtworkFieldColours(palette: useArtworkColors ? palette : nil)

        GeometryReader { geometry in
            if reduceTransparency || contrast == .increased {
                colours.solid
            } else {
                let radius = max(geometry.size.width, geometry.size.height)

                ZStack {
                    Rectangle().fill(.linearGradient(
                        Gradient(colors: [colours.depth, colours.ground, colours.depth]).colorSpace(.device),
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                    Rectangle().fill(.radialGradient(
                        Gradient(stops: [
                            .init(color: colours.primary, location: 0),
                            .init(color: colours.primary.opacity(0.74), location: 0.32),
                            .init(color: colours.primary.opacity(0), location: 1)
                        ]).colorSpace(.device),
                        center: UnitPoint(x: 0.06, y: 0.18),
                        endRadius: radius * 0.88
                    ))
                    Rectangle().fill(.radialGradient(
                        Gradient(stops: [
                            .init(color: colours.secondary, location: 0),
                            .init(color: colours.secondary.opacity(0.8), location: 0.26),
                            .init(color: colours.secondary.opacity(0), location: 1)
                        ]).colorSpace(.device),
                        center: UnitPoint(x: 1.04, y: 0.9),
                        endRadius: radius * 0.86
                    ))
                    Rectangle().fill(.radialGradient(
                        Gradient(stops: [
                            .init(color: colours.accent.opacity(0), location: 0),
                            .init(color: colours.accent.opacity(0.12), location: 0.32),
                            .init(color: colours.accent, location: 0.48),
                            .init(color: colours.accent.opacity(0.18), location: 0.60),
                            .init(color: colours.accent.opacity(0), location: 0.86)
                        ]).colorSpace(.device),
                        center: UnitPoint(x: 1.08, y: -0.14),
                        endRadius: radius * 0.9
                    ))
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct ArtworkFieldColours {
    let depth: Color
    let ground: Color
    let primary: Color
    let secondary: Color
    let accent: Color
    let solid: Color

    init(palette: ArtworkPalette?) {
        let first = palette?.primary ?? ArtworkColor(red: 36 / 255, green: 107 / 255, blue: 253 / 255)
        let second = palette?.secondary ?? ArtworkColor(red: 217 / 255, green: 54 / 255, blue: 170 / 255)
        let third = palette?.accent ?? ArtworkColor(red: 1, green: 181 / 255, blue: 46 / 255)

        depth = Self.colour(first, luminance: 0.008)
        ground = Self.colour(second, luminance: 0.025)
        primary = Self.colour(first, luminance: 0.085)
        secondary = Self.colour(second, luminance: 0.075)
        accent = Self.colour(third, luminance: 0.095)
        solid = Self.colour(first, luminance: 0.035)
    }

    private static func colour(_ swatch: ArtworkColor, luminance target: Double) -> Color {
        let rgb = ArtworkFieldMapping.rgb(swatch, luminance: target)
        return Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: 1)
    }
}
#endif

enum ArtworkFieldMapping {
    /// The exact sRGB components passed to the static field, before any platform clamping.
    static func rgb(_ swatch: ArtworkColor, luminance target: Double) -> (red: Double, green: Double, blue: Double) {
        let peak = max(swatch.red, swatch.green, swatch.blue)
        guard peak > 0 else { return (0, 0, 0) }

        // On the linear segment of sRGB the common divisor cancels. Applying it
        // first could round the smallest nonzero channels down to black.
        let linearSegment = peak <= 0.04045
        let divisor = linearSegment ? peak : PlayerAtmosphereStyle.linear(peak)
        func normalized(_ component: Double) -> Double {
            (linearSegment ? component : PlayerAtmosphereStyle.linear(component)) / divisor
        }
        let red = normalized(swatch.red), green = normalized(swatch.green), blue = normalized(swatch.blue)
        // A normalized channel is always 1, keeping luminance away from zero.
        // Stop at the edge of the gamut to preserve the original hue.
        let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        let scale = min(target / luminance, 1)
        return (encoded(red * scale), encoded(green * scale), encoded(blue * scale))
    }

    private static func encoded(_ component: Double) -> Double {
        component <= 0.0031308 ? component * 12.92 : 1.055 * pow(component, 1 / 2.4) - 0.055
    }
}
