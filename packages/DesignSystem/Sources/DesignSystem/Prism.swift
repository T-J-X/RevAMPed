import SwiftUI
import RevAMPedDomain

/// RevAMPed's artwork-independent colour seeds. Foreground text remains system semantic.
public enum Prism {
    public static let ink = Color(red: 16 / 255, green: 20 / 255, blue: 38 / 255)
    public static let porcelain = Color(red: 244 / 255, green: 247 / 255, blue: 1)
    public static let azure = Color(red: 36 / 255, green: 107 / 255, blue: 253 / 255)
    public static let orchid = Color(red: 217 / 255, green: 54 / 255, blue: 170 / 255)
    public static let amber = Color(red: 1, green: 181 / 255, blue: 46 / 255)
    public static let glacier = Color(red: 127 / 255, green: 229 / 255, blue: 224 / 255)
    /// Tab, link and status tint. Decorative chrome keeps the original Azure seed.
    public static let actionTint = Color("ActionTint", bundle: .module)
    /// The vivid player field needs more contrast than the library background.
    public static let playerActionTint = Color("PlayerActionTint", bundle: .module)
    /// Readable secondary content text, with separate light, dark and increased-contrast assets.
    public static let secondaryText = Color("SecondaryText", bundle: .module)

    /// An explicit, shared response for app-authored discrete changes.
    public static func response(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .smooth
    }
}

/// A static colour field that leaves system foregrounds and native glass adaptation intact.
public struct PrismBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.prismPalette) private var palette
    @AppStorage("useArtworkColors") private var useArtworkColors = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    public init() {}

    public var body: some View {
        let effective = useArtworkColors && contrast == .standard ? palette : nil
        LinearGradient(
            colors: PrismAtmosphere.background(effective, dark: colorScheme == .dark),
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
        .animation(reduceMotion ? nil : Prism.response(reduceMotion: false), value: effective)
    }
}

/// A folded brand ribbon with optional, energy-aware drift; never audio visualisation.
public struct PrismRibbon: View {
    private let isAnimated: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.prismPalette) private var palette
    @AppStorage("useArtworkColors") private var useArtworkColors = true
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage("animateArtworkBackgrounds") private var animateArtworkBackgrounds = true
    @State private var isVisible = false
    @State private var permitsMotion = !ProcessInfo.processInfo.isLowPowerModeEnabled
        && ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue

    public init(isAnimated: Bool = false) { self.isAnimated = isAnimated }

    public var body: some View {
        GeometryReader { geometry in
            TimelineView(.animation(minimumInterval: RibbonMotion.refreshInterval, paused: !canAnimate)) { context in
            let phase = canAnimate ? context.date.timeIntervalSinceReferenceDate * 2 * .pi / RibbonMotion.cycleDuration : 0
            RibbonShape(phase: phase)
                .stroke(
                    LinearGradient(
                        colors: PrismAtmosphere.ribbon(useArtworkColors ? palette : nil, dark: colorScheme == .dark),
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    style: StrokeStyle(lineWidth: geometry.size.height * 0.22, lineCap: .round)
                )
                .overlay {
                    RibbonShape(phase: phase)
                        .stroke(.white.opacity(colorScheme == .dark ? 0.12 : 0.3), lineWidth: 1)
                }
                .opacity(contrast == .increased ? 0.75 : 1)
            }
        }
        .accessibilityHidden(true)
        .onAppear { isVisible = true; updateEnergyPolicy() }
        .onDisappear { isVisible = false }
        .onScrollVisibilityChange(threshold: 0.05) { isVisible = $0 }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in updateEnergyPolicy() }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in updateEnergyPolicy() }
    }

    private var canAnimate: Bool {
        PlayerAtmosphereMotion.permits(isActive: isAnimated, isVisible: isVisible, sceneActive: scenePhase == .active,
            reduceMotion: reduceMotion, reduceTransparency: reduceTransparency, increasedContrast: contrast == .increased,
            animationEnabled: animateArtworkBackgrounds, energyPermits: permitsMotion)
    }

    private func updateEnergyPolicy() {
        permitsMotion = !ProcessInfo.processInfo.isLowPowerModeEnabled
            && ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
    }
}

private enum RibbonMotion {
    static let cycleDuration = 18.0
    static let refreshInterval = 1.0 / 30
}

private struct RibbonShape: Shape {
    var phase = 0.0

    func path(in rect: CGRect) -> Path {
        let drift = sin(phase) * rect.height * 0.035
        return Path { path in
            path.move(to: CGPoint(x: -rect.width * 0.1, y: rect.height * 0.7))
            path.addCurve(
                to: CGPoint(x: rect.width * 0.58, y: rect.height * 0.3),
                control1: CGPoint(x: rect.width * 0.36, y: -rect.height * 0.3 + drift),
                control2: CGPoint(x: rect.width * 0.33, y: rect.height * 1.3 - drift)
            )
            path.addCurve(
                to: CGPoint(x: rect.width * 1.1, y: rect.height * 0.5),
                control1: CGPoint(x: rect.width * 0.77, y: -rect.height * 0.2 - drift),
                control2: CGPoint(x: rect.width * 0.88, y: rect.height * 0.85 + drift)
            )
        }
    }
}

/// A deliberate non-photographic placeholder for unavailable or not-yet-loaded album art.
public struct ArtworkPlaceholder: View {
    public init() {}

    public var body: some View {
        ZStack {
            LinearGradient(colors: [Prism.ink, Prism.azure, Prism.orchid], startPoint: .topLeading, endPoint: .bottomTrailing)
            GeometryReader { geometry in
                Image(systemName: "music.note")
                    .resizable()
                    .scaledToFit()
                    .frame(width: geometry.size.width * 0.36, height: geometry.size.height * 0.42)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityHidden(true)
    }
}
