import SwiftUI
import AVKit
import RevAMPedDomain
import DesignSystem
import PlaybackKit

struct MiniPlayer: View {
    let model: AppModel
    @Binding var showsPlayer: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if let track = model.currentTrack {
            let context = model.libraryPresentationID
            let revision = model.playback.queueRevisionID
            HStack(spacing: 12) {
                Button { showsPlayer = true } label: {
                    HStack(spacing: 12) {
                        CoverArt(model: model, track: track, pixels: 160).frame(width: 42, height: 42)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            if !dynamicTypeSize.isAccessibilitySize {
                                Text(track.artist).font(.caption).foregroundStyle(.primary).lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("player.open")
                .accessibilityLabel("Open Now Playing, \(track.title), \(track.artist)")
                Button {
                    guard context == model.libraryPresentationID, revision == model.playback.queueRevisionID else { return }
                    model.togglePlayback()
                } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.isPlaying ? Text("Pause") : Text("Play"))
                .accessibilityIdentifier("player.transport")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
    }
}

struct PlayerView: View {
    @Environment(MusicWindow.self) private var musicWindow
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showsQueue = false
    @State private var libraryRequest: UUID?
    @State private var showsQuality = false
    @State private var showsEqualizer = false
    @State private var showsVisualizer = false
    @State private var presentation = PrismPlayerPresentation.artwork
    @State private var presentationGeneration = UUID()
    @State private var coveredPresentation: PrismPlayerPresentation?
    @State private var isVisible = false

    var body: some View {
        let context = model.visualizerPreferences.contextID
        let generation = presentationGeneration
        let mode = presentation
        let onCoverageChange = { (covered: Bool) in
            guard isVisible, generation == presentationGeneration, mode == presentation,
                  context == model.visualizerPreferences.contextID else { return }
            coveredPresentation = covered ? mode : nil
        }
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    VStack(spacing: 24) {
                        if let track = model.currentTrack {
                            PlayerComposition(model: model, track: track, availableSize: geometry.size,
                                              presentation: Binding(get: { presentation }, set: { value in
                                                  guard context == model.visualizerPreferences.contextID else { return }
                                                  resetCoverage()
                                                  presentation = value
                                              }),
                                              showsQueue: $showsQueue, showsQuality: $showsQuality,
                                              showsEqualizer: $showsEqualizer, showsVisualizer: $showsVisualizer,
                                              favouritesArePresented: isVisible && !hasUtilitySheet && coveredPresentation == nil,
                                              onCoverageChange: onCoverageChange)
                        } else {
                            ContentUnavailableView("Choose something to play", systemImage: "music.note")
                        }
                    }
                    .frame(maxWidth: 1080)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity)
                }
            }
            .background {
                PrismPlayerAtmosphere(palette: model.ambientPalette,
                                      isActive: model.playback.phase == .playing && isVisible && !hasUtilitySheet
                                          && coveredPresentation == nil,
                                      colors: atmosphereColors)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if dynamicTypeSize.isAccessibilitySize, model.currentTrack != nil {
                    TransportControls(model: model)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(.regularMaterial)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) { StudyModeBanner(model: model) }
            .navigationTitle("Now Playing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Close", systemImage: "chevron.down") { dismiss() } } }
            .sheet(isPresented: $showsQueue, onDismiss: {
                defer { libraryRequest = nil }
                guard libraryRequest == model.libraryPresentationID else { return }
                musicWindow.show(.library)
                dismiss()
            }) {
                QueueView(model: model, onOpenLibrary: { libraryRequest = model.libraryPresentationID })
            }
            .sheet(isPresented: $showsQuality) { AudioDetailsView(model: model) }
            .sheet(isPresented: $showsEqualizer) { EqualizerView(model: model) }
            .sheet(isPresented: $showsVisualizer) { VisualizerView(model: model) }
        }
        .tint(Prism.playerActionTint)
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false; resetCoverage() }
        .onChange(of: model.visualizerPreferences.contextID) { _, _ in
            resetCoverage()
            presentation = .artwork
        }
    }

    private var hasUtilitySheet: Bool { showsQueue || showsQuality || showsEqualizer || showsVisualizer }

    private var atmosphereColors: PrismVisualizerColors? {
        guard presentation == .visualizer else { return nil }
        return visualizerOverrideColors(preferences: model.visualizerPreferences,
                                       playlistChoices: visualizerPlaylistChoices(model: model))
    }

    private func resetCoverage() {
        presentationGeneration = UUID()
        coveredPresentation = nil
    }
}

private struct PlayerComposition: View {
    let model: AppModel
    let track: Track
    let availableSize: CGSize
    @Binding var presentation: PrismPlayerPresentation
    @Binding var showsQueue: Bool
    @Binding var showsQuality: Bool
    @Binding var showsEqualizer: Bool
    @Binding var showsVisualizer: Bool
    let favouritesArePresented: Bool
    let onCoverageChange: (Bool) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let contentWidth = max(0, min(1080, availableSize.width - 56))
        let isWide = contentWidth >= 720 && !dynamicTypeSize.isAccessibilitySize
        let controlsWidth = min(460, isWide ? (contentWidth - 48) / 2 : contentWidth)
        let layout = isWide
            ? AnyLayout(HStackLayout(alignment: .center, spacing: 48))
            : AnyLayout(VStackLayout(alignment: .center, spacing: 22))
        layout {
            PlayerPresentationStage(model: model, track: track, presentation: $presentation,
                                    artworkWidth: isWide ? 460 : dynamicTypeSize.isAccessibilitySize ? 160 : min(320, max(180, availableSize.height * 0.39)),
                                    isPresented: !showsQueue && !showsQuality && !showsEqualizer && !showsVisualizer,
                                    onCoverageChange: onCoverageChange)
                .frame(maxWidth: 460)
            PlayerControlsPanel(model: model, track: track, availableWidth: controlsWidth, showsQueue: $showsQueue, showsQuality: $showsQuality, showsEqualizer: $showsEqualizer, showsVisualizer: $showsVisualizer, favouritesArePresented: favouritesArePresented)
                .frame(maxWidth: 460)
        }
    }
}

private struct PlayerPresentationStage: View {
    let model: AppModel
    let track: Track
    @Binding var presentation: PrismPlayerPresentation
    let artworkWidth: CGFloat
    let isPresented: Bool
    let onCoverageChange: (Bool) -> Void

    var body: some View {
        VStack(spacing: 16) {
            PlayerPresentationPicker(presentation: $presentation)
            switch presentation {
            case .artwork:
                PlayerArtworkStage(model: model, track: track)
                    .frame(maxWidth: artworkWidth)
            case .visualizer:
                PlayerVisualizerStage(model: model, isPresented: isPresented,
                                      onCoverageChange: onCoverageChange)
            case .lyrics:
                PlayerLyricsStage(model: model, isPresented: isPresented,
                                  onCoverageChange: onCoverageChange)
            }
        }
    }
}

private struct PlayerPresentationPicker: View {
    @Binding var presentation: PrismPlayerPresentation

    var body: some View {
        Picker("Now Playing view", selection: $presentation) {
            ForEach(PrismPlayerPresentation.allCases) { mode in
                Label(mode.displayName, systemImage: mode.systemImage).tag(mode)
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("player.presentation")
    }
}

private struct PlayerControlsPanel: View {
    let model: AppModel
    let track: Track
    let availableWidth: CGFloat
    @Binding var showsQueue: Bool
    @Binding var showsQuality: Bool
    @Binding var showsEqualizer: Bool
    @Binding var showsVisualizer: Bool
    let favouritesArePresented: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 16) {
            PlayerTrackHeading(model: model, track: track, showsQueue: $showsQueue, showsQuality: $showsQuality)
            PlayerTimeline(model: model)
            if !dynamicTypeSize.isAccessibilitySize { TransportControls(model: model) }
            if model.canPlay(track) {
                TrackFavouriteControl(model: model, track: track,
                                      context: favouritesArePresented ? model.favouritesContext : nil)
                    .id(model.playback.currentEntryID)
                    .id(favouritesArePresented)
                    .disabled(!favouritesArePresented)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let error = model.playbackError { StatusMessage(title: error) }
            if let error = model.error { StatusMessage(title: error) }
            PlayerSecondaryControls(availableWidth: availableWidth, showsQueue: $showsQueue, showsQuality: $showsQuality, showsEqualizer: $showsEqualizer, showsVisualizer: $showsVisualizer)
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                : AnyLayout(HStackLayout(spacing: 12))
            layout {
                SleepTimerControl(model: model)
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                RoutePicker().frame(width: 44, height: 44)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct PlayerArtworkStage: View {
    let model: AppModel
    let track: Track

    var body: some View {
        CoverArt(model: model, track: track, pixels: 1200)
            .shadow(color: .black.opacity(0.28), radius: 18, x: 0, y: 12)
            .padding(20)
            .background { PrismArtworkField() }
            .clipShape(.rect(cornerRadius: 28))
            .accessibilityLabel("Album artwork for \(track.album)")
    }
}

private struct PlayerTrackHeading: View {
    var labels = SongLabelSettings()
    let model: AppModel
    let track: Track
    @Binding var showsQueue: Bool
    @Binding var showsQuality: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let entry = model.playback.currentEntry
        let source = entry?.listeningReference
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        layout {
            VStack(alignment: .leading, spacing: 8) {
                Text(track.title).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                Text(track.artist).font(.subheadline).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(track.album).font(.footnote).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let source {
                    Group {
                        switch source.recordingID {
                        case .device: Label("Imported original", systemImage: "internaldrive")
                        case .plex: Label("Saved original", systemImage: "arrow.down.circle")
                        }
                    }
                    .font(.caption.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                }
                labels.line(for: track, model: model, onPlayer: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let entry, source != nil {
                Menu {
                    Button("Show in Queue", systemImage: "list.bullet") {
                        guard model.playback.currentEntry == entry else { return }
                        showsQueue = true
                    }
                    Button("Audio Details", systemImage: "info.circle") {
                        guard model.playback.currentEntry == entry else { return }
                        showsQuality = true
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(.rect)
                }
                .accessibilityLabel("Actions for \(track.title)")
                .accessibilityIdentifier("player.personal.actions")
            } else {
                TrackActions(model: model, track: track, isDownloaded: model.hasSavedOriginal(track),
                             playbackPolicy: entry?.playbackPolicy ?? .automatic, onOpenLibrary: { dismiss() })
            }
        }
    }
}

@MainActor
private struct PlayerTimeline: View {
    private struct ScrubContext: Hashable {
        let libraryPresentationID: UUID
        let revision: UUID
        let entryID: UUID
    }

    let model: AppModel
    @State private var scrubPosition = 0.0
    @State private var isScrubbing = false
    @State private var scrubContext: ScrubContext? = nil
    @State private var isVisible = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var playbackContext: ScrubContext? {
        guard let entryID = model.playback.currentEntryID else { return nil }
        return ScrubContext(libraryPresentationID: model.libraryPresentationID,
                            revision: model.playback.queueRevisionID, entryID: entryID)
    }

    private func commitSeek(to position: Double, context: ScrubContext) {
        guard isVisible, context == playbackContext else { return }
        model.seek(to: position)
    }

    var body: some View {
        let context = playbackContext
        let timeline = PlayerScrubRange(duration: model.duration)
        let isCurrentScrub = isScrubbing && scrubContext != nil && scrubContext == context
        let elapsed = timeline.timeLabel(isCurrentScrub ? scrubPosition : model.elapsed, clock: clock)
        let total = timeline.timeLabel(timeline.duration, clock: clock)
        VStack(spacing: 6) {
            Slider(
                value: Binding(
                    get: {
                        let isCurrentScrub = isScrubbing && scrubContext != nil
                            && scrubContext == context && context == playbackContext
                        return timeline.position(isCurrentScrub ? scrubPosition : model.elapsed)
                    },
                    set: { value in
                        guard isVisible, let context, context == playbackContext,
                              timeline.duration == model.duration, let position = timeline.seekTarget(value) else { return }
                        if isScrubbing {
                            guard scrubContext == context else { return }
                            scrubPosition = position
                        } else {
                            // Adjustable input can change the value without editing callbacks.
                            commitSeek(to: position, context: context)
                        }
                    }
                ),
                in: timeline.bounds,
                onEditingChanged: { editing in
                    guard isVisible, let context, context == playbackContext else { return }
                    if editing {
                        guard !isScrubbing, timeline.isAvailable, timeline.duration == model.duration else { return }
                        scrubContext = context
                        scrubPosition = timeline.position(model.elapsed)
                        isScrubbing = true
                    } else {
                        guard isScrubbing, scrubContext == context else { return }
                        // A refined duration can arrive during a drag. End the
                        // gesture even if that update made seeking unavailable.
                        let target = PlayerScrubRange(duration: model.duration).seekTarget(scrubPosition)
                        resetScrub()
                        if let target { commitSeek(to: target, context: context) }
                    }
                }
            )
            .id(context)
            .disabled(!timeline.isAvailable || context == nil)
            .accessibilityLabel("Playback position")
            .accessibilityValue(timeline.isAvailable ? Text("\(elapsed) of \(total)") : Text("Duration unavailable"))
            HStack {
                Text(elapsed)
                Spacer()
                if !dynamicTypeSize.isAccessibilitySize {
                    Text(model.playbackStatus)
                    Spacer()
                }
                Text(total)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.primary)
            if dynamicTypeSize.isAccessibilitySize {
                Text(model.playbackStatus).font(.caption).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { isVisible = true }
        .onChange(of: context) { _, newContext in
            guard newContext == playbackContext, scrubContext != newContext else { return }
            resetScrub()
        }
        .onChange(of: timeline.isAvailable) { _, available in
            if !available { resetScrub() }
        }
        .onDisappear {
            isVisible = false
            resetScrub()
        }
    }

    private func clock(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }

    private func resetScrub() {
        scrubContext = nil
        scrubPosition = 0
        isScrubbing = false
    }
}

private struct TransportControls: View {
    let model: AppModel
    @ScaledMetric(relativeTo: .title2) private var skipSymbolSize = 22.0
    @ScaledMetric(relativeTo: .largeTitle) private var playSymbolSize = 28.0

    var body: some View {
        let context = model.libraryPresentationID
        let revision = model.playback.queueRevisionID
        GlassEffectContainer(spacing: 24) {
            HStack(spacing: 32) {
                Button("Previous track", systemImage: "backward.fill") {
                    model.requestAdvance(previous: true, expectedContextID: context, expectedRevision: revision)
                }
                    .font(.system(size: min(skipSymbolSize, 32), weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(minWidth: 48, minHeight: 48)
                    .contentShape(.rect)
                Button(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause.fill" : "play.fill") {
                    guard context == model.libraryPresentationID, revision == model.playback.queueRevisionID else { return }
                    model.togglePlayback()
                }
                .font(.system(size: min(playSymbolSize, 40), weight: .semibold))
                .frame(minWidth: 76, minHeight: 64)
                .contentShape(.rect)
                .buttonStyle(.glassProminent)
                Button("Next track", systemImage: "forward.fill") {
                    model.requestAdvance(previous: false, expectedContextID: context, expectedRevision: revision)
                }
                    .font(.system(size: min(skipSymbolSize, 32), weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(minWidth: 48, minHeight: 48)
                    .contentShape(.rect)
            }
            .labelStyle(.iconOnly)
        }
    }
}

private struct PlayerSecondaryControls: View {
    let availableWidth: CGFloat
    @Binding var showsQueue: Bool
    @Binding var showsQuality: Bool
    @Binding var showsEqualizer: Bool
    @Binding var showsVisualizer: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let expandsLabels = dynamicTypeSize > .large || availableWidth < 280
        let layout = expandsLabels
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        GlassEffectContainer(spacing: 8) {
            layout {
                PlayerUtilityButton(title: "Queue", symbol: "list.bullet", expandsLabel: expandsLabels) { showsQueue = true }
                PlayerUtilityButton(title: "Equalizer", symbol: "slider.horizontal.3", expandsLabel: expandsLabels) { showsEqualizer = true }
                PlayerUtilityButton(title: "Visualiser", symbol: "sparkles.tv", expandsLabel: expandsLabels) { showsVisualizer = true }
                    .accessibilityIdentifier("visualizer.open")
                PlayerUtilityButton(title: "Details", symbol: "info.circle", expandsLabel: expandsLabels) { showsQuality = true }
            }
            .padding(8)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
        }
    }
}

private struct PlayerUtilityButton: View {
    let title: LocalizedStringKey
    let symbol: String
    let expandsLabel: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if expandsLabel {
                Label(title, systemImage: symbol)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
            } else {
                VStack(spacing: 4) {
                    Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                    Text(title).font(.caption2.weight(.medium))
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }
}

/// Uses the real system route picker, with no simulated route or quality claims.
private struct RoutePicker: UIViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme

    func makeUIView(context: Context) -> AVRoutePickerView { AVRoutePickerView() }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        uiView.tintColor = .label
        uiView.activeTintColor = .systemBlue
    }
}

struct QueueView: View {
    @Environment(MusicWindow.self) private var musicWindow
    var labels = SongLabelSettings()
    let model: AppModel
    var onOpenLibrary: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var showsSaveQueue = false
    @State private var deviceSaveRequest: DevicePlaylistAdditionRequest?
    @State private var deviceSaveError: String?
    @State private var mountID: UUID?
    @State private var actions: [UUID: Task<Void, Never>] = [:]
    @State private var actionError: String?

    var body: some View {
        let context = ActionContext(model: model)
        let mount = mountID
        NavigationStack {
            List {
                Section {
                    Toggle("Shuffle", isOn: Binding(get: { model.playback.isShuffled }, set: { value in
                        guard canAct(context: context, mount: mount) else { return }
                        model.setQueueShuffled(value)
                    }))
                    .disabled(!model.canUseSelectedLibrary)
                    Picker("Repeat", selection: Binding(get: { model.playback.repeatMode }, set: { value in
                        guard canAct(context: context, mount: mount) else { return }
                        model.setQueueRepeatMode(value)
                    })) {
                        Text("Off").tag(RepeatMode.off)
                        Text("One track").tag(RepeatMode.one)
                        Text("Queue").tag(RepeatMode.all)
                    }
                    .disabled(!model.canUseSelectedLibrary)
                    Button("Undo queue edit", systemImage: "arrow.uturn.backward") { undoQueue(context: context, mount: mount) }
                        .disabled(!model.canUseSelectedLibrary || !model.playback.canUndoQueue)
                    if model.isPersonalQueue {
                        PersonalQueueSaveButton(model: model)
                    } else if usesDeviceQueueSave {
                        Button("Save queue as playlist", systemImage: "text.badge.plus") {
                            guard canAct(context: context, mount: mount) else { return }
                            captureDeviceQueue()
                        }
                            .disabled(!canSaveDeviceQueue)
                            .accessibilityIdentifier("queue.saveDevicePlaylist")
                    } else {
                        Button("Save queue as playlist", systemImage: "text.badge.plus") {
                            guard canAct(context: context, mount: mount), !model.queue.isEmpty else { return }
                            showsSaveQueue = true
                        }
                            .disabled(!model.canUseSelectedLibrary || model.queue.isEmpty)
                    }
                }
                if let actionError {
                    Section {
                        Text(actionError).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                        Button("Open Library", systemImage: "music.note.house") { openLibrary(context: context, mount: mount) }
                    }
                }
                if !model.isPersonalQueue && usesDeviceQueueSave {
                    Section {
                        if model.isLoadingDeviceLibrary || model.deviceCollection.isLoading {
                            ProgressView("Opening device playlists…")
                        } else if model.deviceCollection.isWorking {
                            ProgressView("Updating device playlists…")
                        } else if !hasDevicePlaylistLibrary || !model.canUseSelectedLibrary || !model.deviceCollection.canEdit {
                            Text("Open your device library before saving this queue.")
                            Button("Open Library", systemImage: "music.note.house") { openLibrary(context: context, mount: mount) }
                        } else if model.queue.isEmpty {
                            Text("Add music to the queue before saving a playlist.")
                        } else {
                            Text("\(model.queue.count) queue entries ready to save.")
                        }
                        if let message = deviceSaveError ?? model.deviceCollection.error ?? model.musicImportError {
                            Text(message).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                        }
                    } footer: {
                        Text("Saved on this device · Not synced to Plex. The current queue order and repeated tracks are preserved.")
                            .foregroundStyle(.primary)
                    }
                }
                Section("Current queue") {
                    if model.queue.isEmpty {
                        if model.isLoadingDeviceLibrary {
                            ProgressView("Opening imported music…")
                        } else {
                            ContentUnavailableView {
                                Label("Your queue is empty", systemImage: "text.line.first.and.arrowtriangle.forward")
                            } description: {
                                if model.isPersonalQueue {
                                    Text("Play a personal playlist or start a new queue from Library.")
                                } else {
                                    Text("Choose music in Library and add it to Up Next. Adding music does not start playback.")
                                }
                            }
                            Button("Open Library", systemImage: "music.note.house") { openLibrary(context: context, mount: mount) }
                        }
                    } else if model.playback.currentEntryID == nil {
                        Text("Nothing is playing. Choose an available queued recording to begin; the queued order is preserved.")
                            .foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                    }
                    if !model.queue.isEmpty && !model.canUseSelectedLibrary {
                        Text("Open your music library before playing queued recordings.")
                            .foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                        Button("Open Library", systemImage: "music.note.house") { openLibrary(context: context, mount: mount) }
                    }
                    ForEach(model.queue.enumerated(), id: \.element.id) { index, entry in
                        QueueEntryRow(model: model, entry: entry, position: index + 1, count: model.queue.count,
                                      select: { selectEntry(entry, context: context, mount: mount) },
                                      remove: { removeEntry(entry, context: context, mount: mount) },
                                      moveEarlier: { moveEntry(entry, earlier: true, context: context, mount: mount) },
                                      moveLater: { moveEntry(entry, earlier: false, context: context, mount: mount) })
                    }
                }
                if !model.playback.history.isEmpty {
                    Section("Queue history") {
                        ForEach(model.playback.history) { entry in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(entry.track.title).font(.headline)
                                Text(entry.track.artist).foregroundStyle(.primary)
                                labels.line(for: entry.track, model: model)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Queue")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") {
                guard hasSurface(context: context, mount: mount) else { return }
                retireActions(); retireDeviceSave(); showsSaveQueue = false
                dismiss()
            } } }
            .sheet(isPresented: $showsSaveQueue) {
                SaveQueueCollectionView(model: model.collection, tracks: model.queue.map(\.track))
            }
            .sheet(item: deviceSaveBinding) { request in
                AddTracksToDevicePlaylistView(model: model, request: request)
                    .id(request.id)
            }
            .onAppear { mountID = UUID() }
            .onDisappear { mountID = nil; retireActions(); retireDeviceSave(); showsSaveQueue = false }
            .onChange(of: context) { previous, current in
                // An accepted operation can itself publish a revision before it
                // finishes loading. Only a session change retires that task.
                guard !previous.sharesSession(with: current) else { return }
                retireActions(); retireDeviceSave(); showsSaveQueue = false
                if mountID != nil { mountID = UUID() }
            }
        }
    }

    private func hasSurface(context: ActionContext, mount: UUID?) -> Bool {
        guard let mount else { return false }
        return mountID == mount && context == ActionContext(model: model)
    }

    private func canAct(context: ActionContext, mount: UUID?) -> Bool {
        hasSurface(context: context, mount: mount) && model.canUseSelectedLibrary
            && !showsSaveQueue && deviceSaveRequest == nil
    }

    private func perform(context: ActionContext, mount: UUID?, operation: @escaping @MainActor () async -> Void) {
        guard canAct(context: context, mount: mount) else { return }
        actionError = nil
        let id = UUID()
        actions[id] = Task { @MainActor in
            // A dismissal can retire a pending tap. Once dispatched, the
            // controller owns playback and any newer command supersedes it.
            guard !Task.isCancelled, actions.removeValue(forKey: id) != nil,
                  canAct(context: context, mount: mount) else { return }
            await operation()
        }
    }

    private func undoQueue(context: ActionContext, mount: UUID?) {
        guard canAct(context: context, mount: mount), model.playback.canUndoQueue,
              let claim = model.admitQueueCommand(.undo) else { return }
        let entries = model.queue
        let currentID = model.playback.currentEntryID
        let shuffled = model.playback.isShuffled
        perform(context: context, mount: mount) {
            guard model.queue == entries, model.playback.currentEntryID == currentID,
                  model.playback.isShuffled == shuffled, model.playback.canUndoQueue else {
                actionError = String(localized: "The queue changed before Undo was applied. Review the current queue and try again.")
                return
            }
            await model.undoQueue(admitted: claim)
        }
    }

    private func currentEntry(_ entry: QueueEntry) -> QueueEntry? {
        model.queue.first { $0 == entry }
    }

    private func selectEntry(_ entry: QueueEntry, context: ActionContext, mount: UUID?) {
        guard canAct(context: context, mount: mount), let current = currentEntry(entry) else { return }
        guard model.canControl(current) else {
            actionError = String(localized: "This queued recording is unavailable. Open Library to recover your music; your queue is unchanged.")
            return
        }
        guard let claim = model.admitQueueCommand(.select(current.id)) else { return }
        perform(context: context, mount: mount) {
            guard let current = currentEntry(entry), model.canControl(current) else {
                actionError = String(localized: "This queued recording is no longer available. Your queue is unchanged.")
                return
            }
            await model.selectQueueEntry(current.id, admitted: claim)
        }
    }

    private func removeEntry(_ entry: QueueEntry, context: ActionContext, mount: UUID?) {
        guard canAct(context: context, mount: mount), currentEntry(entry) != nil,
              let claim = model.admitQueueCommand(.remove([entry.id])) else { return }
        perform(context: context, mount: mount) {
            guard let current = currentEntry(entry) else { return }
            await model.removeQueueEntries([current.id], admitted: claim)
        }
    }

    private func moveEntry(_ entry: QueueEntry, earlier: Bool, context: ActionContext, mount: UUID?) {
        guard canAct(context: context, mount: mount), currentEntry(entry) != nil else { return }
        let entries = model.queue
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        let destination: UUID?
        if earlier {
            guard index > 0 else { return }
            destination = entries[index - 1].id
        } else {
            guard entries.indices.contains(index + 1) else { return }
            destination = entries.indices.contains(index + 2) ? entries[index + 2].id : nil
        }
        actionError = nil
        model.moveQueueEntry(entry.id, before: destination)
    }

    private func retireActions() {
        for task in actions.values { task.cancel() }
        actions.removeAll()
        actionError = nil
    }

    private var usesDeviceQueueSave: Bool {
        model.isUsingDeviceLibrary || model.isLoadingDeviceLibrary
            || (model.accountID == nil && model.musicImportError != nil)
    }

    private var hasDevicePlaylistLibrary: Bool {
        guard let library = model.deviceLibraryID else { return false }
        return model.deviceCollection.libraryID == library
    }

    private var canSaveDeviceQueue: Bool {
        !model.queue.isEmpty && hasDevicePlaylistLibrary && model.canUseSelectedLibrary
            && model.deviceCollection.canEdit && deviceSaveRequest == nil
    }

    private var deviceSaveBinding: Binding<DevicePlaylistAdditionRequest?> {
        let expectedID = deviceSaveRequest?.id
        return Binding {
            guard let request = deviceSaveRequest, hasSameDeviceLifetime(request) else { return nil }
            return request
        } set: { value in
            guard case nil = value, deviceSaveRequest?.id == expectedID else { return }
            deviceSaveRequest = nil
        }
    }

    private func hasSameDeviceLifetime(_ request: DevicePlaylistAdditionRequest) -> Bool {
        model.deviceLibraryID == request.libraryID && model.deviceCollection.libraryID == request.libraryID
            && model.deviceCollection.librarySessionID == request.librarySessionID
            && model.libraryPresentationID == request.libraryPresentationID
    }

    private func captureDeviceQueue() {
        guard usesDeviceQueueSave, canSaveDeviceQueue else { return }
        let tracks = model.queue.map(\.track)
        deviceSaveError = nil
        guard tracks.count <= DevicePlaylist.maximumEntries else {
            deviceSaveError = String(localized: "This queue exceeds the device playlist limit of \(DevicePlaylist.maximumEntries) entries. Shorten the queue before saving; no playlist has been changed.")
            return
        }
        guard let request = DevicePlaylistAdditionRequest(model: model, tracks: tracks), hasSameDeviceLifetime(request) else {
            deviceSaveError = String(localized: "Some queued recordings are no longer in this device library. Review the queue before saving; no playlist has been changed.")
            return
        }
        deviceSaveRequest = request
    }

    private func retireDeviceSave() {
        deviceSaveRequest = nil
        deviceSaveError = nil
    }

    private func openLibrary(context: ActionContext, mount: UUID?) {
        guard hasSurface(context: context, mount: mount) else { return }
        retireActions()
        retireDeviceSave()
        showsSaveQueue = false
        if let onOpenLibrary { onOpenLibrary() }
        else { musicWindow.show(.library) }
        dismiss()
    }

    private struct ActionContext: Equatable {
        let presentationID: UUID
        let revision: UUID
        let deviceLibraryID: DeviceLibraryID?
        let accountID: String?
        let collectionSessionID: UUID
        let deviceSessionID: UUID

        func sharesSession(with other: Self) -> Bool {
            presentationID == other.presentationID && deviceLibraryID == other.deviceLibraryID
                && accountID == other.accountID && collectionSessionID == other.collectionSessionID
                && deviceSessionID == other.deviceSessionID
        }

        @MainActor init(model: AppModel) {
            revision = model.playback.queueRevisionID
            presentationID = model.libraryPresentationID
            deviceLibraryID = model.deviceLibraryID
            accountID = model.accountID
            collectionSessionID = model.collection.accountSessionID
            deviceSessionID = model.deviceCollection.librarySessionID
        }
    }
}

private struct QueueEntryRow: View {
    var labels = SongLabelSettings()
    let model: AppModel
    let entry: QueueEntry
    let position: Int
    let count: Int
    let select: () -> Void
    let remove: () -> Void
    let moveEarlier: () -> Void
    let moveLater: () -> Void

    private var spokenPosition: Text {
        entry.id == model.playback.currentEntryID
            ? Text("Current track, \(position) of \(count)")
            : Text("Track \(position) of \(count)")
    }

    var body: some View {
        let facts = labels.line(for: entry.track, model: model)
        HStack(spacing: 12) {
            Button {
                select()
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(entry.track.title).font(.headline).foregroundStyle(.primary)
                        Text(entry.track.artist).foregroundStyle(.primary)
                        facts
                    }
                    Spacer(minLength: 0)
                    if entry.id == model.playback.currentEntryID {
                        Image(systemName: "speaker.wave.2.fill")
                            .accessibilityLabel("Current track")
                    }
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: facts.spoken(after: String(localized: "Play \(entry.track.title), \(entry.track.artist)"))))
            .accessibilityValue(spokenPosition)
            Menu {
                Button("Move earlier", systemImage: "arrow.up") {
                    moveEarlier()
                }
                .disabled(model.queue.first?.id == entry.id)
                Button("Move later", systemImage: "arrow.down") {
                    moveLater()
                }
                .disabled(model.queue.last?.id == entry.id)
                Button("Remove from queue", systemImage: "minus.circle", role: .destructive) {
                    remove()
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(.rect)
            }
            .accessibilityLabel("Queue actions for \(entry.track.title), \(entry.track.artist)")
            .accessibilityValue(spokenPosition)
        }
        .padding(.vertical, 5)
    }
}

private struct SleepTimerControl: View {
    let model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var isMounted = false
    @State private var mountID: UUID?
    @State private var actionError: String?

    var body: some View {
        let context = SourceContext(model: model)
        let current = model.queue.first { $0.id == model.playback.currentEntryID }
        let occurrence = current.map { Occurrence(id: $0.id, mediaID: $0.track.id) }
        let timer = model.playback.sleepTimer
        let request = Request(context: context, mountID: mountID, wasActiveScene: scenePhase == .active,
                              occurrence: occurrence, timerRevision: timer.revision)
        let timerActive = timer.isActive
        let canConfigure = hasSurface(request) && context.source != nil && model.canUseSelectedLibrary
        let canUseBoundary = canConfigure && hasCurrentOccurrence(request)
        VStack(alignment: .leading, spacing: 8) {
            Menu {
                Button("15 minutes") { apply(.duration(15 * 60), request: request) }
                    .disabled(!canConfigure)
                    .accessibilityIdentifier("player.sleepTimer.duration15")
                Button("30 minutes") { apply(.duration(30 * 60), request: request) }
                    .disabled(!canConfigure)
                    .accessibilityIdentifier("player.sleepTimer.duration30")
                Button("60 minutes") { apply(.duration(60 * 60), request: request) }
                    .disabled(!canConfigure)
                    .accessibilityIdentifier("player.sleepTimer.duration60")
                Button("End of track") { apply(.endOfTrack, request: request) }
                    .disabled(!canUseBoundary)
                    .accessibilityIdentifier("player.sleepTimer.endOfTrack")
                Button("End of album") { apply(.endOfAlbum, request: request) }
                    .disabled(!canUseBoundary)
                    .accessibilityIdentifier("player.sleepTimer.endOfAlbum")
                if timerActive {
                    Button("Cancel timer", role: .destructive) { apply(.cancel, request: request) }
                        .accessibilityIdentifier("player.sleepTimer.cancelInMenu")
                }
            } label: {
                Label(timerActive ? "Change sleep timer" : "Sleep timer", systemImage: "moon.zzz")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.glass)
            .disabled(!hasSurface(request) || (!canConfigure && !timerActive))
            .accessibilityValue(timerLabel(timer.mode))
            .accessibilityHint(timerActive ? "Choose a new stop or cancel the current timer." : "Choose a duration or a stop at the current track or album boundary.")
            .accessibilityIdentifier("player.sleepTimer.menu")
            if timerActive {
                TimerStatus(timer: timer, target: model.queue.first { $0.id == timer.targetOccurrenceID }?.track,
                            visible: isMounted && scenePhase == .active)
                Button {
                    apply(.cancel, request: request)
                } label: {
                    Label("Cancel sleep timer", systemImage: "xmark.circle")
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .accessibilityHint("Cancels the pending stop without starting playback.")
                .accessibilityIdentifier("player.sleepTimer.cancel")
            }
            if let actionError {
                Text(actionError).font(.footnote).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("player.sleepTimer.error")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.sleepTimer")
        .onAppear { isMounted = true; renewLifetime() }
        .onDisappear { isMounted = false; mountID = nil; actionError = nil }
        .onChange(of: context) { _, _ in renewLifetime() }
        .onChange(of: occurrence) { _, _ in renewLifetime() }
        .onChange(of: scenePhase) { _, _ in renewLifetime() }
    }

    private func renewLifetime() {
        mountID = isMounted && scenePhase == .active ? UUID() : nil
        actionError = nil
    }

    private func timerLabel(_ mode: PlaybackSleepTimer.Mode) -> Text {
        switch mode {
        case .off: Text("Off")
        case .duration: Text("Timed stop")
        case .endOfTrack: Text("End of track")
        case .endOfAlbum: Text("End of album")
        }
    }

    private func hasSurface(_ request: Request) -> Bool {
        guard isMounted, request.wasActiveScene, scenePhase == .active,
              let expectedMount = request.mountID, expectedMount == mountID else { return false }
        return request.context == SourceContext(model: model)
    }

    private func hasCurrentOccurrence(_ request: Request) -> Bool {
        guard let occurrence = request.occurrence, model.playback.currentEntryID == occurrence.id,
              let entry = model.queue.first(where: { $0.id == occurrence.id && $0.track.id == occurrence.mediaID }) else { return false }
        return model.canUseSelectedLibrary && model.canControl(entry)
    }

    private func apply(_ choice: Choice, request: Request) {
        guard hasSurface(request) else { return }
        actionError = nil
        let accepted: Bool
        switch choice {
        case .cancel:
            guard model.playback.sleepTimer.isActive else { return }
            accepted = model.playback.setSleepTimer(expectedRevision: request.timerRevision)
        case .duration(let seconds):
            guard request.context.source != nil, model.canUseSelectedLibrary else { return }
            accepted = model.playback.setSleepTimer(seconds: seconds, expectedRevision: request.timerRevision)
        case .endOfTrack, .endOfAlbum:
            guard request.context.source != nil, hasCurrentOccurrence(request) else {
                actionError = String(localized: "The current recording is no longer available. Choose an available track before setting a boundary stop.")
                return
            }
            accepted = model.playback.setSleepTimer(endOfTrack: choice == .endOfTrack, endOfAlbum: choice == .endOfAlbum,
                                                    expectedRevision: request.timerRevision)
        }
        if !accepted {
            actionError = String(localized: "The sleep timer changed. Check its current stop and try again.")
        }
    }

    private enum Choice: Equatable {
        case duration(Double)
        case endOfTrack
        case endOfAlbum
        case cancel
    }

    private enum Source: Equatable {
        case device(DeviceLibraryID)
        case plex(String)
    }

    private struct SourceContext: Equatable {
        let presentationID: UUID
        let source: Source?
        let sessionID: UUID?

        @MainActor init(model: AppModel) {
            presentationID = model.libraryPresentationID
            if let library = model.deviceLibraryID {
                source = .device(library)
                sessionID = model.deviceCollection.librarySessionID
            } else if let account = model.accountID {
                source = .plex(account)
                sessionID = model.collection.accountSessionID
            } else {
                source = nil
                sessionID = nil
            }
        }
    }

    private struct Occurrence: Equatable {
        let id: UUID
        let mediaID: MediaID
    }

    private struct Request {
        let context: SourceContext
        let mountID: UUID?
        let wasActiveScene: Bool
        let occurrence: Occurrence?
        let timerRevision: UUID
    }

    private struct TimerStatus: View {
        let timer: PlaybackSleepTimer
        let target: Track?
        let visible: Bool

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text("Sleep timer active").font(.footnote.weight(.semibold))
                switch timer.mode {
                case .off: EmptyView()
                case .duration:
                    if visible {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            if let seconds = timer.remainingSeconds() {
                                let remaining = Duration.seconds(seconds.rounded(.up)).formatted(.time(pattern: .minuteSecond))
                                Text("Playback stops in \(remaining)").monospacedDigit()
                            }
                        }
                    }
                case .endOfTrack, .endOfAlbum:
                    if let target {
                        Text("Playback stops after \(target.title) by \(target.artist).")
                    } else {
                        Text(timer.mode == .endOfTrack ? "Playback stops at the end of this track." : "Playback stops at the end of this album.")
                    }
                }
            }
            .font(.footnote)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("player.sleepTimer.status")
        }
    }
}

private struct AudioDetailsView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var inspectsNext = false
    @State private var inspection: UpcomingAudioInspection?
    @State private var unavailableID: UUID?

    private func sampleRate(_ hertz: Double?) -> String? {
        guard let hertz, hertz.isFinite, hertz > 0 else { return nil }
        return "\((hertz / 1_000).formatted()) kHz"
    }

    var body: some View {
        NavigationStack {
            Form {
                if let track = model.currentTrack, let quality = model.savedQuality(for: track) ?? model.sourceQuality(for: track) {
                    Section {
                        LabeledContent("Codec", value: quality.codec?.uppercased() ?? "Unknown")
                        LabeledContent("Container", value: quality.container?.uppercased() ?? "Unknown")
                        LabeledContent("Sample rate", value: sampleRate(quality.sampleRate) ?? "Unknown")
                        LabeledContent("Bit depth", value: quality.bitDepth.map { "\($0) bit" } ?? "Unknown")
                        LabeledContent("Bitrate", value: quality.bitrateKbps.map { "\($0) kbps" } ?? "Unknown")
                    } header: {
                        if model.isUsingDeviceLibrary {
                            Text("Source · inspected on this device")
                        } else if model.savedQuality(for: track) != nil {
                            Text("Saved original · inspected on this device")
                        } else {
                            Text("Source · reported by Plex")
                        }
                    }
                } else if model.playback.spatialSourceSummary == nil {
                    Section("Source") { Text("Source format details are unavailable.") }
                }
                Section("Delivery") { Text(model.deliveryDescription) }
                Section("Decode and processing") {
                    Text(model.playback.processingDescription)
                    if let status = model.playback.equalizerStatus, let rate = sampleRate(status.sampleRate) {
                        LabeledContent("Observed PCM rate", value: rate)
                        LabeledContent("PCM channels", value: status.channelCount.formatted())
                    }
                }
                spatialAudio
                if let id = model.playback.upcomingInspectionID {
                    Section {
                        DisclosureGroup("Next track’s opening", isExpanded: $inspectsNext) {
                            if let inspection, inspection.id == id {
                                LabeledContent("Measured duration", value: "\(inspection.seconds.formatted(.number.precision(.fractionLength(0...2)))) s")
                                LabeledContent("Sample peak", value: level(inspection.samplePeakDBFS))
                                LabeledContent("Average level (RMS)", value: level(inspection.rmsDBFS))
                                Text("Measured before EQ and output volume, using only audio already prepared for playback.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            } else if unavailableID == id {
                                Text("Levels are unavailable for this opening.")
                            } else if inspectsNext {
                                ProgressView("Measuring levels…")
                            }
                        }
                        .accessibilityIdentifier("audio.upcoming.inspect")
                        .task(id: inspectsNext ? id : nil) {
                            inspection = nil
                            unavailableID = nil
                            guard inspectsNext else { return }
                            let result = await model.playback.inspectUpcomingAudio(id: id)
                            guard !Task.isCancelled, inspectsNext, model.playback.upcomingInspectionID == id else { return }
                            inspection = result
                            if result == nil { unavailableID = id }
                        }
                    }
                }
                Section("Output") {
                    Text(model.playback.outputDescription)
                    if let rendering = model.playback.spatialRenderingSummary {
                        LabeledContent("Observed rendering", value: rendering)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("audio.spatial.rendering")
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Head tracking · Managed by the system").font(.subheadline.weight(.medium))
                        Text(model.playback.spatialTrackingSummary)
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("audio.spatial.tracking")
                    Text("Source format does not establish Bluetooth, AirPlay or wired output quality.")
                        .font(.footnote).foregroundStyle(.primary)
                }
            }
            .navigationTitle("Audio details")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private var spatialAudio: some View {
        let context = model.libraryPresentationID
        let preference = model.playback.spatialAudioPreference
        let picker = Picker("Preference", selection: Binding(
            get: { model.playback.spatialAudioPreference },
            set: { value in
                guard context == model.libraryPresentationID, preference == model.playback.spatialAudioPreference,
                      value != preference else { return }
                model.playback.setSpatialAudioPreference(value)
            }
        )) {
            ForEach(SpatialAudioPreference.allCases, id: \.self) { option in
                Text(option.title).tag(option)
            }
        }
        .accessibilityLabel("Spatial audio preference")
        .accessibilityIdentifier("audio.spatial.preference")

        return Section {
            if let source = model.playback.spatialSourceSummary {
                LabeledContent("Source format", value: source)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("audio.spatial.source")
            }
            if dynamicTypeSize >= .xxxLarge {
                picker.pickerStyle(.inline)
            } else {
                picker.pickerStyle(.menu)
            }
        } header: {
            Text("Spatial audio")
        } footer: {
            Text(preference.detail)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func level(_ value: Double?) -> String {
        guard let value, value.isFinite else { return String(localized: "Silence") }
        return "\(value.formatted(.number.precision(.fractionLength(1)))) dBFS"
    }
}
