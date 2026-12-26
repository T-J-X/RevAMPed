import SwiftUI
import RevAMPedDomain

@MainActor
struct MacSelectionActions {
    let model: MacAppModel
    let tracks: [Track]
    let enabled: Bool
    var count: Int { enabled ? tracks.count : 0 }
    func play() { if enabled { model.play(tracks) } }
    func playNext() { if enabled { model.playNext(tracks) } }
    func enqueue() { if enabled { model.enqueue(tracks) } }
}

extension FocusedValues {
    @Entry var macSelection: MacSelectionActions?
}

struct MacSongRow: Identifiable {
    enum ID: Hashable {
        case track(MediaID)
        case occurrence(String)
    }
    let id: ID
    let track: Track
    var title: String { track.title }
    var artist: String { track.artist }
    var album: String { track.album }
    var duration: Double {
        guard let duration = track.duration, duration.isFinite, duration > 0 else { return 0 }
        return duration
    }

    static func library(_ tracks: [Track]) -> [MacSongRow] {
        tracks.map { MacSongRow(id: .track($0.id), track: $0) }
    }

    static func playlist(_ entries: [PlaylistEntry]) -> [MacSongRow] {
        entries.map { MacSongRow(id: .occurrence($0.id), track: $0.track) }
    }
}

struct MacTrackTable: View {
    let model: MacAppModel
    let rows: [MacSongRow]
    @State private var selection: Set<MacSongRow.ID> = []
    @State private var sortOrder: [KeyPathComparator<MacSongRow>] = []
    @State private var sortedRows: [MacSongRow] = []

    var body: some View {
        VStack(spacing: 0) {
            MacSelectionBar(model: model, tracks: selectedTracks, count: selection.count, total: rows.count)
            Divider()
            Table(sortedRows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Title", value: \.title) { row in
                    HStack(spacing: 9) {
                        MacTrackArtwork(model: model, track: row.track, size: 32)
                            .accessibilityHidden(true)
                        Text(row.title)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                            .help(row.title)
                        if model.downloadedIDs.contains(row.track.id) {
                            Image(systemName: "arrow.down.circle.fill")
                                .foregroundStyle(.secondary)
                                .help("Downloaded")
                                .accessibilityLabel("Downloaded")
                        }
                    }
                    .padding(.vertical, 3)
                    .accessibilityElement(children: .combine)
                }
                .width(min: 160, ideal: 260)
                TableColumn("Artist", value: \.artist)
                    .width(min: 90, ideal: 150)
                TableColumn("Album", value: \.album)
                    .width(min: 90, ideal: 170)
                TableColumn("Time", value: \.duration) { row in
                    Text(row.duration > 0 ? MacTime.string(row.duration) : "—")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(row.duration > 0 ? MacTime.string(row.duration) : "Duration unavailable")
                }
                .width(55)
                TableColumn("Source") { row in
                    Text(model.sourceQuality(for: row.track)?.codec?.uppercased() ?? "Unknown")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("Source codec reported by the library; output quality is separate.")
                }
                .width(70)
            }
            .contextMenu(forSelectionType: MacSongRow.ID.self) { ids in
                MacTrackActions(model: model, tracks: tracks(for: ids))
            } primaryAction: { ids in
                let selected = tracks(for: ids)
                guard playable(selected) else { return }
                model.play(selected)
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
        .focusedSceneValue(\.macSelection, MacSelectionActions(model: model, tracks: selectedTracks, enabled: playable(selectedTracks)))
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
        isDemo ? "Sample music · connect Plex to listen" : "Select songs to play or add to your queue"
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
    let model: MacAppModel
    let tracks: [Track]
    @Environment(MacPlaylistPresentation.self) private var presentation

    var body: some View {
        let isDeviceLibrary = model.isUsingDeviceLibrary
        let deviceAddition = isDeviceLibrary ? MacDevicePlaylistAdditionRequest(model: model, tracks: tracks) : nil
        let canAddToPlaylist = isDeviceLibrary
            ? deviceAddition != nil && model.deviceCollection.canEdit
            : !tracks.isEmpty && model.canEditLocalPlaylists
        Group {
            Button("Play", systemImage: "play.fill") { model.play(tracks) }
                .buttonStyle(.glass)
                .disabled(model.isDemo || tracks.isEmpty || !tracks.allSatisfy { model.canPlay($0) })
                .help(model.isDemo ? "Connect Plex to play your own music" : "Play the selected songs")
            Button("Add to Playlist", systemImage: "text.badge.plus") {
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
            Menu("More", systemImage: "ellipsis") {
                MacTrackActions(model: model, tracks: tracks)
            }
            .menuStyle(.borderedButton)
            .disabled(tracks.isEmpty)
            .accessibilityLabel("Selected song actions")
        }
    }
}

struct MacTrackActions: View {
    let model: MacAppModel
    let tracks: [Track]
    @Environment(MacPlaylistPresentation.self) private var presentation

    var body: some View {
        let isDeviceLibrary = model.isUsingDeviceLibrary
        let deviceAddition = isDeviceLibrary ? MacDevicePlaylistAdditionRequest(model: model, tracks: tracks) : nil
        let canAddToPlaylist = isDeviceLibrary
            ? deviceAddition != nil && model.deviceCollection.canEdit
            : !tracks.isEmpty && model.canEditLocalPlaylists
        Group {
            Group {
                Button("Play Now", systemImage: "play.fill") { model.play(tracks) }
                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { model.playNext(tracks) }
                Button("Add to Queue", systemImage: "text.badge.plus") { model.enqueue(tracks) }
            }
            .disabled(model.isDemo || tracks.isEmpty || !tracks.allSatisfy { model.canPlay($0) })
            Divider()
            Button("Add to Playlist…", systemImage: "music.note.list") {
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
            if model.canDownload {
                Divider()
                Button("Download Original", systemImage: "arrow.down.circle") { model.download(tracks) }
            }
            if tracks.contains(where: { model.downloadedIDs.contains($0.id) }) {
                Divider()
                Button("Remove Downloads", systemImage: "trash") { model.removeDownloads(tracks) }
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
    let model: MacAppModel
    let album: MacAlbum
    let showsReadiness: Bool
    let action: () -> Void

    var body: some View {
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
        .contextMenu { MacTrackActions(model: model, tracks: album.tracks) }
        .help("\(album.title)\n\(album.artist)")
        .accessibilityLabel("\(album.title), by \(album.artist)")
        .accessibilityValue(showsReadiness ? readiness : "\(album.tracks.count) songs")
        .accessibilityHint("Opens the album’s songs")
    }

    private var readiness: String {
        let count = album.tracks.count { model.downloadedIDs.contains($0.id) }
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

    var body: some View {
        VStack(spacing: 0) {
            MacCollectionHeader(model: model, title: title, subtitle: subtitle, seed: seed, tracks: rows.map(\.track), isPlaylist: isPlaylist, usesTrackArtwork: usesTrackArtwork)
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

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 24) {
                MacCollectionCover(model: model, track: tracks.first, seed: seed, usesTrackArtwork: usesTrackArtwork, size: 152)
                VStack(alignment: .leading, spacing: 14) {
                    MacCollectionHeading(title: title, subtitle: subtitle, kind: collectionKind, titleSize: 30)
                    MacCollectionFacts(tracks: tracks, includesYear: usesTrackArtwork && !isPlaylist)
                    MacCollectionButtons(model: model, tracks: tracks)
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
                MacCollectionButtons(model: model, tracks: tracks)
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

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    MacCollectionActionButtons(model: model, tracks: tracks)
                }
                VStack(alignment: .leading, spacing: 10) {
                    MacCollectionActionButtons(model: model, tracks: tracks)
                }
            }
        }
        .controlSize(.regular)
    }
}

private struct MacCollectionActionButtons: View {
    let model: MacAppModel
    let tracks: [Track]
    @Environment(MacPlaylistPresentation.self) private var presentation

    var body: some View {
        let isDeviceLibrary = model.isUsingDeviceLibrary
        let deviceAddition = isDeviceLibrary ? MacDevicePlaylistAdditionRequest(model: model, tracks: tracks) : nil
        let canAddToPlaylist = isDeviceLibrary
            ? deviceAddition != nil && model.deviceCollection.canEdit
            : !tracks.isEmpty && model.canEditLocalPlaylists
        Group {
            Button("Play", systemImage: "play.fill") { model.play(tracks) }
                .buttonStyle(.glassProminent)
                .tint(MacPalette.azure)
                .disabled(model.isDemo || tracks.isEmpty || !tracks.allSatisfy { model.canPlay($0) })
                .accessibilityIdentifier("collection-play")
                .help(model.isDemo ? "Connect Plex to play your own music" : "Play this collection in order")
            Button("Add to Playlist", systemImage: "text.badge.plus") {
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
                MacTrackActions(model: model, tracks: tracks)
            }
            .menuStyle(.borderedButton)
            .disabled(tracks.isEmpty)
            .accessibilityLabel("Collection actions")
        }
    }
}
