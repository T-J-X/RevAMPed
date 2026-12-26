import SwiftUI
import DesignSystem
import LibraryStore
import RevAMPedDomain

struct MacWelcomeView: View {
    let model: MacAppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !model.hasLinkedPlexAccount, model.connectionStage == .idle {
                    MacPrismHero()
                }
                MacConnectionPanel(model: model)
            }
            .frame(maxWidth: 760)
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }
}

private struct MacConnectionPanel: View {
    let model: MacAppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            MacConnectionHeader(model: model)
            MacConnectionIdentity(model: model)
            if model.isBusy, !model.isHomeProfileLocked {
                MacConnectionProgress(model: model)
            }
            MacConnectionActions(model: model)
            if !model.hasLinkedPlexAccount, !model.isBusy {
                Divider()
                MacSampleLibraryInvitation(model: model)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { RoundedRectangle(cornerRadius: 20).fill(Color(nsColor: .controlBackgroundColor).opacity(0.75)) }
        .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 0.5) }
        .accessibilityIdentifier("connection-panel")
    }
}

private struct MacConnectionHeader: View {
    let model: MacAppModel

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            MacConnectionSymbol(model: model, size: 32)
                .padding(10)
                .background { RoundedRectangle(cornerRadius: 14).fill(MacPalette.azure.opacity(0.10)) }
            VStack(alignment: .leading, spacing: 8) {
                Text(MacConnectionPresentation(model: model).title)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("connection-stage-title")
                Text(MacConnectionPresentation(model: model).detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: 540, alignment: .leading)
            }
        }
    }
}

private struct MacSampleLibraryInvitation: View {
    let model: MacAppModel

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 20) {
                MacSampleLibraryCopy()
                    .frame(minWidth: 220, maxWidth: .infinity, alignment: .leading)
                MacSampleLibraryButton(model: model)
            }
            VStack(alignment: .leading, spacing: 12) {
                MacSampleLibraryCopy()
                MacSampleLibraryButton(model: model)
            }
        }
    }
}

private struct MacSampleLibraryCopy: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Explore a sample library").font(.callout.weight(.semibold))
            Text("Fictional albums and abstract covers, ready to browse.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct MacSampleLibraryButton: View {
    let model: MacAppModel

    var body: some View {
        Button("Explore Sample Library") { model.loadDemo() }
            .buttonStyle(.glass)
            .accessibilityIdentifier("sample-library")
    }
}

private struct MacConnectionIdentity: View {
    let model: MacAppModel

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                MacConnectionIdentityLabels(model: model)
            }
            VStack(alignment: .leading, spacing: 8) {
                MacConnectionIdentityLabels(model: model)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct MacConnectionIdentityLabels: View {
    let model: MacAppModel

    var body: some View {
        Group {
            if let name = model.currentProfileDisplayName {
                Label(name, systemImage: "person.crop.circle")
            } else if model.hasLinkedPlexAccount {
                Label("Plex account linked", systemImage: "checkmark.circle")
            }
            if let server = model.servers.first(where: { $0.id == model.selectedServerID }) {
                Label(server.name, systemImage: "externaldrive")
            }
        }
    }
}

private struct MacConnectionProgress: View {
    let model: MacAppModel

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) {
                MacConnectionStep(title: "Plex account", complete: model.hasLinkedPlexAccount)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                MacConnectionStep(title: "Music server", complete: !model.libraries.isEmpty)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                MacConnectionStep(title: "Your library", complete: model.catalogIsComplete)
            }
            VStack(alignment: .leading, spacing: 9) {
                MacConnectionStep(title: "Plex account", complete: model.hasLinkedPlexAccount)
                MacConnectionStep(title: "Music server", complete: !model.libraries.isEmpty)
                MacConnectionStep(title: "Your library", complete: model.catalogIsComplete)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

private struct MacConnectionStep: View {
    let title: String
    let complete: Bool

    var body: some View {
        Label(title, systemImage: complete ? "checkmark.circle.fill" : "circle")
            .font(.callout.weight(.medium))
            .foregroundStyle(complete ? Color.primary : Color.secondary)
            .accessibilityLabel("\(title), \(complete ? "ready" : "waiting")")
            .fixedSize()
    }
}

private struct MacPrismHero: View {
    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 22)
                .fill(LinearGradient(colors: [Color(red: 0.07, green: 0.11, blue: 0.30), Color(red: 0.15, green: 0.10, blue: 0.35)], startPoint: .leading, endPoint: .trailing))
            GeometryReader { geometry in
                PrismRibbon()
                    .environment(\.colorScheme, .dark)
                    .frame(width: geometry.size.width * 0.52, height: 145)
                    .offset(x: geometry.size.width * 0.57, y: -12)
                    .rotationEffect(.degrees(-12))
                    .shadow(color: MacPalette.orchid.opacity(0.22), radius: 18, x: 0, y: 12)
            }
            .clipped()
            VStack(alignment: .leading, spacing: 7) {
                Text("REVAMPED")
                    .font(.caption.weight(.semibold))
                    .tracking(2)
                    .foregroundStyle(MacPalette.glacier)
                Text("Your music, in full colour.")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 315, alignment: .leading)
            }
            .padding(24)
        }
        .frame(height: 120)
        .clipShape(.rect(cornerRadius: 22))
        .accessibilityElement(children: .combine)
    }
}

struct MacHomeView: View {
    let model: MacAppModel
    let albums: [MacAlbum]
    let openAlbum: (MacAlbum) -> Void
    let browseAlbums: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if albums.isEmpty {
                    MacEmptyState(title: "No matching albums", symbol: "magnifyingglass", message: "Try another album or artist name in the search field.")
                        .frame(minHeight: 260)
                } else if let album = albums.first {
                    MacAlbumSpotlight(model: model, album: album, openAlbum: { openAlbum(album) })
                    MacHomeAlbumSection(model: model, albums: Array(albums.prefix(12)), openAlbum: openAlbum, browseAlbums: browseAlbums)
                }
            }
            .padding(28)
        }
    }
}

private struct MacHomeAlbumSection: View {
    let model: MacAppModel
    let albums: [MacAlbum]
    let openAlbum: (MacAlbum) -> Void
    let browseAlbums: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Albums to explore").font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button("View All", action: browseAlbums)
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .accessibilityIdentifier("home-view-all-albums")
            }
            MacAlbumGrid(model: model, albums: albums, showsReadiness: false, openAlbum: openAlbum)
            Text("Abstract artwork is shown when a cover isn’t available.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct MacAlbumSpotlight: View {
    let model: MacAppModel
    let album: MacAlbum
    let openAlbum: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 28) {
                MacTrackArtwork(model: model, track: album.tracks.first, size: 200)
                    .shadow(color: .black.opacity(0.18), radius: 14, x: 0, y: 8)
                    .accessibilityHidden(true)
                MacSpotlightCopy(model: model, album: album, openAlbum: openAlbum)
                    .frame(minWidth: 240, maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .center, spacing: 20) {
                MacTrackArtwork(model: model, track: album.tracks.first, size: 120)
                    .shadow(color: .black.opacity(0.16), radius: 10, x: 0, y: 6)
                    .accessibilityHidden(true)
                MacSpotlightCopy(model: model, album: album, compact: true, openAlbum: openAlbum)
                    .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 16) {
                MacTrackArtwork(model: model, track: album.tracks.first, size: 120)
                    .accessibilityHidden(true)
                MacSpotlightCopy(model: model, album: album, compact: true, openAlbum: openAlbum)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: 1_000, alignment: .leading)
        .accessibilityIdentifier("home-album-spotlight")
    }
}

private struct MacSpotlightCopy: View {
    let model: MacAppModel
    let album: MacAlbum
    var compact = false
    let openAlbum: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(collectionSource)
                .font(.caption.weight(.semibold))
                .tracking(1.6)
                .foregroundStyle(.secondary)
            Text(album.title)
                .font(.system(compact ? .title2 : .largeTitle, design: .rounded, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(3)
                .help(album.title)
                .accessibilityAddTraits(.isHeader)
            Text(album.artist)
                .font(compact ? .body.weight(.medium) : .title3.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .help(album.artist)
            HStack(spacing: 8) {
                if let year = album.year { Text(year, format: .number.grouping(.never)) }
                if album.year != nil { Text("·").accessibilityHidden(true) }
                Text("\(album.tracks.count) songs")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            MacSpotlightActions(model: model, tracks: album.tracks, openAlbum: openAlbum)
                .padding(.top, 5)
        }
    }

    private var collectionSource: LocalizedStringKey {
        model.isDemo ? "FROM THE SAMPLE COLLECTION" : "FROM YOUR COLLECTION"
    }
}

private struct MacSpotlightActions: View {
    let model: MacAppModel
    let tracks: [Track]
    let openAlbum: () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    MacSpotlightActionButtons(model: model, tracks: tracks, openAlbum: openAlbum)
                }
                VStack(alignment: .leading, spacing: 10) {
                    MacSpotlightActionButtons(model: model, tracks: tracks, openAlbum: openAlbum)
                }
            }
        }
    }
}

private struct MacSpotlightActionButtons: View {
    let model: MacAppModel
    let tracks: [Track]
    let openAlbum: () -> Void

    var body: some View {
        Group {
            if !model.isDemo {
                Button("Play Album", systemImage: "play.fill") { model.play(tracks) }
                    .buttonStyle(.glassProminent)
                    .tint(MacPalette.azure)
                    .disabled(tracks.isEmpty || !tracks.allSatisfy { model.canPlay($0) })
                    .accessibilityIdentifier("home-play-album")
            }
            Button(openTitle, action: openAlbum)
                .buttonStyle(.glass)
                .accessibilityIdentifier("home-open-album")
        }
    }

    private var openTitle: LocalizedStringKey {
        model.isDemo ? "Explore Album" : "Open Album"
    }
}

struct MacAlbumsDestination: View {
    let model: MacAppModel
    let albums: [MacAlbum]
    let openAlbum: (MacAlbum) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                MacDestinationHeading(title: "Albums", subtitle: "\(albums.count) albums in your collection", symbol: "square.stack")
                MacAlbumGrid(model: model, albums: albums, showsReadiness: false, openAlbum: openAlbum)
            }
            .padding(28)
        }
        .overlay {
            if albums.isEmpty {
                MacEmptyState(title: "No matching albums", symbol: "square.stack", message: "Try another album or artist name.")
            }
        }
    }
}

struct MacArtistsDestination: View {
    let artists: [MacArtist]
    let openArtist: (MacArtist) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                MacDestinationHeading(title: "Artists", subtitle: "The people behind your collection", symbol: "person.2")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 220), spacing: 24)], spacing: 26) {
                    ForEach(artists) { artist in
                        Button { openArtist(artist) } label: {
                            VStack(spacing: 12) {
                                MacArtwork(seed: artist.id.key, size: 132)
                                    .clipShape(.circle)
                                    .accessibilityHidden(true)
                                Text(artist.name).font(.headline).lineLimit(2)
                                Text("\(artist.tracks.count) songs")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(28)
        }
    }
}

struct MacPlaylistsDestination: View {
    let model: MacAppModel
    let query: String
    let openPlaylist: (MusicPlaylist) -> Void
    let openLocalPlaylist: (UUID) -> Void
    var openRemotePlaylist: (PlaylistMutationScope, MacRemotePlaylistContext) -> Void = { _, _ in }
    @State private var visiblePlaylists: [MusicPlaylist] = []
    @State private var visibleLocalPlaylists: [LocalPlaylist] = []
    @State private var visibleRemotePlaylists: [MacRemotePlaylistPresentation] = []
    @State private var starterAlbum: MacAlbum?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                MacPlaylistGalleryHeader(model: model, showsCreationActions: !showsLocalPlaylistStarter)
                MacLocalPlaylistGallery(
                    model: model, playlists: visibleLocalPlaylists,
                    isSearching: isSearching, showsStarter: showsLocalPlaylistStarter,
                    starterAlbum: model.catalogIsComplete ? starterAlbum : nil, openPlaylist: openLocalPlaylist
                )
                MacPlexPlaylistGallery(
                    model: model, playlists: visiblePlaylists,
                    savedPlaylists: visibleRemotePlaylists, isSearching: isSearching,
                    openPlaylist: openPlaylist, openRemotePlaylist: openRemotePlaylist
                )
            }
            .padding(28)
        }
        .onChange(of: model.playlists, initial: true) { _, _ in updatePlaylists() }
        .onChange(of: model.localPlaylists, initial: true) { _, _ in updatePlaylists() }
        .onChange(of: model.remotePlaylistPresentations, initial: true) { _, _ in updatePlaylists() }
        .onChange(of: model.remotePlaylistContext?.id) { _, _ in updatePlaylists() }
        .onChange(of: query) { _, _ in updatePlaylists() }
        .onChange(of: model.tracks, initial: true) { _, tracks in
            guard let albumID = tracks.first(where: { $0.albumID != nil })?.albumID else {
                starterAlbum = nil
                return
            }
            starterAlbum = MacAlbum.grouped(tracks.filter { $0.albumID == albumID }).first
        }
        .accessibilityIdentifier("playlists-gallery")
    }

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var showsLocalPlaylistStarter: Bool {
        visibleLocalPlaylists.isEmpty && !isSearching
    }

    private func updatePlaylists() {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        visibleRemotePlaylists = model.remotePlaylistPresentations.filter {
            $0.context == model.remotePlaylistContext && $0.document != nil &&
            (search.isEmpty || $0.document?.projection.title.localizedStandardContains(search) == true)
        }
        let acknowledged = Set(model.remotePlaylistPresentations.compactMap { $0.document?.acknowledged?.scope })
        visiblePlaylists = model.playlists.filter { playlist in
            let scope = PlaylistMutationScope(account: playlist.id.account, server: playlist.id.server, target: .playlist(playlist.id.key))
            return !acknowledged.contains(scope) && (search.isEmpty || playlist.title.localizedStandardContains(search))
        }
        visibleLocalPlaylists = model.localPlaylists.filter { search.isEmpty || $0.title.localizedStandardContains(search) }
            .sorted {
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                return $0.id.uuidString < $1.id.uuidString
            }
    }
}

private struct MacPlaylistGalleryHeader: View {
    let model: MacAppModel
    let showsCreationActions: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 24) {
                MacDestinationHeading(title: "Playlists", subtitle: "Your music, in your order", symbol: "music.note.list")
                if showsCreationActions {
                    Spacer(minLength: 12)
                    MacPlaylistGalleryActions(model: model)
                }
            }
            VStack(alignment: .leading, spacing: 16) {
                MacDestinationHeading(title: "Playlists", subtitle: "Your music, in your order", symbol: "music.note.list")
                if showsCreationActions {
                    MacPlaylistGalleryActions(model: model)
                }
            }
        }
    }
}

private struct MacPlaylistGalleryActions: View {
    let model: MacAppModel
    var isStarter = false

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    MacPlaylistCreationButtons(model: model, isStarter: isStarter)
                }
                VStack(alignment: .leading, spacing: 10) {
                    MacPlaylistCreationButtons(model: model, isStarter: isStarter)
                }
            }
        }
        .controlSize(isStarter ? .regular : .large)
        .disabled(!model.canEditLocalPlaylists || model.isEditingLocalPlaylists)
    }
}

private struct MacPlaylistCreationButtons: View {
    let model: MacAppModel
    let isStarter: Bool
    @Environment(MacPlaylistPresentation.self) private var presentation

    var body: some View {
        Group {
            Button("New Playlist", systemImage: "plus") { presentation.presentCreate() }
                .buttonStyle(.glassProminent)
                .tint(MacPalette.azure)
                .help(model.canEditLocalPlaylists ? "Create a playlist saved on this Mac" : "Connect your Plex account to create a playlist")
                .accessibilityIdentifier(isStarter ? "starter-new-local-playlist" : "new-local-playlist")
            Button("Import…", systemImage: "square.and.arrow.down") { presentation.presentImport() }
                .buttonStyle(.glass)
                .help("Preview a RevAMPed JSON playlist before adding it to this Mac")
                .accessibilityIdentifier(isStarter ? "starter-import-local-playlist" : "import-local-playlist")
        }
    }
}

private struct MacLocalPlaylistGallery: View {
    let model: MacAppModel
    let playlists: [LocalPlaylist]
    let isSearching: Bool
    let showsStarter: Bool
    let starterAlbum: MacAlbum?
    let openPlaylist: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            MacPlaylistGallerySectionHeading(
                title: "On This Mac", symbol: "laptopcomputer", count: playlists.count,
                detail: "Saved for your account on this Mac. These playlists do not sync to Plex."
            )
            if !playlists.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 265), spacing: 24)], alignment: .leading, spacing: 28) {
                    ForEach(playlists) { playlist in
                        MacLocalPlaylistGalleryCard(model: model, playlist: playlist, open: { openPlaylist(playlist.id) })
                    }
                }
            } else if isSearching {
                MacPlaylistGalleryNotice(title: "No matching local playlists", message: "Try another playlist name or clear the search to see them all.", symbol: "magnifyingglass")
            } else if showsStarter {
                MacPlaylistStarter(model: model, album: starterAlbum)
            }
        }
        .accessibilityIdentifier("local-playlist-gallery")
    }
}

private struct MacPlexPlaylistGallery: View {
    let model: MacAppModel
    let playlists: [MusicPlaylist]
    let savedPlaylists: [MacRemotePlaylistPresentation]
    let isSearching: Bool
    let openPlaylist: (MusicPlaylist) -> Void
    let openRemotePlaylist: (PlaylistMutationScope, MacRemotePlaylistContext) -> Void
    @Environment(MacPlaylistPresentation.self) private var presentation

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 18) { heading; Spacer(minLength: 12); createButton }
                VStack(alignment: .leading, spacing: 14) { heading; createButton }
            }
            if let error = model.remotePlaylistError {
                MacPlaylistGalleryNotice(title: "Plex playlist editing is unavailable", message: error, symbol: "exclamationmark.circle")
            }
            if !savedPlaylists.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 265), spacing: 24)], alignment: .leading, spacing: 28) {
                    ForEach(savedPlaylists) { saved in
                        MacRemotePlaylistGalleryCard(model: model, presentation: saved) {
                            guard model.matchesRemotePlaylistContext(saved.context) else { return }
                            openRemotePlaylist(saved.scope, saved.context)
                        }
                    }
                }
            }
            if !playlists.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 265), spacing: 24)], alignment: .leading, spacing: 28) {
                    ForEach(playlists) { playlist in
                        let displayedContext = model.remotePlaylistContext
                        MacPlexPlaylistGalleryCard(model: model, playlist: playlist, open: {
                            if let displayedContext, !playlist.isSmart {
                                guard model.matchesRemotePlaylistContext(displayedContext) else { return }
                                let scope = PlaylistMutationScope(account: playlist.id.account, server: playlist.id.server, target: .playlist(playlist.id.key))
                                guard displayedContext.authorizes(scope) else { return }
                                openRemotePlaylist(scope, displayedContext)
                            } else { openPlaylist(playlist) }
                        })
                    }
                }
            } else if savedPlaylists.isEmpty && isSearching {
                MacPlaylistGalleryNotice(title: "No matching Plex playlists", message: "Try another playlist name or clear the search to see them all.", symbol: "magnifyingglass")
            } else if savedPlaylists.isEmpty && model.isBusy {
                ProgressView("Loading your Plex collection…")
                    .controlSize(.small)
                    .padding(.vertical, 18)
            } else if savedPlaylists.isEmpty {
                MacPlaylistGalleryNotice(
                    title: "Your Plex playlists belong here",
                    message: model.isHomeProfileLocked ? "Choose a Plex profile to browse its music playlists." : model.hasLinkedPlexAccount ? "Refresh your library to check for music playlists on your selected server." : "Connect your Plex account to browse your server’s music playlists.",
                    symbol: "music.note.list"
                )
            }
        }
        .accessibilityIdentifier("plex-playlist-gallery")
    }

    private var heading: some View {
        MacPlaylistGallerySectionHeading(
            title: model.isDemo ? "Sample Playlists" : "From Plex", symbol: "network",
            count: playlists.count + savedPlaylists.count,
            detail: model.isDemo ? "Fictional playlists from the sample library." : "Plex playlists and your saved pending copies."
        )
    }

    @ViewBuilder private var createButton: some View {
        if let displayedContext = model.remotePlaylistContext {
            Button("New Plex Playlist…", systemImage: "plus") {
                guard model.matchesRemotePlaylistContext(displayedContext) else { return }
                presentation.presentRemoteCreate(context: displayedContext)
            }
            .buttonStyle(.glassProminent).tint(MacPalette.azure)
            .disabled(model.isCreatingRemotePlaylist)
            .help("Create an empty or populated playlist for the selected Plex person")
            .accessibilityIdentifier("new-plex-playlist")
        }
    }
}

private struct MacRemotePlaylistGalleryCard: View {
    let model: MacAppModel
    let presentation: MacRemotePlaylistPresentation
    let open: () -> Void

    var body: some View {
        MacPlaylistGalleryCard(
            model: model, tracks: presentation.document?.projection.entries.map(\.track) ?? [], seed: "Saved Plex playlist",
            title: presentation.document?.projection.title ?? "Playlist",
            detail: "\(presentation.document?.projection.entries.count ?? 0) songs",
            kind: MacRemotePlaylistUI.statusTitle(presentation),
            identifier: "saved-plex-playlist-\(String(describing: presentation.scope.target))", open: open
        ) {
            Button("Open Saved Playlist", systemImage: "music.note.list", action: open)
        }
    }
}

private struct MacPlaylistGallerySectionHeading: View {
    let title: String
    let symbol: String
    let count: Int
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Label(title, systemImage: symbol).font(.title2.weight(.bold))
                Text(count, format: .number).font(.title3).foregroundStyle(.secondary)
            }
            Text(detail).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct MacPlaylistStarter: View {
    let model: MacAppModel
    let album: MacAlbum?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 20) {
                MacPlaylistArtwork(model: model, tracks: album?.tracks ?? [], seed: "local-playlist-starter", size: 96)
                    .accessibilityHidden(true)
                MacPlaylistStarterCopy(model: model, album: album)
                    .frame(minWidth: 280, maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .top, spacing: 16) {
                MacPlaylistArtwork(model: model, tracks: album?.tracks ?? [], seed: "local-playlist-starter", size: 64)
                    .accessibilityHidden(true)
                MacPlaylistStarterCopy(model: model, album: album)
                    .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 16) {
                MacPlaylistStarterCopy(model: model, album: album)
            }
        }
        .padding(20)
        .frame(maxWidth: 760, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 20)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.50))
        }
        .accessibilityIdentifier("local-playlist-starter")
    }
}

private struct MacPlaylistStarterCopy: View {
    let model: MacAppModel
    let album: MacAlbum?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Make room for your favourites.")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if model.canEditLocalPlaylists {
                Text("Create a playlist, then add songs from your library. Or import one you’ve saved.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                MacPlaylistGalleryActions(model: model, isStarter: true)
                if let album {
                    MacPlaylistStarterAlbumAction(model: model, album: album)
                }
            } else {
                Text(connectionDetail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.isRestoringAccount {
                    ProgressView("Restoring playlists…")
                        .controlSize(.small)
                } else {
                    MacConnectionActions(model: model, compact: true)
                }
            }
        }
    }

    private var connectionDetail: LocalizedStringKey {
        if model.isRestoringAccount {
            "Your playlists saved on this Mac are being restored."
        } else if model.isHomeProfileLocked {
            "Choose and unlock your Plex profile to create playlists saved on this Mac."
        } else if model.hasLinkedPlexAccount {
            "Choose your Plex profile to create playlists saved on this Mac."
        } else {
            "Connect your Plex account to create your own playlists on this Mac."
        }
    }
}

private struct MacPlaylistStarterAlbumAction: View {
    let model: MacAppModel
    let album: MacAlbum
    @Environment(MacPlaylistPresentation.self) private var presentation

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Or start with \(album.title) by \(album.artist).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .help("\(album.title) — \(album.artist)")
            Button("Start with This Album", systemImage: "plus") {
                presentation.presentCreate(tracks: album.tracks, suggestedTitle: album.title)
            }
            .buttonStyle(.glass)
            .disabled(model.isEditingLocalPlaylists)
            .accessibilityIdentifier("playlist-start-with-album")
        }
    }
}

private struct MacPlaylistGalleryNotice: View {
    let title: String
    let message: String
    let symbol: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(message).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 14)
        .accessibilityElement(children: .combine)
    }
}

private struct MacLocalPlaylistGalleryCard: View {
    let model: MacAppModel
    let playlist: LocalPlaylist
    let open: () -> Void
    @Environment(MacPlaylistPresentation.self) private var presentation

    var body: some View {
        MacPlaylistGalleryCard(
            model: model, tracks: playlist.entries.map(\.track), seed: playlist.id.uuidString,
            title: playlist.title, detail: "\(playlist.entries.count) songs", kind: "On This Mac",
            identifier: "local-playlist-\(playlist.id.uuidString)", open: open
        ) {
            Button("Open Playlist", systemImage: "music.note.list", action: open)
            Button("Rename…", systemImage: "pencil") { presentation.presentRename(playlist) }
                .disabled(!model.canEditLocalPlaylists || model.isEditingLocalPlaylists)
            Divider()
            Button("Add Songs to Another Playlist…", systemImage: "text.badge.plus") {
                presentation.presentAdd(playlist.entries.map(\.track))
            }
            .disabled(playlist.entries.isEmpty || !model.canEditLocalPlaylists || model.isEditingLocalPlaylists)
        }
    }
}

private struct MacPlexPlaylistGalleryCard: View {
    let model: MacAppModel
    let playlist: MusicPlaylist
    let open: () -> Void
    @Environment(MacPlaylistPresentation.self) private var presentation

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MacPlaylistGalleryCard(
                model: model, tracks: playlist.entries.map(\.track), seed: playlist.id.key,
                title: playlist.title, detail: countLabel, kind: playlist.isSmart ? "Smart playlist" : "Plex playlist",
                identifier: "plex-playlist-\(playlist.id.key)", open: open
            ) {
                Button("Open Playlist", systemImage: "music.note.list", action: open)
                if membershipIsComplete, !playlist.entries.isEmpty {
                    Button("Add Songs to Local Playlist…", systemImage: "text.badge.plus") {
                        presentation.presentAdd(playlist.entries.map(\.track))
                    }
                    .disabled(!model.canEditLocalPlaylists || model.isEditingLocalPlaylists)
                }
            }
            if let context = model.captureDownloadedPlaylistContext() {
                MacDownloadedPlaylistCaptureButton(model: model, playlist: playlist, context: context)
            }
        }
    }

    private var countLabel: String {
        if let count = playlist.totalCount { return "\(count) songs" }
        return "Open to view songs"
    }

    private var membershipIsComplete: Bool {
        playlist.totalCount == playlist.entries.count
    }
}

private struct MacPlaylistGalleryCard<Actions: View>: View {
    let model: MacAppModel
    let tracks: [Track]
    let seed: String
    let title: String
    let detail: String
    let kind: String
    let identifier: String
    let open: () -> Void
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 12) {
                    GeometryReader { geometry in
                        MacPlaylistArtwork(model: model, tracks: tracks, seed: seed, size: geometry.size.width)
                    }
                    .aspectRatio(1, contentMode: .fit)
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(title).font(.system(size: 15, weight: .semibold))
                            .lineLimit(2).multilineTextAlignment(.leading)
                        Text(detail).font(.callout).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Open \(title)")
            .accessibilityIdentifier(identifier)
            HStack(spacing: 6) {
                Text(kind).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Menu("Playlist Actions", systemImage: "ellipsis", content: actions)
                    .labelStyle(.iconOnly)
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Actions for \(title)")
                    .accessibilityLabel("Actions for \(title)")
            }
        }
        .contextMenu(menuItems: actions)
    }
}

struct MacDownloadsDestination: View {
    let model: MacAppModel
    let albums: [MacAlbum]
    let songs: [MacSongRow]
    let query: String
    let clearSearch: () -> Void
    let browsePlaylists: () -> Void
    let openAlbum: (MacAlbum) -> Void
    let openPlaylist: (String, MacDownloadedPlaylistContext) -> Void
    @AppStorage("mac.downloads.view") private var viewMode = "albums"

    var body: some View {
        VStack(spacing: 0) {
            MacDownloadedMusicDestinationHeader(model: model, viewMode: $viewMode).padding(28)
            if viewMode == "playlists" {
                MacDownloadedPlaylistShelf(model: model, query: query, clearSearch: clearSearch,
                    browsePlaylists: browsePlaylists, open: openPlaylist)
            } else if songs.isEmpty {
                MacEmptyState(title: "A place for your offline favourites", symbol: "arrow.down.circle", message: "Downloaded music will be ready to browse and play here, even when your server is out of reach.")
            } else if viewMode == "songs" {
                MacTrackTable(model: model, rows: songs)
            } else {
                ScrollView {
                    MacAlbumGrid(model: model, albums: albums, showsReadiness: true, openAlbum: openAlbum)
                        .padding(.horizontal, 28)
                        .padding(.bottom, 28)
                }
            }
        }
        .onChange(of: model.downloadedPlaylistSnapshots.count, initial: true) { _, count in
            // An empty/zero-available saved playlist is still a music collection.
            if songs.isEmpty, count > 0 { viewMode = "playlists" }
        }
    }
}

struct MacDestinationHeading: View {
    let title: String
    let subtitle: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.system(size: 29, weight: .bold, design: .rounded))
            Text(subtitle).foregroundStyle(.secondary)
        }
    }
}
