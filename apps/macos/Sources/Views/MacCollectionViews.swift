import SwiftUI
import RevAMPedDomain

extension EnvironmentValues {
    @Entry var macSearchAdmission: MacMusicSearchAdmission? = nil
    @Entry var macPlaybackPolicy: QueueEntryPlaybackPolicy = .automatic
}

@MainActor
struct MacSelectionActions {
    let model: MacAppModel
    let selection: MacQueueSelection
    let enabled: Bool

    init(model: MacAppModel, tracks: [Track], enabled: Bool, policy: QueueEntryPlaybackPolicy = .automatic,
         search: MacMusicSearchAdmission? = nil) {
        self.model = model
        self.selection = .init(tracks: tracks, policy: policy, presentation: model.libraryPresentationID, search: search)
        self.enabled = enabled
    }

    init(model: MacAppModel, selection: MacQueueSelection, enabled: Bool) {
        self.model = model
        self.selection = selection
        self.enabled = enabled
    }

    var count: Int { enabled && model.canQueue(selection) ? selection.tracks.count : 0 }
    var canAppend: Bool { enabled && model.canAppend(selection) }
    func play() { if count > 0 { model.play(selection) } }
    func playNext() { if canAppend { model.append(selection, playNext: true) } }
    func enqueue() { if canAppend { model.append(selection) } }
}

extension FocusedValues {
    @Entry var macSelection: MacSelectionActions?
}

struct MacTrackTable: View {
    @Environment(\.macSearchAdmission) private var search
    @Environment(\.macPlaybackPolicy) private var policy
    let model: MacAppModel
    let rows: [MacSongRow]
    @State private var selection: Set<MacSongRow.ID> = []
    @State private var sortOrder: [KeyPathComparator<MacSongRow>] = []
    @State private var sortedRows: [MacSongRow] = []

    var body: some View {
        let context = model.libraryPresentationID
        VStack(spacing: 0) {
            MacSelectionBar(model: model, tracks: selectedTracks, count: selection.count, total: rows.count)
            Divider()
            Table(sortedRows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Title", value: \.title) { row in
                    HStack(spacing: 9) {
                        MacTrackArtwork(model: model, track: row.track, size: 32)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.title)
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(1)
                                .help(row.title)
                            MacSongLabelLine(model: model, track: row.track, compact: true)
                        }
                        if model.canUseSelectedLibrary && !model.canPlay(row.track) {
                            Label("Unavailable", systemImage: "exclamationmark.circle")
                                .font(.callout).foregroundStyle(.secondary)
                                .help("No playable audio file is available for this song.")
                        } else if model.hasRetainedOriginal(for: row.track) {
                            Image(systemName: "arrow.down.circle.fill")
                                .foregroundStyle(.secondary)
                                .help("Downloaded")
                                .accessibilityLabel("Downloaded")
                        }
                    }
                    .padding(.vertical, 3)
                    .accessibilityElement(children: .combine)
                    .accessibilityActions {
                        MacLibraryPlaybackCommands(model: model, selection: .init(tracks: [row.track], policy: policy,
                            presentation: context, search: search))
                    }
                }
                .width(min: 160, ideal: 260)
                TableColumn("Artist", value: \.artist)
                    .width(min: 90, ideal: 150)
                TableColumn("Album", value: \.album)
                    .width(min: 90, ideal: 170)
                TableColumn("Time", value: \.duration) { row in
                    Text(row.duration > 0 ? MacTime.string(row.duration) : "—")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(row.duration > 0 ? MacTime.string(row.duration) : "Duration unavailable")
                }
                .width(min: 64, ideal: 82)
            }
            .contextMenu(forSelectionType: MacSongRow.ID.self) { ids in
                MacTrackActions(model: model, selection: .init(tracks: tracks(for: ids), policy: policy,
                    presentation: context, search: search))
            } primaryAction: { ids in
                let selected = tracks(for: ids)
                guard playable(selected) else { return }
                model.play(MacQueueSelection(tracks: selected, policy: policy, presentation: context, search: search))
            }
            .overlay {
                if rows.isEmpty {
                    if model.isBusy {
                        ProgressView("Loading songs…")
                            .controlSize(.small)
                    } else {
                        MacEmptyState(title: "No songs in this view", symbol: "music.note", message: "Try another search or collection. Refresh your library to check for new music.")
                    }
                }
            }
            .accessibilityIdentifier("track-table")
        }
        .focusedSceneValue(\.macSelection, MacSelectionActions(model: model, tracks: selectedTracks, enabled: playable(selectedTracks), policy: policy, search: search))
        .onChange(of: rows.map(\.id), initial: true) { _, _ in
            updateRows()
            selection.formIntersection(Set(rows.map(\.id)))
        }
        .onChange(of: rows.map(\.track)) { _, _ in updateRows() }
        .onChange(of: sortOrder) { _, _ in updateRows() }
    }

    private var selectedTracks: [Track] { tracks(for: selection) }

    private func tracks(for ids: Set<MacSongRow.ID>) -> [Track] {
        sortedRows.filter { ids.contains($0.id) }.map(\.track)
    }

    private func updateRows() {
        sortedRows = sortOrder.isEmpty ? rows : rows.sorted(using: sortOrder)
    }

    private func playable(_ tracks: [Track]) -> Bool {
        !model.isDemo && !tracks.isEmpty && tracks.allSatisfy { model.canPlay($0) }
    }
}

private struct MacSelectionBar: View {
    let model: MacAppModel
    let tracks: [Track]
    let count: Int
    let total: Int

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                MacSelectionSummary(count: count, total: total, isDemo: model.isDemo)
                    .frame(minWidth: 170, maxWidth: .infinity, alignment: .leading)
                MacSelectionButtons(model: model, tracks: tracks)
            }
            VStack(alignment: .leading, spacing: 10) {
                MacSelectionSummary(count: count, total: total, isDemo: model.isDemo)
                MacSelectionButtons(model: model, tracks: tracks)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }
}

private struct MacSelectionSummary: View {
    let count: Int
    let total: Int
    let isDemo: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(summary)
                .font(.system(size: 12, weight: .semibold))
            Text(selectionHint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var summary: LocalizedStringKey {
        count == 0 ? "\(total) songs" : "\(count) selected"
    }

    private var selectionHint: LocalizedStringKey {
        isDemo ? "Sample collection · browsing only" : "Select songs to play or add to your queue"
    }
}

private struct MacSelectionButtons: View {
    let model: MacAppModel
    let tracks: [Track]

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    MacSelectionActionButtons(model: model, tracks: tracks)
                }
                VStack(alignment: .leading, spacing: 8) {
                    MacSelectionActionButtons(model: model, tracks: tracks)
                }
            }
        }
        .controlSize(.small)
    }
}

private struct MacSelectionActionButtons: View {
    @Environment(\.macSearchAdmission) private var search
    let model: MacAppModel
    let tracks: [Track]
    @Environment(MacPlaylistPresentation.self) private var presentation

    @Environment(\.macPlaybackPolicy) private var policy

    var body: some View {
        let selection = MacQueueSelection(tracks: tracks, policy: policy, presentation: model.libraryPresentationID, search: search)
        let isDeviceLibrary = model.isUsingDeviceLibrary
        let deviceAddition = isDeviceLibrary ? MacDevicePlaylistAdditionRequest(model: model, tracks: tracks) : nil
        let canAddToPlaylist = isDeviceLibrary
            ? deviceAddition != nil && model.deviceCollection.canEdit
            : !tracks.isEmpty && model.canEditLocalPlaylists
        Group {
            Button("Play", systemImage: "play.fill") { model.play(selection) }
                .buttonStyle(.glass)
                .disabled(!model.canQueue(selection))
                .help(model.isDemo ? "Sample collection · browsing only" : "Play the selected songs")
            Button("Add to Playlist", systemImage: "text.badge.plus") {
                guard model.isSelectionCurrent(selection) else { return }
                if isDeviceLibrary {
                    guard let deviceAddition, deviceAddition.matches(model), model.deviceCollection.canEdit,
                          MacDevicePlaylistAdditionRequest(model: model, tracks: deviceAddition.tracks) != nil else { return }
                    presentation.presentAdd(deviceAddition)
                } else {
                    guard !model.isUsingDeviceLibrary, !tracks.isEmpty, model.canEditLocalPlaylists else { return }
                    presentation.presentAdd(tracks)
                }
            }
                .buttonStyle(.glass)
                .disabled(!canAddToPlaylist)
                .accessibilityIdentifier("selection-add-to-playlist")
            if tracks.count == 1, let track = tracks.first {
                MacFavouriteButton(model: model, track: track)
                    .labelStyle(.iconOnly).buttonStyle(.glass)
            }
            Menu("More", systemImage: "ellipsis") {
                MacTrackActions(model: model, selection: selection)
            }
            .menuStyle(.borderedButton)
            .disabled(tracks.isEmpty)
            .accessibilityLabel("Selected song actions")
        }
    }
}

/// VoiceOver and conventional menus expose the same immutable queue choice.
struct MacLibraryPlaybackCommands: View {
    @Environment(MacPlaylistPresentation.self) private var library: MacPlaylistPresentation?
    let model: MacAppModel
    let selection: MacQueueSelection
    var includePlay = true
    var partial = false

    var body: some View {
        Group {
            if includePlay {
                Button(partial ? "Play available songs" : "Play Now", systemImage: "play.fill") {
                    model.play(selection)
                }
            }
            Button(partial ? "Play available songs next" : "Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                model.append(selection, playNext: true)
            }
            .disabled(!model.canAppendToQueue)
            Button(partial ? "Queue available songs" : "Add to Queue", systemImage: "text.badge.plus") {
                model.append(selection)
            }
            .disabled(!model.canAppendToQueue)
            if let library, selection.tracks.count == 1 {
                MacSongMixButton(model: model, selection: selection) { library.songMix = $0 }
            }
        }
        .disabled(!model.canQueue(selection))
    }
}

struct MacTrackActions: View {
    let model: MacAppModel
    let selection: MacQueueSelection
    @Environment(MacPlaylistPresentation.self) private var presentation

    var body: some View {
        let tracks = selection.tracks
        let isDeviceLibrary = model.isUsingDeviceLibrary
        let deviceAddition = isDeviceLibrary ? MacDevicePlaylistAdditionRequest(model: model, tracks: tracks) : nil
        let canAddToPlaylist = isDeviceLibrary
            ? deviceAddition != nil && model.deviceCollection.canEdit
            : !tracks.isEmpty && model.canEditLocalPlaylists
        Group {
            MacLibraryPlaybackCommands(model: model, selection: selection)
            Divider()
            Button("Add to Playlist…", systemImage: "music.note.list") {
                guard model.isSelectionCurrent(selection) else { return }
                if isDeviceLibrary {
                    guard let deviceAddition, deviceAddition.matches(model), model.deviceCollection.canEdit,
                          MacDevicePlaylistAdditionRequest(model: model, tracks: deviceAddition.tracks) != nil else { return }
                    presentation.presentAdd(deviceAddition)
                } else {
                    guard !model.isUsingDeviceLibrary, !tracks.isEmpty, model.canEditLocalPlaylists else { return }
                    presentation.presentAdd(tracks)
                }
            }
                .disabled(!canAddToPlaylist)
            if tracks.count == 1, let track = tracks.first {
                MacFavouriteButton(model: model, track: track)
            }
            if model.canDownload, selection.policy != .downloadedOnly {
                Divider()
                Button("Download Original", systemImage: "arrow.down.circle") {
                    guard model.isSelectionCurrent(selection) else { return }
                    model.download(tracks)
                }
            }
            if let request = model.downloadRemoval(for: selection) {
                Divider()
                Button(request.count == 1 ? "Remove Download…" : "Remove Downloads…",
                       systemImage: "trash", role: .destructive) {
                    guard model.isSelectionCurrent(selection) else { return }
                    presentation.downloadRemoval = request
                }
                .accessibilityIdentifier("downloads.remove.review")
            }
        }
    }
}

struct MacAlbumGrid: View {
    let model: MacAppModel
    let albums: [MacAlbum]
    let showsReadiness: Bool
    let openAlbum: (MacAlbum) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 154, maximum: 240), spacing: 24)], alignment: .leading, spacing: 28) {
            ForEach(albums) { album in
                MacAlbumCard(
                    model: model, album: album, showsReadiness: showsReadiness,
                    action: { openAlbum(album) }
                )
            }
        }
    }
}

private struct MacAlbumCard: View {
    @Environment(\.macPlaybackPolicy) private var policy
    @Environment(\.macSearchAdmission) private var search
    let model: MacAppModel
    let album: MacAlbum
    let showsReadiness: Bool
    let action: () -> Void

    var body: some View {
        let playback = model.albumPlayback(album.tracks, policy: policy, search: search)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 11) {
                GeometryReader { geometry in
                    MacTrackArtwork(model: model, track: album.tracks.first, size: geometry.size.width)
                }
                .aspectRatio(1, contentMode: .fit)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(album.title)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(2, reservesSpace: true)
                        .multilineTextAlignment(.leading)
                    Text(album.artist)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if let year = album.year, year > 0 {
                            Text(year, format: .number.grouping(.never))
                            Text("·").accessibilityHidden(true)
                        }
                        Text("\(album.tracks.count) songs")
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    if showsReadiness {
                        Label(readiness, systemImage: "arrow.down.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .contextMenu { MacAlbumMenu(model: model, playback: playback) }
        .accessibilityActions {
            MacLibraryPlaybackCommands(model: model, selection: playback.selection, partial: playback.isPartial)
        }
        .help("\(album.title)\n\(album.artist)")
        .accessibilityLabel("\(album.title), by \(album.artist)")
        .accessibilityValue(showsReadiness ? readiness : "\(album.tracks.count) songs")
        .accessibilityHint("Opens the album’s songs")
    }

    private var readiness: String {
        let count = model.albumPlayback(album.tracks, policy: .downloadedOnly).availableCount
        return count == album.tracks.count ? "\(count) songs ready" : "\(count) of \(album.tracks.count) ready"
    }
}

struct MacCollectionDetail: View {
    let model: MacAppModel
    let title: String
    let subtitle: String
    let seed: String
    let rows: [MacSongRow]
    let isPlaylist: Bool
    let usesTrackArtwork: Bool
    var albumPlayback: MacAlbumPlayback? = nil

    var body: some View {
        VStack(spacing: 0) {
            MacCollectionHeader(model: model, title: title, subtitle: subtitle, seed: seed, tracks: rows.map(\.track), isPlaylist: isPlaylist, usesTrackArtwork: usesTrackArtwork, albumPlayback: albumPlayback)
            Divider()
            MacTrackTable(model: model, rows: rows)
        }
    }
}

private struct MacCollectionHeader: View {
    let model: MacAppModel
    let title: String
    let subtitle: String
    let seed: String
    let tracks: [Track]
    let isPlaylist: Bool
    let usesTrackArtwork: Bool
    let albumPlayback: MacAlbumPlayback?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 24) {
                MacCollectionCover(model: model, track: tracks.first, seed: seed, usesTrackArtwork: usesTrackArtwork, size: 152)
                VStack(alignment: .leading, spacing: 14) {
                    MacCollectionHeading(title: title, subtitle: subtitle, kind: collectionKind, titleSize: 30)
                    MacCollectionFacts(tracks: tracks, includesYear: usesTrackArtwork && !isPlaylist)
                    MacCollectionButtons(model: model, tracks: tracks, albumPlayback: albumPlayback)
                }
                .frame(minWidth: 240, maxWidth: .infinity, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 16) {
                    MacCollectionCover(model: model, track: tracks.first, seed: seed, usesTrackArtwork: usesTrackArtwork, size: 84)
                    MacCollectionHeading(title: title, subtitle: subtitle, kind: collectionKind, titleSize: 24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                MacCollectionFacts(tracks: tracks, includesYear: usesTrackArtwork && !isPlaylist)
                MacCollectionButtons(model: model, tracks: tracks, albumPlayback: albumPlayback)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var collectionKind: LocalizedStringKey {
        isPlaylist ? "PLAYLIST" : (usesTrackArtwork ? "ALBUM" : "ARTIST")
    }
}

private struct MacCollectionCover: View {
    let model: MacAppModel
    let track: Track?
    let seed: String
    let usesTrackArtwork: Bool
    let size: CGFloat

    var body: some View {
        Group {
            if usesTrackArtwork {
                MacTrackArtwork(model: model, track: track, size: size)
            } else {
                MacArtwork(seed: seed, size: size)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct MacCollectionHeading: View {
    let title: String
    let subtitle: String
    let kind: LocalizedStringKey
    let titleSize: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(kind)
                .font(.system(size: 10, weight: .semibold))
                .tracking(1.5)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.system(size: titleSize, weight: .bold, design: .rounded))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .help(title)
                .accessibilityAddTraits(.isHeader)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(subtitle)
            }
        }
    }
}

private struct MacCollectionFacts: View {
    let tracks: [Track]
    let includesYear: Bool

    var body: some View {
        HStack(spacing: 10) {
            if let year {
                Text(year, format: .number.grouping(.never))
                Text("·").accessibilityHidden(true)
            }
            Text("\(tracks.count) songs")
            if let duration {
                Text("·").accessibilityHidden(true)
                Text(duration.formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
                    .help("Combined duration of all songs in this view")
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private var year: Int? {
        guard includesYear else { return nil }
        let years = Set(tracks.compactMap(\.year).filter { $0 > 0 })
        return years.count == 1 ? years.first : nil
    }

    private var duration: Duration? {
        guard !tracks.isEmpty else { return nil }
        var total: Double = 0
        for track in tracks {
            guard let seconds = track.duration, seconds.isFinite, seconds > 0 else { return nil }
            total += seconds
        }
        guard total.isFinite, total < Double(Int64.max) else { return nil }
        return .seconds(total)
    }
}

private struct MacCollectionButtons: View {
    let model: MacAppModel
    let tracks: [Track]
    let albumPlayback: MacAlbumPlayback?

    var body: some View {
        if let albumPlayback, !model.isDemo { MacAlbumAvailability(playback: albumPlayback) }
        GlassEffectContainer(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    MacCollectionActionButtons(model: model, tracks: tracks, albumPlayback: albumPlayback)
                }
                VStack(alignment: .leading, spacing: 10) {
                    MacCollectionActionButtons(model: model, tracks: tracks, albumPlayback: albumPlayback)
                }
            }
        }
        .controlSize(.regular)
    }
}

private struct MacCollectionActionButtons: View {
    @Environment(\.macSearchAdmission) private var search
    let model: MacAppModel
    let tracks: [Track]
    let albumPlayback: MacAlbumPlayback?
    @Environment(MacPlaylistPresentation.self) private var presentation

    @Environment(\.macPlaybackPolicy) private var policy

    var body: some View {
        let selection = MacQueueSelection(tracks: tracks, policy: policy, presentation: model.libraryPresentationID, search: search)
        let isDeviceLibrary = model.isUsingDeviceLibrary
        let deviceAddition = isDeviceLibrary ? MacDevicePlaylistAdditionRequest(model: model, tracks: tracks) : nil
        let canAddToPlaylist = isDeviceLibrary
            ? deviceAddition != nil && model.deviceCollection.canEdit
            : !tracks.isEmpty && model.canEditLocalPlaylists
        Group {
            if let albumPlayback {
                MacAlbumPlayButton(model: model, playback: albumPlayback, identifier: "collection-play")
            } else {
                Button("Play", systemImage: "play.fill") { model.play(selection) }
                    .buttonStyle(.glassProminent)
                    .tint(MacPalette.action)
                    .disabled(!model.canQueue(selection))
                    .accessibilityIdentifier("collection-play")
                    .help(model.isDemo ? "Sample collection · browsing only" : "Play this collection in order")
            }
            Button("Add to Playlist", systemImage: "text.badge.plus") {
                guard model.isSelectionCurrent(selection) else { return }
                if isDeviceLibrary {
                    guard let deviceAddition, deviceAddition.matches(model), model.deviceCollection.canEdit,
                          MacDevicePlaylistAdditionRequest(model: model, tracks: deviceAddition.tracks) != nil else { return }
                    presentation.presentAdd(deviceAddition)
                } else {
                    guard !model.isUsingDeviceLibrary, !tracks.isEmpty, model.canEditLocalPlaylists else { return }
                    presentation.presentAdd(tracks)
                }
            }
                .buttonStyle(.glass)
                .disabled(!canAddToPlaylist)
            Menu("More", systemImage: "ellipsis") {
                if let albumPlayback {
                    MacAlbumMenu(model: model, playback: albumPlayback)
                } else {
                    MacTrackActions(model: model, selection: selection)
                }
            }
            .menuStyle(.borderedButton)
            .disabled(tracks.isEmpty || albumPlayback?.canPlay == false)
            .accessibilityLabel("Collection actions")
        }
    }
}

/// Keep the complete album browsable even when only a subset can be played.
struct MacAlbumAvailability: View {
    let playback: MacAlbumPlayback

    var body: some View {
        if playback.missingCount > 0 {
            Label {
                if !playback.isAuthorized {
                    Text("This album can’t play from the current library.")
                } else if playback.selection.policy == .downloadedOnly {
                    Text("\(playback.availableCount) of \(playback.totalCount) saved · \(playback.missingCount) missing. Only saved originals are shown.")
                } else if !playback.canPlay {
                    Text("No audio files are available for this album.")
                } else {
                    Text("\(playback.availableCount) of \(playback.totalCount) available · \(playback.missingCount) missing. Playback skips missing files.")
                }
            } icon: {
                Image(systemName: playback.canPlay ? "info.circle" : "exclamationmark.circle")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("album-availability")
        }
    }
}

struct MacAlbumPlayButton: View {
    let model: MacAppModel
    let playback: MacAlbumPlayback
    let identifier: String

    private var title: LocalizedStringKey {
        playback.isPartial ? "Play available songs (\(playback.availableCount))" : "Play Album"
    }

    var body: some View {
        Button(title, systemImage: "play.fill") {
            model.play(playback.selection)
        }
        .buttonStyle(.glassProminent)
        .tint(MacPalette.action)
        .contextMenu { MacAlbumMenu(model: model, playback: playback) }
        .accessibilityActions {
            MacLibraryPlaybackCommands(model: model, selection: playback.selection, includePlay: false, partial: playback.isPartial)
        }
        .disabled(!model.canQueue(playback.selection))
        .help(model.isDemo ? "Sample collection · browsing only" :
              playback.canPlay ? "Play available songs in album order" : "No audio is available from this library")
        .accessibilityIdentifier(identifier)
    }
}

private struct MacAlbumMenu: View {
    let model: MacAppModel
    let playback: MacAlbumPlayback

    var body: some View {
        if playback.canPlay {
            if playback.isPartial {
                Section("Available songs (\(playback.availableCount) of \(playback.totalCount))") {
                    actions
                }
            } else { actions }
        } else {
            Text("No available songs")
        }
    }

    private var actions: some View {
        MacTrackActions(model: model, selection: playback.selection)
            .disabled(!model.isSelectionCurrent(playback.selection))
    }
}
