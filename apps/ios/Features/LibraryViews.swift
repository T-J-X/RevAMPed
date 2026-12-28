import SwiftUI
import DesignSystem
import RevAMPedDomain
import UniformTypeIdentifiers

/// All five destinations stay available before a library is chosen or while it is locked.
struct MusicStartView: View {
    @Environment(MusicWindow.self) private var musicWindow
    let model: AppModel
    let destination: MusicDestination
    let openServices: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let context = model.libraryPresentationID
        let wide = sizeClass == .regular && !dynamicTypeSize.isAccessibilitySize
        let layout = wide
            ? AnyLayout(HStackLayout(alignment: .center, spacing: 32))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 24))
        ScrollView {
            layout {
                StarterSleeve(destination: destination)
                    .frame(maxWidth: wide ? 210 : 260, alignment: .leading)
                VStack(alignment: .leading, spacing: 16) {
                    Text(headline)
                        .font(.title.bold())
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("music.start.\(destination.rawValue)")
                    Text(message)
                        .foregroundStyle(Prism.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if let error = model.musicImportError {
                        StatusMessage(title: error)
                    }
                    if model.isLoading && model.accountID != nil {
                        ProgressView("Looking for your music…")
                    }
                    GlassEffectContainer(spacing: 8) {
                        VStack(alignment: .leading, spacing: 12) {
                            if model.isUsingDeviceLibrary {
                                Button("Open Library", systemImage: "square.stack") {
                                    musicWindow.show(.library)
                                }
                                .buttonStyle(.glassProminent)
                                .accessibilityIdentifier("offline.device.library")
                            } else if !model.offlineTracks.isEmpty && model.canUseSelectedLibrary {
                                Button("Open Downloads", systemImage: "arrow.down.circle") {
                                    musicWindow.show(.downloads)
                                }
                                .buttonStyle(.glassProminent)
                            } else {
                                Button("Open device library", systemImage: "internaldrive") {
                                    let onOpen = musicWindow.afterDeviceSelection()
                                    Task {
                                        guard context == model.libraryPresentationID else { return }
                                        await model.selectDeviceLibrary(onOpen: onOpen)
                                    }
                                }
                                .buttonStyle(.glassProminent)
                                .accessibilityIdentifier("library.device.select")
                                Text("In Library, choose Add Music to import songs from Files.")
                                    .font(.footnote)
                                    .foregroundStyle(Prism.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            OpenServicesButton(action: openServices)
                        }
                        .controlSize(.large)
                    }
                }
                .frame(maxWidth: 460, alignment: .leading)
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }

    private var headline: LocalizedStringKey {
        let returning = model.requiresProfileSelection || model.authorizationAccountID != nil || model.accountID != nil
        return switch destination {
        case .listen: returning ? "Continue listening" : "Welcome to RevAMPed"
        case .library: returning ? "Open your library" : "Build your library"
        case .playlists: returning ? "Open your playlists" : "Make your first playlist"
        case .downloads: "Listen offline"
        case .search: "Find your music"
        }
    }

    private var message: LocalizedStringKey {
        if model.isUsingDeviceLibrary {
            return "Imported songs already play offline in Library. Music saved from a connected service appears here separately."
        }
        if model.requiresProfileSelection || model.authorizationAccountID != nil || model.isConnecting || model.accountID != nil {
            return "Continue in Connected Services to open your library. You can also listen to music on this device."
        }
        switch destination {
        case .listen: return "Start with music from Files or bring in a library from a connected service."
        case .library: return "Choose music from Files to keep a copy here. Your original files stay where they are."
        case .playlists: return "Start with a library, then pick songs and arrange them in the order you like."
        case .downloads: return "Add music from Files to listen offline. Your imports stay in Library."
        case .search: return "Choose a library to search your songs, albums and artists."
        }
    }
}

struct OpenServicesButton: View {
    let action: () -> Void

    var body: some View {
        Button("Connected Services", systemImage: "gearshape", action: action)
            .buttonStyle(.glass)
            .controlSize(.large)
            .accessibilityHint("Opens Connected Services in Settings.")
            .accessibilityIdentifier("music.start.services")
    }
}

/// A compact Prism sleeve, never a fabricated artist, album or listening event.
private struct StarterSleeve: View {
    let destination: MusicDestination
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let edge: CGFloat = dynamicTypeSize.isAccessibilitySize ? 72 : 104
        ZStack(alignment: .leading) {
            if contrast != .increased && !reduceTransparency {
                PrismRibbon()
                    .frame(height: edge * 0.75)
                    .padding(.horizontal, 16)
            }
            ZStack {
                if destination == .listen {
                    AppIconPreview(resourceName: PrismAppIconChoice.prismPulse.previewResourceName, bundle: .main)
                } else {
                    PrismArtworkField()
                    Image(systemName: destination.symbol)
                        .font(.system(size: edge * 0.38, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: edge, height: edge)
            .clipShape(.rect(cornerRadius: edge * 0.19))
            .rotationEffect(.degrees(-5))
            .padding(8)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct LibraryDestination: View {
    @Environment(MusicWindow.self) private var musicWindow
    let model: AppModel

    var body: some View {
        if model.isUsingDeviceLibrary && !model.canUseSelectedLibrary {
            ContentUnavailableView {
                Label("Device library unavailable", systemImage: "externaldrive.badge.exclamationmark")
            } description: {
                Text(model.musicImportError ?? model.error ?? "Choose this device library again to check its saved originals.")
            } actions: {
                Button("Open device library", systemImage: "arrow.clockwise") {
                    let onOpen = musicWindow.afterDeviceSelection()
                    Task { await model.selectDeviceLibrary(onOpen: onOpen) }
                }
                .buttonStyle(.glass).controlSize(.large)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("library.device.unavailable")
        } else {
            CollectionBrowser(model: model, tracks: model.tracks, offline: false)
        }
    }
}

struct CollectionBrowser: View {
    let model: AppModel
    let tracks: [Track]
    let offline: Bool
    var openServices: (() -> Void)? = nil
    @State private var category = CollectionCategory.albums
    @State private var query = ""
    @State private var listLayout = false
    @State private var sorts: [CollectionCategory: LibraryBrowserSort] = [:]
    @State private var snapshot: LibraryBrowserSnapshot?
    @State private var searchIndex = MusicSearchIndex()
    @State private var showsImportActivity = false
    @State private var trackFilter = LibraryTrackFilter.all
    @State private var preparedFavourites: LibraryFavouritesProjectionCache?
    @State private var favouritesMounted = false
    @State private var favouritesMountID: UUID?
    @State private var favouritesRefreshID = UUID()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let isDevice = !offline && model.isUsingDeviceLibrary
        let browsingCategory = category
        let selectedSort = sorts[browsingCategory] ?? .nameAscending
        let favourites = model.favouritesPresentation
        let context = model.favouritesContext
        let expectedMount = favouritesMountID
        let projectionInput = favouritesProjectionInput()
        let input = browserInput()
        let favouritesOnly = input.filter == .favourites
        let canConfirmEmpty = favourites.state == .loaded && !favourites.isRefreshing && favourites.error == nil
        let read = LibraryFavouritesReadInput(context: context, mountID: expectedMount, refreshID: favouritesRefreshID,
                                             isActive: favouritesMounted && scenePhase == .active && !showsImportActivity)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if offline {
                    OfflineLibraryHeader(model: model)
                } else if isDevice {
                    DeviceLibraryHeader(model: model, count: tracks.count, showsImportActivity: $showsImportActivity)
                } else {
                    LibrarySourceHeader(title: model.selectedLibrary?.title, server: model.selectedServer?.name, count: tracks.count)
                }
                if let error = model.error ?? (offline || model.musicPageAction != nil ? nil : model.musicRefreshMessage), !tracks.isEmpty {
                    StatusMessage(title: error)
                }
                Picker("Browse by", selection: $category) {
                    ForEach(CollectionCategory.allCases) { category in Text(category.rawValue).tag(category) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier(offline ? "offline.category" : "library.category")

                if browsingCategory == .tracks {
                    Picker("Show tracks", selection: $trackFilter) {
                        Text("All").tag(LibraryTrackFilter.all)
                        Label("Favourites", systemImage: "heart.fill").tag(LibraryTrackFilter.favourites)
                    }
                    .pickerStyle(.segmented)
                    .frame(minHeight: 44)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(offline ? "offline.favourites.filter" : "library.favourites.filter")
                }
                if favouritesOnly {
                    LibraryFavouritesStatus(presentation: favourites, offline: offline, isDevice: isDevice) {
                        guard let context, admitsFavouritesRead(context, mountID: expectedMount) else { return }
                        favouritesRefreshID = UUID()
                    }
                }

                if favouritesOnly && input.favouritesProjection == nil {
                    if favourites.context != nil && favourites.snapshot != nil {
                        ProgressView("Preparing favourites…")
                    }
                } else if tracks.isEmpty {
                    LibraryBrowserEmptyState(model: model, offline: offline, openServices: openServices)
                } else if let snapshot, snapshot.input == input {
                    if favouritesOnly && snapshot.tracks.isEmpty && !canConfirmEmpty {
                        Text("Refresh to check favourites in this music.")
                            .font(.subheadline).foregroundStyle(Prism.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        LibraryBrowserResultsHeader(category: category, count: category == .tracks ? snapshot.tracks.count : snapshot.collections.count,
                                                    isSearching: !input.query.isEmpty, offline: offline, isDevice: isDevice,
                                                    favouritesOnly: favouritesOnly)
                        if snapshot.tracks.isEmpty {
                            if favouritesOnly {
                                LibraryFavouritesEmptyState(query: input.query, offline: offline, isDevice: isDevice)
                            } else {
                                ContentUnavailableView.search(text: input.query)
                                    .accessibilityIdentifier(offline ? "offline.search.empty" : "library.search.empty")
                            }
                            if !offline && !isDevice && model.hasMoreTracks && model.musicPageAction?.problem == nil {
                                Text("Search covers the music loaded so far. Load more to include the rest of your library.")
                                    .font(.subheadline).foregroundStyle(Prism.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        } else if category == .tracks {
                            CollectionTrackList(model: model, tracks: snapshot.tracks, downloadedIDs: snapshot.downloadedIDs, offline: offline)
                        } else {
                            CollectionGrid(model: model, collections: snapshot.collections, listLayout: listLayout || dynamicTypeSize.isAccessibilitySize, offline: offline, category: category)
                        }
                    }
                } else {
                    ProgressView(input.query.isEmpty ? "Preparing your music…" : "Searching your music…")
                        .frame(maxWidth: .infinity, minHeight: 120)
                }
                LibraryBrowserRecovery(model: model, offline: offline)
            }
            .frame(maxWidth: 1_000, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .searchable(text: $query, prompt: offline ? "Search downloaded music" : isDevice ? "Search device music" : "Search loaded music")
        .navigationBarTitleDisplayMode(.inline)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .refreshable {
            if !offline && !isDevice { await model.refresh() }
            guard let context, admitsFavouritesRead(context, mountID: expectedMount) else { return }
            await model.refreshFavourites(context: context)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort by", selection: Binding(get: { sorts[browsingCategory] ?? .nameAscending }, set: { sorts[browsingCategory] = $0 })) {
                        ForEach(LibraryBrowserSort.options(for: browsingCategory)) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    if category != .tracks && !dynamicTypeSize.isAccessibilitySize {
                        Button(listLayout ? "Show grid" : "Show list", systemImage: listLayout ? "square.grid.2x2" : "list.bullet") {
                            listLayout.toggle()
                        }
                        .accessibilityIdentifier(offline ? "offline.layout" : "library.layout")
                    }
                } label: {
                    Label("View options", systemImage: "slider.horizontal.3")
                        .frame(minHeight: 44)
                }
                .tint(Color.primary)
                .accessibilityLabel("Library view options")
                .accessibilityValue(Text(selectedSort.title))
                .accessibilityHint("Choose the browsing order and available display options.")
                .accessibilityIdentifier(offline ? "offline.sort" : "library.sort")
            }
        }
        .task(id: projectionInput) {
            let projection = projectionInput.context.flatMap { model.favouritesProjection(for: projectionInput.tracks, context: $0) }
            guard !Task.isCancelled, projectionInput == favouritesProjectionInput() else { return }
            preparedFavourites = LibraryFavouritesProjectionCache(input: projectionInput, projection: projection)
        }
        .task(id: input) {
            guard let prepared = await LibraryBrowserIndex.prepare(input, index: searchIndex),
                  !Task.isCancelled, input == browserInput() else { return }
            snapshot = prepared
        }
        .task(id: read) {
            guard read.isActive, let context = read.context, admitsFavouritesRead(context, mountID: read.mountID), !Task.isCancelled else { return }
            await model.refreshFavourites(context: context)
        }
        .onChange(of: model.libraryPresentationID) { _, _ in
            snapshot = nil
            showsImportActivity = false
            searchIndex = MusicSearchIndex()
        }
        .sheet(isPresented: $showsImportActivity) {
            if let library = model.deviceLibraryID {
                DeviceImportActivityView(model: model, library: library, presentationID: model.libraryPresentationID)
            }
        }
        .onAppear { favouritesMounted = true; renewFavouritesMount() }
        .onDisappear {
            favouritesMounted = false
            favouritesMountID = nil
            searchIndex = MusicSearchIndex()
        }
        .onChange(of: context) { _, _ in renewFavouritesMount() }
        .onChange(of: scenePhase) { _, _ in renewFavouritesMount() }
        .onChange(of: showsImportActivity) { _, _ in renewFavouritesMount() }
    }

    private func favouritesProjectionInput() -> LibraryFavouritesProjectionInput {
        LibraryFavouritesProjectionInput(tracks: tracks, context: model.favouritesContext,
                                        revision: model.favouritesPresentation.snapshot?.revision)
    }

    private func browserInput() -> LibraryBrowserInput {
        let favourites = favouritesProjectionInput()
        let projection = preparedFavourites?.input == favourites ? preparedFavourites?.projection : nil
        return LibraryBrowserInput(tracks: tracks, scope: model.libraryPresentationID, account: model.accountID,
                                   downloads: model.offlineTracks, library: model.deviceLibraryID,
                                   records: model.isUsingDeviceLibrary ? model.localMusicRecords : [],
                                   category: category, query: query.trimmingCharacters(in: .whitespacesAndNewlines),
                                   sort: sorts[category] ?? .nameAscending, filter: category == .tracks ? trackFilter : .all,
                                   favouritesContext: favourites.context, favouritesRevision: favourites.revision,
                                   favouritesProjection: projection)
    }

    private func renewFavouritesMount() {
        favouritesMountID = favouritesMounted && scenePhase == .active && !showsImportActivity ? UUID() : nil
    }

    private func admitsFavouritesRead(_ context: AppModel.FavouritesContext, mountID: UUID?) -> Bool {
        guard favouritesMounted, scenePhase == .active, !showsImportActivity,
              let mountID, mountID == favouritesMountID else { return false }
        return model.favouritesContext == context
    }
}

private enum LibraryTrackFilter: Hashable, Sendable { case all, favourites }

private struct LibraryFavouritesProjectionInput: Equatable, Sendable {
    let tracks: [Track]
    let context: AppModel.FavouritesContext?
    let revision: UInt64?
}

private struct LibraryFavouritesProjectionCache: Sendable {
    let input: LibraryFavouritesProjectionInput
    let projection: AppModel.FavouritesProjection?
}

private struct LibraryFavouritesReadInput: Equatable, Sendable {
    let context: AppModel.FavouritesContext?
    let mountID: UUID?
    let refreshID: UUID
    let isActive: Bool
}

private struct LibraryFavouritesStatus: View {
    let presentation: AppModel.FavouritesPresentation
    let offline: Bool
    let isDevice: Bool
    let refresh: @MainActor () -> Void

    private var scopeMessage: LocalizedStringKey {
        offline ? "Only favourites in these downloads are shown." : isDevice ? "Only favourites in this device music are shown." : "Only favourites in the music loaded here are shown."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if presentation.context == nil {
                Text("Choose your music source to see its favourites.")
                    .font(.subheadline)
            } else if presentation.snapshot == nil {
                if presentation.state == .loading || presentation.isRefreshing {
                    ProgressView("Loading favourites…")
                } else if presentation.state == .failed {
                    Text("Your favourites couldn't be loaded.").font(.subheadline.weight(.medium))
                } else {
                    Text("Favourites aren't ready yet. Refresh to try again.").font(.subheadline)
                }
            } else if presentation.isRefreshing {
                ProgressView("Updating favourites…")
            }
            if presentation.snapshot != nil && presentation.error != nil {
                Text("Showing last confirmed favourites.").font(.footnote)
            }
            if let error = presentation.error { StatusMessage(title: error) }
            if presentation.context != nil && (presentation.snapshot == nil || presentation.error != nil) {
                Button(action: refresh) {
                    Label("Refresh favourites", systemImage: "arrow.clockwise")
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.glass)
                .disabled(presentation.isRefreshing)
                .accessibilityIdentifier(offline ? "offline.favourites.refresh" : "library.favourites.refresh")
            }
            Text(scopeMessage)
                .font(.footnote).foregroundStyle(Prism.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(offline ? "offline.favourites.status" : "library.favourites.status")
    }
}

private struct LibraryFavouritesEmptyState: View {
    let query: String
    let offline: Bool
    let isDevice: Bool

    private var title: LocalizedStringKey {
        if !query.isEmpty { return "No matching favourites" }
        return offline ? "No favourites in these downloads" : isDevice ? "No favourites in this device music" : "No favourites in this loaded music"
    }

    var body: some View {
        ContentUnavailableView(title, systemImage: "heart", description: query.isEmpty
                               ? Text("Favourite a song with its heart, or choose All to browse every track shown here.")
                               : Text("No favourites here match “\(query)”. Try another search or choose All."))
            .accessibilityIdentifier(offline ? "offline.favourites.empty" : "library.favourites.empty")
    }
}

private struct LibrarySourceHeader: View {
    let title: String?
    let server: String?
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title ?? String(localized: "Your library"))
                .font(.system(.title, design: .rounded, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let server { Text(server).font(.subheadline).foregroundStyle(Prism.secondaryText) }
            Text("\(count) tracks loaded · Search this music")
                .font(.footnote).foregroundStyle(Prism.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct DeviceLibraryHeader: View {
    let model: AppModel
    let count: Int
    @Binding var showsImportActivity: Bool

    var body: some View {
        DeviceMusicImportAction(model: model, showsImportActivity: $showsImportActivity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("library.device.header")
    }
}

private struct DeviceMusicFileSelection: Sendable {
    let id = UUID()
    let library: DeviceLibraryID
    let presentationID: UUID

    nonisolated func accepts(library: DeviceLibraryID?, presentationID: UUID, canImport: Bool) -> Bool {
        canImport && library == self.library && presentationID == self.presentationID
    }
}

private struct DeviceMusicImportAction: View {
    let model: AppModel
    var showsImportActivity: Binding<Bool>? = nil
    @State private var showsImporter = false
    @State private var selection: DeviceMusicFileSelection?
    @State private var acquisitionError: String?

    var body: some View {
        let openingSelection = selection
        VStack(alignment: .leading, spacing: 8) {
            if let showsImportActivity {
                DeviceLibraryHero(
                    totalCount: model.localMusicRecords.count,
                    playableCount: model.localMusicRecords.count(where: \.isPlayable),
                    isImporting: model.isImportingMusic,
                    canAddMusic: model.canImportMusic,
                    showsImportResults: model.isImportingMusic || model.musicImportBatch != nil || model.musicImportError != nil,
                    addMusic: openFiles,
                    showImportResults: { showsImportActivity.wrappedValue = true }
                )
            } else {
                Button("Add Music", systemImage: "plus", action: openFiles)
                    .buttonStyle(.glassProminent).controlSize(.large)
                    .disabled(!model.canImportMusic)
                    .accessibilityHint("Choose original music files to copy into this device library")
                    .accessibilityIdentifier("library.device.import.add")
            }
            if model.isCancellingMusicImport {
                Text("Stopping import. Completed originals remain available.")
                    .font(.footnote).foregroundStyle(Prism.secondaryText)
            } else if model.isImportingMusic {
                Text("Adding music. You can browse tracks already imported.")
                    .font(.footnote).foregroundStyle(Prism.secondaryText)
            }
            if let acquisitionError { StatusMessage(title: acquisitionError) }
        }
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            guard let openingSelection, selection?.id == openingSelection.id else { return }
            selection = nil
            guard openingSelection.accepts(library: model.deviceLibraryID, presentationID: model.libraryPresentationID, canImport: model.canImportMusic) else { return }
            switch result {
            case .success(let urls):
                guard !urls.isEmpty else { return }
                guard urls.count <= LocalMusicImportPolicy.fileLimit else {
                    acquisitionError = String(localized: "Choose up to \(LocalMusicImportPolicy.fileLimit) files at a time. Nothing was imported.")
                    return
                }
                Task {
                    guard !Task.isCancelled,
                          openingSelection.accepts(library: model.deviceLibraryID, presentationID: model.libraryPresentationID, canImport: model.canImportMusic) else { return }
                    await model.importMusic(urls)
                }
            case .failure:
                acquisitionError = String(localized: "Files couldn’t be opened. Choose them again when their provider is available.")
            }
        } onCancellation: {
            if selection?.id == openingSelection?.id { selection = nil }
        }
        .onChange(of: model.libraryPresentationID) { _, _ in
            showsImporter = false
            selection = nil
            acquisitionError = nil
        }
    }

    private func openFiles() {
        guard model.canImportMusic, let library = model.deviceLibraryID else { return }
        acquisitionError = nil
        selection = DeviceMusicFileSelection(library: library, presentationID: model.libraryPresentationID)
        showsImporter = true
    }
}

private struct DeviceImportActivityView: View {
    let model: AppModel
    let library: DeviceLibraryID
    let presentationID: UUID
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if model.deviceLibraryID == library && model.libraryPresentationID == presentationID {
                        DeviceImportProgressView(model: model)
                        if let error = model.musicImportError { StatusMessage(title: error) }
                        if let batch = model.musicImportBatch, batch.libraryID == library {
                            DeviceImportBatchHeader(batch: batch)
                            LazyVStack(alignment: .leading, spacing: 18) {
                                ForEach(batch.outcomes) { outcome in DeviceImportOutcomeRow(outcome: outcome) }
                            }
                        }
                        Text("Completed originals stay in your device library. Your source files are unchanged.")
                            .font(.footnote).foregroundStyle(Prism.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(20).frame(maxWidth: .infinity)
            }
            .background { PrismBackground() }
            .navigationTitle("Music imports")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("library.device.import.done")
                }
            }
        }
        .onChange(of: model.libraryPresentationID) { _, _ in dismiss() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.device.import.sheet")
    }
}

private struct DeviceImportProgressView: View {
    let model: AppModel

    var body: some View {
        if model.isImportingMusic {
            VStack(alignment: .leading, spacing: 12) {
                Text(model.isCancellingMusicImport ? "Stopping import…" : "Adding your music")
                    .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                if let progress = model.musicImportProgress, progress.totalItems > 0 {
                    ProgressView(value: Double(progress.completedItems), total: Double(progress.totalItems)) {
                        Text("\(progress.completedItems) of \(progress.totalItems) files finished")
                    }
                    Text("Current file: \(progress.bytesCopied.formatted(.byteCount(style: .file))) copied")
                        .font(.footnote).foregroundStyle(Prism.secondaryText)
                } else {
                    ProgressView("Preparing selected files…")
                }
                Button("Cancel import", systemImage: "xmark") { model.cancelMusicImport() }
                    .buttonStyle(.glass).controlSize(.large)
                    .disabled(model.isCancellingMusicImport)
                    .accessibilityIdentifier("library.device.import.cancel")
            }
        }
    }
}

private struct DeviceImportBatchHeader: View {
    let batch: LocalMusicImportBatch

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(batch.state == .completed ? "Import finished" : batch.state == .cancelled ? "Import cancelled" : batch.state == .interrupted ? "Import interrupted" : "Import in progress")
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("\(batch.outcomes.count(where: { $0.disposition == .imported })) added · \(batch.outcomes.count(where: { $0.disposition == .alreadyPresent })) already in library · \(batch.outcomes.count(where: { $0.disposition == .failed })) failed")
                .font(.subheadline).foregroundStyle(Prism.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if batch.state == .interrupted {
                Text("Choose the remaining source files again when you’re ready. Imports don’t restart automatically.")
                    .font(.footnote).foregroundStyle(Prism.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct DeviceImportOutcomeRow: View {
    let outcome: LocalMusicImportOutcome

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(outcome.displayFilename).font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            Text(outcome.disposition == .imported ? "Added to device library" : outcome.disposition == .alreadyPresent ? "Already in device library" : outcome.disposition == .failed ? "Couldn’t import" : outcome.disposition == .cancelled ? "Cancelled" : "Waiting")
                .font(.subheadline).foregroundStyle(Prism.secondaryText)
            if let error = outcome.error {
                Text(error.localizedDescription).font(.footnote).foregroundStyle(Prism.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct DeviceMusicTrackRow: View {
    var labels = SongLabelSettings()
    let model: AppModel
    let track: Track
    let record: LocalMusicRecord
    var playbackPolicy: QueueEntryPlaybackPolicy = .automatic
    let play: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            CoverArt(model: model, track: track, pixels: 160).frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 5) {
                if model.canPlay(track) {
                    Button(action: play) {
                        Text(track.title).font(.body.weight(.medium)).foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Play \(track.title), \(track.artist)")
                    .accessibilityIdentifier("library.device.track.\(record.id.rawValue.uuidString)")
                } else {
                    Text(track.title).font(.body.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(record.availability == .removed ? "Removed from device library" : "Original unavailable. Import the source again.")
                        .font(.footnote).foregroundStyle(Prism.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(track.artist).font(.subheadline).foregroundStyle(Prism.secondaryText)
                if record.isPlayable { labels.line(for: track, inspected: record.sourceFormat) }
                if record.titleOrigin == .filename {
                    Text("Title from filename").font(.caption).foregroundStyle(Prism.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 4) {
                TrackFavouriteControl(model: model, track: track, context: model.favouritesContext)
                TrackActions(model: model, track: track, isDownloaded: false, playbackPolicy: playbackPolicy)
            }
        }
        .padding(.vertical, 5)
    }
}

private struct LibraryBrowserResultsHeader: View {
    let category: CollectionCategory
    let count: Int
    let isSearching: Bool
    let offline: Bool
    var isDevice = false
    var favouritesOnly = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var title: Text { favouritesOnly ? Text("Favourites") : Text(category.rawValue) }

    private var favouritesCount: Text {
        isSearching ? Text("\(count) matching favourites") : Text("\(count) favourites in this music")
    }

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        layout {
            title
                .font(.title2.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
            if favouritesOnly {
                favouritesCount
                    .font(.footnote).foregroundStyle(Prism.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
            Text(isSearching ? "\(count) matches" : offline || isDevice ? "\(count) on this device" : "\(count) in loaded music")
                .font(.footnote).foregroundStyle(Prism.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct LibraryBrowserEmptyState: View {
    @Environment(MusicWindow.self) private var musicWindow
    let model: AppModel
    let offline: Bool
    let openServices: (() -> Void)?

    var body: some View {
        if !offline && model.isUsingDeviceLibrary {
            ContentUnavailableView("Your music starts here", systemImage: "music.note", description: Text("Use Add Music to choose originals from Files. Albums and artists use the tags found in your music."))
                .accessibilityIdentifier("library.device.empty")
        } else if !offline && model.isLoading {
            ProgressView("Loading music…").frame(maxWidth: .infinity, minHeight: 160)
        } else if offline && model.musicNeedsReopen {
            SavedMusicReopenNotice()
        } else if offline {
            ContentUnavailableView {
                Label("Music that goes with you", systemImage: "arrow.down.circle")
            } description: {
                if model.canRequestOfflineOriginals {
                    Text("Download a song from its actions menu. Browse albums, artists and tracks here without a connection.")
                } else if model.isDesignStudy {
                    Text("This study uses sample tracks. Offline copies are unavailable.")
                } else {
                    Text("New Plex downloads are unavailable. Choose On this device in Connected Services, then use Add Music in Library.")
                }
            } actions: {
                if let openServices, !model.canRequestOfflineOriginals, !model.isDesignStudy {
                    OpenServicesButton(action: openServices)
                } else {
                    Button("Browse library", systemImage: "square.stack") { musicWindow.show(.library) }
                        .buttonStyle(.glassProminent)
                        .controlSize(.large)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("offline.empty")
        } else if model.musicNeedsReopen {
            ContentUnavailableView("Library needs to reopen", systemImage: "externaldrive.badge.exclamationmark")
                .accessibilityIdentifier("library.reopen")
        } else if model.error != nil || model.musicRefreshMessage != nil {
            ContentUnavailableView("Music couldn’t be loaded", systemImage: "wifi.exclamationmark", description: Text("Try refreshing the selected library. Your downloaded music is available in Downloads."))
                .accessibilityIdentifier("library.error.empty")
        } else {
            ContentUnavailableView("Your library is empty", systemImage: "music.note", description: Text("Refresh to check for music, or choose another library in Settings → Connected Services."))
                .accessibilityIdentifier("library.empty")
        }
    }
}

/// Library and Search present one recovery action for the same catalog page.
struct MusicPageControl: View {
    let page: AppModel.MusicPageAction
    let isLoading: Bool
    let identifier: String
    let submit: () -> Void

    private var explanation: LocalizedStringKey? {
        switch page.problem {
        case .request: "More songs couldn’t be loaded. Your current list is still available."
        case .save: "More songs couldn’t be saved. Your current list is unchanged."
        case .changed: "The next songs didn’t match this list. Refresh your library to continue."
        case .refresh: "Music couldn’t be refreshed. Showing the last available songs."
        case .reopen: LocalizedStringKey(AppModel.MusicPageAction.reopenMessage)
        case nil: nil
        }
    }

    private var title: LocalizedStringKey {
        if isLoading { return "Loading music…" }
        if page.needsRefresh { return "Refresh library" }
        return page.problem == nil ? "Load more music" : "Try loading more music"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let explanation, !isLoading {
                Text(explanation)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(identifier + ".message")
            }
            if page.problem != .reopen {
                Button(action: submit) {
                    Label(title, systemImage: page.problem == nil ? "arrow.down" : "arrow.clockwise")
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glass)
                .disabled(isLoading)
                .accessibilityIdentifier(identifier)
            }
        }
    }
}

private struct LibraryBrowserRecovery: View {
    let model: AppModel
    let offline: Bool

    var body: some View {
        if !offline && !model.isUsingDeviceLibrary {
            let context = model.libraryPresentationID
            VStack(alignment: .leading, spacing: 12) {
                if let page = model.musicPageAction {
                    MusicPageControl(page: page, isLoading: model.isLoading, identifier: "library.loadmore") {
                        Task {
                            guard context == model.libraryPresentationID else { return }
                            await model.loadMore(page)
                        }
                    }
                }
                if model.musicPageAction == nil,
                   model.error != nil || model.musicRefreshMessage != nil || (!model.isLoading && model.tracks.isEmpty) {
                    Button("Refresh library", systemImage: "arrow.clockwise") {
                        Task {
                            guard context == model.libraryPresentationID else { return }
                            await model.refresh()
                        }
                    }
                        .accessibilityIdentifier("library.retry")
                        .buttonStyle(.glass)
                        .controlSize(.large)
                        .disabled(model.isLoading)
                }
            }
        }
    }
}

private enum LibraryBrowserSort: String, CaseIterable, Identifiable, Sendable {
    case nameAscending, nameDescending, artistAscending, albumAscending, yearNewest, yearOldest

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .nameAscending: "Name · A–Z"
        case .nameDescending: "Name · Z–A"
        case .artistAscending: "Artist"
        case .albumAscending: "Album"
        case .yearNewest: "Release year · newest"
        case .yearOldest: "Release year · oldest"
        }
    }

    nonisolated static func options(for category: CollectionCategory) -> [Self] {
        switch category {
        case .artists: [.nameAscending, .nameDescending]
        case .albums: [.nameAscending, .nameDescending, .yearNewest, .yearOldest]
        case .tracks: [.nameAscending, .nameDescending, .artistAscending, .albumAscending, .yearNewest, .yearOldest]
        }
    }

    nonisolated func sortedTracks(_ tracks: [Track]) -> [Track] {
        tracks.sorted { first, second in
            let comparison: ComparisonResult
            switch self {
            case .nameAscending, .nameDescending:
                comparison = first.title.localizedStandardCompare(second.title)
                if comparison != .orderedSame {
                    return comparison == (self == .nameDescending ? .orderedDescending : .orderedAscending)
                }
            case .artistAscending, .albumAscending:
                let firstNames = self == .artistAscending ? [first.artist, first.album] : [first.album, first.artist]
                let secondNames = self == .artistAscending ? [second.artist, second.album] : [second.album, second.artist]
                comparison = Self.compareNames(firstNames, secondNames)
                if comparison != .orderedSame { return comparison == .orderedAscending }
                let firstDisc = first.discNumber ?? 1, secondDisc = second.discNumber ?? 1
                if firstDisc != secondDisc { return firstDisc < secondDisc }
                let firstNumber = first.trackNumber ?? 0, secondNumber = second.trackNumber ?? 0
                if firstNumber != secondNumber { return firstNumber < secondNumber }
            case .yearNewest, .yearOldest:
                comparison = Self.compareYears(first.year, second.year, newestFirst: self == .yearNewest)
                if comparison != .orderedSame { return comparison == .orderedAscending }
            }
            let titleComparison = first.title.localizedStandardCompare(second.title)
            if titleComparison != .orderedSame { return titleComparison == .orderedAscending }
            return Self.identityPrecedes(first.id, second.id)
        }
    }

    nonisolated func sortedCollections(_ collections: [TrackCollection]) -> [TrackCollection] {
        collections.sorted { first, second in
            if self == .yearNewest || self == .yearOldest {
                let comparison = Self.compareYears(Self.collectionYear(first), Self.collectionYear(second), newestFirst: self == .yearNewest)
                if comparison != .orderedSame { return comparison == .orderedAscending }
            }
            let comparison = first.title.localizedStandardCompare(second.title)
            if comparison != .orderedSame {
                return comparison == (self == .nameDescending ? .orderedDescending : .orderedAscending)
            }
            return Self.identityPrecedes(first.id, second.id)
        }
    }

    nonisolated private static func collectionYear(_ collection: TrackCollection) -> Int? {
        guard let year = collection.tracks.first?.year,
              collection.tracks.allSatisfy({ $0.year == year }) else { return nil }
        return year
    }

    nonisolated private static func compareYears(_ first: Int?, _ second: Int?, newestFirst: Bool) -> ComparisonResult {
        switch (first, second) {
        case (.none, .none): .orderedSame
        case (.some, .none): .orderedAscending
        case (.none, .some): .orderedDescending
        case let (.some(first), .some(second)):
            first == second ? .orderedSame : ((newestFirst ? first > second : first < second) ? .orderedAscending : .orderedDescending)
        }
    }

    nonisolated private static func compareNames(_ first: [String], _ second: [String]) -> ComparisonResult {
        for (firstName, secondName) in zip(first, second) {
            let comparison = firstName.localizedStandardCompare(secondName)
            if comparison != .orderedSame { return comparison }
        }
        return .orderedSame
    }

    nonisolated private static func identityPrecedes(_ first: MediaID, _ second: MediaID) -> Bool {
        (first.account, first.server, first.library, first.key) < (second.account, second.server, second.library, second.key)
    }
}

private struct LibraryBrowserInput: Equatable, Sendable {
    let tracks: [Track]
    let scope: UUID
    let account: String?
    let downloads: [Track]
    let library: DeviceLibraryID?
    let records: [LocalMusicRecord]
    let category: CollectionCategory
    let query: String
    let sort: LibraryBrowserSort
    let filter: LibraryTrackFilter
    let favouritesContext: AppModel.FavouritesContext?
    let favouritesRevision: UInt64?
    let favouritesProjection: AppModel.FavouritesProjection?
}

private struct LibraryBrowserSnapshot: Sendable {
    let input: LibraryBrowserInput
    let tracks: [Track]
    let collections: [TrackCollection]
    let downloadedIDs: Set<MediaID>
}

private enum LibraryBrowserIndex {
    @concurrent static func prepare(_ input: LibraryBrowserInput, index: MusicSearchIndex) async -> LibraryBrowserSnapshot? {
        let candidates = input.filter == .favourites
            ? input.tracks.filter { input.favouritesProjection?.memberTrackIDs.contains($0.id) == true }
            : input.tracks
        let query = MusicSearchQuery(input.query)
        var inspected: [MediaID: AudioQuality] = [:]
        var displayTitles = Set<MediaID>()
        if !query.isEmpty, let library = input.library {
            for record in input.records where record.id.libraryID == library {
                if Task.isCancelled { return nil }
                inspected[record.id.mediaID] = record.sourceFormat
                if record.metadata.title == nil { displayTitles.insert(record.id.mediaID) }
            }
        }
        guard let matches = try? await index.matching(candidates, query: query, scope: input.scope, inspected: inspected,
                                                     excludingDisplayTitles: displayTitles),
              !Task.isCancelled else { return nil }
        let saved = input.account.map {
            MusicSearchLibrary.downloadedIDs(in: matches, retained: input.downloads, account: $0)
        } ?? []
        let groups = await MusicCollectionIndex.collections(input.tracks, category: input.category)
        guard !Task.isCancelled else { return nil }
        let matchingIDs = Set(matches.map(\.id))
        let collections = groups.compactMap { group -> TrackCollection? in
            guard input.query.isEmpty || group.tracks.contains(where: { matchingIDs.contains($0.id) }) else { return nil }
            return TrackCollection(id: group.id, title: group.title, subtitle: group.subtitle, tracks: ordered(group.tracks, category: input.category))
        }
        return LibraryBrowserSnapshot(input: input, tracks: input.sort.sortedTracks(matches),
                                      collections: input.sort.sortedCollections(collections), downloadedIDs: saved)
    }

    nonisolated static func ordered(_ tracks: [Track], category: CollectionCategory) -> [Track] {
        tracks.sorted { first, second in
            if category == .artists && (first.albumID ?? first.id) != (second.albumID ?? second.id) {
                let comparison = first.album.localizedStandardCompare(second.album)
                if comparison != .orderedSame { return comparison == .orderedAscending }
                return identityPrecedes(first.albumID ?? first.id, second.albumID ?? second.id)
            }
            let firstDisc = first.discNumber ?? 1, secondDisc = second.discNumber ?? 1
            if firstDisc != secondDisc { return firstDisc < secondDisc }
            let firstNumber = first.trackNumber ?? 0, secondNumber = second.trackNumber ?? 0
            if firstNumber != secondNumber { return firstNumber < secondNumber }
            let comparison = first.title.localizedStandardCompare(second.title)
            return comparison == .orderedSame ? identityPrecedes(first.id, second.id) : comparison == .orderedAscending
        }
    }

    nonisolated private static func identityPrecedes(_ first: MediaID, _ second: MediaID) -> Bool {
        (first.account, first.server, first.library, first.key) < (second.account, second.server, second.library, second.key)
    }
}

private struct CollectionGrid: View {
    let model: AppModel
    let collections: [TrackCollection]
    let listLayout: Bool
    let offline: Bool
    let category: CollectionCategory

    var body: some View {
        if listLayout {
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(collections) { collection in
                    NavigationLink {
                        CollectionDetailView(model: model, collection: collection, offline: offline, category: category, deviceLibrary: offline ? nil : model.deviceLibraryID)
                    } label: {
                        CollectionListRow(model: model, collection: collection, offline: offline, category: category)
                    }
                    .buttonStyle(.plain)
                }
            }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 128, maximum: 220), spacing: 18, alignment: .top)], alignment: .leading, spacing: 24) {
                ForEach(collections) { collection in
                    NavigationLink {
                        CollectionDetailView(model: model, collection: collection, offline: offline, category: category, deviceLibrary: offline ? nil : model.deviceLibraryID)
                    } label: {
                        LibraryCollectionTile(model: model, collection: collection, offline: offline, category: category)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private struct LibraryCollectionTile: View {
    let model: AppModel
    let collection: TrackCollection
    let offline: Bool
    let category: CollectionCategory

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let track = collection.tracks.first { CoverArt(model: model, track: track) }
            Text(collection.title).font(.headline).foregroundStyle(.primary).lineLimit(2)
            if category == .albums {
                Text(collection.subtitle).font(.subheadline).foregroundStyle(Prism.secondaryText).lineLimit(2)
            }
            Text(offline ? "\(collection.tracks.count) downloaded tracks" : model.isUsingDeviceLibrary ? "\(collection.tracks.count) tracks" : "\(collection.tracks.count) loaded tracks")
                .font(.caption).foregroundStyle(Prism.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Open collection")
    }
}

private struct CollectionListRow: View {
    let model: AppModel
    let collection: TrackCollection
    let offline: Bool
    let category: CollectionCategory
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            if let track = collection.tracks.first {
                CoverArt(model: model, track: track, pixels: 200)
                    .frame(width: dynamicTypeSize.isAccessibilitySize ? 56 : 72, height: dynamicTypeSize.isAccessibilitySize ? 56 : 72)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(collection.title).font(.headline).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if category == .albums {
                    Text(collection.subtitle).font(.subheadline).foregroundStyle(Prism.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(offline ? "\(collection.tracks.count) downloaded tracks" : model.isUsingDeviceLibrary ? "\(collection.tracks.count) tracks" : "\(collection.tracks.count) loaded tracks")
                    .font(.footnote).foregroundStyle(Prism.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(Prism.secondaryText)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

enum CollectionPlaylistAdditionRequest: Identifiable {
    case plex(LocalPlaylistAdditionRequest)
    case device(DevicePlaylistAdditionRequest)

    var id: UUID {
        switch self {
        case .plex(let request): request.id
        case .device(let request): request.id
        }
    }
}

struct CollectionDetailView: View {
    let model: AppModel
    let collection: TrackCollection
    var offline = false
    var category = CollectionCategory.albums
    var deviceLibrary: DeviceLibraryID? = nil
    @State private var snapshot: CollectionDetailSnapshot?
    @State private var additionRequest: CollectionPlaylistAdditionRequest?

    var body: some View {
        let library = deviceLibrary ?? (offline ? nil : model.deviceLibraryID)
        let registeredIDs = library == model.deviceLibraryID ? Set(model.localMusicRecords.filter { $0.id.libraryID == library }.map(\.id.mediaID)) : []
        let input = CollectionDetailInput(collection: collection, available: offline ? model.offlineTracks : model.tracks, downloads: model.offlineTracks, account: model.accountID, offline: offline, category: category, deviceLibrary: library, registeredDeviceIDs: registeredIDs)
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let snapshot, snapshot.input == input {
                    CollectionDetailHeader(model: model, collection: collection, tracks: snapshot.tracks, offline: offline, category: category, additionRequest: $additionRequest)
                    if let error = model.error { StatusMessage(title: error) }
                    if snapshot.tracks.isEmpty {
                        ContentUnavailableView(offline ? "No downloads in this collection" : library != nil ? "No device music in this collection" : "No loaded music in this collection", systemImage: offline ? "arrow.down.circle" : "music.note", description: Text(offline ? "These tracks are no longer downloaded on this device. Download them again from your library." : "Return to Library to choose another collection."))
                    } else {
                        if offline && snapshot.removedCount > 0 {
                            Label("\(snapshot.removedCount) tracks are no longer downloaded.", systemImage: "arrow.down.circle")
                                .font(.subheadline).foregroundStyle(Prism.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        CollectionTrackList(model: model, tracks: snapshot.tracks, downloadedIDs: snapshot.downloadedIDs, offline: offline)
                    }
                    if !offline, library == nil, let page = model.musicPageAction {
                        if page.problem == nil {
                            Text("This collection includes the music loaded so far. Load more to include additional tracks.")
                                .font(.subheadline).foregroundStyle(Prism.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        LibraryBrowserRecovery(model: model, offline: false)
                    }
                } else {
                    ProgressView("Preparing this collection…").frame(maxWidth: .infinity, minHeight: 240)
                }
            }
            .frame(maxWidth: 960, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .background { PrismBackground() }
        .navigationTitle(collection.title)
        .navigationBarTitleDisplayMode(.inline)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .task(id: input) {
            let prepared = await CollectionDetailIndex.prepare(input)
            guard !Task.isCancelled else { return }
            snapshot = prepared
        }
        .sheet(item: $additionRequest) { request in
            switch request {
            case .plex(let request):
                AddTracksToLocalPlaylistView(model: model.collection, request: request)
                    .id(request.id)
            case .device(let request):
                AddTracksToDevicePlaylistView(model: model, request: request)
                    .id(request.id)
            }
        }
    }
}

private struct CollectionDetailInput: Equatable, Sendable {
    let collection: TrackCollection
    let available: [Track]
    let downloads: [Track]
    let account: String?
    let offline: Bool
    let category: CollectionCategory
    var deviceLibrary: DeviceLibraryID? = nil
    var registeredDeviceIDs: Set<MediaID> = []
}

private struct CollectionDetailSnapshot: Sendable {
    let input: CollectionDetailInput
    let tracks: [Track]
    let downloadedIDs: Set<MediaID>
    let removedCount: Int
}

private enum CollectionDetailIndex {
    @concurrent static func prepare(_ input: CollectionDetailInput) async -> CollectionDetailSnapshot {
        let tracks = input.available.filter {
            (input.deviceLibrary != nil ? input.registeredDeviceIDs.contains($0.id) : $0.id.account == input.account)
                && (input.category == .artists ? ($0.artistID ?? $0.id) : ($0.albumID ?? $0.id)) == input.collection.id
        }
        let originalIDs = Set(input.collection.tracks.map(\.id))
        let currentIDs = Set(tracks.map(\.id))
        let saved = input.account.map {
            MusicSearchLibrary.downloadedIDs(in: tracks, retained: input.downloads, account: $0)
        } ?? []
        return CollectionDetailSnapshot(input: input, tracks: LibraryBrowserIndex.ordered(tracks, category: input.category),
                                        downloadedIDs: saved, removedCount: originalIDs.subtracting(currentIDs).count)
    }
}

private struct CollectionDetailHeader: View {
    let model: AppModel
    let collection: TrackCollection
    let tracks: [Track]
    let offline: Bool
    let category: CollectionCategory
    @Binding var additionRequest: CollectionPlaylistAdditionRequest?
    @State private var contentWidth = CGFloat.zero
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let sideBySide = contentWidth >= 620 && !dynamicTypeSize.isAccessibilitySize
        let layout = sideBySide
            ? AnyLayout(HStackLayout(alignment: .center, spacing: 28))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
        layout {
            CollectionDetailSleeve(model: model, track: tracks.first)
                .frame(width: sideBySide ? min(280, contentWidth * 0.36) : nil)
                .frame(maxWidth: sideBySide ? nil : .infinity)
            VStack(alignment: .leading, spacing: 12) {
                Text(category == .artists ? "Artist" : "Album")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Prism.secondaryText)
                Text(collection.title)
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if category == .albums {
                    Text(collection.subtitle).font(.title3).foregroundStyle(Prism.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(offline ? "\(tracks.count) downloaded tracks" : model.isUsingDeviceLibrary ? "\(tracks.count) tracks · \(tracks.count(where: model.canPlay)) playable" : "\(tracks.count) loaded tracks")
                    .font(.subheadline).foregroundStyle(Prism.secondaryText)
                if !tracks.isEmpty {
                    CollectionDetailActions(model: model, tracks: tracks, offline: offline, additionRequest: $additionRequest)
                    if !offline && model.isUsingDeviceLibrary && tracks.contains(where: { !model.canPlay($0) }) {
                        Text("Some originals are unavailable. Import the source again to restore missing music.")
                            .font(.footnote).foregroundStyle(Prism.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        DeviceMusicImportAction(model: model)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
        .task(id: collection.id) {
            if let track = tracks.first { await model.selectArtwork(for: track) }
        }
    }
}

private struct CollectionDetailActions: View {
    let model: AppModel
    let tracks: [Track]
    let offline: Bool
    @Binding var additionRequest: CollectionPlaylistAdditionRequest?
    @State private var availableWidth = CGFloat.zero
    @State private var additionError: String?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let isDevice = !offline && model.isUsingDeviceLibrary
        let session = model.libraryPresentationID
        let playableTracks = isDevice ? tracks.filter(model.canPlay) : tracks
        let canAddPlex = model.collection.account == model.accountID
            && model.collection.account != nil
            && !model.requiresProfileSelection
            && tracks.allSatisfy { $0.id.account == model.collection.account }
        let devicePlaylistTracks = isDevice ? tracks.filter { model.localRecord(for: $0)?.availability != .removed } : []
        let canAddDevice = isDevice && model.canUseSelectedLibrary
            && model.deviceCollection.libraryID == model.deviceLibraryID
            && !devicePlaylistTracks.isEmpty
            && devicePlaylistTracks.count <= DevicePlaylist.maximumEntries
            && devicePlaylistTracks.allSatisfy { model.localRecord(for: $0) != nil }
        let canAdd = canAddPlex || canAddDevice
        let layout = availableWidth >= 440 && !dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(HStackLayout(spacing: 12))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        VStack(alignment: .leading, spacing: 8) {
            GlassEffectContainer(spacing: 12) {
                layout {
                    Button {
                        model.requestPlayback(playableTracks, expectedContextID: session,
                                              playbackPolicy: offline ? .downloadedOnly : .automatic)
                    } label: {
                        Label(offline ? "Play downloaded tracks" : isDevice ? "Play available tracks" : "Play loaded tracks", systemImage: "play.fill")
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(playableTracks.isEmpty)
                    .accessibilityHint("Replaces the current queue with these tracks")
                    .accessibilityIdentifier(offline ? "offline.collection.play" : "library.collection.play")
                    if canAdd {
                        Button {
                            additionError = nil
                            if isDevice {
                                let available = tracks.filter { model.localRecord(for: $0)?.availability != .removed }
                                guard let request = DevicePlaylistAdditionRequest(model: model, tracks: available) else {
                                    additionError = String(localized: "This music is no longer available for addition. Choose it again from the current device library.")
                                    return
                                }
                                additionRequest = .device(request)
                                return
                            }
                            guard let account = model.collection.account, account == model.accountID,
                                  !model.requiresProfileSelection,
                                  !tracks.isEmpty, tracks.allSatisfy({ $0.id.account == account }) else { return }
                            additionRequest = .plex(LocalPlaylistAdditionRequest(account: account, accountSessionID: model.collection.accountSessionID, tracks: tracks))
                        } label: {
                            Label("Add to playlist", systemImage: "text.badge.plus")
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                        .accessibilityHint("Choose a playlist saved on this device")
                        .accessibilityIdentifier(offline ? "offline.collection.addtoplaylist" : isDevice ? "library.device.collection.addtoplaylist" : "library.collection.addtoplaylist")
                    }
                }
            }
            if isDevice {
                DeviceCollectionQueueMenu(model: model, tracks: tracks, additionRequest: $additionRequest)
            }
            if canAdd {
                Text(isDevice ? "Saved on this device · Not synced to Plex." : "Playlists are saved on this device.")
                    .font(.caption).foregroundStyle(Prism.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if canAddDevice && devicePlaylistTracks.count < tracks.count {
                    Text("\(tracks.count - devicePlaylistTracks.count) removed tracks won’t be added.")
                        .font(.caption).foregroundStyle(Prism.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if canAddDevice && devicePlaylistTracks.contains(where: { model.localRecord(for: $0)?.availability == .missing }) {
                    Text("Unavailable originals remain as playlist references.")
                        .font(.caption).foregroundStyle(Prism.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let additionError { StatusMessage(title: additionError) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
    }
}

private struct DeviceCollectionQueueMenu: View {
    let model: AppModel
    let tracks: [Track]
    @Binding var additionRequest: CollectionPlaylistAdditionRequest?
    @State private var mountID: UUID?
    @State private var isVisible = false
    @State private var rejected = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let request = DeviceQueueActionRequest(model: model, tracks: tracks)
        let openingMountID = mountID
        VStack(alignment: .leading, spacing: 8) {
            if let request {
                Menu {
                    DeviceQueueActions(model: model, request: request, isCurrentMount: {
                        openingMountID != nil && mountID == openingMountID && isVisible
                            && additionRequest == nil && !rejected
                    }, onRejection: {
                        guard request.presentationID == model.libraryPresentationID else { return }
                        rejected = true
                    })
                } label: {
                    Label("Add to Up Next", systemImage: "text.line.first.and.arrowtriangle.forward")
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .disabled(openingMountID == nil || request.playableTrackCount == 0)
                .accessibilityHint("Queue available originals without starting playback")
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("library.device.collection.queue.menu")
                Text("\(request.playableTrackCount) available tracks",
                     comment: "Available original occurrences in this album or artist collection; repeats count separately.")
                    .font(.caption).foregroundStyle(Prism.secondaryText)
                if request.unavailableTrackCount > 0 {
                    Text("\(request.unavailableTrackCount) unavailable tracks won’t be added.",
                         comment: "Known unavailable original occurrences omitted from queue additions; repeats count separately.")
                        .font(.caption).foregroundStyle(Prism.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Queue actions are unavailable. Return to Library to choose this collection again.")
                    .font(.caption).foregroundStyle(Prism.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.device.collection.queue")
        .onAppear {
            isVisible = true
            renewMount()
        }
        .onDisappear {
            isVisible = false
            mountID = nil
            rejected = false
        }
        .onChange(of: scenePhase) { _, _ in renewMount() }
        .onChange(of: additionRequest?.id) { _, _ in renewMount() }
        .onChange(of: rejected) { _, _ in renewMount() }
        .onChange(of: model.libraryPresentationID) { _, _ in
            mountID = nil
            rejected = false
        }
        .onChange(of: model.deviceCollection.librarySessionID) { _, _ in
            mountID = nil
            rejected = false
        }
        .alert("Music changed", isPresented: $rejected) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Nothing was added. The device library or available originals changed. Open the menu again to use the current collection.")
        }
    }

    private func renewMount() {
        mountID = isVisible && scenePhase == .active && additionRequest == nil && !rejected ? UUID() : nil
    }
}

private struct CollectionDetailSleeve: View {
    let model: AppModel
    let track: Track?

    var body: some View {
        ZStack {
            if let track { CoverArt(model: model, track: track, pixels: 800) }
            else { ArtworkPlaceholder().aspectRatio(1, contentMode: .fit) }
        }
            .frame(maxWidth: 300)
            .padding(16)
            .background { PrismRibbon().frame(height: 160) }
            .frame(maxWidth: .infinity)
    }
}

private struct CollectionTrackList: View {
    let model: AppModel
    let tracks: [Track]
    let downloadedIDs: Set<MediaID>
    let offline: Bool

    var body: some View {
        let session = model.libraryPresentationID
        LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(tracks) { track in
                if model.isUsingDeviceLibrary {
                    if let record = model.localRecord(for: track) {
                        DeviceMusicTrackRow(model: model, track: track, record: record,
                                            playbackPolicy: offline ? .downloadedOnly : .automatic) {
                            let available = tracks.filter(model.canPlay)
                            guard let index = available.firstIndex(of: track) else { return }
                            model.requestPlayback(available, startingAtIndex: index, expectedContextID: session,
                                                  playbackPolicy: offline ? .downloadedOnly : .automatic)
                        }
                    } else {
                        Text("This recording is unavailable in the selected device library.")
                            .font(.subheadline).foregroundStyle(Prism.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    TrackRow(model: model, track: track, isDownloaded: downloadedIDs.contains(track.id),
                             playbackPolicy: offline ? .downloadedOnly : .automatic) {
                        guard let index = tracks.firstIndex(of: track) else { return }
                        model.requestPlayback(tracks, startingAtIndex: index, expectedContextID: session,
                                              playbackPolicy: offline ? .downloadedOnly : .automatic)
                    }
                }
            }
        }
    }
}
