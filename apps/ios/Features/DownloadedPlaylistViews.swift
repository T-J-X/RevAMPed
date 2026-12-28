import SwiftUI
import DesignSystem
import RevAMPedDomain
import LibraryStore

/// Browses persisted captures, independently of current server membership and transfer jobs.
struct DownloadedPlaylistLibrary: View {
    @Environment(MusicWindow.self) private var musicWindow
    let model: AppModel
    let openServices: () -> Void
    @State private var query = ""
    @State private var prepared: SavedPlaylistIndex?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let context = model.downloadsContext
        let presentation = model.downloadedPlaylists
        let key = SavedPlaylistIndex.Key(context: context, readID: presentation?.readID, isRefreshing: presentation?.isRefreshing ?? false, query: query)
        let result = prepared?.key == key ? prepared : nil
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                OfflineLibraryHeader(model: model)
                SavedPlaylistLibraryHeading()
                if let context {
                    if let presentation, presentation.error != nil {
                        SavedPlaylistReadIssue(model: model, read: presentation)
                    }
                    if let operation = model.downloadedPlaylistOperation {
                        SavedPlaylistActivity(model: model, operation: operation)
                    }
                    if presentation == nil || result == nil || (key.isRefreshing && presentation?.snapshots.isEmpty == true) {
                        ProgressView("Opening saved playlists…")
                            .frame(maxWidth: .infinity, minHeight: 120)
                    } else if let result, result.rows.isEmpty, presentation?.canShowEmptyState == true {
                        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            SavedPlaylistLibraryEmpty(isDeviceLibrary: false, canDownload: model.canRequestOfflineOriginals,
                                                      openServices: model.isDesignStudy ? nil : openServices, openPlaylists: {
                                guard context == model.downloadsContext else { return }
                                musicWindow.show(.playlists)
                            }, openLibrary: { musicWindow.show(.library) })
                        } else {
                            ContentUnavailableView.search(text: query)
                        }
                    } else if let result, !result.rows.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 280 : 156), spacing: 20)], spacing: 28) {
                            ForEach(result.rows) { row in
                                NavigationLink {
                                    DownloadedPlaylistDetail(model: model, collectionID: row.id, context: context)
                                } label: {
                                    SavedPlaylistCard(model: model, row: row, context: context, readID: key.readID, isRefreshing: key.isRefreshing)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("offline.playlist.\(row.id)")
                            }
                        }
                    }
                } else if model.isUsingDeviceLibrary {
                    SavedPlaylistLibraryEmpty(isDeviceLibrary: true, canDownload: false, openServices: nil, openPlaylists: {
                        guard model.isUsingDeviceLibrary else { return }
                        musicWindow.show(.playlists)
                    }, openLibrary: {
                        guard model.isUsingDeviceLibrary else { return }
                        musicWindow.show(.library)
                    })
                } else {
                    ContentUnavailableView("No saved playlists", systemImage: "music.note.list",
                        description: Text("Saved playlists from your current library appear here."))
                    Button("Open Playlists", systemImage: "music.note.list") { musicWindow.show(.playlists) }
                        .buttonStyle(.glass)
                        .frame(minHeight: 44)
                }
            }
            .padding(20)
            .frame(maxWidth: 1_000, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .searchable(text: $query, prompt: "Search saved playlists and songs")
        .task(id: context) {
            guard let context, !Task.isCancelled else { return }
            await model.refreshDownloadedPlaylists(context: context)
        }
        .task(id: key) {
            guard let context, let presentation, presentation.context == context else { prepared = nil; return }
            let index = await SavedPlaylistIndex.prepare(key: key, snapshots: presentation.snapshots)
            guard !Task.isCancelled, context == model.downloadsContext,
                  key.readID == model.downloadedPlaylists?.readID,
                  key.isRefreshing == (model.downloadedPlaylists?.isRefreshing ?? false), key.query == query else { return }
            prepared = index
        }
        .refreshable {
            guard let context, context == model.downloadsContext else { return }
            await model.refreshDownloads(context: context)
            await model.refreshDownloadedPlaylists(context: context)
        }
        .accessibilityIdentifier("offline.playlists.library")
    }
}

private struct SavedPlaylistLibraryEmpty: View {
    let isDeviceLibrary: Bool
    let canDownload: Bool
    let openServices: (() -> Void)?
    let openPlaylists: () -> Void
    let openLibrary: () -> Void

    var body: some View {
        ContentUnavailableView {
            if isDeviceLibrary {
                Label("Playlists on this device", systemImage: "music.note.list")
            } else {
                Label(canDownload ? "Keep a playlist with you" : "No saved playlists", systemImage: "music.note.list")
            }
        } description: {
            if isDeviceLibrary {
                Text("Create and browse device playlists in Playlists. Imported music stays in Library.")
            } else if !canDownload, openServices != nil {
                Text("New Plex downloads are unavailable. Choose On this device in Connected Services to make playlists from files you own.")
            } else if !canDownload {
                Text("This study uses sample tracks. Offline copies are unavailable.")
            } else {
                Text("Open a Plex playlist and choose Download playlist. Its order and repeated songs stay in the saved copy, even if some Originals are unavailable.")
            }
        } actions: {
            GlassEffectContainer(spacing: 8) {
                VStack(spacing: 12) {
                    Button("Open Playlists", systemImage: "music.note.list", action: openPlaylists)
                        .buttonStyle(.glassProminent)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("offline.playlists.empty.openPlaylists")
                    if !canDownload, let openServices { OpenServicesButton(action: openServices) }
                    if isDeviceLibrary {
                        Button("Open Library", systemImage: "square.stack", action: openLibrary)
                            .buttonStyle(.glass)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("offline.playlists.empty.openLibrary")
                    }
                }
            }
        }
        .accessibilityIdentifier("offline.playlists.empty")
    }
}

private struct SavedPlaylistReadIssue: View {
    let model: AppModel
    let read: AppModel.DownloadedPlaylistsPresentation

    var body: some View {
        if let message = read.error {
            VStack(alignment: .leading, spacing: 8) {
                StatusMessage(title: message)
                if !model.musicNeedsReopen, !read.isRefreshing {
                    Button("Try again", systemImage: "arrow.clockwise") {
                        Task { await model.retrySavedPlaylistRead(read) }
                    }
                    .buttonStyle(.glass)
                    .frame(minHeight: 44)
                    .accessibilityHint("Checks the songs and playlists saved on this device.")
                    .accessibilityIdentifier("offline.playlists.retry")
                }
            }
        }
    }
}

private struct SavedPlaylistLibraryHeading: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Saved playlists").font(.title2.bold())
            Text("Your order. Your repeated favourites. Kept on this device.")
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct SavedPlaylistIndex: Sendable {
    struct Key: Equatable, Sendable {
        let context: AppModel.DownloadsContext?
        let readID: UUID?
        let isRefreshing: Bool
        let query: String
    }
    struct Row: Identifiable, Sendable {
        let snapshot: DownloadedPlaylistSnapshot
        let covers: [Track]
        var id: String { snapshot.id }
    }
    let key: Key
    let rows: [Row]

    @concurrent static func prepare(key: Key, snapshots: [DownloadedPlaylistSnapshot]) async -> Self {
        let query = MusicSearchQuery(key.query)
        var rows: [Row] = []
        for snapshot in snapshots {
            if Task.isCancelled { return Self(key: key, rows: []) }
            let matches = query.isEmpty || query.matches(playlistTitle: snapshot.collection.title)
                || snapshot.occurrences.contains { !Task.isCancelled && query.matches($0.track) }
            guard matches else { continue }
            var seen: Set<MediaID> = []
            let covers = snapshot.occurrences.lazy.map(\.track)
                .filter { seen.insert($0.id).inserted }.prefix(4)
            rows.append(Row(snapshot: snapshot, covers: Array(covers)))
        }
        rows.sort {
            if $0.snapshot.collection.savedAt != $1.snapshot.collection.savedAt {
                return $0.snapshot.collection.savedAt > $1.snapshot.collection.savedAt
            }
            return $0.id < $1.id
        }
        return Self(key: key, rows: rows)
    }
}

private struct SavedPlaylistCard: View {
    let model: AppModel
    let row: SavedPlaylistIndex.Row
    let context: AppModel.DownloadsContext
    let readID: UUID?
    let isRefreshing: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            SavedPlaylistCover(model: model, tracks: row.covers, context: context, readID: readID, isRefreshing: isRefreshing)
            Text(row.snapshot.collection.title)
                .font(.headline).foregroundStyle(.primary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(row.snapshot.availableOccurrenceCount) of \(row.snapshot.totalOccurrenceCount) entries downloaded")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(row.snapshot.collection.savedAt, style: .date)
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private struct SavedPlaylistCover: View {
    let model: AppModel
    let tracks: [Track]
    let context: AppModel.DownloadsContext
    let readID: UUID?
    let isRefreshing: Bool

    var body: some View {
        ZStack {
            ArtworkPlaceholder()
            if tracks.count >= 4 {
                Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                    GridRow {
                        SavedPlaylistArtwork(model: model, track: tracks[0], context: context, readID: readID, isRefreshing: isRefreshing)
                        SavedPlaylistArtwork(model: model, track: tracks[1], context: context, readID: readID, isRefreshing: isRefreshing)
                    }
                    GridRow {
                        SavedPlaylistArtwork(model: model, track: tracks[2], context: context, readID: readID, isRefreshing: isRefreshing)
                        SavedPlaylistArtwork(model: model, track: tracks[3], context: context, readID: readID, isRefreshing: isRefreshing)
                    }
                }
            } else if let track = tracks.first {
                SavedPlaylistArtwork(model: model, track: track, context: context, readID: readID, isRefreshing: isRefreshing)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 16))
        .accessibilityHidden(true)
    }
}

private struct SavedPlaylistArtwork: View {
    let model: AppModel
    let track: Track
    let context: AppModel.DownloadsContext
    let readID: UUID?
    let isRefreshing: Bool
    @State private var image: UIImage?
    @State private var loadedKey: Key?
    private struct Key: Equatable {
        let context: AppModel.DownloadsContext
        let track: Track
        let readID: UUID?
        let isRefreshing: Bool
    }

    var body: some View {
        let key = Key(context: context, track: track, readID: readID, isRefreshing: isRefreshing)
        ZStack {
            ArtworkPlaceholder()
            if loadedKey == key, context == model.downloadsContext,
               readID == model.downloadedPlaylists?.readID,
               isRefreshing == (model.downloadedPlaylists?.isRefreshing ?? false), let image {
                Image(uiImage: image).resizable().scaledToFit()
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .task(id: key) {
            image = nil; loadedKey = nil
            guard context == model.downloadsContext, !Task.isCancelled,
                  readID == model.downloadedPlaylists?.readID,
                  isRefreshing == (model.downloadedPlaylists?.isRefreshing ?? false) else { return }
            let data = await model.downloadedPlaylistArtworkData(for: track, context: context, pixels: 600)
            guard context == model.downloadsContext, !Task.isCancelled,
                  readID == model.downloadedPlaylists?.readID,
                  isRefreshing == (model.downloadedPlaylists?.isRefreshing ?? false) else { return }
            image = data.flatMap(UIImage.init(data:)); loadedKey = key
        }
    }
}

private struct DownloadedPlaylistDetail: View {
    let model: AppModel
    let collectionID: String
    let context: AppModel.DownloadsContext
    @State private var query = ""
    @State private var prepared: SavedPlaylistDetailIndex?
    @State private var confirmsRemoval = false

    var body: some View {
        let presentation = model.downloadedPlaylists
        let snapshot = presentation?.context == context ? presentation?.snapshots.first(where: { $0.id == collectionID }) : nil
        let key = SavedPlaylistDetailIndex.Key(context: context, collectionID: collectionID, readID: presentation?.readID, isRefreshing: presentation?.isRefreshing ?? false, query: query)
        let index = prepared?.key == key ? prepared : nil
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if context != model.downloadsContext {
                    ContentUnavailableView("Music source changed", systemImage: "person.crop.circle",
                        description: Text("Return to Downloads for the selected person’s saved music."))
                } else if model.musicNeedsReopen {
                    SavedMusicReopenNotice()
                } else if let snapshot {
                    SavedPlaylistDetailHeading(model: model, snapshot: snapshot, context: context, readID: key.readID, isRefreshing: key.isRefreshing)
                    SavedPlaylistDetailActions(model: model, snapshot: snapshot, context: context,
                        remove: { confirmsRemoval = true })
                    if let presentation, presentation.error != nil {
                        SavedPlaylistReadIssue(model: model, read: presentation)
                    } else if let notice = presentation?.playbackNotice, notice.collectionID == collectionID {
                        StatusMessage(title: notice.text)
                    }
                    if let operation = model.downloadedPlaylistOperation, operation.collectionID == collectionID {
                        SavedPlaylistActivity(model: model, operation: operation)
                    }
                    if let index {
                        ForEach(index.rows) { row in
                            SavedPlaylistOccurrenceRow(model: model, row: row) {
                                model.requestSavedPlaylist(snapshot, context: context, action: .play(startingAt: row.id))
                            }
                            .disabled(!model.acceptsSavedPlaylistActions(snapshot.id, context: context))
                        }
                        if index.rows.isEmpty, presentation?.canShowEmptyState == true {
                            if snapshot.occurrences.isEmpty {
                                ContentUnavailableView("An empty saved copy", systemImage: "music.note.list",
                                    description: Text("This playlist was empty when you saved it. Its capture is kept here."))
                            } else { ContentUnavailableView.search(text: query) }
                        }
                    } else { ProgressView("Preparing saved songs…") }
                } else if let presentation, presentation.error != nil {
                    SavedPlaylistReadIssue(model: model, read: presentation)
                } else if key.isRefreshing {
                    ProgressView("Opening saved playlist…")
                } else {
                    ContentUnavailableView("Saved copy unavailable", systemImage: "music.note.list",
                        description: Text("The saved copy may have been removed. Return to Downloads or refresh."))
                }
            }
            .padding(20).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
        }
        .navigationTitle(snapshot?.collection.title ?? "Saved playlist")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search songs in this saved copy")
        .task(id: key) {
            guard context == model.downloadsContext, let snapshot else { prepared = nil; return }
            let value = await SavedPlaylistDetailIndex.prepare(key: key, snapshot: snapshot)
            guard !Task.isCancelled, context == model.downloadsContext,
                  key.readID == model.downloadedPlaylists?.readID,
                  key.isRefreshing == (model.downloadedPlaylists?.isRefreshing ?? false), key.query == query else { return }
            prepared = value
        }
        .refreshable {
            await model.refreshDownloads(context: context)
            await model.refreshDownloadedPlaylists(context: context)
        }
        .confirmationDialog("Remove this saved copy?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("Remove saved copy", role: .destructive) {
                Task { await model.removeDownloadedPlaylist(collectionID: collectionID, context: context) }
            }
        } message: {
            Text("This removes the local playlist capture. Originals used by another saved collection or manual download stay protected. Your Plex playlist is unchanged.")
        }
        .onChange(of: model.downloadsContext) { _, _ in confirmsRemoval = false; prepared = nil }
        .onChange(of: model.musicNeedsReopen) { _, needsReopen in
            if needsReopen { confirmsRemoval = false; prepared = nil }
        }
        .accessibilityIdentifier("offline.playlist.detail")
    }
}

private struct SavedPlaylistDetailHeading: View {
    let model: AppModel
    let snapshot: DownloadedPlaylistSnapshot
    let context: AppModel.DownloadsContext
    let readID: UUID?
    let isRefreshing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SavedPlaylistCover(model: model, tracks: Array(snapshot.occurrences.prefix(4).map(\.track)), context: context, readID: readID, isRefreshing: isRefreshing)
                .frame(maxWidth: 280).frame(maxWidth: .infinity)
            Text(snapshot.collection.title).font(.title.bold()).fixedSize(horizontal: false, vertical: true)
            Label(provenance, systemImage: "internaldrive").font(.subheadline.weight(.semibold))
            Text("\(snapshot.availableOccurrenceCount) of \(snapshot.totalOccurrenceCount) entries downloaded")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(snapshot.collection.savedAt, format: .dateTime.day().month().year().hour().minute())
                .font(.caption).foregroundStyle(.secondary)
            Text("This is the playlist order you saved. Missing Originals stay visible; playback uses available downloads only.")
                .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var provenance: LocalizedStringKey {
        switch snapshot.collection.playlistOrigin {
        case .plex: "Saved from Plex"
        case .localPlaylist: "Saved from a local playlist"
        case nil: "Saved playlist"
        }
    }
}

private struct SavedPlaylistDetailActions: View {
    let model: AppModel
    let snapshot: DownloadedPlaylistSnapshot
    let context: AppModel.DownloadsContext
    let remove: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { SavedPlaylistPlayButton(model: model, snapshot: snapshot, context: context); menu }
            VStack(alignment: .leading, spacing: 12) { SavedPlaylistPlayButton(model: model, snapshot: snapshot, context: context); menu }
        }
    }

    private var menu: some View {
        Menu("Saved copy", systemImage: "ellipsis") {
            if !model.isPersonalQueue {
                Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    model.requestSavedPlaylist(snapshot, context: context, action: .append(playNext: true))
                }
                    .disabled(snapshot.availableOccurrenceIDs.isEmpty || !model.acceptsSavedPlaylistActions(snapshot.id, context: context))
                Button("Add to queue", systemImage: "text.badge.plus") {
                    model.requestSavedPlaylist(snapshot, context: context, action: .append(playNext: false))
                }
                    .disabled(snapshot.availableOccurrenceIDs.isEmpty || !model.acceptsSavedPlaylistActions(snapshot.id, context: context))
            } else {
                Text("Play downloads to start a new queue.")
            }
            if snapshot.id.hasPrefix("downloaded-playlist:"), case .plex = snapshot.collection.playlistOrigin {
                if model.canRequestOfflineOriginals {
                    Button("Retry Originals", systemImage: "arrow.clockwise") {
                        Task { await model.retryDownloadedPlaylist(collectionID: snapshot.id, context: context) }
                    }
                    .disabled(context.serverID == nil || context.libraryID == nil)
                }
                Button("Remove saved copy", systemImage: "trash", role: .destructive, action: remove)
            }
        }
        .buttonStyle(.glass).frame(minHeight: 44)
    }
}

private struct SavedPlaylistPlayButton: View {
    let model: AppModel
    let snapshot: DownloadedPlaylistSnapshot
    let context: AppModel.DownloadsContext
    var body: some View {
        Button("Play downloads", systemImage: "play.fill") {
            model.requestSavedPlaylist(snapshot, context: context, action: .play(startingAt: nil))
        }
        .buttonStyle(.glassProminent).frame(minHeight: 44)
        .disabled(snapshot.availableOccurrenceIDs.isEmpty || !model.acceptsSavedPlaylistActions(snapshot.id, context: context))
        .accessibilityHint("Uses available downloads in saved order, including repeated songs.")
    }
}

private struct SavedPlaylistDetailIndex: Sendable {
    struct Key: Equatable, Sendable {
        let context: AppModel.DownloadsContext
        let collectionID: String
        let readID: UUID?
        let isRefreshing: Bool
        let query: String
    }
    struct Row: Identifiable, Sendable {
        let occurrence: DownloadedPlaylistOccurrence
        let ordinal: Int
        let available: Bool
        var id: UUID { occurrence.id }
    }
    let key: Key
    let rows: [Row]
    @concurrent static func prepare(key: Key, snapshot: DownloadedPlaylistSnapshot) async -> Self {
        let query = MusicSearchQuery(key.query)
        let rows = snapshot.occurrences.enumerated().compactMap { ordinal, occurrence -> Row? in
            guard !Task.isCancelled, query.matches(occurrence.track) else { return nil }
            return Row(occurrence: occurrence, ordinal: ordinal + 1, available: snapshot.availableOccurrenceIDs.contains(occurrence.id))
        }
        return Self(key: key, rows: rows)
    }
}

private struct SavedPlaylistOccurrenceRow: View {
    var labels = SongLabelSettings()
    let model: AppModel
    let row: SavedPlaylistDetailIndex.Row
    let play: () -> Void
    var body: some View {
        let facts = labels.line(for: row.occurrence.track, model: model)
        Button(action: play) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(row.ordinal.formatted()).monospacedDigit().font(.caption).foregroundStyle(.secondary)
                    .frame(minWidth: 22, alignment: .trailing)
                VStack(alignment: .leading, spacing: 5) {
                    Text(row.occurrence.track.title).font(.body.weight(.medium)).foregroundStyle(.primary)
                    Text(row.occurrence.track.artist).font(.subheadline).foregroundStyle(.secondary)
                    if row.available { facts }
                    else { Text("Original unavailable on this device").font(.caption).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: row.available ? "arrow.down.circle" : "exclamationmark.circle").foregroundStyle(.secondary)
            }
            .padding(.vertical, 9).frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(!row.available)
        .accessibilityLabel(Text("Entry \(row.ordinal), \(row.occurrence.track.title), \(row.occurrence.track.artist)"))
        .accessibilityValue(row.available ? Text(verbatim: facts.spoken(after: String(localized: "Downloaded"))) : Text("Original unavailable"))
    }
}

private struct SavedPlaylistActivity: View {
    let model: AppModel
    let operation: AppModel.DownloadedPlaylistOperation
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(operation.title).font(.headline)
            Text(phaseTitle).font(.subheadline.weight(.semibold))
            if let message = operation.message { Text(message).font(.subheadline).foregroundStyle(.secondary) }
            Text("\(operation.outcomes.count) of \(operation.totalDistinctItems) Originals processed")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            if isActive {
                ProgressView()
                Button("Cancel saving", systemImage: "xmark.circle") { _ = model.cancelDownloadedPlaylist(operation: operation) }
                    .buttonStyle(.glass).frame(minHeight: 44)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
    }
    private var isActive: Bool {
        switch operation.phase {
        case .readingMembership, .savingSnapshot, .transferring, .savingArtwork: true
        case .cancellationRequested, .removing, .removed, .partial, .complete, .failed, .cancelled: false
        }
    }

    private var phaseTitle: LocalizedStringKey {
        switch operation.phase {
        case .readingMembership: "Reading playlist order…"
        case .savingSnapshot: "Saving your playlist…"
        case .transferring: "Keeping Originals…"
        case .savingArtwork: "Saving artwork…"
        case .cancellationRequested: "Finishing cancellation…"
        case .removing: "Removing saved copy…"
        case .removed: "Saved copy removed"
        case .partial: "Some Originals are unavailable"
        case .complete: "Saved copy complete"
        case .failed: "Saving couldn’t finish"
        case .cancelled: "Saving cancelled"
        }
    }
}
