import SwiftUI
import RevAMPedDomain
import DesignSystem
import LibraryStore

struct PlaylistsView: View {
    let model: AppModel
    let openServices: () -> Void
    @State private var showsLocalCollections = false

    var body: some View {
        let session = model.libraryPresentationID
        if model.isUsingDeviceLibrary {
            DevicePlaylistsView(model: model)
                .id(model.libraryPresentationID)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if let context = model.personalPlaylistContext {
                        NavigationLink {
                            PersonalPlaylistsView(model: model, context: context)
                                .id(context.presentationID)
                        } label: {
                            HStack(spacing: 16) {
                                Image(systemName: "music.note.list").font(.title2).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text("Personal playlists").font(.headline)
                                    Text("Imported songs and saved originals")
                                        .font(.subheadline).foregroundStyle(Prism.secondaryText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold))
                                    .accessibilityHidden(true)
                            }
                            .padding(16)
                            .background(.background, in: .rect(cornerRadius: 18))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("personal.open")
                    }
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
                    Text("Library playlists").font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    if model.selectedLibrary == nil && !model.isDesignStudy && !model.isLoading {
                        Text("Choose a library to see its playlists here.")
                            .foregroundStyle(Prism.secondaryText)
                        OpenServicesButton(action: openServices)
                    }
                    if model.musicNeedsReopen {
                        StatusMessage(title: AppModel.MusicPageAction.reopenMessage)
                    } else if let error = model.error ?? model.playlistRefreshMessage {
                        StatusMessage(title: error)
                    }
                    if model.isLoading { ProgressView("Loading playlists…") }
                    ForEach(model.libraryPlaylistChoices) { playlist in
                        NavigationLink {
                            PlaylistDetailView(model: model, playlist: playlist)
                        } label: {
                            PlaylistSummary(model: model, playlist: playlist)
                        }
                        .buttonStyle(.plain)
                    }
                    if !model.musicNeedsReopen && model.playlists.isEmpty && !model.isLoading && model.error == nil &&
                        model.playlistRefreshMessage == nil && (model.selectedLibrary != nil || model.isDesignStudy) {
                        ContentUnavailableView("No playlists yet", systemImage: "music.note.list", description: Text("Pull to refresh your library playlists."))
                    }
                    if !model.musicNeedsReopen, model.error != nil || model.playlistRefreshMessage != nil {
                        Button("Try again", systemImage: "arrow.clockwise") {
                            Task {
                                guard session == model.libraryPresentationID else { return }
                                await model.refresh()
                            }
                        }
                            .accessibilityIdentifier("playlists.retry")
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
                    model.requestPlayback(tracks, startingAtIndex: index, expectedContextID: session)
                }
            }
        }
    }
}

private struct PlaylistSummary: View {
    let model: AppModel
    let playlist: MusicPlaylist
    var loadedCover: Track?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 16))
        layout {
            if let cover = loadedCover ?? playlist.entries.first?.track,
               cover.id.account == model.accountID, cover.id.server == model.selectedServer?.id {
                CoverArt(model: model, track: cover, pixels: 240)
                    .frame(width: 76, height: 76)
            } else {
                Image(systemName: playlist.isSmart ? "line.3.horizontal.decrease.circle" : "music.note.list")
                    .font(.title)
                    .foregroundStyle(.white)
                    .frame(width: 76, height: 76)
                    .background { PrismArtworkField() }
                    .clipShape(.rect(cornerRadius: 12))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(playlist.title).font(.headline)
                if let count = playlist.totalCount {
                    Text("\(count) tracks").font(.subheadline).foregroundStyle(Prism.secondaryText)
                }
                if playlist.isSmart { Text("Smart playlist").font(.caption).foregroundStyle(Prism.secondaryText) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(.rect)
    }
}

struct PlaylistDetailView: View {
    let model: AppModel
    let playlist: MusicPlaylist
    @Environment(\.dismiss) private var dismiss
    @State private var retry = UUID()
    @State private var response: (request: Request, read: AppModel.PlaylistRead)?

    private struct Request: Equatable {
        let context: UUID
        let playlist: MusicPlaylist
        let retry: UUID
    }

    var body: some View {
        let request = Request(context: model.libraryPresentationID, playlist: playlist, retry: retry)
        let listed = model.stillLists(playlist)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if model.musicNeedsReopen {
                    StatusMessage(title: AppModel.MusicPageAction.reopenMessage)
                        .accessibilityIdentifier("playlist.detail.reopen")
                } else if !listed {
                    changed
                } else if let response, response.request == request {
                    switch response.read {
                    case .changed:
                        changed
                    case .failed(let message):
                        StatusMessage(title: message)
                        Button("Try again", systemImage: "arrow.clockwise") { retry = UUID() }
                            .accessibilityIdentifier("playlist.detail.retry")
                            .buttonStyle(.glass)
                        PlaylistDownloadControls(model: model, playlist: playlist, page: nil)
                    case .loaded(let page):
                        songs(page)
                    }
                } else {
                    ProgressView("Loading playlist…")
                }
            }
            .padding(24)
        }
        .background { PrismBackground() }
        .navigationTitle(listed ? playlist.title : "Playlist")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: request) {
            guard !Task.isCancelled, request.retry == retry,
                  request.context == model.libraryPresentationID else { return }
            response = nil
            let read = await model.loadPlaylist(playlist)
            guard !Task.isCancelled, request.retry == retry,
                  request.context == model.libraryPresentationID else { return }
            response = (request, read)
        }
        .task(id: model.downloadsContext) {
            guard let context = model.downloadsContext else { return }
            await model.refreshDownloadedPlaylists(context: context)
        }
    }

    private var changed: some View {
        ContentUnavailableView {
            Label("Playlist changed", systemImage: "music.note.list")
        } description: {
            Text("Return to Playlists and pull to refresh before choosing it again.")
        } actions: {
            Button("Back to Playlists") { dismiss() }
                .accessibilityIdentifier("playlist.detail.back")
        }
    }

    @ViewBuilder private func songs(_ page: AppModel.PlaylistPage) -> some View {
        PlaylistSummary(model: model, playlist: playlist, loadedCover: page.entries.first?.track)
        if !playlist.summary.isEmpty { Text(playlist.summary).foregroundStyle(Prism.secondaryText) }
        if let error = model.error { StatusMessage(title: error) }
        if !page.entries.isEmpty {
            Button("Play playlist", systemImage: "play.fill") {
                model.requestPlaylistPlayback(page)
            }
            .accessibilityIdentifier("playlist.detail.play")
            .buttonStyle(.glassProminent).controlSize(.large)
        }
        PlaylistDownloadControls(model: model, playlist: playlist, page: page)
        ForEach(page.entries.enumerated(), id: \.element.id) { index, entry in
            TrackRow(model: model, track: entry.track, isDownloaded: model.hasSavedOriginal(entry.track),
                     playlistPosition: (index + 1, page.entries.count)) {
                model.requestPlaylistPlayback(page, startingAt: entry)
            }
        }
        if page.entries.isEmpty {
            ContentUnavailableView("This playlist is empty", systemImage: "music.note.list")
        }
    }
}

/// Real foreground actions. Saved occurrence counts differ from unique Original transfer counts.
private struct PlaylistDownloadControls: View {
    let model: AppModel
    let playlist: MusicPlaylist
    let page: AppModel.PlaylistPage?

    private var snapshots: [DownloadedPlaylistSnapshot] {
        model.downloadedPlaylists?.snapshots.filter { $0.collection.playlistOrigin == .plex(playlist.id) } ?? []
    }
    private var operation: AppModel.DownloadedPlaylistOperation? {
        guard let operation = model.downloadedPlaylistOperation, operation.sourceID == playlist.id else { return nil }
        return operation
    }
    private var isBusy: Bool { model.transferSummary != nil }

    var body: some View {
        if let context = model.downloadsContext,
           (model.canRequestOfflineOriginals && page != nil) || !snapshots.isEmpty || operation != nil {
            VStack(alignment: .leading, spacing: 14) {
                if model.canRequestOfflineOriginals, let page {
                    Text("Keep this playlist").font(.headline)
                    Text("Download originals in the current order, including repeated songs. Retrying keeps this order.")
                        .font(.subheadline).foregroundStyle(Prism.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(snapshots.isEmpty ? "Download playlist" : "Save a new snapshot", systemImage: "arrow.down.circle") {
                        Task { await model.captureDownloadedPlaylist(page: page, context: context) }
                    }
                    .buttonStyle(.glass).controlSize(.large)
                    .disabled(isBusy)
                    .accessibilityIdentifier("playlist.download.capture")
                } else {
                    Text("Saved copies").font(.headline)
                }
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
        if model.canRequestOfflineOriginals {
            Button("Retry Originals", systemImage: "arrow.clockwise") {
                Task { await model.retryDownloadedPlaylist(collectionID: snapshot.id, context: context) }
            }
            .buttonStyle(.glass).disabled(isBusy)
        }
        Button("Remove saved copy", systemImage: "trash", role: .destructive) {
            Task { await model.removeDownloadedPlaylist(collectionID: snapshot.id, context: context) }
        }
        .buttonStyle(.glass).disabled(isBusy)
    }
}
