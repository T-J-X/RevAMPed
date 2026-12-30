import DesignSystem
import PlaybackKit
import RevAMPedDomain
import SwiftUI

/// Each window captures the check it displays. The active song's transport
/// and keyboard shortcuts stay available while the Store verifies a new one.
@MainActor
struct MacSavedPlayProgress: View {
    let model: MacAppModel
    let request: UUID
    @State private var visibleRequest: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if visibleRequest == request {
                HStack(spacing: 10) {
                    if reduceMotion {
                        Image(systemName: "hourglass").accessibilityHidden(true)
                    } else {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                    }
                    Text("Checking saved music…")
                        .font(.callout.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("saved-play-status")
                    Spacer(minLength: 4)
                    Button("Cancel") { model.cancelSavedPlayCheck(request) }
                        .fixedSize()
                        .help("Cancel saved music check (⌥⌘.)")
                        .accessibilityLabel("Cancel saved music check")
                        .accessibilityHint("Keeps your queue and current playback unchanged.")
                        .accessibilityIdentifier("cancel-saved-play-check")
                }
                .frame(maxWidth: 460)
                .padding(.bottom, 8)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("saved-play-check")
            }
        }
        .task(id: request) {
            // Fast checks should not move the controls under the pointer.
            do { try await Task.sleep(for: .milliseconds(180)) }
            catch { return }
            guard !Task.isCancelled, model.pendingSavedPlayID == request else { return }
            visibleRequest = request
        }
    }
}

@MainActor
struct MacPlayerBar: View {
    let model: MacAppModel

    var body: some View {
        VStack(spacing: 0) {
            if let request = model.pendingSavedPlayID {
                MacSavedPlayProgress(model: model, request: request)
            }
            ViewThatFits(in: .horizontal) {
                MacWidePlayerBarContent(model: model)
                MacCompactPlayerBarContent(model: model)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Player")
    }
}

@MainActor
private struct MacWidePlayerBarContent: View {
    let model: MacAppModel

    var body: some View {
        HStack(spacing: 20) {
            MacCurrentTrack(model: model, artworkSize: 48)
                .frame(minWidth: 160, maxWidth: 270, alignment: .leading)

            VStack(spacing: 2) {
                MacTransportControls(model: model)
                MacPlaybackTimeline(model: model)
            }
            .frame(minWidth: 210, maxWidth: .infinity)

            MacPlayerUtilityActions(model: model)
        }
    }
}

@MainActor
private struct MacCompactPlayerBarContent: View {
    let model: MacAppModel

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                MacCurrentTrack(model: model, artworkSize: 32)
                    .frame(minWidth: 100, maxWidth: .infinity, alignment: .leading)
                MacTransportControls(model: model)
                    .fixedSize()
                MacPlayerUtilityActions(model: model)
            }
            MacPlaybackTimeline(model: model)
        }
        .frame(maxWidth: .infinity)
    }
}

@MainActor
struct MacMiniPlayer: View {
    let model: MacAppModel
    @AppStorage("mac.mini-player.show-up-next") private var showsUpNext = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playlistSelection: MacPlayerPlaylistSelection?
    @State private var playlistError: String?

    var body: some View {
        let playlistContext = MacPlayerPlaylistContext(model: model)
        VStack(spacing: 0) {
            MacMiniTrackSummary(model: model, playlistContext: playlistContext, addToPlaylist: presentPlaylist)
            .padding(18)

            VStack(spacing: 8) {
                HStack {
                    MacSleepTimerMenu(model: model)
                    Spacer(minLength: 10)
                    MacTransportControls(model: model)
                    Spacer(minLength: 10)
                    MacAudioOutputMenu(model: model)
                        .menuIndicator(.hidden)
                    MacAudioDetailsButton(model: model)
                }
                VStack(spacing: 0) {
                    if let request = model.pendingSavedPlayID {
                        MacSavedPlayProgress(model: model, request: request)
                    }
                    MacPlaybackTimeline(model: model)
                }
                MacSleepTimerStatus(model: model)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
            .padding(.horizontal, 12)

            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) {
                    showsUpNext.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "text.line.first.and.arrowtriangle.forward")
                    Text("Up Next")
                        .fontWeight(.semibold)
                    Spacer()
                    MacUpcomingCount(transport: model.transport)
                    Image(systemName: showsUpNext ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                }
                .font(.system(size: 11))
                .padding(.horizontal, 18)
                .frame(height: 38)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showsUpNext ? "Hide Up Next" : "Show Up Next")
            .accessibilityIdentifier("mini-player-toggle-up-next")

            if showsUpNext {
                MacMiniUpcomingPreview(model: model, playlistContext: playlistContext, addToPlaylist: presentPlaylist)
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
                .transition(.identity)
            }
        }
        .frame(minWidth: 340, idealWidth: 410, maxWidth: 560)
        .background {
            MacReactiveMiniBackdrop(model: model)
                .id(model.libraryPresentationID)
        }
        .sheet(item: $playlistSelection) { selection in
            MacPlayerPlaylistSheet(model: model, selection: selection)
        }
        .alert("Playlist Action Unavailable", isPresented: Binding(get: { playlistError != nil }, set: { if !$0 { playlistError = nil } })) {
            Button("OK", role: .cancel) { playlistError = nil }
        } message: { Text(playlistError ?? "") }
        .onChange(of: playlistContext) { _, _ in playlistSelection = nil; playlistError = nil }
        .accessibilityIdentifier("mini-player")
    }

    private func presentPlaylist(_ action: MacPlayerPlaylistAction) {
        switch MacPlayerPlaylistAdmission.selection(model: model, action: action) {
        case .success(let selection): playlistSelection = selection; playlistError = nil
        case .failure(let issue): playlistError = issue.message
        }
    }
}

private struct MacPlayerPlaylistSelection: Identifiable {
    enum Purpose {
        case plex([Track])
        case device(MacDevicePlaylistAdditionRequest, MacDevicePlaylistAdditionPurpose, String)
    }
    let id = UUID()
    let context: MacPlayerPlaylistContext
    let purpose: Purpose
}

private struct MacPlayerPlaylistSheet: View {
    let model: MacAppModel
    let selection: MacPlayerPlaylistSelection
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if selection.context.matches(model) {
                switch selection.purpose {
                case .plex(let tracks): MacAddToPlaylistSheet(model: model, tracks: tracks)
                case .device(let request, let purpose, let title):
                    MacAddToPlaylistSheet(model: model, request: request, purpose: purpose, suggestedTitle: title)
                }
            } else {
                ContentUnavailableView("Playlist Selection Expired", systemImage: "music.note.list",
                                       description: Text("Choose songs from the current library again. Your queue is unchanged."))
            }
        }
        .task { if !selection.context.matches(model) { dismiss() } }
    }
}

/// Displayed source lifetime. A later callback cannot borrow a freshly restored library session.
struct MacPlayerPlaylistContext: Hashable, Sendable {
    let presentationID: UUID
    let revision: UUID
    let deviceLibraryID: DeviceLibraryID?
    let deviceSessionID: UUID?

    @MainActor func matches(_ model: MacAppModel) -> Bool { self == Self(model: model) }
}

extension MacPlayerPlaylistContext {
    @MainActor init(model: MacAppModel) {
        self.init(presentationID: model.libraryPresentationID, revision: model.personalQueueStamp.revision,
                  deviceLibraryID: model.deviceLibraryID,
                  deviceSessionID: model.isUsingDeviceLibrary ? model.deviceCollection.librarySessionID : nil)
    }
}

/// Occurrences captured when an Add action is displayed, independent of recording identity.
struct MacPlayerPlaylistAction: Sendable {
    let context: MacPlayerPlaylistContext
    let entries: [QueueEntry]

    func currentEntries(in queue: [QueueEntry]) -> [QueueEntry]? {
        let ids = Set(entries.map(\.id))
        guard ids.count == entries.count, let current = MacDevicePlaylistSelection.completeSelection(queue, ids: ids) else { return nil }
        let originalTracks = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0.track.id) })
        guard current.allSatisfy({ originalTracks[$0.id] == $0.track.id }) else { return nil }
        return current
    }
}

private enum MacPlayerPlaylistIssue: Error {
    case sourceChanged, selectionChanged, unavailable
    var message: String {
        switch self {
        case .sourceChanged: String(localized: "This action belongs to a previous library session. Choose songs from the current library again; your queue is unchanged.")
        case .selectionChanged: String(localized: "The chosen queue occurrences or their library records changed. No songs were added; your queue and selection are unchanged.")
        case .unavailable: String(localized: "Playlist editing is currently unavailable. Your queue and selection are unchanged.")
        }
    }
}

@MainActor
private enum MacPlayerPlaylistAdmission {
    static func canAdd(model: MacAppModel, action: MacPlayerPlaylistAction?) -> Bool {
        guard let action, let current = action.currentEntries(in: model.transport.queueEntries) else { return false }
        return canPresent(model: model, context: action.context, tracks: current.map(\.track))
    }

    static func canSave(model: MacAppModel, context: MacPlayerPlaylistContext) -> Bool {
        if model.transport.isPersonalQueue {
            return context.matches(model) && !model.transport.queueEntries.isEmpty && model.personal.canCopy(current: model.personalPlaylistContext)
        }
        return canPresent(model: model, context: context, tracks: model.transport.queueEntries.map(\.track))
    }

    static func selection(model: MacAppModel, action: MacPlayerPlaylistAction) -> Result<MacPlayerPlaylistSelection, MacPlayerPlaylistIssue> {
        guard action.context.matches(model) else { return .failure(.sourceChanged) }
        guard let current = action.currentEntries(in: model.transport.queueEntries) else { return .failure(.selectionChanged) }
        return selection(model: model, context: action.context, tracks: current.map(\.track), purpose: .add, title: "")
    }

    static func saveSelection(model: MacAppModel, context: MacPlayerPlaylistContext) -> Result<MacPlayerPlaylistSelection, MacPlayerPlaylistIssue> {
        selection(model: model, context: context, tracks: model.transport.queueEntries.map(\.track),
                  purpose: .saveQueue, title: String(localized: "Listening Session"))
    }

    private static func canPresent(model: MacAppModel, context: MacPlayerPlaylistContext, tracks: [Track]) -> Bool {
        guard context.matches(model), !tracks.isEmpty, !model.transport.isPersonalQueue else { return false }
        if model.isUsingDeviceLibrary {
            return model.deviceCollection.canEdit && MacDevicePlaylistAdditionRequest(model: model, tracks: tracks) != nil
        }
        return model.canEditLocalPlaylists && !model.isEditingLocalPlaylists
    }

    private static func selection(model: MacAppModel, context: MacPlayerPlaylistContext, tracks: [Track],
                                  purpose: MacDevicePlaylistAdditionPurpose, title: String) -> Result<MacPlayerPlaylistSelection, MacPlayerPlaylistIssue> {
        guard context.matches(model) else { return .failure(.sourceChanged) }
        guard !tracks.isEmpty, !model.transport.isPersonalQueue else { return .failure(.selectionChanged) }
        if model.isUsingDeviceLibrary {
            guard model.deviceCollection.canEdit else { return .failure(.unavailable) }
            guard let request = MacDevicePlaylistAdditionRequest(model: model, tracks: tracks) else { return .failure(.selectionChanged) }
            return .success(.init(context: context, purpose: .device(request, purpose, title)))
        }
        guard model.canEditLocalPlaylists && !model.isEditingLocalPlaylists else { return .failure(.unavailable) }
        return .success(.init(context: context, purpose: .plex(tracks)))
    }
}

@MainActor
private struct MacMiniTrackSummary: View {
    let model: MacAppModel
    let playlistContext: MacPlayerPlaylistContext
    let addToPlaylist: (MacPlayerPlaylistAction) -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let transport = model.transport
        let displayedTrack = transport.currentTrack
        let pending = displayedTrack == nil && model.pendingSavedPlayID != nil
        let displayedEntry = transport.queueEntries.first { $0.id == transport.currentEntryID && $0.track.id == displayedTrack?.id }
        let playlistAction = displayedEntry.map { MacPlayerPlaylistAction(context: playlistContext, entries: [$0]) }
        HStack(alignment: .top, spacing: 15) {
            MacTrackArtwork(model: model, track: transport.currentTrack, size: 92)
                .environment(\.macPlaybackPolicy, model.transport.currentPlaybackPolicy)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(pending ? "SAVED MUSIC" : (displayedTrack == nil ? "READY TO LISTEN" : "NOW PLAYING"))
                        .font(.system(size: 9, weight: .semibold))
                        .tracking(1.3)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Menu {
                        if displayedTrack != nil {
                            Button("Add to Playlist…", systemImage: "text.badge.plus") { if let playlistAction { addToPlaylist(playlistAction) } }
                                .disabled(!MacPlayerPlaylistAdmission.canAdd(model: model, action: playlistAction))
                            Divider()
                        }
                        Button("Equalizer…", systemImage: "slider.vertical.3") { openWindow(id: "equalizer") }
                        Button("Now Playing", systemImage: "play.rectangle") { openWindow(id: "now-playing") }
                            .accessibilityIdentifier("mini-player-open-now-playing")
                        Button("Visualizer…", systemImage: "sparkles") { openWindow(id: "visualizer") }
                            .accessibilityIdentifier("mini-player-open-visualizer")
                        Button("Open Library", systemImage: "music.note.house") { openWindow(id: "library") }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuIndicator(.hidden)
                    .menuStyle(.borderlessButton)
                    .frame(width: 22)
                    .accessibilityLabel("Mini player actions")
                    .accessibilityIdentifier("mini-player-actions")
                }
                Text(displayedTrack?.title ?? (pending ? model.pendingSavedPlayTitle : "Your music, close by."))
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .lineLimit(2)
                    .help(displayedTrack?.title ?? (pending ? "Checking saved music…" : "Choose music in your library"))
                if !pending {
                    Text(displayedTrack?.artist ?? (model.isDemo ? "Sample collection · browsing only" : "Choose a song in your library"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let error = transport.error {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                        .help(error)
                } else if transport.currentTrack != nil {
                    MacPlaybackStatusLabel(transport: transport)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

@MainActor
private struct MacPlaybackStatusLabel: View {
    let transport: MacTransportModel

    var body: some View {
        Label(
            transport.isPreparing && transport.playbackRequested ? "Preparing" : (transport.isActivelyPlaying ? "Playing" : (transport.isPlaying ? "Waiting" : "Paused")),
            systemImage: transport.isActivelyPlaying ? "waveform" : (transport.playbackRequested ? "hourglass" : "pause.fill")
        )
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(transport.isActivelyPlaying ? Color.accentColor : Color.secondary)
    }
}

@MainActor
private struct MacUpcomingCount: View {
    let transport: MacTransportModel

    var body: some View {
        let count = MacQueueSections(entries: transport.queueEntries, currentID: transport.currentEntryID).upcoming.count
        Text("\(count) songs")
            .foregroundStyle(.secondary)
            .monospacedDigit()
    }
}

@MainActor
private struct MacMiniUpcomingPreview: View {
    let model: MacAppModel
    let playlistContext: MacPlayerPlaylistContext
    let addToPlaylist: (MacPlayerPlaylistAction) -> Void

    var body: some View {
        let sections = MacQueueSections(entries: model.transport.queueEntries, currentID: model.transport.currentEntryID)
        if let next = sections.upcoming.first {
            let action = MacPlayerPlaylistAction(context: playlistContext, entries: [next])
            let position = MacQueuePositions(model.transport.queueEntries)[next.id]
            HStack(spacing: 10) {
                MacTrackArtwork(model: model, track: next.track, size: 42, personalReference: next.listeningReference)
                    .environment(\.macPlaybackPolicy, next.playbackPolicy)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(next.track.title)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Text(next.track.artist)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 5)
                Button {
                    model.selectQueueEntry(next.id)
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 12))
                        .frame(width: 28, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(model.isDemo)
                .accessibilityLabel("Play \(next.track.title) now")
                .macQueuePosition(position, policy: next.playbackPolicy)
                .help("Play this queued song now")
                Menu {
                    Button("Add to Playlist…", systemImage: "text.badge.plus") { addToPlaylist(action) }
                        .disabled(!MacPlayerPlaylistAdmission.canAdd(model: model, action: action))
                    Button("Remove from Queue", systemImage: "minus.circle") { model.removeQueueEntries([next.id]) }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuIndicator(.hidden)
                .menuStyle(.borderlessButton)
                .frame(width: 20)
                .accessibilityLabel("Next song actions")
                .macQueuePosition(position, policy: next.playbackPolicy)
            }
            .accessibilityIdentifier("mini-player-next-song")
        } else {
            Text(model.transport.isPersonalQueue
                 ? LocalizedStringResource("Play a song or playlist to start a new queue.")
                 : LocalizedStringResource("Use Play Next or Add to Queue to line up another song."))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

@MainActor
private struct MacSleepTimerMenu: View {
    let model: MacAppModel

    var body: some View {
        Menu {
            MacSleepTimerActions(model: model)
        } label: {
            Image(systemName: model.transport.isSleepTimerActive ? "moon.zzz.fill" : "moon.zzz")
                .foregroundStyle(model.transport.isSleepTimerActive ? Color.accentColor : Color.primary)
                .frame(width: 30, height: 30)
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(model.transport.sleepTimerDescription ?? "Sleep timer")
        .accessibilityLabel("Sleep timer")
        .accessibilityValue(model.transport.sleepTimerDescription ?? "Off")
        .accessibilityIdentifier("sleep-timer")
    }
}

/// Use the controller’s monotonic deadline. No second clock is started in a window.
@MainActor
struct MacSleepTimerStatus: View {
    let model: MacAppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let expected = model.sleepTimerAdmission
        if model.transport.sleepTimer.isActive {
            HStack(spacing: 8) {
                if model.transport.sleepTimer.mode == .duration, scenePhase == .active {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        timerLabel.monospacedDigit()
                    }
                } else {
                    timerLabel
                }
                Button("Cancel Sleep Timer", systemImage: "xmark.circle") {
                    model.setSleepTimer(expected: expected)
                }
                .buttonStyle(.plain)
                .labelStyle(.iconOnly)
                .help("Cancel sleep timer")
                .accessibilityIdentifier("sleep-timer-cancel")
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(.primary)
            .accessibilityElement(children: .contain)
        }
    }

    @ViewBuilder private var timerLabel: some View {
        if let description = model.transport.sleepTimerDescription {
            Label(description, systemImage: "moon.zzz.fill")
                .lineLimit(1)
                .help(description)
                .accessibilityLabel("Sleep timer")
                .accessibilityValue(description)
                .accessibilityIdentifier("sleep-timer-status")
        }
    }
}

@MainActor
struct MacSleepTimerActions: View {
    let model: MacAppModel

    var body: some View {
        let expected = model.sleepTimerAdmission
        if let description = model.transport.sleepTimerDescription {
            Text(description)
            Button("Cancel Sleep Timer", systemImage: "xmark.circle") {
                model.setSleepTimer(expected: expected)
            }
            Divider()
        }
        Group {
            Button("15 Minutes") { model.setSleepTimer(minutes: 15, expected: expected) }
            Button("30 Minutes") { model.setSleepTimer(minutes: 30, expected: expected) }
            Button("1 Hour") { model.setSleepTimer(minutes: 60, expected: expected) }
            Divider()
            Button("At End of Track") { model.setSleepTimer(endOfTrack: true, expected: expected) }
            Button("At End of Album") { model.setSleepTimer(endOfAlbum: true, expected: expected) }
                .disabled(model.transport.currentTrack?.albumID == nil)
        }
        .disabled(model.transport.currentTrack == nil || !model.canUseSelectedLibrary)
    }
}

@MainActor
private struct MacCurrentTrack: View {
    let model: MacAppModel
    let artworkSize: CGFloat

    var body: some View {
        let transport = model.transport
        let pending = transport.currentTrack == nil && model.pendingSavedPlayID != nil
        HStack(spacing: 11) {
            MacTrackArtwork(model: model, track: transport.currentTrack, size: artworkSize)
                .environment(\.macPlaybackPolicy, model.transport.currentPlaybackPolicy)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(transport.currentTrack?.title ?? (pending ? model.pendingSavedPlayTitle : "Ready when you are"))
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .help(transport.currentTrack?.title ?? (pending ? "Checking saved music…" : "Choose music from your library"))

                if !pending {
                    Text(transport.currentTrack?.artist ?? (model.isDemo ? "Sample collection · browsing only" : "Choose music from your library"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let error = transport.error {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .help(error)
                } else if transport.isPreparing && transport.playbackRequested {
                    Text("Preparing playback…")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

@MainActor
struct MacTransportControls: View {
    let model: MacAppModel

    private var isAvailable: Bool {
        !model.isDemo && model.transport.currentTrack != nil
    }

    private var showsPause: Bool { model.transport.playbackRequested }

    private var hasNext: Bool {
        let transport = model.transport
        guard let index = transport.queueEntries.firstIndex(where: { $0.id == transport.currentEntryID }) else {
            return false
        }
        return transport.queueEntries.indices.contains(index + 1)
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: model.previous) {
                Image(systemName: "backward.end.fill")
                    .font(.system(size: 13))
                    .frame(width: 30, height: 30)
                    .contentShape(.rect)
            }
            .disabled(!isAvailable || model.transport.isPreparing)
            .accessibilityLabel("Previous track")
            .accessibilityIdentifier("player-previous")
            .help("Previous track (⌥⌘B)")

            Button(action: model.togglePlayback) {
                Image(systemName: showsPause ? "pause.fill" : "play.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 36, height: 32)
                    .background {
                        Capsule().fill(Color.accentColor.opacity(0.15))
                    }
                    .contentShape(.capsule)
            }
            .disabled(!isAvailable)
            .accessibilityLabel(showsPause ? "Pause" : "Play")
            .accessibilityIdentifier("player-play-pause")
            .help(showsPause ? "Pause (⌥⌘P)" : "Play (⌥⌘P)")

            Button(action: model.next) {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 13))
                    .frame(width: 30, height: 30)
                    .contentShape(.rect)
            }
            .disabled(!isAvailable || model.transport.isPreparing || !hasNext)
            .accessibilityLabel("Next track")
            .accessibilityIdentifier("player-next")
            .help("Next track (⌥⌘N)")
        }
        .buttonStyle(.plain)
    }
}

/// Only this small view observes the playback clock.
/// Keep native controls in place while reallocating rows. SwiftUI mirrors the
/// placement in right-to-left interfaces. Only measured sizes cross the boundary.
struct MacMeasuredPlayerLayout: Layout {
    enum Kind { case actions, timeline }
    let kind: Kind

    private func plan(width: CGFloat?, subviews: Subviews) -> MacPlayerLayoutPlan {
        let sizes = subviews.map { view in
            let ideal = view.sizeThatFits(.unspecified)
            if kind == .actions, let width, width.isFinite, width > 0, ideal.width > width {
                return view.sizeThatFits(.init(width: width, height: nil))
            }
            return ideal
        }
        switch kind {
        case .actions: return .actions(width: width, controls: sizes)
        case .timeline: return .timeline(width: width, controls: sizes)
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        plan(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = plan(width: bounds.width, subviews: subviews).frames
        for (view, frame) in zip(subviews, frames) {
            view.place(at: .init(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: .init(frame.size))
        }
    }
}

@MainActor
struct MacPlaybackTimeline: View {
    let model: MacAppModel
    var usesVividBackdrop = false
    @State private var scrub = MacPlaybackScrub()

    private var timeline: PlayerScrubRange { .init(duration: model.transport.duration) }
    private var canSeek: Bool { !model.isDemo && model.transport.canSeek && timeline.isAvailable }

    private func position(in timeline: PlayerScrubRange) -> Double {
        scrub.display(current: model.transport.scrubContext, live: model.transport.position, duration: timeline.duration)
    }

    var body: some View {
        let timeline = self.timeline
        let context = model.transport.scrubContext
        let elapsed = timeline.timeLabel(position(in: timeline), clock: MacTime.string)
        let total = timeline.timeLabel(timeline.duration, clock: MacTime.string)
        let spokenTime = timeline.isAvailable ? Text("\(elapsed) of \(total)") : Text("Duration unavailable")
        MacMeasuredPlayerLayout(kind: .timeline) {
            Text(elapsed)
                .fixedSize()
                .accessibilityHidden(true)

            Slider(
                value: Binding(
                    get: { position(in: timeline) },
                    set: { value in
                        guard canSeek, timeline == self.timeline, let target = timeline.seekTarget(value) else { return }
                        if let position = scrub.update(target, from: context, current: model.transport.scrubContext,
                                                       duration: timeline.duration) {
                            model.seek(to: position)
                        }
                    }
                ),
                in: timeline.bounds,
                onEditingChanged: { editing in editingChanged(editing, from: context) }
            )
            .id(context)
            .controlSize(.small)
            .disabled(!canSeek)
            .accessibilityLabel("Playback position")
            .accessibilityIdentifier("player-position")
            .accessibilityValue(spokenTime)

            Text(total)
                .fixedSize()
                .accessibilityHidden(true)
        }
        .font(.callout.monospacedDigit())
        .foregroundStyle(usesVividBackdrop ? Color.primary : Color.secondary)
        .onChange(of: canSeek) {
            if !canSeek, context == model.transport.scrubContext { scrub.cancelDrag() }
        }
        .onDisappear { scrub = .init() }
    }

    private func editingChanged(_ editing: Bool, from context: MacPlaybackScrub.Context?) {
        if editing {
            guard canSeek else { return }
            scrub.begin(from: context, current: model.transport.scrubContext, position: timeline.position(model.transport.position))
        } else if let target = scrub.end(from: context, current: model.transport.scrubContext, duration: timeline.duration), canSeek {
            model.seek(to: target)
        }
    }
}

@MainActor
private struct MacPlayerUtilityActions: View {
    let model: MacAppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 4) {
            Button {
                openWindow(id: "now-playing")
            } label: {
                Image(systemName: "play.rectangle")
                    .font(.system(size: 15))
                    .frame(width: 30, height: 30)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Open Now Playing · Artwork or Visualizer")
            .accessibilityLabel("Open Now Playing")
            .accessibilityIdentifier("player-open-now-playing")

            Button {
                openWindow(id: "visualizer")
            } label: {
                Image(systemName: "sparkles")
                    .font(.system(size: 15))
                    .frame(width: 30, height: 30)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Open Visualizer · Off, Full HD or 4K")
            .accessibilityLabel("Open visualizer")
            .accessibilityIdentifier("player-open-visualizer")

            MacAudioOutputMenu(model: model)
                .menuIndicator(.hidden)
            MacAudioDetailsButton(model: model)
        }
        .fixedSize()
    }
}

@MainActor
private struct MacAudioDetailsButton: View {
    let model: MacAppModel
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 15))
                .frame(width: 30, height: 30)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Audio details")
        .accessibilityLabel("Audio details")
        .accessibilityIdentifier("audio-details")
        .popover(isPresented: $isPresented) {
            MacAudioDetails(model: model)
        }
        .onChange(of: model.libraryPresentationID) { isPresented = false }
    }
}

@MainActor
private struct MacAudioDetails: View {
    let model: MacAppModel
    private var transport: MacTransportModel { model.transport }

    private var popoverHeight: CGFloat {
        guard model.canUseSelectedLibrary || model.isDemo, transport.currentTrack != nil else { return 210 }
        if model.isDemo { return 320 }
        return model.preparedOpeningKey == nil ? 488 : 536
    }

    var body: some View {
        ScrollView { details }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: 376, height: popoverHeight)
            .accessibilityIdentifier("audio-details-popover")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Audio Details")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            if model.canUseSelectedLibrary || model.isDemo, let track = transport.currentTrack {
                Text(track.title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                    GridRow {
                        Text(model.savedQuality(for: track) == nil ? "Source" : "Saved file").foregroundStyle(.secondary)
                        Text(sourceDescription(for: track))
                    }
                    GridRow {
                        Text("Delivery").foregroundStyle(.secondary)
                        Text(transport.sourceDescription)
                    }
                    GridRow {
                        Text("Processing").foregroundStyle(.secondary)
                        Text(transport.processingDescription)
                    }
                    GridRow {
                        Text("Output").foregroundStyle(.secondary)
                        Text(transport.outputDescription)
                    }
                }
                .font(.callout)
                if let key = model.preparedOpeningKey {
                    Divider()
                    MacPreparedOpeningDisclosure(model: model, key: key).id(key)
                }
                Text(model.isDemo ? "This is example metadata from the sample library." : "Source metadata describes the library file. It does not establish the format reaching your speakers.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Choose a track to inspect its source metadata.")
                    .foregroundStyle(.secondary)
            }
            if !model.isDemo {
                Divider()
                MacSpatialAudioControls(model: model)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sourceDescription(for track: Track) -> String {
        guard let quality = model.savedQuality(for: track) ?? model.sourceQuality(for: track) ?? track.parts.first?.quality else { return "Unknown" }
        var facts: [String] = []
        if let codec = quality.codec, !codec.isEmpty { facts.append(codec.uppercased()) }
        if let bitDepth = quality.bitDepth { facts.append("\(bitDepth)-bit") }
        if let rate = quality.sampleRate, rate.isFinite, rate > 0 {
            facts.append("\((rate / 1_000).formatted(.number.precision(.fractionLength(0...2)))) kHz")
        }
        return facts.isEmpty ? "Unknown" : facts.joined(separator: " · ")
    }
}

/// A playback preference describes what the system may do. The selected
/// source and any observed rendering mode come from separate player facts.
@MainActor
private struct MacSpatialAudioControls: View {
    let model: MacAppModel
    private var transport: MacTransportModel { model.transport }

    var body: some View {
        let presentation = model.libraryPresentationID
        let preference = transport.spatialAudioPreference
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("Spatial Audio")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Picker("Spatial Audio preference", selection: Binding(get: { transport.spatialAudioPreference }, set: { value in
                    guard presentation == model.libraryPresentationID, !model.isDemo,
                          transport.spatialAudioPreference == preference, value != preference else { return }
                    transport.setSpatialAudioPreference(value)
                })) {
                    ForEach(SpatialAudioPreference.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .help(preference.detail)
                .accessibilityLabel("Spatial Audio preference")
                .accessibilityIdentifier("audio.spatial.preference")
            }
            Text(preference.detail)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.canUseSelectedLibrary, transport.currentTrack != nil {
                LabeledContent("Source format", value: transport.spatialSourceSummary ?? String(localized: "Not identified"))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("audio.spatial.source")
                LabeledContent("Observed rendering", value: transport.spatialRenderingSummary ?? String(localized: "Not reported"))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("audio.spatial.rendering")
                VStack(alignment: .leading, spacing: 3) {
                    Text("Head tracking · Managed by the system").fontWeight(.medium)
                    Text(transport.spatialTrackingSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("audio.spatial.tracking")
            }
        }
        .font(.callout)
    }
}

private extension MacAppModel {
    var preparedOpeningKey: MacOpeningInspection.Key? {
        guard canUseSelectedLibrary, !isDemo, let occurrence = transport.currentEntryID,
              let receipt = transport.upcomingInspectionID else { return nil }
        return .init(presentation: libraryPresentationID, occurrence: occurrence, receipt: receipt)
    }
}

@MainActor
private struct MacPreparedOpeningDisclosure: View {
    let model: MacAppModel
    let key: MacOpeningInspection.Key
    @State private var inspection = MacOpeningInspection()

    private var isExpanded: Binding<Bool> {
        Binding(get: { inspection.request?.key == key }, set: { value in
            inspection.setExpanded(value && model.preparedOpeningKey == key, for: key)
        })
    }

    var body: some View {
        DisclosureGroup("Next track’s opening", isExpanded: isExpanded) {
            if let reading = inspection.reading, reading.receipt == key.receipt, model.preparedOpeningKey == key {
                VStack(alignment: .leading, spacing: 7) {
                    LabeledContent("Measured duration", value: duration(reading.seconds))
                    LabeledContent("Sample peak", value: MacOpeningInspection.Reading.level(reading.samplePeakDBFS))
                    LabeledContent("Average level (RMS)", value: MacOpeningInspection.Reading.level(reading.rmsDBFS))
                    Text("Measured before EQ and output volume, using only the opening already prepared for playback.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
                .monospacedDigit()
                .padding(.top, 6)
            } else if inspection.isLoading {
                ProgressView("Measuring levels…").controlSize(.small)
            } else if inspection.request != nil {
                Text("Levels are unavailable for this opening.").foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("audio.upcoming.inspect")
        .task(id: inspection.request?.id) {
            guard let request = inspection.request, inspection.isLoading,
                  request.key == key, model.preparedOpeningKey == key, !Task.isCancelled else { return }
            let result = await model.transport.inspectUpcomingAudio(id: key.receipt)
            guard !Task.isCancelled else { return }
            inspection.finish(result.map {
                MacOpeningInspection.Reading(receipt: $0.id, seconds: $0.seconds,
                    samplePeakDBFS: $0.samplePeakDBFS, rmsDBFS: $0.rmsDBFS)
            }, for: request, current: model.preparedOpeningKey)
        }
        .onDisappear { inspection.setExpanded(false, for: key) }
    }

    private func duration(_ seconds: Double) -> String {
        if seconds < 0.001 { return "<0.001 s" }
        return "\(seconds.formatted(.number.precision(.fractionLength(0...3)))) s"
    }
}

@MainActor
struct MacQueueInspector: View {
    let model: MacAppModel
    @State private var selection: Set<UUID> = []
    @State private var playlistSelection: MacPlayerPlaylistSelection?
    @State private var showsSaveQueue = false
    @State private var personalCopy: MacPersonalCopy?
    @State private var showsEarlier = false
    @State private var playlistError: String?

    var body: some View {
        let playlistContext = MacPlayerPlaylistContext(model: model)
        let sections = MacQueueSections(entries: model.transport.queueEntries, currentID: model.transport.currentEntryID)
        let visibleSelection = selection.intersection(sections.selectableIDs(showsEarlier: showsEarlier))
        let positions = MacQueuePositions(model.transport.queueEntries)
        VStack(alignment: .leading, spacing: 0) {
            MacQueueHeading(model: model, queueCount: model.transport.queueEntries.count, upcomingCount: sections.upcoming.count,
                            canSaveQueue: MacPlayerPlaylistAdmission.canSave(model: model, context: playlistContext)) {
                saveQueue(context: playlistContext)
            }

            if let current = sections.current {
                MacQueueCurrentCard(model: model, entry: current, position: positions[current.id], playlistContext: playlistContext, addToPlaylist: presentPlaylist)
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }

            Divider()

            if model.transport.queueEntries.isEmpty {
                MacQueueEmptyState(isDemo: model.isDemo, isPersonal: model.transport.isPersonalQueue)
            } else {
                MacQueueList(
                    model: model,
                    upcoming: sections.upcoming,
                    earlier: sections.earlier,
                    positions: positions,
                    selection: $selection,
                    showsEarlier: $showsEarlier,
                    playlistContext: playlistContext,
                    addToPlaylist: presentPlaylist
                )
                Divider()
                MacQueueSelectionBar(model: model, selection: visibleSelection, playlistContext: playlistContext, addToPlaylist: presentPlaylist)
            }
        }
        .frame(minWidth: 250, idealWidth: 310)
        .accessibilityIdentifier("queue-inspector")
        .sheet(item: $playlistSelection) { selection in
            MacPlayerPlaylistSheet(model: model, selection: selection)
        }
        .sheet(item: $personalCopy) { ticket in
            MacPlaylistNameSheet(
                model: model, title: "Save as Personal Playlist",
                message: "Save all \(ticket.entries.count) songs on this device, including repeats in queue order.",
                initialName: "Listening Session"
            ) { name in
                try await model.personal.saveCopy(ticket, title: name, entries: model.transport.queueEntries,
                    current: model.personalPlaylistContext, stamp: model.personalQueueStamp)
            }
        }
        .onChange(of: model.personal.epoch) { personalCopy = nil }
        .sheet(isPresented: $showsSaveQueue) {
            MacPlaylistNameSheet(
                model: model,
                title: "Save Queue as Playlist",
                message: String(localized: "Save all \(model.transport.queueEntries.count) songs in their current queue order, including repeated songs. Earlier in Queue is included when present. This creates a playlist on this Mac."),
                initialName: "Listening Session"
            ) { name in
                _ = try await model.saveQueueAsLocalPlaylist(title: name)
            }
        }
        .onChange(of: model.transport.queueEntries) { retainVisibleSelection() }
        .onChange(of: model.transport.currentEntryID) { retainVisibleSelection() }
        .onChange(of: showsEarlier) { retainVisibleSelection() }
        .onChange(of: playlistContext) { _, _ in playlistSelection = nil; showsSaveQueue = false; playlistError = nil }
        .alert("Playlist Action Unavailable", isPresented: Binding(get: { playlistError != nil }, set: { if !$0 { playlistError = nil } })) {
            Button("OK", role: .cancel) { playlistError = nil }
        } message: { Text(playlistError ?? "") }
    }

    private func retainVisibleSelection() {
        let sections = MacQueueSections(entries: model.transport.queueEntries, currentID: model.transport.currentEntryID)
        selection.formIntersection(sections.selectableIDs(showsEarlier: showsEarlier))
    }

    private func presentPlaylist(_ action: MacPlayerPlaylistAction) {
        switch MacPlayerPlaylistAdmission.selection(model: model, action: action) {
        case .success(let selection): playlistSelection = selection; playlistError = nil
        case .failure(let issue): playlistError = issue.message
        }
    }

    private func saveQueue(context: MacPlayerPlaylistContext) {
        guard context.matches(model) else { playlistError = MacPlayerPlaylistIssue.sourceChanged.message; return }
        if model.transport.isPersonalQueue {
            personalCopy = model.personal.copy(entries: model.transport.queueEntries,
                current: model.personalPlaylistContext, stamp: model.personalQueueStamp)
            if personalCopy == nil { playlistError = MacPlayerPlaylistIssue.selectionChanged.message }
        } else if model.isUsingDeviceLibrary {
            // Capture the complete current queue at the tap; the typed sheet never resamples it.
            switch MacPlayerPlaylistAdmission.saveSelection(model: model, context: context) {
            case .success(let selection): playlistSelection = selection; playlistError = nil
            case .failure(let issue): playlistError = issue.message
            }
        } else if model.canEditLocalPlaylists && !model.isEditingLocalPlaylists && !model.transport.queueEntries.isEmpty {
            showsSaveQueue = true
        } else {
            playlistError = MacPlayerPlaylistIssue.unavailable.message
        }
    }
}

private struct MacQueueSections {
    let current: QueueEntry?
    let upcoming: [QueueEntry]
    let earlier: [QueueEntry]

    init(entries: [QueueEntry], currentID: UUID?) {
        if let index = entries.firstIndex(where: { $0.id == currentID }) {
            current = entries[index]
            upcoming = Array(entries.dropFirst(index + 1))
            earlier = Array(entries.prefix(index))
        } else {
            current = nil
            upcoming = entries
            earlier = []
        }
    }

    func selectableIDs(showsEarlier: Bool) -> Set<UUID> {
        Set(upcoming.map(\.id) + (showsEarlier ? earlier.map(\.id) : []))
    }
}

@MainActor
private struct MacQueueEmptyState: View {
    let isDemo: Bool
    let isPersonal: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "text.line.first.and.arrowtriangle.forward")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text("Start your queue")
                .font(.system(.title3, design: .rounded).weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Text(isDemo
                 ? LocalizedStringResource("Sample collection · browsing only.")
                 : isPersonal
                 ? LocalizedStringResource("Play a song or a personal playlist from your library to start a new queue.")
                 : LocalizedStringResource("Find a song, or browse Library and use Play Next or Add to Queue."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            GlassEffectContainer(spacing: 8) {
                VStack(alignment: .leading, spacing: 8) {
                    Button("Find Music…", systemImage: "magnifyingglass") { openWindow(id: "command-search") }
                        .buttonStyle(.glassProminent)
                        .accessibilityIdentifier("queue-find-music")
                        .help("Find music loaded on this Mac or a command · ⌘K")
                    Button("Open Library", systemImage: "music.note.house") { openWindow(id: "library") }
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("queue-open-library")
                }
                .controlSize(.regular)
            }
            .padding(.top, 2)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier("queue-empty-state")
    }
}

@MainActor
private struct MacQueueHeading: View {
    let model: MacAppModel
    let queueCount: Int
    let upcomingCount: Int
    let canSaveQueue: Bool
    let saveQueue: () -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Up Next")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 6)
                Text("\(upcomingCount) songs")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button("Undo", systemImage: "arrow.uturn.backward", action: model.undoQueueEdit)
                        .disabled(!model.transport.canUndoQueue)
                        .accessibilityIdentifier("queue-undo")
                        .help("Undo the last queue edit")
                    Button("Save", systemImage: "text.badge.plus", action: saveQueue)
                        .disabled(!canSaveQueue || queueCount == 0)
                        .accessibilityLabel("Save queue as playlist")
                        .accessibilityValue("\(queueCount) songs, complete queue")
                        .accessibilityIdentifier("queue-save-playlist")
                        .help("Save the complete queue in order, including repeated songs, to a playlist on this Mac")
                    Spacer(minLength: 0)
                    Menu {
                        Button("Find Music…", systemImage: "magnifyingglass") { openWindow(id: "command-search") }
                        Divider()
                        Menu("Sleep Timer", systemImage: "moon.zzz") {
                            MacSleepTimerActions(model: model)
                        }
                        Button("Equalizer…", systemImage: "slider.vertical.3") { openWindow(id: "equalizer") }
                        Divider()
                        Button("Clear Up Next", systemImage: "text.badge.minus", action: model.clearUpcoming)
                            .disabled(upcomingCount == 0 || model.transport.currentEntryID == nil)
                            .accessibilityIdentifier("queue-clear-upcoming")
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Queue actions")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
            MacSleepTimerStatus(model: model)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
    }
}

@MainActor
private struct MacQueueCurrentCard: View {
    let model: MacAppModel
    let entry: QueueEntry
    let position: MacQueuePositions.Position?
    let playlistContext: MacPlayerPlaylistContext
    let addToPlaylist: (MacPlayerPlaylistAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("CURRENT SONG")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(1.3)
                    .foregroundStyle(.secondary)
                Spacer()
                Menu {
                    MacQueueActions(model: model, ids: [entry.id],
                                    playlistAction: MacPlayerPlaylistAction(context: playlistContext, entries: [entry]), addToPlaylist: addToPlaylist)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuIndicator(.hidden)
                .menuStyle(.borderlessButton)
                .frame(width: 20)
                .accessibilityLabel("Current song actions")
                .macQueuePosition(position, policy: entry.playbackPolicy)
            }
            HStack(alignment: .top, spacing: 12) {
                MacTrackArtwork(model: model, track: entry.track, size: 62, personalReference: entry.listeningReference)
                    .environment(\.macPlaybackPolicy, entry.playbackPolicy)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.track.title)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(2)
                        .help(entry.track.title)
                    Text(entry.track.artist)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    MacSongLabelLine(model: model, track: entry.track, compact: true)
                    MacPlaybackStatusLabel(transport: model.transport)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .macQueuePosition(position, policy: entry.playbackPolicy)
            }
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 16)
                .fill(LinearGradient(colors: [MacPalette.azure.opacity(0.09), MacPalette.orchid.opacity(0.07)], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .accessibilityIdentifier("queue-current-song")
    }
}

@MainActor
private struct MacQueueList: View {
    let model: MacAppModel
    let upcoming: [QueueEntry]
    let earlier: [QueueEntry]
    let positions: MacQueuePositions
    @State private var pendingRemoval: MacQueueRemovalFocus?
    @Binding var selection: Set<UUID>
    @Binding var showsEarlier: Bool
    let playlistContext: MacPlayerPlaylistContext
    let addToPlaylist: (MacPlayerPlaylistAction) -> Void

    var body: some View {
        let visible = upcoming.map(\.id) + (showsEarlier ? earlier.map(\.id) : [])
        List(selection: $selection) {
            Section("Next") {
                if let next = upcoming.first {
                    MacQueueRow(model: model, entry: next, isNext: true, position: positions[next.id])
                        .tag(next.id)
                } else {
                    Text("Nothing queued after this song.")
                        .foregroundStyle(.secondary)
                        .font(.system(size: 11))
                        .padding(.vertical, 8)
                }
            }

            if upcoming.count > 1 {
                Section("Later") {
                    ForEach(upcoming.dropFirst()) { entry in
                        MacQueueRow(model: model, entry: entry, isNext: false, position: positions[entry.id])
                            .tag(entry.id)
                    }
                }
            }

            if !earlier.isEmpty {
                DisclosureGroup(isExpanded: $showsEarlier) {
                    ForEach(earlier) { entry in
                        MacQueueRow(model: model, entry: entry, isNext: false, position: positions[entry.id])
                            .tag(entry.id)
                    }
                } label: {
                    HStack {
                        Text("Earlier in Queue")
                        Spacer()
                        Text("\(earlier.count)")
                            .foregroundStyle(.secondary)
                    }
                    .font(.system(size: 11))
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .accessibilityIdentifier("queue-list")
        .contextMenu(forSelectionType: UUID.self) { ids in
            let entries = MacDevicePlaylistSelection.completeSelection(earlier + upcoming, ids: ids)
            MacQueueActions(model: model, ids: ids,
                            playlistAction: entries.map { MacPlayerPlaylistAction(context: playlistContext, entries: $0) }, addToPlaylist: addToPlaylist)
        } primaryAction: { ids in
            guard !model.isDemo, ids.count == 1, let id = ids.first else { return }
            model.selectQueueEntry(id)
        }
        .onDeleteCommand {
            let selectedIDs = selection.intersection(visible)
            guard !selectedIDs.isEmpty, model.canUseSelectedLibrary else { return }
            pendingRemoval = MacQueueRemovalFocus(visible: visible, removing: selectedIDs)
            model.removeQueueEntries(selectedIDs)
        }
        .onChange(of: visible) { _, updated in
            defer { pendingRemoval = nil }
            if let replacement = pendingRemoval?.restoredID(visible: updated, selection: selection) {
                selection = [replacement]
            }
        }
        .onDisappear { pendingRemoval = nil }
        .focusSection()
    }
}

private struct MacQueueRowSelection {
    let entries: [QueueEntry]
    let ids: Set<UUID>
    let currentID: UUID?

    init(entries: [QueueEntry], ids: Set<UUID>, currentID: UUID?) {
        self.entries = entries
        self.ids = ids.intersection(Set(entries.map(\.id)))
        self.currentID = currentID
    }

    var tracks: [Track] { entries.filter { ids.contains($0.id) }.map(\.track) }
    var singleID: UUID? { ids.count == 1 ? ids.first : nil }
    private var index: Int? {
        guard let singleID else { return nil }
        return entries.firstIndex { $0.id == singleID }
    }
    private var currentIndex: Int? { entries.firstIndex { $0.id == currentID } }
    var canMoveEarlier: Bool {
        guard let index, singleID != currentID else { return false }
        if let currentIndex, index > currentIndex { return index > currentIndex + 1 }
        return index > 0
    }
    var canMoveLater: Bool {
        guard let index, singleID != currentID else { return false }
        if let currentIndex, index < currentIndex { return index < currentIndex - 1 }
        return index < entries.count - 1
    }
    var playNextOffset: Int? {
        guard let index, let currentIndex, singleID != currentID else { return nil }
        let destination = index < currentIndex ? currentIndex : currentIndex + 1
        return destination == index ? nil : destination - index
    }
}

@MainActor
private struct MacQueueSelectionBar: View {
    let model: MacAppModel
    let selection: Set<UUID>
    let playlistContext: MacPlayerPlaylistContext
    let addToPlaylist: (MacPlayerPlaylistAction) -> Void

    var body: some View {
        let selected = MacQueueRowSelection(entries: model.transport.queueEntries, ids: selection, currentID: model.transport.currentEntryID)
        let tracks = selected.tracks
        let additionEntries = MacDevicePlaylistSelection.completeSelection(model.transport.queueEntries, ids: selection)
        let playlistAction = additionEntries.map { MacPlayerPlaylistAction(context: playlistContext, entries: $0) }
        VStack(alignment: .leading, spacing: 8) {
            MacQueueSelectionSummary(
                count: selected.ids.count,
                title: tracks.count == 1 ? tracks.first?.title : nil,
                repeatedCount: tracks.count - Set(tracks.map(\.id)).count
            )
            GlassEffectContainer(spacing: 4) {
                MacQueueSelectionActions(model: model, selected: selected, playlistAction: playlistAction, addToPlaylist: addToPlaylist)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

private struct MacQueueSelectionSummary: View {
    let count: Int
    let title: String?
    let repeatedCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(count == 0 ? LocalizedStringResource("Select songs") : LocalizedStringResource("\(count) selected"))
                .font(.callout.weight(.semibold))
                .foregroundStyle(.primary)
                .accessibilityIdentifier("queue-selection-count")
            if let title {
                Text(title).lineLimit(1).help(title)
            } else if repeatedCount > 0 {
                Text("Includes \(repeatedCount) repeated songs · queue order kept")
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(count == 0
                     ? LocalizedStringResource("Move, add to a playlist or remove from this queue.")
                     : LocalizedStringResource("Add in queue order. Remove affects this queue."))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

@MainActor
private struct MacQueueSelectionActions: View {
    let model: MacAppModel
    let selected: MacQueueRowSelection
    let playlistAction: MacPlayerPlaylistAction?
    let addToPlaylist: (MacPlayerPlaylistAction) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                MacQueueMoveActions(model: model, selected: selected)
                Spacer(minLength: 0)
                MacQueueMembershipActions(model: model, selected: selected, playlistAction: playlistAction, addToPlaylist: addToPlaylist)
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 8) {
                MacQueueMoveActions(model: model, selected: selected)
                MacQueueMembershipActions(model: model, selected: selected, playlistAction: playlistAction, addToPlaylist: addToPlaylist)
            }
        }
        .buttonStyle(.glass)
        .controlSize(.small)
        .font(.system(size: 11))
    }
}

@MainActor
private struct MacQueueMoveActions: View {
    let model: MacAppModel
    let selected: MacQueueRowSelection

    var body: some View {
        HStack(spacing: 4) {
            Button {
                guard let id = selected.singleID else { return }
                model.moveQueueEntry(id: id, offset: -1)
            } label: {
                Image(systemName: "arrow.up")
            }
            .disabled(!selected.canMoveEarlier)
            .accessibilityLabel("Move selected song earlier")
            .accessibilityIdentifier("queue-move-earlier")
            .help("Move one selected song earlier")
            Button {
                guard let id = selected.singleID else { return }
                model.moveQueueEntry(id: id, offset: 1)
            } label: {
                Image(systemName: "arrow.down")
            }
            .disabled(!selected.canMoveLater)
            .accessibilityLabel("Move selected song later")
            .accessibilityIdentifier("queue-move-later")
            .help("Move one selected song later")
        }
    }
}

@MainActor
private struct MacQueueMembershipActions: View {
    let model: MacAppModel
    let selected: MacQueueRowSelection
    let playlistAction: MacPlayerPlaylistAction?
    let addToPlaylist: (MacPlayerPlaylistAction) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button("Add", systemImage: "text.badge.plus") {
                if let playlistAction { addToPlaylist(playlistAction) }
            }
            .disabled(!MacPlayerPlaylistAdmission.canAdd(model: model, action: playlistAction))
            .accessibilityLabel("Add selected songs to playlist")
            .accessibilityValue("\(selected.ids.count) songs in queue order")
            .accessibilityIdentifier("queue-add-to-playlist")
            .help("Add the selected songs, keeping queue order and repeated songs, to a playlist on this Mac")
            Button("Remove", systemImage: "minus.circle") {
                model.removeQueueEntries(selected.ids)
            }
            .disabled(selected.ids.isEmpty)
            .accessibilityLabel("Remove selected songs from queue")
            .accessibilityValue("\(selected.ids.count) songs")
            .accessibilityIdentifier("queue-remove-selection")
            .help("Remove the selected songs from this queue. Your library and playlists stay unchanged.")
        }
    }
}

@MainActor
private struct MacQueueActions: View {
    let model: MacAppModel
    let ids: Set<UUID>
    let playlistAction: MacPlayerPlaylistAction?
    let addToPlaylist: (MacPlayerPlaylistAction) -> Void

    var body: some View {
        let selected = MacQueueRowSelection(entries: model.transport.queueEntries, ids: ids, currentID: model.transport.currentEntryID)
        if let selectedID = selected.singleID, let track = selected.entries.first(where: { $0.id == selectedID })?.track {
            MacFavouriteButton(model: model, track: track)
        }
        Button(selected.singleID == model.transport.currentEntryID ? "Play from Beginning" : "Play Now", systemImage: "play.fill") {
            guard let selectedID = selected.singleID else { return }
            model.selectQueueEntry(selectedID)
        }
        .disabled(selected.singleID == nil || model.isDemo)

        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
            guard let id = selected.singleID, let offset = selected.playNextOffset else { return }
            model.moveQueueEntry(id: id, offset: offset)
        }
        .disabled(selected.playNextOffset == nil || model.isDemo)

        Button("Add to Playlist…", systemImage: "text.badge.plus") {
            if let playlistAction { addToPlaylist(playlistAction) }
        }
        .disabled(!MacPlayerPlaylistAdmission.canAdd(model: model, action: playlistAction))

        Divider()

        Button("Move Earlier", systemImage: "arrow.up") {
            guard let selectedID = selected.singleID else { return }
            model.moveQueueEntry(id: selectedID, offset: -1)
        }
        .disabled(!selected.canMoveEarlier)
        Button("Move Later", systemImage: "arrow.down") {
            guard let selectedID = selected.singleID else { return }
            model.moveQueueEntry(id: selectedID, offset: 1)
        }
        .disabled(!selected.canMoveLater)

        Divider()

        Button("Remove from Queue", role: .destructive) {
            model.removeQueueEntries(selected.ids)
        }
        .disabled(selected.ids.isEmpty)
    }
}

@MainActor
private struct MacQueueRow: View {
    let model: MacAppModel
    let entry: QueueEntry
    let isNext: Bool
    let position: MacQueuePositions.Position?

    var body: some View {
        HStack(spacing: 10) {
            MacTrackArtwork(model: model, track: entry.track, size: isNext ? 50 : 36, personalReference: entry.listeningReference)
                .environment(\.macPlaybackPolicy, entry.playbackPolicy)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.track.title)
                    .font(.system(size: isNext ? 13 : 12, weight: .semibold))
                    .lineLimit(isNext ? 2 : 1)
                Text(entry.track.artist)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                MacSongLabelLine(model: model, track: entry.track, compact: true)
            }
            Spacer(minLength: 4)
            if let duration = entry.track.duration, duration.isFinite, duration > 0 {
                Text(MacTime.string(duration))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .help("\(entry.track.title)\n\(entry.track.artist)")
        .accessibilityElement(children: .combine)
        .macQueuePosition(position, policy: entry.playbackPolicy)
        .accessibilityIdentifier("queue-entry-\(entry.id.uuidString)")
    }
}

private extension View {
    @ViewBuilder
    func macQueuePosition(_ position: MacQueuePositions.Position?, policy: QueueEntryPlaybackPolicy) -> some View {
        if let position {
            if policy == .downloadedOnly {
                accessibilityValue("Song \(position.number) of \(position.total), saved original only")
            } else {
                accessibilityValue("Song \(position.number) of \(position.total)")
            }
        } else { self }
    }
}
