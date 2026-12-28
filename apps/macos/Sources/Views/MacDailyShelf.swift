import LibraryStore
import RevAMPedDomain
import SwiftUI

/// A local favourite belongs to the selected library or verified Home person.
struct MacFavouriteButton: View {
    let model: MacAppModel
    let track: Track

    var body: some View {
        let state = model.privateListening
        let context = model.libraryPresentationID
        if let recording = model.favouriteRecording(for: track) {
            if let revision = state.favouriteRevision {
                let liked = state.favourites.contains(recording)
                Button(liked ? "Remove from Favourites" : "Add to Favourites",
                       systemImage: liked ? "heart.fill" : "heart") {
                    model.setFavourite(!liked, track: track, recording: recording,
                                       revision: revision, expectedContext: context)
                }
                .disabled(state.isUpdating)
                .help(liked ? "Remove from Favourites on this Mac" : "Add to Favourites on this Mac")
                .accessibilityValue(liked ? "Favourite" : "Not a favourite")
                .accessibilityIdentifier("favourite-track")
            } else if state.favouriteError != nil {
                Button("Reload Favourites", systemImage: "arrow.clockwise") {
                    guard context == model.libraryPresentationID else { return }
                    state.reload()
                }
                .disabled(state.isUpdating)
            }
        }
    }
}

struct MacFavouritesDestination: View {
    let model: MacAppModel
    let songs: [MacSongRow]
    let isSearching: Bool

    var body: some View {
        let state = model.privateListening
        let ids = model.listeningSource.map { source in
            Set(state.favourites.compactMap(source.mediaID))
        } ?? []
        let matches = songs.filter { ids.contains($0.track.id) }
        VStack(alignment: .leading, spacing: 12) {
            if state.isUpdating && state.favouriteRevision == nil {
                ProgressView("Reading Favourites…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !matches.isEmpty {
                MacTrackTable(model: model, rows: matches)
            } else {
                ContentUnavailableView {
                    Label(isSearching ? "No matching favourites" : "Favourites", systemImage: "heart")
                } description: {
                    if isSearching {
                        Text("Try a different song, artist or album.")
                    } else if !ids.isEmpty || model.listeningSource == nil {
                        Text("No favourite songs are available in the loaded library.")
                    } else {
                        Text("Choose the heart in Now Playing or Add to Favourites in a song’s menu. Your choices help shape today’s picks on this Mac.")
                    }
                }
            }
        }
        .accessibilityIdentifier("mac-favourites")
    }
}

struct MacDailyRequest: Equatable {
    let presentation: UUID
    let input: MacDailyListening
    let favourites: Set<ListeningRecordingID>
    let history: [MediaID: DiscoveryListening]
    var savedRevision: UUID? = nil
}

/// A shelf re-ranks only when its catalogue, listening facts, day, or queue changes.
/// It never opens a provider, asks for a grant, or reads an audio file to rank music.
struct MacDailyShelf<Fallback: View, SingleAlbumLink: View>: View {
    let model: MacAppModel
    let source: MacListeningSource
    @ViewBuilder let fallback: () -> Fallback
    @ViewBuilder let singleAlbumLink: () -> SingleAlbumLink
    @Environment(MacPlaylistPresentation.self) private var playlists
    @Environment(\.scenePhase) private var phase
    @State private var downloadsOnly = false
    @State private var dayNumber = PersonalDiscovery.dayNumber(.now)
    @State private var result: Result?
    @State private var replacement: Replacement?

    private struct Result {
        let request: MacDailyRequest
        let selection: MacDailyListening.Selection
    }

    private struct Replacement {
        let request: MacDailyRequest
        let selection: MacQueueSelection
    }

    private var request: MacDailyRequest {
        let input = MacDailyListening(
            source: source, tracks: model.deviceMusicProjection == nil ? model.tracks : [],
            retained: model.downloadedTracks, readyIDs: model.downloadedIDs, playlists: model.playlists,
            savedPlaylists: model.localPlaylists.map(\.entries), devicePlaylists: model.deviceCollection.playlists,
            queue: model.transport.queueEntries, currentOccurrence: model.transport.currentEntryID,
            downloadsOnly: downloadsOnly, day: Date(timeIntervalSince1970: Double(dayNumber) * 86_400),
            editions: model.retainedOriginals, projection: model.deviceMusicProjection)
        return .init(presentation: model.libraryPresentationID, input: input,
                     favourites: model.privateListening.favourites, history: model.listeningHistory.history,
                     savedRevision: downloadsOnly ? model.musicSearchScope.revision : nil)
    }

    var body: some View {
        let captured = request
        VStack(alignment: .leading, spacing: 14) {
            if let result, result.request == captured, !result.selection.picks.isEmpty {
                shelf(result)
                singleAlbumLink()
            } else if downloadsOnly {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Today’s picks").font(.title.bold()).accessibilityAddTraits(.isHeader)
                    if result?.request == captured {
                        Text("No matching downloads are available outside your queue.")
                        Button("Include All Music") { downloadsOnly = false }.buttonStyle(.glass)
                    } else {
                        ProgressView("Checking downloads…").controlSize(.small)
                    }
                }
                singleAlbumLink()
            } else {
                fallback()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: captured) {
            guard source == model.listeningSource else { return }
            replacement = nil
            var input = captured.input
            // Use real rank time so plays qualified since UTC midnight count immediately.
            input.day = min(.now, input.day.addingTimeInterval(86_400 - 0.001))
            let picks = await input.prepare(favourites: captured.favourites, history: captured.history)
            guard !Task.isCancelled, model.listeningSource == source, captured == request else { return }
            result = .init(request: captured, selection: picks)
        }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                dayNumber = PersonalDiscovery.dayNumber(.now)
                let midnight = Date(timeIntervalSince1970: (Double(dayNumber) + 1) * 86_400)
                do { try await Task.sleep(for: .seconds(max(1, midnight.timeIntervalSinceNow))) }
                catch { return }
            }
        }
        .confirmationDialog("Replace your queue?", isPresented: Binding(
            get: { replacement != nil }, set: { if !$0 { replacement = nil } }
        ), presenting: replacement) { value in
            Button("Replace and Play") {
                guard isCurrent(value.request) else { return }
                model.play(value.selection)
            }
            if model.canAppendToQueue {
                Button("Play Next") {
                    guard isCurrent(value.request) else { return }
                    model.append(value.selection, playNext: true)
                }
            }
        } message: { _ in
            Text(model.canAppendToQueue ? "Play Next keeps the rest of your queue."
                                        : "Playing these songs will replace your personal queue.")
        }
    }

    private func isCurrent(_ captured: MacDailyRequest) -> Bool {
        source == model.listeningSource && captured == request &&
        PersonalDiscovery.dayNumber(.now) == dayNumber
    }

    private func shelf(_ result: Result) -> some View {
        let all = result.selection.picks.map(\.track)
        return VStack(alignment: .leading, spacing: 16) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 24) {
                    heading(result.selection)
                    Spacer(minLength: 4)
                    controls(all, result)
                }
                VStack(alignment: .leading, spacing: 12) {
                    heading(result.selection)
                    controls(all, result)
                }
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 20) {
                    ForEach(result.selection.picks) { pick in
                        VStack(alignment: .leading, spacing: 8) {
                            Button {
                                play([pick.track], result)
                            } label: {
                                MacTrackArtwork(model: model, track: pick.track, size: 184)
                                    .shadow(color: .black.opacity(0.14), radius: 7, y: 4)
                                    .contentShape(.rect(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Play \(pick.track.title) by \(pick.track.artist)")
                            .help("Play \(pick.track.title)")
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(pick.track.title).font(.headline)
                                    .lineLimit(1).help(pick.track.title)
                                Spacer(minLength: 2)
                                Menu {
                                    actions([pick.track], result)
                                    MacFavouriteButton(model: model, track: pick.track)
                                } label: {
                                    Image(systemName: "ellipsis").frame(width: 24, height: 24)
                                }
                                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                .accessibilityLabel("Actions for \(pick.track.title)")
                            }
                            Text(pick.track.artist).font(.body).lineLimit(1).help(pick.track.artist)
                            MacSongLabelLine(model: model, track: pick.track, compact: true)
                            let reason = explanation(for: pick, result: result)
                            Text(reason)
                                .font(.callout).foregroundStyle(.secondary)
                                .lineLimit(2, reservesSpace: true).help(reason)
                        }
                        .frame(width: 184, alignment: .leading)
                        .accessibilityElement(children: .contain)
                    }
                }
                .scrollTargetLayout()
                .padding(.vertical, 10)
            }
            .scrollTargetBehavior(.viewAligned)
            .environment(\.macPlaybackPolicy, result.selection.policy)
            .accessibilityLabel("Today’s picks")
        }
        .accessibilityIdentifier("daily-listening-shelf")
    }

    private func explanation(for pick: DiscoveryPick, result: Result) -> String {
        let request = result.request
        let basis = result.selection.basis
        guard basis != .current && basis != .playlists else { return pick.explanation }
        switch pick.reason {
        case .artist, .album:
            if let recording = model.favouriteRecording(for: pick.anchor),
               request.favourites.contains(recording) {
                return String(localized: "Because you favourited \(pick.anchor.title)")
            }
            if basis.contains(.history), let facts = request.history[pick.anchor.id],
               PersonalDiscovery.acceptsHistorySignal(for: pick.anchor, fact: facts, favourite: false, day: .now) {
                return String(localized: "Because you played \(pick.anchor.title)")
            }
            if (pick.anchor.rating?.halfStars ?? 0) >= 8 {
                return String(localized: "You rated \(pick.anchor.title) highly")
            }
            return pick.explanation
        default: return pick.explanation
        }
    }

    private func heading(_ selection: MacDailyListening.Selection) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Today’s picks").font(.title.bold()).accessibilityAddTraits(.isHeader)
            Text(basisDescription(selection))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func basisDescription(_ selection: MacDailyListening.Selection) -> LocalizedStringKey {
        if selection.policy == .downloadedOnly { return "From downloads on this Mac" }
        if selection.basis == .current { return "More like the current song" }
        if selection.basis == .playlists { return "From songs in your playlists" }
        if selection.basis == .favourites { return "Inspired by your favourites" }
        if selection.basis == .ratings { return "Inspired by your highest ratings" }
        if selection.basis == .history { return "Based on listening on this Mac" }
        return "Made on this Mac from your library"
    }

    private func controls(_ tracks: [Track], _ result: Result) -> some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 12) {
                Button("Play All", systemImage: "play.fill") { play(tracks, result) }
                    .buttonStyle(.glassProminent).tint(MacPalette.action)
                    .accessibilityIdentifier("daily-play-all")
                Menu("More", systemImage: "ellipsis") {
                    actions(tracks, result)
                    if result.selection.hasDownloads || downloadsOnly {
                        Divider()
                        Toggle("Downloaded Picks Only", isOn: $downloadsOnly)
                    }
                }
                .buttonStyle(.glass)
                .accessibilityLabel("Actions for today’s picks")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func actions(_ tracks: [Track], _ result: Result) -> some View {
        let selection = MacQueueSelection(tracks: tracks, policy: result.selection.policy, presentation: result.request.presentation)
        if tracks.count == 1 {
            MacSongMixButton(model: model, selection: selection) { mix in
                if isCurrent(result.request) { playlists.songMix = mix }
            }
        }
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
            guard isCurrent(result.request) else { return }
            model.append(selection, playNext: true)
        }
        .disabled(!model.canAppendToQueue || model.transport.currentEntryID == nil)
        Button("Add to Queue", systemImage: "text.badge.plus") {
            guard isCurrent(result.request) else { return }
            model.append(selection)
        }
        .disabled(!model.canAppendToQueue)
        Button("Add to Playlist…", systemImage: "music.note.list") {
            guard isCurrent(result.request) else { return }
            playlists.presentAdd(tracks, model: model)
        }
        .disabled(model.isUsingDeviceLibrary ? !model.deviceCollection.canEdit :
            (!model.canEditLocalPlaylists || model.isEditingLocalPlaylists))
    }

    private func play(_ tracks: [Track], _ result: Result) {
        guard isCurrent(result.request) else { return }
        let selection = MacQueueSelection(tracks: tracks, policy: result.selection.policy, presentation: result.request.presentation)
        if model.transport.queueEntries.isEmpty {
            model.play(selection)
        } else {
            replacement = .init(request: result.request, selection: selection)
        }
    }
}
