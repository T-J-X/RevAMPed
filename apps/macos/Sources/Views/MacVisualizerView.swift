import AppKit
import Combine
import DesignSystem
import PlaybackKit
import RevAMPedDomain
import SwiftUI

/// Optional presentation of the single playback controller's measured levels.
@MainActor
struct MacVisualizerView: View {
    let model: MacAppModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var mode = MacVisualizerMode.off
    @State private var status = PrismVisualizerStatus()
    @State private var visualizationRequesterID = UUID()
    @State private var rendererGeneration = 0
    @State private var isVisible = false
    @State private var drawableIsVisible = false
    @State private var drawableVisibilityGeneration = 0
    @State private var windowIsActive = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var thermalState = ProcessInfo.processInfo.thermalState
    @State private var showsPaletteControls = false
    @State private var chromeHeight: CGFloat = 0

    private var palettePresentation: MacVisualizerPalettePresentation {
        MacVisualizerPalettePresentation(model: model)
    }

    private var palette: ArtworkPalette? { palettePresentation.artwork }
    private var overrideColors: PrismVisualizerColors? { palettePresentation.overrideColors }

    private var suspensionReason: String? {
        if !isVisible || !windowIsActive || scenePhase != .active || showsPaletteControls {
            return "Paused while this window is hidden, inactive or covered by its colour controls."
        }
        if lowPower { return "Paused for Low Power Mode." }
        if thermalState == .serious || thermalState == .critical { return "Paused while your Mac cools." }
        if model.transport.error != nil { return "Paused while playback needs attention." }
        return nil
    }

    private var canRender: Bool {
        mode != .off && isVisible && drawableIsVisible && suspensionReason == nil && status.failure == nil
    }

    private func activity(for report: PrismVisualizerStatus) -> PrismVisualizerActivity {
        .init(quality: mode.quality, status: report, canRender: canRender,
              isActivelyPlaying: model.transport.isActivelyPlaying, reduceMotion: reduceMotion)
    }

    private var shouldSample: Bool { activity(for: status).requestsLevels }

    private var drawingSuspensionReason: String? {
        suspensionReason ?? (drawableIsVisible || mode == .off ? nil : "Paused while the visualizer is offscreen.")
    }

    private var colorSourceDescription: LocalizedStringKey {
        palettePresentation.sourceDescription
    }

    var body: some View {
        let visibilityGeneration = drawableVisibilityGeneration
        let requestedMode = mode
        let context = model.visualizerPreferences.contextID
        GeometryReader { geometry in
            // Fit a complete 16:9 stage to short windows without changing render pixels.
            let stageWidth = max(1, min(geometry.size.width - 40,
                max(120, geometry.size.height - 40 - chromeHeight - 12) * (16.0 / 9.0)))
            ScrollView {
                VStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        MacVisualizerHeading(track: model.transport.currentTrack, mode: $mode)
                        MacVisualizerDesignControls(preferences: model.visualizerPreferences,
                            editColors: { showsPaletteControls = true }, showsDescription: false)
                        MacVisualizerReadout(mode: mode, status: status, suspensionReason: drawingSuspensionReason,
                            reduceMotion: reduceMotion, isPlaying: model.transport.isActivelyPlaying,
                            colorSourceDescription: colorSourceDescription, style: model.visualizerPreferences.style,
                            visualization: model.transport.visualization, sampling: shouldSample, retry: retry)
                            .padding(.vertical, 2)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { chromeHeight = $0 }
                    ZStack {
                        if let quality = mode.quality, canRender {
                            MacVisualizerSurface(visualization: model.transport.visualization, palette: palette,
                                                 quality: quality, style: model.visualizerPreferences.style,
                                                 colors: overrideColors,
                                                 isActive: activity(for: status).requestsMotion,
                                                 isSampling: shouldSample, status: rendererStatusBinding)
                                .id(MacVisualizerRendererIdentity(mode: mode, generation: rendererGeneration))
                        } else {
                            MacVisualizerPlaceholder(mode: mode, failure: status.failure, suspensionReason: drawingSuspensionReason)
                        }
                    }
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .frame(maxWidth: stageWidth)
                    .clipShape(.rect(cornerRadius: 20))
                    .overlay {
                        RoundedRectangle(cornerRadius: 20)
                            .strokeBorder(.primary.opacity(0.12), lineWidth: 1)
                    }
                    .onScrollVisibilityChange(threshold: PrismVisualizerActivity.minimumVisibleFraction) { visible in
                        guard drawableVisibilityGeneration == visibilityGeneration, mode == requestedMode,
                              model.visualizerPreferences.contextID == context else { return }
                        let wasVisible = drawableIsVisible
                        drawableIsVisible = visible && mode != .off && isVisible && suspensionReason == nil
                        if !drawableIsVisible {
                            model.setVisualizationEnabled(false, requester: visualizationRequesterID)
                            if wasVisible { invalidateCompletion() }
                        }
                    }
                    .id(visibilityGeneration)
                    .frame(maxWidth: .infinity)
                }
                .padding(20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { MacContentBackground() }
        .background { MacVisualizerWindowActivity(isActive: $windowIsActive, onClose: resetAfterClose) }
        .frame(minWidth: 620, minHeight: 540)
        .navigationTitle("Visualizer")
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("visualizer-window")
        .sheet(isPresented: $showsPaletteControls) {
            MacVisualizerPaletteControls(model: model, artworkColors: palette.map { PrismVisualizerColors(artworkPalette: $0) })
                .id(model.visualizerPreferences.contextID)
        }
        .onAppear {
            refreshEnergyState()
            isVisible = true
        }
        .onDisappear {
            isVisible = false
            resetAfterClose()
        }
        .onChange(of: shouldSample, initial: true) { _, enabled in
            model.setVisualizationEnabled(enabled, requester: visualizationRequesterID)
        }
        .onChange(of: mode) { _, _ in
            resetDrawableVisibility()
            status = PrismVisualizerStatus(quality: mode.quality ?? .standard)
            rendererGeneration &+= 1
        }
        .onChange(of: model.visualizerPreferences.style) { _, _ in invalidateCompletion() }
        .onChange(of: overrideColors) { _, _ in invalidateCompletion() }
        .onChange(of: palette) { _, _ in invalidateCompletion() }
        .onChange(of: suspensionReason) { _, reason in
            resetDrawableVisibility()
            if reason != nil { invalidateCompletion() }
        }
        .onChange(of: model.visualizerPreferences.contextID) { _, _ in
            showsPaletteControls = false
            resetAfterClose()
            rendererGeneration &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            refreshEnergyState()
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            refreshEnergyState()
        }
    }

    private func refreshEnergyState() {
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        thermalState = ProcessInfo.processInfo.thermalState
    }

    private func resetAfterClose() {
        resetDrawableVisibility()
        showsPaletteControls = false
        mode = .off
        status = PrismVisualizerStatus()
        rendererGeneration &+= 1
        model.setVisualizationEnabled(false, requester: visualizationRequesterID)
    }

    private func resetDrawableVisibility() {
        drawableIsVisible = false
        drawableVisibilityGeneration &+= 1
        model.setVisualizationEnabled(false, requester: visualizationRequesterID)
    }

    private func retry() {
        status = PrismVisualizerStatus(quality: mode.quality ?? .standard)
        rendererGeneration &+= 1
    }

    private func invalidateCompletion() {
        let failure = status.failure
        status = PrismVisualizerStatus(quality: mode.quality ?? .standard)
        status.failure = failure
        rendererGeneration &+= 1
    }

    /// Late reports cannot confirm another configuration or clear a recorded GPU failure.
    private var rendererStatusBinding: Binding<PrismVisualizerStatus> {
        let generation = rendererGeneration
        let requestedMode = mode
        let style = model.visualizerPreferences.style
        let colors = overrideColors
        let artwork = palette
        let context = model.visualizerPreferences.contextID
        return Binding(get: { status }, set: { value in
            guard canRender, mode == requestedMode, rendererGeneration == generation,
                  model.visualizerPreferences.contextID == context,
                  model.visualizerPreferences.style == style,
                  overrideColors == colors, palette == artwork else { return }
            status = value
            model.setVisualizationEnabled(activity(for: value).requestsLevels, requester: visualizationRequesterID)
        })
    }
}

private enum MacVisualizerMode: String, CaseIterable, Identifiable {
    case off, fullHD, fourK
    var id: Self { self }
    var title: String {
        switch self {
        case .off: "Off"
        case .fullHD: "Full HD"
        case .fourK: "4K"
        }
    }
    var quality: PrismVisualizerQuality? {
        switch self {
        case .off: nil
        case .fullHD: .standard
        case .fourK: .fourK
        }
    }
}

private struct MacVisualizerRendererIdentity: Hashable {
    let mode: MacVisualizerMode
    let generation: Int
}

private struct MacVisualizerHeading: View {
    let track: Track?
    @Binding var mode: MacVisualizerMode

    var body: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text(track?.title ?? "Prism visualizer")
                    .font(.system(size: 24, weight: .bold, design: .default))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Text(track?.artist ?? "Colour and motion for your music")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Picker("Visualizer resolution", selection: $mode) {
                ForEach(MacVisualizerMode.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 230)
            .accessibilityLabel("Visualizer resolution")
            .accessibilityIdentifier("visualizer-quality")
            .help("Full HD requests a 1920 × 1080 buffer; 4K requests 3840 × 2160. Off stops the renderer and audio-level sampling.")
        }
    }
}

/// Frequent sample changes invalidate only the renderer and its small signal label.
private struct MacVisualizerSurface: View {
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
        PrismVisualizerView(palette: palette,
                            rms: available ? levels.rms : nil,
                            peak: available ? levels.peak : nil,
                            quality: quality, style: style, colors: colors,
                            isActive: isActive, status: $status)
    }
}

private struct MacVisualizerPlaceholder: View {
    let mode: MacVisualizerMode
    let failure: String?
    let suspensionReason: String?

    var body: some View {
        ZStack {
            LinearGradient(colors: [MacPalette.azure.opacity(0.13), MacPalette.orchid.opacity(0.10)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            ContentUnavailableView {
                Label(mode == .off ? "Visualizer is off" : failure == nil ? "Visualizer paused" : "Visualizer unavailable",
                      systemImage: mode == .off ? "tv" : failure == nil ? "pause.circle" : "exclamationmark.triangle")
            } description: {
                Text(mode == .off ? "Choose Full HD or 4K to enable this optional visualizer." : failure ?? suspensionReason ?? "Waiting to render.")
            }
            .accessibilityIdentifier("visualizer-placeholder")
        }
    }
}

private struct MacVisualizerReadout: View {
    let mode: MacVisualizerMode
    let status: PrismVisualizerStatus
    let suspensionReason: String?
    let reduceMotion: Bool
    let isPlaying: Bool
    let colorSourceDescription: LocalizedStringKey
    let style: PrismVisualizerStyle
    let visualization: PlaybackVisualization
    let sampling: Bool
    let retry: () -> Void
    @State private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    if let quality = mode.quality {
                        if let failure = status.failure {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Label(failure, systemImage: "exclamationmark.triangle")
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("visualizer-failure")
                                Spacer(minLength: 0)
                                Button("Retry \(mode.title)", action: retry)
                                    .buttonStyle(.glass)
                                    .disabled(suspensionReason != nil)
                                    .accessibilityIdentifier("visualizer-retry")
                            }
                            .font(.callout)
                        } else {
                            Text(suspensionReason ?? (reduceMotion ? "Still artwork for Reduce Motion." : !isPlaying ? "Paused · artwork-only" : status.detail))
                                .font(.callout.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("visualizer-render-status")
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                requestedBuffer(quality)
                                Spacer(minLength: 0)
                                completedBuffer(quality)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                requestedBuffer(quality)
                                completedBuffer(quality)
                            }
                        }
                        .font(.caption)
                        .monospacedDigit()
                    } else {
                        Text("Off · choose Full HD or 4K to render")
                            .font(.callout.weight(.medium))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Details", systemImage: "info.circle") { showsDetails = true }
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("visualizer-rendering-details")
                    .popover(isPresented: $showsDetails) {
                        renderingDetails
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("visualizer-status")
    }

    private var renderingDetails: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(LocalizedStringKey(style.displayName))
                        .font(.headline)
                    Text(LocalizedStringKey(style.shortDescription))
                        .accessibilityIdentifier("visualizer-style-description")
                    Text(colorSourceDescription)
                    if mode != .off {
                        MacVisualizerSignalStatus(visualization: visualization, sampling: sampling)
                    }
                    Text("Full HD uses less power; 4K uses more. Render-buffer resolution is separate from your display’s resolution. Off stops this renderer and its audio-level sampling. Motion requests 30 fps; sustained performance depends on your Mac.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            .frame(height: 280)
            Button("Done") { showsDetails = false }
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction)
        }
        .font(.callout)
        .foregroundStyle(.primary)
        .padding(20)
        .frame(width: 360)
    }

    private func requestedBuffer(_ quality: PrismVisualizerQuality) -> some View {
        Text("Requested buffer: \(quality.pixelWidth) × \(quality.pixelHeight)")
            .accessibilityIdentifier("visualizer-requested-resolution")
    }

    @ViewBuilder private func completedBuffer(_ quality: PrismVisualizerQuality) -> some View {
        if status.failure == nil,
           status.requestedWidth == quality.pixelWidth,
           status.requestedHeight == quality.pixelHeight,
           let width = status.actualWidth, let height = status.actualHeight,
           width == quality.pixelWidth, height == quality.pixelHeight {
            Text("Last completed buffer: \(width) × \(height)")
                .accessibilityIdentifier("visualizer-observed-resolution")
        } else {
            Text("Completed buffer not yet confirmed")
                .accessibilityIdentifier("visualizer-buffer-unconfirmed")
        }
    }
}

private struct MacVisualizerSignalStatus: View {
    let visualization: PlaybackVisualization
    let sampling: Bool

    var body: some View {
        let levels = sampling ? visualization.snapshot : .unavailable
        Text(levels.isAvailable && levels.rms.isFinite && levels.peak.isFinite
             ? "Measured post-EQ response · abstract visualization."
             : "Ambient artwork · no measured audio response.")
            .font(.caption)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help("Audio response requires available finite playback levels. Abstract motion is not a frequency spectrum or output-fidelity meter.")
            .accessibilityIdentifier("visualizer-signal-status")
    }
}

/// Observe only this window. Attachment alone does not establish visible Mac content.
struct MacVisualizerWindowActivity: NSViewRepresentable {
    @Binding var isActive: Bool
    let onClose: @MainActor @Sendable () -> Void

    func makeNSView(context: Context) -> ActivityView { ActivityView() }
    func updateNSView(_ view: ActivityView, context: Context) {
        view.activityChanged = { isActive = $0 }
        view.windowClosed = onClose
        view.publishActivity()
    }
    static func dismantleNSView(_ view: ActivityView, coordinator: ()) { view.stopObserving() }

    final class ActivityView: NSView {
        var activityChanged: (@MainActor (Bool) -> Void)?
        var windowClosed: (@MainActor () -> Void)?
        private var subscriptions: [AnyCancellable] = []
        private var observedActivity: Bool?
        private var reportedActivity: Bool?
        private var isClosing = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            subscriptions.removeAll()
            isClosing = false
            if let window {
                let names: [Notification.Name] = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                    NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                    NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification]
                subscriptions = names.map { name in
                    NotificationCenter.default.publisher(for: name, object: window).sink { [weak self] _ in
                        guard let self else { return }
                        if name == NSWindow.willCloseNotification {
                            isClosing = true
                            // This native close notification already runs on the UI actor.
                            // Reset before a retained window can reopen; no late reset may
                            // erase a newly selected rendering mode.
                            windowClosed?()
                        } else if (name == NSWindow.didBecomeKeyNotification || name == NSWindow.didDeminiaturizeNotification),
                                  self.window?.isVisible == true {
                            isClosing = false
                        }
                        publishActivity()
                    }
                }
            }
            publishActivity()
        }

        func publishActivity() {
            let active = window.map { $0.isVisible && $0.isKeyWindow && !$0.isMiniaturized
                && $0.occlusionState.contains(.visible) && !isHiddenOrHasHiddenAncestor && !isClosing } ?? false
            observedActivity = active
            guard reportedActivity != active else { return }
            // NSView lifecycle callbacks can run during a SwiftUI update.
            Task { @MainActor [weak self] in
                guard let self, observedActivity == active, reportedActivity != active,
                      let activityChanged else { return }
                reportedActivity = active
                activityChanged(active)
            }
        }

        override func viewDidHide() { super.viewDidHide(); publishActivity() }
        override func viewDidUnhide() { super.viewDidUnhide(); publishActivity() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func stopObserving() {
            subscriptions.removeAll()
            activityChanged = nil
            windowClosed = nil
        }
    }
}
