import RevAMPedDomain
#if canImport(SwiftUI)
import SwiftUI

private struct PrismPaletteKey: EnvironmentKey {
    static let defaultValue: ArtworkPalette? = nil
}

extension EnvironmentValues {
    /// Selected artwork atmosphere. Text, status semantics and original cover pixels are unaffected.
    public var prismPalette: ArtworkPalette? {
        get { self[PrismPaletteKey.self] }
        set { self[PrismPaletteKey.self] = newValue }
    }
}

#endif

enum PrismAtmosphere {
    /// The native gradient and portable contrast checks use the same swatches.
    static func backgroundSwatches(_ palette: ArtworkPalette?, dark: Bool) -> [ArtworkColor] {
        let base = dark
            ? ArtworkColor(red: 16 / 255, green: 20 / 255, blue: 38 / 255)
            : ArtworkColor(red: 244 / 255, green: 247 / 255, blue: 1)
        guard let palette else {
            let middle = dark
                ? ArtworkColor(red: 0.065, green: 0.075, blue: 0.105)
                : ArtworkColor(red: 1, green: 1, blue: 1)
            return [base, middle, base]
        }
        let amounts = dark ? [0.08, 0.20, 0.08] : [0.045, 0.08, 0.045]
        return zip([palette.primary, palette.secondary, palette.accent], amounts).map { swatch, amount in
            mix(base, swatch, amount: amount)
        }
    }

    #if canImport(SwiftUI)
    static func background(_ palette: ArtworkPalette?, dark: Bool) -> [Color] {
        backgroundSwatches(palette, dark: dark).map(color)
    }

    static func ribbon(_ palette: ArtworkPalette?, dark: Bool) -> [Color] {
        guard let palette else { return [Prism.azure, Prism.orchid, Prism.amber, Prism.glacier] }
        return [palette.primary, palette.secondary, palette.accent].map { swatch in
            let luminance = swatch.red * 0.2126 + swatch.green * 0.7152 + swatch.blue * 0.0722
            if dark && luminance < 0.2 {
                return color(mix(swatch, ArtworkColor(red: 1, green: 1, blue: 1), amount: 0.3))
            }
            if !dark && luminance > 0.8 {
                return color(mix(swatch, ArtworkColor(red: 0.1, green: 0.1, blue: 0.2), amount: 0.2))
            }
            return color(swatch)
        }
    }

    private static func color(_ swatch: ArtworkColor) -> Color {
        Color(red: swatch.red, green: swatch.green, blue: swatch.blue)
    }
    #endif

    private static func mix(_ first: ArtworkColor, _ second: ArtworkColor, amount: Double) -> ArtworkColor {
        ArtworkColor(red: first.red * (1 - amount) + second.red * amount,
                     green: first.green * (1 - amount) + second.green * amount,
                     blue: first.blue * (1 - amount) + second.blue * amount)
    }
}
