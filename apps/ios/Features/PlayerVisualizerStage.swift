import SwiftUI
import DesignSystem
import PlaybackKit
import RevAMPedDomain

/// Created only after the person selects Visualizer in Now Playing.
@MainActor
struct PlayerVisualizerStage: View {
    let model: AppModel
    let isPresented: Bool
    let onCoverageChange: (Bool) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var quality = PrismVisualizerQuality.standard
    @State private var status = PrismVisualizerStatus()
    @State private var renderID = UUID()
    @State private var visualizationRequester = UUID()
    @State private var isVisible = false
    @State private var surfaceVisible = false
    @State private var sessionContext: UUID?
    @State private var showsControls = false
    @State private var showsDetails = false
    @State private var designSessionID = UUID()
    @State private var designNotice: String?
    @State private var permitsMotion = !ProcessInfo.processInfo.isLowPowerModeEnabled
        && ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue

    init(model: AppModel, isPresented: Bool, onCoverageChange: @escaping (Bool) -> Void = { _ in }) {
        self.model = model
        self.isPresented = isPresented
        self.onCoverageChange = onCoverageChange
    }

    var body: some View {
        let context = model.visualizerPreferences.contextID
        let designSession = designSessionID
        let library = visualizerLibraryContext(model: model)
        VStack(alignment: .leading, spacing: 12) {
            VisualizerStage(model: model, quality: quality, isMounted: canRender,
                            activity: activity, colors: overrideColors,
                            renderID: renderID, status: renderStatus)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 28))
                .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? 240 : .infinity, alignment: .leading)
                .onDisappear { surfaceVisible = false }
                .onScrollVisibilityChange(threshold: PrismVisualizerActivity.minimumVisibleFraction) { surfaceVisible = $0 }
            PlayerVisualizerControls(quality: Binding(get: { quality }, set: { value in
                guard isCurrentSession(context) else { return }
                quality = value
            }), design: Binding(get: { model.visualizerPreferences.style }, set: { value in
                changeDesign(value, context: context, session: designSession, library: library)
            }), canChangeDesign: canChangeDesign(context: context, session: designSession, library: library),
               designName: model.visualizerPreferences.style.displayName) {
                if isCurrentSession(context) { showsControls = true }
            }
            if let designNotice, model.visualizerPreferences.persistenceIssue == nil {
                Text(designNotice).font(.footnote).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("player.visualizer.designIssue")
            }
            PlayerVisualizerFacts(model: model, quality: quality, status: status,
                                  canRender: canRender, activity: activity)
            if let issue = model.visualizerPreferences.persistenceIssue {
                StatusMessage(title: issue)
            }
            if status.failure != nil {
                VisualizerRenderingStatus(status: status)
                VisualizerRetryControls(quality: quality, retry: {
                    if isCurrentSession(context) { restartRenderer() }
                }) {
                    guard isCurrentSession(context) else { return }
                    quality = .standard
                }
            }
            DisclosureGroup("Design & render details", isExpanded: Binding(get: { showsDetails }, set: { value in
                guard isCurrentSession(context) else { return }
                showsDetails = value
            })) {
                if showsDetails {
                    VStack(alignment: .leading, spacing: 12) {
                        VisualizerDesignSummary(preferences: model.visualizerPreferences,
                                                playlistChoices: playlistChoices, artworkColors: artworkColors) {
                            if isCurrentSession(context) { showsControls = true }
                        }
                        VisualizerSignalCaption(visualization: model.playback.visualization, activity: activity)
                        if status.failure == nil {
                            Text(status.detail).font(.footnote).foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        PlayerVisualizerRenderPolicy()
                        if model.playback.phase == .buffering {
                            Text("Buffering. Motion and audio response are paused.")
                        } else if !model.playback.isPlaying {
                            Text("Play music to enable motion and audio response.")
                        } else if reduceMotion || !permitsMotion {
                            Text("Motion is paused to respect your accessibility or energy settings.")
                        }
                    }
                    .padding(.top, 8)
                }
            }
            .frame(minHeight: 44)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("player.visualizer.details")
        }
        // The shared field bounds protect primary text; hierarchy here comes from type.
        .foregroundStyle(Color.primary, Color.primary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.visualizer")
        .sheet(isPresented: $showsControls) {
            VisualizerPaletteControls(preferences: model.visualizerPreferences,
                                      context: model.visualizerPreferences.contextID,
                                      playlistChoices: playlistChoices, artworkColors: artworkColors,
                                      libraryContext: visualizerLibraryContext(model: model))
                .id(model.visualizerPreferences.contextID)
        }
        .onAppear {
            sessionContext = model.visualizerPreferences.contextID
            isVisible = true
            retireDesignActions()
            updateEnergyPolicy()
        }
        .onDisappear { endSession() }
        .onChange(of: activity.requestsLevels, initial: true) { _, enabled in
            model.playback.setVisualizationEnabled(enabled, requester: visualizationRequester)
        }
        .onChange(of: showsControls, initial: true) { _, covered in
            retireDesignActions()
            onCoverageChange(covered)
        }
        .onChange(of: isPresented) { _, _ in retireDesignActions() }
        .onChange(of: scenePhase) { _, _ in retireDesignActions() }
        .onChange(of: quality) { _, _ in restartRenderer() }
        .onChange(of: canRender) { _, mounted in
            if !mounted { clearCompletion() }
        }
        .onChange(of: model.visualizerPreferences.contextID) { _, _ in
            endSession()
            quality = .standard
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
        isPresented && isVisible && surfaceVisible && scenePhase == .active && permitsMotion
            && sessionContext == model.visualizerPreferences.contextID && !showsControls
            && status.failure == nil
    }
    private var activity: PrismVisualizerActivity {
        .init(quality: quality, status: status, canRender: canRender,
              isActivelyPlaying: model.playback.phase == .playing, reduceMotion: reduceMotion)
    }

    private var renderStatus: Binding<PrismVisualizerStatus> {
        let ticket = renderID
        let context = sessionContext
        let requestedQuality = quality
        return Binding(get: { status }, set: { updated in
            guard ticket == renderID, quality == requestedQuality, canRender,
                  context == model.visualizerPreferences.contextID else { return }
            status = updated
        })
    }

    private func isCurrentSession(_ context: UUID) -> Bool {
        isPresented && isVisible && sessionContext == context && context == model.visualizerPreferences.contextID
    }

    private func canChangeDesign(context: UUID, session: UUID, library: VisualizerLibraryContext) -> Bool {
        isCurrentSession(context) && session == designSessionID && scenePhase == .active && !showsControls
            && library.isReady && model.visualizerPreferences.canEdit
    }

    private func changeDesign(_ style: PrismVisualizerStyle, context: UUID, session: UUID,
                              library: VisualizerLibraryContext) {
        guard canChangeDesign(context: context, session: session, library: library) else { return }
        designNotice = model.visualizerPreferences.setStyle(style, context: context) ? nil
            : String(localized: "The design could not be saved. Reopen Design & colours to check the selected library and try again.")
    }

    private func retireDesignActions() {
        designSessionID = UUID()
        designNotice = nil
    }

    private func restartRenderer() {
        renderID = UUID()
        status = PrismVisualizerStatus(quality: quality)
    }

    private func invalidateContent() {
        var updated = PrismVisualizerStatus(quality: quality)
        updated.failure = status.failure
        if let failure = status.failure { updated.detail = failure }
        renderID = UUID()
        status = updated
    }

    private func clearCompletion() {
        renderID = UUID()
        status.actualWidth = nil
        status.actualHeight = nil
        status.isAnimating = false
        if status.failure == nil {
            status.detail = "Rendering is suspended while the visualiser is hidden or energy settings require it."
        }
    }

    private func endSession() {
        retireDesignActions()
        isVisible = false
        sessionContext = nil
        showsControls = false
        showsDetails = false
        clearCompletion()
        model.playback.setVisualizationEnabled(false, requester: visualizationRequester)
        onCoverageChange(false)
    }

    private func updateEnergyPolicy() {
        permitsMotion = !ProcessInfo.processInfo.isLowPowerModeEnabled
            && ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
    }
}

private struct PlayerVisualizerQualityPicker: View {
    @Binding var quality: PrismVisualizerQuality

    var body: some View {
        Picker("Rendering quality", selection: $quality) {
            Text("Full HD · Lower power").tag(PrismVisualizerQuality.standard)
            Text("4K · Higher power").tag(PrismVisualizerQuality.fourK)
        }
        .pickerStyle(.menu)
        .frame(minHeight: 44)
        .accessibilityIdentifier("player.visualizer.quality")
    }
}

private struct PlayerVisualizerControls: View {
    @Binding var quality: PrismVisualizerQuality
    @Binding var design: PrismVisualizerStyle
    let canChangeDesign: Bool
    let designName: String
    let customize: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PlayerVisualizerDesignPicker(design: $design, isEnabled: canChangeDesign)
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) { controls }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { controls }
                    VStack(alignment: .leading, spacing: 8) { controls }
                }
            }
        }
    }

    @ViewBuilder private var controls: some View {
        PlayerVisualizerQualityPicker(quality: $quality)
        Button(action: customize) {
            Label("Design & colours", systemImage: "slider.horizontal.3")
                .frame(minHeight: 44)
        }
        .buttonStyle(.glass)
        .accessibilityValue(designName)
        .accessibilityIdentifier("player.visualizer.customize")
    }
}

private struct PlayerVisualizerDesignPicker: View {
    @Binding var design: PrismVisualizerStyle
    let isEnabled: Bool

    var body: some View {
        Picker("Design", selection: $design) {
            ForEach(PrismVisualizerStyle.allCases) { style in
                Text(style.displayName).tag(style)
            }
        }
        .pickerStyle(.menu)
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: 44)
        .disabled(!isEnabled)
        .contentShape(.rect)
        .accessibilityLabel("Visualizer design")
        .accessibilityValue(design.displayName)
        .accessibilityHint(isEnabled ? "Choose a saved design for the selected library."
                           : "Design choices become available when the selected library is ready. Open Design & colours for recovery options.")
        .accessibilityIdentifier("player.visualizer.design")
    }
}

private struct PlayerVisualizerFacts: View {
    let model: AppModel
    let quality: PrismVisualizerQuality
    let status: PrismVisualizerStatus
    let canRender: Bool
    let activity: PrismVisualizerActivity

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if status.failure == nil, canRender,
               let width = status.actualWidth, let height = status.actualHeight,
               width == status.requestedWidth, height == status.requestedHeight,
               width == quality.pixelWidth, height == quality.pixelHeight {
                Label("\(width) × \(height) completed render buffer", systemImage: "display")
                    .font(.caption.monospacedDigit())
                    .accessibilityIdentifier("visualizer.renderResolution")
            } else {
                Text("Requested \(quality.pixelWidth) × \(quality.pixelHeight)")
                    .font(.caption.monospacedDigit())
                    .accessibilityIdentifier("player.visualizer.requestedResolution")
            }
            let snapshot = activity.requestsLevels ? model.playback.visualization.snapshot : .unavailable
            let hasLevels = snapshot.isAvailable && snapshot.rms.isFinite && snapshot.peak.isFinite
            if activity == .still {
                Text("Audio response paused")
            } else if activity == .preparing {
                Text("Preparing audio response…")
            } else if hasLevels {
                Text("Playback levels available")
            } else {
                Text("Ambient motion · playback levels unavailable")
            }
        }
        .font(.caption)
        .foregroundStyle(.primary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PlayerVisualizerRenderPolicy: View {
    var body: some View {
        Text("Full HD renders at 1920 × 1080. 4K renders at 3840 × 2160 and uses more graphics power. The image fits your screen; a 4K render does not change the display’s resolution.")
            .font(.footnote)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
