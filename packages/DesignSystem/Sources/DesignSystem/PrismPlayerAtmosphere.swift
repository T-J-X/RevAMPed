import Foundation
import RevAMPedDomain
#if canImport(SwiftUI)
import SwiftUI

/// The full player content backdrop, shared by Artwork, Visualizer and Lyrics.
/// Uses the existing extracted palette; its slow drift is decorative, never an audio meter.
/// Keep foreground native controls/glass in a sibling above this view. The caller owns
/// player/window visibility and must pass false when its listening surface is hidden.
public struct PrismPlayerAtmosphere: View {
    private let palette: ArtworkPalette?
    private let isActive: Bool
    private let colors: PrismVisualizerColors?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage("useArtworkColors") private var useArtworkColors = true
    @AppStorage("animateArtworkBackgrounds") private var animateArtworkBackgrounds = true
    @State private var isVisible = false
    @State private var permitsMotion = !ProcessInfo.processInfo.isLowPowerModeEnabled
        && ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue

    /// Pass an explicit saved Visualizer palette only for that presentation. Artwork
    /// and Lyrics normally omit it, preserving the genuine selected album atmosphere.
    public init(palette: ArtworkPalette?, isActive: Bool, colors: PrismVisualizerColors? = nil) {
        self.palette = palette
        self.isActive = isActive
        self.colors = colors
    }

    public var body: some View {
        let style = PlayerAtmosphereStyle(palette: palette, dark: colorScheme == .dark,
                                         increasedContrast: contrast == .increased, colors: colors,
                                         useArtworkColors: useArtworkColors)
        let canMove = PlayerAtmosphereMotion.permits(isActive: isActive, isVisible: isVisible,
            sceneActive: scenePhase == .active, reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency, increasedContrast: contrast == .increased,
            animationEnabled: animateArtworkBackgrounds, energyPermits: permitsMotion)
        PlayerAtmosphereField(style: style, canMove: canMove, solid: reduceTransparency || contrast == .increased)
            .ignoresSafeArea()
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { isVisible = true; updateEnergyPolicy() }
            .onDisappear { isVisible = false }
            .onScrollVisibilityChange(threshold: 0.05) { isVisible = $0 }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in updateEnergyPolicy() }
            .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in updateEnergyPolicy() }
    }

    private func updateEnergyPolicy() {
        permitsMotion = !ProcessInfo.processInfo.isLowPowerModeEnabled
            && ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
    }
}

/// Only this background leaf reads timeline dates. Player metadata and transport are
/// outside its invalidation subtree. Paused schedules do not keep a timer running.
private struct PlayerAtmosphereField: View {
    let style: PlayerAtmosphereStyle
    let canMove: Bool
    let solid: Bool
    @State private var clock = PlayerAtmosphereClock()

    var body: some View {
        if solid {
            style.solidColor
        } else {
            TimelineView(.animation(minimumInterval: PlayerAtmosphereMotion.refreshInterval, paused: !canMove)) { context in
                let elapsed = clock.elapsed(at: context.date)
                ZStack {
                    MeshGradient(width: 3, height: 3,
                        points: PlayerAtmosphereMotion.points(elapsed: elapsed),
                        colors: style.colors, background: style.solidColor,
                        // Device interpolation without colour smoothing stays in the tested
                        // swatch hull, including monochrome/bright artwork.
                        smoothsColors: false, colorSpace: .device)
                    PlayerAtmosphereRibbon(style: style, elapsed: elapsed)
                }
            }
            .onChange(of: canMove, initial: true) { _, active in clock.setRunning(active, at: .now) }
            .onDisappear { clock.setRunning(false, at: .now) }
        }
    }
}

/// One broad, opaque curved colour band. It shares the leaf's existing phase and
/// mapped artwork swatches; there is no blur, blend-mode boost or second clock.
private struct PlayerAtmosphereRibbon: View {
    let style: PlayerAtmosphereStyle
    let elapsed: TimeInterval

    var body: some View {
        Canvas(colorMode: .nonLinear) { context, size in
            guard let path = PlayerAtmosphereMotion.ribbon(elapsed: elapsed).path(in: size) else { return }
            context.fill(path, with: .linearGradient(Gradient(colors: style.ribbonColors),
                startPoint: CGPoint(x: 0, y: size.height), endPoint: CGPoint(x: size.width, y: 0)))
        }
    }
}

#endif

/// Opaque hue-preserving luminance mapping protects primary text without whitening
/// each channel. Primary/secondary artwork colour leads the center/right; the genuine
/// accent stays at an edge highlight instead of whitening most of a colourful album.
/// These are decorative swatches, never the original cover or semantic foreground colours.
struct PlayerAtmosphereStyle: Equatable, Sendable {
    let swatches: [ArtworkColor]

    init(palette source: ArtworkPalette?, dark: Bool, increasedContrast: Bool, colors: PrismVisualizerColors? = nil,
         useArtworkColors: Bool = true) {
        let palette = useArtworkColors ? source : nil
        let fallbackPrimary = ArtworkColor(red: 36.0 / 255, green: 107.0 / 255, blue: 253.0 / 255)
        let fallbackSecondary = ArtworkColor(red: 217.0 / 255, green: 54.0 / 255, blue: 170.0 / 255)
        let fallbackAccent = ArtworkColor(red: 1, green: 181.0 / 255, blue: 46.0 / 255)
        let primary = colors?.primary ?? (palette?.primary ?? fallbackPrimary)
        let secondary = colors?.secondary ?? (palette?.secondary ?? fallbackSecondary)
        let accent = colors?.accent ?? (palette?.accent ?? fallbackAccent)
        let targets: (primary: Double, secondary: Double, accent: Double) = dark
            ? (increasedContrast ? (0.008, 0.012, 0.017) : (0.032, 0.042, 0.060))
            : (increasedContrast ? (0.72, 0.76, 0.80) : (0.42, 0.46, 0.52))
        let first = Self.mapped(primary, luminance: targets.primary)
        let second = Self.mapped(secondary, luminance: targets.secondary)
        let third = Self.mapped(accent, luminance: targets.accent)
        swatches = [first, Self.mix(first, second, fraction: 0.16), third,
                    Self.mix(first, second, fraction: 0.12), Self.mix(first, second, fraction: 0.26), Self.mix(second, first, fraction: 0.15),
                    second, Self.mix(second, third, fraction: 0.12), Self.mix(second, first, fraction: 0.05)]
    }

    var ribbonSwatches: [ArtworkColor] { [swatches[0], swatches[6]] }
    #if canImport(SwiftUI)
    var colors: [Color] { swatches.map(Self.color) }
    var ribbonColors: [Color] { ribbonSwatches.map(Self.color) }
    var solidColor: Color { Self.color(swatches[0]) }
    #endif

    static func luminance(_ color: ArtworkColor) -> Double {
        0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
    }
    static func linear(_ component: Double) -> Double {
        component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
    }
    private static func encoded(_ component: Double) -> Double {
        component <= 0.0031308 ? component * 12.92 : 1.055 * pow(component, 1 / 2.4) - 0.055
    }
    private static func mapped(_ color: ArtworkColor, luminance target: Double) -> ArtworkColor {
        let red = linear(color.red), green = linear(color.green), blue = linear(color.blue)
        let maximum = max(red, green, blue)
        guard maximum > 0 else {
            let neutral = encoded(target)
            return .init(red: neutral, green: neutral, blue: neutral)
        }
        let normalizedRed = red / maximum, normalizedGreen = green / maximum, normalizedBlue = blue / maximum
        // Normalize first: dividing a target by a subnormal source luminance can
        // overflow even though the final displayed colour should be perfectly finite.
        let saturatedLuminance = 0.2126 * normalizedRed + 0.7152 * normalizedGreen + 0.0722 * normalizedBlue
        let scale = target / saturatedLuminance
        if scale <= 1 {
            return .init(red: encoded(normalizedRed * scale), green: encoded(normalizedGreen * scale), blue: encoded(normalizedBlue * scale))
        }
        // First use the source hue's full available gamut. Only a luminance target
        // outside that gamut requires mixing toward white; channel differences keep
        // their ratios. No minimum pedestal is added to channels that can stay vivid.
        let white = (target - saturatedLuminance) / (1 - saturatedLuminance)
        return .init(red: encoded(normalizedRed + (1 - normalizedRed) * white),
                     green: encoded(normalizedGreen + (1 - normalizedGreen) * white),
                     blue: encoded(normalizedBlue + (1 - normalizedBlue) * white))
    }
    private static func mix(_ first: ArtworkColor, _ second: ArtworkColor, fraction: Double) -> ArtworkColor {
        .init(red: first.red * (1 - fraction) + second.red * fraction,
              green: first.green * (1 - fraction) + second.green * fraction,
              blue: first.blue * (1 - fraction) + second.blue * fraction)
    }
    #if canImport(SwiftUI)
    private static func color(_ swatch: ArtworkColor) -> Color {
        Color(.sRGB, red: swatch.red, green: swatch.green, blue: swatch.blue, opacity: 1)
    }
    #endif
}

enum PlayerAtmosphereMotion {
    static let refreshInterval = 1.0 / 12
    static let cycleDuration = 168.0

    static func permits(isActive: Bool, isVisible: Bool, sceneActive: Bool, reduceMotion: Bool,
                        reduceTransparency: Bool, increasedContrast: Bool, animationEnabled: Bool, energyPermits: Bool) -> Bool {
        isActive && isVisible && sceneActive && !reduceMotion && !reduceTransparency && !increasedContrast && animationEnabled && energyPermits
    }

    static func points(elapsed: TimeInterval) -> [SIMD2<Float>] {
        let time = elapsed.isFinite ? max(0, elapsed).truncatingRemainder(dividingBy: cycleDuration) : 0
        let phase = time * 2 * .pi / cycleDuration
        let horizontal = Float(sin(phase)) * 0.14
        let vertical = Float(sin(phase * 2 + 0.7)) * 0.14
        let centerX = Float(cos(phase + 0.4)) * 0.11
        let centerY = Float(sin(phase + 1.2)) * 0.11
        return [.init(0, 0), .init(0.5 + horizontal, 0), .init(1, 0),
                .init(0, 0.5 + vertical), .init(0.5 + centerX, 0.5 + centerY), .init(1, 0.5 - vertical),
                .init(0, 1), .init(0.5 - horizontal, 1), .init(1, 1)]
    }

    static func ribbon(elapsed: TimeInterval) -> PlayerAtmosphereRibbonGeometry {
        let time = elapsed.isFinite ? max(0, elapsed).truncatingRemainder(dividingBy: cycleDuration) : 0
        let phase = time * 2 * .pi / cycleDuration
        let slide = sin(phase) * 0.035, rise = cos(phase) * 0.05, bend = sin(phase * 2 + 0.8) * 0.08
        return .init(upper: [.init(-0.12, 0.78 + rise), .init(0.14 + slide, 0.82 + rise + bend),
                             .init(0.50 - slide, 0.07 + rise - bend), .init(1.12, 0.02 + rise)],
                     lower: [.init(-0.12, 1.10 + rise), .init(0.14 + slide, 1.16 + rise + bend),
                             .init(0.50 - slide, 0.41 + rise - bend), .init(1.12, 0.31 + rise)])
    }
}

/// Normalized cubic edges extend just beyond the viewport so no end cap sweeps
/// across content. Matching monotone x controls keep the band broad and uninverted.
struct PlayerAtmosphereRibbonGeometry: Equatable, Sendable {
    let upper: [SIMD2<Double>]
    let lower: [SIMD2<Double>]

    func vertices(in size: CGSize) -> (upper: [CGPoint], lower: [CGPoint])? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        let top = upper.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        let bottom = lower.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        guard top.count == 4, bottom.count == 4,
              (top + bottom).allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        return (top, bottom)
    }

    #if canImport(SwiftUI)
    func path(in size: CGSize) -> Path? {
        guard let (top, bottom) = vertices(in: size) else { return nil }
        var path = Path()
        path.move(to: top[0])
        path.addCurve(to: top[3], control1: top[1], control2: top[2])
        path.addLine(to: bottom[3])
        path.addCurve(to: bottom[0], control1: bottom[2], control2: bottom[1])
        path.closeSubpath()
        return path
    }
    #endif
}

/// A pause keeps the same phase. Returning from background does not jump through
/// unseen elapsed time, and hidden views have no repeatForever/task/timer leftovers.
struct PlayerAtmosphereClock: Sendable {
    private var accumulated: TimeInterval = 0
    private var startedAt: Date?
    func elapsed(at date: Date) -> TimeInterval { accumulated + (startedAt.map { max(0, date.timeIntervalSince($0)) } ?? 0) }
    mutating func setRunning(_ running: Bool, at date: Date) {
        if running, startedAt == nil { startedAt = date }
        else if !running, startedAt != nil { accumulated = elapsed(at: date); startedAt = nil }
    }
}
