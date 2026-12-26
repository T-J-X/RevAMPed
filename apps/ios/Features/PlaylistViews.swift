import SwiftUI
import RevAMPedDomain
import DesignSystem
import LibraryStore

struct PlaylistsView: View {
    let model: AppModel
    @State private var showsLocalCollections = false

    var body: some View {
        if model.isLoadingDeviceLibrary || model.isUsingDeviceLibrary
            || (model.accountID == nil && model.musicImportError != nil) {
            DevicePlaylistsView(model: model)
                .id(model.libraryPresentationID)
        } else if model.accountID == nil {
            ContentUnavailableView("Your playlists belong here", systemImage: "music.note.list", description: Text("Connect with Plex from Listen to browse your playlists."))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    Button {
                        showsLocalCollections = true
                    } label: {
                        HStack(alignment: .top, spacing: 16) {
                            Image(systemName: "internaldrive").font(.title2)
                            VStack(alignment: .leading, spacing: 5) {
                                Text("On this device").font(.headline)
                                Text("Playlists, smart collections and bookmarks")
                                    .font(.subheadline).foregroundStyle(Prism.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold))
                        }
                        .padding(16)
                        .background(.background, in: .rect(cornerRadius: 18))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("collections.open")
                    Text("On Plex").font(.title2.bold())
                    if model.selectedServer == nil {
                        NavigationLink("Choose your Plex library") { SourceSelectionView(model: model) }
                    }
                    if let error = model.error { StatusMessage(title: error) }
                    if model.isLoading { ProgressView("Loading playlists…") }
                    ForEach(model.playlists) { playlist in
                        NavigationLink {
                            PlaylistDetailView(model: model, playlist: playlist)
                        } label: {
                            PlaylistSummary(playlist: playlist)
                        }
                        .buttonStyle(.plain)
                    }
                    if model.playlists.isEmpty && !model.isLoading && model.error == nil && model.selectedServer != nil {
                        ContentUnavailableView("No playlists yet", systemImage: "music.note.list", description: Text("Your Plex music playlists will appear here. Pull to refresh."))
                    }
                    if model.error != nil {
                        Button("Try again", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                            .buttonStyle(.glass)
                            .disabled(model.isLoading)
                    }
                }
                .padding(24)
            }
            .refreshable { await model.refresh() }
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .sheet(isPresented: $showsLocalCollections) {
                LocalCollectionsView(model: model.collection) { tracks, index in
                    await model.play(tracks, startingAtIndex: index)
                }
            }
        }
    }
}

private struct PlaylistSummary: View {
    let playlist: MusicPlaylist

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: playlist.isSmart ? "line.3.horizontal.decrease.circle" : "music.note.list")
                .font(.title)
                .foregroundStyle(Prism.azure)
                .frame(width: 70, height: 70)
                .background(.background, in: .rect(cornerRadius: 16))
            VStack(alignment: .leading, spacing: 6) {
                Text(playlist.title).font(.headline)
                if let count = playlist.totalCount {
                    Text("\(count) tracks").font(.subheadline).foregroundStyle(Prism.secondaryText)
                }
                if playlist.isSmart { Text("Smart playlist").font(.caption).foregroundStyle(Prism.secondaryText) }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").foregroundStyle(Prism.secondaryText)
        }
        .contentShape(.rect)
    }
}

struct PlaylistDetailView: View {
    let model: AppModel
    let playlist: MusicPlaylist
    @State private var entries: [PlaylistEntry] = []
    @State private var playingTracks: [Track] = []
    @State private var positions: [String: Int] = [:]
    @State private var downloadedIDs: Set<MediaID> = []
    @State private var isLoading = true

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                PlaylistSummary(playlist: playlist)
                if !playlist.summary.isEmpty { Text(playlist.summary).foregroundStyle(Prism.secondaryText) }
                if isLoading { ProgressView("Loading playlist…") }
                if let error = model.error { StatusMessage(title: error) }
                if !entries.isEmpty {
                    Button("Play playlist", systemImage: "play.fill") { Task { await model.play(playingTracks) } }
                        .buttonStyle(.glassProminent).controlSize(.large)
                }
                PlaylistDownloadControls(model: model, playlist: playlist)
                ForEach(entries) { entry in
                    TrackRow(model: model, track: entry.track, isDownloaded: downloadedIDs.contains(entry.track.id)) {
                        guard let index = positions[entry.id] else { return }
                        Task { await model.play(playingTracks, startingAtIndex: index) }
                    }
                }
                if entries.isEmpty && !isLoading && model.error == nil {
                    ContentUnavailableView("This playlist is empty", systemImage: "music.note.list")
                }
            }
            .padding(24)
        }
        .background { PrismBackground() }
        .navigationTitle(playlist.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: playlist.id) {
            isLoading = true
            let loaded = await model.loadPlaylist(playlist)
            guard !Task.isCancelled else { return }
            entries = loaded
            playingTracks = loaded.map(\.track)
            positions = Dictionary(loaded.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
            isLoading = false
        }
        .task(id: model.offlineTracks) { downloadedIDs = Set(model.offlineTracks.map(\.id)) }
        .task(id: model.downloadsContext) {
            guard let context = model.downloadsContext else { return }
            await model.refreshDownloadedPlaylists(context: context)
        }
    }
}

/// Real foreground actions. Saved occurrence counts differ from unique Original transfer counts.
private struct PlaylistDownloadControls: View {
    let model: AppModel
    let playlist: MusicPlaylist

    private var snapshots: [DownloadedPlaylistSnapshot] {
        model.downloadedPlaylists?.snapshots.filter { $0.collection.playlistOrigin == .plex(playlist.id) } ?? []
    }
    private var operation: AppModel.DownloadedPlaylistOperation? {
        guard let operation = model.downloadedPlaylistOperation, operation.sourceID == playlist.id else { return nil }
        return operation
    }
    private var isBusy: Bool { model.transferSummary != nil }

    var body: some View {
        if let context = model.downloadsContext {
            VStack(alignment: .leading, spacing: 14) {
                Text("Keep this playlist").font(.headline)
                Text("Save its current order and download Originals. Repeated songs stay in place; retry keeps the saved snapshot.")
                    .font(.subheadline).foregroundStyle(Prism.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Button(snapshots.isEmpty ? "Download playlist" : "Save a new snapshot", systemImage: "arrow.down.circle") {
                    Task { await model.captureDownloadedPlaylist(playlist, context: context) }
                }
                .buttonStyle(.glass).controlSize(.large)
                .disabled(isBusy)
                .accessibilityIdentifier("playlist.download.capture")
                if let operation {
                    PlaylistDownloadProgress(model: model, operation: operation, isBusy: isBusy)
                }
                if let error = model.downloadedPlaylists?.error { StatusMessage(title: error) }
                ForEach(snapshots) { snapshot in
                    SavedPlaylistDownloadRow(model: model, snapshot: snapshot, context: context, isBusy: isBusy)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .background(.background, in: .rect(cornerRadius: 20))
        }
    }
}

private struct PlaylistDownloadProgress: View {
    let model: AppModel
    let operation: AppModel.DownloadedPlaylistOperation
    let isBusy: Bool

    private var isActive: Bool {
        switch operation.phase {
        case .readingMembership, .savingSnapshot, .transferring, .savingArtwork, .cancellationRequested, .removing: isBusy
        case .removed, .partial, .complete, .failed, .cancelled: false
        }
    }
    private var phaseTitle: LocalizedStringKey {
        switch operation.phase {
        case .readingMembership: "Reading the complete playlist…"
        case .savingSnapshot: "Saving playlist order…"
        case .transferring: "Downloading Originals…"
        case .savingArtwork: "Saving artwork…"
        case .cancellationRequested: "Cancelling and finishing current work…"
        case .removing: "Removing this saved copy…"
        case .removed: "Saved copy removed"
        case .partial: "Saved with unavailable songs"
        case .complete: "Saved playlist is ready"
        case .failed: "This operation could not finish"
        case .cancelled: "Download cancelled"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isActive { ProgressView(phaseTitle) }
            else { Text(phaseTitle).font(.subheadline.weight(.semibold)) }
            if operation.totalDistinctItems > 0 {
                Text("\(operation.outcomes.count) of \(operation.totalDistinctItems) unique songs checked")
                    .font(.caption).foregroundStyle(Prism.secondaryText)
            }
            if let message = operation.message {
                Text(message).font(.subheadline).foregroundStyle(Prism.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isActive, operation.phase != .removing {
                Button("Cancel download", systemImage: "xmark") { _ = model.cancelDownloadedPlaylist(operation: operation) }
                    .buttonStyle(.glass)
                    .disabled(operation.phase == .cancellationRequested)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

private struct SavedPlaylistDownloadRow: View {
    let model: AppModel
    let snapshot: DownloadedPlaylistSnapshot
    let context: AppModel.DownloadsContext
    let isBusy: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Saved copy", systemImage: "internaldrive").font(.subheadline.weight(.semibold))
            Text(snapshot.collection.savedAt, style: .date).font(.caption).foregroundStyle(Prism.secondaryText)
            Text("\(snapshot.availableOccurrenceCount) of \(snapshot.totalOccurrenceCount) playlist entries available offline")
                .font(.subheadline).foregroundStyle(Prism.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { actions }
                VStack(alignment: .leading, spacing: 12) { actions }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var actions: some View {
        Button("Retry Originals", systemImage: "arrow.clockwise") {
            Task { await model.retryDownloadedPlaylist(collectionID: snapshot.id, context: context) }
        }
        .buttonStyle(.glass).disabled(isBusy)
        Button("Remove saved copy", systemImage: "trash", role: .destructive) {
            Task { await model.removeDownloadedPlaylist(collectionID: snapshot.id, context: context) }
        }
        .buttonStyle(.glass).disabled(isBusy)
    }
}
