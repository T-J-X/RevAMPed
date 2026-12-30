import AppKit
import SwiftUI
import RevAMPedDomain
import UniformTypeIdentifiers

/// Device playlist browsing; navigation is supplied by the existing library host.
struct MacDevicePlaylistShelf: View {
    let model: MacAppModel
    let showPlaylist: (DevicePlaylistID) -> Void
    @State private var query = ""
    @State private var selection: Set<DevicePlaylistID> = []
    @State private var rows: [MacDevicePlaylistCardValue] = []
    @State private var rowsContext: MacDevicePlaylistContext?
    @State private var shelfFilter = MusicSearchQuery("")
    @State private var preparationID = UUID()
    @State private var sheet: MacDevicePlaylistSheetRequest?
    @State private var deleting: MacDevicePlaylistDeleteRequest?
    @State private var operationID: UUID?
    @State private var errorMessage: String?
    @State private var dismissedStoreError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            MacDeviceShelfHeading(count: model.deviceCollection.playlists.count,
                                  canEdit: model.deviceCollection.canEdit,
                                  create: { present(.create) }, restore: { present(.restore) })
            if let errorMessage {
                MacDevicePlaylistError(message: errorMessage, dismiss: { self.errorMessage = nil })
            } else if let error = model.deviceCollection.error, error != dismissedStoreError {
                MacDevicePlaylistError(message: error, dismiss: { dismissedStoreError = error })
            }
            if let context = MacDevicePlaylistContext.capture(model), context == rowsContext {
                TextField("Search device playlists", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("device-playlist-shelf-search")
                if MusicSearchQuery(query).isTooLong {
                    MacMusicSearchLimit { query = "" }
                } else if shelfFilter != MusicSearchQuery(query) {
                    ProgressView("Searching playlists…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.deviceCollection.playlists.isEmpty && model.deviceCollection.isLoading {
                    ProgressView("Loading device playlists…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.deviceCollection.error != nil && !model.deviceCollection.canEdit {
                    ContentUnavailableView {
                        Label("Playlists could not be loaded", systemImage: "music.note.list")
                    } description: {
                        Text("Your saved playlists and imported originals have been preserved. Reload to try again.")
                    } actions: {
                        Button("Reload Playlists", action: reload).buttonStyle(.glass).disabled(model.deviceCollection.isWorking)
                    }
                } else if model.deviceCollection.playlists.isEmpty {
                    MacDevicePlaylistStarter()
                } else {
                    MacDevicePlaylistShelfList(rows: rows, selection: $selection,
                                              query: query,
                                              open: { if context.matches(model) { showPlaylist($0) } },
                                              rename: { if context.matches(model) { sheet = .init(context: context, purpose: .rename($0.id, $0.title)) } },
                                              delete: { if context.matches(model) { deleting = .init(playlist: $0, context: context) } },
                                              model: model)
                }
                if !selection.isEmpty, shelfFilter == MusicSearchQuery(query) {
                    let selected = model.deviceCollection.playlists.filter { selection.contains($0.id) }
                    MacDeviceShelfSelectionActions(count: selection.count, playlist: selected.count == 1 ? selected.first : nil,
                                                   canEdit: model.deviceCollection.canEdit,
                                                   clear: { selection = [] },
                                                   open: { if context.matches(model) { showPlaylist($0.id) } },
                                                   rename: { if context.matches(model) { sheet = .init(context: context, purpose: .rename($0.id, $0.title)) } },
                                                   delete: { if context.matches(model) { deleting = .init(playlist: $0, context: context) } })
                }
            } else if model.isUsingDeviceLibrary && (model.deviceCollection.isLoading || model.isLoadingDeviceLibrary) {
                ProgressView("Loading device playlists…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                MacDevicePlaylistRetired()
            }
            MacDeviceDeletedPlaylistUndo(model: model, report: { errorMessage = $0 })
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(item: $sheet) { request in
            MacDevicePlaylistRequestedSheet(model: model, request: request, created: showPlaylist)
        }
        .confirmationDialog("Delete this playlist?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { playlist in
            Button("Delete Playlist", role: .destructive) { delete(playlist) }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { request in
            Text("Delete “\(request.playlist.title)” from this Mac? Imported music stays in your library. You can undo the playlist deletion.")
        }
        .onChange(of: model.deviceCollection.playlists, initial: true) { _, _ in prepare() }
        .onChange(of: model.deviceMusicProjection?.generation) { _, _ in prepare() }
        .onChange(of: query) { _, _ in prepare() }
        .onChange(of: MacDevicePlaylistContext.capture(model)) { _, _ in
            sheet = nil; deleting = nil; selection = []; rows = []; rowsContext = nil; query = ""
            operationID = nil; errorMessage = nil; dismissedStoreError = nil; prepare()
        }
        .onChange(of: model.deviceCollection.error) { _, _ in dismissedStoreError = nil }
        .onDisappear { preparationID = UUID() }
        .accessibilityIdentifier("device-playlist-shelf")
    }

    private func prepare() {
        let context = MacDevicePlaylistContext.capture(model), ticket = UUID()
        preparationID = ticket
        let playlists = model.deviceCollection.playlists, records = model.localMusicRecords, search = query
        selection.formIntersection(Set(playlists.map(\.id)))
        Task {
            let prepared = await MacDevicePlaylistCardValue.prepare(playlists: playlists, records: records, query: search)
            guard !Task.isCancelled, preparationID == ticket, context == MacDevicePlaylistContext.capture(model) else { return }
            guard search == query else { return }
            selection.formIntersection(Set(prepared.map(\.id)))
            shelfFilter = MusicSearchQuery(search)
            rows = prepared; rowsContext = context
        }
    }
    private func present(_ purpose: MacDevicePlaylistSheetRequest.Purpose) {
        guard let context = MacDevicePlaylistContext.capture(model), model.deviceCollection.canEdit else { return }
        sheet = .init(context: context, purpose: purpose)
    }
    private func reload() {
        guard let context = MacDevicePlaylistContext.capture(model), !model.deviceCollection.isWorking else { return }
        Task {
            guard context.matches(model), !Task.isCancelled else { return }
            await model.deviceCollection.refresh(projection: model.deviceMusicProjection)
        }
    }
    private func delete(_ request: MacDevicePlaylistDeleteRequest) {
        deleting = nil
        let context = request.context
        guard context.matches(model), model.deviceCollection.canEdit else { return }
        let ticket = UUID(); operationID = ticket; errorMessage = nil
        Task {
            let saved = await model.deviceCollection.delete(request.playlist.id, expectedSessionID: context.session)
            guard context.matches(model), operationID == ticket else { return }
            operationID = nil
            if !saved { errorMessage = model.deviceCollection.error ?? String(localized: "The playlist could not be deleted. Its saved contents remain available.") }
        }
    }
}

private enum MacDevicePlaylistRowAction { case remove, earlier, later, front, end }

/// Canonical occurrence detail; table filtering never changes persisted order or hidden selection.
struct MacDevicePlaylistDetail: View {
    let model: MacAppModel
    let playlistID: DevicePlaylistID
    private let context: MacDevicePlaylistContext?
    @State private var snapshot: DevicePlaylistSnapshot?
    @State private var rows: [MacDevicePlaylistRowValue] = []
    @State private var filtered = MacOrderedSearch<MacDevicePlaylistRowValue>()
    @State private var query = ""
    @State private var selection: Set<UUID> = []
    @State private var readID = UUID()
    @State private var operationID: UUID?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var sheet: MacDevicePlaylistSheetRequest?
    @State private var showsMusic = false
    @State private var confirmsDelete = false
    @State private var exportRequest: MacDevicePlaylistExportRequest?
    @State private var showsExporter = false

    init(model: MacAppModel, playlistID: DevicePlaylistID) {
        self.model = model; self.playlistID = playlistID
        self.context = MacDevicePlaylistContext.capture(model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let context, context.matches(model), playlistID.libraryID == context.library {
                if let snapshot, snapshot.playlist.id == playlistID {
                    let status = MacDevicePlaylistAdmission.state(of: snapshot.playlist, session: context.session,
                                                                  in: model.deviceCollection)
                    let current = status == .ready
                    let canEditRows = current && model.deviceCollection.canEdit && operationID == nil
                        && !filtered.isSearching && hiddenSelectionCount == 0
                    let editRows = rowAction(from: snapshot.playlist)
                    MacDevicePlaylistDetailHeading(model: model, playlist: snapshot.playlist,
                                                   covers: MacDevicePlaylistCardValue.covers(from: snapshot.entries.lazy.map(\.record)),
                                                   playlistState: status,
                                                   canPlay: current && !rows.isEmpty && rows.allSatisfy { model.canPlay($0.record.track) && $0.record.isPlayable },
                                                   canEdit: model.deviceCollection.canEdit && operationID == nil,
                                                   canUndo: model.deviceCollection.undoablePlaylistIDs.contains(playlistID),
                                                   canReload: !model.deviceCollection.isLoading && !model.deviceCollection.isWorking && operationID == nil,
                                                   play: { submit(snapshot, ids: nil, enqueue: false) }, add: { showsMusic = true },
                                                   rename: { sheet = .init(context: context, purpose: .rename(playlistID, snapshot.playlist.title)) },
                                                   undo: { mutate { await model.deviceCollection.undo(playlistID, expectedSessionID: $0.session) } },
                                                   export: export, reload: reloadLibrary, delete: { confirmsDelete = true })
                    MacDevicePlaylistSelectionBar(count: selection.count, hiddenCount: hiddenSelectionCount,
                                                   isFiltered: !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                                   canEdit: canEditRows,
                                                   canEarlier: canMoveEarlier, canLater: canMoveLater,
                                                   clear: { selection = [] }, reveal: { query = "" },
                                                   earlier: { editRows(selection, .earlier) }, later: { editRows(selection, .later) },
                                                   remove: { editRows(selection, .remove) })
                    TextField("Find songs in this playlist", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("device-playlist-detail-search")
                    MacDevicePlaylistTable(model: model, rows: visibleRows, selection: tableSelection,
                                           selectedIDs: selection, playlistIsCurrent: current,
                                           canEdit: canEditRows,
                                           canReorder: query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                           play: { submit(snapshot, ids: $0, enqueue: false) },
                                           enqueue: { submit(snapshot, ids: $0, enqueue: true) },
                                           moveFront: { editRows($0, .front) },
                                           moveEnd: { editRows($0, .end) },
                                           remove: { editRows($0, .remove) })
                    .overlay {
                        if rows.isEmpty {
                            ContentUnavailableView {
                                Label("Give this playlist its first song", systemImage: "music.note.list")
                            } description: {
                                Text("Add imported songs from this Mac. Their order and repeated occurrences are preserved.")
                            } actions: {
                                Button("Add Music", systemImage: "plus") { showsMusic = true }
                                    .buttonStyle(.glassProminent).disabled(!model.deviceCollection.canEdit)
                            }
                        } else if filtered.isSearching {
                            ProgressView("Searching…")
                        } else if MusicSearchQuery(query).isTooLong {
                            MacMusicSearchLimit { query = "" }
                        } else if visibleRows.isEmpty {
                            ContentUnavailableView.search(text: query)
                        }
                    }
                } else if isLoading {
                    ProgressView("Loading playlist…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label("This playlist is unavailable", systemImage: "music.note.list")
                    } description: {
                        Text("Imported songs remain in your library. Undo can restore a recently deleted playlist.")
                    } actions: {
                        Button("Undo Playlist Change") { mutate { await model.deviceCollection.undo(playlistID, expectedSessionID: $0.session) } }
                            .buttonStyle(.glass).disabled(!model.deviceCollection.canEdit || !model.deviceCollection.undoablePlaylistIDs.contains(playlistID))
                        Button("Reload Playlist", action: reloadLibrary).buttonStyle(.glass).disabled(model.deviceCollection.isWorking || model.deviceCollection.isLoading)
                    }
                }
                if let errorMessage { MacDevicePlaylistError(message: errorMessage, dismiss: { self.errorMessage = nil }) }
                if operationID == nil { MacDevicePlaylistReadiness(model: model) }
                if operationID != nil { ProgressView("Saving playlist changes…").controlSize(.small) }
            } else {
                MacDevicePlaylistRetired()
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(item: $sheet) { request in MacDevicePlaylistRequestedSheet(model: model, request: request, created: { _ in }) }
        .sheet(isPresented: $showsMusic) {
            if let context { MacDevicePlaylistMusicPicker(model: model, playlistID: playlistID, context: context) }
        }
        .fileExporter(isPresented: $showsExporter, document: exportRequest?.document,
                      contentType: .json, defaultFilename: exportRequest?.filename ?? "Device Playlist") { [request = exportRequest] result in
            guard let request, request.context.matches(model), exportRequest?.id == request.id else { return }
            exportRequest = nil
            if case .failure = result { errorMessage = String(localized: "The backup could not be exported. The playlist and imported music are unchanged.") }
        }
        .confirmationDialog("Delete this playlist?", isPresented: $confirmsDelete) {
            Button("Delete Playlist", role: .destructive) { mutate { await model.deviceCollection.delete(playlistID, expectedSessionID: $0.session) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only the playlist is deleted. Imported music stays on this Mac, and Undo can restore the playlist.")
        }
        .onChange(of: model.deviceCollection.playlist(playlistID), initial: true) { _, _ in reload() }
        .onChange(of: model.deviceMusicProjection?.generation) { _, _ in reload() }
        .onChange(of: model.deviceCollection.isWorking) { _, working in if !working { reload() } }
        .onChange(of: model.deviceCollection.isLoading) { _, loading in if !loading { reload() } }
        .onChange(of: MacDevicePlaylistContext.capture(model)) { _, _ in retireIfNeeded() }
        .accessibilityIdentifier("device-playlist-detail")
        .onChange(of: query) { _, _ in filterRows() }
        .onDisappear { filtered.retire(); readID = UUID(); operationID = nil; exportRequest = nil; showsExporter = false }
    }

    private var visibleRows: [MacDevicePlaylistRowValue] { filtered.rows }

    private func filterRows() {
        filtered.update(rows, term: query, accepts: { row, query in
            query.matches(row.record.track, quality: row.record.sourceFormat,
                          excludingDisplayTitle: row.record.metadata.title == nil)
        })
    }
    private var hiddenSelectionCount: Int { selection.subtracting(Set(visibleRows.map(\.id))).count }
    private var tableSelection: Binding<Set<UUID>> {
        Binding(get: { selection.intersection(Set(visibleRows.map(\.id))) },
                set: { selection = MacDevicePlaylistSelection.preservingHidden($0, previous: selection, visible: Set(visibleRows.map(\.id))) })
    }
    private var canMoveEarlier: Bool { query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && rows.firstIndex { selection.contains($0.id) }.map { $0 > 0 } == true }
    private var canMoveLater: Bool { query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && rows.lastIndex { selection.contains($0.id) }.map { $0 < rows.count - 1 } == true }

    private func retireIfNeeded() {
        guard context?.matches(model) != true else { return }
        readID = UUID(); operationID = nil; snapshot = nil; rows = []; filtered.retire(); selection = []; query = ""
        sheet = nil; showsMusic = false; confirmsDelete = false
        showsExporter = false; exportRequest = nil; errorMessage = nil; isLoading = false
    }
    private func reload() {
        guard let context, context.matches(model), !model.deviceCollection.isWorking else { retireIfNeeded(); return }
        if model.deviceCollection.isLoading && snapshot == nil { isLoading = true; return }
        let ticket = UUID(); readID = ticket; isLoading = snapshot == nil
        Task {
            let value = await model.deviceCollection.snapshot(playlistID, expectedSessionID: context.session)
            guard !Task.isCancelled, context.matches(model), readID == ticket else { return }
            isLoading = false
            guard let value else {
                // A publication fence or failed read is not proof the playlist was deleted.
                guard !model.deviceCollection.isWorking, !model.deviceCollection.isLoading else { return }
                if let error = model.deviceCollection.error { errorMessage = error }
                if model.deviceCollection.playlist(playlistID) == nil { snapshot = nil; rows = []; filtered.retire(); selection = [] }
                return
            }
            snapshot = value
            rows = value.entries.enumerated().map { .init(id: $0.element.id, number: $0.offset + 1, record: $0.element.record) }
            filterRows()
            selection.formIntersection(Set(rows.map(\.id)))
        }
    }
    private func reloadLibrary() {
        guard let context, context.matches(model), !model.deviceCollection.isWorking, !model.deviceCollection.isLoading else { return }
        let ticket = UUID(); readID = ticket; isLoading = snapshot == nil
        Task {
            guard context.matches(model), readID == ticket, !Task.isCancelled else { return }
            await model.deviceCollection.refresh(projection: model.deviceMusicProjection)
            guard context.matches(model), readID == ticket, !Task.isCancelled else { return }
            reload()
        }
    }
    private func mutate(_ operation: @escaping @MainActor (MacDevicePlaylistContext) async -> Bool) {
        guard let context, context.matches(model), operationID == nil, model.deviceCollection.canEdit else { return }
        let ticket = UUID(); operationID = ticket; errorMessage = nil
        Task {
            let accepted = await operation(context)
            guard context.matches(model), operationID == ticket else { return }
            operationID = nil
            if accepted { reload() }
            else { errorMessage = model.deviceCollection.error ?? String(localized: "The playlist change could not be saved. Keep your selection and try again.") }
        }
    }
    private func rowAction(from playlist: DevicePlaylist) -> (Set<UUID>, MacDevicePlaylistRowAction) -> Void {
        let displayed = selection, term = query
        return { [self] ids, action in
            guard !ids.isEmpty, playlist.id == playlistID, context?.matches(model) == true else { return }
            // A menu can outlive its filter. A right-click can also supply only
            // the visible part of the selection. Never edit a hidden batch.
            guard !filtered.isSearching, term == query, displayed == selection,
                  ids.union(displayed).isSubset(of: Set(visibleRows.map(\.id))) else {
                errorMessage = String(localized: "Review all selected songs before trying again. Clear search to show hidden songs.")
                return
            }
            let collection = model.deviceCollection
            // Determine the destination from the reviewed occurrence order. The
            // search results or a later snapshot can have a different order.
            let entries = playlist.entries
            guard action == .remove || (term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                  && visibleRows.elementsEqual(entries, by: { $0.id == $1.id })) else {
                errorMessage = String(localized: "Clear search and review the latest playlist order before moving songs.")
                return
            }
            let anchor: UUID?
            switch action {
            case .remove:
                mutate { await collection.remove(ids, from: playlist, expectedSessionID: $0.session) }
                return
            case .front: anchor = nil
            case .end: anchor = entries.last { !ids.contains($0.id) }?.id
            case .earlier:
                guard let first = entries.firstIndex(where: { ids.contains($0.id) }), first > 0 else { return }
                anchor = first > 1 ? entries[first - 2].id : nil
            case .later:
                guard let last = entries.lastIndex(where: { ids.contains($0.id) }), last + 1 < entries.count else { return }
                anchor = entries[last + 1].id
            }
            mutate { await collection.move(ids, in: playlist, after: anchor, expectedSessionID: $0.session) }
        }
    }
    private func submit(_ snapshot: DevicePlaylistSnapshot, ids: Set<UUID>?, enqueue: Bool) {
        guard let context, context.matches(model), snapshot.playlist.id == playlistID,
              let target = MacDevicePlaylistAdmission(snapshot, session: context.session, selecting: ids),
              target.state(in: model.deviceCollection) != .changed else {
            errorMessage = String(localized: "This playlist changed. Review the songs and try again. Your queue is unchanged.")
            return
        }
        guard target.state(in: model.deviceCollection) == .ready else {
            errorMessage = String(localized: "This playlist is updating. Try again when the update finishes.")
            return
        }
        let request = target.selection(presentation: context.presentation)
        guard model.canQueue(request) else {
            errorMessage = String(localized: "Every chosen song must be available on this Mac. Your queue is unchanged.")
            return
        }
        errorMessage = nil
        if enqueue { model.append(request) }
        else { model.play(request) }
    }
    private func export() {
        guard let context, context.matches(model), operationID == nil, let snapshot else { return }
        let ticket = UUID(); operationID = ticket
        Task {
            let data = await model.deviceCollection.export(playlistID, expectedSessionID: context.session)
            guard context.matches(model), operationID == ticket else { return }
            operationID = nil
            guard let data else { errorMessage = model.deviceCollection.error ?? String(localized: "This playlist backup could not be prepared."); return }
            exportRequest = .init(context: context, data: data, title: snapshot.playlist.title)
            showsExporter = true
        }
    }
}

/// Immutable action-time admission; metadata comes from the current genuine recording registry.
struct MacDevicePlaylistAdditionRequest: Sendable {
    let libraryID: DeviceLibraryID
    let librarySessionID: UUID
    let libraryPresentationID: UUID
    let tracks: [Track]

    @MainActor init?(model: MacAppModel, tracks: [Track]) {
        guard let context = MacDevicePlaylistContext.capture(model), !tracks.isEmpty,
              model.deviceMusicProjection?.playlistIDs(for: tracks, in: context.library) != nil else { return nil }
        libraryID = context.library
        librarySessionID = context.session
        libraryPresentationID = context.presentation
        self.tracks = tracks
    }

    @MainActor func matches(_ model: MacAppModel) -> Bool { context.matches(model) }

    fileprivate var context: MacDevicePlaylistContext {
        .init(library: libraryID, session: librarySessionID, presentation: libraryPresentationID)
    }
}

enum MacDevicePlaylistAdditionPurpose: Sendable {
    case add, saveQueue
}

/// Adds the complete captured order; repeated incoming songs remain deliberate occurrences.
struct MacDeviceAddToPlaylistSheet: View {
    let model: MacAppModel
    let tracks: [Track]
    private let request: MacDevicePlaylistAdditionRequest?
    private let purpose: MacDevicePlaylistAdditionPurpose
    @Environment(\.dismiss) private var dismiss
    @State private var destination: DevicePlaylistID?
    @State private var createNew: Bool
    @State private var name: String
    @State private var skipExisting = false
    @State private var operationID: UUID?
    @State private var errorMessage: String?
    @FocusState private var nameFocused: Bool

    /// Compatibility entrypoint; current device callers capture the typed request at their user action.
    init(model: MacAppModel, tracks: [Track]) {
        self.init(model: model, capturedRequest: MacDevicePlaylistAdditionRequest(model: model, tracks: tracks), purpose: .add, suggestedTitle: "")
    }

    init(model: MacAppModel, request: MacDevicePlaylistAdditionRequest,
         purpose: MacDevicePlaylistAdditionPurpose = .add, suggestedTitle: String = "") {
        self.init(model: model, capturedRequest: request, purpose: purpose, suggestedTitle: suggestedTitle)
    }

    private init(model: MacAppModel, capturedRequest: MacDevicePlaylistAdditionRequest?,
                 purpose: MacDevicePlaylistAdditionPurpose, suggestedTitle: String) {
        self.model = model; self.request = capturedRequest; self.tracks = capturedRequest?.tracks ?? []; self.purpose = purpose
        self.createNew = purpose == .saveQueue || model.deviceCollection.playlists.isEmpty
        self.name = suggestedTitle
    }

    private var context: MacDevicePlaylistContext? { request?.context }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let context, context.matches(model) {
                MacDeviceSheetHeading(title: purpose == .saveQueue ? "Save Queue as Playlist" : "Add to Playlist", count: tracks.count)
                if purpose == .saveQueue {
                    Text("The whole captured queue is included in its saved order, including earlier songs and repeated occurrences. Your active queue stays as it is.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Saved on this Mac with your imported music. The active queue stays as it is.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !model.deviceCollection.playlists.isEmpty {
                    List(selection: $destination) {
                        ForEach(model.deviceCollection.playlists) { playlist in
                            MacDevicePlaylistDestinationRow(title: playlist.title, count: playlist.entries.count)
                                .tag(playlist.id)
                        }
                    }
                    .frame(minHeight: 140, maxHeight: 260)
                    .disabled(createNew || operationID != nil)
                    .accessibilityIdentifier("device-add-playlist-destinations")
                }
                Toggle("Create a new playlist", isOn: $createNew)
                    .disabled(operationID != nil || model.deviceCollection.playlists.isEmpty)
                if createNew {
                    TextField("Playlist name", text: $name).textFieldStyle(.roundedBorder)
                        .focused($nameFocused).disabled(operationID != nil)
                        .accessibilityIdentifier("device-add-playlist-name")
                } else {
                    MacDeviceDuplicateChoice(repeatedCount: repeatedCount, selectedCount: tracks.count, skipExisting: $skipExisting)
                        .disabled(operationID != nil)
                }
                if !allRecordsPresent { Text("Some chosen songs are no longer in this device library. Keep your selection and reopen the current library.").foregroundStyle(.secondary) }
                if let errorMessage { MacDevicePlaylistError(message: errorMessage, dismiss: { self.errorMessage = nil }) }
                if operationID == nil { MacDevicePlaylistReadiness(model: model) }
                MacDeviceSheetFooter(isWorking: operationID != nil, canCommit: canSubmit,
                                     title: createNew ? "Create and Add" : "Add Songs",
                                     cancel: { dismiss() }, commit: commit)
            } else if request == nil { MacDevicePlaylistAdditionUnavailable() }
            else { MacDevicePlaylistRetired() }
        }
        .padding(26).frame(minWidth: 420, idealWidth: 520, maxWidth: 680)
        .interactiveDismissDisabled(operationID != nil)
        .task {
            if let request, !request.matches(model) { dismiss(); return }
            nameFocused = createNew
        }
        .onChange(of: createNew) { _, value in nameFocused = value }
        .onChange(of: MacDevicePlaylistContext.capture(model)) { _, _ in
            if context?.matches(model) != true { operationID = nil; dismiss() }
        }
        .accessibilityIdentifier("device-add-to-playlist-sheet")
        .onDisappear { operationID = nil }
    }

    private var existingIDs: Set<LocalMusicID> { Set(model.deviceCollection.playlists.first { $0.id == destination }?.entries.map(\.recordingID) ?? []) }
    private var recordingIDs: [MediaID: LocalMusicID] {
        model.deviceMusicProjection?.playlistIDs(for: tracks, in: context?.library) ?? [:]
    }
    private var allRecordsPresent: Bool {
        let index = recordingIDs
        return tracks.allSatisfy { index[$0.id] != nil }
    }
    private var repeatedCount: Int {
        let index = recordingIDs, existing = existingIDs
        return tracks.count { index[$0.id].map { existing.contains($0) } == true }
    }
    private var additions: [Track] {
        guard !createNew && skipExisting else { return tracks }
        // Only destination membership is excluded; do not deduplicate incoming repeats.
        return MacDevicePlaylistSelection.additions(tracks, recordingIDs: recordingIDs, existing: existingIDs)
    }
    private var canSubmit: Bool {
        guard context?.matches(model) == true, operationID == nil, model.deviceCollection.canEdit,
              !tracks.isEmpty, allRecordsPresent, !additions.isEmpty else { return false }
        if createNew { return (try? DevicePlaylist.normalizedTitle(name)) != nil }
        return destination.map { model.deviceCollection.playlist($0) != nil } == true
    }
    private func commit() {
        guard canSubmit, let context else { return }
        let ticket = UUID(), incoming = tracks, target = destination, title = name, creates = createNew, skips = skipExisting
        operationID = ticket; errorMessage = nil
        Task {
            guard context.matches(model), operationID == ticket, !Task.isCancelled else { return }
            guard model.deviceCollection.canEdit else {
                operationID = nil
                errorMessage = model.deviceCollection.error ?? String(localized: "Playlist editing is currently unavailable. Your selection is preserved.")
                return
            }
            let index = model.deviceMusicProjection?.playlistIDs(for: incoming, in: context.library) ?? [:]
            let destinationPlaylist = target.flatMap { model.deviceCollection.playlist($0) }
            guard creates || destinationPlaylist != nil else {
                operationID = nil; errorMessage = String(localized: "The destination playlist changed. Choose a current playlist; your song selection is preserved."); return
            }
            let existing = Set(destinationPlaylist?.entries.map(\.recordingID) ?? [])
            guard let selected = MacDevicePlaylistSelection.admittedTracks(incoming, recordingIDs: index, existing: existing, skipExisting: !creates && skips) else {
                operationID = nil; errorMessage = String(localized: "Some chosen songs are no longer in this device library. No songs were added; your selection is preserved."); return
            }
            guard !selected.isEmpty else {
                operationID = nil; errorMessage = String(localized: "Every chosen song is now in this playlist. Choose Add Again to keep additional occurrences."); return
            }
            let saved: Bool
            if creates { saved = await model.deviceCollection.create(title: title, tracks: selected, expectedSessionID: context.session) != nil }
            else if let target { saved = await model.deviceCollection.append(selected, to: target, expectedSessionID: context.session) }
            else { saved = false }
            guard context.matches(model), operationID == ticket else { return }
            operationID = nil
            if saved { dismiss() }
            else { errorMessage = model.deviceCollection.error ?? String(localized: "The songs could not be added. Your name and selection are preserved.") }
        }
    }
}

fileprivate struct MacDevicePlaylistContext: Hashable {
    let library: DeviceLibraryID
    let session: UUID
    let presentation: UUID
    @MainActor static func capture(_ model: MacAppModel) -> Self? {
        guard model.isUsingDeviceLibrary, let library = model.deviceLibraryID, model.deviceCollection.libraryID == library else { return nil }
        return .init(library: library, session: model.deviceCollection.librarySessionID, presentation: model.libraryPresentationID)
    }
    @MainActor func matches(_ model: MacAppModel) -> Bool { self == Self.capture(model) }
}

private struct MacDevicePlaylistCardValue: Identifiable, Sendable {
    let playlist: DevicePlaylist
    let covers: [LocalMusicRecord]
    var id: DevicePlaylistID { playlist.id }
    static func covers<Records: Sequence>(from records: Records) -> [LocalMusicRecord] where Records.Element == LocalMusicRecord {
        var revisions: Set<String> = [], result: [LocalMusicRecord] = []
        for record in records {
            guard record.availability != .removed, let artwork = record.artwork, revisions.insert(artwork.sha256).inserted else { continue }
            result.append(record)
            if result.count == 4 { break }
        }
        return result
    }
    @concurrent static func prepare(playlists: [DevicePlaylist], records: [LocalMusicRecord], query: String) async -> [Self] {
        let index = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let search = MusicSearchQuery(query)
        return playlists.filter { search.matches(playlistTitle: $0.title) }.map { playlist in
            .init(playlist: playlist, covers: covers(from: playlist.entries.lazy.compactMap { index[$0.recordingID] }))
        }
    }
}

private struct MacDevicePlaylistRowValue: Identifiable, Sendable {
    let id: UUID
    let number: Int
    let record: LocalMusicRecord
}

private struct MacDeviceShelfHeading: View {
    let count: Int
    let canEdit: Bool
    let create: () -> Void
    let restore: () -> Void
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 22) {
                MacDeviceShelfTitle(count: count)
                Spacer(minLength: 16)
                MacDeviceShelfButtons(canEdit: canEdit, create: create, restore: restore)
            }
            VStack(alignment: .leading, spacing: 16) {
                MacDeviceShelfTitle(count: count)
                MacDeviceShelfButtons(canEdit: canEdit, create: create, restore: restore)
            }
        }
    }
}
private struct MacDeviceShelfTitle: View {
    let count: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Your Playlists").font(.system(size: 32, weight: .bold, design: .rounded)).accessibilityAddTraits(.isHeader)
            Text("\(count) playlists · On This Mac").font(.callout).foregroundStyle(.secondary)
        }
    }
}
private struct MacDeviceShelfButtons: View {
    let canEdit: Bool
    let create: () -> Void
    let restore: () -> Void
    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button("New Playlist", systemImage: "plus", action: create).buttonStyle(.glassProminent)
                    .accessibilityIdentifier("device-playlist-create")
                Button("Restore Backup", systemImage: "square.and.arrow.down", action: restore).buttonStyle(.glass)
                    .accessibilityIdentifier("device-playlist-restore")
            }
        }
        .controlSize(.regular).disabled(!canEdit)
    }
}
private struct MacDevicePlaylistShelfList: View {
    let rows: [MacDevicePlaylistCardValue]
    @Binding var selection: Set<DevicePlaylistID>
    let query: String
    let open: (DevicePlaylistID) -> Void
    let rename: (DevicePlaylist) -> Void
    let delete: (DevicePlaylist) -> Void
    let model: MacAppModel
    var body: some View {
        List(selection: $selection) {
            ForEach(rows) { row in
                MacDevicePlaylistCard(model: model, row: row).tag(row.id)
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .frame(minHeight: 0, idealHeight: 360, maxHeight: .infinity)
        .contextMenu(forSelectionType: DevicePlaylistID.self) { ids in
            if let row = rows.first(where: { ids.contains($0.id) }), ids.count == 1 {
                Button("Open Playlist") { open(row.id) }
                Button("Rename…") { rename(row.playlist) }.disabled(!model.deviceCollection.canEdit)
                Button("Delete Playlist…", role: .destructive) { delete(row.playlist) }.disabled(!model.deviceCollection.canEdit)
            }
        } primaryAction: { ids in
            if let row = rows.first(where: { ids.contains($0.id) }) { open(row.id) }
        }
        .overlay { if rows.isEmpty { ContentUnavailableView.search(text: query) } }
        .accessibilityIdentifier("device-playlist-shelf-list")
    }
}
private struct MacDevicePlaylistCard: View {
    let model: MacAppModel
    let row: MacDevicePlaylistCardValue
    var body: some View {
        HStack(spacing: 18) {
            MacDevicePlaylistCover(model: model, records: row.covers, seed: row.id.rawValue.uuidString, size: 76)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                Text(row.playlist.title).font(.system(size: 20, weight: .semibold, design: .rounded)).lineLimit(2)
                Text("\(row.playlist.entries.count) songs · On This Mac").foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.forward").foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}
private struct MacDeviceShelfSelectionActions: View {
    let count: Int
    let playlist: DevicePlaylist?
    let canEdit: Bool
    let clear: () -> Void
    let open: (DevicePlaylist) -> Void
    let rename: (DevicePlaylist) -> Void
    let delete: (DevicePlaylist) -> Void
    var body: some View {
        HStack(spacing: 12) {
            Text("\(count) selected").font(.callout).foregroundStyle(.secondary)
            if let playlist {
                Button("Open", systemImage: "arrow.up.forward.app") { open(playlist) }
                Button("Rename…") { rename(playlist) }.disabled(!canEdit)
                Button("Delete…", role: .destructive) { delete(playlist) }.disabled(!canEdit)
            } else { Text("Choose one playlist to open or edit.").font(.callout).foregroundStyle(.secondary) }
            Spacer(minLength: 4)
            Button("Clear", action: clear)
        }
        .buttonStyle(.glass).controlSize(.small)
    }
}
private struct MacDevicePlaylistStarter: View {
    var body: some View {
        HStack(spacing: 24) {
            MacArtwork(seed: "device-playlists", size: 96).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 9) {
                Text("Make room for your favorites").font(.system(size: 22, weight: .bold, design: .rounded))
                Text("Create an empty playlist, then add imported songs and albums. Restore a JSON backup from this device library to bring back its order and repeated songs.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 24).frame(maxWidth: 820, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
struct MacDevicePlaylistAdditionUnavailable: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ContentUnavailableView {
            Label("Song Selection Unavailable", systemImage: "music.note.list")
        } description: {
            Text("Choose songs from the current device library again. No playlist changes have been made.")
        } actions: {
            Button("Cancel", role: .cancel) { dismiss() }.buttonStyle(.glass).keyboardShortcut(.cancelAction)
        }
    }
}

private struct MacDevicePlaylistRetired: View {
    var body: some View {
        ContentUnavailableView {
            Label("Open the current device library", systemImage: "externaldrive")
        } description: {
            Text("This playlist view belongs to a previous library session. Choose On This Mac to continue with its current playlists.")
        }
    }
}
private struct MacDevicePlaylistError: View {
    let message: String
    let dismiss: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Label(message, systemImage: "exclamationmark.circle").fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Dismiss", systemImage: "xmark", action: dismiss).labelStyle(.iconOnly).buttonStyle(.glass)
        }
        .font(.callout).foregroundStyle(.primary)
        .accessibilityIdentifier("device-playlist-error")
    }
}
private struct MacDevicePlaylistReadiness: View {
    let model: MacAppModel
    var body: some View {
        if !model.deviceCollection.canEdit {
            if model.deviceCollection.isWorking {
                ProgressView("A playlist change is being saved…").controlSize(.small)
            } else if model.deviceCollection.isLoading {
                ProgressView("Loading device playlists…").controlSize(.small)
            } else {
                Label(model.deviceCollection.error ?? String(localized: "Open the current device library before editing playlists."), systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct MacDevicePlaylistCover: View {
    let model: MacAppModel
    let records: [LocalMusicRecord]
    let seed: String
    let size: CGFloat
    var body: some View {
        ZStack {
            MacArtwork(seed: seed, size: size)
            if records.count == 1, let record = records.first {
                MacDeviceArtworkTile(model: model, record: record, size: size)
            } else {
                ForEach(records.prefix(4).enumerated(), id: \.element.id) { offset, record in
                    MacDeviceArtworkTile(model: model, record: record, size: size * 0.64)
                        .offset(x: offset.isMultiple(of: 2) ? -size * 0.18 : size * 0.18,
                                y: offset < 2 ? -size * 0.18 : size * 0.18)
                }
            }
        }
        .frame(width: size, height: size).clipShape(.rect(cornerRadius: 10))
    }
}
private struct MacDeviceArtworkTile: View {
    let model: MacAppModel
    let record: LocalMusicRecord
    let size: CGFloat
    @Environment(\.displayScale) private var scale
    @State private var loaded: Loaded?
    private struct Key: Hashable { let id: LocalMusicID; let revision: String?; let context: UUID; let pixels: Int }
    private struct Loaded { let key: Key; let image: NSImage }
    private var key: Key { .init(id: record.id, revision: record.artwork?.sha256, context: model.libraryPresentationID, pixels: min(512, max(64, Int(size * scale)))) }
    var body: some View {
        ZStack {
            if let loaded, loaded.key == key { Image(nsImage: loaded.image).resizable().scaledToFit() }
            else { MacArtwork(seed: record.id.rawValue.uuidString, size: size) }
        }
        .frame(width: size, height: size).clipShape(.rect(cornerRadius: 6))
        .task(id: key) {
            let request = key
            guard record.artwork != nil, record.availability != .removed,
                  let image = await model.artwork(for: record.track, maxDimension: request.pixels),
                  !Task.isCancelled, model.libraryPresentationID == request.context else { return }
            loaded = .init(key: request, image: image)
        }
        .accessibilityLabel(loaded?.key == key ? Text("Imported album artwork") : Text("Abstract artwork placeholder"))
    }
}

/// Pure selection rules used by both add paths. Recording membership never deduplicates input order.
enum MacDevicePlaylistSelection {
    static func completeSelection<Row: Identifiable>(_ rows: [Row], ids: Set<Row.ID>) -> [Row]? {
        guard !ids.isEmpty else { return nil }
        let selected = rows.filter { ids.contains($0.id) }
        guard selected.count == ids.count, Set(selected.map(\.id)) == ids else { return nil }
        return selected
    }
    static func additions(_ tracks: [Track], recordingIDs: [MediaID: LocalMusicID], existing: Set<LocalMusicID>) -> [Track] {
        tracks.filter { recordingIDs[$0.id].map { !existing.contains($0) } == true }
    }
    static func admittedTracks(_ tracks: [Track], recordingIDs: [MediaID: LocalMusicID], existing: Set<LocalMusicID>, skipExisting: Bool) -> [Track]? {
        guard !tracks.isEmpty, tracks.allSatisfy({ recordingIDs[$0.id] != nil }) else { return nil }
        return skipExisting ? additions(tracks, recordingIDs: recordingIDs, existing: existing) : tracks
    }
    static func canUndoDeletion(_ displayed: DevicePlaylistOperation, journal: [DevicePlaylistOperation],
                                present: Set<DevicePlaylistID>, undoable: Set<DevicePlaylistID>) -> Bool {
        guard displayed.intent == .delete, !present.contains(displayed.playlistID), undoable.contains(displayed.playlistID),
              let latest = journal.last(where: { $0.playlistID == displayed.playlistID }) else { return false }
        return latest.id == displayed.id && latest.intent == .delete
    }
    static func preservingHidden(_ newSelection: Set<UUID>, previous: Set<UUID>, visible: Set<UUID>) -> Set<UUID> {
        newSelection.union(previous.subtracting(visible))
    }
}

private struct MacDeviceSheetHeading: View {
    let title: LocalizedStringKey
    let count: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 25, weight: .bold, design: .rounded)).accessibilityAddTraits(.isHeader)
            Text("\(count) songs · On This Mac").foregroundStyle(.secondary)
        }
    }
}
private struct MacDeviceSheetFooter: View {
    let isWorking: Bool
    let canCommit: Bool
    let title: LocalizedStringKey
    let cancel: () -> Void
    let commit: () -> Void
    var body: some View {
        HStack(spacing: 14) {
            if isWorking { ProgressView("Saving…").controlSize(.small) }
            Spacer(minLength: 12)
            Button("Cancel", action: cancel).buttonStyle(.glass).keyboardShortcut(.cancelAction).disabled(isWorking)
            Button(action: commit) { Text(title) }
                .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction).disabled(!canCommit || isWorking)
                .accessibilityIdentifier("device-playlist-sheet-commit")
        }
    }
}
private struct MacDevicePlaylistDestinationRow: View {
    let title: String
    let count: Int
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "music.note.list").foregroundStyle(.secondary)
            Text(title).font(.headline).lineLimit(2)
            Spacer(minLength: 8)
            Text("\(count) songs").foregroundStyle(.secondary)
        }
        .padding(.vertical, 6).accessibilityElement(children: .combine)
    }
}
private struct MacDeviceDuplicateChoice: View {
    let repeatedCount: Int
    let selectedCount: Int
    @Binding var skipExisting: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Songs already in this playlist", selection: $skipExisting) {
                Text("Add Again").tag(false)
                Text("Skip Existing").tag(true)
            }
            .pickerStyle(.segmented).accessibilityIdentifier("device-playlist-duplicate-policy")
            Text("\(repeatedCount) of \(selectedCount) chosen songs are already in the destination. Repeats within your new selection keep their order.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct MacDevicePlaylistSheetRequest: Identifiable {
    enum Purpose { case create, rename(DevicePlaylistID, String), restore }
    let id = UUID()
    let context: MacDevicePlaylistContext
    let purpose: Purpose
}
private struct MacDevicePlaylistDeleteRequest {
    let playlist: DevicePlaylist
    let context: MacDevicePlaylistContext
}
private struct MacDevicePlaylistRequestedSheet: View {
    let model: MacAppModel
    let request: MacDevicePlaylistSheetRequest
    let created: (DevicePlaylistID) -> Void
    var body: some View {
        switch request.purpose {
        case .create:
            MacDevicePlaylistNameSheet(model: model, request: request, playlistID: nil, initialName: "", created: created)
        case .rename(let id, let title):
            MacDevicePlaylistNameSheet(model: model, request: request, playlistID: id, initialName: title, created: created)
        case .restore:
            MacDevicePlaylistBackupSheet(model: model, context: request.context, created: created)
        }
    }
}
private struct MacDevicePlaylistNameSheet: View {
    let model: MacAppModel
    let request: MacDevicePlaylistSheetRequest
    let playlistID: DevicePlaylistID?
    let created: (DevicePlaylistID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var operationID: UUID?
    @State private var errorMessage: String?
    @FocusState private var nameFocused: Bool
    init(model: MacAppModel, request: MacDevicePlaylistSheetRequest, playlistID: DevicePlaylistID?, initialName: String,
         created: @escaping (DevicePlaylistID) -> Void) {
        self.model = model; self.request = request; self.playlistID = playlistID; self.created = created
        self.name = initialName
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if request.context.matches(model) {
                Text(playlistID == nil ? LocalizedStringKey("New Playlist") : LocalizedStringKey("Rename Playlist"))
                    .font(.system(size: 25, weight: .bold, design: .rounded)).accessibilityAddTraits(.isHeader)
                Text("On This Mac").foregroundStyle(.secondary)
                TextField("Playlist name", text: $name).textFieldStyle(.roundedBorder)
                    .focused($nameFocused).disabled(operationID != nil).onSubmit(save)
                    .accessibilityIdentifier("device-playlist-name")
                if (try? DevicePlaylist.normalizedTitle(name)) == nil && !name.isEmpty {
                    Text("Use a name of 1–200 characters without control characters.").font(.callout).foregroundStyle(.secondary)
                }
                if let errorMessage { MacDevicePlaylistError(message: errorMessage, dismiss: { self.errorMessage = nil }) }
                if operationID == nil { MacDevicePlaylistReadiness(model: model) }
                MacDeviceSheetFooter(isWorking: operationID != nil,
                                     canCommit: model.deviceCollection.canEdit && (try? DevicePlaylist.normalizedTitle(name)) != nil,
                                     title: playlistID == nil ? "Create Playlist" : "Save Name", cancel: { dismiss() }, commit: save)
            } else { MacDevicePlaylistRetired() }
        }
        .padding(26).frame(minWidth: 400, idealWidth: 490, maxWidth: 640)
        .interactiveDismissDisabled(operationID != nil)
        .task { nameFocused = true }
        .onChange(of: MacDevicePlaylistContext.capture(model)) { _, _ in
            if !request.context.matches(model) { operationID = nil; dismiss() }
        }
        .onDisappear { operationID = nil }
    }
    private func save() {
        guard request.context.matches(model), operationID == nil, model.deviceCollection.canEdit,
              (try? DevicePlaylist.normalizedTitle(name)) != nil else { return }
        let ticket = UUID(), title = name, context = request.context
        operationID = ticket; errorMessage = nil
        Task {
            let result: DevicePlaylistID?
            if let playlistID {
                result = await model.deviceCollection.rename(playlistID, title: title, expectedSessionID: context.session) ? playlistID : nil
            } else {
                result = await model.deviceCollection.create(title: title, expectedSessionID: context.session)?.id
            }
            guard context.matches(model), operationID == ticket else { return }
            operationID = nil
            if let result { dismiss(); if playlistID == nil { created(result) } }
            else { errorMessage = model.deviceCollection.error ?? String(localized: "The playlist could not be saved. Your name is preserved.") }
        }
    }
}

private struct MacDeviceDeletedPlaylistUndo: View {
    let model: MacAppModel
    let report: (String?) -> Void
    @State private var operationID: UUID?
    @State private var isPresented = false
    private var deletions: [DevicePlaylistOperation] {
        let present = Set(model.deviceCollection.playlists.map(\.id))
        var seen: Set<DevicePlaylistID> = []
        return model.deviceCollection.journal.reversed().filter {
            guard seen.insert($0.playlistID).inserted else { return false }
            return $0.intent == .delete && !present.contains($0.playlistID) && model.deviceCollection.undoablePlaylistIDs.contains($0.playlistID)
        }
    }
    var body: some View {
        if let context = MacDevicePlaylistContext.capture(model), !deletions.isEmpty {
            HStack(spacing: 12) {
                Menu("Undo Deleted Playlist", systemImage: "arrow.uturn.backward") {
                    ForEach(deletions) { deletion in
                        Button(deletion.base?.title ?? String(localized: "Deleted Playlist")) { undo(deletion, context: context) }
                    }
                }
                .buttonStyle(.glass).disabled(!model.deviceCollection.canEdit || operationID != nil)
                if operationID != nil { ProgressView().controlSize(.small) }
            }
            .onChange(of: MacDevicePlaylistContext.capture(model)) { _, _ in operationID = nil }
            .onAppear { isPresented = true }
            .onDisappear { isPresented = false; operationID = nil }
        }
    }
    private func canUndo(_ deletion: DevicePlaylistOperation) -> Bool {
        MacDevicePlaylistSelection.canUndoDeletion(deletion, journal: model.deviceCollection.journal,
                                                   present: Set(model.deviceCollection.playlists.map(\.id)),
                                                   undoable: model.deviceCollection.undoablePlaylistIDs)
    }
    private func undo(_ deletion: DevicePlaylistOperation, context: MacDevicePlaylistContext) {
        guard isPresented, context.matches(model), operationID == nil, model.deviceCollection.canEdit, canUndo(deletion) else {
            report(String(localized: "That deleted-playlist action is no longer available. Choose a current deletion; your playlists have been preserved."))
            return
        }
        let ticket = UUID(); operationID = ticket
        Task {
            guard isPresented, context.matches(model), operationID == ticket, !Task.isCancelled else { return }
            guard model.deviceCollection.canEdit, canUndo(deletion) else {
                operationID = nil
                report(String(localized: "That deleted-playlist action is no longer available. Choose a current deletion; your playlists have been preserved."))
                return
            }
            let accepted = await model.deviceCollection.undo(deletion.playlistID, expectedSessionID: context.session)
            guard context.matches(model), operationID == ticket else { return }
            operationID = nil
            report(accepted ? nil : model.deviceCollection.error ?? String(localized: "The playlist could not be restored. Your imported music remains available."))
        }
    }
}

private struct MacDevicePlaylistDetailHeading: View {
    let model: MacAppModel
    let playlist: DevicePlaylist
    let covers: [LocalMusicRecord]
    let playlistState: MacDevicePlaylistAdmission.State
    let canPlay: Bool
    let canEdit: Bool
    let canUndo: Bool
    let canReload: Bool
    let play: () -> Void
    let add: () -> Void
    let rename: () -> Void
    let undo: () -> Void
    let export: () -> Void
    let reload: () -> Void
    let delete: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 22) {
            MacDevicePlaylistCover(model: model, records: covers, seed: playlist.id.rawValue.uuidString, size: 116)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 12) {
                Text(playlist.title).font(.system(size: 29, weight: .bold, design: .rounded))
                    .lineLimit(3).accessibilityAddTraits(.isHeader).textSelection(.enabled)
                Text("\(playlist.entries.count) songs · On This Mac").foregroundStyle(.secondary)
                MacDevicePlaylistDetailActions(canPlay: canPlay, canEdit: canEdit, canUndo: canUndo,
                                             canReload: canReload, play: play, add: add, rename: rename, undo: undo, export: export, reload: reload, delete: delete)
                if playlistState == .updating {
                    Text("Updating playlist…")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if playlistState == .changed {
                    Text("Playlist changed. Wait for the latest order or reload the playlist.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if !canPlay && !playlist.entries.isEmpty {
                    Text("Make every song available to play this playlist in its complete order.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }
}
private struct MacDevicePlaylistDetailActions: View {
    let canPlay: Bool
    let canEdit: Bool
    let canUndo: Bool
    let canReload: Bool
    let play: () -> Void
    let add: () -> Void
    let rename: () -> Void
    let undo: () -> Void
    let export: () -> Void
    let reload: () -> Void
    let delete: () -> Void
    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button("Play", systemImage: "play.fill", action: play).buttonStyle(.glassProminent).disabled(!canPlay)
                    .accessibilityIdentifier("device-playlist-play")
                Button("Add Music", systemImage: "plus", action: add).buttonStyle(.glass).disabled(!canEdit)
                    .accessibilityIdentifier("device-playlist-add-music")
                Menu("Playlist Actions", systemImage: "ellipsis") {
                    Button("Rename…", action: rename).disabled(!canEdit)
                    Button("Undo Playlist Change", systemImage: "arrow.uturn.backward", action: undo).disabled(!canEdit || !canUndo)
                    Button("Export JSON Backup…", systemImage: "square.and.arrow.up", action: export).disabled(!canEdit)
                    Button("Reload Playlist", systemImage: "arrow.clockwise", action: reload).disabled(!canReload)
                    Divider()
                    Button("Delete Playlist…", role: .destructive, action: delete).disabled(!canEdit)
                }
                .buttonStyle(.glass).labelStyle(.iconOnly).accessibilityIdentifier("device-playlist-actions")
            }
        }
    }
}
private struct MacDevicePlaylistSelectionBar: View {
    let count: Int
    let hiddenCount: Int
    let isFiltered: Bool
    let canEdit: Bool
    let canEarlier: Bool
    let canLater: Bool
    let clear: () -> Void
    let reveal: () -> Void
    let earlier: () -> Void
    let later: () -> Void
    let remove: () -> Void
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                MacDevicePlaylistSelectionLabel(count: count, hiddenCount: hiddenCount)
                Spacer(minLength: 4)
                MacDevicePlaylistSelectionActions(count: count, hiddenCount: hiddenCount, isFiltered: isFiltered, canEdit: canEdit,
                                                  canEarlier: canEarlier, canLater: canLater, clear: clear, reveal: reveal,
                                                  earlier: earlier, later: later, remove: remove)
            }
            VStack(alignment: .leading, spacing: 8) {
                MacDevicePlaylistSelectionLabel(count: count, hiddenCount: hiddenCount)
                MacDevicePlaylistSelectionActions(count: count, hiddenCount: hiddenCount, isFiltered: isFiltered, canEdit: canEdit,
                                                  canEarlier: canEarlier, canLater: canLater, clear: clear, reveal: reveal,
                                                  earlier: earlier, later: later, remove: remove)
            }
        }
    }
}
private struct MacDevicePlaylistSelectionLabel: View {
    let count: Int
    let hiddenCount: Int
    var body: some View {
        if hiddenCount > 0 { Text("\(count) selected · \(hiddenCount) hidden by search").font(.callout).foregroundStyle(.secondary) }
        else { Text("\(count) selected").font(.callout).foregroundStyle(.secondary) }
    }
}
private struct MacDevicePlaylistSelectionActions: View {
    let count: Int
    let hiddenCount: Int
    let isFiltered: Bool
    let canEdit: Bool
    let canEarlier: Bool
    let canLater: Bool
    let clear: () -> Void
    let reveal: () -> Void
    let earlier: () -> Void
    let later: () -> Void
    let remove: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Button("Clear", action: clear).disabled(count == 0)
            if hiddenCount > 0 {
                Button("Reveal", action: reveal)
                    .accessibilityLabel("Reveal hidden selections")
                    .accessibilityHint("Show all selected songs before removing them.")
            }
            Button("Earlier", systemImage: "arrow.up", action: earlier).disabled(!canEdit || !canEarlier || count == 0 || isFiltered)
            Button("Later", systemImage: "arrow.down", action: later).disabled(!canEdit || !canLater || count == 0 || isFiltered)
            Button("Remove", systemImage: "minus", role: .destructive, action: remove).disabled(!canEdit || count == 0)
        }
        .buttonStyle(.glass).controlSize(.small)
        .help(hiddenCount > 0 ? Text("Reveal all selected songs before removing them.") :
              isFiltered ? Text("Clear search before reordering songs.") : Text("Edit selected songs in this playlist."))
    }
}

private struct MacDevicePlaylistTable: View {
    let model: MacAppModel
    let rows: [MacDevicePlaylistRowValue]
    @Binding var selection: Set<UUID>
    let selectedIDs: Set<UUID>
    let playlistIsCurrent: Bool
    let canEdit: Bool
    let canReorder: Bool
    let play: (Set<UUID>) -> Void
    let enqueue: (Set<UUID>) -> Void
    let moveFront: (Set<UUID>) -> Void
    let moveEnd: (Set<UUID>) -> Void
    let remove: (Set<UUID>) -> Void
    var body: some View {
        Table(rows, selection: $selection) {
            TableColumn("#") { row in Text(row.number, format: .number).foregroundStyle(.secondary).monospacedDigit() }
                .width(38)
            TableColumn("Song") { row in Text(row.record.track.title).font(.headline).lineLimit(1) }.width(min: 160, ideal: 260)
            TableColumn("Artist") { row in Text(row.record.track.artist).foregroundStyle(.secondary).lineLimit(1) }.width(min: 100, ideal: 170)
            TableColumn("Album") { row in Text(row.record.track.album).foregroundStyle(.secondary).lineLimit(1) }.width(min: 110, ideal: 200)
            TableColumn("Availability") { row in MacDeviceRecordingAvailability(record: row.record) }.width(min: 110, ideal: 130)
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if !ids.isEmpty {
                Button("Play Selection", systemImage: "play.fill") { play(ids) }.disabled(!canPlay(ids))
                Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { enqueue(ids) }.disabled(!model.canAppendToQueue || !canPlay(ids))
                Divider()
                Button("Move to Front") { moveFront(ids) }.disabled(!canEdit || !canReorder)
                Button("Move to End") { moveEnd(ids) }.disabled(!canEdit || !canReorder)
                Button("Remove Selected Songs", role: .destructive) { remove(ids) }.disabled(!canEdit)
            }
        } primaryAction: { ids in if canPlay(ids) { play(ids) } }
        .onDeleteCommand { if canEdit { remove(selectedIDs) } }
        .accessibilityIdentifier("device-playlist-occurrence-table")
    }
    private func canPlay(_ ids: Set<UUID>) -> Bool {
        guard playlistIsCurrent, let selected = MacDevicePlaylistSelection.completeSelection(rows, ids: ids) else { return false }
        return selected.allSatisfy { $0.record.isPlayable && model.canPlay($0.record.track) }
    }
}
private struct MacDeviceRecordingAvailability: View {
    let record: LocalMusicRecord
    var body: some View {
        switch record.availability {
        case .ready: Label("Available", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        case .missing: Label("Original Missing", systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
        case .removed: Label("Removed", systemImage: "minus.circle").foregroundStyle(.secondary)
        }
    }
}

private struct MacDevicePlaylistMusicPicker: View {
    let model: MacAppModel
    let playlistID: DevicePlaylistID
    let context: MacDevicePlaylistContext
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selection: Set<MediaID> = []
    @State private var skipExisting = false
    @State private var operationID: UUID?
    @State private var errorMessage: String?
    @State private var records: [LocalMusicRecord] = []
    @State private var preparationID = UUID()
    @State private var isPreparing = true
    @State private var filtered = MacOrderedSearch<LocalMusicRecord>()
    private var visible: [LocalMusicRecord] { filtered.rows }
    private func filterRecords() {
        filtered.update(records, term: query, accepts: { record, query in
            query.matches(record.track, quality: record.sourceFormat, excludingDisplayTitle: record.metadata.title == nil)
        })
    }
    private var chosen: [Track] { records.filter { selection.contains($0.id.mediaID) }.map(\.track) }
    private var selectionIsCurrent: Bool {
        let tracks = chosen
        return tracks.count == selection.count && model.deviceMusicProjection?.playlistIDs(for: tracks, in: context.library) != nil
    }
    private var existingIDs: Set<LocalMusicID> { Set(model.deviceCollection.playlist(playlistID)?.entries.map(\.recordingID) ?? []) }
    private var repeatedCount: Int {
        let existing = existingIDs
        return records.count { selection.contains($0.id.mediaID) && existing.contains($0.id) }
    }
    private var additions: [Track] {
        guard skipExisting else { return chosen }
        let tracks = chosen
        guard let index = model.deviceMusicProjection?.playlistIDs(for: tracks, in: context.library) else { return [] }
        return MacDevicePlaylistSelection.additions(tracks, recordingIDs: index, existing: existingIDs)
    }
    private var tableSelection: Binding<Set<MediaID>> {
        Binding(get: { selection.intersection(Set(visible.map { $0.track.id })) },
                set: { selection = $0.union(selection.subtracting(Set(visible.map { $0.track.id }))) })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if context.matches(model) {
                MacDeviceSheetHeading(title: "Add Imported Music", count: chosen.count)
                Text("Choose songs, then use Select Album to include their complete albums. Music is added in the library order shown here.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextField("Find imported music", text: $query).textFieldStyle(.roundedBorder)
                    .disabled(operationID != nil).accessibilityIdentifier("device-playlist-music-search")
                List(selection: tableSelection) {
                    ForEach(visible) { record in
                        MacDeviceMusicPickerRow(record: record).tag(record.track.id)
                    }
                }
                .contextMenu(forSelectionType: MediaID.self) { ids in
                    if let record = visible.first(where: { ids.contains($0.track.id) }), let album = record.track.albumID {
                        Button("Select Album") {
                            selection.formUnion(records.filter { $0.track.albumID == album }.map { $0.track.id })
                        }.disabled(operationID != nil)
                    }
                }
                .disabled(operationID != nil)
                .overlay {
                    if isPreparing && records.isEmpty { ProgressView("Preparing imported music…") }
                    else if records.isEmpty { ContentUnavailableView("Import music first", systemImage: "music.note", description: Text("Songs imported into this device library appear here.")) }
                    else if filtered.isSearching { ProgressView("Searching…") }
                    else if MusicSearchQuery(query).isTooLong { MacMusicSearchLimit { query = "" } }
                    else if visible.isEmpty { ContentUnavailableView.search(text: query) }
                }
                .frame(minHeight: 150, idealHeight: 230, maxHeight: 320)
                .accessibilityIdentifier("device-playlist-music-list")
                HStack {
                    let hidden = selection.subtracting(Set(visible.map { $0.track.id })).count
                    Text("\(selection.count) selected · \(hidden) hidden by search").foregroundStyle(.secondary)
                    Spacer()
                    Button("Select Album", systemImage: "square.stack") { selectAlbums() }
                        .disabled(selection.isEmpty || operationID != nil || isPreparing)
                        .help("Include every imported song from the selected songs’ albums.")
                    Button("Clear Selection") { selection = [] }.disabled(selection.isEmpty || operationID != nil)
                    if hidden > 0 { Button("Reveal") { query = "" }.disabled(operationID != nil) }
                }.font(.callout).buttonStyle(.glass)
                MacDeviceDuplicateChoice(repeatedCount: repeatedCount, selectedCount: chosen.count, skipExisting: $skipExisting).disabled(operationID != nil)
                if !selectionIsCurrent {
                    Text("Some selected songs are no longer in this device library. Clear your selection before choosing the available music; nothing will be silently omitted.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if skipExisting && !selection.isEmpty && additions.isEmpty { Text("Every chosen song is already in this playlist. Choose Add Again to keep additional occurrences.").foregroundStyle(.secondary) }
                if let errorMessage { MacDevicePlaylistError(message: errorMessage, dismiss: { self.errorMessage = nil }) }
                if operationID == nil { MacDevicePlaylistReadiness(model: model) }
                MacDeviceSheetFooter(isWorking: operationID != nil,
                                     canCommit: model.deviceCollection.canEdit && !isPreparing && selectionIsCurrent && model.deviceCollection.playlist(playlistID) != nil && !additions.isEmpty,
                                     title: "Add Songs", cancel: { dismiss() }, commit: add)
            } else { MacDevicePlaylistRetired() }
        }
        .padding(26).frame(minWidth: 490, idealWidth: 630, maxWidth: 820)
        .interactiveDismissDisabled(operationID != nil)
        .onChange(of: model.deviceMusicProjection?.generation, initial: true) { _, _ in prepare() }
        .onChange(of: MacDevicePlaylistContext.capture(model)) { _, _ in if !context.matches(model) { operationID = nil; dismiss() } }
        .onChange(of: query) { _, _ in filterRecords() }
        .onDisappear { filtered.retire(); operationID = nil; preparationID = UUID() }
    }
    private func prepare() {
        guard context.matches(model) else { return }
        let ticket = UUID(), source = model.localMusicRecords; preparationID = ticket; isPreparing = true
        Task {
            let prepared = await MacDeviceMusicPickerCatalog.prepare(source, library: context.library)
            guard context.matches(model), preparationID == ticket, !Task.isCancelled else { return }
            records = prepared; filterRecords(); isPreparing = false
        }
    }
    private func selectAlbums() {
        let albums = Set(chosen.compactMap(\.albumID))
        selection.formUnion(records.filter { $0.track.albumID.map { albums.contains($0) } == true }.map { $0.track.id })
    }
    private func add() {
        guard context.matches(model), operationID == nil, model.deviceCollection.canEdit, !isPreparing, selectionIsCurrent,
              model.deviceCollection.playlist(playlistID) != nil, !additions.isEmpty else { return }
        let incoming = chosen, skips = skipExisting, ticket = UUID(); operationID = ticket; errorMessage = nil
        Task {
            guard context.matches(model), operationID == ticket, !Task.isCancelled else { return }
            guard model.deviceCollection.canEdit else {
                operationID = nil
                errorMessage = model.deviceCollection.error ?? String(localized: "Playlist editing is currently unavailable. Your selection is preserved.")
                return
            }
            guard let destination = model.deviceCollection.playlist(playlistID) else {
                operationID = nil; errorMessage = String(localized: "The destination playlist changed. Your song selection is preserved."); return
            }
            let index = model.deviceMusicProjection?.playlistIDs(for: incoming, in: context.library) ?? [:]
            guard let tracks = MacDevicePlaylistSelection.admittedTracks(incoming, recordingIDs: index,
                                                                         existing: Set(destination.entries.map(\.recordingID)), skipExisting: skips) else {
                operationID = nil; errorMessage = String(localized: "Some chosen songs are no longer in this device library. No songs were added; your selection is preserved."); return
            }
            guard !tracks.isEmpty else {
                operationID = nil; errorMessage = String(localized: "Every chosen song is now in this playlist. Choose Add Again to keep additional occurrences."); return
            }
            let saved = await model.deviceCollection.append(tracks, to: playlistID, expectedSessionID: context.session)
            guard context.matches(model), operationID == ticket else { return }
            operationID = nil
            if saved { dismiss() }
            else { errorMessage = model.deviceCollection.error ?? String(localized: "The chosen music could not be added. Your selection is preserved.") }
        }
    }
}
private enum MacDeviceMusicPickerCatalog {
    @concurrent static func prepare(_ records: [LocalMusicRecord], library: DeviceLibraryID) async -> [LocalMusicRecord] {
        records.filter { $0.id.libraryID == library && $0.isValid && $0.availability != .removed }
            .sorted {
                let left = $0.metadata, right = $1.metadata
                if left.artist != right.artist { return (left.artist ?? "").localizedStandardCompare(right.artist ?? "") == .orderedAscending }
                if left.album != right.album { return (left.album ?? "").localizedStandardCompare(right.album ?? "") == .orderedAscending }
                if left.discNumber != right.discNumber { return (left.discNumber ?? 0) < (right.discNumber ?? 0) }
                if left.trackNumber != right.trackNumber { return (left.trackNumber ?? 0) < (right.trackNumber ?? 0) }
                if left.title != right.title { return (left.title ?? "").localizedStandardCompare(right.title ?? "") == .orderedAscending }
                return $0.id.rawValue.uuidString < $1.id.rawValue.uuidString
            }
    }
}
private struct MacDeviceMusicPickerRow: View {
    let record: LocalMusicRecord
    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(record.track.title).font(.headline).lineLimit(1)
                Text("\(record.track.artist) · \(record.track.album)").foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if record.availability != .ready { MacDeviceRecordingAvailability(record: record).font(.callout) }
        }
        .padding(.vertical, 4).accessibilityElement(children: .combine)
    }
}

private struct MacDevicePlaylistExportRequest: Identifiable {
    let id = UUID()
    let context: MacDevicePlaylistContext
    let document: MacDevicePlaylistBackupDocument
    let filename: String
    init(context: MacDevicePlaylistContext, data: Data, title: String) {
        self.context = context; document = .init(data: data)
        let safe = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        filename = String(safe.prefix(120)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
private struct MacDevicePlaylistBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, !data.isEmpty, data.count <= 5_242_880 else { throw DevicePlaylistError.invalidBackup }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
private struct MacDevicePlaylistBackupSheet: View {
    let model: MacAppModel
    let context: MacDevicePlaylistContext
    let created: (DevicePlaylistID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var chooserID: UUID?
    @State private var showsImporter = false
    @State private var operationID: UUID?
    @State private var originalData: Data?
    @State private var preview: DevicePlaylistImportPreview?
    @State private var name = ""
    @State private var errorMessage: String?
    private var canRestore: Bool {
        context.matches(model) && model.deviceCollection.canEdit && operationID == nil && chooserID == nil &&
        originalData != nil && preview?.unresolvedCount == 0 && (try? DevicePlaylist.normalizedTitle(name)) != nil
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if context.matches(model) {
                Text("Restore Playlist Backup").font(.system(size: 25, weight: .bold, design: .rounded)).accessibilityAddTraits(.isHeader)
                Text("JSON backups from this device library restore a new playlist. Imported originals must still match; existing playlists and the active queue are preserved.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Choose JSON Backup…", systemImage: "doc.badge.plus", action: choose)
                    .buttonStyle(.glass).disabled(operationID != nil || chooserID != nil || !model.deviceCollection.canEdit)
                    .accessibilityIdentifier("device-playlist-backup-choose")
                if let preview {
                    TextField("Restored playlist name", text: $name).textFieldStyle(.roundedBorder).disabled(operationID != nil)
                    Text("\(preview.matchedCount) of \(preview.totalCount) songs matched · \(preview.unresolvedCount) unavailable")
                        .foregroundStyle(.secondary)
                    Text("Originals are checked again when you restore.").font(.callout).foregroundStyle(.secondary)
                    MacDevicePlaylistBackupPreview(rows: preview.rows, records: model.localMusicRecords)
                        .frame(minHeight: 160, idealHeight: 240, maxHeight: 330)
                    if preview.unresolvedCount > 0 { Text("Restore is available when every original matches. No songs will be silently omitted.").foregroundStyle(.secondary) }
                }
                if let errorMessage { MacDevicePlaylistError(message: errorMessage, dismiss: { self.errorMessage = nil }) }
                if operationID == nil { MacDevicePlaylistReadiness(model: model) }
                MacDeviceSheetFooter(isWorking: operationID != nil, canCommit: canRestore, title: "Restore New Playlist",
                                     cancel: { dismiss() }, commit: restore)
            } else { MacDevicePlaylistRetired() }
        }
        .padding(26).frame(minWidth: 480, idealWidth: 600, maxWidth: 800)
        .interactiveDismissDisabled(operationID != nil)
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.json], allowsMultipleSelection: false) { [ticket = chooserID] result in
            selected(result, ticket: ticket)
        }
        .onChange(of: MacDevicePlaylistContext.capture(model)) { _, _ in
            if !context.matches(model) { chooserID = nil; operationID = nil; showsImporter = false; originalData = nil; preview = nil; dismiss() }
        }
        .onDisappear { chooserID = nil; operationID = nil; showsImporter = false }
    }
    private func choose() {
        guard context.matches(model), operationID == nil, chooserID == nil, model.deviceCollection.canEdit else { return }
        chooserID = UUID(); showsImporter = true
    }
    private func selected(_ result: Result<[URL], any Error>, ticket: UUID?) {
        guard let ticket, chooserID == ticket, context.matches(model) else { return }
        chooserID = nil
        switch result {
        case .failure(let error):
            let failure = error as NSError
            if failure.domain != NSCocoaErrorDomain || failure.code != CocoaError.userCancelled.rawValue {
                errorMessage = String(localized: "The backup could not be opened. Your existing preview is preserved.")
            }
        case .success(let urls):
            guard let url = urls.first else { return }
            let operation = UUID(); operationID = operation; errorMessage = nil
            Task {
                do {
                    guard context.matches(model), operationID == operation, !Task.isCancelled else { return }
                    let bytes = try await MacDevicePlaylistBackupReader.read(url)
                    guard context.matches(model), operationID == operation, !Task.isCancelled else { return }
                    let candidate = await model.deviceCollection.previewImport(bytes, expectedSessionID: context.session)
                    guard context.matches(model), operationID == operation, !Task.isCancelled else { return }
                    operationID = nil
                    if let candidate { originalData = bytes; preview = candidate; name = candidate.title }
                    else { errorMessage = model.deviceCollection.error ?? String(localized: "This backup cannot be restored in the selected device library. Your existing preview is preserved.") }
                } catch {
                    guard context.matches(model), operationID == operation, !Task.isCancelled else { return }
                    operationID = nil
                    errorMessage = String(localized: "Choose a readable JSON playlist backup no larger than 5 MB. Your existing preview is preserved.")
                }
            }
        }
    }
    private func restore() {
        guard canRestore, let originalData else { return }
        let ticket = UUID(), title = name; operationID = ticket; errorMessage = nil
        Task {
            let playlist = await model.deviceCollection.importBackup(originalData, title: title, expectedSessionID: context.session)
            guard context.matches(model), operationID == ticket else { return }
            operationID = nil
            if let playlist { dismiss(); created(playlist.id) }
            else { errorMessage = model.deviceCollection.error ?? String(localized: "The playlist could not be restored. Your backup preview and name are preserved.") }
        }
    }
}
enum MacDevicePlaylistBackupReader {
    @concurrent static func read(_ url: URL) async throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= 5_242_880 else { throw DevicePlaylistError.invalidBackup }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var bytes = Data()
        while bytes.count <= 5_242_880 {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: min(65_536, 5_242_881 - bytes.count)), !chunk.isEmpty else { break }
            bytes.append(chunk)
        }
        guard !bytes.isEmpty, bytes.count <= 5_242_880 else { throw DevicePlaylistError.invalidBackup }
        return bytes
    }
}
private struct MacDevicePlaylistBackupPreview: View {
    let rows: [DevicePlaylistImportRow]
    let records: [LocalMusicRecord]
    private var index: [LocalMusicID: LocalMusicRecord] { Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }
    var body: some View {
        let index = index
        List(rows) { row in
            MacDevicePlaylistBackupRow(row: row, record: row.matchedRecordingID.flatMap { index[$0] })
        }
        .accessibilityIdentifier("device-playlist-backup-preview")
    }
}
private struct MacDevicePlaylistBackupRow: View {
    let row: DevicePlaylistImportRow
    let record: LocalMusicRecord?
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: row.matchedRecordingID == nil ? "exclamationmark.circle" : "checkmark.circle").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(record?.track.title ?? String(localized: "Unavailable Recording")).font(.headline)
                if let record { Text("\(record.track.artist) · \(record.track.album)").foregroundStyle(.secondary) }
                if let reason = row.unresolvedReason { Text(Self.explanation(reason)).foregroundStyle(.secondary) }
            }
        }.padding(.vertical, 4).accessibilityElement(children: .combine)
    }
    private static func explanation(_ reason: DevicePlaylistImportUnresolvedReason) -> LocalizedStringKey {
        switch reason {
        case .foreignLibrary: "This recording belongs to another device library."
        case .missingRecording: "This recording is not registered in the selected library."
        case .removedRecording: "This recording was removed from the device library."
        case .missingOriginal: "The imported original is missing."
        case .changedOriginal: "The imported original no longer matches the backup."
        }
    }
}
