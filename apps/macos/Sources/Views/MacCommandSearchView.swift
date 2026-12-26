import RevAMPedDomain
import SwiftUI

/// A keyboard-first entry to commands and music in the explicitly selected library.
@MainActor
struct MacCommandSearchView: View {
    let model: MacAppModel
    @State private var query = ""
    @State private var results: [MacSearchResult] = []
    @State private var selection: MacSearchResult.ID?
    @State private var catalog: MacMusicIntentCatalog?
    @State private var catalogScope: MacCommandSearchScope?
    @State private var catalogIsCurrent = false
    @State private var catalogTask: Task<Void, Never>?
    @State private var catalogRequestID = UUID()
    @State private var isLoadingCatalog = false
    @State private var catalogError: LocalizedStringResource?
    @State private var actionTask: Task<Void, Never>?
    @State private var actionRequestID: UUID?
    @State private var actionError: LocalizedStringResource?
    @FocusState private var focus: MacCommandSearchFocus?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.locale) private var locale

    private var scope: MacCommandSearchScope {
        .init(contextID: model.libraryPresentationID, serverID: model.selectedServerID,
              plexLibraryID: model.selectedLibraryID, isDevice: model.isUsingDeviceLibrary,
              playlistSessionID: model.deviceCollection.librarySessionID)
    }

    private var selectedMissingOriginal: Track? {
        guard let result = results.first(where: { $0.id == selection }), result.scope == scope,
              case .track(let track) = result.kind, isMissingOriginal(track) else { return nil }
        return track
    }

    var body: some View {
        commandContent
        .background { MacContentBackground() }
        .frame(minWidth: 480, idealWidth: 650, minHeight: 420, idealHeight: 560)
        .onAppear { focus = .query; refreshResults() }
        .onDisappear(perform: tearDown)
        .onChange(of: query) { _, _ in actionError = nil; rebuildResults(resetSelection: true) }
        .onChange(of: locale) { _, _ in rebuildResults() }
        .onChange(of: scope) { _, _ in tearDown(); refreshResults() }
        .onChange(of: model.canUseSelectedLibrary) { _, available in
            if !available { cancelAction(); actionError = nil }
            refreshResults()
        }
        .onChange(of: model.tracks) { _, _ in refreshResults() }
        .onChange(of: model.deviceCollection.playlists) { _, _ in refreshResults() }
        .onKeyPress(.escape, phases: .down) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            tearDown(); dismissWindow(id: "command-search"); return .handled
        }
        .onKeyPress(keys: [.downArrow, .upArrow]) { press in
            guard focus == .query, press.modifiers.isEmpty, actionRequestID == nil else { return .ignored }
            moveSelection(by: press.key == .downArrow ? 1 : -1); return .handled
        }
        .onKeyPress(.return, phases: .down) { press in
            // The text field owns Return through onSubmit; the list uses this path.
            guard focus == .results, press.modifiers.isEmpty else { return .ignored }
            performSelection(); return .handled
        }
    }

    private var commandContent: some View {
        VStack(spacing: 0) {
            MacCommandSearchHeader(query: $query, focus: $focus,
                                   isPerforming: actionRequestID != nil, submit: performSelection)
            Divider()
            if results.isEmpty {
                ContentUnavailableView.search(text: query)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                resultList
            }
            MacCommandSearchFeedback(isLoading: isLoadingCatalog, isPerforming: actionRequestID != nil,
                                     error: actionError ?? catalogError)
            Divider()
            MacCommandSearchFooter(
                hint: model.isDemo ? "Sample music · browsing only" :
                    (model.isUsingDeviceLibrary ? "Songs, albums and playlists in On this Mac" : "Songs loaded from the selected Plex library"),
                showsAddMusic: selectedMissingOriginal != nil, canImportMusic: model.canImportMusic,
                canRefresh: model.isUsingDeviceLibrary && model.canUseSelectedLibrary && !isLoadingCatalog,
                isPerforming: actionRequestID != nil,
                addMusic: {
                    guard selectedMissingOriginal != nil else { return }
                    MacCommandCatalog.addMusic.perform(in: model, expectedContextID: scope.contextID,
                                                      openWindow: openWindow, openSettings: openSettings)
                },
                refresh: refreshResults, cancel: cancelAction)
        }
    }

    private var resultList: some View {
        List(results, selection: $selection) { result in
            MacCommandSearchRow(title: result.title, detail: detail(for: result),
                                symbol: result.symbol, enabled: isEnabled(result))
                .tag(result.id)
                .contextMenu {
                    Button(result.isMusic ? "Play Now" : "Run Command") { perform(result) }
                        .disabled(!isEnabled(result) || actionRequestID != nil)
                    if case .track = result.kind {
                        Button("Play Next") { perform(result, trackAction: .playNext) }
                            .disabled(!isEnabled(result) || actionRequestID != nil)
                        Button("Add to Queue") { perform(result, trackAction: .enqueue) }
                            .disabled(!isEnabled(result) || actionRequestID != nil)
                    }
                }
        }
        .listStyle(.inset)
        .focused($focus, equals: .results)
        .contextMenu(forSelectionType: MacSearchResult.ID.self, menu: { (_: Set<MacSearchResult.ID>) in
            EmptyView()
        }, primaryAction: performResults)
    }

    private func performResults(_ ids: Set<MacSearchResult.ID>) {
        if let result = results.first(where: { ids.contains($0.id) }) { perform(result) }
    }

    /// Actual catalog changes are coalesced; typing filters this snapshot without store visits.
    private func refreshResults() {
        catalogTask?.cancel()
        let request = UUID(), expected = scope
        catalogRequestID = request
        if catalogScope != expected { catalog = nil; catalogScope = nil }
        // Keep same-context collection rows and selection while their replacement loads.
        catalogIsCurrent = false
        catalogError = nil
        isLoadingCatalog = false
        rebuildResults()
        // musicIntentCatalog starts the model, so never call it while browsing Plex or demo data.
        guard model.isUsingDeviceLibrary, model.canUseSelectedLibrary else { return }
        isLoadingCatalog = true
        catalogTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(150))
                guard expected == scope, catalogRequestID == request else { return }
                let projection = try await model.musicIntentCatalog()
                try Task.checkCancellation()
                guard expected == scope, catalogRequestID == request,
                      projection.contextID == expected.contextID,
                      projection.playlistSessionID == expected.playlistSessionID else { return }
                catalog = projection
                catalogScope = expected
                catalogIsCurrent = true
                isLoadingCatalog = false
                rebuildResults()
            } catch is CancellationError {
                // Retirement clears state synchronously; an old task cannot publish again.
            } catch {
                guard expected == scope, catalogRequestID == request, !Task.isCancelled else { return }
                isLoadingCatalog = false
                catalogError = safeMessage(error, loading: true)
            }
            if catalogRequestID == request { catalogTask = nil }
        }
    }

    private func rebuildResults(resetSelection: Bool = false) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines), expected = scope
        var matches = MacCommandCatalog.allCases.filter {
            $0 != .commandSearch && (term.isEmpty || localized($0.title).localizedStandardContains(term)
                || localized($0.detail(in: model)).localizedStandardContains(term))
        }.map { MacSearchResult(kind: .command($0), scope: expected) }
        if !term.isEmpty {
            matches += model.tracks.lazy.filter {
                $0.title.localizedStandardContains(term) || $0.artist.localizedStandardContains(term)
                    || $0.album.localizedStandardContains(term)
            }.prefix(30).map { MacSearchResult(kind: .track($0), scope: expected) }
            if let catalog, catalogScope == expected, catalog.contextID == expected.contextID,
               catalog.playlistSessionID == expected.playlistSessionID, model.isUsingDeviceLibrary {
                matches += catalog.matchingAlbums(term).map { MacSearchResult(kind: .album($0), scope: expected) }
                matches += catalog.matchingPlaylists(term).map { MacSearchResult(kind: .playlist($0), scope: expected) }
                if !resetSelection, !matches.contains(where: { $0.id == selection }), let selection {
                    // A renamed or newly capped result still preserves the chosen collection.
                    // Only the completed catalog can establish that its identity disappeared.
                    switch selection {
                    case .album(let context, let id) where context == expected.contextID:
                        if let album = catalog.albums.first(where: { $0.id == id }) {
                            matches.append(MacSearchResult(kind: .album(album), scope: expected))
                        }
                    case .playlist(let context, let session, let id)
                        where context == expected.contextID && session == expected.playlistSessionID:
                        if let playlist = catalog.playlists.first(where: { $0.id == id }) {
                            matches.append(MacSearchResult(kind: .playlist(playlist), scope: expected))
                        }
                    default: break
                    }
                }
            }
        }
        results = matches
        if resetSelection || !matches.contains(where: { $0.id == selection }) { selection = matches.first?.id }
    }

    private func localized(_ value: LocalizedStringResource) -> String {
        var value = value
        value.locale = locale
        return String(localized: value)
    }

    private func moveSelection(by offset: Int) {
        guard !results.isEmpty else { return }
        let current = results.firstIndex(where: { $0.id == selection }) ?? -1
        selection = results[min(results.count - 1, max(0, current + offset))].id
    }

    private func performSelection() {
        guard let result = results.first(where: { $0.id == selection }) else { return }
        perform(result)
    }

    private func isEnabled(_ result: MacSearchResult) -> Bool {
        guard result.scope == scope else { return false }
        switch result.kind {
        case .command(let command): return command.isAvailable(in: model)
        case .track(let track): return model.canPlay(track)
        case .album(let album):
            return catalogIsCurrent && catalogScope == result.scope && model.canUseSelectedLibrary && !album.tracks.isEmpty
                && album.tracks.allSatisfy { model.canPlay($0) }
        case .playlist(let playlist):
            return catalogIsCurrent && catalogScope == result.scope && model.canUseSelectedLibrary && playlist.trackCount > 0
        }
    }

    private func detail(for result: MacSearchResult) -> LocalizedStringResource {
        switch result.kind {
        case .command(let command): return command.detail(in: model)
        case .track(let track):
            if model.canPlay(track) { return result.detail }
            if model.isDemo { return "Sample music · browsing only" }
            guard model.canUseSelectedLibrary else { return "Choose an available music library to play this recording." }
            if model.isUsingDeviceLibrary {
                guard let record = model.localRecord(for: track) else { return "Recording unavailable in On this Mac. Refresh the library." }
                return record.availability == .missing
                    ? "Original missing. Add the same source file again with Add Music Files."
                    : "This recording’s audio is unavailable in On this Mac."
            }
            return "Audio unavailable for the selected Plex profile."
        case .album where !catalogIsCurrent, .playlist where !catalogIsCurrent:
            if isLoadingCatalog { return "Refreshing albums and playlists…" }
            if let catalogError { return catalogError }
            return "Albums and playlists are unavailable. Refresh results when the library is ready."
        case .album where !isEnabled(result): return "Some original files are unavailable. Check the album and refresh results."
        case .playlist(let playlist) where playlist.trackCount == 0: return "This playlist is empty. Add songs in On this Mac."
        default: return result.detail
        }
    }

    private func isMissingOriginal(_ track: Track) -> Bool {
        model.canUseSelectedLibrary && model.isUsingDeviceLibrary && model.localRecord(for: track)?.availability == .missing
    }

    private func perform(_ result: MacSearchResult, trackAction: MacSearchTrackAction = .playNow) {
        guard actionRequestID == nil else { return }
        guard result.scope == scope, results.contains(where: { $0.id == result.id }) else {
            actionError = MacMusicIntentError.contextChanged.localizedStringResource
            return
        }
        guard isEnabled(result) else { actionError = detail(for: result); return }
        actionError = nil
        if case .command(let command) = result.kind {
            guard command.perform(in: model, expectedContextID: result.scope.contextID,
                                  openWindow: openWindow, openSettings: openSettings) else {
                actionError = command.detail(in: model); return
            }
            dismissWindow(id: "command-search")
            return
        }
        if case .track(let snapshot) = result.kind {
            guard let current = model.tracks.first(where: { $0.id == snapshot.id }), model.canPlay(current) else {
                actionError = MacMusicIntentError.contentUnavailable.localizedStringResource
                return
            }
            switch trackAction {
            case .playNext: model.playNext([current])
            case .enqueue: model.enqueue([current])
            case .playNow:
                if model.isUsingDeviceLibrary { break }
                model.play([current])
            }
            if trackAction != .playNow || !model.isUsingDeviceLibrary {
                dismissWindow(id: "command-search"); return
            }
        }
        let request = UUID(), expected = result.scope
        actionRequestID = request
        actionTask = Task {
            do {
                try Task.checkCancellation()
                guard expected == scope else { throw MacMusicIntentError.contextChanged }
                switch result.kind {
                case .track(let track):
                    try await model.intentPlayTrack(id: MacMusicIntentCatalog.mediaID(track.id),
                                                    expectedContextID: expected.contextID)
                case .album(let album):
                    try await model.intentPlayAlbum(id: album.id, expectedContextID: expected.contextID)
                case .playlist(let playlist):
                    try await model.intentPlayDevicePlaylist(id: playlist.id, expectedContextID: expected.contextID,
                                                             expectedPlaylistSessionID: expected.playlistSessionID)
                case .command: return
                }
                try Task.checkCancellation()
                guard expected == scope, actionRequestID == request else { return }
                actionRequestID = nil; actionTask = nil
                dismissWindow(id: "command-search")
            } catch is CancellationError {
                if actionRequestID == request { actionRequestID = nil; actionTask = nil }
            } catch {
                guard expected == scope, actionRequestID == request, !Task.isCancelled else { return }
                actionError = safeMessage(error, loading: false)
                actionRequestID = nil; actionTask = nil
            }
        }
    }

    private func safeMessage(_ error: any Error, loading: Bool) -> LocalizedStringResource {
        if let error = error as? MacMusicIntentError { return error.localizedStringResource }
        return loading ? "Couldn’t load albums and playlists. Refresh results to try again."
            : "Couldn’t start this music. Check its original files and try again."
    }

    private func cancelAction() {
        actionTask?.cancel(); actionTask = nil; actionRequestID = nil
    }

    private func tearDown() {
        cancelAction()
        catalogTask?.cancel(); catalogTask = nil; catalogRequestID = UUID()
        catalog = nil; catalogScope = nil; catalogIsCurrent = false
        catalogError = nil; actionError = nil; isLoadingCatalog = false
        results = []; selection = nil
    }
}

private enum MacCommandSearchFocus: Hashable { case query, results }
private enum MacSearchTrackAction: Equatable { case playNow, playNext, enqueue }
private struct MacCommandSearchScope: Equatable {
    let contextID: UUID
    let serverID: String?
    let plexLibraryID: String?
    let isDevice: Bool
    let playlistSessionID: UUID
}

private struct MacSearchResult: Identifiable {
    enum ID: Hashable {
        case command(MacCommandCatalog)
        case track(UUID, MediaID)
        case album(UUID, String)
        case playlist(UUID, UUID, String)
    }
    enum Kind {
        case command(MacCommandCatalog), track(Track)
        case album(MacMusicIntentCatalog.Album), playlist(MacMusicIntentCatalog.Playlist)
    }
    let kind: Kind
    let scope: MacCommandSearchScope

    var id: ID {
        switch kind {
        case .command(let command): .command(command)
        case .track(let track): .track(scope.contextID, track.id)
        case .album(let album): .album(scope.contextID, album.id)
        case .playlist(let playlist): .playlist(scope.contextID, scope.playlistSessionID, playlist.id)
        }
    }
    var title: LocalizedStringResource {
        switch kind {
        case .command(let command): command.title
        case .track(let track): "\(track.title)"
        case .album(let album): "\(album.title)"
        case .playlist(let playlist): "\(playlist.title)"
        }
    }
    var detail: LocalizedStringResource {
        switch kind {
        case .command: ""
        case .track(let track): "\(track.artist) · \(track.album)"
        case .album(let album): "Album · \(album.artist) · \(album.tracks.count) songs"
        case .playlist(let playlist): "On this Mac playlist · \(playlist.trackCount) songs"
        }
    }
    var symbol: String {
        switch kind {
        case .command(let command): command.symbol
        case .track: "music.note"
        case .album: "square.stack"
        case .playlist: "music.note.list"
        }
    }
    var isMusic: Bool { if case .command = kind { false } else { true } }
}

private struct MacCommandSearchHeader: View {
    @Binding var query: String
    let focus: FocusState<MacCommandSearchFocus?>.Binding
    let isPerforming: Bool
    let submit: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "command").font(.title2).foregroundStyle(MacPalette.azure)
            TextField("Find music or a command", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 21, weight: .medium))
                .focused(focus, equals: .query)
                .disabled(isPerforming)
                .onSubmit(submit)
                .accessibilityIdentifier("command-search-field")
            Text("esc").font(.caption.monospaced()).foregroundStyle(.secondary)
        }
        .padding(24)
    }
}

private struct MacCommandSearchRow: View {
    let title: LocalizedStringResource
    let detail: LocalizedStringResource
    let symbol: String
    let enabled: Bool

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(enabled ? MacPalette.azure : .secondary)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.medium)).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(enabled ? 1 : 2)
            }
            Spacer()
            if !enabled { Text("Unavailable").font(.caption).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

private struct MacCommandSearchFeedback: View {
    let isLoading: Bool
    let isPerforming: Bool
    let error: LocalizedStringResource?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isLoading || isPerforming {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(isPerforming ? "Starting music…" : "Loading albums and playlists…")
                }
            }
            if let error { Label { Text(error) } icon: { Image(systemName: "exclamationmark.circle") } }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.vertical, (isLoading || isPerforming || error != nil) ? 10 : 0)
    }
}

private struct MacCommandSearchFooter: View {
    let hint: LocalizedStringResource
    let showsAddMusic: Bool
    let canImportMusic: Bool
    let canRefresh: Bool
    let isPerforming: Bool
    let addMusic: () -> Void
    let refresh: () -> Void
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.up.arrow.down")
            Text("Choose")
            Image(systemName: "return").padding(.leading, 10)
            Text("Run")
            Spacer()
            if isPerforming {
                Button("Cancel", action: cancel)
            } else if showsAddMusic {
                Button("Add Music Files…", action: addMusic)
                    .disabled(!canImportMusic)
                    .help("Add the same original file again to restore this recording.")
            } else {
                Text(hint).lineLimit(2)
            }
            if canRefresh && !isPerforming {
                Button("Refresh Results", action: refresh)
                    .help("Update album and playlist results without changing your queue.")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }
}
