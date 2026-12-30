import SwiftUI
import PlaybackKit
import DesignSystem
import RevAMPedDomain

@MainActor
struct VisualizerView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var mode = VisualizerMode.off
    @State private var status = PrismVisualizerStatus()
    @State private var renderID = UUID()
    @State private var visualizationRequester = UUID()
    @State private var isVisible = false
    @State private var sessionContext: UUID?
    @State private var surfaceVisible = false
    @State private var showsControls = false
    @State private var permitsMotion = !ProcessInfo.processInfo.isLowPowerModeEnabled
        && ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue

    var body: some View {
        let context = model.visualizerPreferences.contextID
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VisualizerQualityPicker(mode: Binding(get: { mode }, set: { value in
                        guard isCurrentSession(context) else { return }
                        mode = value
                    }))
                    VisualizerDesignSummary(preferences: model.visualizerPreferences,
                                            playlistChoices: playlistChoices,
                                            artworkColors: artworkColors) {
                        if isCurrentSession(context) { showsControls = true }
                    }
                    if let quality = mode.quality {
                        VisualizerStage(model: model, quality: quality, isMounted: canRender,
                                        activity: activity, colors: overrideColors,
                                        renderID: renderID, status: renderStatus)
                            .aspectRatio(16.0 / 9.0, contentMode: .fit)
                            .clipShape(.rect(cornerRadius: 20))
                            .onDisappear { surfaceVisible = false }
                            .onScrollVisibilityChange(threshold: PrismVisualizerActivity.minimumVisibleFraction) { surfaceVisible = $0 }
                        VisualizerRenderingStatus(status: status)
                        VisualizerSignalCaption(visualization: model.playback.visualization,
                                                activity: activity)
                        if model.playback.phase == .buffering {
                            Text("Buffering. Motion and audio response are paused.")
                                .foregroundStyle(.secondary)
                        } else if !model.playback.isPlaying {
                            Text("Play music to enable motion and audio response.")
                                .foregroundStyle(.secondary)
                        } else if reduceMotion || !permitsMotion {
                            Text("Motion is paused to respect your accessibility or energy settings.")
                                .foregroundStyle(.secondary)
                        }
                        if status.failure != nil {
                            VisualizerRetryControls(quality: quality, retry: {
                                if isCurrentSession(context) { restartRenderer() }
                            }) {
                                guard isCurrentSession(context) else { return }
                                mode = .standard
                            }
                        }
                    } else {
                        ContentUnavailableView("Visualiser is off", systemImage: "waveform.path",
                                               description: Text("Choose Full HD or 4K to see your selected design and colours. Every visualiser session starts off."))
                            .accessibilityIdentifier("visualizer.off")
                    }
                    Text("Full HD renders at 1920 × 1080. 4K renders at 3840 × 2160 and uses more graphics power. The image fits your screen; a 4K render does not change the display’s resolution.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 1100)
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .background { PrismBackground() }
            .safeAreaInset(edge: .top, spacing: 0) { StudyModeBanner(model: model) }
            .navigationTitle("Visualiser")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { endSession(); dismiss() }
                }
            }
        }
        .sheet(isPresented: $showsControls) {
            VisualizerPaletteControls(preferences: model.visualizerPreferences,
                                      context: model.visualizerPreferences.contextID,
                                      playlistChoices: playlistChoices, artworkColors: artworkColors,
                                      libraryContext: visualizerLibraryContext(model: model))
                .id(model.visualizerPreferences.contextID)
        }
        .onAppear {
            mode = .off
            sessionContext = model.visualizerPreferences.contextID
            isVisible = true
            updateEnergyPolicy()
        }
        .onDisappear { endSession() }
        .onChange(of: activity.requestsLevels, initial: true) { _, enabled in
            model.playback.setVisualizationEnabled(enabled, requester: visualizationRequester)
        }
        .onChange(of: mode) { _, _ in restartRenderer() }
        .onChange(of: canRender) { _, mounted in
            if !mounted { clearCompletion() }
        }
        .onChange(of: model.visualizerPreferences.contextID) { _, _ in
            showsControls = false
            mode = .off
            sessionContext = model.visualizerPreferences.contextID
            model.playback.setVisualizationEnabled(false, requester: visualizationRequester)
            restartRenderer()
        }
        .onChange(of: model.visualizerPreferences.style) { _, _ in invalidateContent() }
        .onChange(of: overrideColors) { _, _ in invalidateContent() }
        .onChange(of: model.ambientPalette) { _, _ in invalidateContent() }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in updateEnergyPolicy() }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in updateEnergyPolicy() }
    }

    private var playlistChoices: [VisualizerPlaylistChoice] { visualizerPlaylistChoices(model: model) }
    private var artworkColors: PrismVisualizerColors? { model.ambientPalette.map(PrismVisualizerColors.init(artworkPalette:)) }
    private var overrideColors: PrismVisualizerColors? {
        visualizerOverrideColors(preferences: model.visualizerPreferences, playlistChoices: playlistChoices)
    }
    private var canRender: Bool {
        mode.quality != nil && isVisible && surfaceVisible && scenePhase == .active
            && sessionContext == model.visualizerPreferences.contextID && permitsMotion && !showsControls
            && status.failure == nil
    }
    private var activity: PrismVisualizerActivity {
        .init(quality: mode.quality, status: status, canRender: canRender,
              isActivelyPlaying: model.playback.phase == .playing, reduceMotion: reduceMotion)
    }

    private var renderStatus: Binding<PrismVisualizerStatus> {
        let ticket = renderID
        let context = sessionContext
        let requestedMode = mode
        return Binding(get: { status }, set: { updated in
            guard ticket == renderID, mode == requestedMode, canRender,
                  context == model.visualizerPreferences.contextID else { return }
            status = updated
        })
    }

    private func restartRenderer() {
        renderID = UUID()
        status = PrismVisualizerStatus(quality: mode.quality ?? .standard)
    }

    private func invalidateContent() {
        var updated = PrismVisualizerStatus(quality: mode.quality ?? .standard)
        updated.failure = status.failure
        if let failure = status.failure { updated.detail = failure }
        renderID = UUID()
        status = updated
    }

    private func isCurrentSession(_ context: UUID) -> Bool {
        isVisible && sessionContext == context && context == model.visualizerPreferences.contextID
    }

    private func clearCompletion() {
        renderID = UUID()
        status.actualWidth = nil
        status.actualHeight = nil
        status.isAnimating = false
        if status.failure == nil { status.detail = "Rendering is suspended while the visualiser is hidden or energy settings require it." }
    }

    private func endSession() {
        isVisible = false
        sessionContext = nil
        showsControls = false
        mode = .off
        restartRenderer()
        model.playback.setVisualizationEnabled(false, requester: visualizationRequester)
    }

    private func updateEnergyPolicy() {
        permitsMotion = !ProcessInfo.processInfo.isLowPowerModeEnabled
            && ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
    }
}

private enum VisualizerMode: String, CaseIterable, Identifiable {
    case off, standard, fourK
    var id: Self { self }
    var quality: PrismVisualizerQuality? {
        switch self {
        case .off: nil
        case .standard: .standard
        case .fourK: .fourK
        }
    }
}

private struct VisualizerQualityPicker: View {
    @Binding var mode: VisualizerMode

    var body: some View {
        Picker("Rendering quality", selection: $mode) {
            Text("Off").tag(VisualizerMode.off)
            Text("Standard · Full HD").tag(VisualizerMode.standard)
            Text("4K · Ultra HD").tag(VisualizerMode.fourK)
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("visualizer.quality")
    }
}

struct VisualizerStage: View {
    let model: AppModel
    let quality: PrismVisualizerQuality
    let isMounted: Bool
    let activity: PrismVisualizerActivity
    let colors: PrismVisualizerColors?
    let renderID: UUID
    @Binding var status: PrismVisualizerStatus

    var body: some View {
        ZStack {
            if isMounted {
                VisualizerSurface(palette: model.ambientPalette,
                                  visualization: model.playback.visualization,
                                  quality: quality, style: model.visualizerPreferences.style,
                                  colors: colors, activity: activity, status: $status)
                    .id(renderID)
            } else {
                Rectangle().fill(.quaternary)
                Label("Rendering paused", systemImage: "pause.circle")
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("visualizer.stage")
    }
}

private struct VisualizerSurface: View {
    let palette: ArtworkPalette?
    let visualization: PlaybackVisualization
    let quality: PrismVisualizerQuality
    let style: PrismVisualizerStyle
    let colors: PrismVisualizerColors?
    let activity: PrismVisualizerActivity
    @Binding var status: PrismVisualizerStatus

    var body: some View {
        let snapshot = activity.requestsLevels ? visualization.snapshot : .unavailable
        let hasLevels = snapshot.isAvailable && snapshot.rms.isFinite && snapshot.peak.isFinite
        PrismVisualizerView(palette: palette,
                            rms: hasLevels ? snapshot.rms : nil,
                            peak: hasLevels ? snapshot.peak : nil,
                            quality: quality, style: style, colors: colors,
                            isActive: activity.requestsMotion, status: $status)
            .accessibilityHidden(true)
    }
}

struct VisualizerRenderingStatus: View {
    let status: PrismVisualizerStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if status.failure == nil, let width = status.actualWidth, let height = status.actualHeight,
               width == status.requestedWidth, height == status.requestedHeight {
                Label("\(width) × \(height) completed render buffer", systemImage: "display")
                    .font(.subheadline.monospacedDigit())
                    .accessibilityIdentifier("visualizer.renderResolution")
            }
            if let failure = status.failure {
                StatusMessage(title: failure)
            } else {
                Text(status.detail).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct VisualizerRetryControls: View {
    let quality: PrismVisualizerQuality
    let retry: () -> Void
    let useFullHD: () -> Void

    var body: some View {
        GlassEffectContainer {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Button("Retry rendering", action: retry).buttonStyle(.glass)
                    if quality == .fourK { Button("Use Full HD", action: useFullHD).buttonStyle(.glass) }
                }
                VStack(alignment: .leading) {
                    Button("Retry rendering", action: retry).buttonStyle(.glass)
                    if quality == .fourK { Button("Use Full HD", action: useFullHD).buttonStyle(.glass) }
                }
            }
        }
    }
}

struct VisualizerSignalCaption: View {
    let visualization: PlaybackVisualization
    let activity: PrismVisualizerActivity

    private var caption: LocalizedStringKey {
        switch activity {
        case .still: return "Still colours. Audio response is paused."
        case .preparing: return "Preparing audio response…"
        case .sampling:
            let snapshot = visualization.snapshot
            return snapshot.isAvailable && snapshot.rms.isFinite && snapshot.peak.isFinite
                ? "Responding to measured post-EQ PCM levels. These are playback samples, not measurements of your physical output."
                : "Colour ambience only. Actual audio levels are unavailable."
        }
    }

    var body: some View {
        Text(caption)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("visualizer.signalState")
    }
}
