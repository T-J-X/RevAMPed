import DesignSystem
import Observation
import RevAMPedDomain
import SwiftUI

/// A desktop listening window issuing commands to the existing single playback authority.
@MainActor
struct MacNowPlayingView: View {
    let model: MacAppModel
    @State private var windowState = MacPlayerWindowState()
    @State private var headerHeight: CGFloat = 0
    @FocusState private var presentationIsFocused: Bool
    @Environment(\.scenePhase) private var playerScenePhase

    private let availablePresentations = PrismPlayerPresentation.allCases

    var body: some View {
        @Bindable var window = windowState
        // Read the window inputs in the normal content's observation scope. Native
        // container backgrounds can outlive the builder's initial captured state.
        let atmosphere = MacPlayerAtmospherePresentation(isVisible: windowState.isVisible,
            windowIsActive: windowState.windowIsActive, hasSheet: windowState.sheet != nil || windowState.isShowingAudioOutput,
            presentation: windowState.presentation, scenePhase: playerScenePhase)
        VStack(spacing: 0) {
            GeometryReader { geometry in
                // The fixed footer has reserved its own height. Measure the actual
                // identity/actions before budgeting the single content stage.
                let wide = geometry.size.width >= 960 && geometry.size.height >= 540
                let inset: CGFloat = wide ? 24 : 16
                let stageHeight = max(1, geometry.size.height - inset * 2 - headerHeight - 12)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: wide ? 12 : 8) {
                            presentationControls
                                .frame(maxWidth: .infinity)
                            MacNowPlayingDetails(model: model, isCompact: !wide,
                                showsPlaybackState: windowState.presentation != .visualizer,
                                present: { windowState.sheet = $0 },
                                outputPresentationChanged: { windowState.isShowingAudioOutput = $0 })
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
                        stageContent(artworkLimit: max(120, stageHeight), visualizerLimit: stageHeight)
                            .frame(maxWidth: .infinity)
                    }
                    .padding(inset)
                    .frame(maxWidth: wide ? 1160 : 720)
                    .frame(maxWidth: .infinity, alignment: .top)
                }
            }
            MacNowPlayingTransportFooter(model: model)
        }
        .frame(minWidth: 640, minHeight: 560)
        .containerBackground(for: .window) {
            MacPlayerAtmosphereBackground(model: model, presentation: atmosphere)
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .background { MacVisualizerWindowActivity(isActive: $window.windowIsActive, onClose: resetPresentation) }
        .navigationTitle("Now Playing")
        .tint(Prism.playerActionTint)
        .accessibilityIdentifier("now-playing-window")
        .defaultFocus($presentationIsFocused, true)
        .onAppear { windowState.isVisible = true }
        .onDisappear {
            windowState.isVisible = false
            resetPresentation()
        }
        .onChange(of: model.visualizerPreferences.contextID) { _, _ in resetPresentation() }
        .sheet(item: $window.sheet) { destination in
            switch destination {
            case .playlist(_, let tracks):
                MacAddToPlaylistSheet(model: model, tracks: tracks)
            case .personal(let ticket):
                MacPlaylistNameSheet(
                    model: model, title: "New Personal Playlist",
                    message: "Start a playlist on this device with the current song. Add more imported songs or saved originals in Personal playlists."
                ) { name in
                    try await model.personal.saveCopy(ticket, title: name, entries: model.transport.queueEntries,
                        current: model.personalPlaylistContext, stamp: model.personalQueueStamp)
                }
            case .devicePlaylist(let id, let request):
                MacAddToPlaylistSheet(model: model, request: request)
                    .id(id)
            case .songMix(let mix):
                MacSongMixView(model: model, launch: mix.launch)
            case .queue:
                MacNowPlayingQueueSheet(model: model)
            }
        }
        .onChange(of: model.libraryPresentationID) { windowState.sheet = nil }
        .onChange(of: model.personal.epoch) {
            if case .personal = windowState.sheet { windowState.sheet = nil }
        }
        .onChange(of: model.deviceCollection.librarySessionID) { _, _ in
            windowState.sheet = nil
        }
    }

    private var presentationControls: some View {
        ViewThatFits(in: .horizontal) {
            presentationPicker.pickerStyle(.segmented)
                .fixedSize(horizontal: true, vertical: false)
            presentationPicker.pickerStyle(.menu)
        }
        .labelsHidden()
        .accessibilityLabel("Now Playing presentation")
        .focused($presentationIsFocused)
        .help("Choose artwork, a visualizer, or lyrics for the current song.")
        .accessibilityIdentifier("now-playing-presentation")
        .focusSection()
    }

    private var presentationPicker: some View {
        @Bindable var window = windowState
        return Picker("Now Playing presentation", selection: $window.presentation) {
            ForEach(availablePresentations) { option in
                Label(LocalizedStringKey(option.displayName), systemImage: option.systemImage).tag(option)
            }
        }
    }

    @ViewBuilder private func stageContent(artworkLimit: CGFloat, visualizerLimit: CGFloat) -> some View {
        switch windowState.presentation {
        case .visualizer:
            // Its native colour sheet may take key-window focus while the mode stays presented.
            MacPlayerVisualizerStage(model: model, isPresented: windowState.isVisible && windowState.sheet == nil && !windowState.isShowingAudioOutput,
                                     maximumStageHeight: visualizerLimit)
        case .lyrics:
            // A native lyrics chooser can take key-window focus while this mode remains presented.
            MacPlayerLyricsStage(model: model, isPresented: windowState.isVisible && windowState.sheet == nil && !windowState.isShowingAudioOutput)
        case .artwork:
            MacNowPlayingArtwork(model: model)
                .frame(maxWidth: min(artworkLimit, 640))
                .frame(maxWidth: .infinity)
        }
    }

    private func resetPresentation() {
        windowState.presentation = .artwork
        windowState.sheet = nil
        windowState.isShowingAudioOutput = false
    }
}

/// One window's presentation state is observed by its content and native background.
/// This holds no playback, palette, preference or persistence authority.
@MainActor @Observable
private final class MacPlayerWindowState {
    var presentation = PrismPlayerPresentation.artwork
    var sheet: MacNowPlayingSheet?
    var isShowingAudioOutput = false
    var isVisible = false
    var windowIsActive = false
}

/// Immutable inputs read by the normal window content before the native background builder.
private struct MacPlayerAtmospherePresentation {
    let isVisible: Bool
    let windowIsActive: Bool
    let hasSheet: Bool
    let presentation: PrismPlayerPresentation
    let scenePhase: ScenePhase

    var isActive: Bool { isVisible && windowIsActive && !hasSheet }
}

@MainActor
private struct MacPlayerAtmosphereBackground: View {
    let model: MacAppModel
    let presentation: MacPlayerAtmospherePresentation

    var body: some View {
        PrismPlayerAtmosphere(palette: model.selectedPalette,
                              isActive: presentation.isActive && model.transport.isActivelyPlaying,
                              colors: presentation.presentation == .visualizer ? MacVisualizerPalettePresentation(model: model).overrideColors : nil)
            .environment(\.scenePhase, presentation.scenePhase)
    }
}

private enum MacNowPlayingSheet: Identifiable {
    case playlist(UUID, [Track])
    case personal(MacPersonalCopy)
    case devicePlaylist(UUID, MacDevicePlaylistAdditionRequest)
    case songMix(MacSongMixPresentation)
    case queue

    var id: String {
        switch self {
        case .personal(let ticket): "personal-\(ticket.id)"
        case .playlist(let id, _): "playlist-\(id)"
        case .devicePlaylist(let id, _): "device-playlist-\(id)"
        case .songMix(let mix): "song-mix-\(mix.id)"
        case .queue: "queue"
        }
    }
}

private struct MacNowPlayingArtwork: View {
    let model: MacAppModel

    var body: some View {
        GeometryReader { geometry in
            let size = max(1, min(geometry.size.width, geometry.size.height))
            MacTrackArtwork(model: model, track: model.transport.currentTrack, size: size)
                .environment(\.macPlaybackPolicy, model.transport.currentPlaybackPolicy)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
        .accessibilityIdentifier("now-playing-artwork")
    }
}

@MainActor
private struct MacNowPlayingDetails: View {
    let model: MacAppModel
    let isCompact: Bool
    let showsPlaybackState: Bool
    let present: (MacNowPlayingSheet) -> Void
    let outputPresentationChanged: @MainActor (Bool) -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    if model.transport.currentTrack == nil, model.pendingSavedPlayID != nil {
                        Text(model.pendingSavedPlayTitle)
                            .font(.system(size: isCompact ? 24 : 30, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        MacNowPlayingIdentity(transport: model.transport, isDemo: model.isDemo,
                                              isCompact: isCompact, showsPlaybackState: showsPlaybackState)
                    }
                    if let track = model.transport.currentTrack { MacSongLabelLine(model: model, track: track, onPlayer: true) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let track = model.transport.currentTrack {
                    MacFavouriteButton(model: model, track: track)
                        .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large)
                        .tint(Prism.playerActionTint)
                }
            }
            GlassEffectContainer(spacing: 12) {
                // Reposition the actual buttons, preserving focus and the one Output
                // popover anchor across changes to language, size or window width.
                MacMeasuredPlayerLayout(kind: .actions) {
                    taskActions
                    utilityActions
                    MacAudioOutputMenu(model: model, presentationChanged: outputPresentationChanged)
                }
                .font(.callout.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            MacSleepTimerStatus(model: model)
        }
        .focusSection()
    }

    @ViewBuilder private var utilityActions: some View {
        Button("Open Library", systemImage: "music.note.house") { openWindow(id: "library") }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .help("Open your music library")
        Menu("More", systemImage: "ellipsis") {
            if let track = model.transport.currentTrack, let occurrence = model.transport.currentEntryID {
                let owner = MacQueueSelection(tracks: [track], policy: model.transport.currentPlaybackPolicy,
                                              presentation: model.libraryPresentationID)
                MacSongMixButton(model: model, selection: owner, occurrence: occurrence) { present(.songMix($0)) }
            }
            Menu("Sleep Timer", systemImage: "moon.zzz") { MacSleepTimerActions(model: model) }
            Divider()
            Button("Equalizer…", systemImage: "slider.vertical.3") { openWindow(id: "equalizer") }
            Button("Mini Player", systemImage: "rectangle.bottomthird.inset.filled") { openWindow(id: "mini-player") }
            Button("Visualizer Window…", systemImage: "sparkles") { openWindow(id: "visualizer") }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    @ViewBuilder private var taskActions: some View {
        if model.transport.isPersonalQueue, let occurrence = model.transport.currentEntryID {
            let revision = model.personalQueueStamp.revision
            Button("New Personal Playlist…", systemImage: "text.badge.plus") {
                let stamp = model.personalQueueStamp
                guard occurrence == model.transport.currentEntryID, stamp.revision == revision,
                      let ticket = model.personal.copy(entries: model.transport.queueEntries,
                          current: model.personalPlaylistContext, stamp: stamp, occurrence: occurrence)
                else { return }
                present(.personal(ticket))
            }
            .buttonStyle(.glass)
            .disabled(!model.personal.canCopy(current: model.personalPlaylistContext))
            .help("Create a personal playlist with this song on this device")
            .accessibilityIdentifier("now-playing-create-personal-playlist")
        } else if let track = model.transport.currentTrack {
            let usesDeviceLibrary = model.isUsingDeviceLibrary
            let presentation = model.libraryPresentationID
            let occurrence = model.transport.currentEntryID
            let request = usesDeviceLibrary ? MacDevicePlaylistAdditionRequest(model: model, tracks: [track]) : nil
            Button("Add to Playlist…", systemImage: "text.badge.plus") {
                guard model.libraryPresentationID == presentation, !model.transport.isPersonalQueue,
                      model.transport.currentEntryID == occurrence, model.transport.currentTrack?.id == track.id else { return }
                if usesDeviceLibrary {
                    guard let request, request.matches(model), model.deviceCollection.canEdit,
                          MacDevicePlaylistAdditionRequest(model: model, tracks: request.tracks) != nil else { return }
                    present(.devicePlaylist(UUID(), request))
                } else {
                    guard !model.isUsingDeviceLibrary, model.canEditLocalPlaylists,
                          !model.isEditingLocalPlaylists else { return }
                    present(.playlist(UUID(), [track]))
                }
            }
            .buttonStyle(.glass)
            .disabled(usesDeviceLibrary ? request == nil || !model.deviceCollection.canEdit
                : !model.canEditLocalPlaylists || model.isEditingLocalPlaylists)
            .accessibilityIdentifier("now-playing-add-to-playlist")
        }
        Button("Up Next", systemImage: "text.line.first.and.arrowtriangle.forward") { present(.queue) }
            .buttonStyle(.glass)
            .accessibilityIdentifier("now-playing-up-next")
    }
}

/// Stable listening controls remain visible while artwork, lyrics and details scroll.
@MainActor
private struct MacNowPlayingTransportFooter: View {
    let model: MacAppModel

    var body: some View {
        GlassEffectContainer(spacing: 16) {
            HStack(spacing: 16) {
                MacTransportControls(model: model)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                VStack(spacing: 0) {
                    if let request = model.pendingSavedPlayID {
                        MacSavedPlayProgress(model: model, request: request)
                    }
                    MacPlaybackTimeline(model: model, usesVividBackdrop: true)
                }
                .fontWeight(.medium)
                .padding(12)
                .frame(maxWidth: .infinity)
                .glassEffect(.regular, in: .rect(cornerRadius: 14))
            }
            .frame(maxWidth: 960)
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 16)
        }
        .fixedSize(horizontal: false, vertical: true)
        .focusSection()
    }
}

private struct MacNowPlayingMetadata: View {
    let transport: MacTransportModel
    let isDemo: Bool
    let isCompact: Bool
    let showsPlaybackState: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(transport.currentTrack?.title ?? "Your music, front and centre.")
                .font(.system(size: isCompact ? 24 : 30, weight: .bold, design: .default))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) { artistAndAlbum }
                VStack(alignment: .leading, spacing: 4) { artistAndAlbum }
            }
            if let error = transport.error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if transport.isPreparing && transport.playbackRequested {
                Label("Preparing playback…", systemImage: "hourglass")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
            } else if showsPlaybackState, transport.currentTrack != nil {
                Label(transport.isActivelyPlaying ? "Playing" : (transport.isPlaying ? "Waiting" : "Paused"),
                      systemImage: transport.isActivelyPlaying ? "waveform" : (transport.isPlaying ? "hourglass" : "pause.fill"))
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
            }
        }
        .fontDesign(.default)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("now-playing-metadata")
    }

    @ViewBuilder private var artistAndAlbum: some View {
        Text(transport.currentTrack?.artist ?? (isDemo ? "Sample collection · browsing only" : "Choose a song in your library"))
            .font(.callout.weight(.medium))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
        if let track = transport.currentTrack, !track.album.isEmpty {
            Text(track.album)
                .font(.callout)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Song text stays on the luminance-mapped artwork atmosphere; native glass belongs to controls.
private struct MacNowPlayingIdentity: View {
    let transport: MacTransportModel
    let isDemo: Bool
    let isCompact: Bool
    let showsPlaybackState: Bool

    var body: some View {
        MacNowPlayingMetadata(transport: transport, isDemo: isDemo, isCompact: isCompact,
                              showsPlaybackState: showsPlaybackState)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
    }
}

@MainActor
private struct MacNowPlayingQueueSheet: View {
    let model: MacAppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            MacQueueInspector(model: model)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)
        }
        .frame(minWidth: 540, idealWidth: 680, minHeight: 480, idealHeight: 640)
    }
}
