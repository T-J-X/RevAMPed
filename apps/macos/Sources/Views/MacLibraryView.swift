import SwiftUI
import Observation
import RevAMPedDomain

enum MacDestination: String, CaseIterable, Identifiable {
    case home = "Home", search = "Search", artists = "Artists", albums = "Albums"
    case songs = "Songs", playlists = "Playlists", downloads = "Downloads"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .home: "house"
        case .search: "magnifyingglass"
        case .artists: "person.2"
        case .albums: "square.stack"
        case .songs: "music.note"
        case .playlists: "music.note.list"
        case .downloads: "arrow.down.circle"
        }
    }
}

enum MacCollectionRoute: Hashable {
    case album(MediaID)
    case artist(MediaID)
    case playlist(MediaID)
    case localPlaylist(UUID)
    case devicePlaylist(DevicePlaylistID)
    case remotePlaylist(PlaylistMutationScope, UUID)
    case downloadedPlaylist(String, UUID)
}

@MainActor @Observable
private final class MacBrowseIndex {
    private(set) var albums: [MacAlbum] = []
    private(set) var artists: [MacArtist] = []
    private(set) var visibleAlbums: [MacAlbum] = []
    private(set) var visibleArtists: [MacArtist] = []
    private(set) var songs: [MacSongRow] = []
    private(set) var offlineAlbums: [MacAlbum] = []
    private(set) var retainedAlbums: [MacAlbum] = []
    private(set) var offlineSongs: [MacSongRow] = []

    func update(tracks: [Track], downloadedTracks: [Track], query: String) {
        albums = MacAlbum.grouped(tracks)
        artists = MacArtist.grouped(tracks)
        visibleAlbums = albums.filter { matches([$0.title, $0.artist], query) }
        visibleArtists = artists.filter { matches([$0.name], query) }
        let filteredTracks = tracks.filter { matches([$0.title, $0.artist, $0.album], query) }
        songs = MacSongRow.library(filteredTracks)
        let downloadedIDs = Set(downloadedTracks.map(\.id))
        let downloadedAlbumIDs = Set(downloadedTracks.map { $0.albumID ?? $0.id })
        let downloadedByID = Dictionary(downloadedTracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let knownMembers = tracks.filter { downloadedAlbumIDs.contains($0.albumID ?? $0.id) && !downloadedIDs.contains($0.id) }
        retainedAlbums = MacAlbum.grouped(Array(downloadedByID.values) + knownMembers)
        offlineSongs = MacSongRow.library(downloadedTracks.filter { matches([$0.title, $0.artist, $0.album], query) })
        offlineAlbums = retainedAlbums.filter { matches([$0.title, $0.artist], query) }
    }

    private func matches(_ values: [String], _ query: String) -> Bool {
        query.isEmpty || values.contains { $0.localizedStandardContains(query) }
    }
}

struct MacLibraryView: View {
    let model: MacAppModel
    var showMusicImport: (() -> Void)? = nil
    @State private var destination: MacDestination? = .home
    @State private var route: MacCollectionRoute?
    @State private var query = ""
    @State private var index = MacBrowseIndex()
    @State private var playlistPresentation = MacPlaylistPresentation()
    @SceneStorage("mac.queueVisible") private var queueVisible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationSplitView {
            MacSidebar(model: model, destination: $destination)
                .navigationSplitViewColumnWidth(min: 175, ideal: 210, max: 265)
        } detail: {
            VStack(spacing: 0) {
                MacConnectionNotice(model: model, showsConnectionPanel: model.tracks.isEmpty && destination != .downloads && model.signedIn)
                MacDestinationContent(
                    model: model, index: index, destination: destination ?? .home,
                    route: $route, query: query, browseAlbums: { destination = .albums },
                    browsePlaylists: { route = nil; query = ""; destination = .playlists },
                    addMusic: presentMusicImport, clearSearch: { query = "" }
                )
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
            .navigationTitle(route == nil ? (destination?.rawValue ?? "Home") : "RevAMPed")
            .navigationSubtitle(model.isUsingDeviceLibrary ? "On This Mac" : model.currentProfileDisplayName ?? "")
            .toolbar {
                if route != nil {
                    ToolbarItem(placement: .navigation) {
                        Button("Back", systemImage: "chevron.left") { route = nil }
                            .help("Back to \(destination?.rawValue ?? "Home")")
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
            .searchable(text: $query, prompt: destination == .downloads ? "Search downloads" : "Search your library")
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
        .tint(MacPalette.azure)
        .environment(playlistPresentation)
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
            route = nil
            query = ""
            destination = .home
            playlistPresentation.request = nil
            updateIndex()
        }
        .onChange(of: model.tracks, initial: true) { _, _ in updateIndex() }
        .onChange(of: model.downloadedIDs) { _, _ in updateIndex() }
        .onChange(of: model.downloadedTracks) { _, _ in updateIndex() }
        .onChange(of: query) { _, _ in updateIndex() }
        .onChange(of: destination) { _, newDestination in
            if newDestination == .playlists {
                switch route {
                case .localPlaylist, .devicePlaylist, .remotePlaylist: return
                default: break
                }
            }
            route = nil
        }
    }

    private func updateIndex() {
        index.update(tracks: model.tracks, downloadedTracks: model.downloadedTracks, query: query)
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
                Label("Home", systemImage: "house").tag(MacDestination.home).accessibilityIdentifier("destination-home")
                Label("Search", systemImage: "magnifyingglass").tag(MacDestination.search).accessibilityIdentifier("destination-search")
            }
            Section("Your Library") {
                Label("Artists", systemImage: "person.2").tag(MacDestination.artists).accessibilityIdentifier("destination-artists")
                Label("Albums", systemImage: "square.stack").tag(MacDestination.albums).accessibilityIdentifier("destination-albums")
                Label("Songs", systemImage: "music.note").tag(MacDestination.songs).accessibilityIdentifier("destination-songs")
                Label("Playlists", systemImage: "music.note.list").tag(MacDestination.playlists).accessibilityIdentifier("destination-playlists")
            }
            Section("Plex Offline") {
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
                Image(systemName: model.isUsingDeviceLibrary ? "internaldrive" : model.isDemo ? "sparkles" : "person.crop.circle")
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
        if model.isHomeProfileLocked { return "Plex profile locked" }
        return model.currentProfileDisplayName ?? (model.hasLinkedPlexAccount ? "Plex account linked" : "Choose your library")
    }
}

private struct MacConnectionNotice: View {
    let model: MacAppModel
    let showsConnectionPanel: Bool

    var body: some View {
        VStack(spacing: 0) {
            if model.isDemo {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles").foregroundStyle(MacPalette.orchid)
                    Text("Sample library").fontWeight(.semibold)
                    Text("Fictional music for exploring RevAMPed.").foregroundStyle(.secondary)
                    Spacer()
                    if model.hasLinkedPlexAccount {
                        Button("Choose Plex Profile…") {
                            Task { await model.presentProfilePicker() }
                        }
                        .disabled(model.isBusy || model.isLoadingHomeProfiles || model.isSelectingHomeProfile)
                    } else {
                        Button("Connect Plex") { model.connect() }.disabled(model.isBusy)
                    }
                }
                .font(.caption)
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
                Divider()
            }
            if !model.isDemo, !model.tracks.isEmpty, !model.catalogIsComplete {
                HStack(spacing: 8) {
                    Image(systemName: "rectangle.stack")
                    Text("Showing the music loaded so far.")
                    Spacer()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 22)
                .padding(.vertical, 8)
                Divider()
            }
            if !showsConnectionPanel, let message = model.message, !message.isEmpty {
                HStack(alignment: .center, spacing: 12) {
                    if model.isUsingDeviceLibrary || model.isLoadingDeviceLibrary {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(.secondary)
                    } else {
                        MacConnectionSymbol(model: model, size: 22)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        if !model.isUsingDeviceLibrary, !model.isLoadingDeviceLibrary,
                           model.isBusy || model.connectionStage == .failed {
                            Text(MacConnectionPresentation(model: model).title)
                                .font(.callout.weight(.semibold))
                        }
                        Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer(minLength: 12)
                    if !model.isUsingDeviceLibrary, !model.isLoadingDeviceLibrary,
                       model.isBusy || model.connectionStage == .failed || model.connectionStage == .cancelled {
                        MacConnectionActions(model: model, compact: true)
                    } else {
                        Button("Dismiss", systemImage: "xmark") { model.message = nil }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .help("Dismiss message")
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
                .accessibilityIdentifier("connection-status-banner")
                Divider()
            }
        }
    }
}

struct MacLibrarySourceMenu: View {
    let model: MacAppModel
    var title: String? = nil

    var body: some View {
        Menu {
            Section("Device Library") {
                Button {
                    let context = model.libraryPresentationID
                    Task {
                        guard model.libraryPresentationID == context else { return }
                        await model.selectDeviceLibrary()
                    }
                } label: {
                    if model.isUsingDeviceLibrary { Label("On This Mac", systemImage: "checkmark") }
                    else { Label("On This Mac", systemImage: "internaldrive") }
                }
                .disabled(model.isLoadingDeviceLibrary)
                .accessibilityIdentifier("library-source-device")
            }
            Section("Plex") {
                if model.isHomeProfileLocked || (model.hasLinkedPlexAccount && !model.signedIn) {
                    Button("Choose Plex Profile…", systemImage: "person.crop.circle") {
                        let context = model.libraryPresentationID
                        Task {
                            guard model.libraryPresentationID == context else { return }
                            await model.presentProfilePicker()
                        }
                    }
                    .disabled(model.isLoadingHomeProfiles || model.isSelectingHomeProfile)
                } else if model.servers.isEmpty {
                    if model.signedIn {
                        Button("Find Servers Again", systemImage: "arrow.clockwise") { model.refresh() }
                            .disabled(model.isBusy)
                    } else {
                        Button("Connect Plex") { model.connect() }.disabled(model.isBusy)
                    }
                } else {
                    Section("Server") {
                        ForEach(model.servers) { server in
                            Button {
                                model.selectServer(server)
                            } label: {
                                if server.id == model.selectedServerID { Label("\(server.name) (Current)", systemImage: "checkmark") }
                                else { Text(server.name) }
                            }
                            .disabled(model.isBusy)
                            .help(server.id == model.selectedServerID ? "Retry the connection to this server" : "Use this server")
                        }
                    }
                    Section("Music Library") {
                        ForEach(model.libraries) { library in
                            Button {
                                model.selectLibrary(library)
                            } label: {
                                if library.id == model.selectedLibraryID { Label(library.title, systemImage: "checkmark") }
                                else { Text(library.title) }
                            }
                            .disabled(model.isBusy || library.id == model.selectedLibraryID)
                        }
                    }
                }
            }
        } label: {
            Label(title ?? (model.isUsingDeviceLibrary ? "On This Mac" : model.signedIn ? "Plex Library" : "Library Source"),
                  systemImage: model.isUsingDeviceLibrary ? "internaldrive" : "externaldrive.connected.to.line.below")
        }
        .help("Choose On This Mac or a Plex music library")
        .accessibilityIdentifier("library-source-menu")
    }
}

@MainActor
struct MacConnectionPresentation {
    let title: String
    let detail: String
    let symbol: String

    init(model: MacAppModel) {
        if model.isUsingDeviceLibrary || model.isLoadingDeviceLibrary {
            title = model.isLoadingDeviceLibrary ? "Opening On This Mac" : "Your music on this Mac"
            detail = model.message ?? "Add music files to browse albums, build a queue and listen from your Mac."
            symbol = "internaldrive"
            return
        }
        if model.isHomeProfileLocked {
            title = "Choose your Plex profile"
            detail = "Your Plex account is linked. Choose and unlock a profile to browse its music and playlists."
            symbol = "person.crop.circle.badge.checkmark"
            return
        }
        switch model.connectionStage {
        case .restoringSession:
            title = "Checking your Plex connection"
            detail = "Looking for the account already linked to this Mac."
            symbol = "key.horizontal"
        case .openingBrowser:
            title = "Opening Plex in your browser"
            detail = "Plex will ask you to allow RevAMPed for Mac to access your music."
            symbol = "arrow.up.forward.app"
        case .waitingForAuthorization:
            title = "One more step in your browser"
            detail = model.connectionPollCount > 15
                ? "Still waiting for approval. Choose Allow for RevAMPed for Mac in your browser, or cancel to start again."
                : "Choose Allow for RevAMPed for Mac. This window updates when Plex confirms your approval."
            symbol = "macwindow.on.rectangle"
        case .findingServers:
            title = "Finding your music server"
            detail = "Your account is linked. Looking for the Plex servers you can access."
            symbol = "externaldrive.connected.to.line.below"
        case .loadingLibraries:
            title = "Finding your music libraries"
            detail = "Checking the music collections available on your selected server."
            symbol = "rectangle.stack"
        case .loadingMusic:
            title = "Loading your music"
            detail = "Bringing in your albums, songs, and playlists. Covers load as you browse."
            symbol = "music.note.list"
        case .failed:
            title = model.signedIn ? "Your music connection needs attention" : "Plex hasn’t connected yet"
            if model.signedIn, model.servers.count == 1, model.message?.localizedCaseInsensitiveContains("rejected access") == true {
                detail = "Your Plex account is linked, but this server rejected access. Retry the server connection. Music saved on this Mac is preserved."
            } else {
                detail = model.message ?? "Try again when your server is available. Music saved on this Mac stays here."
            }
            symbol = "exclamationmark.circle"
        case .cancelled:
            title = "Connection cancelled"
            detail = model.signedIn
                ? (model.servers.count > 1 ? "Your Plex account is still linked. Try again or choose another music server." : "Your Plex account is still linked. Try the server connection again when you’re ready.")
                : "You can connect when you’re ready, or take a look around the sample library."
            symbol = "pause.circle"
        case .connected:
            title = model.tracks.isEmpty ? "No music in this library yet" : "Your library is connected"
            detail = model.tracks.isEmpty
                ? "Choose another music library or refresh after adding music to Plex."
                : "Your albums, songs, and playlists are ready to browse."
            symbol = "music.note"
        case .idle:
            title = model.signedIn ? "Choose your music library" : "Bring your Plex music home"
            detail = model.signedIn
                ? "Choose a server and music library to start listening."
                : "Connect your personal library to browse albums, build a queue, and listen from your Mac."
            symbol = model.signedIn ? "externaldrive" : "link"
        }
    }
}

struct MacConnectionSymbol: View {
    let model: MacAppModel
    let size: CGFloat

    var body: some View {
        ZStack {
            if model.isBusy {
                ProgressView().controlSize(size > 30 ? .regular : .small)
            } else {
                Image(systemName: MacConnectionPresentation(model: model).symbol)
                    .font(.system(size: size * 0.65, weight: .medium))
                    .foregroundStyle(model.connectionStage == .failed ? Color.orange : MacPalette.azure)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct MacConnectionActions: View {
    let model: MacAppModel
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.isBusy {
                Button("Cancel", role: .cancel) { model.cancelConnection() }
                    .accessibilityIdentifier("connection-cancel")
            } else if model.signedIn {
                HStack(spacing: 10) {
                    if !model.servers.isEmpty {
                        MacLibrarySourceMenu(model: model, title: compact ? "Server" : "Server and Library")
                            .menuStyle(.borderedButton)
                            .fixedSize()
                    }
                    Button(model.connectionStage == .failed || model.connectionStage == .cancelled ? "Try Again" : "Refresh Library", systemImage: "arrow.clockwise") {
                        model.refresh()
                    }
                    .accessibilityIdentifier("connection-retry")
                }
            } else if !model.hasLinkedPlexAccount {
                Button(model.connectionStage == .failed || model.connectionStage == .cancelled ? "Try Connecting Again" : "Connect Plex", systemImage: "link") {
                    model.connect()
                }
                .buttonStyle(.glassProminent)
                .tint(MacPalette.azure)
                .accessibilityIdentifier("connect-plex")
            }
            if model.hasLinkedPlexAccount {
                Button("Choose Plex Profile…", systemImage: "person.crop.circle") {
                    Task { await model.presentProfilePicker() }
                }
                .buttonStyle(.glass)
                .disabled(model.isBusy || model.isLoadingHomeProfiles || model.isSelectingHomeProfile)
                .accessibilityIdentifier("choose-plex-profile")
            }
        }
        .controlSize(compact ? .small : .regular)
    }
}

private struct MacDestinationContent: View {
    let model: MacAppModel
    let index: MacBrowseIndex
    let destination: MacDestination
    @Binding var route: MacCollectionRoute?
    let query: String
    let browseAlbums: () -> Void
    let browsePlaylists: () -> Void
    let addMusic: () -> Void
    let clearSearch: () -> Void

    var body: some View {
        Group {
            if let route {
                MacRoutedCollection(model: model, index: index, route: route, offlineOnly: destination == .downloads)
            } else if model.isLoadingDeviceLibrary {
                ProgressView("Opening On This Mac…")
                    .accessibilityIdentifier("device-library-loading")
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
            } else if model.tracks.isEmpty && destination != .downloads && destination != .playlists {
                if model.isUsingDeviceLibrary || (!model.signedIn && !model.isBusy) {
                    MacMusicLibraryInvitation(model: model, destination: destination, addMusic: addMusic)
                } else {
                    MacWelcomeView(model: model)
                }
            } else if model.isUsingDeviceLibrary, hasNoSearchMatches {
                MacLibrarySearchEmpty(query: query, clearSearch: clearSearch, addMusic: addMusic)
            } else {
                switch destination {
                case .home:
                    MacHomeView(model: model, albums: index.visibleAlbums, openAlbum: { route = .album($0.id) }, browseAlbums: browseAlbums)
                case .albums:
                    MacAlbumsDestination(model: model, albums: index.visibleAlbums, openAlbum: { route = .album($0.id) })
                case .artists:
                    MacArtistsDestination(artists: index.visibleArtists, openArtist: { route = .artist($0.id) })
                case .songs, .search:
                    MacTrackTable(model: model, rows: index.songs)
                case .playlists:
                    MacPlaylistsDestination(model: model, query: query, openPlaylist: { route = .playlist($0.id) },
                        openLocalPlaylist: { route = .localPlaylist($0) }, openRemotePlaylist: { scope, context in
                            guard model.matchesRemotePlaylistContext(context), context.authorizes(scope) else { return }
                            route = .remotePlaylist(scope, context.id)
                        })
                case .downloads:
                    MacDownloadsDestination(model: model, albums: index.offlineAlbums, songs: index.offlineSongs,
                        query: query, clearSearch: clearSearch, browsePlaylists: browsePlaylists,
                        openAlbum: { route = .album($0.id) },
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
        case .playlists, .downloads: return false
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
                Image(systemName: "square.stack.3d.up")
                    .font(.system(size: 54, weight: .medium))
                    .foregroundStyle(LinearGradient(colors: [MacPalette.azure, MacPalette.orchid],
                                                    startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 92, height: 92)
                    .background { RoundedRectangle(cornerRadius: 24).fill(MacPalette.azure.opacity(0.10)) }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 12) {
                    Label("On This Mac", systemImage: "internaldrive")
                        .font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                    Text(title)
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                        .accessibilityAddTraits(.isHeader)
                    Text("Bring in your audio files. Browse albums and artists, then build your queue.")
                        .font(.title3).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Add Music…", systemImage: "plus", action: addMusic)
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("empty-library-add-music")
                Text("RevAMPed keeps its own copy. Your original files stay untouched.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !model.isUsingDeviceLibrary {
                    Divider().padding(.top, 12)
                    MacSecondaryPlexInvitation(model: model)
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(36)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("device-library-invitation")
    }

    private var title: String {
        guard model.isUsingDeviceLibrary else { return "Add your music" }
        switch destination {
        case .albums: return "Your albums start here"
        case .artists: return "Bring your favourite artists"
        case .songs, .search: return "Find your music here"
        case .home, .playlists, .downloads: return "Add your music"
        }
    }
}

private struct MacSecondaryPlexInvitation: View {
    let model: MacAppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Have a Plex music library?").font(.callout.weight(.semibold))
            Text("You can choose it separately from Library Source.")
                .font(.callout).foregroundStyle(.secondary)
            if model.hasLinkedPlexAccount || model.isHomeProfileLocked {
                Button("Choose Plex Profile…", systemImage: "person.crop.circle") {
                    let context = model.libraryPresentationID
                    Task {
                        guard model.libraryPresentationID == context else { return }
                        await model.presentProfilePicker()
                    }
                }
                .disabled(model.isLoadingHomeProfiles || model.isSelectingHomeProfile)
                .accessibilityIdentifier("empty-library-choose-plex")
            } else {
                Button("Connect Plex…", systemImage: "link") { model.connect() }
                    .disabled(model.isBusy)
                    .accessibilityIdentifier("empty-library-connect-plex")
            }
        }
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
            Label("Plex downloads", systemImage: "arrow.down.circle")
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("Choose a Plex profile to browse its saved music here. Your imported originals belong to On This Mac.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            MacLibrarySourceMenu(model: model, title: "Choose Plex Library…")
                .menuStyle(.borderedButton)
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier("device-plex-downloads-state")
    }
}

private struct MacRoutedCollection: View {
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
                    MacCollectionDetail(model: model, title: album.title, subtitle: albumSubtitle(album), seed: id.key, rows: MacSongRow.library(availableTracks(album)), isPlaylist: false, usesTrackArtwork: true)
                } else { missingCollection }
            case .artist(let id):
                if let artist = index.artists.first(where: { $0.id == id }) {
                    MacCollectionDetail(model: model, title: artist.name, subtitle: "Songs in your library", seed: id.key, rows: MacSongRow.library(artist.tracks), isPlaylist: false, usesTrackArtwork: false)
                } else { missingCollection }
            case .playlist(let id):
                if let playlist = model.playlists.first(where: { $0.id == id }) {
                    MacCollectionDetail(model: model, title: playlist.title, subtitle: playlist.summary, seed: id.key, rows: MacSongRow.playlist(playlist.entries), isPlaylist: true, usesTrackArtwork: false)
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
            await model.selectAtmosphere(for: track)
            guard !Task.isCancelled else { return }
            atmosphereRoute = route
        }
    }

    private var representativeTrack: Track? {
        switch route {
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

    private func availableTracks(_ album: MacAlbum) -> [Track] {
        offlineOnly ? album.tracks.filter { model.downloadedIDs.contains($0.id) } : album.tracks
    }

    private func albumSubtitle(_ album: MacAlbum) -> String {
        guard offlineOnly else { return album.artist }
        let ready = album.tracks.count { model.downloadedIDs.contains($0.id) }
        return "\(album.artist) · \(ready) songs downloaded"
    }
}
