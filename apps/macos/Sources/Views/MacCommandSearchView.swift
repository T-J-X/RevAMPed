import RevAMPedDomain
import SwiftUI

/// A keyboard-first entry to commands and music in the explicitly selected library.
@MainActor
struct MacCommandSearchView: View {
    let model: MacAppModel
    @State private var query = ""
    @State private var onlyOnDisk = false
    @State private var music = MacMusicSearchSession()
    @State private var catalogRevision = UUID()
    @State private var collections = MacMusicIntentCatalog.SearchMatches()
    @State private var collectionResultID: UUID?
    private struct Lookup: Equatable {
        let request: MacMusicSearchRequest
        let catalog: UUID
    }
    private var musicRequest: MacMusicSearchRequest {
        .init(query, scope: model.musicSearchScope, onlyOnDisk: onlyOnDisk)
    }
    private var lookup: Lookup { .init(request: musicRequest, catalog: catalogRevision) }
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
    @State private var partialAlbum: PartialAlbum?
    @State private var songMix: MacSongMixPresentation?
    private struct PartialAlbum {
        let result: MacSearchResult
        let playback: MacAlbumPlayback
    }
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
              case .track(let row) = result.kind, isMissingOriginal(row.track) else { return nil }
        return row.track
    }

    var body: some View {
        let desired = lookup
        commandContent
        .task(id: desired) { await refreshMusic(desired) }
        .background { MacContentBackground() }
        .frame(minWidth: 480, idealWidth: 650, minHeight: 420, idealHeight: 560)
        .onAppear { focus = .query; refreshResults() }
        .onDisappear(perform: tearDown)
        .sheet(item: $songMix) { mix in MacSongMixView(model: model, launch: mix.launch) }
        .confirmationDialog("Play available songs?", isPresented: Binding(
            get: { partialAlbum != nil }, set: { if !$0 { partialAlbum = nil } }
        ), presenting: partialAlbum) { request in
            Button("Play available songs (\(request.playback.availableCount))") {
                perform(request.result, confirmedAlbum: request.playback)
            }
            Button("Cancel", role: .cancel) { }
        } message: { request in
            Text("\(request.playback.missingCount) of \(request.playback.totalCount) songs are unavailable. The remaining songs will play in album order.")
        }
        .onChange(of: musicRequest) { _, _ in
            partialAlbum = nil
            songMix = nil
            actionError = nil
            rebuildResults(resetSelection: true)
        }
        .onChange(of: locale) { _, _ in rebuildResults() }
        .onChange(of: scope) { _, _ in tearDown(); refreshResults() }
        .onChange(of: model.canUseSelectedLibrary) { _, available in
            if !available { cancelAction(); actionError = nil }
            refreshResults()
        }
        .onChange(of: model.localMusicRecords) { _, _ in refreshResults() }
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
            HStack(spacing: 2) {
                MacCommandSearchHeader(query: $query, focus: $focus,
                                       isPerforming: actionRequestID != nil, submit: performSelection)
                MacMusicSearchOptions(onlyOnDisk: $onlyOnDisk, canFilter: musicRequest.scope.canFilter,
                                      device: model.isUsingDeviceLibrary)
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .disabled(actionRequestID != nil)
                    .padding(.trailing, 22)
            }
            if musicRequest.onlyOnDisk {
                MacMusicSearchBanner(offline: musicRequest.policy == .downloadedOnly,
                                     canReset: !musicRequest.scope.requiresSavedOriginals, reset: { onlyOnDisk = false })
                    .disabled(actionRequestID != nil)
            }
            Divider()
            if musicRequest.query.isTooLong {
                MacMusicSearchLimit { query = "" }
            } else if results.isEmpty && !musicRequest.query.isEmpty && music.current(musicRequest) == nil {
                ProgressView("Searching…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if results.isEmpty {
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
                    (model.isUsingDeviceLibrary ? "Songs, albums and playlists in On this Mac" : "Songs loaded in your library"),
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
            MacCommandSearchRow(model: model, track: result.track, title: result.title, detail: detail(for: result),
                                symbol: result.symbol, enabled: isEnabled(result))
                .tag(result.id)
                .contextMenu { resultActions(result) }
                .accessibilityActions { resultActions(result) }
        }
        .listStyle(.inset)
        .focused($focus, equals: .results)
        .contextMenu(forSelectionType: MacSearchResult.ID.self, menu: { (_: Set<MacSearchResult.ID>) in
            EmptyView()
        }, primaryAction: performResults)
    }

    @ViewBuilder private func resultActions(_ result: MacSearchResult) -> some View {
        Group {
            Button(result.isMusic ? "Play Now" : "Run Command") { perform(result) }
            if case .track(let row) = result.kind {
                Button("Play Next") { perform(result, trackAction: .playNext) }
                    .disabled(!model.canAppendToQueue)
                Button("Add to Queue") { perform(result, trackAction: .enqueue) }
                    .disabled(!model.canAppendToQueue)
                if let access = result.admission, access == music.admission {
                    let owner = MacQueueSelection(tracks: [row.track], policy: access.policy,
                                                  presentation: access.scope.presentation, search: access)
                    MacSongMixButton(model: model, selection: owner) { mix in
                        guard result.scope == scope, access == music.admission, actionRequestID == nil,
                              music.current(musicRequest)?.selection(row, request: musicRequest,
                                  current: model.musicSearchScope) != nil else { return }
                        songMix = mix
                    }
                }
            }
        }
        .disabled(!isEnabled(result) || actionRequestID != nil)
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
                catalogRevision = UUID()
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

    private func refreshMusic(_ desired: Lookup) async {
        guard !Task.isCancelled, desired == lookup else { return }
        let request = desired.request
        if request.query.isEmpty || request.query.isTooLong {
            music.retire()
            collections = .init()
            collectionResultID = nil
            rebuildResults()
            return
        }
        await music.update(request, inventory: model.musicSearchInventory, groupCollections: false)
        guard !Task.isCancelled, desired == lookup, let result = music.current(request) else { return }
        if let catalog, catalogScope == scope, catalog.contextID == scope.contextID,
           catalog.playlistSessionID == scope.playlistSessionID, model.isUsingDeviceLibrary, !request.onlyOnDisk {
            var selectedAlbum: String?, selectedPlaylist: String?
            switch selection {
            case .album(_, let id): selectedAlbum = id
            case .playlist(_, _, let id): selectedPlaylist = id
            default: break
            }
            let updated = await catalog.commandMatches(request.query, albumIDs: result.matchingAlbumIDs,
                                                       selectedAlbum: selectedAlbum, selectedPlaylist: selectedPlaylist)
            guard !Task.isCancelled, desired == lookup, music.current(request)?.id == result.id else { return }
            collections = updated
            collectionResultID = result.id
        } else {
            collections = .init()
            collectionResultID = nil
        }
        rebuildResults()
    }

    private func rebuildResults(resetSelection: Bool = false) {
        let request = musicRequest
        guard !request.query.isTooLong else { results = []; selection = nil; return }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines), expected = scope
        // Command names retain native localized matching. Music is exclusively
        // drawn from the current, scoped off-main search.
        var matches = MacCommandCatalog.allCases.filter {
            $0 != .commandSearch && (term.isEmpty || localized($0.title).localizedStandardContains(term)
                || localized($0.detail(in: model)).localizedStandardContains(term))
        }.map { MacSearchResult(kind: .command($0), scope: expected) }
        if !request.query.isEmpty, let hit = music.current(request), let admission = music.admission {
            matches += hit.songs.prefix(30).map { MacSearchResult(kind: .track($0), scope: expected, admission: admission) }
            if collectionResultID == hit.id && catalogScope == expected {
                matches += collections.albums.map { MacSearchResult(kind: .album($0), scope: expected, admission: admission) }
                matches += collections.playlists.map { MacSearchResult(kind: .playlist($0), scope: expected, admission: admission) }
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
        if result.isMusic {
            guard let admission = result.admission, admission == music.admission,
                  music.current(musicRequest) != nil,
                  admission.accepts(model.musicSearchScope, policy: musicRequest.policy) else { return false }
        }
        switch result.kind {
        case .command(let command): return command.isAvailable(in: model)
        case .track(let row):
            return model.canPlay(row.track) && (musicRequest.policy == .automatic || model.hasRetainedOriginal(for: row.track))
        case .album(let album):
            return catalogIsCurrent && catalogScope == result.scope && model.isUsingDeviceLibrary
                && model.albumPlayback(album.tracks, policy: .automatic).canPlay
        case .playlist(let playlist):
            return catalogIsCurrent && catalogScope == result.scope && model.canUseSelectedLibrary && playlist.trackCount > 0
        }
    }

    private func detail(for result: MacSearchResult) -> LocalizedStringResource {
        switch result.kind {
        case .command(let command): return command.detail(in: model)
        case .track(let row):
            let track = row.track
            if model.canPlay(track) { return result.detail }
            if model.isDemo { return "Sample music · browsing only" }
            guard model.canUseSelectedLibrary else { return "Choose an available music library to play this recording." }
            if model.isUsingDeviceLibrary {
                guard let record = model.localRecord(for: track) else { return "Recording unavailable in On this Mac. Refresh the library." }
                return record.availability == .missing
                    ? "Original missing. Add the same source file again with Add Music Files."
                    : "This recording’s audio is unavailable in On this Mac."
            }
            return "Audio unavailable in this library."
        case .album where !catalogIsCurrent, .playlist where !catalogIsCurrent:
            if isLoadingCatalog { return "Refreshing albums and playlists…" }
            if let catalogError { return catalogError }
            return "Albums and playlists are unavailable. Refresh results when the library is ready."
        case .album(let album):
            let playback = model.albumPlayback(album.tracks, policy: .automatic)
            if playback.isPartial { return "\(playback.availableCount) of \(playback.totalCount) songs available · Review before playing" }
            return playback.canPlay ? result.detail : "Album audio unavailable. Check the files in On This Mac."
        case .playlist(let playlist) where playlist.trackCount == 0: return "This playlist is empty. Add songs in On this Mac."
        default: return result.detail
        }
    }

    private func isMissingOriginal(_ track: Track) -> Bool {
        model.canUseSelectedLibrary && model.isUsingDeviceLibrary && model.localRecord(for: track)?.availability == .missing
    }

    private func perform(_ result: MacSearchResult, trackAction: MacSearchTrackAction = .playNow,
                         confirmedAlbum: MacAlbumPlayback? = nil) {
        guard actionRequestID == nil else { return }
        guard result.scope == scope, results.contains(where: { $0.id == result.id && $0.admission == result.admission }),
              !result.isMusic || (music.current(musicRequest) != nil && result.admission == music.admission) else {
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
        if case .album(let album) = result.kind {
            let playback = model.albumPlayback(album.tracks, policy: .automatic)
            if let confirmedAlbum {
                guard playback.isPartial, playback == confirmedAlbum else {
                    actionError = MacMusicIntentError.contextChanged.localizedStringResource
                    return
                }
            } else if playback.isPartial {
                partialAlbum = .init(result: result, playback: playback)
                return
            }
        }
        if case .track(let row) = result.kind {
            guard let admission = result.admission,
                  var selection = music.current(musicRequest)?.selection(
                    row, request: musicRequest, current: model.musicSearchScope) else {
                actionError = MacMusicIntentError.contentUnavailable.localizedStringResource
                return
            }
            selection.search = admission
            if trackAction != .playNow || !model.isUsingDeviceLibrary {
                let started: Bool
                switch trackAction {
                case .playNext: started = model.append(selection, playNext: true)
                case .enqueue: started = model.append(selection)
                case .playNow: started = model.play(selection)
                }
                if started { dismissWindow(id: "command-search") }
                else { actionError = MacMusicIntentError.contentUnavailable.localizedStringResource }
                return
            }
        }
        let request = UUID(), expected = result.scope
        let stamp = model.personalQueueStamp
        actionRequestID = request
        actionTask = Task {
            do {
                try Task.checkCancellation()
                guard actionRequestID == request, expected == scope, stamp == model.personalQueueStamp else {
                    throw MacMusicIntentError.contextChanged
                }
                switch result.kind {
                case .track(let row):
                    try await model.intentPlayTrack(id: MacMusicIntentCatalog.mediaID(row.track.id),
                                                    expectedContextID: expected.contextID)
                case .album(let album):
                    if let confirmedAlbum {
                        try await model.playAvailableDeviceAlbum(id: album.id, expected: confirmedAlbum,
                            session: expected.playlistSessionID)
                    } else {
                        try await model.intentPlayAlbum(id: album.id, expectedContextID: expected.contextID)
                    }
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
        songMix = nil
        music.retire()
        collections = .init()
        collectionResultID = nil
        onlyOnDisk = false
        query = ""
        partialAlbum = nil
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
        case track(UUID, MacSongRow.ID)
        case album(UUID, String)
        case playlist(UUID, UUID, String)
    }
    enum Kind {
        case command(MacCommandCatalog), track(MacSongRow)
        case album(MacMusicIntentCatalog.Album), playlist(MacMusicIntentCatalog.Playlist)
    }
    let kind: Kind
    let scope: MacCommandSearchScope
    var admission: MacMusicSearchAdmission? = nil

    var track: Track? {
        if case .track(let row) = kind { return row.track }
        return nil
    }

    var id: ID {
        switch kind {
        case .command(let command): .command(command)
        case .track(let row): .track(scope.contextID, row.id)
        case .album(let album): .album(scope.contextID, album.id)
        case .playlist(let playlist): .playlist(scope.contextID, scope.playlistSessionID, playlist.id)
        }
    }
    var title: LocalizedStringResource {
        switch kind {
        case .command(let command): command.title
        case .track(let row): "\(row.title)"
        case .album(let album): "\(album.title)"
        case .playlist(let playlist): "\(playlist.title)"
        }
    }
    var detail: LocalizedStringResource {
        switch kind {
        case .command: ""
        case .track(let row): "\(row.artist) · \(row.album)"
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
            Image(systemName: "command").font(.title2).foregroundStyle(MacPalette.action)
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
    let model: MacAppModel
    let track: Track?
    let title: LocalizedStringResource
    let detail: LocalizedStringResource
    let symbol: String
    let enabled: Bool

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(enabled ? MacPalette.action : .secondary)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.medium)).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(enabled ? 1 : 2)
                if let track { MacSongLabelLine(model: model, track: track, compact: true) }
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
