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
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("player.open")
                .accessibilityLabel("Open Now Playing, \(track.title), \(track.artist)")
                Button(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause.fill" : "play.fill") {
                    model.togglePlayback()
                }
                .labelStyle(.iconOnly)
                .font(.system(size: 20, weight: .semibold))
                .frame(width: 44, height: 44)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
    }
}

struct PlayerView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var showsQueue = false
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
                                      isActive: isVisible && !hasUtilitySheet
                                          && coveredPresentation == nil,
                                      colors: atmosphereColors)
            }
            .safeAreaInset(edge: .top, spacing: 0) { StudyModeBanner(model: model) }
            .navigationTitle("Now Playing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Close", systemImage: "chevron.down") { dismiss() } } }
            .sheet(isPresented: $showsQueue) { QueueView(model: model) }
            .sheet(isPresented: $showsQuality) { AudioDetailsView(model: model) }
            .sheet(isPresented: $showsEqualizer) { EqualizerView(model: model) }
            .sheet(isPresented: $showsVisualizer) { VisualizerView(model: model) }
        }
        .tint(Prism.azure)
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
            PlayerTrackHeading(model: model, track: track)
            PlayerTimeline(model: model)
            TransportControls(model: model)
            TrackFavouriteControl(model: model, track: track,
                                  context: favouritesArePresented ? model.favouritesContext : nil)
                .id(model.playback.currentEntryID)
                .id(favouritesArePresented)
                .disabled(!favouritesArePresented)
                .frame(maxWidth: .infinity, alignment: .leading)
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
    let model: AppModel
    let track: Track

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text(track.title).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                Text(track.artist).font(.subheadline).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(track.album).font(.footnote).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            TrackActions(model: model, track: track, isDownloaded: model.offlineTracks.contains { $0.id == track.id })
        }
    }
}

@MainActor
private struct PlayerTimeline: View {
    private struct ScrubContext: Hashable {
        let libraryPresentationID: UUID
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
        return ScrubContext(libraryPresentationID: model.libraryPresentationID, entryID: entryID)
    }

    var body: some View {
        let context = playbackContext
        let isCurrentScrub = isScrubbing && scrubContext != nil && scrubContext == context
        VStack(spacing: 6) {
            Slider(
                value: Binding(
                    get: {
                        let isCurrentScrub = isScrubbing && scrubContext != nil
                            && scrubContext == context && context == playbackContext
                        return isCurrentScrub ? scrubPosition : min(model.elapsed, max(model.duration, 1))
                    },
                    set: { position in
                        guard isVisible, let context, context == playbackContext else { return }
                        if isScrubbing {
                            guard scrubContext == context else { return }
                            scrubPosition = position
                        } else {
                            // Adjustable input can change the value without editing callbacks.
                            model.seek(to: position)
                        }
                    }
                ),
                in: 0...max(model.duration, 1),
                onEditingChanged: { editing in
                    guard isVisible, let context, context == playbackContext else { return }
                    if editing {
                        guard !isScrubbing else { return }
                        scrubContext = context
                        scrubPosition = model.elapsed
                        isScrubbing = true
                    } else {
                        guard isScrubbing, scrubContext == context else { return }
                        let position = scrubPosition
                        resetScrub()
                        model.seek(to: position)
                    }
                }
            )
            .id(context)
            .disabled(model.duration <= 0)
            .accessibilityLabel("Playback position")
            .accessibilityValue(Duration.seconds(isCurrentScrub ? scrubPosition : model.elapsed).formatted(.time(pattern: .minuteSecond)))
            HStack {
                Text(Duration.seconds(isCurrentScrub ? scrubPosition : model.elapsed).formatted(.time(pattern: .minuteSecond)))
                Spacer()
                if !dynamicTypeSize.isAccessibilitySize {
                    Text(model.playbackStatus)
                    Spacer()
                }
                Text(Duration.seconds(max(0, model.duration)).formatted(.time(pattern: .minuteSecond)))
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
        .onDisappear {
            isVisible = false
            resetScrub()
        }
    }

    private func resetScrub() {
        scrubContext = nil
        scrubPosition = model.elapsed
        isScrubbing = false
    }
}

private struct TransportControls: View {
    let model: AppModel
    @ScaledMetric(relativeTo: .title2) private var skipSymbolSize = 22.0
    @ScaledMetric(relativeTo: .largeTitle) private var playSymbolSize = 28.0

    var body: some View {
        GlassEffectContainer(spacing: 24) {
            HStack(spacing: 32) {
                Button("Previous track", systemImage: "backward.fill") { Task { await model.previous() } }
                    .font(.system(size: min(skipSymbolSize, 32), weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(minWidth: 48, minHeight: 48)
                    .contentShape(.rect)
                Button(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause.fill" : "play.fill") {
                    model.togglePlayback()
                }
                .font(.system(size: min(playSymbolSize, 40), weight: .semibold))
                .frame(minWidth: 76, minHeight: 64)
                .contentShape(.rect)
                .buttonStyle(.glassProminent)
                Button("Next track", systemImage: "forward.fill") { Task { await model.next() } }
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
    let model: AppModel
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
                        model.playback.setShuffled(value)
                    }))
                    .disabled(!model.canUseSelectedLibrary)
                    Picker("Repeat", selection: Binding(get: { model.playback.repeatMode }, set: { value in
                        guard canAct(context: context, mount: mount) else { return }
                        model.playback.repeatMode = value
                    })) {
                        Text("Off").tag(RepeatMode.off)
                        Text("One track").tag(RepeatMode.one)
                        Text("Queue").tag(RepeatMode.all)
                    }
                    .disabled(!model.canUseSelectedLibrary)
                    Button("Undo queue edit", systemImage: "arrow.uturn.backward") { undoQueue(context: context, mount: mount) }
                        .disabled(!model.canUseSelectedLibrary || !model.playback.canUndoQueue)
                    if usesDeviceQueueSave {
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
                if usesDeviceQueueSave {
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
                            ContentUnavailableView("Your queue is empty", systemImage: "text.line.first.and.arrowtriangle.forward", description: Text("Choose music in Library and add it to Up Next. Adding music does not start playback."))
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
                    ForEach(model.queue) { entry in
                        QueueEntryRow(model: model, entry: entry,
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
            .onChange(of: context) { _, _ in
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
            defer { actions[id] = nil }
            guard !Task.isCancelled, actions[id] != nil, canAct(context: context, mount: mount) else { return }
            await operation()
        }
    }

    private func undoQueue(context: ActionContext, mount: UUID?) {
        guard canAct(context: context, mount: mount), model.playback.canUndoQueue else { return }
        let entries = model.queue
        let currentID = model.playback.currentEntryID
        let shuffled = model.playback.isShuffled
        perform(context: context, mount: mount) {
            guard model.queue == entries, model.playback.currentEntryID == currentID,
                  model.playback.isShuffled == shuffled, model.playback.canUndoQueue else {
                actionError = String(localized: "The queue changed before Undo was applied. Review the current queue and try again.")
                return
            }
            await model.playback.undoQueue()
        }
    }

    private func currentEntry(_ entry: QueueEntry) -> QueueEntry? {
        model.queue.first { $0.id == entry.id && $0.track.id == entry.track.id }
    }

    private func selectEntry(_ entry: QueueEntry, context: ActionContext, mount: UUID?) {
        guard canAct(context: context, mount: mount), let current = currentEntry(entry) else { return }
        guard model.canPlay(current.track) else {
            actionError = String(localized: "This queued recording is unavailable. Open Library to recover your music; your queue is unchanged.")
            return
        }
        perform(context: context, mount: mount) {
            guard let current = currentEntry(entry), model.canPlay(current.track) else {
                actionError = String(localized: "This queued recording is no longer available. Your queue is unchanged.")
                return
            }
            await model.selectQueueEntry(current.id)
        }
    }

    private func removeEntry(_ entry: QueueEntry, context: ActionContext, mount: UUID?) {
        guard canAct(context: context, mount: mount), currentEntry(entry) != nil else { return }
        perform(context: context, mount: mount) {
            guard let current = currentEntry(entry) else { return }
            await model.playback.remove(current.id)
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
        model.playback.move(entry.id, before: destination)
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
        model.requestedDestination = "library"
        dismiss()
    }

    private struct ActionContext: Equatable {
        let presentationID: UUID
        let deviceLibraryID: DeviceLibraryID?
        let accountID: String?
        let collectionSessionID: UUID
        let deviceSessionID: UUID

        @MainActor init(model: AppModel) {
            presentationID = model.libraryPresentationID
            deviceLibraryID = model.deviceLibraryID
            accountID = model.accountID
            collectionSessionID = model.collection.accountSessionID
            deviceSessionID = model.deviceCollection.librarySessionID
        }
    }
}

private struct QueueEntryRow: View {
    let model: AppModel
    let entry: QueueEntry
    let select: () -> Void
    let remove: () -> Void
    let moveEarlier: () -> Void
    let moveLater: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button {
                select()
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(entry.track.title).font(.headline).foregroundStyle(.primary)
                        Text(entry.track.artist).foregroundStyle(.primary)
                    }
                    Spacer(minLength: 0)
                    if entry.id == model.playback.currentEntryID {
                        Image(systemName: "speaker.wave.2.fill")
                            .accessibilityLabel("Current track")
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play \(entry.track.title), \(entry.track.artist)")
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
            .accessibilityLabel("Queue actions for \(entry.track.title)")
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
        let request = Request(context: context, mountID: mountID, wasActiveScene: scenePhase == .active, occurrence: occurrence)
        let timerActive = model.playback.isSleepTimerActive
        let timerDescription = model.playback.sleepTimerDescription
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
            .accessibilityValue(Text(timerActive ? (timerDescription ?? String(localized: "Timer active")) : String(localized: "Off")))
            .accessibilityHint(timerActive ? "Choose a new stop or cancel the current timer." : "Choose a duration or a stop at the current track or album boundary.")
            .accessibilityIdentifier("player.sleepTimer.menu")
            if timerActive {
                TimerStatus(description: timerDescription)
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

    private func hasSurface(_ request: Request) -> Bool {
        guard isMounted, request.wasActiveScene, scenePhase == .active,
              let expectedMount = request.mountID, expectedMount == mountID else { return false }
        return request.context == SourceContext(model: model)
    }

    private func hasCurrentOccurrence(_ request: Request) -> Bool {
        guard let occurrence = request.occurrence, model.playback.currentEntryID == occurrence.id,
              let entry = model.queue.first(where: { $0.id == occurrence.id && $0.track.id == occurrence.mediaID }) else { return false }
        return model.canUseSelectedLibrary && model.canPlay(entry.track)
    }

    private func apply(_ choice: Choice, request: Request) {
        guard hasSurface(request) else { return }
        actionError = nil
        switch choice {
        case .cancel:
            guard model.playback.isSleepTimerActive else { return }
            model.playback.setSleepTimer()
        case .duration(let seconds):
            guard request.context.source != nil, model.canUseSelectedLibrary else { return }
            model.playback.setSleepTimer(seconds: seconds)
        case .endOfTrack, .endOfAlbum:
            guard request.context.source != nil, hasCurrentOccurrence(request) else {
                actionError = String(localized: "The current recording is no longer available. Choose an available track before setting a boundary stop.")
                return
            }
            model.playback.setSleepTimer(endOfTrack: choice == .endOfTrack, endOfAlbum: choice == .endOfAlbum)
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
    }

    private struct TimerStatus: View {
        let description: String?

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text("Sleep timer active").font(.footnote.weight(.semibold))
                if let description { Text(description).font(.footnote) }
            }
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

    var body: some View {
        NavigationStack {
            Form {
                if let track = model.currentTrack, let quality = model.sourceQuality(for: track) {
                    Section {
                        LabeledContent("Codec", value: quality.codec?.uppercased() ?? "Unknown")
                        LabeledContent("Container", value: quality.container?.uppercased() ?? "Unknown")
                        LabeledContent("Sample rate", value: quality.sampleRate.map { "\(($0 / 1_000).formatted()) kHz" } ?? "Unknown")
                        LabeledContent("Bit depth", value: quality.bitDepth.map { "\($0) bit" } ?? "Unknown")
                        LabeledContent("Bitrate", value: quality.bitrateKbps.map { "\($0) kbps" } ?? "Unknown")
                    } header: {
                        if model.isUsingDeviceLibrary {
                            Text("Source · inspected on this device")
                        } else {
                            Text("Source · reported by Plex")
                        }
                    }
                } else {
                    Section("Source") { Text("Source format details are unavailable.") }
                }
                Section("Delivery") { Text(model.deliveryDescription) }
                Section("Decode and processing") {
                    Text(model.playback.processingDescription)
                    if let status = model.playback.equalizerStatus, let rate = status.sampleRate {
                        LabeledContent("Observed PCM rate", value: "\((rate / 1_000).formatted()) kHz")
                        LabeledContent("PCM channels", value: status.channelCount.formatted())
                    }
                }
                Section("Output") {
                    Text(model.playback.outputDescription)
                    Text("Source format does not establish Bluetooth, AirPlay or wired output quality.")
                        .font(.footnote).foregroundStyle(.primary)
                }
            }
            .navigationTitle("Audio details")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
