import Foundation
#if canImport(MetalKit) && canImport(SwiftUI)
import SwiftUI
import MetalKit
#endif
import RevAMPedDomain

/// Requested render-texture resolution; the containing view remains a 16:9 composition.
public enum PrismVisualizerQuality: String, CaseIterable, Identifiable, Sendable {
    case standard, fourK
    public var id: Self { self }
    public var pixelWidth: Int { self == .standard ? 1_920 : 3_840 }
    public var pixelHeight: Int { self == .standard ? 1_080 : 2_160 }
    public var displayName: String { self == .standard ? "Full HD" : "4K" }
}

/// Requested and observed drawable dimensions are distinct until a frame completes.
public struct PrismVisualizerStatus: Equatable, Sendable {
    public var requestedWidth: Int
    public var requestedHeight: Int
    public var actualWidth: Int?
    public var actualHeight: Int?
    public var detail: String
    public var failure: String?
    public var isAnimating: Bool

    public init(quality: PrismVisualizerQuality = .standard) {
        requestedWidth = quality.pixelWidth
        requestedHeight = quality.pixelHeight
        actualWidth = nil
        actualHeight = nil
        detail = "Visualizer has not rendered yet."
        failure = nil
        isAnimating = false
    }
}

/// A renderer can start moving without audio analysis. Subscribe to levels only
/// after it reports animation and a completed buffer at the current quality.
public enum PrismVisualizerActivity: Equatable, Sendable {
    case still, preparing, sampling

    public static let minimumVisibleFraction = 0.1
    public var requestsMotion: Bool { self != .still }
    public var requestsLevels: Bool { self == .sampling }

    public init(quality: PrismVisualizerQuality?, status: PrismVisualizerStatus,
                canRender: Bool, isActivelyPlaying: Bool, reduceMotion: Bool) {
        guard let quality, canRender, isActivelyPlaying, !reduceMotion, status.failure == nil else {
            self = .still
            return
        }
        guard status.isAnimating, status.requestedWidth == quality.pixelWidth,
              status.requestedHeight == quality.pixelHeight,
              status.actualWidth == quality.pixelWidth, status.actualHeight == quality.pixelHeight else {
            self = .preparing
            return
        }
        self = .sampling
    }
}

#if canImport(MetalKit) && canImport(SwiftUI)
/// Optional artwork-coloured motion. RMS/peak affect the composition only when both are finite.
/// This is an abstract level-reactive illustration, not a frequency spectrum or fidelity meter.
@MainActor
public struct PrismVisualizerView: View {
    private let palette: ArtworkPalette?
    private let rms: Double?
    private let peak: Double?
    private let quality: PrismVisualizerQuality
    private let style: PrismVisualizerStyle
    private let colors: PrismVisualizerColors?
    private let isActive: Bool
    @Binding private var status: PrismVisualizerStatus
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isVisible = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var thermalState = ProcessInfo.processInfo.thermalState

    public init(palette: ArtworkPalette?, rms: Double?, peak: Double?, quality: PrismVisualizerQuality,
                style: PrismVisualizerStyle = .luminousSilk, colors: PrismVisualizerColors? = nil,
                isActive: Bool, status: Binding<PrismVisualizerStatus>) {
        self.palette = palette
        self.rms = rms
        self.peak = peak
        self.quality = quality
        self.style = style
        self.colors = colors
        self.isActive = isActive
        self._status = status
    }

    public var body: some View {
        PrismNativeVisualizer(input: input, status: $status)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                isVisible = true
                refreshEnergyState()
            }
            .onDisappear { isVisible = false }
            .onScrollVisibilityChange(threshold: PrismVisualizerActivity.minimumVisibleFraction) { isVisible = $0 }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                refreshEnergyState()
            }
            .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
                refreshEnergyState()
            }
    }

    private var input: PrismVisualizerInput {
        let pauseReason: String?
        if scenePhase != .active { pauseReason = "Paused while the app is inactive." }
        else if !isVisible { pauseReason = "Paused while offscreen." }
        else if lowPower { pauseReason = "Paused for Low Power Mode." }
        else if thermalState == .serious || thermalState == .critical { pauseReason = "Paused while the device cools." }
        else if reduceMotion { pauseReason = "Still artwork for Reduce Motion." }
        else if !isActive { pauseReason = "Still artwork · animation paused." }
        else { pauseReason = nil }
        let canDraw = scenePhase == .active && isVisible && !lowPower
            && thermalState != .serious && thermalState != .critical
        return PrismVisualizerInput(palette: palette, rms: rms, peak: peak, quality: quality,
                                    style: style, colors: colors,
                                    animates: canDraw && isActive && !reduceMotion, allowsStill: canDraw,
                                    pauseReason: pauseReason)
    }

    private func refreshEnergyState() {
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        thermalState = ProcessInfo.processInfo.thermalState
    }
}

#endif

struct PrismVisualizerInput {
    let palette: ArtworkPalette?
    let rms: Double?
    let peak: Double?
    let quality: PrismVisualizerQuality
    let style: PrismVisualizerStyle
    let colors: PrismVisualizerColors?
    let animates: Bool
    let allowsStill: Bool
    let pauseReason: String?

    init(palette: ArtworkPalette?, rms: Double?, peak: Double?, quality: PrismVisualizerQuality,
         style: PrismVisualizerStyle = .luminousSilk, colors: PrismVisualizerColors? = nil,
         animates: Bool, allowsStill: Bool, pauseReason: String?) {
        self.palette = palette
        self.rms = rms
        self.peak = peak
        self.quality = quality
        self.style = style
        self.colors = colors
        self.animates = animates
        self.allowsStill = allowsStill
        self.pauseReason = pauseReason
    }

    var hasAudioLevels: Bool { rms?.isFinite == true && peak?.isFinite == true }
}

#if canImport(MetalKit) && canImport(SwiftUI)
@MainActor
final class PrismMetalSurface: MTKView {
    var visibilityChanged: (() -> Void)?

    #if os(macOS)
    override var isOpaque: Bool { false }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); visibilityChanged?() }
    override func viewDidHide() { super.viewDidHide(); visibilityChanged?() }
    override func viewDidUnhide() { super.viewDidUnhide(); visibilityChanged?() }
    var isOnscreen: Bool { window != nil && !isHiddenOrHasHiddenAncestor }
    #else
    override func didMoveToWindow() { super.didMoveToWindow(); visibilityChanged?() }
    var isOnscreen: Bool { window != nil && !isHidden }
    #endif
}

#if os(macOS)
@MainActor
private struct PrismNativeVisualizer: NSViewRepresentable {
    let input: PrismVisualizerInput
    @Binding var status: PrismVisualizerStatus
    func makeCoordinator() -> PrismMetalRenderer { PrismMetalRenderer() }
    func makeNSView(context: Context) -> PrismMetalSurface { context.coordinator.makeView() }
    func updateNSView(_ view: PrismMetalSurface, context: Context) {
        context.coordinator.update(input) { status = $0 }
    }
    static func dismantleNSView(_ view: PrismMetalSurface, coordinator: PrismMetalRenderer) { coordinator.shutdown() }
}
#else
@MainActor
private struct PrismNativeVisualizer: UIViewRepresentable {
    let input: PrismVisualizerInput
    @Binding var status: PrismVisualizerStatus
    func makeCoordinator() -> PrismMetalRenderer { PrismMetalRenderer() }
    func makeUIView(context: Context) -> PrismMetalSurface { context.coordinator.makeView() }
    func updateUIView(_ view: PrismMetalSurface, context: Context) {
        context.coordinator.update(input) { status = $0 }
    }
    static func dismantleUIView(_ view: PrismMetalSurface, coordinator: PrismMetalRenderer) { coordinator.shutdown() }
}
#endif
#endif
