import AppKit
import Combine
import DesignSystem
import PlaybackKit
import RevAMPedDomain
import SwiftUI

/// An explicitly selected Now Playing presentation, independent of the optional window.
@MainActor
struct MacPlayerVisualizerStage: View {
    let model: MacAppModel
    let isPresented: Bool
    let maximumStageHeight: CGFloat
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var quality = PrismVisualizerQuality.standard
    @State private var status = PrismVisualizerStatus()
    @State private var requesterID = UUID()
    @State private var generation = 0
    @State private var isVisible = false
    @State private var drawableIsVisible = false
    @State private var drawableVisibilityGeneration = 0
    @State private var windowIsActive = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var thermalState = ProcessInfo.processInfo.thermalState
    @State private var showsPaletteControls = false
    @State private var showsRenderingDetails = false
    @State private var chromeHeight: CGFloat = 0
    @State private var controlsWidth: CGFloat = 0

    private var palettePresentation: MacVisualizerPalettePresentation {
        MacVisualizerPalettePresentation(model: model)
    }

    private var palette: ArtworkPalette? { palettePresentation.artwork }
    private var overrideColors: PrismVisualizerColors? { palettePresentation.overrideColors }

    private var suspensionReason: String? {
        if !isPresented || !isVisible || !windowIsActive || scenePhase != .active || showsPaletteControls {
            return "Paused while this presentation is hidden or inactive."
        }
        if lowPower { return "Paused for Low Power Mode." }
        if thermalState == .serious || thermalState == .critical { return "Paused while your Mac cools." }
        if model.transport.error != nil { return "Paused while playback needs attention." }
        return nil
    }

    private var canRender: Bool {
        isPresented && isVisible && drawableIsVisible && suspensionReason == nil && status.failure == nil
    }

    private func activity(for report: PrismVisualizerStatus) -> PrismVisualizerActivity {
        .init(quality: quality, status: report, canRender: canRender,
              isActivelyPlaying: model.transport.isActivelyPlaying, reduceMotion: reduceMotion)
    }

    private var shouldSample: Bool { activity(for: status).requestsLevels }

    private var drawingSuspensionReason: String? {
        suspensionReason ?? (drawableIsVisible ? nil : "Paused while the visualizer is offscreen.")
    }

    private var colourDescription: LocalizedStringKey {
        palettePresentation.sourceDescription
    }

    var body: some View {
        let visibilityGeneration = drawableVisibilityGeneration
        let context = model.visualizerPreferences.contextID
        let controlsLayout = controlsWidth >= 680
            ? AnyLayout(HStackLayout(alignment: .center, spacing: 12))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                // A single style control retains its scoped save-error state
                // across resize; only the native layout axis changes.
                controlsLayout {
                    HStack(spacing: 12) {
                        resolutionControl
                        detailsButton
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    designControls
                }
                renderReadout
                    .frame(maxWidth: 720, alignment: .leading)
                    .padding(.vertical, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGSize.self) { $0.size } action: {
                chromeHeight = $0.height
                controlsWidth = $0.width
            }
            ZStack {
                if canRender {
                    MacPlayerVisualizerSurface(visualization: model.transport.visualization,
                        palette: palette, quality: quality, style: model.visualizerPreferences.style,
                        colors: overrideColors, isActive: activity(for: status).requestsMotion, isSampling: shouldSample,
                        status: rendererStatusBinding)
                        .id(generation)
                } else {
                    ContentUnavailableView {
                        Label(status.failure == nil ? "Visualizer paused" : "Visualizer unavailable",
                              systemImage: status.failure == nil ? "pause.circle" : "exclamationmark.triangle")
                    } description: {
                        Text(status.failure ?? drawingSuspensionReason ?? "Choose Visualizer to render.")
                            .foregroundStyle(.primary)
                    }
                }
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            // Short metadata fits the viewport; long text retains a useful stage
            // and the containing native scroll view instead of a one-pixel canvas.
            .frame(maxWidth: max(120, maximumStageHeight - chromeHeight - 8) * (16.0 / 9.0))
            .clipShape(.rect(cornerRadius: 20))
            .overlay {
                RoundedRectangle(cornerRadius: 20).strokeBorder(.primary.opacity(0.12), lineWidth: 1)
            }
            .onScrollVisibilityChange(threshold: PrismVisualizerActivity.minimumVisibleFraction) { visible in
                guard drawableVisibilityGeneration == visibilityGeneration,
                      model.visualizerPreferences.contextID == context else { return }
                let wasVisible = drawableIsVisible
                drawableIsVisible = visible && isPresented && isVisible && suspensionReason == nil
                if !drawableIsVisible {
                    model.setVisualizationEnabled(false, requester: requesterID)
                    if wasVisible { invalidateCompletion() }
                }
            }
            .id(visibilityGeneration)
            .frame(maxWidth: .infinity)
        }
        .background { MacVisualizerWindowActivity(isActive: $windowIsActive, onClose: stopAfterClose) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("now-playing-visualizer-stage")
        .sheet(isPresented: $showsPaletteControls) {
            MacVisualizerPaletteControls(model: model, artworkColors: palette.map { PrismVisualizerColors(artworkPalette: $0) })
                .id(model.visualizerPreferences.contextID)
        }
        .onAppear {
            refreshEnergyState()
            isVisible = true
        }
        .onDisappear { stopAfterClose() }
        .onChange(of: shouldSample, initial: true) { _, enabled in
            model.setVisualizationEnabled(enabled, requester: requesterID)
        }
        .onChange(of: isPresented) { _, presented in
            if !presented {
                showsPaletteControls = false
                resetDrawableVisibility()
                invalidateCompletion()
            }
        }
        .onChange(of: quality) { _, _ in retry() }
        .onChange(of: model.visualizerPreferences.style) { _, _ in invalidateCompletion() }
        .onChange(of: overrideColors) { _, _ in invalidateCompletion() }
        .onChange(of: palette) { _, _ in invalidateCompletion() }
        .onChange(of: suspensionReason) { _, reason in
            // A fresh registration must measure the rectangle after sheets or inactivity.
            resetDrawableVisibility()
            if reason != nil { invalidateCompletion() }
        }
        .onChange(of: model.visualizerPreferences.contextID) { _, _ in stopAfterClose() }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in refreshEnergyState() }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in refreshEnergyState() }
    }

    private var resolutionControl: some View {
        Picker("Render resolution", selection: $quality) {
            ForEach(PrismVisualizerQuality.allCases) { option in
                Text(option.displayName).tag(option)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel("Render resolution")
        .frame(width: 190)
        .accessibilityIdentifier("now-playing-visualizer-quality")
        .help("Full HD requests 1920 × 1080 and uses less power. 4K requests 3840 × 2160 and uses more.")
    }

    private var designControls: some View {
        MacVisualizerDesignControls(preferences: model.visualizerPreferences,
            editColors: { showsPaletteControls = true }, usesVividBackdrop: true, showsDescription: false)
    }

    private var detailsButton: some View {
        Button("Details", systemImage: "info.circle") { showsRenderingDetails = true }
            .buttonStyle(.glass)
            .accessibilityIdentifier("now-playing-visualizer-details")
            .popover(isPresented: $showsRenderingDetails) { renderingDetails }
    }

    private var renderingDetails: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(LocalizedStringKey(model.visualizerPreferences.style.displayName))
                        .font(.headline)
                    Text(LocalizedStringKey(model.visualizerPreferences.style.shortDescription))
                        .accessibilityIdentifier("visualizer-style-description")
                    Text(colourDescription)
                    MacPlayerVisualizerSignal(visualization: model.transport.visualization, sampling: shouldSample)
                    requestedBuffer
                    completedBuffer
                    Text("Full HD uses less power; 4K uses more. Render-buffer resolution is separate from your display’s resolution. Motion requests 30 fps; sustained performance depends on your Mac.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            .frame(height: 280)
            Button("Done") { showsRenderingDetails = false }
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction)
        }
        .font(.callout)
        .foregroundStyle(.primary)
        .padding(20)
        .frame(width: 360)
    }

    private var renderReadout: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let failure = status.failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Button("Retry \(quality.displayName)", action: retry)
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("now-playing-visualizer-retry")
                    if quality == .fourK {
                        Button("Use Full HD") { quality = .standard }
                            .buttonStyle(.glass)
                    }
                }
                .disabled(suspensionReason != nil)
            } else {
                Text(drawingSuspensionReason ?? (reduceMotion ? "Still artwork for Reduce Motion."
                     : !model.transport.isActivelyPlaying ? "Paused · artwork-only" : status.detail))
                    .font(.callout.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("now-playing-visualizer-render-status")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    requestedBuffer
                    Spacer(minLength: 0)
                    completedBuffer
                }
                VStack(alignment: .leading, spacing: 4) {
                    requestedBuffer
                    completedBuffer
                }
            }
            .font(.caption)
            .monospacedDigit()
        }
    }

    private var requestedBuffer: some View {
        Text("Requested: \(quality.pixelWidth) × \(quality.pixelHeight)")
            .accessibilityIdentifier("now-playing-visualizer-requested-resolution")
    }

    @ViewBuilder private var completedBuffer: some View {
        if status.failure == nil, status.requestedWidth == quality.pixelWidth,
           status.requestedHeight == quality.pixelHeight,
           let width = status.actualWidth, let height = status.actualHeight,
           width == quality.pixelWidth, height == quality.pixelHeight {
            Text("Completed: \(width) × \(height)")
                .accessibilityIdentifier("now-playing-visualizer-observed-resolution")
        } else {
            Text("Completed buffer unconfirmed")
                .accessibilityIdentifier("now-playing-visualizer-buffer-unconfirmed")
        }
    }

    private var rendererStatusBinding: Binding<PrismVisualizerStatus> {
        let requestedGeneration = generation
        let requestedQuality = quality
        let context = model.visualizerPreferences.contextID
        let style = model.visualizerPreferences.style
        let colors = overrideColors
        let artwork = palette
        return Binding(get: { status }, set: { value in
            guard canRender,
                  generation == requestedGeneration, quality == requestedQuality,
                  model.visualizerPreferences.contextID == context,
                  model.visualizerPreferences.style == style,
                  overrideColors == colors, palette == artwork else { return }
            status = value
            model.setVisualizationEnabled(activity(for: value).requestsLevels, requester: requesterID)
        })
    }

    private func refreshEnergyState() {
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        thermalState = ProcessInfo.processInfo.thermalState
    }

    private func invalidateCompletion() {
        let failure = status.failure
        status = PrismVisualizerStatus(quality: quality)
        status.failure = failure
        generation &+= 1
    }

    private func retry() {
        status = PrismVisualizerStatus(quality: quality)
        generation &+= 1
    }

    private func resetDrawableVisibility() {
        drawableIsVisible = false
        drawableVisibilityGeneration &+= 1
        model.setVisualizationEnabled(false, requester: requesterID)
    }

    private func stopAfterClose() {
        isVisible = false
        windowIsActive = false
        resetDrawableVisibility()
        showsPaletteControls = false
        quality = .standard
        status = PrismVisualizerStatus()
        generation &+= 1
    }
}

/// Only these small children observe high-frequency playback levels.
private struct MacPlayerVisualizerSurface: View {
    let visualization: PlaybackVisualization
    let palette: ArtworkPalette?
    let quality: PrismVisualizerQuality
    let style: PrismVisualizerStyle
    let colors: PrismVisualizerColors?
    let isActive: Bool
    let isSampling: Bool
    @Binding var status: PrismVisualizerStatus

    var body: some View {
        let levels = isSampling ? visualization.snapshot : .unavailable
        let available = levels.isAvailable && levels.rms.isFinite && levels.peak.isFinite
        PrismVisualizerView(palette: palette, rms: available ? levels.rms : nil,
                            peak: available ? levels.peak : nil, quality: quality,
                            style: style, colors: colors, isActive: isActive, status: $status)
    }
}

private struct MacPlayerVisualizerSignal: View {
    let visualization: PlaybackVisualization
    let sampling: Bool

    var body: some View {
        let levels = sampling ? visualization.snapshot : .unavailable
        Text(levels.isAvailable && levels.rms.isFinite && levels.peak.isFinite
             ? "Measured post-EQ response · abstract visualization."
             : "Ambient colours · no measured audio response.")
            .font(.caption)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .help("Audio response requires available finite playback levels. Abstract motion is not a frequency spectrum or output-fidelity meter.")
            .accessibilityIdentifier("now-playing-visualizer-signal-status")
    }
}
