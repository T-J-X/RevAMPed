import SwiftUI
import DesignSystem
import RevAMPedDomain
import LibraryStore

struct ListenView: View {
    let model: AppModel
    @Binding var showsPlayer: Bool
    let openServices: () -> Void

    var body: some View {
        if model.isUsingDeviceLibrary && !model.canUseSelectedLibrary {
            DeviceListeningRecovery(model: model)
        } else {
            ListeningLibraryContent(model: model, showsPlayer: $showsPlayer, openServices: openServices)
                .id(model.libraryPresentationID)
        }
    }
}

private struct ListeningLibraryContent: View {
    let model: AppModel
    @Binding var showsPlayer: Bool
    let openServices: () -> Void
    @Environment(MusicWindow.self) private var musicWindow
    @State private var catalog: ListeningCatalog?

    private var emptySelection: Bool {
        model.tracks.isEmpty && !model.isUsingDeviceLibrary && !model.isDesignStudy
            && model.selectedLibrary != nil && model.canUseSelectedLibrary
    }

    private var loading: Bool {
        model.isLoading || (emptySelection && (model.isRestoringLibrary || model.isUnlockingProfile))
    }

    var body: some View {
        let input = ListeningCatalogInput(contextID: model.libraryPresentationID, tracks: model.tracks,
                                          records: model.isUsingDeviceLibrary ? model.localMusicRecords : [])
        // Never display prepared albums from an earlier catalog or library lifetime.
        let prepared = catalog?.input == input ? catalog : nil
        let message = model.musicNeedsReopen ? AppModel.MusicPageAction.reopenMessage : model.error ?? model.musicRefreshMessage
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 0) {
                    ListeningHero(model: model, featured: prepared?.collections.first, showsPlayer: $showsPlayer)
                    if !model.tracks.isEmpty {
                        DailyListening(model: model)
                    }
                }
                if let message, !emptySelection { StatusMessage(title: message) }
                if loading { ProgressView("Loading your collection…") }
                if let prepared, !prepared.collections.isEmpty {
                    CollectionShelf(model: model, collections: prepared.collections)
                    if model.isUsingDeviceLibrary {
                        RecentlyAddedListening(model: model, records: prepared.recentlyAdded)
                    }
                } else if prepared == nil && !model.tracks.isEmpty {
                    ProgressView("Preparing your albums…")
                } else if model.isUsingDeviceLibrary && model.localMusicRecords.isEmpty {
                    DeviceListeningEmpty(model: model)
                } else if emptySelection {
                    if model.musicNeedsReopen {
                        SavedMusicReopenNotice()
                    } else if !loading {
                        emptyLibrary(message: message, contextID: input.contextID)
                    }
                } else if !loading && message == nil {
                    ContentUnavailableView("No albums to show", systemImage: "music.note")
                }
                if model.isUsingDeviceLibrary, let prepared {
                    DeviceListeningSummary(model: model, playableCount: prepared.playableCount)
                }
                // A storage or audio warning does not mean the catalogue failed.
                if !emptySelection, !model.musicNeedsReopen, model.error == nil, let issue = model.musicRefreshMessage {
                    Button("Try again", systemImage: "arrow.clockwise") {
                        Task {
                            guard !emptySelection, model.error == nil, model.musicRefreshMessage == issue else { return }
                            await refreshIfCurrent(input.contextID)
                        }
                    }
                    .accessibilityIdentifier("listen.retry")
                    .buttonStyle(.glass)
                    .disabled(!canRefresh(input.contextID))
                }
            }
            .padding(20)
        }
        .refreshable { await refreshIfCurrent(input.contextID) }
        .navigationBarTitleDisplayMode(.inline)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .task(id: input) {
            let prepared = await ListeningCatalog.prepare(input)
            guard !Task.isCancelled, model.libraryPresentationID == input.contextID,
                  model.tracks == input.tracks,
                  (model.isUsingDeviceLibrary ? model.localMusicRecords : []) == input.records else { return }
            catalog = prepared
        }
    }

    // A gesture can be delivered after this window leaves Listen or while
    // a cached selection is waiting for its own catalogue to be restored.
    private func canRefresh(_ contextID: UUID) -> Bool {
        musicWindow.destination == .listen && model.libraryPresentationID == contextID
            && model.canUseSelectedLibrary && !model.isDesignStudy && !model.isLoading
            && !model.isLoadingDeviceLibrary && !model.isRestoringLibrary && !model.isUnlockingProfile
    }

    private func refreshIfCurrent(_ contextID: UUID) async {
        guard !Task.isCancelled, canRefresh(contextID) else { return }
        await model.refresh()
    }

    private func canRecover(_ contextID: UUID) -> Bool {
        emptySelection && canRefresh(contextID)
    }

    private func emptyLibrary(message: String?, contextID: UUID) -> some View {
        let hasDownloads = !model.offlineTracks.isEmpty
        let refreshButton = Button("Refresh library", systemImage: "arrow.clockwise") {
            Task {
                guard canRecover(contextID) else { return }
                await model.refresh()
            }
        }
        .controlSize(.large)
        .accessibilityIdentifier(message == nil ? "listen.refresh" : "listen.retry")
        return ContentUnavailableView {
            if hasDownloads {
                Label("Listen offline", systemImage: "arrow.down.circle")
            } else {
                Label("No songs to show", systemImage: "music.note")
            }
        } description: {
            if let message {
                Text(message)
            } else if hasDownloads {
                Text("Browse your downloads, or refresh this library to look for more music.")
            } else {
                Text("Refresh to check for music, or choose another library in Settings → Connected Services.")
            }
        } actions: {
            GlassEffectContainer(spacing: 8) {
                VStack(spacing: 12) {
                    if hasDownloads {
                        Button("Open Downloads", systemImage: "arrow.down.circle") {
                            guard canRecover(contextID), !model.offlineTracks.isEmpty else { return }
                            musicWindow.show(.downloads)
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.large)
                        .accessibilityIdentifier("listen.downloads")
                        if !model.musicNeedsReopen { refreshButton.buttonStyle(.glass) }
                    } else if !model.musicNeedsReopen {
                        refreshButton.buttonStyle(.glassProminent)
                    }
                    OpenServicesButton {
                        guard canRecover(contextID) else { return }
                        openServices()
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("listen.library.empty")
    }
}

private struct ListeningCatalogInput: Hashable, Sendable {
    let contextID: UUID
    let tracks: [Track]
    let records: [LocalMusicRecord]
}

private struct ListeningCatalog: Sendable {
    let input: ListeningCatalogInput
    let collections: [TrackCollection]
    let recentlyAdded: [LocalMusicRecord]
    let playableCount: Int

    @concurrent static func prepare(_ input: ListeningCatalogInput) async -> Self {
        let grouped = await MusicCollectionIndex.collections(input.tracks, category: .albums)
        let recent = input.records.sorted {
            if $0.addedAt != $1.addedAt { return $0.addedAt > $1.addedAt }
            return $0.id.rawValue.uuidString < $1.id.rawValue.uuidString
        }
        return Self(input: input, collections: Array(grouped.prefix(12)), recentlyAdded: Array(recent.prefix(5)),
                    playableCount: input.records.count(where: \.isPlayable))
    }
}

private struct DeviceListeningRecovery: View {
    @Environment(MusicWindow.self) private var musicWindow
    let model: AppModel

    var body: some View {
        ContentUnavailableView {
            Label("Device library unavailable", systemImage: "externaldrive.badge.exclamationmark")
        } description: {
            Text(model.musicImportError ?? model.error ?? "Choose your device library again to check its saved originals.")
        } actions: {
            Button("Open device library", systemImage: "arrow.clockwise") {
                let onOpen = musicWindow.afterDeviceSelection()
                Task { await model.selectDeviceLibrary(onOpen: onOpen) }
            }
            .buttonStyle(.glass)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("listen.device.unavailable")
    }
}

private struct DeviceListeningSummary: View {
    @Environment(MusicWindow.self) private var musicWindow
    let model: AppModel
    let playableCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("On this device", systemImage: "iphone")
                .font(.headline)
            Text("\(playableCount) of \(model.localMusicRecords.count) songs available to play")
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.isImportingMusic || model.isCancellingMusicImport {
                ProgressView(model.isCancellingMusicImport ? "Finishing cancellation…" : "Importing music…")
                Text("Committed songs remain available. Open Library for import progress and results.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if model.musicImportBatch != nil {
                Text("Your import results are available in Library.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let error = model.musicImportError, error != model.error { StatusMessage(title: error) }
            if !model.localMusicRecords.isEmpty {
                Button("Open Library", systemImage: "square.stack") { musicWindow.show(.library) }
                    .buttonStyle(.glass)
                    .accessibilityHint("Browse saved originals, add music and review import results")
                    .accessibilityIdentifier("listen.device.library")
            }
        }
    }
}

private struct DeviceListeningEmpty: View {
    @Environment(MusicWindow.self) private var musicWindow
    let model: AppModel

    var body: some View {
        ContentUnavailableView {
            Label("Your music starts here", systemImage: "music.note")
        } description: {
            Text("Add music in Library to hear your saved originals on this device. Your source files stay unchanged.")
        } actions: {
            Button("Open Library", systemImage: "plus") { musicWindow.show(.library) }
                .buttonStyle(.glass)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("listen.device.empty")
    }
}

private struct RecentlyAddedListening: View {
    let model: AppModel
    let records: [LocalMusicRecord]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recently added on this device").font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            ForEach(records) { record in
                DeviceListeningTrack(model: model, record: record)
            }
        }
    }
}

private struct DeviceListeningTrack: View {
    var labels = SongLabelSettings()
    let model: AppModel
    let record: LocalMusicRecord

    var body: some View {
        let track = record.track
        let canPlay = model.canPlay(track)
        let contextID = model.libraryPresentationID
        Button {
            model.requestPlayback([track], expectedContextID: contextID)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                CoverArt(model: model, track: track, pixels: 160).frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title).font(.body.weight(.medium)).foregroundStyle(.primary)
                    Text(track.artist).font(.subheadline).foregroundStyle(.secondary)
                    if !canPlay {
                        Text(record.availability == .removed ? "Original removed" : "Original unavailable")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        labels.line(for: track, inspected: record.sourceFormat)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: canPlay ? "play.fill" : "exclamationmark.circle")
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!canPlay)
        .accessibilityIdentifier("listen.device.track.\(record.id.rawValue.uuidString)")
    }
}

private struct ListeningHero: View {
    let model: AppModel
    let featured: TrackCollection?
    @Binding var showsPlayer: Bool
    @State private var availableWidth = 0.0
    @State private var isVisible = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if let track = model.currentTrack ?? featured?.tracks.first {
            let contextID = model.libraryPresentationID
            let revision = model.playback.queueRevisionID
            let isWide = horizontalSizeClass == .regular
            let usesHorizontalLayout = !dynamicTypeSize.isAccessibilitySize && availableWidth >= (isWide ? 620 : 440)
            let artworkWidth = dynamicTypeSize.isAccessibilitySize ? 140.0
                : usesHorizontalLayout ? (isWide ? 280.0 : 164.0)
                : min(240, max(140, availableWidth - (isWide ? 64 : 40)))
            VStack(alignment: .leading, spacing: 18) {
                Text(model.currentTrack == nil ? "From your library" : model.isPlaying ? "Playing now" : "Continue listening")
                    .font(.subheadline.weight(.medium))
                let layout = usesHorizontalLayout
                    ? AnyLayout(HStackLayout(alignment: .center, spacing: isWide ? 36 : 20))
                    : AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
                layout {
                    Button {
                        guard contextID == model.libraryPresentationID, revision == model.playback.queueRevisionID else { return }
                        if model.currentTrack != nil { showsPlayer = true }
                        else if let featured, let work = model.requestPlayback(featured.tracks.filter(model.canPlay),
                                                                              expectedContextID: contextID) {
                            Task {
                                if await work.value, isVisible, contextID == model.libraryPresentationID {
                                    showsPlayer = true
                                }
                            }
                        }
                    } label: {
                        CoverArt(model: model, track: track, pixels: 900)
                            .frame(width: artworkWidth)
                            .shadow(color: .black.opacity(0.32), radius: 16, x: 0, y: 12)
                    }
                    .buttonStyle(.plain)
                    .disabled(model.currentTrack == nil && featured?.tracks.contains(where: model.canPlay) != true)
                    .accessibilityLabel(model.currentTrack == nil ? "Play \(track.album)" : "Open Now Playing")
                    ListeningHeroCaption(model: model, track: track, featured: featured)
                        .frame(maxWidth: horizontalSizeClass == .regular ? 420 : .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(horizontalSizeClass == .regular ? 32 : 20)
            .foregroundStyle(.white)
            .background { PrismArtworkField() }
            .clipShape(.rect(cornerRadius: 28))
            .environment(\.colorScheme, .dark)
            .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { availableWidth = $0 }
            .onAppear { isVisible = true }
            .onDisappear { isVisible = false }
        }
    }
}

private struct ListeningHeroCaption: View {
    let model: AppModel
    let track: Track
    let featured: TrackCollection?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.currentTrack == nil ? track.album : track.title)
                .font(horizontalSizeClass == .regular ? .largeTitle.weight(.semibold) : .title2.weight(.semibold))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
            Text(track.artist)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)
            if horizontalSizeClass == .regular && model.currentTrack != nil {
                Text(track.album).font(.subheadline).foregroundStyle(.white.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HeroPlayButton(model: model, featured: featured).padding(.top, 6)
            if model.isUsingDeviceLibrary {
                if model.currentTrack != nil && !model.canPlay(track) && !model.isPlaying {
                    Text("This original is unavailable. Open Library to review it.")
                        .font(.footnote).foregroundStyle(.white.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                } else if model.currentTrack == nil, let featured {
                    let availableCount = featured.tracks.filter(model.canPlay).count
                    if availableCount != featured.tracks.count {
                        Text("\(availableCount) of \(featured.tracks.count) songs available in this album. Playback skips unavailable originals.")
                            .font(.footnote).foregroundStyle(.white.opacity(0.92))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

private struct HeroPlayButton: View {
    let model: AppModel
    let featured: TrackCollection?

    var body: some View {
        let contextID = model.libraryPresentationID
        let revision = model.playback.queueRevisionID
        let canStart = model.playback.currentEntry.map(model.canControl)
            ?? (featured?.tracks.contains(where: model.canPlay) == true)
        Button(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause.fill" : "play.fill") {
            guard contextID == model.libraryPresentationID, revision == model.playback.queueRevisionID else { return }
            if model.currentTrack != nil {
                guard model.isPlaying || canStart else { return }
                model.togglePlayback()
            } else if let featured {
                model.requestPlayback(featured.tracks.filter(model.canPlay), expectedContextID: contextID)
            }
        }
        .font(.headline)
        .buttonStyle(.glassProminent)
        .tint(.white)
        .foregroundStyle(.black)
        .controlSize(.large)
        .disabled(!model.isPlaying && !canStart)
    }
}

private struct CollectionShelf: View {
    @Environment(MusicWindow.self) private var musicWindow
    let model: AppModel
    let collections: [TrackCollection]
    @ScaledMetric(relativeTo: .body) private var sleeveWidth = 142.0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            layout {
                Text("Your albums").font(.title2.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if !dynamicTypeSize.isAccessibilitySize { Spacer() }
                Button { musicWindow.show(.library) } label: {
                    Text("See all")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 18) {
                    ForEach(collections) { collection in
                        NavigationLink {
                            CollectionDetailView(model: model, collection: collection)
                        } label: {
                            CollectionTile(model: model, collection: collection).frame(width: min(sleeveWidth, 260))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, 8)
            }
            .scrollIndicators(.hidden)
            .contentMargins(.trailing, 2)
        }
    }
}

/// An unconfirmed local write says nothing about the number or size of
/// saved songs. Do not offer setup or a network retry for this state.
struct SavedMusicReopenNotice: View {
    var body: some View {
        ContentUnavailableView("Saved music needs a check", systemImage: "externaldrive.badge.exclamationmark",
            description: Text(AppModel.MusicPageAction.reopenMessage))
            .accessibilityIdentifier("offline.reopen")
    }
}

struct DownloadsView: View {
    let model: AppModel
    let openServices: () -> Void
    @State private var showsPlaylists = false

    var body: some View {
        if model.musicNeedsReopen {
            SavedMusicReopenNotice()
        } else {
            browser
        }
    }

    private var browser: some View {
        VStack(spacing: 0) {
            Picker("Browse downloads", selection: $showsPlaylists) {
                Text("Music").tag(false)
                Text("Playlists").tag(true)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .accessibilityIdentifier("offline.destination")
            if showsPlaylists {
                DownloadedPlaylistLibrary(model: model, openServices: openServices)
                    .id(model.libraryPresentationID)
            } else {
                CollectionBrowser(model: model, tracks: model.offlineTracks, offline: true, openServices: openServices)
            }
        }
    }
}

struct OfflineLibraryHeader: View {
    let model: AppModel
    @State private var showsTransfers = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("On this device")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Prism.actionTint)
                    Text("Your offline library")
                        .font(.system(.title, design: .default, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("offline.header")
                    if model.offlineTracks.isEmpty {
                        Text(model.canRequestOfflineOriginals ? "Download your music to listen offline." : "Saved music from this library appears here.")
                            .foregroundStyle(Prism.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if model.offlineTracks.count == 1 {
                        Text("1 track kept on this device.")
                            .foregroundStyle(Prism.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("\(model.offlineTracks.count) tracks kept on this device.")
                            .foregroundStyle(Prism.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(Prism.actionTint)
                        .accessibilityHidden(true)
                }
            }
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Label(model.downloadedBytes.formatted(.byteCount(style: .file)), systemImage: "internaldrive")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(Prism.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Storage used by downloads")
                    .accessibilityValue(model.downloadedBytes.formatted(.byteCount(style: .file)))
                    .accessibilityIdentifier("offline.storage")
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 8) }
                Button("Transfers", systemImage: "arrow.down.circle") { showsTransfers = true }
                    .frame(minHeight: 44)
                    .buttonStyle(.glass)
                    .accessibilityHint("Shows download activity and messages.")
                    .accessibilityIdentifier("offline.transfers.open")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("offline.libraryHeader")
        .sheet(isPresented: $showsTransfers) { TransfersView(model: model) }
    }
}

private struct TransfersView: View {
    @Environment(MusicWindow.self) private var musicWindow
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var prepared: PreparedHistory?
    @State private var action: ActionState?
    @State private var openingScope: OpeningScope?
    @State private var visibleLimit = 40

    var body: some View {
        let input = ModelSnapshot(presentationID: model.libraryPresentationID,
            context: model.downloadsContext, downloads: model.downloadsSnapshot,
            operation: model.downloadOperation, error: model.error)
        let scope = OpeningScope(context: input.context, presentationID: input.presentationID)
        let history = prepared?.context == input.context && prepared?.readID == input.downloads?.readID
            ? prepared : nil
        let scopedAction = action?.context == input.context ? action : nil
        let requestedLimit = visibleLimit
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if let openingScope, openingScope != scope {
                        ContentUnavailableView("Music source changed", systemImage: "square.stack",
                            description: Text("Reopen Transfers from the selected source."))
                    } else if model.musicNeedsReopen {
                        SavedMusicReopenNotice()
                    } else if let context = input.context {
                        if let operation = input.operation {
                            CurrentOperation(operation: operation) {
                                requestCancellation(operation, presentationID: input.presentationID)
                            }
                        } else {
                            Label("No current download", systemImage: "arrow.down.circle")
                                .font(.headline)
                                .accessibilityIdentifier("transfers.current.idle")
                        }
                        if let notice = scopedAction?.notice {
                            Text(notice.text)
                                .foregroundStyle(Prism.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("transfers.action.notice")
                        }
                        if let error = input.error { StatusMessage(title: error) }
                        ActivityControls(refresh: {
                            Task { await refresh(context, presentationID: input.presentationID) }
                        }, openLibrary: { openLibrary(context, presentationID: input.presentationID) })
                        if input.downloads == nil {
                            LoadingHistory()
                        } else if let history {
                            if history.rows.isEmpty {
                                ContentUnavailableView("No saved transfers", systemImage: "arrow.down.circle",
                                    description: Text(model.canRequestOfflineOriginals
                                        ? "Start an original download from a Plex song’s actions menu."
                                        : "New Plex downloads are unavailable. Imported music plays offline in Library."))
                                    .accessibilityIdentifier("transfers.history.empty")
                            } else {
                                HistoryHeading()
                                ForEach(history.rows) { row in
                                    HistoryRow(row: row,
                                        canRetry: model.canRetryDownload(jobID: row.id, context: context),
                                        pending: scopedAction?.pendingJobID == row.id,
                                        serialBusy: input.operation != nil || scopedAction?.pendingJobID != nil,
                                        retry: {
                                            requestRetry(row.id, context: context, presentationID: input.presentationID)
                                        })
                                }
                                HistoryPaging(shown: history.rows.count, total: history.orderedJobs.count,
                                    loadingMore: history.rows.count < min(requestedLimit, history.orderedJobs.count)) {
                                    guard context == model.downloadsContext,
                                          input.presentationID == model.libraryPresentationID,
                                          history.readID == model.downloadsSnapshot?.readID,
                                          openingScope == nil || openingScope == scope else { return }
                                    visibleLimit = min(history.orderedJobs.count, requestedLimit + 40)
                                }
                            }
                        } else {
                            LoadingHistory()
                        }
                    } else {
                        ContentUnavailableView("Transfers unavailable", systemImage: "arrow.down.circle",
                            description: Text("Open Connected Services in Settings to review your library. Imported music stays in Library."))
                            .accessibilityIdentifier("transfers.context.unavailable")
                        Button(action: { openLibrary(input.context, presentationID: input.presentationID) }) {
                            Label("Open Library", systemImage: "square.stack")
                                .frame(minHeight: 44).contentShape(.rect)
                        }
                        .buttonStyle(.glass)
                    }
                }
                .padding(24)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .refreshable {
                if let context = input.context { await refresh(context, presentationID: input.presentationID) }
            }
            .navigationTitle("Transfers")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityIdentifier("transfers.done")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task(id: scope) {
            if let openingScope, openingScope != scope {
                action = nil
                prepared = nil
                visibleLimit = 40
                dismiss()
                return
            }
            if openingScope == nil { openingScope = scope }
            if action?.context != input.context { action = nil }
            if prepared?.context != input.context { prepared = nil }
            if let context = input.context { await refresh(context, presentationID: input.presentationID) }
        }
        .task(id: PreparationID(context: input.context, readID: input.downloads?.readID, limit: requestedLimit)) {
            guard let downloads = input.downloads, !Task.isCancelled else { return }
            guard let result = try? await PreparedHistory.prepare(downloads,
                previous: prepared, limit: requestedLimit) else { return }
            guard !Task.isCancelled, downloads.context == model.downloadsContext,
                  downloads.readID == model.downloadsSnapshot?.readID,
                  input.presentationID == model.libraryPresentationID,
                  openingScope == nil || openingScope == scope else { return }
            prepared = result
        }
        .onChange(of: scope) { _, _ in
            action = nil
            prepared = nil
            visibleLimit = 40
            dismiss()
        }
    }

    private func refresh(_ context: AppModel.DownloadsContext, presentationID: UUID) async {
        guard context == model.downloadsContext, !model.musicNeedsReopen, !Task.isCancelled,
              presentationID == model.libraryPresentationID,
              openingScope == nil || openingScope == OpeningScope(context: context, presentationID: presentationID) else { return }
        await model.refreshDownloads(context: context)
    }

    private func openLibrary(_ context: AppModel.DownloadsContext?, presentationID: UUID) {
        guard context == model.downloadsContext,
              presentationID == model.libraryPresentationID,
              openingScope == nil || openingScope == OpeningScope(context: context, presentationID: presentationID) else { return }
        musicWindow.show(.library)
        dismiss()
    }

    private func requestCancellation(_ operation: AppModel.DownloadOperationSnapshot, presentationID: UUID) {
        guard operation.context == model.downloadsContext,
              presentationID == model.libraryPresentationID,
              openingScope == nil || openingScope == OpeningScope(context: operation.context, presentationID: presentationID) else { return }
        // Bool acknowledges the request only. The model publishes the current phase.
        if !model.cancelDownload(operation: operation) {
            action = ActionState(context: operation.context,
                pendingJobID: action?.context == operation.context ? action?.pendingJobID : nil,
                notice: .operationChanged)
        }
    }

    private func requestRetry(_ jobID: UUID, context: AppModel.DownloadsContext, presentationID: UUID) {
        guard context == model.downloadsContext,
              presentationID == model.libraryPresentationID,
              openingScope == nil || openingScope == OpeningScope(context: context, presentationID: presentationID) else { return }
        guard action?.context != context || action?.pendingJobID == nil,
              model.canRetryDownload(jobID: jobID, context: context) else {
            action = ActionState(context: context,
                pendingJobID: action?.context == context ? action?.pendingJobID : nil, notice: .retryChanged)
            return
        }
        action = ActionState(context: context, pendingJobID: jobID, notice: nil)
        // This unstructured command is deliberately not tied to sheet disappearance.
        // Before admission, both the opening context and genuine saved-job ID are rechecked.
        Task {
            defer {
                if context == model.downloadsContext, presentationID == model.libraryPresentationID,
                   action?.context == context, action?.pendingJobID == jobID {
                    action = ActionState(context: context, pendingJobID: nil, notice: action?.notice)
                }
            }
            guard !Task.isCancelled, context == model.downloadsContext,
                  presentationID == model.libraryPresentationID,
                  model.canRetryDownload(jobID: jobID, context: context) else {
                if context == model.downloadsContext, presentationID == model.libraryPresentationID {
                    action = ActionState(context: context, pendingJobID: jobID, notice: .retryChanged)
                }
                return
            }
            await model.retryDownload(jobID: jobID, context: context)
            // A Void return is not a success receipt. Read the facade's genuine result.
            await refresh(context, presentationID: presentationID)
        }
    }

    private struct ModelSnapshot {
        let presentationID: UUID
        let context: AppModel.DownloadsContext?
        let downloads: AppModel.DownloadsSnapshot?
        let operation: AppModel.DownloadOperationSnapshot?
        let error: String?
    }

    private struct PreparationID: Equatable {
        let context: AppModel.DownloadsContext?
        let readID: UUID?
        let limit: Int
    }

    private struct OpeningScope: Equatable {
        let context: AppModel.DownloadsContext?
        let presentationID: UUID
    }

    private struct ActionState {
        let context: AppModel.DownloadsContext
        let pendingJobID: UUID?
        let notice: Notice?
    }

    private enum Notice {
        case operationChanged, retryChanged
        var text: LocalizedStringKey {
            switch self {
            case .operationChanged: "The download changed before this cancellation request. Refresh to see its current state."
            case .retryChanged: "This retry is not available now. Refresh Transfers, or open the song’s original library."
            }
        }
    }

    private struct PreparedHistory: Sendable {
        let context: AppModel.DownloadsContext
        let readID: UUID
        let orderedJobs: [DownloadJob]
        let listedIDs: Set<MediaID>
        let rows: [Row]

        @concurrent static func prepare(_ snapshot: AppModel.DownloadsSnapshot,
            previous: Self?, limit: Int) async throws -> Self {
            try Task.checkCancellation()
            let reusable = previous?.context == snapshot.context && previous?.readID == snapshot.readID
                ? previous : nil
            let listedIDs: Set<MediaID>
            let jobs: [DownloadJob]
            if let reusable {
                listedIDs = reusable.listedIDs
                jobs = reusable.orderedJobs
            } else {
                var ids = Set<MediaID>()
                for (offset, record) in snapshot.records.enumerated() {
                    if offset.isMultiple(of: 128) { try Task.checkCancellation() }
                    ids.insert(record.id)
                }
                listedIDs = ids
                var comparisons = 0
                jobs = try snapshot.jobs.sorted {
                    comparisons += 1
                    if comparisons.isMultiple(of: 128) { try Task.checkCancellation() }
                    if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                    return $0.id.uuidString < $1.id.uuidString
                }
            }
            let count = min(max(0, limit), jobs.count)
            var rows = Array((reusable?.rows ?? []).prefix(count))
            rows.reserveCapacity(count)
            for job in jobs[rows.count..<count] {
                try Task.checkCancellation()
                rows.append(Row(id: job.id, title: job.track.title, artist: job.track.artist, state: job.state,
                    receivedBytes: job.bytesReceived, expectedBytes: job.expectedBytes,
                    message: job.message, createdAt: job.createdAt, copyListed: listedIDs.contains(job.track.id)))
            }
            try Task.checkCancellation()
            return Self(context: snapshot.context, readID: snapshot.readID,
                orderedJobs: jobs, listedIDs: listedIDs, rows: rows)
        }
    }

    private struct Row: Identifiable, Sendable {
        let id: UUID
        let title: String
        let artist: String
        let state: DownloadState
        let receivedBytes: Int64
        let expectedBytes: Int64?
        let message: String?
        let createdAt: Date
        let copyListed: Bool
    }

    private struct CurrentOperation: View {
        let operation: AppModel.DownloadOperationSnapshot
        let cancel: () -> Void

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                Label("Current download", systemImage: "arrow.down.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Prism.actionTint)
                Text(operation.title)
                    .font(.system(.title2, design: .default, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(phaseTitle).font(.headline).fixedSize(horizontal: false, vertical: true)
                if case .transferringOrVerifying = operation.phase, let fraction = operation.fraction {
                    ProgressView(value: fraction)
                        .tint(Prism.actionTint)
                        .accessibilityLabel("Original bytes received")
                } else {
                    ProgressView().accessibilityLabel(phaseTitle)
                }
                ByteDetail(received: operation.receivedBytes, expected: operation.expectedBytes)
                if case .cancellationRequested = operation.phase {
                    Text("Cancellation requested. Copies already in Downloads are kept.")
                        .foregroundStyle(Prism.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Keep RevAMPed open until this foreground download finishes. Closing Transfers leaves it running.")
                        .foregroundStyle(Prism.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if canRequestCancellation {
                    Button(action: cancel) {
                        Label("Cancel download", systemImage: "xmark.circle")
                            .frame(minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.glass)
                    .accessibilityHint("Requests cancellation. Copies already kept are preserved.")
                    .accessibilityIdentifier("transfers.current.cancel")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("transfers.current")
        }

        private var phaseTitle: LocalizedStringKey {
            switch operation.phase {
            case .requestingOriginal: "Requesting Original"
            case .transferringOrVerifying: "Receiving and verifying Original"
            case .savingArtwork: "Saving artwork"
            case .cancellationRequested: "Cancellation requested"
            }
        }

        private var canRequestCancellation: Bool {
            switch operation.phase {
            case .requestingOriginal, .transferringOrVerifying: true
            case .savingArtwork, .cancellationRequested: false
            }
        }
    }

    private struct ActivityControls: View {
        let refresh: () -> Void
        let openLibrary: () -> Void
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize

        var body: some View {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                : AnyLayout(HStackLayout(spacing: 12))
            GlassEffectContainer(spacing: 12) {
                layout {
                    Button(action: refresh) {
                        Label("Refresh", systemImage: "arrow.clockwise")
                            .frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.glass)
                    .accessibilityHint("Refreshes transfers for the selected Plex profile.")
                    .accessibilityIdentifier("transfers.refresh")
                    Button(action: openLibrary) {
                        Label("Open Library", systemImage: "square.stack")
                            .frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("transfers.library")
                }
            }
            .accessibilityElement(children: .contain)
        }
    }

    private struct LoadingHistory: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                ProgressView("Loading saved transfers")
                Text("Refresh if saved transfers do not appear.")
                    .foregroundStyle(Prism.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("transfers.history.loading")
        }
    }

    private struct HistoryHeading: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                Text("Saved transfers").font(.title3.weight(.bold))
                Text("States reflect the last refresh. A completed transfer may no longer be in Downloads.")
                    .foregroundStyle(Prism.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .contain)
        }
    }

    private struct HistoryPaging: View {
        let shown: Int
        let total: Int
        let loadingMore: Bool
        let showMore: () -> Void

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text("Showing \(shown) of \(total) transfers")
                    .font(.footnote).monospacedDigit().foregroundStyle(Prism.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if loadingMore {
                    ProgressView("Loading more transfers")
                } else if shown < total {
                    Button(action: showMore) {
                        Label("Show More", systemImage: "chevron.down")
                            .frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.glass)
                    .accessibilityHint("Shows up to 40 more saved transfers.")
                    .accessibilityIdentifier("transfers.history.more")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("transfers.history.count")
        }
    }

    private struct HistoryRow: View {
        let row: Row
        let canRetry: Bool
        let pending: Bool
        let serialBusy: Bool
        let retry: () -> Void

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                Divider()
                Label(stateTitle, systemImage: stateSymbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Prism.secondaryText)
                Text(row.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                Text(row.artist).font(.subheadline).foregroundStyle(Prism.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Started \(row.createdAt, format: .dateTime.year().month(.abbreviated).day().hour().minute())")
                    .font(.footnote).foregroundStyle(Prism.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                ByteDetail(received: row.receivedBytes, expected: row.expectedBytes)
                if row.copyListed {
                    Text("In Downloads")
                        .font(.footnote)
                        .foregroundStyle(Prism.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                } else if row.state == .ready {
                    Text("Not in Downloads at last refresh")
                        .font(.footnote)
                        .foregroundStyle(Prism.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let message = row.message, !message.isEmpty {
                    Text(message).foregroundStyle(Prism.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if needsRetry {
                    if pending {
                        ProgressView("Requesting retry")
                    } else if serialBusy {
                        Text("Retry after the current download finishes.")
                            .foregroundStyle(Prism.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if canRetry {
                        Button(action: retry) {
                            Label("Retry Original", systemImage: "arrow.clockwise")
                                .frame(minHeight: 44).contentShape(.rect)
                        }
                        .buttonStyle(.glass)
                        .accessibilityHint("Requests the Original again. This does not resume the previous transfer.")
                        .accessibilityIdentifier("transfers.job.retry.\(row.id.uuidString)")
                    } else {
                        Text("To retry, open Library and load this song from its original source, then refresh Transfers.")
                            .foregroundStyle(Prism.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("transfers.job.\(row.id.uuidString)")
        }

        private var needsRetry: Bool { row.state == .failed || row.state == .cancelled }
        private var stateTitle: LocalizedStringKey {
            switch row.state {
            case .queued: "Last saved: queued"
            case .downloading: "Last saved: downloading"
            case .verifying: "Last saved: verifying"
            case .ready: "Completed transfer"
            case .failed: "Transfer failed"
            case .cancelled: "Cancellation recorded"
            }
        }
        private var stateSymbol: String {
            switch row.state {
            case .queued: "clock"
            case .downloading: "arrow.down.circle"
            case .verifying: "checkmark.shield"
            case .ready: "checkmark.circle"
            case .failed: "exclamationmark.triangle"
            case .cancelled: "xmark.circle"
            }
        }
    }

    private struct ByteDetail: View {
        let received: Int64
        let expected: Int64?

        var body: some View {
            Group {
                if let expected, expected > 0 {
                    Text("\(received, format: .byteCount(style: .file)) of \(expected, format: .byteCount(style: .file)) received")
                } else {
                    Text("\(received, format: .byteCount(style: .file)) received; total unknown")
                }
            }
            .font(.callout)
            .monospacedDigit()
            .foregroundStyle(Prism.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct MusicSearchView: View {
    @Environment(MusicWindow.self) private var musicWindow
    let model: AppModel
    @State private var query = ""
    @State private var onlyDownloads = false
    @State private var onlyAvailableOriginals = false
    @State private var prepared: PreparedSearchResults?
    @State private var searchIndex = MusicSearchIndex()
    @State private var mountID: UUID?
    @State private var playTask: Task<Void, Never>?
    @State private var playActionID: UUID?
    @State private var actionError: String?

    var body: some View {
        let input = searchInput
        let mount = mountID
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if input.isDevice {
                    Toggle("Available originals only", isOn: $onlyAvailableOriginals)
                    Text("Search imported originals on this device. Unavailable references remain in your library.")
                        .font(.footnote).foregroundStyle(.primary)
                } else if input.isReady && !input.isOpeningDevice {
                    Toggle("Downloaded music only", isOn: $onlyDownloads)
                        .accessibilityIdentifier("search.downloadedOnly")
                    Text(input.usesDownloads ? "Search music downloaded to this device." : "Search tracks, albums and artists already loaded from your library.")
                        .font(.footnote).foregroundStyle(.primary)
                }
                if let error = model.error { StatusMessage(title: error) }
                if let error = model.musicImportError, input.isDevice || input.isOpeningDevice || !input.isReady {
                    StatusMessage(title: error)
                }
                if let actionError {
                    StatusMessage(title: actionError)
                    Button("Open Library", systemImage: "music.note.house") { openLibrary(context: input.context, mount: mount) }
                }
                if input.isOpeningDevice {
                    ProgressView("Opening imported music…")
                } else if !input.isReady {
                    ContentUnavailableView("Choose your music library", systemImage: "music.note.house", description: Text("Open Library to choose a source or recover your imported originals."))
                    Button("Open Library", systemImage: "music.note.house") { openLibrary(context: input.context, mount: mount) }
                } else if input.isDevice && model.tracks.isEmpty {
                    ContentUnavailableView("No imported originals", systemImage: "music.note", description: Text("Add music in Library to search your imported songs, albums and artists."))
                    Button("Open Library", systemImage: "music.note.house") { openLibrary(context: input.context, mount: mount) }
                } else if input.terms.isTooLong {
                    ContentUnavailableView("Shorten your search", systemImage: "magnifyingglass",
                                           description: Text("Try fewer words or a shorter phrase. You can combine up to 32 search terms."))
                } else if input.terms.isEmpty {
                    ContentUnavailableView("What’s on your mind?", systemImage: "magnifyingglass",
                                           description: Text("Find a song, album or artist. Try a genre, a year or a recording format."))
                    DisclosureGroup("Search tips") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Use quotes for an exact phrase. Combine details to narrow the results.")
                            Text(verbatim: "artist:“Café Ensemble” genre:jazz")
                            Text(verbatim: "year:1990-1999 format:flac")
                            Text(verbatim: "title:rain album:summer codec:aac")
                        }
                        .font(.footnote)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                    }
                } else if let prepared, prepared.input == input, prepared.result.matches.isEmpty {
                    ContentUnavailableView(
                        input.isDevice ? (input.onlyAvailableOriginals ? "No available original matches" : "No matches in imported originals") : (input.usesDownloads ? "No downloaded matches" : "No matches in loaded music"),
                        systemImage: "magnifyingglass",
                        description: Text("\(prepared.result.searchedCount) tracks searched for “\(input.query)”.")
                    )
                    if input.isDevice && input.onlyAvailableOriginals {
                        Button("Include unavailable originals") { onlyAvailableOriginals = false }
                    }
                } else if let prepared, prepared.input == input {
                    let availableCount = prepared.result.playableMatches.count
                    if availableCount < prepared.result.matches.count {
                        Text("\(availableCount) of \(prepared.result.matches.count) matches available. Playing a match queues only available tracks in the displayed order.")
                            .font(.footnote).foregroundStyle(.primary)
                    }
                    ForEach(prepared.result.matches) { track in
                        TrackRow(model: model, track: track, isDownloaded: prepared.result.downloadedIDs.contains(track.id),
                                 playbackPolicy: prepared.result.playbackPolicy) {
                            playMatch(track.id, prepared: prepared, mount: mount)
                        }
                    }
                } else {
                    ProgressView("Searching music…")
                }
                if !input.isDevice, !input.usesDownloads, !input.isOpeningDevice, input.isReady,
                   !input.terms.isTooLong, !input.terms.isEmpty, prepared?.input == input,
                   let page = model.musicPageAction {
                    MusicPageControl(page: page, isLoading: model.isLoading, identifier: "search.loadmore") {
                        loadMore(page, input: input, mount: mount)
                    }
                }
            }
            .padding(20)
        }
        .searchable(text: $query, prompt: input.isDevice ? "Search imported originals" : (input.usesDownloads ? "Search downloaded music" : "Search loaded music"))
        .onAppear { mountID = UUID() }
        .onDisappear {
            mountID = nil
            retireAction()
            prepared = nil
            searchIndex = MusicSearchIndex()
        }
        .onChange(of: input.context) { _, _ in
            retireAction()
            prepared = nil
            searchIndex = MusicSearchIndex()
        }
        .task(id: SearchWork(input: input, mountID: mount)) {
            guard let mount, mountID == mount, input.isReady, let library = input.library,
                  !input.terms.isEmpty, !input.terms.isTooLong, !Task.isCancelled else {
                if !Task.isCancelled { prepared = nil }
                return
            }
            do {
                try await Task.sleep(for: .milliseconds(140))
                let found = try await searchIndex.search(library, query: input.terms, scope: input.context.presentationID)
                guard !Task.isCancelled, mountID == mount, input.context.matches(model), input == searchInput else { return }
                prepared = PreparedSearchResults(input: input, result: found)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, mountID == mount, input.context.matches(model), input == searchInput else { return }
                actionError = String(localized: "Search couldn’t finish. Try another search or reopen Library.")
            }
        }
    }

    private var searchInput: SearchInput {
        let device = model.isUsingDeviceLibrary
        let usesDownloads = !device && onlyDownloads
        let library: MusicSearchLibrary?
        if !model.canUseSelectedLibrary {
            library = nil
        } else if let id = model.deviceLibraryID {
            library = .device(library: id, tracks: model.tracks, records: model.localMusicRecords,
                              availableOnly: onlyAvailableOriginals)
        } else if let account = model.accountID {
            library = .server(account: account, tracks: usesDownloads ? [] : model.tracks,
                              retained: model.offlineTracks, downloadedOnly: usesDownloads)
        } else {
            library = nil
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return SearchInput(context: SearchContext(model: model), query: trimmed, terms: MusicSearchQuery(trimmed),
                           isDevice: device, isOpeningDevice: model.isLoadingDeviceLibrary,
                           isReady: library != nil, usesDownloads: usesDownloads,
                           onlyAvailableOriginals: device && onlyAvailableOriginals, library: library)
    }

    private func playMatch(_ selectedID: MediaID, prepared: PreparedSearchResults, mount: UUID?) {
        let input = prepared.input
        let tracks = prepared.result.playableMatches
        guard let mount, mountID == mount, input == searchInput, input.context.matches(model) else { return }
        guard let index = tracks.firstIndex(where: { $0.id == selectedID }),
              let claim = model.admitPlay(tracks, startingAtIndex: index, expectedContextID: input.context.presentationID,
                                          playbackPolicy: prepared.result.playbackPolicy) else {
            actionError = String(localized: "This selection is no longer available. Your queue is unchanged. Open Library to review your music.")
            return
        }
        retireAction()
        let id = UUID()
        playActionID = id
        playTask = Task { @MainActor in
            defer { if playActionID == id { playTask = nil; playActionID = nil } }
            guard !Task.isCancelled, mountID == mount, playActionID == id,
                  input.context.matches(model), input == searchInput else { return }
            // Changing tabs must not cancel acquisition after dispatch.
            playTask = nil
            playActionID = nil
            await model.play(tracks, startingAtIndex: index, admitted: claim, playbackPolicy: prepared.result.playbackPolicy)
        }
    }

    private func loadMore(_ page: AppModel.MusicPageAction, input: SearchInput, mount: UUID?) {
        guard let mount, mountID == mount, input.context.matches(model), input == searchInput,
              !input.isDevice, !input.usesDownloads, model.canUseSelectedLibrary,
              model.musicPageAction == page, !model.isLoading else { return }
        retireAction()
        let id = UUID()
        playActionID = id
        playTask = Task { @MainActor in
            defer { if playActionID == id { playTask = nil; playActionID = nil } }
            guard !Task.isCancelled, mountID == mount, playActionID == id,
                  input.context.matches(model), input == searchInput else { return }
            await model.loadMore(page)
        }
    }

    private func retireAction() {
        playTask?.cancel(); playTask = nil; playActionID = nil; actionError = nil
    }

    private func openLibrary(context: SearchContext, mount: UUID?) {
        guard let mount, mountID == mount, context.matches(model) else { return }
        retireAction()
        musicWindow.show(.library)
    }
}

private struct SearchInput: Equatable, Sendable {
    let context: SearchContext
    let query: String
    let terms: MusicSearchQuery
    let isDevice: Bool
    let isOpeningDevice: Bool
    let isReady: Bool
    let usesDownloads: Bool
    let onlyAvailableOriginals: Bool
    let library: MusicSearchLibrary?
}

private struct PreparedSearchResults {
    let input: SearchInput
    let result: MusicSearchResults
}

private struct SearchWork: Equatable {
    let input: SearchInput
    let mountID: UUID?
}

private struct SearchContext: Equatable, Sendable {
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

    @MainActor func matches(_ model: AppModel) -> Bool {
        guard presentationID == model.libraryPresentationID, deviceLibraryID == model.deviceLibraryID,
              accountID == model.accountID else { return false }
        if let deviceLibraryID {
            return model.deviceCollection.libraryID == deviceLibraryID && deviceSessionID == model.deviceCollection.librarySessionID
        }
        return collectionSessionID == model.collection.accountSessionID
    }
}
