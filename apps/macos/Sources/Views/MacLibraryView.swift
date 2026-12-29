import Observation
import PlexKit
import RevAMPedDomain
import SwiftUI

enum MacDestination: String, CaseIterable, Identifiable {
    case home = "Listen", search = "Search", artists = "Artists", albums = "Albums"
    case songs = "Songs", favourites = "Favourites", playlists = "Playlists", downloads = "Downloads"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .home: "headphones"
        case .search: "magnifyingglass"
        case .artists: "person.2"
        case .albums: "square.stack"
        case .songs: "music.note"
        case .favourites: "heart"
        case .playlists: "music.note.list"
        case .downloads: "arrow.down.circle"
        }
    }
}

enum MacCollectionRoute: Hashable {
    case album(MediaID)
    case artist(MediaID)
    case playlist(MediaID)
    case personalPlaylists(UUID, window: UUID)
    case localPlaylist(UUID)
    case devicePlaylist(DevicePlaylistID)
    case remotePlaylist(PlaylistMutationScope, UUID)
    case downloadedPlaylist(String, UUID)

    var needsGroupedMusic: Bool {
        switch self {
        case .album, .artist: true
        default: false
        }
    }
}

struct MacLibraryView: View {
    let model: MacAppModel
    var showMusicImport: (() -> Void)? = nil
    @State private var destination: MacDestination? = .home
    @State private var route: MacCollectionRoute?
    @State private var query = ""
    @State private var search = MacMusicSearchSession()
    @State private var onlyOnDisk = false
    @State private var playlistPresentation = MacPlaylistPresentation()
    @SceneStorage("mac.queueVisible") private var queueVisible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow

    private var searchRequest: MacMusicSearchRequest {
        // Playlist shelves filter titles independently and need no music scan.
        MacMusicSearchRequest(destination == .playlists ? "" : query, scope: model.musicSearchScope,
                              onlyOnDisk: destination == .downloads || (destination == .search && onlyOnDisk))
    }

    var body: some View {
        let request = searchRequest
        let current = search.current(request)
        let policy: QueueEntryPlaybackPolicy = destination == .downloads ? .downloadedOnly : request.policy
        NavigationSplitView {
            MacSidebar(model: model, destination: $destination)
                .navigationSplitViewColumnWidth(min: 175, ideal: 210, max: 265)
        } detail: {
            VStack(spacing: 0) {
                MacLibraryNotice(model: model)
                MacDestinationContent(
                    model: model, index: current ?? MacBrowseIndex(), destination: destination ?? .home,
                    isPreparing: current == nil, offlineOnly: policy == .downloadedOnly,
                    onlyOnDisk: request.onlyOnDisk, showEverything: { onlyOnDisk = false },
                    route: $route, query: query, browseAlbums: { destination = .albums },
                    browsePlaylists: { route = nil; query = ""; destination = .playlists },
                    addMusic: presentMusicImport, clearSearch: { query = "" }
                )
                .environment(\.macPlaybackPolicy, policy)
                .environment(\.macSearchAdmission, current == nil ? nil : search.admission)
            }
            .macLocalMusicDropTarget(
                context: musicDropContext, canImport: model.canImportMusic,
                admission: acceptsMusicDrop,
                importMusic: { context, urls in
                    guard acceptsMusicDrop(context) else { return false }
                    await model.importMusic(urls)
                    return true
                },
                showImport: presentMusicImport
            )
            .background { MacContentBackground().backgroundExtensionEffect() }
            .navigationTitle(route == nil ? (destination?.rawValue ?? "Listen") : "RevAMPed")
            .toolbar {
                if route != nil {
                    ToolbarItem(placement: .navigation) {
                        Button("Back", systemImage: "chevron.left") {
                            if case .personalPlaylists(let epoch, let owner) = route,
                               model.personal.closeDetail(window: owner, epoch: epoch) { return }
                            route = nil
                        }
                            .help("Back to \(destination?.rawValue ?? "Listen")")
                    }
                }
                if route == nil && (destination == .search || !query.isEmpty) {
                    ToolbarItem(placement: .primaryAction) {
                        MacMusicSearchOptions(onlyOnDisk: $onlyOnDisk,
                            canFilter: destination == .search && request.scope.canFilter,
                            device: model.isUsingDeviceLibrary)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    MacLibrarySourceMenu(model: model)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(model.isImportingMusic ? "View Import" : "Add Music…", systemImage: "plus") {
                        presentMusicImport()
                    }
                    .help("Add music files to On This Mac, or view the current import")
                    .accessibilityIdentifier("library-add-music")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Refresh Library", systemImage: "arrow.clockwise") { model.refresh() }
                        .disabled(model.isBusy || !model.canUseSelectedLibrary)
                        .accessibilityIdentifier("library-refresh")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Queue", systemImage: "list.bullet") {
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { queueVisible.toggle() }
                    }
                    .help("Show or hide the queue")
                    .accessibilityIdentifier("queue-toggle")
                }
            }
            .macLibrarySearch(text: $query, destination: destination, hidden: route != nil ||
                              (model.isUsingDeviceLibrary && destination == .playlists),
                              downloaded: policy == .downloadedOnly)
            .inspector(isPresented: $queueVisible) {
                MacQueueInspector(model: model)
                    .inspectorColumnWidth(min: 250, ideal: 310, max: 380)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                MacPlayerBar(model: model)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .padding(.top, 8)
            }
        }
        .tint(MacPalette.action)
        .environment(playlistPresentation)
        .confirmationDialog("Remove individual downloads from this Mac?", isPresented: Binding(
            get: { playlistPresentation.downloadRemoval != nil },
            set: { if !$0 { playlistPresentation.downloadRemoval = nil } }
        ), titleVisibility: .visible, presenting: playlistPresentation.downloadRemoval) { removal in
            Button(removal.count == 1 ? "Remove Download" : "Remove Downloads", role: .destructive) {
                model.removeDownloads(removal, confirmation: removal.id)
            }
            .accessibilityIdentifier("downloads.remove.confirm")
            Button("Cancel", role: .cancel) {}
        } message: { removal in
            let amount = removal.count == 1 ? "One individual download" : "\(removal.count) individual downloads"
            Text("\(amount) will be removed. Saved playlists keep their copies. The original library is unchanged.")
        }
        .onChange(of: model.musicSearchScope) { _, _ in playlistPresentation.downloadRemoval = nil }
        .sheet(item: $playlistPresentation.songMix) { presentation in
            MacSongMixView(model: model, launch: presentation.launch)
        }
        .sheet(item: $playlistPresentation.request) { request in
            let context = model.libraryPresentationID
            MacPlaylistSheet(model: model, request: request, onCreated: { id in
                guard model.libraryPresentationID == context,
                      playlistPresentation.request?.id == request.id else { return }
                destination = .playlists
                route = .localPlaylist(id)
            }, onRemoteCreated: { receipt in
                guard model.libraryPresentationID == context,
                      playlistPresentation.request?.id == request.id,
                      model.matchesRemotePlaylistContext(receipt.context) else { return }
                destination = .playlists
                route = .remotePlaylist(receipt.scope, receipt.context.id)
            })
        }
        .onChange(of: model.personal.epoch) { _, epoch in
            if case .personalPlaylists(let previous, _) = route, previous != epoch { route = nil }
        }
        .onChange(of: model.remotePlaylistContext?.id) { _, newID in
            if case .remotePlaylist(_, let previousID) = route, previousID != newID { route = nil }
            if let request = playlistPresentation.request {
                switch request.purpose {
                case .remoteAdd(let addition), .remoteSaveQueue(let addition, _):
                    if addition.context.id != newID { playlistPresentation.request = nil }
                case .remoteCreate(let context, _, _):
                    if context.id != newID { playlistPresentation.request = nil }
                default: break
                }
            }
        }
        .onChange(of: model.downloadedPlaylistPresentationContext?.id) { _, newID in
            if case .downloadedPlaylist(_, let previousID) = route, previousID != newID { route = nil }
        }
        .onChange(of: model.libraryPresentationID) { _, _ in
            playlistPresentation.songMix = nil
            route = nil
            query = ""
            destination = .home
            playlistPresentation.request = nil
            onlyOnDisk = false
        }
        .task(id: request) {
            guard !Task.isCancelled, request == searchRequest else { return }
            await search.update(request, inventory: model.musicSearchInventory, groupCollections: true)
        }
        .onDisappear { search.retire(); playlistPresentation.downloadRemoval = nil }
        .onChange(of: destination) { _, newDestination in
            if newDestination == .playlists {
                switch route {
                case .localPlaylist, .devicePlaylist, .remotePlaylist, .personalPlaylists: return
                default: break
                }
            }
            route = nil
        }
    }

    private var musicDropContext: MacLocalMusicDropContext? {
        guard let library = model.deviceLibraryID,
              model.deviceCollection.libraryID == library else { return nil }
        return .init(library: library, session: model.deviceCollection.librarySessionID,
                     presentation: model.libraryPresentationID)
    }

    private func acceptsMusicDrop(_ context: MacLocalMusicDropContext) -> Bool {
        model.canImportMusic && musicDropContext == context && !Task.isCancelled
    }

    private func presentMusicImport() {
        if let showMusicImport { showMusicImport(); return }
        // Import owns its explicit device choice in the independent utility window.
        openWindow(id: "music-import")
    }
}

private struct MacSidebar: View {
    let model: MacAppModel
    @Binding var destination: MacDestination?

    var body: some View {
        List(selection: $destination) {
            Section {
                Label("Listen", systemImage: "headphones").tag(MacDestination.home).accessibilityIdentifier("destination-home")
                Label("Search", systemImage: "magnifyingglass").tag(MacDestination.search).accessibilityIdentifier("destination-search")
            }
            Section("Your Library") {
                Label("Artists", systemImage: "person.2").tag(MacDestination.artists).accessibilityIdentifier("destination-artists")
                Label("Albums", systemImage: "square.stack").tag(MacDestination.albums).accessibilityIdentifier("destination-albums")
                Label("Songs", systemImage: "music.note").tag(MacDestination.songs).accessibilityIdentifier("destination-songs")
                Label("Favourites", systemImage: "heart").tag(MacDestination.favourites).accessibilityIdentifier("destination-favourites")
                Label("Playlists", systemImage: "music.note.list").tag(MacDestination.playlists).accessibilityIdentifier("destination-playlists")
            }
            Section("Offline") {
                Label("Downloads", systemImage: "arrow.down.circle").tag(MacDestination.downloads).accessibilityIdentifier("destination-downloads")
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top) {
            HStack(spacing: 9) {
                Image(systemName: "waveform")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(LinearGradient(colors: [MacPalette.azure, MacPalette.orchid], startPoint: .leading, endPoint: .trailing))
                Text("RevAMPed").font(.system(size: 19, weight: .bold, design: .rounded))
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.top, 15)
            .padding(.bottom, 14)
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 8) {
                Image(systemName: model.isUsingDeviceLibrary ? "internaldrive" : model.isDemo ? "sparkles" : "music.note.house")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(sourceName).font(.caption.weight(.medium)).lineLimit(1)
                    if model.isImportingMusic {
                        Text(model.isCancellingMusicImport ? "Cancelling import…" : "Importing music…")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("library-source-status")
                Spacer()
                SettingsLink { Image(systemName: "gearshape") }
                    .buttonStyle(.plain)
                    .help("Settings")
            }
            .padding(16)
        }
    }

    private var sourceName: String {
        if model.isUsingDeviceLibrary { return "On This Mac" }
        if model.isDemo { return "Sample library" }
        return model.libraries.first(where: { $0.id == model.selectedLibraryID })?.title ?? "Your music"
    }
}

/// Keep provider details and authorization progress in Settings. This strip is only for library work.
private struct MacLibraryNotice: View {
    let model: MacAppModel

    var body: some View {
        if model.isDemo {
            Label("Sample collection · browsing only", systemImage: "sparkles")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22).padding(.vertical, 8)
        } else if let issue = model.privateListening.favouriteError {
            HStack(spacing: 10) {
                Text(issue).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Reload Favourites", systemImage: "arrow.clockwise") { model.privateListening.reload() }
                    .disabled(model.privateListening.isUpdating)
            }
            .padding(.horizontal, 22).padding(.vertical, 8)
        } else if let message = model.message, !message.isEmpty {
            HStack(spacing: 10) {
                Text(message).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Dismiss", systemImage: "xmark") { model.message = nil }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .help("Dismiss")
            }
            .padding(.horizontal, 22).padding(.vertical, 8)
        } else if !model.tracks.isEmpty, !model.catalogIsComplete {
            Label("Showing the music loaded so far.", systemImage: "rectangle.stack")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22).padding(.vertical, 8)
        }
    }
}

struct MacLibrarySourceMenu: View {
    let model: MacAppModel

    var body: some View {
        let context = model.libraryPresentationID
        Menu {
            Button {
                Task {
                    guard model.libraryPresentationID == context else { return }
                    await model.selectDeviceLibrary()
                }
            } label: {
                Label("On This Mac", systemImage: model.isUsingDeviceLibrary ? "checkmark" : "internaldrive")
            }
            .disabled(model.isLoadingDeviceLibrary || model.isUsingDeviceLibrary)
            .accessibilityIdentifier("library-source-device")
            Divider()
            MacConnectedServicesLink(model: model)
        } label: {
            Label("Music Library", systemImage: "music.note.house")
        }
        .help("Choose a library")
        .accessibilityIdentifier("library-source-menu")
    }
}

private struct MacDestinationContent: View {
    let model: MacAppModel
    let index: MacBrowseIndex
    let destination: MacDestination
    let isPreparing: Bool
    let offlineOnly: Bool
    let onlyOnDisk: Bool
    let showEverything: () -> Void
    @Binding var route: MacCollectionRoute?
    let query: String
    let browseAlbums: () -> Void
    let browsePlaylists: () -> Void
    let addMusic: () -> Void
    let clearSearch: () -> Void

    var body: some View {
        Group {
            if model.downloadsRequireReopen, model.canUseSelectedLibrary, !model.isUsingDeviceLibrary,
               destination == .downloads || (destination == .search && offlineOnly) {
                MacEmptyState(title: "Reopen your library", symbol: "arrow.clockwise",
                    message: "The last save couldn’t be confirmed. Quit and reopen RevAMPed to check your saved songs and playlists.")
                    .accessibilityIdentifier("downloads-reopen-library")
            } else if let route {
                if isPreparing && route.needsGroupedMusic {
                    ProgressView("Opening collection…")
                } else {
                    MacRoutedCollection(model: model, index: index, route: route, offlineOnly: offlineOnly)
                }
            } else if model.isLoadingDeviceLibrary {
                ProgressView("Opening On This Mac…")
                    .accessibilityIdentifier("device-library-loading")
            } else if model.isRestoringAccount || (model.signedIn && model.isBusy && model.tracks.isEmpty && destination != .downloads) {
                ProgressView("Opening your library…")
            } else if !model.isDemo, !model.signedIn, !model.isUsingDeviceLibrary {
                MacMusicLibraryInvitation(model: model, destination: destination, addMusic: addMusic)
            } else if MusicSearchQuery(query).isTooLong && !(model.isUsingDeviceLibrary && destination == .playlists) {
                MacMusicSearchLimit(clearSearch: clearSearch)
            } else if model.isUsingDeviceLibrary, destination == .playlists {
                let presentation = model.libraryPresentationID
                let session = model.deviceCollection.librarySessionID
                MacDevicePlaylistShelf(model: model) { playlistID in
                    guard model.isUsingDeviceLibrary,
                          model.deviceLibraryID == playlistID.libraryID,
                          model.deviceCollection.libraryID == playlistID.libraryID,
                          model.libraryPresentationID == presentation,
                          model.deviceCollection.librarySessionID == session else { return }
                    route = .devicePlaylist(playlistID)
                }
                .id(session)
                .id(presentation)
            } else if model.isUsingDeviceLibrary, destination == .downloads {
                MacDeviceDownloadsState(model: model)
            } else if isPreparing && destination != .playlists {
                ProgressView(query.isEmpty ? "Preparing your music…" : "Searching…")
                    .accessibilityIdentifier("library-search-preparing")
            } else if destination == .search && onlyOnDisk && index.songs.isEmpty {
                ContentUnavailableView {
                    Label(offlineOnly ? "No matching downloads" : "No matching available songs",
                          systemImage: offlineOnly ? "arrow.down.circle" : "internaldrive")
                } description: {
                    Text(offlineOnly ? "Only saved originals are included." : "Missing originals are hidden.")
                } actions: {
                    if !model.musicSearchScope.requiresSavedOriginals {
                        Button("Show All Songs", action: showEverything)
                    }
                    if !query.isEmpty { Button("Clear Search", action: clearSearch) }
                }
                .accessibilityIdentifier("library-search-local-empty")
            } else if model.tracks.isEmpty && !offlineOnly && destination != .downloads && destination != .playlists {
                MacMusicLibraryInvitation(model: model, destination: destination, addMusic: addMusic)
            } else if hasNoSearchMatches {
                MacLibrarySearchEmpty(query: query, clearSearch: clearSearch, addMusic: addMusic)
            } else {
                switch destination {
                case .home:
                    MacHomeView(model: model, albums: index.visibleAlbums, showsDaily: query.isEmpty, openAlbum: { route = .album($0.id) }, browseAlbums: browseAlbums)
                case .albums:
                    MacAlbumsDestination(model: model, albums: index.visibleAlbums, openAlbum: { route = .album($0.id) })
                case .artists:
                    MacArtistsDestination(model: model, artists: index.visibleArtists, openArtist: { route = .artist($0.id) })
                case .songs, .search:
                    VStack(spacing: 0) {
                        if onlyOnDisk {
                            MacMusicSearchBanner(offline: offlineOnly, canReset: !model.musicSearchScope.requiresSavedOriginals,
                                                 reset: showEverything)
                        }
                        MacTrackTable(model: model, rows: index.songs)
                    }
                case .favourites:
                    MacFavouritesDestination(model: model, songs: index.songs, isSearching: !query.isEmpty)
                case .playlists:
                    MacPlaylistsDestination(model: model, query: query, openPlaylist: { route = .playlist($0.id) },
                        openLocalPlaylist: { route = .localPlaylist($0) }, openPersonalPlaylists: { context in
                            guard model.personalPlaylistContext == context else { return }
                            route = .personalPlaylists(context.profileID, window: UUID())
                        }, openRemotePlaylist: { scope, context in
                            guard model.matchesRemotePlaylistContext(context), context.authorizes(scope) else { return }
                            route = .remotePlaylist(scope, context.id)
                        })
                case .downloads:
                    MacDownloadsDestination(model: model, artists: index.visibleArtists, albums: index.visibleAlbums, songs: index.songs,
                        query: query, clearSearch: clearSearch, browsePlaylists: browsePlaylists,
                        openAlbum: { route = .album($0.id) },
                        openArtist: { route = .artist($0.id) },
                        openPlaylist: { id, context in
                            guard model.matchesDownloadedPlaylistContext(context) else { return }
                            route = .downloadedPlaylist(id, context.id)
                        })
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var hasNoSearchMatches: Bool {
        guard !query.isEmpty else { return false }
        switch destination {
        case .home, .albums: return index.visibleAlbums.isEmpty
        case .artists: return index.visibleArtists.isEmpty
        case .songs, .search: return index.songs.isEmpty
        case .favourites, .playlists, .downloads: return false
        }
    }
}

/// Empty content invites a genuine import without requiring Plex authorization.
private struct MacMusicLibraryInvitation: View {
    let model: MacAppModel
    let destination: MacDestination
    let addMusic: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                MacPrismHero()
                VStack(alignment: .leading, spacing: 12) {
                    Text(title)
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                        .accessibilityAddTraits(.isHeader)
                    Text(detail)
                        .font(.title3).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                GlassEffectContainer(spacing: 8) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 14) { invitationActions }
                        VStack(alignment: .leading, spacing: 14) { invitationActions }
                    }
                    .controlSize(.large)
                }
                Text("RevAMPed copies imported music into its library. Your original files stay untouched.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                #if DEBUG
                if !model.isUsingDeviceLibrary, !model.signedIn, !model.hasLinkedPlexAccount, !model.isBusy {
                    Button("Explore Sample Library") { model.loadDemo() }
                        .buttonStyle(.link)
                        .accessibilityIdentifier("sample-library")
                }
                #endif
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(36)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("device-library-invitation")
    }

    @ViewBuilder private var invitationActions: some View {
        Button("Add Music…", systemImage: "plus", action: addMusic)
            .buttonStyle(.glassProminent)
            .accessibilityIdentifier("empty-library-add-music")
        MacConnectedServicesLink(model: model).buttonStyle(.glass)
    }

    private var detail: LocalizedStringKey {
        if model.signedIn {
            "Check which library is selected in Settings, or add files on this Mac."
        } else if model.isHomeProfileLocked && !model.isUsingDeviceLibrary {
            "Your library is locked. Reopen it in Settings or add music on this Mac."
        } else {
            "Add audio files from this Mac or choose a library in Settings."
        }
    }

    private var title: LocalizedStringKey {
        if model.signedIn { return "No music loaded" }
        guard model.isUsingDeviceLibrary else { return "Your library" }
        switch destination {
        case .albums: return "Your albums start here"
        case .artists: return "Bring your favourite artists"
        case .songs, .search: return "Find your music here"
        case .home, .favourites, .playlists, .downloads: return "Add your music"
        }
    }
}

private extension View {
    @ViewBuilder func macLibrarySearch(text: Binding<String>, destination: MacDestination?, hidden: Bool,
                                       downloaded: Bool) -> some View {
        if hidden {
            self
        } else if destination == .playlists {
            searchable(text: text, prompt: "Search playlist names")
        } else if downloaded {
            searchable(text: text, prompt: "Search downloads")
        } else {
            searchable(text: text, prompt: "Search your library")
        }
    }
}

struct MacMusicSearchOptions: View {
    @Binding var onlyOnDisk: Bool
    let canFilter: Bool
    let device: Bool
    @State private var showingOptions = false

    var body: some View {
        Button {
            showingOptions.toggle()
        } label: {
            Label("Search Options", systemImage: canFilter && onlyOnDisk
                  ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .help("Search by artist, album, genre, year or source format")
        .accessibilityIdentifier("music-search-options")
        .accessibilityValue(canFilter && onlyOnDisk ? (device ? "Available songs only" : "Downloads only") : "")
        .popover(isPresented: $showingOptions) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Search your music").font(.headline).accessibilityAddTraits(.isHeader)
                    if canFilter {
                        Toggle(device ? "Available songs only" : "Downloads only", isOn: $onlyOnDisk)
                            .toggleStyle(.switch)
                            .accessibilityIdentifier("music-search-on-disk")
                        Text(device ? "Hide missing originals." : "Play only the saved edition, even when online.")
                            .foregroundStyle(.secondary)
                        Divider()
                    }
                    Text("Combine words from the same song. Use quotes for a phrase.")
                    Text(verbatim: "artist:\"Café Arcade\" year:1990-2000")
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                    Text("Narrow by title, artist, album, genre, year, codec or format. Use codec:flac for the exact codec. A format can also match a container.")
                    Text("Only known tags are searched on this Mac. Playlist names match plain words or title.")
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
            }
            .frame(width: 326, height: canFilter ? 352 : 284)
        }
    }
}

struct MacMusicSearchLimit: View {
    let clearSearch: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Shorten your search", systemImage: "magnifyingglass")
        } description: {
            Text("Use up to 32 terms and 512 bytes. Quoted phrases count as one term.")
        } actions: {
            Button("Clear Search", action: clearSearch)
        }
        .accessibilityIdentifier("music-search-limit")
    }
}

struct MacMusicSearchBanner: View {
    let offline: Bool
    let canReset: Bool
    let reset: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Label(offline ? "Downloads only" : "Available songs only",
                  systemImage: offline ? "arrow.down.circle" : "internaldrive")
            Spacer()
            if canReset { Button("Show All Songs", action: reset).buttonStyle(.link) }
        }
        .font(.callout)
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .accessibilityIdentifier("music-search-filter-status")
    }
}

private struct MacLibrarySearchEmpty: View {
    let query: String
    let clearSearch: () -> Void
    let addMusic: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("No matching music", systemImage: "magnifyingglass")
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("No matches for “\(query)”. Try another title, album or artist.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 12) {
                    Button("Clear Search", action: clearSearch).buttonStyle(.glass)
                        .accessibilityIdentifier("library-clear-search")
                    Button("Add Music…", systemImage: "plus", action: addMusic).buttonStyle(.glass)
                        .accessibilityIdentifier("search-add-music")
                }
            }
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier("device-library-search-empty")
    }
}

private struct MacDeviceDownloadsState: View {
    let model: MacAppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Downloads", systemImage: "arrow.down.circle")
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("Your imported originals are already on this Mac. Open another library in Settings to see its saved downloads.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            MacConnectedServicesLink(model: model).buttonStyle(.glass)
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier("device-plex-downloads-state")
    }
}

private struct MacRoutedCollection: View {
    @Environment(\.macSearchAdmission) private var search
    let model: MacAppModel
    let index: MacBrowseIndex
    let route: MacCollectionRoute
    let offlineOnly: Bool
    @State private var atmosphereRoute: MacCollectionRoute?

    private struct AtmosphereRequest: Equatable {
        let route: MacCollectionRoute
        let trackID: MediaID?
    }

    var body: some View {
        Group {
            switch route {
            case .personalPlaylists(let epoch, let window):
                if let context = model.personalPlaylistContext, context.profileID == epoch {
                    MacPersonalPlaylistsView(model: model, context: context, window: window).id(window)
                } else { missingCollection }
            case .localPlaylist(let id):
                MacLocalPlaylistView(model: model, playlistID: id)
            case .devicePlaylist(let id):
                if model.isUsingDeviceLibrary, model.deviceLibraryID == id.libraryID,
                   model.deviceCollection.libraryID == id.libraryID {
                    MacDevicePlaylistDetail(model: model, playlistID: id)
                        .id(id)
                        .id(model.deviceCollection.librarySessionID)
                        .id(model.libraryPresentationID)
                } else { missingCollection }
            case .remotePlaylist(let scope, let contextID):
                if let context = model.remotePlaylistContext, context.id == contextID,
                   model.matchesRemotePlaylistContext(context), context.authorizes(scope) {
                    MacRemotePlaylistDetail(model: model, scope: scope, context: context)
                        .id(scope).id(context.id)
                } else { missingCollection }
            case .downloadedPlaylist(let id, let contextID):
                if let context = model.captureDownloadedPlaylistContext(), context.id == contextID,
                   model.matchesDownloadedPlaylistContext(context) {
                    MacDownloadedPlaylistDetail(model: model, collectionID: id, context: context)
                        .id(id).id(context.id)
                } else { missingCollection }
            case .album(let id):
                if let album = (offlineOnly ? index.retainedAlbums : index.albums).first(where: { $0.id == id }) {
                    let plan = model.albumPlayback(album.tracks, policy: offlineOnly ? .downloadedOnly : .automatic, search: search)
                    MacCollectionDetail(model: model, title: album.title, subtitle: album.artist, seed: id.key,
                        rows: MacSongRow.library(offlineOnly ? plan.selection.tracks : album.tracks),
                        isPlaylist: false, usesTrackArtwork: true, albumPlayback: plan)
                } else { missingCollection }
            case .artist(let id):
                if let artist = index.artists.first(where: { $0.id == id }) {
                    MacCollectionDetail(model: model, title: artist.name,
                        subtitle: offlineOnly ? "Saved songs on this Mac" : "Songs in your library",
                        seed: id.key, rows: MacSongRow.library(artist.tracks), isPlaylist: false, usesTrackArtwork: true)
                } else { missingCollection }
            case .playlist(let id):
                if let playlist = model.playlists.first(where: { $0.id == id }) {
                    MacCollectionDetail(model: model, title: playlist.title, subtitle: playlist.summary, seed: id.key, rows: MacSongRow.playlist(playlist.entries), isPlaylist: true, usesTrackArtwork: false)
                        .safeAreaInset(edge: .bottom) {
                            if model.canRequestOfflineOriginals, let read = model.playlistReadIDs[playlist.id],
                               let context = model.captureDownloadedPlaylistContext() {
                                MacDownloadedPlaylistCaptureButton(model: model, playlist: playlist,
                                    review: .loaded(read), context: context)
                                    .padding()
                            }
                        }
                        .task(id: playlist.id) { model.loadPlaylist(playlist) }
                } else { missingCollection }
            }
        }
        .task(id: AtmosphereRequest(route: route, trackID: representativeTrack?.id)) {
            // A playlist may load after navigation. Select its first cover once;
            // row appearances, sorting, and later edits never drive the atmosphere.
            guard !model.isDemo, atmosphereRoute != route else { return }
            guard let track = representativeTrack else {
                if !waitsForPlaylistEntries { atmosphereRoute = route }
                return
            }
            await model.selectAtmosphere(for: track, cacheOnly: offlineOnly)
            guard !Task.isCancelled else { return }
            atmosphereRoute = route
        }
    }

    private var representativeTrack: Track? {
        switch route {
        case .personalPlaylists: return nil
        case .album(let id):
            return representative(in: (offlineOnly ? index.retainedAlbums : index.albums).first { $0.id == id }?.tracks ?? [])
        case .artist(let id):
            return representative(in: index.artists.first { $0.id == id }?.tracks ?? [])
        case .playlist(let id):
            return representative(in: (model.playlists.first { $0.id == id }?.entries ?? []).lazy.map(\.track))
        case .localPlaylist(let id):
            return representative(in: (model.localPlaylists.first { $0.id == id }?.entries ?? []).lazy.map(\.track))
        case .devicePlaylist(let id):
            let records = Dictionary(model.localMusicRecords.map { ($0.id, $0.track) }, uniquingKeysWith: { first, _ in first })
            return representative(in: (model.deviceCollection.playlist(id)?.entries ?? []).compactMap { records[$0.recordingID] })
        case .downloadedPlaylist:
            // Saved-copy browsing is cache-only. Its covers use the dedicated facade;
            // this remote atmosphere path must not authorize an offline cover request.
            return nil
        case .remotePlaylist(let scope, let contextID):
            guard let context = model.remotePlaylistContext, context.id == contextID,
                  model.matchesRemotePlaylistContext(context) else { return nil }
            let saved = MacRemotePlaylistUI.presentation(model, scope: scope, context: context)
            if let document = saved?.document { return representative(in: document.projection.entries.lazy.map(\.track)) }
            if case .unavailable(.readOnly) = saved?.readState, case .playlist(let key) = scope.target {
                return representative(in: (model.playlists.first {
                    $0.id.key == key && $0.id.account == scope.account && $0.id.server == scope.server
                }?.entries ?? []).lazy.map(\.track))
            }
            return nil
        }
    }

    private var waitsForPlaylistEntries: Bool {
        switch route {
        case .playlist(let id):
            guard let playlist = model.playlists.first(where: { $0.id == id }) else { return false }
            return playlist.entries.isEmpty && playlist.totalCount != 0
        case .remotePlaylist(let scope, let contextID):
            guard let context = model.remotePlaylistContext, context.id == contextID,
                  model.matchesRemotePlaylistContext(context) else { return false }
            guard let saved = MacRemotePlaylistUI.presentation(model, scope: scope, context: context) else { return true }
            if saved.readState == .loading { return true }
            if saved.document != nil { return false }
            if case .unavailable(.readOnly) = saved.readState, case .playlist(let key) = scope.target,
               let playlist = model.playlists.first(where: {
                   $0.id.key == key && $0.id.account == scope.account && $0.id.server == scope.server
               }) {
                return playlist.entries.isEmpty && playlist.totalCount != 0
            }
            // A failed or not-visible first read is not a complete empty result.
            // A later explicit successful reload may still supply this route's first cover.
            return true
        default: return false
        }
    }

    private func representative(in tracks: some Collection<Track>) -> Track? {
        return tracks.first { $0.artworkPath?.isEmpty == false } ?? tracks.first
    }

    private var missingCollection: some View {
        MacEmptyState(title: "Collection unavailable", symbol: "square.stack", message: "Go back to browse the current library.")
    }

}
