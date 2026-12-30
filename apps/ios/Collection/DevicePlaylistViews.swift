import SwiftUI
import UniformTypeIdentifiers
import RevAMPedDomain
import DesignSystem

/// Native device curation; the supplied app remains the only catalog/player authority.
struct DevicePlaylistsView: View {
    let model: AppModel
    @State private var query = ""
    @State private var nameRequest: DevicePlaylistNameRequest?
    @State private var importRequest: DevicePlaylistBackupImportRequest?

    var body: some View {
        Group {
            if let context = DevicePlaylistViewContext(model: model) {
                List {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Your music, your order").font(.title2.bold()).fontDesign(.rounded)
                            Text("On this device · Not synced to Plex").font(.subheadline)
                        }.padding(.vertical, 8)
                        if model.deviceCollection.isLoading || model.isLoadingDeviceLibrary { ProgressView("Opening device playlists…") }
                        if model.deviceCollection.isWorking { ProgressView("Saving a device playlist change…") }
                        Button("Import JSON backup", systemImage: "square.and.arrow.down") {
                            guard context.isCurrent(in: model) else { return }
                            importRequest = .init(context: context)
                        }
                            .disabled(!context.isCurrent(in: model) || !model.deviceCollection.canEdit)
                        if let error = model.deviceCollection.error {
                            DevicePlaylistFailure(message: error) { refresh(context) }
                        }
                    }
                    Section {
                        ForEach(model.deviceCollection.playlists.filter { query.isEmpty || $0.title.localizedStandardContains(query) }) { playlist in
                            NavigationLink {
                                DevicePlaylistDetailView(model: model, playlistID: playlist.id)
                            } label: {
                                DevicePlaylistSummary(model: model, playlist: playlist)
                            }
                        }
                        if model.deviceCollection.playlists.isEmpty && !model.deviceCollection.isLoading {
                            ContentUnavailableView("Make room for your favorites", systemImage: "music.note.list",
                                                   description: Text("Create a device playlist, then add music from your library or queue."))
                            Button("New playlist", systemImage: "plus") {
                                nameRequest = .init(context: context, mode: .create)
                            }.buttonStyle(.glassProminent).disabled(!context.isCurrent(in: model) || !model.deviceCollection.canEdit)
                        } else if !query.isEmpty && !model.deviceCollection.playlists.contains(where: { $0.title.localizedStandardContains(query) }) {
                            ContentUnavailableView.search(text: query)
                        }
                    } header: { Text("Device playlists") }
                    if let id = model.deviceCollection.lastEditedPlaylistID,
                       model.deviceCollection.undoablePlaylistIDs.contains(id) {
                        Section {
                            Button("Undo last playlist change", systemImage: "arrow.uturn.backward") {
                                Task {
                                    guard context.isCurrent(in: model) else { return }
                                    _ = await model.deviceCollection.undo(id, expectedSessionID: context.sessionID)
                                }
                            }.disabled(!model.deviceCollection.canEdit)
                        }
                    }
                    if !undoDestinations.isEmpty {
                        Section {
                            DisclosureGroup("Saved playlist recovery") {
                                ForEach(undoDestinations) { destination in
                                    Button {
                                        Task {
                                            guard context.isCurrent(in: model), !Task.isCancelled else { return }
                                            _ = await model.deviceCollection.undo(destination.id, expectedSessionID: context.sessionID)
                                        }
                                    } label: {
                                        if destination.deleted { Label("Restore \(destination.title)", systemImage: "arrow.uturn.backward") }
                                        else { Label("Undo latest change to \(destination.title)", systemImage: "arrow.uturn.backward") }
                                    }.disabled(!context.isCurrent(in: model) || !model.deviceCollection.canEdit)
                                }
                            }
                        } footer: { Text("Undo changes playlist metadata only. Original music and the playback queue stay unchanged.") }
                    }
                }
                .listStyle(.insetGrouped).scrollContentBackground(.hidden)
                .searchable(text: $query, prompt: "Search device playlists")
                .refreshable {
                    guard context.isCurrent(in: model) else { return }
                    await model.deviceCollection.refresh(records: model.localMusicRecords)
                }
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("New playlist", systemImage: "plus") { nameRequest = .init(context: context, mode: .create) }
                            .disabled(!context.isCurrent(in: model) || !model.deviceCollection.canEdit)
                            .accessibilityIdentifier("device.playlists.create")
                    }
                }
            } else {
                DevicePlaylistLibraryRecovery(model: model)
            }
        }
        .navigationTitle("Playlists")
        .background { PrismBackground() }
        .sheet(item: $nameRequest) { request in DevicePlaylistNameSheet(model: model, request: request).id(request.id) }
        .sheet(item: $importRequest) { request in DevicePlaylistBackupImportView(model: model, context: request.context).id(request.id) }
        .onChange(of: model.libraryPresentationID) { _, _ in nameRequest = nil; importRequest = nil; query = "" }
        .onChange(of: model.deviceCollection.librarySessionID) { _, _ in nameRequest = nil; importRequest = nil; query = "" }
    }

    private func refresh(_ context: DevicePlaylistViewContext) {
        Task {
            guard context.isCurrent(in: model) else { return }
            await model.deviceCollection.refresh(records: model.localMusicRecords)
        }
    }
    private var undoDestinations: [DevicePlaylistUndoDestination] {
        var seen = Set<DevicePlaylistID>()
        return model.deviceCollection.journal.reversed().compactMap { operation in
            guard seen.insert(operation.playlistID).inserted,
                  model.deviceCollection.undoablePlaylistIDs.contains(operation.playlistID) else { return nil }
            let playlist = model.deviceCollection.playlist(operation.playlistID)
            let title = playlist?.title ?? operation.base?.title ?? operation.createdPlaylist?.title ?? String(localized: "Device playlist")
            return .init(id: operation.playlistID, title: title, deleted: playlist == nil)
        }
    }
}

struct DevicePlaylistDetailView: View {
    private var labels = SongLabelSettings()
    let model: AppModel
    let playlistID: DevicePlaylistID
    private let context: DevicePlaylistViewContext?
    @State private var snapshot: DevicePlaylistSnapshot?
    @State private var isReading = true
    @State private var nameRequest: DevicePlaylistNameRequest?
    @State private var selection: Set<UUID> = []
    @State private var editMode = EditMode.inactive
    @State private var removal: DevicePlaylistOccurrenceRequest?
    @State private var deletion: DevicePlaylistDeleteRequest?
    @State private var showsTrackPicker = false
    @State private var pendingAddition: DevicePlaylistAdditionRequest?
    @State private var addition: DevicePlaylistAdditionRequest?
    @State private var backup: DevicePlaylistBackupDocument?
    @State private var exportsBackup = false
    @State private var exportID: UUID?
    @State private var exportingDocumentID: UUID?
    @State private var actionError: String?
    @State private var readID: UUID?
    @State private var mutationID: UUID?

    init(model: AppModel, playlistID: DevicePlaylistID) {
        self.model = model; self.playlistID = playlistID
        context = DevicePlaylistViewContext(model: model)
    }

    var body: some View {
        let openingExportID = exportingDocumentID
        Group {
            if let context, context.hasSameLifetime(in: model), playlistID.libraryID == context.libraryID {
                List(selection: $selection) {
                    if let snapshot, snapshot.playlist.id == playlistID {
                        Section {
                            DevicePlaylistSummary(model: model, playlist: snapshot.playlist)
                            Button(playableEntries.count == snapshot.entries.count ? "Play playlist" : "Play available tracks", systemImage: "play.fill") {
                                let entries = playableEntries
                                guard context.isCurrent(in: model) else { return }
                                model.requestPlayback(entries.map { $0.record.track }, expectedContextID: context.presentationID)
                            }.buttonStyle(.glassProminent).disabled(playableEntries.isEmpty)
                            if playableEntries.count != snapshot.entries.count {
                                Text("Unavailable originals stay in this playlist. Playback includes only the available occurrences, in order.")
                                    .font(.footnote).fixedSize(horizontal: false, vertical: true)
                            }
                            Button("Add music", systemImage: "plus") { showsTrackPicker = true }
                                .buttonStyle(.glass).disabled(!context.isCurrent(in: model) || !model.deviceCollection.canEdit || mutationID != nil)
                        }
                        Section {
                            ForEach(snapshot.entries.enumerated(), id: \.element.id) { offset, entry in
                                let track = entry.record.track
                                let credit = SongCredit(track, untitled: String(localized: "Untitled song"))
                                let playable = model.canPlay(track)
                                let facts = labels.line(for: track, inspected: entry.record.sourceFormat)
                                let unavailable = entry.record.availability == .removed ? Text("Original removed") : Text("Original unavailable")
                                HStack(spacing: 12) {
                                    CoverArt(model: model, track: track, pixels: 160)
                                        .frame(width: 48, height: 48).accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 4) {
                                        DevicePlaylistCaption(credit: credit)
                                        if playable { facts }
                                        else { unavailable.font(.caption) }
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                    .accessibilityElement(children: .combine)
                                    .accessibilityLabel("Track \(offset + 1) of \(snapshot.entries.count), \(credit.spokenName)")
                                    .accessibilityValue(playable ? Text(verbatim: facts.spoken) : unavailable)
                                    if !editMode.isEditing && playable {
                                        Button { play(entry.id, context: context) } label: {
                                            Label("Play", systemImage: "play.fill")
                                                .labelStyle(.iconOnly)
                                                .frame(minWidth: 44, minHeight: 44)
                                                .contentShape(.rect)
                                        }
                                        .buttonStyle(.borderless)
                                        .accessibilityLabel("Play track \(offset + 1), \(credit.spokenName)")
                                    }
                                }
                                .tag(entry.id)
                                .moveDisabled(!model.deviceCollection.canEdit || mutationID != nil)
                                .deleteDisabled(!model.deviceCollection.canEdit || mutationID != nil)
                                .accessibilityElement(children: .contain)
                                .accessibilityIdentifier("device.playlist.occurrence.\(entry.id.uuidString)")
                            }
                            .onMove { offsets, destination in
                                guard model.deviceCollection.canEdit,
                                      let plan = DevicePlaylistEditOrdering.anchor(entries: snapshot.playlist.entries, offsets: offsets, destination: destination) else { return }
                                move(plan.ids, in: snapshot.playlist, after: plan.after, context: context)
                            }
                            .onDelete { offsets in
                                guard model.deviceCollection.canEdit, !offsets.isEmpty, offsets.allSatisfy(snapshot.entries.indices.contains) else { return }
                                removal = .init(context: context, playlist: snapshot.playlist, occurrences: Set(offsets.map { snapshot.entries[$0].id }))
                            }
                            if snapshot.entries.isEmpty {
                                ContentUnavailableView("Your playlist is ready for music", systemImage: "music.note.list",
                                                       description: Text("Add tracks from Library or save your queue here."))
                            }
                        }
                    } else if isReading || model.deviceCollection.isLoading || model.deviceCollection.isWorking {
                        ProgressView("Opening this playlist…")
                    } else {
                        ContentUnavailableView("Playlist unavailable", systemImage: "music.note.list",
                                               description: Text("Return to device playlists to recover a deleted playlist with Undo."))
                    }
                    if let error = model.deviceCollection.error {
                        DevicePlaylistFailure(message: error, actionTitle: "Reload playlist") { reload(context) }
                            .disabled(!canReload(context))
                    }
                    if let actionError { Text(actionError).fixedSize(horizontal: false, vertical: true) }
                    if model.deviceCollection.isWorking || mutationID != nil { ProgressView("Saving playlist change…") }
                }
                .listStyle(.insetGrouped).scrollContentBackground(.hidden)
                .environment(\.editMode, $editMode)
                .safeAreaInset(edge: .bottom) {
                    if let playlist = snapshot?.playlist, playlist.id == playlistID, !selection.isEmpty {
                        let selected = selection
                        DevicePlaylistSelectionBar(count: selected.count, enabled: model.deviceCollection.canEdit && mutationID == nil,
                            moveToStart: { move(selected, in: playlist, after: nil, context: context) },
                            moveToEnd: {
                                let end = DevicePlaylistEditOrdering.endAnchor(entries: playlist.entries, selected: selected)
                                move(selected, in: playlist, after: end, context: context)
                            },
                            remove: { removal = .init(context: context, playlist: playlist, occurrences: selected) })
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        if let playlist = model.deviceCollection.playlist(playlistID) {
                            Menu {
                                Button(editMode.isEditing ? "Finish selecting" : "Select and reorder", systemImage: "checkmark.circle") {
                                    editMode = editMode.isEditing ? .inactive : .active; selection = []
                                }
                                if editMode.isEditing {
                                    Button("Select all") { selection = Set(snapshot?.entries.map(\.id) ?? []) }
                                    Button("Deselect all") { selection = [] }
                                }
                                Button("Rename", systemImage: "pencil") { nameRequest = .init(context: context, mode: .rename(playlist)) }
                                Button("Undo last change", systemImage: "arrow.uturn.backward") { undo(context) }
                                    .disabled(!model.deviceCollection.undoablePlaylistIDs.contains(playlistID))
                                Button("Export JSON backup", systemImage: "square.and.arrow.up") { export(context) }
                                    .disabled(exportID != nil)
                                Button("Delete device playlist", systemImage: "trash", role: .destructive) {
                                    deletion = .init(context: context, playlistID: playlistID)
                                }
                            } label: { Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44) }
                            .disabled(!context.isCurrent(in: model) || !model.deviceCollection.canEdit || mutationID != nil)
                            .accessibilityLabel("Device playlist actions")
                        }
                    }
                }
                .task(id: DevicePlaylistReadKey(session: context.sessionID, playlist: model.deviceCollection.playlist(playlistID),
                                               records: model.localMusicRecords, working: model.deviceCollection.isWorking,
                                               loading: model.deviceCollection.isLoading, canUseLibrary: model.canUseSelectedLibrary)) {
                    await read(context)
                }
            } else { DevicePlaylistLibraryRecovery(model: model) }
        }
        .navigationTitle(model.deviceCollection.playlist(playlistID)?.title ?? "Device playlist")
        .navigationBarTitleDisplayMode(.inline)
        .background { PrismBackground() }
        .sheet(item: $nameRequest) { request in DevicePlaylistNameSheet(model: model, request: request).id(request.id) }
        .sheet(isPresented: $showsTrackPicker, onDismiss: {
            guard let context, context.isCurrent(in: model) else { pendingAddition = nil; return }
            addition = pendingAddition; pendingAddition = nil
        }) {
            if let context {
                DevicePlaylistTrackPicker(model: model, context: context) { pendingAddition = $0 }
            }
        }
        .sheet(item: $addition) { request in
            AddTracksToDevicePlaylistView(model: model, request: request, destination: playlistID).id(request.id)
        }
        .fileExporter(isPresented: $exportsBackup, document: backup, contentType: .json, defaultFilename: "RevAMPed Device Playlist") { result in
            guard let context, context.hasSameLifetime(in: model), let openingExportID,
                  exportingDocumentID == openingExportID else { return }
            if case .failure = result { actionError = String(localized: "The backup could not be exported. Your playlist is still saved on this device.") }
            backup = nil; exportingDocumentID = nil
        }
        .confirmationDialog("Remove selected occurrences?", item: $removal, titleVisibility: .visible) { request in
            Button("Remove from playlist", role: .destructive) {
                guard request.playlist.id == playlistID else { return }
                mutate(request.context) {
                    await model.deviceCollection.remove(request.occurrences, from: request.playlist, expectedSessionID: request.context.sessionID)
                }
            }
        } message: { request in
            Text("This removes \(request.occurrences.count) selected occurrences from this playlist. Original music files stay on this device. You can undo the change.")
        }
        .confirmationDialog("Delete this device playlist?", item: $deletion, titleVisibility: .visible) { request in
            Button("Delete playlist", role: .destructive) {
                mutate(request.context) {
                    await model.deviceCollection.delete(request.playlistID, expectedSessionID: request.context.sessionID)
                }
            }
        } message: { _ in
            Text("Only playlist metadata is deleted. Original music stays on this device. Return to device playlists to undo the change.")
        }
        .onChange(of: model.deviceCollection.playlists) { _, _ in
            selection.formIntersection(model.deviceCollection.playlist(playlistID)?.entries.map(\.id) ?? [])
        }
        .onChange(of: model.libraryPresentationID) { _, _ in retire() }
        .onChange(of: model.deviceCollection.librarySessionID) { _, _ in retire() }
    }

    private var playableEntries: [DevicePlaylistResolvedEntry] {
        snapshot?.entries.filter { model.canPlay($0.record.track) } ?? []
    }
    private func play(_ occurrenceID: UUID, context: DevicePlaylistViewContext) {
        let entries = playableEntries
        guard let index = entries.firstIndex(where: { $0.id == occurrenceID }) else { return }
        guard context.isCurrent(in: model) else { return }
        model.requestPlayback(entries.map { $0.record.track }, startingAtIndex: index,
                              expectedContextID: context.presentationID)
    }
    private func canReload(_ context: DevicePlaylistViewContext) -> Bool {
        context.isCurrent(in: model) && mutationID == nil && !isReading
            && !model.deviceCollection.isWorking && !model.deviceCollection.isLoading
    }
    private func reload(_ context: DevicePlaylistViewContext) {
        Task {
            guard !Task.isCancelled, canReload(context), model.deviceCollection.error != nil else { return }
            // Refresh owns the shared error. A snapshot alone keeps the conflict visible.
            await model.deviceCollection.refresh(records: model.localMusicRecords)
            guard !Task.isCancelled, context.isCurrent(in: model), model.deviceCollection.error == nil else { return }
            await read(context)
        }
    }
    private func read(_ context: DevicePlaylistViewContext) async {
        guard context.isCurrent(in: model), !model.deviceCollection.isWorking, !model.deviceCollection.isLoading else { return }
        let requestID = UUID(); readID = requestID; isReading = true
        defer { if readID == requestID, context.hasSameLifetime(in: model) { isReading = false } }
        let value = await model.deviceCollection.snapshot(playlistID, expectedSessionID: context.sessionID)
        guard !Task.isCancelled, context.isCurrent(in: model), readID == requestID else { return }
        snapshot = value; isReading = false
    }
    private func move(_ ids: Set<UUID>, in playlist: DevicePlaylist, after anchor: UUID?, context: DevicePlaylistViewContext) {
        mutate(context) { await model.deviceCollection.move(ids, in: playlist, after: anchor, expectedSessionID: context.sessionID) }
    }
    private func undo(_ context: DevicePlaylistViewContext) {
        mutate(context) { await model.deviceCollection.undo(playlistID, expectedSessionID: context.sessionID) }
    }
    private func mutate(_ context: DevicePlaylistViewContext, action: @escaping @MainActor () async -> Bool) {
        guard context.isCurrent(in: model), model.deviceCollection.canEdit, mutationID == nil else { return }
        let id = UUID(); mutationID = id; actionError = nil
        Task {
            defer { if context.hasSameLifetime(in: model), mutationID == id { mutationID = nil } }
            guard context.isCurrent(in: model), !Task.isCancelled, mutationID == id else { return }
            let success = await action()
            guard context.isCurrent(in: model), !Task.isCancelled, mutationID == id else { return }
            if success { selection = []; actionError = nil; await read(context) }
            else if model.deviceCollection.error == nil {
                actionError = String(localized: "The change could not be saved. Your playlist and selection remain available. Try again.")
            }
        }
    }
    private func export(_ context: DevicePlaylistViewContext) {
        guard context.isCurrent(in: model), exportID == nil else { return }
        let id = UUID(); exportID = id; actionError = nil
        Task {
            guard context.isCurrent(in: model), !Task.isCancelled else { return }
            let data = await model.deviceCollection.export(playlistID, expectedSessionID: context.sessionID)
            guard context.isCurrent(in: model), !Task.isCancelled, exportID == id else { return }
            exportID = nil
            if let data { backup = .init(data: data); exportingDocumentID = id; exportsBackup = true }
            else { actionError = model.deviceCollection.error ?? String(localized: "The backup could not be prepared. Your playlist is unchanged. Try again.") }
        }
    }
    private func retire() {
        readID = nil; exportID = nil; mutationID = nil; snapshot = nil; isReading = false; selection = []; editMode = .inactive
        nameRequest = nil; removal = nil; deletion = nil; showsTrackPicker = false; pendingAddition = nil; addition = nil
        exportsBackup = false; backup = nil; exportingDocumentID = nil; actionError = nil
    }
}

/// Captured by the initiating action; projected MediaID spelling never admits a recording.
struct DevicePlaylistAdditionRequest: Identifiable, Sendable {
    let id = UUID()
    let libraryID: DeviceLibraryID
    let librarySessionID: UUID
    let libraryPresentationID: UUID
    let records: [LocalMusicRecord]
    let tracks: [Track]
    let preview: [QueueEntry]

    @MainActor init?(model: AppModel, tracks: [Track]) {
        guard let context = DevicePlaylistViewContext(model: model), context.isCurrent(in: model),
              !tracks.isEmpty, tracks.count <= DevicePlaylist.maximumEntries else { return nil }
        var records: [LocalMusicRecord] = []
        for track in tracks {
            guard let record = model.localRecord(for: track), record.id.libraryID == context.libraryID,
                  record.availability != .removed else { return nil }
            records.append(record)
        }
        libraryID = context.libraryID; librarySessionID = context.sessionID; libraryPresentationID = context.presentationID
        self.records = records; self.tracks = records.map(\.track)
        preview = records.map { QueueEntry(track: $0.track) }
    }

    fileprivate var context: DevicePlaylistViewContext {
        .init(libraryID: libraryID, sessionID: librarySessionID, presentationID: libraryPresentationID)
    }
}

struct AddTracksToDevicePlaylistView: View {
    let model: AppModel
    let request: DevicePlaylistAdditionRequest
    private let destination: DevicePlaylistID?
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var title = ""
    @State private var createsPlaylist = false
    @State private var submitting = false
    @State private var overlap: DevicePlaylistAdditionOverlap?
    @State private var attempt: DevicePlaylistAdditionAttempt?
    @State private var error: String?
    @State private var receipt: DevicePlaylistAdditionReceipt?
    @State private var saveTask: Task<Void, Never>?

    init(model: AppModel, request: DevicePlaylistAdditionRequest) {
        self.model = model; self.request = request; destination = nil
    }
    fileprivate init(model: AppModel, request: DevicePlaylistAdditionRequest, destination: DevicePlaylistID) {
        self.model = model; self.request = request; self.destination = destination
    }

    var body: some View {
        NavigationStack {
            List {
                if !request.context.hasSameLifetime(in: model) {
                    ContentUnavailableView("Choose music from your current library", systemImage: "music.note.house")
                } else if let receipt {
                    Section {
                        Label("Saved on this device", systemImage: "checkmark.circle.fill").font(.title2.bold())
                        Text(receipt.title).font(.headline)
                        Text("\(receipt.added) added · \(receipt.skipped) skipped")
                        Text("Not synced to Plex").font(.footnote)
                    }
                } else {
                    Section {
                        Text(request.tracks.count == 1 ? "Add this track" : "Add these tracks").font(.title2.bold())
                        DisclosureGroup("Review \(request.tracks.count) tracks in order") {
                            ForEach(request.preview.enumerated(), id: \.element.id) { offset, entry in
                                DevicePlaylistOrderedSong(track: entry.track, position: offset + 1,
                                                          total: request.preview.count, playable: model.canPlay(entry.track))
                                    .accessibilityIdentifier("device.playlist.review.song")
                            }
                        }
                        Text("On this device · Not synced to Plex. Repeated tracks stay separate.").font(.footnote)
                    }
                    if submitting || model.deviceCollection.isWorking { ProgressView("Saving device playlist…") }
                    if model.deviceCollection.isLoading || model.isLoadingDeviceLibrary { ProgressView("Opening device playlists…") }
                    if let message = error ?? model.deviceCollection.error {
                        DevicePlaylistFailure(message: message) {
                            if let attempt { submit(attempt) }
                            else {
                                Task {
                                    guard request.context.isCurrent(in: model), !Task.isCancelled else { return }
                                    await model.deviceCollection.refresh(records: model.localMusicRecords)
                                }
                            }
                        }
                    }
                    if let destination {
                        Section {
                            if let playlist = model.deviceCollection.playlist(destination) {
                                DevicePlaylistSummary(model: model, playlist: playlist)
                                Button("Add music to this playlist", systemImage: "text.badge.plus") { submit(.existing(destination, policy: nil)) }
                                    .buttonStyle(.glassProminent).disabled(!canSubmit)
                            } else { Text("This destination is no longer available. Your draft has not been saved.") }
                        }
                    } else {
                    Section {
                        if createsPlaylist {
                            TextField("Playlist name", text: $title).submitLabel(.done)
                                .onSubmit { if validTitle { submit(.create) } }
                                .disabled(!canSubmit)
                            if !title.isEmpty && !validTitle { Text("Use 1–200 characters without control characters.").font(.footnote) }
                            Button("Create playlist and add music", systemImage: "plus") { submit(.create) }
                                .buttonStyle(.glassProminent).disabled(!canSubmit || !validTitle)
                            Button("Choose an existing playlist") { createsPlaylist = false }.disabled(submitting)
                        } else {
                            Button("New playlist", systemImage: "plus") { createsPlaylist = true }.disabled(!canSubmit)
                        }
                    }
                    Section {
                        ForEach(model.deviceCollection.playlists.filter { query.isEmpty || $0.title.localizedStandardContains(query) }) { destination in
                            Button {
                                submit(.existing(destination.id, policy: nil))
                            } label: { DevicePlaylistSummary(model: model, playlist: destination) }
                            .disabled(!canSubmit)
                            .accessibilityLabel("Add to \(destination.title)")
                        }
                        if model.deviceCollection.playlists.isEmpty && !model.deviceCollection.isLoading {
                            Text("Create your first device playlist above.")
                        } else if !query.isEmpty && !model.deviceCollection.playlists.contains(where: { $0.title.localizedStandardContains(query) }) {
                            ContentUnavailableView.search(text: query)
                        }
                    } header: { Text("Your device playlists") }
                    }
                }
            }
            .listStyle(.insetGrouped).scrollContentBackground(.hidden)
            .modifier(DevicePlaylistDestinationSearch(query: $query,
                enabled: destination == nil && receipt == nil && request.context.hasSameLifetime(in: model)))
            .background { PrismBackground() }
            .navigationTitle("Add to playlist").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(receipt == nil ? "Cancel" : "Done") { dismiss() }.disabled(submitting)
                }
            }
        }
        .tint(Prism.orchid)
        .interactiveDismissDisabled(submitting)
        .confirmationDialog("Some recordings are already here", item: $overlap, titleVisibility: .visible) { value in
            Button("Add again") { submit(.existing(value.id, policy: .addAgain)) }
            Button("Skip existing") { submit(.existing(value.id, policy: .skipExisting)) }
            Button("Cancel", role: .cancel) {}
        } message: { value in
            Text("\(value.count) incoming occurrences are already in “\(value.title)”. Add every occurrence again, or skip recordings already in this playlist. Repeats of new recordings stay separate.")
        }
        .onChange(of: model.libraryPresentationID, initial: true) { _, _ in retireIfNeeded() }
        .onChange(of: model.deviceCollection.librarySessionID) { _, _ in retireIfNeeded() }
        .onDisappear { saveTask?.cancel() }
    }

    private var canSubmit: Bool { request.context.isCurrent(in: model) && model.deviceCollection.canEdit && !submitting }
    private var validTitle: Bool { (try? DevicePlaylist.normalizedTitle(title)) != nil }
    private func retireIfNeeded() {
        guard !request.context.hasSameLifetime(in: model) else { return }
        saveTask?.cancel(); overlap = nil; receipt = nil; error = nil; title = ""; attempt = nil
        dismiss()
    }
    private func submit(_ value: DevicePlaylistAdditionAttempt) {
        guard canSubmit else { return }
        submitting = true; error = nil
        saveTask = Task { @MainActor in
            defer { if request.context.hasSameLifetime(in: model) { submitting = false; saveTask = nil } }
            guard !Task.isCancelled, request.context.isCurrent(in: model) else { return }
            var current: [LocalMusicRecord] = []
            for original in request.records {
                guard let record = model.localRecord(for: original.track), record.id == original.id,
                      record.availability != .removed else {
                    error = String(localized: "Some selected recordings are no longer in this device library. Your playlist is unchanged.")
                    return
                }
                current.append(record)
            }
            attempt = value
            switch value {
            case .create:
                guard validTitle else { return }
                let created = await model.deviceCollection.create(title: title, tracks: current.map(\.track), expectedSessionID: request.librarySessionID)
                guard !Task.isCancelled, request.context.isCurrent(in: model) else { return }
                if let created { receipt = .init(title: created.title, added: current.count, skipped: 0) }
                else { error = model.deviceCollection.error ?? String(localized: "The playlist could not be saved. Your draft is still here. Try again.") }
            case .existing(let id, let policy):
                guard let destination = model.deviceCollection.playlist(id), id.libraryID == request.libraryID else {
                    error = String(localized: "This device playlist is no longer available. Choose another destination."); return
                }
                let existing = Set(destination.entries.map(\.recordingID))
                let count = current.count { existing.contains($0.id) }
                if policy == nil && count > 0 { overlap = .init(id: id, title: destination.title, count: count); return }
                let additions = (policy ?? .addAgain).filter(current, existing: existing)
                if additions.isEmpty { receipt = .init(title: destination.title, added: 0, skipped: current.count); return }
                let added = await model.deviceCollection.append(additions.map(\.track), to: id, expectedSessionID: request.librarySessionID)
                guard !Task.isCancelled, request.context.isCurrent(in: model) else { return }
                if added { receipt = .init(title: destination.title, added: additions.count, skipped: current.count - additions.count) }
                else { error = model.deviceCollection.error ?? String(localized: "The tracks could not be added. Your draft is still here. Try again.") }
            }
        }
    }
}

private struct DevicePlaylistDestinationSearch: ViewModifier {
    @Binding var query: String
    let enabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.searchable(text: $query, prompt: "Search device playlists") }
        else { content }
    }
}

// BEGIN DEVICE PLAYLIST PURE HELPERS
enum DevicePlaylistAdditionPolicy: Sendable {
    case addAgain, skipExisting
    func filter(_ records: [LocalMusicRecord], existing: Set<LocalMusicID>) -> [LocalMusicRecord] {
        switch self {
        case .addAgain: records
        case .skipExisting: records.filter { !existing.contains($0.id) }
        }
    }
}

enum DevicePlaylistEditOrdering {
    static func anchor(entries: [DevicePlaylistEntry], offsets: IndexSet, destination: Int) -> (ids: Set<UUID>, after: UUID?)? {
        guard !offsets.isEmpty, offsets.allSatisfy(entries.indices.contains), (0...entries.count).contains(destination) else { return nil }
        let ids = Set(offsets.map { entries[$0].id })
        let remaining = entries.filter { !ids.contains($0.id) }
        let insertion = destination - offsets.count { $0 < destination }
        guard (0...remaining.count).contains(insertion) else { return nil }
        return (ids, insertion == 0 ? nil : remaining[insertion - 1].id)
    }
    static func endAnchor(entries: [DevicePlaylistEntry], selected: Set<UUID>) -> UUID? {
        entries.last { !selected.contains($0.id) }?.id
    }
}
// END DEVICE PLAYLIST PURE HELPERS

private struct DevicePlaylistViewContext: Hashable, Sendable {
    let libraryID: DeviceLibraryID
    let sessionID: UUID
    let presentationID: UUID
    @MainActor init?(model: AppModel) {
        guard let library = model.deviceLibraryID, model.deviceCollection.libraryID == library else { return nil }
        libraryID = library; sessionID = model.deviceCollection.librarySessionID; presentationID = model.libraryPresentationID
    }
    init(libraryID: DeviceLibraryID, sessionID: UUID, presentationID: UUID) {
        self.libraryID = libraryID; self.sessionID = sessionID; self.presentationID = presentationID
    }
    @MainActor func hasSameLifetime(in model: AppModel) -> Bool {
        model.deviceLibraryID == libraryID && model.deviceCollection.libraryID == libraryID
            && model.deviceCollection.librarySessionID == sessionID && model.libraryPresentationID == presentationID
    }
    @MainActor func isCurrent(in model: AppModel) -> Bool { hasSameLifetime(in: model) && model.canUseSelectedLibrary }
}

private struct DevicePlaylistReadKey: Hashable {
    let session: UUID
    let playlist: DevicePlaylist?
    let records: [LocalMusicRecord]
    let working: Bool
    let loading: Bool
    let canUseLibrary: Bool
}
private enum DevicePlaylistAdditionAttempt { case create, existing(DevicePlaylistID, policy: DevicePlaylistAdditionPolicy?) }
private struct DevicePlaylistAdditionOverlap { let id: DevicePlaylistID; let title: String; let count: Int }
private struct DevicePlaylistAdditionReceipt { let title: String; let added: Int; let skipped: Int }
private struct DevicePlaylistNameRequest: Identifiable {
    enum Mode { case create, rename(DevicePlaylist) }
    let id = UUID()
    let context: DevicePlaylistViewContext
    let mode: Mode
}

private struct DevicePlaylistOccurrenceRequest {
    let context: DevicePlaylistViewContext
    let playlist: DevicePlaylist
    let occurrences: Set<UUID>
}
private struct DevicePlaylistDeleteRequest {
    let context: DevicePlaylistViewContext
    let playlistID: DevicePlaylistID
}
private struct DevicePlaylistBackupImportRequest: Identifiable {
    let id = UUID()
    let context: DevicePlaylistViewContext
}
private struct DevicePlaylistUndoDestination: Identifiable {
    let id: DevicePlaylistID
    let title: String
    let deleted: Bool
}

private struct DevicePlaylistSelectionBar: View {
    let count: Int
    let enabled: Bool
    let moveToStart: () -> Void
    let moveToEnd: () -> Void
    let remove: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 10) {
            Text("\(count) selected").font(.subheadline.weight(.semibold))
            let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 16))
            layout {
                Menu("Move", systemImage: "arrow.up.arrow.down") {
                    Button("To start", action: moveToStart)
                    Button("To end", action: moveToEnd)
                }.buttonStyle(.glass)
                Button("Remove", systemImage: "minus.circle", role: .destructive, action: remove).buttonStyle(.glass)
            }.disabled(!enabled)
        }
        .frame(maxWidth: .infinity).padding(12).background(.bar)
    }
}

/// Display text never participates in occurrence matching or edit admission.
private struct DevicePlaylistCaption: View {
    let credit: SongCredit
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: credit.title).font(.body.weight(.medium)).foregroundStyle(.primary)
            if let detail = credit.detail {
                Text(verbatim: detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Draft and final review share the same order and artist treatment.
private struct DevicePlaylistOrderedSong: View {
    let track: Track
    let position: Int
    let total: Int
    let playable: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let credit = SongCredit(track, untitled: String(localized: "Untitled song"))
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        layout {
            Text(position.formatted()).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                DevicePlaylistCaption(credit: credit)
                if !playable {
                    Text("Original unavailable · Keep as a playlist reference")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Track \(position) of \(total), \(credit.spokenName)")
        .accessibilityValue(playable ? Text("") : Text("Original unavailable · Keep as a playlist reference"))
    }
}

private struct DevicePlaylistTrackPicker: View {
    let model: AppModel
    let context: DevicePlaylistViewContext
    let choose: (DevicePlaylistAdditionRequest) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var draft: [QueueEntry] = []
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if context.hasSameLifetime(in: model) {
                if !draft.isEmpty {
                    Section {
                        ForEach(draft.enumerated(), id: \.element.id) { offset, entry in
                            DevicePlaylistOrderedSong(track: entry.track, position: offset + 1,
                                                      total: draft.count, playable: model.canPlay(entry.track))
                                .accessibilityIdentifier("device.playlist.draft.song")
                        }
                        .onDelete { draft.remove(atOffsets: $0) }
                        .onMove { draft.move(fromOffsets: $0, toOffset: $1) }
                    } header: { Text("Your ordered draft · \(draft.count) occurrences") }
                    footer: { Text("Each tap adds another occurrence. Reorder or remove draft rows before reviewing the addition.") }
                }
                if let error { Text(error).fixedSize(horizontal: false, vertical: true) }
                Section {
                    ForEach(model.localMusicRecords.filter { $0.id.libraryID == context.libraryID && $0.availability != .removed
                        && (query.isEmpty || $0.track.title.localizedStandardContains(query) || $0.track.artist.localizedStandardContains(query) || $0.track.album.localizedStandardContains(query)) }) { record in
                        let track = record.track
                        let playable = model.canPlay(track)
                        let credit = SongCredit(track, untitled: String(localized: "Untitled song"))
                        Button {
                            guard context.isCurrent(in: model), draft.count < DevicePlaylist.maximumEntries,
                                  let current = model.localRecord(for: record.track), current.id == record.id,
                                  current.availability != .removed else { return }
                            draft.append(.init(track: current.track))
                        } label: {
                            HStack(spacing: 12) {
                                CoverArt(model: model, track: track, pixels: 160)
                                    .frame(width: 44, height: 44).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    DevicePlaylistCaption(credit: credit)
                                    if !playable { Text("Original unavailable · Keep as a playlist reference").font(.caption) }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "plus.circle").foregroundStyle(Prism.orchid)
                            }
                        }
                        .disabled(!context.isCurrent(in: model) || draft.count >= DevicePlaylist.maximumEntries)
                        .accessibilityLabel("Add another occurrence of \(credit.spokenName)")
                        .accessibilityValue(playable ? Text("") : Text("Original unavailable · Keep as a playlist reference"))
                    }
                    if model.localMusicRecords.isEmpty {
                        ContentUnavailableView("Add your originals first", systemImage: "music.note",
                                               description: Text("Use Add Music in Library to import original music files."))
                    }
                } header: { Text("Music in this device library") }
                } else { ContentUnavailableView("Choose music from your current device library", systemImage: "music.note.house") }
            }
            .listStyle(.insetGrouped).scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(.active))
            .searchable(text: $query, prompt: "Search device music")
            .background { PrismBackground() }
            .navigationTitle("Choose music").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Review addition") {
                        guard context.isCurrent(in: model), let request = DevicePlaylistAdditionRequest(model: model, tracks: draft.map(\.track)) else {
                            error = String(localized: "Some selected recordings are no longer available to add. Your draft is still here."); return
                        }
                        choose(request); dismiss()
                    }.disabled(draft.isEmpty || !context.isCurrent(in: model))
                }
            }
        }
        .onChange(of: model.libraryPresentationID) { _, _ in retireIfNeeded() }
        .onChange(of: model.deviceCollection.librarySessionID) { _, _ in retireIfNeeded() }
    }
    private func retireIfNeeded() { if !context.hasSameLifetime(in: model) { draft = []; error = nil; dismiss() } }
}

private struct DevicePlaylistBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw DevicePlaylistAcquisitionError.unavailable }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

private struct DevicePlaylistBackupImportView: View {
    let model: AppModel
    private let context: DevicePlaylistViewContext?
    @Environment(\.dismiss) private var dismiss
    @State private var showsImporter = false
    @State private var fileRequest: UUID?
    @State private var previewRequest: UUID?
    @State private var originalData: Data?
    @State private var preview: DevicePlaylistImportPreview?
    @State private var title = ""
    @State private var error: String?
    @State private var isReading = false
    @State private var isSubmitting = false
    @State private var receipt: DevicePlaylist?
    @State private var readTask: Task<Void, Never>?
    @State private var retryFileAcquisition = false

    init(model: AppModel, context: DevicePlaylistViewContext) { self.model = model; self.context = context }

    var body: some View {
        let openingFileRequest = fileRequest
        NavigationStack {
            List {
                if context?.hasSameLifetime(in: model) == true {
                Section {
                    Text("Restore a device playlist").font(.title2.bold()).fontDesign(.rounded)
                    Text("This JSON backup refers to originals in the same device library. It contains no music files and is not synced to Plex.")
                        .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    Button(originalData == nil ? "Choose JSON backup" : "Choose another backup", systemImage: "doc") {
                        chooseFile()
                    }.buttonStyle(.glass).disabled(isSubmitting || context?.isCurrent(in: model) != true)
                }
                if isReading { ProgressView("Reading and matching backup…") }
                if isSubmitting { ProgressView("Restoring on this device…") }
                if let error {
                    DevicePlaylistFailure(message: error) {
                        if retryFileAcquisition || originalData == nil { chooseFile() }
                        else { repreview() }
                    }
                }
                if let receipt {
                    Section {
                        Label("Restored on this device", systemImage: "checkmark.circle.fill").font(.title2.bold())
                        Text(receipt.title).font(.headline)
                        Text("\(receipt.entries.count) occurrences restored in their original order")
                    }
                } else if let preview {
                    Section {
                        TextField("Restored playlist name", text: $title).disabled(isSubmitting)
                        Text("\(preview.matchedCount) matched · \(preview.unresolvedCount) unresolved")
                        if preview.unresolvedCount > 0 {
                            Text("Every recording must match before this backup can be restored. Original music and existing playlists remain unchanged.")
                                .font(.footnote).fixedSize(horizontal: false, vertical: true)
                        }
                        Button("Restore as a new playlist", systemImage: "square.and.arrow.down") { restore() }
                            .buttonStyle(.glassProminent)
                            .disabled(!canRestore)
                        Button("Refresh matches", systemImage: "arrow.clockwise") { repreview() }
                            .disabled(isReading || isSubmitting || model.deviceCollection.isWorking || context?.isCurrent(in: model) != true)
                    }
                    Section {
                        ForEach(preview.rows) { row in
                            VStack(alignment: .leading, spacing: 4) {
                                if let id = row.matchedRecordingID,
                                   let record = model.localMusicRecords.first(where: { $0.id == id }) {
                                    DevicePlaylistCaption(credit: SongCredit(record.track, untitled: String(localized: "Untitled song")))
                                } else { Text("Unresolved recording").font(.headline) }
                                if let reason = row.unresolvedReason { DevicePlaylistUnresolvedReason(reason: reason) }
                                else { Text("Recording matched").font(.caption) }
                            }.padding(.vertical, 4)
                        }
                        if preview.rows.isEmpty { Text("This backup restores an empty playlist.") }
                    } header: { Text("Authored occurrence order") }
                }
                } else { ContentUnavailableView("Choose a backup for your current device library", systemImage: "doc") }
            }
            .listStyle(.insetGrouped).scrollContentBackground(.hidden)
            .background { PrismBackground() }
            .navigationTitle("Import playlist backup").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(receipt == nil ? "Cancel" : "Done") { readTask?.cancel(); dismiss() }.disabled(isSubmitting)
                }
            }
        }
        .interactiveDismissDisabled(isSubmitting)
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.json], allowsMultipleSelection: false) { result in
            guard let context, context.isCurrent(in: model), let openingFileRequest, fileRequest == openingFileRequest else { return }
            fileRequest = nil
            switch result {
            case .success(let urls):
                guard urls.count == 1, let url = urls.first else {
                    retryFileAcquisition = true
                    error = String(localized: "Choose one device playlist JSON backup."); return
                }
                acquire(url, context: context)
            case .failure:
                retryFileAcquisition = true
                error = String(localized: "The backup couldn’t be opened. Choose it again when its Files provider is available.")
            }
        } onCancellation: {
            if fileRequest == openingFileRequest { fileRequest = nil }
        }
        .onChange(of: model.libraryPresentationID) { _, _ in retireIfNeeded() }
        .onChange(of: model.deviceCollection.librarySessionID) { _, _ in retireIfNeeded() }
        .onDisappear { readTask?.cancel() }
    }

    private var canRestore: Bool {
        context?.isCurrent(in: model) == true && model.deviceCollection.canEdit && !isSubmitting && !isReading
            && originalData != nil && preview?.unresolvedCount == 0 && (try? DevicePlaylist.normalizedTitle(title)) != nil
    }
    private func chooseFile() {
        guard let context, context.isCurrent(in: model), !isSubmitting else { return }
        readTask?.cancel(); previewRequest = nil; isReading = false; fileRequest = UUID(); showsImporter = true
    }
    private func acquire(_ url: URL, context: DevicePlaylistViewContext) {
        let id = UUID(); previewRequest = id; isReading = true; error = nil; receipt = nil; retryFileAcquisition = false
        readTask = Task {
            do {
                let data = try await DevicePlaylistBackupAcquisition.read(url)
                guard !Task.isCancelled, context.isCurrent(in: model), previewRequest == id else { return }
                originalData = data; preview = nil
                await match(data, context: context, id: id, replacesTitle: true)
            } catch {
                guard !Task.isCancelled, context.isCurrent(in: model), previewRequest == id else { return }
                isReading = false
                retryFileAcquisition = true
                self.error = (error as? DevicePlaylistAcquisitionError)?.errorDescription
                    ?? String(localized: "The backup couldn’t be read. Your playlists remain unchanged. Choose the file again.")
            }
        }
    }
    private func repreview() {
        guard let context, context.isCurrent(in: model), let originalData, !isSubmitting else { return }
        readTask?.cancel(); let id = UUID(); previewRequest = id; isReading = true; error = nil; retryFileAcquisition = false
        readTask = Task { await match(originalData, context: context, id: id, replacesTitle: false) }
    }
    private func match(_ data: Data, context: DevicePlaylistViewContext, id: UUID, replacesTitle: Bool) async {
        guard !Task.isCancelled, context.isCurrent(in: model), previewRequest == id else { return }
        let value = await model.deviceCollection.previewImport(data, expectedSessionID: context.sessionID)
        guard !Task.isCancelled, context.isCurrent(in: model), previewRequest == id else { return }
        preview = value; isReading = false
        if let value { if replacesTitle { title = value.title } }
        else { error = model.deviceCollection.error ?? String(localized: "This backup could not be matched. Your saved playlists are unchanged. Try again.") }
    }
    private func restore() {
        guard canRestore, let context, let originalData else { return }
        isSubmitting = true; error = nil
        let id = UUID(); previewRequest = id; let name = title
        Task {
            guard !Task.isCancelled, context.isCurrent(in: model), previewRequest == id else { return }
            let value = await model.deviceCollection.importBackup(originalData, title: name, expectedSessionID: context.sessionID)
            guard !Task.isCancelled, context.isCurrent(in: model), previewRequest == id else { return }
            isSubmitting = false
            if let value { receipt = value }
            else { error = model.deviceCollection.error ?? String(localized: "The backup could not be restored. Its original data and your name are still here. Try refreshing matches.") }
        }
    }
    private func retireIfNeeded() {
        guard context?.hasSameLifetime(in: model) != true else { return }
        readTask?.cancel(); previewRequest = nil; fileRequest = nil; originalData = nil; preview = nil; title = ""; error = nil
        showsImporter = false; receipt = nil; dismiss()
    }
}

private struct DevicePlaylistUnresolvedReason: View {
    let reason: DevicePlaylistImportUnresolvedReason
    var body: some View {
        switch reason {
        case .foreignLibrary: Text("Belongs to another device library")
        case .missingRecording: Text("Recording is not in this device library")
        case .removedRecording: Text("Recording was removed from this device library")
        case .missingOriginal: Text("Original file is unavailable")
        case .changedOriginal: Text("Original identity no longer matches this backup")
        }
    }
}

private enum DevicePlaylistAcquisitionError: Error, LocalizedError {
    case unavailable, tooLarge, empty
    var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "The backup couldn’t be read. Choose it again when its Files provider is available.")
        case .tooLarge: String(localized: "Device playlist backups must be no larger than 5 MiB. Your playlists are unchanged.")
        case .empty: String(localized: "This backup file is empty. Choose a device playlist JSON backup.")
        }
    }
}

private enum DevicePlaylistBackupAcquisition {
    // Agreed Store backup limit, also enforced by the actual preview/import authority.
    static let maximumBytes = 5_242_880
    @concurrent static func read(_ url: URL) async throws -> Data {
        try Task.checkCancellation()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var failure: NSError?
        var output: Result<Data, any Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, error: &failure) { coordinated in
            output = Result {
                let handle = try FileHandle(forReadingFrom: coordinated)
                defer { try? handle.close() }
                var bytes = Data()
                while bytes.count <= maximumBytes {
                    try Task.checkCancellation()
                    let chunk = try handle.read(upToCount: min(65_536, maximumBytes + 1 - bytes.count)) ?? Data()
                    if chunk.isEmpty { break }
                    bytes.append(chunk)
                }
                guard !bytes.isEmpty else { throw DevicePlaylistAcquisitionError.empty }
                guard bytes.count <= maximumBytes else { throw DevicePlaylistAcquisitionError.tooLarge }
                return bytes
            }
        }
        guard failure == nil, let output else { throw DevicePlaylistAcquisitionError.unavailable }
        return try output.get()
    }
}

private struct DevicePlaylistNameSheet: View {
    let model: AppModel
    let request: DevicePlaylistNameRequest
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var initialized = false
    @State private var submitting = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if request.context.hasSameLifetime(in: model) {
                TextField("Playlist name", text: $title).submitLabel(.done).disabled(submitting)
                Text("On this device · Not synced to Plex").font(.footnote)
                if let error { Text(error).foregroundStyle(.primary) }
                if submitting { ProgressView("Saving playlist…") }
                } else { ContentUnavailableView("Choose your current device library", systemImage: "music.note.house") }
            }
            .navigationTitle(isRename ? "Rename playlist" : "New playlist")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(submitting) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(submitting || !request.context.isCurrent(in: model) || !model.deviceCollection.canEdit || (try? DevicePlaylist.normalizedTitle(title)) == nil)
                }
            }
        }
        .interactiveDismissDisabled(submitting)
        .onAppear {
            if !initialized { if case .rename(let playlist) = request.mode { title = playlist.title }; initialized = true }
        }
        .onChange(of: model.libraryPresentationID) { _, _ in retireIfNeeded() }
        .onChange(of: model.deviceCollection.librarySessionID) { _, _ in retireIfNeeded() }
    }
    private var isRename: Bool { if case .rename = request.mode { true } else { false } }
    private func retireIfNeeded() { if !request.context.hasSameLifetime(in: model) { title = ""; error = nil; dismiss() } }
    private func save() {
        guard request.context.isCurrent(in: model), model.deviceCollection.canEdit, !submitting else { return }
        submitting = true; error = nil
        let value = title
        Task {
            guard request.context.isCurrent(in: model) else { return }
            let success: Bool
            switch request.mode {
            case .create: success = await model.deviceCollection.create(title: value, expectedSessionID: request.context.sessionID) != nil
            case .rename(let playlist): success = await model.deviceCollection.rename(playlist.id, title: value, expectedSessionID: request.context.sessionID)
            }
            guard !Task.isCancelled, request.context.isCurrent(in: model) else { return }
            submitting = false
            if success { dismiss() }
            else { error = model.deviceCollection.error ?? String(localized: "The playlist could not be saved. Your name is still here. Try again.") }
        }
    }
}

private struct DevicePlaylistSummary: View {
    let model: AppModel
    let playlist: DevicePlaylist
    var body: some View {
        HStack(spacing: 14) {
            if let first = playlist.entries.first,
               let record = model.localMusicRecords.first(where: { $0.id == first.recordingID }) {
                CoverArt(model: model, track: record.track, pixels: 160).frame(width: 56, height: 56)
            } else {
                Image(systemName: "music.note.list").font(.title2).foregroundStyle(Prism.orchid).frame(width: 56, height: 56)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(playlist.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                if playlist.entries.count == 1 { Text("1 track · On this device").font(.subheadline) }
                else { Text("\(playlist.entries.count) tracks · On this device").font(.subheadline) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.vertical, 6)
    }
}

private struct DevicePlaylistFailure: View {
    let message: String
    var actionTitle: LocalizedStringKey = "Try again"
    let retry: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(message).fixedSize(horizontal: false, vertical: true)
            Button(actionTitle, systemImage: "arrow.clockwise", action: retry).buttonStyle(.glass)
        }.padding(.vertical, 6)
    }
}

private struct DevicePlaylistLibraryRecovery: View {
    @Environment(MusicWindow.self) private var musicWindow
    let model: AppModel
    var body: some View {
        VStack(spacing: 16) {
            if model.isLoadingDeviceLibrary || model.deviceCollection.isLoading {
                ProgressView("Opening your device library…")
            } else {
                ContentUnavailableView("Open your device music", systemImage: "internaldrive",
                                       description: Text(model.musicImportError ?? model.deviceCollection.error ?? "Choose On this device in Library to edit playlists for your imported originals."))
                Button("Try opening device library", systemImage: "arrow.clockwise") {
                    let presentation = model.libraryPresentationID
                    let onOpen = musicWindow.afterDeviceSelection()
                    Task {
                        guard presentation == model.libraryPresentationID, !Task.isCancelled else { return }
                        await model.selectDeviceLibrary(onOpen: onOpen)
                    }
                }.buttonStyle(.glassProminent)
            }
            Button("Open Library", systemImage: "music.note.house") { musicWindow.show(.library) }
                .buttonStyle(.glass)
        }.padding(24)
    }
}
