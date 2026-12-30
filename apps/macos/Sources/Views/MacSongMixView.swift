import RevAMPedDomain
import SwiftUI

struct MacSongMixPresentation: Identifiable {
    let id = UUID()
    let launch: MacSongMixSource
}

@MainActor
struct MacSongMixButton: View {
    let model: MacAppModel
    let selection: MacQueueSelection
    var occurrence: UUID?
    let present: (MacSongMixPresentation) -> Void

    var body: some View {
        if let launch = model.songMixSource(for: selection, occurrence: occurrence) {
            Button("Create Song Mix…", systemImage: "music.note.list") {
                guard model.songMixSource(for: selection, occurrence: occurrence) == launch else { return }
                present(.init(launch: launch))
            }
            .help("Preview related songs from this library without changing playback")
            .accessibilityIdentifier("song-mix-open")
        }
    }
}

/// A preview is local and read-only. Ranking and covers reuse the active
/// catalogue and cache. Queue and playlist mutations require separate actions.
@MainActor
struct MacSongMixView: View {
    let model: MacAppModel
    let launch: MacSongMixSource
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var day = PersonalDiscovery.dayNumber(.now)
    @State private var result: Result?
    @State private var replacement: Action?
    @State private var addition: Addition?
    @State private var message: String?

    private struct Result {
        let request: MacDailyRequest
        let selection: MacDailyListening.Selection
    }
    private struct Action {
        let request: MacDailyRequest
        let selection: MacQueueSelection
    }
    private struct Addition: Identifiable {
        let id = UUID()
        let action: Action
        let device: MacDevicePlaylistAdditionRequest?
    }

    private var request: MacDailyRequest? {
        guard model.songMixSource(for: launch.owner, occurrence: launch.occurrence) == launch else { return nil }
        let saved = launch.owner.policy == .downloadedOnly
        let input = MacDailyListening(source: launch.source, queueRevision: model.personalQueueStamp.revision,
            tracks: saved || model.deviceMusicProjection != nil ? [] : model.tracks,
            retained: model.downloadedTracks, readyIDs: model.downloadedIDs,
            queue: model.transport.queueEntries, currentOccurrence: model.transport.currentEntryID,
            downloadsOnly: saved, mixAnchor: launch.anchor, day: Date(timeIntervalSince1970: Double(day) * 86_400),
            editions: model.retainedOriginals, projection: model.deviceMusicProjection)
        return .init(presentation: model.libraryPresentationID, input: input,
                     favourites: model.privateListening.favourites, history: model.listeningHistory.history)
    }

    var body: some View {
        let snapshot = request
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Song Mix").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            Divider()
            if let snapshot {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header
                        if let message {
                            Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                        }
                        if let result, result.request == snapshot {
                            contents(result)
                        } else {
                            ProgressView("Finding related songs…").controlSize(.small)
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ContentUnavailableView("Selection changed", systemImage: "music.note",
                    description: Text("Choose a song from your current library to start a new mix."))
            }
        }
        .frame(minWidth: 400, idealWidth: 510, maxWidth: 660, minHeight: 340, idealHeight: 460, maxHeight: 640)
        .accessibilityIdentifier("song-mix-preview")
        .privacySensitive()
        .task(id: snapshot) {
            result = nil
            replacement = nil
            addition = nil
            message = nil
            guard let snapshot else { return }
            var input = snapshot.input
            input.day = min(.now, input.day.addingTimeInterval(86_400 - 0.001))
            let picks = await input.prepare(favourites: snapshot.favourites, history: snapshot.history)
            guard !Task.isCancelled, request == snapshot else { return }
            result = .init(request: snapshot, selection: picks)
        }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                day = PersonalDiscovery.dayNumber(.now)
                let midnight = Date(timeIntervalSince1970: (Double(day) + 1) * 86_400)
                do { try await Task.sleep(for: .seconds(max(1, midnight.timeIntervalSinceNow))) }
                catch { return }
            }
        }
        .confirmationDialog("Replace your queue?", isPresented: Binding(
            get: { replacement != nil }, set: { if !$0 { replacement = nil } }
        ), presenting: replacement) { action in
            Button("Replace and Play") { dispatch(action, play: true) }
            if model.canAppendToQueue { Button("Play Next") { dispatch(action, next: true) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(model.canAppendToQueue ? "Play Next keeps the rest of your queue."
                                        : "Playing these songs will replace your personal queue.")
        }
        .sheet(item: $addition) { value in
            if isCurrent(value.action) {
                if let device = value.device {
                    MacAddToPlaylistSheet(model: model, request: device)
                } else if !model.isUsingDeviceLibrary {
                    MacAddToPlaylistSheet(model: model, tracks: value.action.selection.tracks)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            MacTrackArtwork(model: model, track: launch.anchor, size: 88)
                .environment(\.macPlaybackPolicy, .downloadedOnly)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(launch.anchor.title).font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)
                Text(launch.anchor.artist).font(.headline).foregroundStyle(.secondary)
                Text(launch.owner.policy == .downloadedOnly
                     ? "Saved songs from the same library" : "Related songs outside your queue")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func contents(_ result: Result) -> some View {
        let picks = result.selection.picks
        if let all = action(picks.map(\.track), result: result) {
            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 12) {
                    Button("Play Mix", systemImage: "play.fill") { play(all) }
                        .buttonStyle(.glassProminent)
                        .accessibilityIdentifier("song-mix-play")
                    Menu("More", systemImage: "ellipsis") { actions(all) }
                        .buttonStyle(.glass)
                        .accessibilityLabel("Mix actions")
                }
            }
            Text("\(picks.count) songs").font(.headline).accessibilityAddTraits(.isHeader)
            LazyVStack(spacing: 10) {
                ForEach(picks) { pick in
                    if let item = action([pick.track], result: result) { row(pick, action: item) }
                }
            }
        } else {
            ContentUnavailableView("No related songs", systemImage: "music.note.list",
                description: Text("Other songs need a shared artist, album or genre. Songs already in your queue stay out of the mix."))
        }
    }

    private func row(_ pick: DiscoveryPick, action: Action) -> some View {
        HStack(spacing: 12) {
            Button { play(action) } label: {
                HStack(spacing: 12) {
                    MacTrackArtwork(model: model, track: pick.track, size: 48)
                        .environment(\.macPlaybackPolicy, .downloadedOnly)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pick.track.title).fontWeight(.semibold).lineLimit(2)
                        Text(pick.track.artist).font(.callout).lineLimit(1)
                        MacSongLabelLine(model: model, track: pick.track)
                        Text(pick.explanation).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Play this song")
            .accessibilityActions { actions(action) }
            Menu { actions(action) } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Actions for \(pick.track.title)")
        }
        .contextMenu { actions(action) }
    }

    @ViewBuilder private func actions(_ action: Action) -> some View {
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
            dispatch(action, next: true)
        }
        .disabled(!model.canAppendToQueue || model.transport.currentEntryID == nil)
        Button("Add to Queue", systemImage: "text.badge.plus") { dispatch(action) }
            .disabled(!model.canAppendToQueue)
        Button("Add to Playlist…", systemImage: "music.note.list") {
            guard isCurrent(action) else { return }
            if model.isUsingDeviceLibrary {
                guard let device = MacDevicePlaylistAdditionRequest(model: model, tracks: action.selection.tracks) else { return }
                addition = .init(action: action, device: device)
            } else if model.canEditLocalPlaylists {
                addition = .init(action: action, device: nil)
            }
        }
        .disabled(model.isUsingDeviceLibrary ? !model.deviceCollection.canEdit :
                    (!model.canEditLocalPlaylists || model.isEditingLocalPlaylists))
    }

    private func action(_ tracks: [Track], result: Result) -> Action? {
        guard let choice = launch.queueChoice(tracks, from: result.selection) else { return nil }
        return .init(request: result.request, selection: choice)
    }

    private func isCurrent(_ action: Action) -> Bool {
        guard request == action.request, day == PersonalDiscovery.dayNumber(.now),
              let result, result.request == action.request, model.canQueue(action.selection) else { return false }
        return launch.queueChoice(action.selection.tracks, from: result.selection) == action.selection
    }

    private func play(_ action: Action) {
        guard isCurrent(action) else { return }
        if model.transport.queueEntries.isEmpty { dispatch(action, play: true) }
        else { replacement = action }
    }

    private func dispatch(_ action: Action, play: Bool = false, next: Bool = false) {
        guard isCurrent(action) else { return }
        let accepted = play ? model.play(action.selection) : model.append(action.selection, playNext: next)
        if accepted { dismiss() }
        else { message = "The queue could not be updated. Check the selected songs and try again." }
    }
}
