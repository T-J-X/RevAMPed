import Foundation
import LibraryStore
import RevAMPedDomain
import SwiftUI

/// Remote sheets consume the original, model-admitted selection rather than resampling a queue.
enum MacRemotePlaylistAdditionPurpose: Equatable {
    case add, saveQueue
}

/// A playlist lifetime is its selected-person context and scope, never its changing revision.
struct MacRemotePlaylistDetail: View {
    let model: MacAppModel
    let scope: PlaylistMutationScope
    let context: MacRemotePlaylistContext
    @State private var selection: Set<UUID> = []
    @State private var query = ""
    @State private var filtered = MacOrderedSearch<PlaylistMutationOccurrence>()
    private var rows: [PlaylistMutationOccurrence] { filtered.rows }
    private var tableSelection: Binding<Set<UUID>> {
        let visible = Set(rows.map(\.id))
        return Binding(get: { selection.intersection(visible) }, set: { proposed in
            guard !filtered.isSearching else { return }
            selection = MacDevicePlaylistSelection.preservingHidden(
                proposed.intersection(visible), previous: selection, visible: visible)
        })
    }
    @State private var mounted = false
    @State private var operationID = UUID()
    @State private var operation: Task<Void, Never>?
    @State private var isWorking = false
    @State private var message: String?
    @State private var sheet: MacRemoteDetailSheet?
    @State private var deletion: MacRemotePlaylistEdit?
    @State private var discardedChanges: MacRemoteUnsentChanges?

    private var presentation: MacRemotePlaylistPresentation? {
        MacRemotePlaylistUI.presentation(model, scope: scope, context: context)
    }
    private var entries: [PlaylistMutationOccurrence] { presentation?.document?.projection.entries ?? [] }
    private var isCurrent: Bool { model.matchesRemotePlaylistContext(context) }
    private var canEdit: Bool { isCurrent && !isWorking && MacRemotePlaylistUI.canEdit(presentation) }
    private var readOnlyPlaylist: MusicPlaylist? {
        guard presentation?.document == nil,
              case .unavailable(.readOnly) = presentation?.readState,
              case .playlist(let key) = scope.target else { return nil }
        return model.playlists.first { $0.id.key == key && $0.id.account == scope.account && $0.id.server == scope.server }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isCurrent {
                header
                Divider()
                if let presentation {
                    MacRemotePlaylistStatus(presentation: presentation)
                        .padding(.horizontal, 24).padding(.vertical, 12)
                    if let message { MacRemotePlaylistNotice(message: message).padding(.horizontal, 24).padding(.bottom, 12) }
                    actionBar(presentation)
                    if let readOnlyPlaylist {
                        // Preserve the original server-occurrence read/play path without inventing local edit identities.
                        HStack {
                            Text("\(readOnlyPlaylist.entries.count) loaded songs · Read-only Plex playlist")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Load Read-Only Songs", systemImage: "arrow.clockwise") {
                                guard mounted, isCurrent else { return }
                                model.loadPlaylist(readOnlyPlaylist)
                            }.buttonStyle(.glass).disabled(model.isBusy)
                        }.padding(.horizontal, 24).padding(.bottom, 12)
                        MacRemoteReadOnlyPlaylistTable(model: model, playlist: readOnlyPlaylist, context: context)
                    } else { occurrenceTable }
                } else {
                    MacRemotePlaylistNotice(message: "Open this playlist to read its current songs and editing permissions.")
                        .padding(24)
                    Spacer(minLength: 0)
                }
            } else {
                MacRemotePlaylistNotice(message: "This playlist belongs to the previous library session. Go back to open a playlist from the current person.")
                    .padding(24)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier("remote-playlist-detail")
        .onAppear { mounted = true }
        .task(id: context.id) { await open() }
        .onChange(of: entries, initial: true) { _, _ in updateRows() }
        .onChange(of: query) { _, _ in updateRows() }
        .onChange(of: model.remotePlaylistContext?.id) { _, _ in
            guard !isCurrent else { return }
            retire()
        }
        .onDisappear { filtered.retire(); retire() }
        .sheet(item: $sheet) { request in
            switch request.kind {
            case .rename(let edit, let title):
                MacRemotePlaylistRenameSheet(model: model, edit: edit, initialTitle: title)
            case .add(let revision):
                MacRemotePlaylistMusicPicker(model: model, scope: scope, context: context, expectedRevision: revision)
            case .recovery(let review):
                MacRemotePlaylistRecoverySheet(model: model, review: review)
            }
        }
        .confirmationDialog("Delete this Plex playlist?", isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }
        ), titleVisibility: .visible) {
            if let edit = deletion {
                Button("Delete Playlist", role: .destructive) { deletion = nil; mutate(edit, intent: .delete) }
            }
            Button("Cancel", role: .cancel) { deletion = nil }
        } message: {
            Text("The playlist deletion is saved first, then sent to Plex. Songs and protected downloads are kept.")
        }
        .confirmationDialog("Discard only unsent changes?", isPresented: Binding(
            get: { discardedChanges != nil }, set: { if !$0 { discardedChanges = nil } }
        ), titleVisibility: .visible) {
            if let discardedChanges {
                Button("Discard Unsent Changes", role: .destructive) {
                    self.discardedChanges = nil
                    discard(discardedChanges.operationIDs, edit: discardedChanges.edit)
                }
            }
            Button("Cancel", role: .cancel) { discardedChanges = nil }
        } message: { Text("Only the unsent remainder is removed from the saved plan. Confirmed steps, earlier uncertain changes and their history are kept.") }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 20) {
                MacPlaylistArtwork(model: model, tracks: headerTracks, seed: "Plex playlist", size: 112)
                    .accessibilityHidden(true)
                identity
                Spacer(minLength: 12)
                headerActions
            }
            VStack(alignment: .leading, spacing: 16) { identity; headerActions }
        }
        .padding(24)
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Plex Playlist", systemImage: "network").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(presentation?.document?.projection.title ?? readOnlyPlaylist?.title ?? "Playlist")
                .font(.system(size: 28, weight: .bold)).lineLimit(3)
                .accessibilityAddTraits(.isHeader)
            Text("\(countDescription) · \(model.currentProfileDisplayName ?? "Selected Plex person")")
                .font(.callout).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var headerActions: some View {
        let displayedEntries = entries
        let displayedRevision = presentation?.document?.revision
        return GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                if let legacy = readOnlyPlaylist {
                    Button("Play Loaded Songs", systemImage: "play.fill") {
                        guard mounted, isCurrent, readOnlyPlaylist?.entries == legacy.entries,
                              !legacy.entries.isEmpty, legacy.entries.allSatisfy({ model.canPlay($0.track) }) else { rejectChanged(); return }
                        model.play(legacy.entries.map(\.track))
                    }
                    .buttonStyle(.glassProminent).tint(MacPalette.action)
                    .disabled(legacy.entries.isEmpty || !legacy.entries.allSatisfy { model.canPlay($0.track) })
                } else {
                    Button("Play", systemImage: "play.fill") { play(displayedEntries.map(\.id), revision: displayedRevision) }
                        .buttonStyle(.glassProminent).tint(MacPalette.action)
                        .disabled(!canPlay(displayedEntries.map(\.id), revision: displayedRevision))
                    Button("Add Music…", systemImage: "plus") {
                        guard canEdit, let revision = displayedRevision,
                              presentation?.document?.revision == revision else { rejectChanged(); return }
                        sheet = .init(kind: .add(revision))
                    }
                    .buttonStyle(.glass).disabled(!canEdit)
                    .accessibilityIdentifier("remote-playlist-add-music")
                }
                if model.canRequestOfflineOriginals, case .playlist(let key) = scope.target,
                   let downloadedContext = model.captureDownloadedPlaylistContext(),
                   let publication = presentation?.savePublication, presentation?.commandState == nil,
                   let playlist = model.playlists.first(where: {
                       $0.id.key == key && $0.id.account == scope.account && $0.id.server == scope.server
                   }) {
                    if readOnlyPlaylist != nil, let read = model.playlistReadIDs[playlist.id] {
                        MacDownloadedPlaylistCaptureButton(model: model, playlist: playlist,
                            review: .readOnly(read, context: context, publication: publication), context: downloadedContext)
                    } else if presentation?.readState == .current, let displayedRevision {
                        MacDownloadedPlaylistCaptureButton(model: model, playlist: playlist,
                            review: .editor(context, revision: displayedRevision, publication: publication),
                            context: downloadedContext)
                    }
                }
            }
        }
    }

    private var headerTracks: [Track] {
        presentation?.document?.projection.entries.map(\.track) ?? readOnlyPlaylist?.entries.map(\.track) ?? []
    }
    private var countDescription: String {
        if let document = presentation?.document { return "\(document.projection.entries.count) songs" }
        if let legacy = readOnlyPlaylist {
            if let total = legacy.totalCount { return "\(legacy.entries.count) of \(total) songs loaded" }
            return "\(legacy.entries.count) songs loaded"
        }
        return "Awaiting a complete playlist read"
    }

    private func actionBar(_ displayed: MacRemotePlaylistPresentation) -> some View {
        let displayedSelection = selection
        let hidden = displayedSelection.subtracting(Set(rows.map(\.id))).count
        let anchors = entries.enumerated().filter { !displayedSelection.contains($0.element.id) }
        return HStack(spacing: 12) {
            TextField("Search this playlist", text: $query).textFieldStyle(.roundedBorder)
                .frame(maxWidth: 250)
            if hidden > 0 && !filtered.isSearching {
                Button("Show \(hidden) hidden selections") { query = "" }
                    .buttonStyle(.link).font(.caption)
                    .help("Review all selected songs before removing them.")
                    .accessibilityIdentifier("remote-playlist-reveal-hidden")
            } else {
                Text("\(selection.count) selected").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Menu("Playlist Actions", systemImage: "ellipsis") {
                if let document = displayed.document {
                    let edit = MacRemotePlaylistEdit(scope: displayed.scope, context: context, revision: document.revision)
                    Button("Rename…", systemImage: "pencil") {
                        guard accepts(edit), canEdit else { rejectChanged(); return }
                        sheet = .init(kind: .rename(edit, document.projection.title))
                    }.disabled(!canEdit)
                    Button("Remove Selected Songs", systemImage: "minus.circle") {
                        guard !filtered.isSearching, displayedSelection == selection,
                              displayedSelection.isSubset(of: Set(rows.map(\.id))) else { rejectChanged(); return }
                        remove(displayedSelection, edit: edit)
                    }.disabled(!canEdit || selection.isEmpty || filtered.isSearching || hidden > 0)
                    Menu("Move Selected Songs") {
                        Button("To Beginning") { move(displayedSelection, after: nil, edit: edit) }
                        ForEach(anchors, id: \.element.id) { anchor in
                            Button("After song \(anchor.offset + 1): \(anchor.element.track.title) · \(anchor.element.track.artist)") {
                                move(displayedSelection, after: anchor.element.id, edit: edit)
                            }
                        }
                    }
                    .disabled(!canEdit || selection.isEmpty || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let undo = MacRemotePlaylistUI.undoCandidate(displayed) {
                        Button("Undo Last Change", systemImage: "arrow.uturn.backward") { undoChange(undo, edit: edit) }
                            .disabled(isWorking || displayed.commandState != nil || displayed.readState == .loading)
                    }
                    Divider()
                    Button("Sync Saved Changes", systemImage: "arrow.triangle.2.circlepath") { synchronize(edit) }
                        .disabled(isWorking || !MacRemotePlaylistUI.canSynchronize(displayed))
                    if let unknown = MacRemotePlaylistUI.checkCandidate(displayed) {
                        Button("Check Uncertain Change", systemImage: "questionmark.circle") { check(unknown, edit: edit) }
                            .disabled(isWorking || displayed.commandState != nil || displayed.readState == .loading)
                    }
                    if MacRemotePlaylistUI.hasKnownRemoteIdentity(displayed) {
                        Button("Review Recovery…", systemImage: "arrow.triangle.branch") { review(edit) }
                            .disabled(isWorking || displayed.commandState != nil || displayed.readState == .loading)
                    }
                    let unsent = MacRemotePlaylistUI.unsentSuffix(displayed)
                    if !unsent.isEmpty {
                        Button("Discard Unsent Changes…", systemImage: "trash") {
                            guard accepts(edit), MacRemotePlaylistUI.unsentSuffix(presentation) == unsent else { rejectChanged(); return }
                            discardedChanges = .init(edit: edit, operationIDs: unsent)
                        }
                            .disabled(isWorking || displayed.commandState != nil || displayed.readState == .loading)
                    }
                    Divider()
                    Button("Delete Playlist…", role: .destructive) {
                        guard accepts(edit), canEdit else { rejectChanged(); return }
                        deletion = edit
                    }.disabled(!canEdit)
                }
                Button("Reload from Plex", systemImage: "arrow.clockwise") { reload() }
                    .disabled(isWorking || displayed.commandState != nil || displayed.readState == .loading)
            }
            .buttonStyle(.glass)
        }
        .padding(.horizontal, 24).padding(.bottom, 12)
        .overlay(alignment: .bottomLeading) {
            if !selection.isEmpty, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("Clear the search to move songs in their playlist order.")
                    .font(.caption).foregroundStyle(.secondary).offset(y: 9)
            }
        }
    }

    private var occurrenceTable: some View {
        let revision = presentation?.document?.revision
        let displayedScope = presentation?.scope ?? scope
        return Table(rows, selection: tableSelection) {
            TableColumn("Song") { entry in
                HStack(spacing: 10) {
                    MacTrackArtwork(model: model, track: entry.track, size: 32).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.track.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Text(entry.track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .padding(.vertical, 3)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(entry.track.title), \(entry.track.artist), playlist position \((entries.firstIndex { $0.id == entry.id } ?? 0) + 1)")
            }.width(min: 170, ideal: 290)
            TableColumn("Album") { entry in Text(entry.track.album).lineLimit(1) }.width(min: 120, ideal: 220)
            TableColumn("Time") { entry in
                Text(entry.track.duration.map { duration in
                    duration.isFinite && duration > 0 ? MacTime.string(duration) : "—"
                } ?? "—").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }.width(min: 64, ideal: 82)
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            Button("Play Selected", systemImage: "play.fill") { play(Array(ids), revision: revision) }
                .disabled(!canPlay(Array(ids), revision: revision))
            Button("Add Selected to Queue", systemImage: "text.badge.plus") { enqueue(Array(ids), revision: revision) }
                .disabled(!model.canAppendToQueue || !canPlay(Array(ids), revision: revision))
            if let revision {
                let edit = MacRemotePlaylistEdit(scope: displayedScope, context: context, revision: revision)
                Button("Remove Selected Songs", systemImage: "minus.circle") { remove(ids, edit: edit) }
                    .disabled(!canEdit || ids.isEmpty)
            }
        } primaryAction: { ids in play(Array(ids), revision: revision) }
        .overlay {
            if rows.isEmpty {
                if filtered.isSearching { ProgressView("Searching…") }
                else if MusicSearchQuery(query).isTooLong { MacMusicSearchLimit { query = "" } }
                else if presentation?.readState == .loading { ProgressView("Reading playlist…") }
                else if entries.isEmpty, canEdit {
                    VStack(spacing: 8) {
                        Label("Start with music you love", systemImage: "music.note.list").font(.headline)
                        Text("Add songs or whole albums from this person’s Plex library.").font(.callout).foregroundStyle(.secondary)
                    }.padding(24)
                } else if !query.isEmpty { Text("No songs match this search.").foregroundStyle(.secondary) }
            }
        }
        .accessibilityIdentifier("remote-playlist-occurrences")
    }

    private func updateRows() {
        filtered.update(entries, term: query, accepts: { row, query in query.matches(row.track) })
        selection.formIntersection(Set(entries.map(\.id)))
    }
    private func accepts(_ edit: MacRemotePlaylistEdit) -> Bool {
        mounted && isCurrent && edit.context == context && edit.scope == (presentation?.scope ?? scope) &&
            presentation?.document?.revision == edit.revision && !Task.isCancelled
    }
    private func canonicalSelection(_ ids: [UUID], revision: UUID?) -> [PlaylistMutationOccurrence]? {
        guard mounted, isCurrent, let revision, presentation?.document?.revision == revision,
              !ids.isEmpty, Set(ids).count == ids.count else { return nil }
        let chosen = entries.filter { Set(ids).contains($0.id) }
        return chosen.count == ids.count ? chosen : nil
    }
    private func canPlay(_ ids: [UUID], revision: UUID?) -> Bool {
        guard let chosen = canonicalSelection(ids, revision: revision) else { return false }
        return chosen.allSatisfy { model.canPlay($0.track) }
    }
    private func play(_ ids: [UUID], revision: UUID?) {
        guard let chosen = canonicalSelection(ids, revision: revision), chosen.allSatisfy({ model.canPlay($0.track) }) else { rejectChanged(); return }
        model.play(chosen.map(\.track))
    }
    private func enqueue(_ ids: [UUID], revision: UUID?) {
        guard let chosen = canonicalSelection(ids, revision: revision), chosen.allSatisfy({ model.canPlay($0.track) }) else { rejectChanged(); return }
        model.enqueue(chosen.map(\.track))
    }
    private func remove(_ ids: Set<UUID>, edit: MacRemotePlaylistEdit) {
        guard accepts(edit), canEdit, let chosen = canonicalSelection(Array(ids), revision: edit.revision) else { rejectChanged(); return }
        mutate(edit, intent: .remove(chosen.map(\.id)))
    }
    private func move(_ ids: Set<UUID>, after anchor: UUID?, edit: MacRemotePlaylistEdit) {
        guard accepts(edit), canEdit, query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let chosen = canonicalSelection(Array(ids), revision: edit.revision),
              anchor == nil || (!ids.contains(anchor!) && entries.contains { $0.id == anchor }) else { rejectChanged(); return }
        mutate(edit, intent: .move(chosen.map(\.id), after: anchor))
    }
    private func mutate(_ edit: MacRemotePlaylistEdit, intent: PlaylistMutationIntent) {
        run(edit) {
            let receipt = try await model.editRemotePlaylist(edit.scope, intent: intent, expectedRevision: edit.revision, context: edit.context)
            try await MacRemotePlaylistUI.syncAccepted(model, receipt: receipt)
        }
    }
    private func undoChange(_ record: PlaylistMutationRecord, edit: MacRemotePlaylistEdit) {
        run(edit) {
            guard MacRemotePlaylistUI.undoCandidate(presentation)?.id == record.id else { throw MacRemotePlaylistError.staleRevision }
            let receipt = try await model.undoRemotePlaylistChange(edit.scope, operationID: record.id, expectedRevision: edit.revision, context: edit.context)
            try await MacRemotePlaylistUI.syncAccepted(model, receipt: receipt)
        }
    }
    private func synchronize(_ edit: MacRemotePlaylistEdit) {
        run(edit) {
            guard MacRemotePlaylistUI.canSynchronize(presentation) else { throw MacRemotePlaylistError.staleRevision }
            try await model.synchronizeRemotePlaylist(edit.scope, context: edit.context)
        }
    }
    private func check(_ record: PlaylistMutationRecord, edit: MacRemotePlaylistEdit) {
        run(edit) {
            guard MacRemotePlaylistUI.checkCandidate(presentation)?.id == record.id else { throw MacRemotePlaylistError.staleRevision }
            let outcome = try await model.checkRemotePlaylistOutcome(edit.scope, operationID: record.id, context: edit.context)
            guard mounted, isCurrent, !Task.isCancelled else { return }
            message = MacRemotePlaylistUI.outcomeMessage(outcome)
        }
    }
    private func review(_ edit: MacRemotePlaylistEdit) {
        run(edit) {
            guard MacRemotePlaylistUI.hasKnownRemoteIdentity(presentation) else { throw PlaylistRecoveryError.unknownCreate }
            let review = try await model.prepareRemotePlaylistRecovery(edit.scope, expectedRevision: edit.revision, context: edit.context)
            guard mounted, isCurrent, !Task.isCancelled else { return }
            sheet = .init(kind: .recovery(review))
        }
    }
    private func discard(_ ids: [UUID], edit: MacRemotePlaylistEdit) {
        run(edit) {
            guard MacRemotePlaylistUI.unsentSuffix(presentation) == ids else { throw MacRemotePlaylistError.staleRevision }
            _ = try await model.discardUnsentRemotePlaylistChanges(edit.scope, operationIDs: ids,
                                                                  expectedRevision: edit.revision, context: edit.context)
        }
    }
    private func run(_ edit: MacRemotePlaylistEdit, work: @escaping @MainActor () async throws -> Void) {
        guard accepts(edit), !isWorking, presentation?.commandState == nil else { rejectChanged(); return }
        let ticket = UUID(); operationID = ticket; isWorking = true; message = nil
        operation = Task { @MainActor in
            defer { if operationID == ticket { isWorking = false; operation = nil } }
            do {
                guard operationID == ticket, accepts(edit) else { throw CancellationError() }
                try await work()
            } catch is CancellationError { }
            catch {
                guard mounted, isCurrent, operationID == ticket, !Task.isCancelled else { return }
                message = MacRemotePlaylistUI.safeMessage(error)
            }
        }
    }
    private func reload() {
        guard mounted, isCurrent, !isWorking, presentation?.commandState == nil else { return }
        let ticket = UUID(); operationID = ticket; isWorking = true; message = nil
        operation = Task { @MainActor in
            defer { if operationID == ticket { isWorking = false; operation = nil } }
            guard mounted, isCurrent, operationID == ticket, !Task.isCancelled else { return }
            await open()
        }
    }
    private func open() async {
        guard isCurrent, !Task.isCancelled else { return }
        do { _ = try await model.openRemotePlaylist(scope, context: context) }
        catch is CancellationError { }
        catch { if mounted, isCurrent, !Task.isCancelled { message = MacRemotePlaylistUI.safeMessage(error) } }
    }
    private func rejectChanged() { message = "The playlist or selection changed. Reload it and choose the songs again; no partial action was taken." }
    private func retire() {
        mounted = false; operationID = UUID(); operation?.cancel(); operation = nil
        isWorking = false; sheet = nil; deletion = nil; discardedChanges = nil
    }
}

private struct MacRemotePlaylistEdit {
    let scope: PlaylistMutationScope
    let context: MacRemotePlaylistContext
    let revision: UUID
}
private struct MacRemoteUnsentChanges {
    let edit: MacRemotePlaylistEdit
    let operationIDs: [UUID]
}

/// The fallback keeps genuine server occurrence IDs and fences deferred menu actions against the displayed person.
private struct MacRemoteReadOnlyPlaylistTable: View {
    let model: MacAppModel
    let playlist: MusicPlaylist
    let context: MacRemotePlaylistContext
    @State private var selection: Set<String> = []
    @State private var rows: [MacRemoteServerOccurrence] = []
    @State private var mounted = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let message { MacRemotePlaylistNotice(message: message).padding(16) }
            Table(rows, selection: $selection) {
                TableColumn("Song") { row in MacRemoteSongPickerRow(model: model, track: row.entry.track) }
                    .width(min: 170, ideal: 290)
                TableColumn("Album") { row in Text(row.entry.track.album).lineLimit(1) }.width(min: 120, ideal: 220)
                TableColumn("Time") { row in
                    Text(row.entry.track.duration.map { duration in
                        duration.isFinite && duration > 0 ? MacTime.string(duration) : "—"
                    } ?? "—").font(.callout.monospacedDigit())
                }.width(min: 64, ideal: 82)
            }
            .contextMenu(forSelectionType: String.self) { ids in
                Button("Play Selected", systemImage: "play.fill") { perform(ids, queue: false) }
                    .disabled(admittedTracks(ids) == nil)
                Button("Add Selected to Queue", systemImage: "text.badge.plus") { perform(ids, queue: true) }
                    .disabled(!model.canAppendToQueue || admittedTracks(ids) == nil)
            } primaryAction: { ids in perform(ids, queue: false) }
            .accessibilityIdentifier("remote-read-only-occurrences")
        }
        .onAppear { mounted = true }
        .onDisappear { mounted = false }
        .onChange(of: playlist.entries, initial: true) { _, entries in
            rows = entries.map { .init(entry: $0) }
            selection.formIntersection(Set(entries.map(\.id)))
        }
    }
    private func admittedTracks(_ ids: Set<String>) -> [Track]? {
        guard mounted, model.matchesRemotePlaylistContext(context), !ids.isEmpty,
              let current = model.playlists.first(where: { $0.id == playlist.id }) else { return nil }
        let displayed = playlist.entries.filter { ids.contains($0.id) }
        let selected = current.entries.filter { ids.contains($0.id) }
        guard displayed.count == ids.count, selected == displayed,
              displayed.allSatisfy({ model.canPlay($0.track) }) else { return nil }
        return displayed.map(\.track)
    }
    private func perform(_ ids: Set<String>, queue: Bool) {
        guard let tracks = admittedTracks(ids) else {
            message = "The person, selection or availability changed. No partial queue action was taken."; return
        }
        if queue { model.enqueue(tracks) } else { model.play(tracks) }
    }
}
private struct MacRemoteServerOccurrence: Identifiable {
    let entry: PlaylistEntry
    var id: String { entry.id }
}

private struct MacRemoteDetailSheet: Identifiable {
    enum Kind { case rename(MacRemotePlaylistEdit, String), add(UUID), recovery(MacRemotePlaylistRecoveryReview) }
    let id = UUID()
    let kind: Kind
}

/// Create is explicit, including an empty playlist. No write occurs when this sheet opens.
struct MacRemotePlaylistCreateSheet: View {
    let model: MacAppModel
    let context: MacRemotePlaylistContext
    var addition: MacRemotePlaylistAdditionRequest? = nil
    var suggestedTitle = ""
    var onCreated: (MacRemotePlaylistCommandReceipt) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var mounted = false
    @State private var saving = false
    @State private var message: String?
    @State private var operation: Task<Void, Never>?
    @State private var operationID = UUID()
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("New Plex Playlist", systemImage: "music.note.list").font(.system(size: 25, weight: .bold))
            Text("\(addition?.tracks.count ?? 0) songs · \(model.currentProfileDisplayName ?? "Selected Plex person")")
                .foregroundStyle(.secondary)
            TextField("Playlist name", text: $title).textFieldStyle(.roundedBorder).focused($nameFocused)
                .disabled(saving).accessibilityIdentifier("remote-playlist-name")
            Text("Your playlist is saved on this Mac first. Plex synchronization is checked separately, and repeated songs keep their order.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let message { MacRemotePlaylistNotice(message: message) }
            HStack {
                Button("Cancel", role: .cancel) { retire(); dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("Create Playlist") { create() }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                    .disabled(saving || model.isCreatingRemotePlaylist || !model.matchesRemotePlaylistContext(context) || !MacRemotePlaylistUI.validTitle(title))
                    .accessibilityIdentifier("create-remote-playlist")
            }
        }
        .padding(26).frame(width: 490)
        .onAppear { mounted = true; title = suggestedTitle; nameFocused = true }
        .onChange(of: model.remotePlaylistContext?.id) { _, _ in if !model.matchesRemotePlaylistContext(context) { retire(); dismiss() } }
        .onDisappear { retire() }
    }
    private func create() {
        guard mounted, !saving, model.matchesRemotePlaylistContext(context), MacRemotePlaylistUI.validTitle(title),
              addition == nil || addition?.context == context else { return }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines), ticket = UUID()
        operationID = ticket; saving = true; message = nil
        operation = Task { @MainActor in
            defer { if operationID == ticket { saving = false; operation = nil } }
            do {
                guard mounted, operationID == ticket, model.matchesRemotePlaylistContext(context), !Task.isCancelled else { return }
                let receipt = try await model.createRemotePlaylist(title: name, addition: addition, context: context)
                // Synchronization failure does not erase accepted durable creation.
                try? await MacRemotePlaylistUI.syncAccepted(model, receipt: receipt)
                guard mounted, operationID == ticket, model.matchesRemotePlaylistContext(context), !Task.isCancelled else { return }
                onCreated(receipt); dismiss()
            } catch is CancellationError { }
            catch { if mounted, operationID == ticket, model.matchesRemotePlaylistContext(context), !Task.isCancelled { message = MacRemotePlaylistUI.safeMessage(error) } }
        }
    }
    private func retire() { mounted = false; operationID = UUID(); operation?.cancel(); operation = nil }
}

/// A typed request retains the entire selected batch and its original authority throughout the sheet.
struct MacRemoteAddToPlaylistSheet: View {
    let model: MacAppModel
    let addition: MacRemotePlaylistAdditionRequest
    var purpose: MacRemotePlaylistAdditionPurpose = .add
    var suggestedTitle = ""
    var onCreated: (MacRemotePlaylistCommandReceipt) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @State private var target: PlaylistMutationScope?
    @State private var createNew = false
    @State private var title = ""
    @State private var skipExisting = false
    @State private var mounted = false
    @State private var saving = false
    @State private var message: String?
    @State private var operationID = UUID()
    @State private var operation: Task<Void, Never>?
    @State private var destinations: [MacRemoteDestinationChoice] = []
    @State private var readID = UUID()
    @State private var readTask: Task<Void, Never>?
    @State private var reading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                MacPlaylistArtwork(model: model, tracks: addition.tracks, seed: "Selected music", size: 64).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(purpose == .saveQueue ? "Save Queue to Plex" : "Add to Plex Playlist").font(.system(size: 24, weight: .bold))
                    Text("\(addition.tracks.count) songs · Original order and repeats").foregroundStyle(.secondary)
                }
            }
            Toggle("Create a new Plex playlist", isOn: $createNew).disabled(saving)
            if createNew {
                TextField("Playlist name", text: $title).textFieldStyle(.roundedBorder).disabled(saving)
            } else {
                List(destinations, selection: $target) { destination in
                    MacRemoteDestinationRow(choice: destination).tag(destination.scope)
                }
                .frame(height: 190).disabled(saving)
                .overlay {
                    if destinations.isEmpty { Text("No Plex playlists are available in this person’s library. Create a new playlist here.").font(.callout).foregroundStyle(.secondary).padding(20) }
                }
                if reading { ProgressView("Reading the selected Plex playlist…").controlSize(.small) }
                Picker("Repeated songs", selection: $skipExisting) {
                    Text("Keep Repeats").tag(false)
                    Text("Skip Songs Already in Playlist").tag(true)
                }.pickerStyle(.radioGroup).disabled(saving)
                Text("Skip checks only the destination. Repeats within your selected music stay in their original order.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let message { MacRemotePlaylistNotice(message: message) }
            HStack {
                Button("Cancel", role: .cancel) { retire(); dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button(createNew ? "Create Playlist" : "Add Songs") { commit() }
                    .buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                    .disabled(saving || reading || !model.matchesRemotePlaylistContext(addition.context) ||
                              (createNew ? !MacRemotePlaylistUI.validTitle(title) : !MacRemotePlaylistUI.canEdit(selectedPresentation)))
            }
        }
        .padding(26).frame(width: 530)
        .onAppear { mounted = true; createNew = purpose == .saveQueue; title = suggestedTitle; updateDestinations() }
        .onChange(of: model.remotePlaylistPresentations) { _, _ in updateDestinations() }
        .onChange(of: model.playlists) { _, _ in updateDestinations() }
        .onChange(of: target) { _, target in if let target { read(target) } }
        .onChange(of: model.remotePlaylistContext?.id) { _, _ in
            if !model.matchesRemotePlaylistContext(addition.context) { retire(); dismiss() }
        }
        .onDisappear { retire() }
    }
    private func updateDestinations() {
        let saved = model.remotePlaylistPresentations.filter { $0.context == addition.context && $0.document != nil }
        var values = saved.map { MacRemoteDestinationChoice(scope: $0.scope, title: $0.document?.projection.title ?? "Playlist",
            detail: MacRemotePlaylistUI.statusTitle($0)) }
        let known = Set(saved.flatMap { [$0.scope] + ($0.document?.acknowledged.map { [$0.scope] } ?? []) })
        for playlist in model.playlists where !playlist.isSmart {
            let scope = PlaylistMutationScope(account: playlist.id.account, server: playlist.id.server, target: .playlist(playlist.id.key))
            guard addition.context.authorizes(scope), !known.contains(scope) else { continue }
            values.append(.init(scope: scope, title: playlist.title,
                detail: playlist.totalCount.map { "\($0) songs · Read before editing" } ?? "Read before editing"))
        }
        destinations = values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        if let target, !destinations.contains(where: { $0.scope == target }) { self.target = nil }
    }
    private var selectedPresentation: MacRemotePlaylistPresentation? {
        target.flatMap { MacRemotePlaylistUI.presentation(model, scope: $0, context: addition.context) }
    }
    private func read(_ scope: PlaylistMutationScope) {
        guard mounted, !saving, model.matchesRemotePlaylistContext(addition.context) else { return }
        readTask?.cancel(); let ticket = UUID(); readID = ticket; reading = true; message = nil
        readTask = Task { @MainActor in
            defer { if readID == ticket { reading = false; readTask = nil } }
            do {
                guard mounted, target == scope, readID == ticket, model.matchesRemotePlaylistContext(addition.context), !Task.isCancelled else { return }
                _ = try await model.openRemotePlaylist(scope, context: addition.context)
                guard mounted, target == scope, readID == ticket, model.matchesRemotePlaylistContext(addition.context), !Task.isCancelled else { return }
                if !MacRemotePlaylistUI.canEdit(selectedPresentation) { message = "This playlist cannot accept songs right now. Its permissions, complete read or saved recovery state must be resolved first." }
            } catch is CancellationError { }
            catch { if mounted, target == scope, readID == ticket, model.matchesRemotePlaylistContext(addition.context), !Task.isCancelled { message = MacRemotePlaylistUI.safeMessage(error) } }
        }
    }
    private func commit() {
        guard mounted, !saving, !reading, model.matchesRemotePlaylistContext(addition.context),
              model.captureRemotePlaylistAddition(tracks: addition.tracks)?.context == addition.context else {
            message = "The original selection is no longer available in this Plex library. No songs were omitted. Use an On This Mac playlist for device music."; return
        }
        let creates = createNew, name = title.trimmingCharacters(in: .whitespacesAndNewlines), skips = skipExisting
        let selected = target.flatMap { MacRemotePlaylistUI.presentation(model, scope: $0, context: addition.context) }
        guard creates ? MacRemotePlaylistUI.validTitle(name) : MacRemotePlaylistUI.canEdit(selected) else { return }
        let ticket = UUID(); operationID = ticket; saving = true; message = nil
        operation = Task { @MainActor in
            defer { if operationID == ticket { saving = false; operation = nil } }
            do {
                guard mounted, operationID == ticket, model.matchesRemotePlaylistContext(addition.context), !Task.isCancelled,
                      model.captureRemotePlaylistAddition(tracks: addition.tracks)?.context == addition.context else { throw MacRemotePlaylistError.invalidSelection }
                let receipt: MacRemotePlaylistCommandReceipt
                if creates { receipt = try await model.createRemotePlaylist(title: name, addition: addition, context: addition.context) }
                else {
                    guard let selected, let revision = selected.document?.revision,
                          let current = MacRemotePlaylistUI.presentation(model, scope: selected.scope, context: addition.context),
                          current.document?.revision == revision, MacRemotePlaylistUI.canEdit(current) else { throw MacRemotePlaylistError.staleRevision }
                    let existing = Set(current.document?.projection.entries.map { $0.track.id } ?? [])
                    let chosen = skips ? addition.tracks.filter { !existing.contains($0.id) } : addition.tracks
                    guard !chosen.isEmpty else { message = "Every selected song is already in this playlist. No change was saved."; return }
                    let admitted: MacRemotePlaylistAdditionRequest
                    if skips {
                        guard let filtered = model.captureRemotePlaylistAddition(tracks: chosen), filtered.context == addition.context else { throw MacRemotePlaylistError.invalidSelection }
                        admitted = filtered
                    } else { admitted = addition }
                    receipt = try await model.appendRemotePlaylist(selected.scope, addition: admitted, expectedRevision: revision)
                }
                try? await MacRemotePlaylistUI.syncAccepted(model, receipt: receipt)
                guard mounted, operationID == ticket, model.matchesRemotePlaylistContext(addition.context), !Task.isCancelled else { return }
                if creates { onCreated(receipt) }
                dismiss()
            } catch is CancellationError { }
            catch { if mounted, operationID == ticket, model.matchesRemotePlaylistContext(addition.context), !Task.isCancelled { message = MacRemotePlaylistUI.safeMessage(error) } }
        }
    }
    private func retire() {
        mounted = false; operationID = UUID(); operation?.cancel(); operation = nil
        readID = UUID(); readTask?.cancel(); readTask = nil; reading = false
    }
}

private struct MacRemoteDestinationChoice: Identifiable {
    let scope: PlaylistMutationScope
    let title: String
    let detail: String
    var id: PlaylistMutationScope { scope }
}
private struct MacRemoteDestinationRow: View {
    let choice: MacRemoteDestinationChoice
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(choice.title).fontWeight(.medium)
            Text(choice.detail).font(.caption).foregroundStyle(.secondary)
        }.padding(.vertical, 4)
    }
}

private struct MacRemotePlaylistRenameSheet: View {
    let model: MacAppModel
    let edit: MacRemotePlaylistEdit
    let initialTitle: String
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var mounted = false
    @State private var saving = false
    @State private var message: String?
    @State private var operation: Task<Void, Never>?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Rename Plex Playlist").font(.system(size: 24, weight: .bold))
            TextField("Playlist name", text: $title).textFieldStyle(.roundedBorder).disabled(saving)
            if let message { MacRemotePlaylistNotice(message: message) }
            HStack {
                Button("Cancel", role: .cancel) { mounted = false; operation?.cancel(); dismiss() }
                Spacer()
                Button("Save Name") { save() }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                    .disabled(saving || !MacRemotePlaylistUI.validTitle(title))
            }
        }.padding(26).frame(width: 460)
        .onAppear { mounted = true; title = initialTitle }
        .onDisappear { mounted = false; operation?.cancel() }
        .onChange(of: model.remotePlaylistContext?.id) { _, _ in if !model.matchesRemotePlaylistContext(edit.context) { mounted = false; operation?.cancel(); dismiss() } }
    }
    private func save() {
        guard mounted, !saving, MacRemotePlaylistUI.validTitle(title), model.matchesRemotePlaylistContext(edit.context) else { return }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines); saving = true; message = nil
        operation = Task { @MainActor in
            defer { saving = false }
            do {
                guard mounted, !Task.isCancelled, model.matchesRemotePlaylistContext(edit.context),
                      MacRemotePlaylistUI.presentation(model, scope: edit.scope, context: edit.context)?.document?.revision == edit.revision else { throw MacRemotePlaylistError.staleRevision }
                let receipt = try await model.editRemotePlaylist(edit.scope, intent: .rename(name), expectedRevision: edit.revision, context: edit.context)
                try? await MacRemotePlaylistUI.syncAccepted(model, receipt: receipt)
                guard mounted, !Task.isCancelled, model.matchesRemotePlaylistContext(edit.context) else { return }
                dismiss()
            } catch is CancellationError { }
            catch { if mounted, !Task.isCancelled, model.matchesRemotePlaylistContext(edit.context) { message = MacRemotePlaylistUI.safeMessage(error) } }
        }
    }
}

private struct MacRemotePlaylistMusicPicker: View {
    let model: MacAppModel
    let scope: PlaylistMutationScope
    let context: MacRemotePlaylistContext
    let expectedRevision: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var albumsMode = false
    @State private var query = ""
    @State private var songIDs: Set<MediaID> = []
    @State private var albumIDs: Set<MediaID> = []
    @State private var filtered = MacOrderedSearch<Track>()
    @State private var filteredAlbums = MacOrderedSearch<MacAlbum>()
    private var visibleSongs: [Track] { filtered.rows }
    private var visibleAlbums: [MacAlbum] { filteredAlbums.rows }
    @State private var albums: [MacAlbum] = []
    @State private var skipExisting = false
    @State private var mounted = false
    @State private var saving = false
    @State private var message: String?
    @State private var operation: Task<Void, Never>?

    private var chosen: [Track]? {
        if albumsMode {
            let selected = albums.filter { albumIDs.contains($0.id) }
            guard selected.count == albumIDs.count else { return nil }
            return selected.flatMap(\.tracks)
        }
        let selected = model.tracks.filter { songIDs.contains($0.id) }
        return selected.count == songIDs.count ? selected : nil
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Music from Plex").font(.system(size: 25, weight: .bold))
            HStack {
                Picker("Browse music", selection: $albumsMode) { Text("Songs").tag(false); Text("Albums").tag(true) }
                    .pickerStyle(.segmented).frame(width: 190)
                TextField("Search music", text: $query).textFieldStyle(.roundedBorder)
            }.disabled(saving)
            if albumsMode {
                List(visibleAlbums, selection: $albumIDs) { album in
                    MacRemoteAlbumPickerRow(model: model, album: album).tag(album.id)
                }.disabled(saving)
            } else {
                List(visibleSongs, selection: $songIDs) { track in
                    MacRemoteSongPickerRow(model: model, track: track).tag(track.id)
                }.disabled(saving)
            }
            Text("\(chosen?.count ?? 0) songs selected across searches. Album songs use their disc and track order.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Skip songs already in this playlist", isOn: $skipExisting).disabled(saving)
            if saving { ProgressView("Saving and checking the playlist…").controlSize(.small) }
            if let message { MacRemotePlaylistNotice(message: message) }
            HStack {
                Button("Clear Selection") { songIDs = []; albumIDs = [] }
                    .disabled(saving || (albumsMode ? albumIDs.isEmpty : songIDs.isEmpty))
                Spacer()
                Button("Cancel", role: .cancel) { mounted = false; operation?.cancel(); dismiss() }
                Button("Add Songs") { append() }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                    .disabled(saving || chosen?.isEmpty != false || !model.matchesRemotePlaylistContext(context))
            }
        }
        .padding(24).frame(width: 620, height: 530)
        .onAppear { mounted = true; updateCatalog() }
        .onChange(of: model.tracks) { _, _ in updateCatalog() }
        .onChange(of: query) { _, _ in updateVisible() }
        .onChange(of: model.remotePlaylistContext?.id) { _, _ in if !model.matchesRemotePlaylistContext(context) { mounted = false; operation?.cancel(); dismiss() } }
        .onDisappear { filtered.retire(); filteredAlbums.retire(); mounted = false; operation?.cancel() }
    }
    private func updateCatalog() { albums = MacAlbum.grouped(model.tracks); updateVisible() }
    private func updateVisible() {
        filtered.update(model.tracks, term: query, accepts: { track, query in query.matches(track) })
        filteredAlbums.update(albums, term: query, accepts: { album, query in
            album.tracks.contains { query.matches($0) }
        })
    }
    private func append() {
        guard mounted, !saving, let tracks = chosen, !tracks.isEmpty,
              let original = model.captureRemotePlaylistAddition(tracks: tracks), original.context == context else {
            message = "The whole selection must belong to this person’s Plex library. No songs were omitted."; return
        }
        let capturedSongIDs = songIDs, capturedAlbumIDs = albumIDs, mode = albumsMode, skips = skipExisting
        saving = true; message = nil
        operation = Task { @MainActor in
            defer { saving = false }
            do {
                guard mounted, !Task.isCancelled, model.matchesRemotePlaylistContext(context),
                      mode == albumsMode, capturedSongIDs == songIDs, capturedAlbumIDs == albumIDs,
                      chosen == original.tracks,
                      model.captureRemotePlaylistAddition(tracks: original.tracks)?.context == original.context,
                      let current = MacRemotePlaylistUI.presentation(model, scope: scope, context: context),
                      current.document?.revision == expectedRevision, MacRemotePlaylistUI.canEdit(current) else { throw MacRemotePlaylistError.staleRevision }
                let existing = Set(current.document?.projection.entries.map { $0.track.id } ?? [])
                let additions = skips ? original.tracks.filter { !existing.contains($0.id) } : original.tracks
                guard !additions.isEmpty else { message = "Every selected song is already in this playlist. No change was saved."; return }
                let request: MacRemotePlaylistAdditionRequest
                if skips {
                    guard let filtered = model.captureRemotePlaylistAddition(tracks: additions), filtered.context == original.context else { throw MacRemotePlaylistError.invalidSelection }
                    request = filtered
                } else { request = original }
                let receipt = try await model.appendRemotePlaylist(scope, addition: request, expectedRevision: expectedRevision)
                try? await MacRemotePlaylistUI.syncAccepted(model, receipt: receipt)
                guard mounted, !Task.isCancelled, model.matchesRemotePlaylistContext(context) else { return }
                dismiss()
            } catch is CancellationError { }
            catch { if mounted, !Task.isCancelled, model.matchesRemotePlaylistContext(context) { message = MacRemotePlaylistUI.safeMessage(error) } }
        }
    }
}

private struct MacRemoteSongPickerRow: View {
    let model: MacAppModel
    let track: Track
    var body: some View {
        HStack(spacing: 12) {
            MacTrackArtwork(model: model, track: track, size: 36).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title).fontWeight(.medium)
                Text("\(track.artist) · \(track.album)").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 3).accessibilityElement(children: .combine)
    }
}
private struct MacRemoteAlbumPickerRow: View {
    let model: MacAppModel
    let album: MacAlbum
    var body: some View {
        HStack(spacing: 12) {
            MacPlaylistArtwork(model: model, tracks: album.tracks, seed: album.title, size: 42).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(album.title).fontWeight(.medium)
                Text("\(album.artist) · \(album.tracks.count) songs").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 3).accessibilityElement(children: .combine)
    }
}

private struct MacRemotePlaylistRecoverySheet: View {
    let model: MacAppModel
    let review: MacRemotePlaylistRecoveryReview
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var renames = false
    @State private var selected: Set<UUID> = []
    @State private var mounted = false
    @State private var working = false
    @State private var message: String?
    @State private var confirmsUsePlex = false
    @State private var confirmsDiscard = false
    @State private var operation: Task<Void, Never>?
    private var current: MacRemotePlaylistPresentation? { MacRemotePlaylistUI.presentation(model, scope: review.review.scope, context: review.context) }
    private var isCurrent: Bool { model.matchesRemotePlaylistContext(review.context) && current?.document?.revision == review.review.expectedRevision }
    private var newIntents: [PlaylistMutationIntent] {
        var intents: [PlaylistMutationIntent] = []
        if renames, MacRemotePlaylistUI.validTitle(name) { intents.append(.rename(name.trimmingCharacters(in: .whitespacesAndNewlines))) }
        let songs = review.review.local.entries.filter { selected.contains($0.id) }
        if canAppendInReview, !songs.isEmpty { intents.append(.append(songs.map { .init(track: $0.track) })) }
        return intents
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Review Playlist Recovery").font(.system(size: 25, weight: .bold))
            Text("Plex: \(review.review.remote.entries.count) songs · Saved copy: \(review.review.local.entries.count) songs")
                .font(.callout).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Plex · \(review.review.remote.title)").font(.headline).lineLimit(2)
                    List(review.review.remote.entries) { entry in
                        MacRemoteSongPickerRow(model: model, track: entry.track)
                    }.frame(height: 160)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Saved · \(review.review.local.title)").font(.headline).lineLimit(2)
                    if review.review.local.isDeleted { Text("Deletion saved locally").font(.caption).foregroundStyle(.secondary) }
                    if review.review.availableActions.contains(.rebase), canAppendInReview {
                        List(review.review.local.entries, selection: $selected) { entry in
                            MacRemoteSongPickerRow(model: model, track: entry.track).tag(entry.id)
                        }.frame(height: 160).disabled(working)
                    } else {
                        List(review.review.local.entries) { entry in
                            MacRemoteSongPickerRow(model: model, track: entry.track)
                        }.frame(height: 160)
                    }
                }
            }
            if let conflict = review.review.conflictedCopy {
                DisclosureGroup("Preserved conflicted copy · \(conflict.entries.count) songs") {
                    Text(conflict.title).font(.callout.weight(.semibold))
                    List(conflict.entries) { entry in MacRemoteSongPickerRow(model: model, track: entry.track) }
                        .frame(height: 120)
                }
            }
            if !review.review.unknownOperationIDs.isEmpty {
                MacRemotePlaylistNotice(message: "\(review.review.unknownOperationIDs.count) earlier changes still have an uncertain outcome. A recovery decision keeps their history; it cannot prove they did not reach Plex.")
            }
            if review.review.availableActions.contains(.rebase) {
                Text("Choose new edits against the Plex version. This does not replay the earlier batch.").font(.callout)
                Toggle("Rename the Plex version", isOn: $renames).disabled(working)
                if renames { TextField("New playlist name", text: $name).textFieldStyle(.roundedBorder).disabled(working) }
                if canAppendInReview {
                    Text("Select songs in the saved column to append them as new occurrences, in that column’s order.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("An earlier append is still uncertain. Appending replacement songs waits for its outcome; a reviewed rename remains available.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if working { ProgressView("Saving the playlist decision…").controlSize(.small) }
            if let message { MacRemotePlaylistNotice(message: message) }
            HStack {
                Button("Close", role: .cancel) { mounted = false; operation?.cancel(); dismiss() }
                if !MacRemotePlaylistUI.unsentSuffix(current).isEmpty {
                    Button("Discard Unsent…", role: .destructive) { confirmsDiscard = true }.disabled(working || !isCurrent)
                }
                Spacer()
                if review.review.availableActions.contains(.usePlex) {
                    Button("Use Plex Version…") { confirmsUsePlex = true }.buttonStyle(.glass).disabled(working || !isCurrent)
                }
                if review.review.availableActions.contains(.rebase) {
                    Button("Save New Edits") { resolve(.rebase(newIntents)) }.buttonStyle(.glassProminent)
                        .disabled(working || !isCurrent || newIntents.isEmpty || (renames && !MacRemotePlaylistUI.validTitle(name)))
                }
            }
        }
        .padding(26).frame(width: 660)
        .overlay(alignment: .bottomLeading) {
            if !isCurrent { Text("This review is out of date. Close it and prepare a new review.").font(.callout).padding(20) }
        }
        .onAppear { mounted = true; name = review.review.local.title }
        .onDisappear { mounted = false; operation?.cancel() }
        .onChange(of: model.remotePlaylistContext?.id) { _, _ in if !model.matchesRemotePlaylistContext(review.context) { mounted = false; operation?.cancel(); dismiss() } }
        .confirmationDialog("Use the reviewed Plex version?", isPresented: $confirmsUsePlex, titleVisibility: .visible) {
            Button("Use Plex Version") { resolve(.usePlex) }
            Button("Cancel", role: .cancel) { }
        } message: { Text("The saved pending copy and earlier dispatch evidence stay in recovery history. This does not undo an uncertain remote request.") }
        .confirmationDialog("Discard only unsent changes?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("Discard Unsent Changes", role: .destructive) { discard() }
            Button("Cancel", role: .cancel) { }
        } message: { Text("Only the unsent remainder is discarded. Confirmed steps and earlier uncertain changes stay in the saved history.") }
    }
    private func resolve(_ choice: PlaylistRecoveryChoice) {
        guard mounted, isCurrent, !working else { return }
        do { try choice.validate(scope: review.review.scope, remote: review.review.remote) }
        catch { message = "Choose a valid new edit plan. The playlist has not changed."; return }
        working = true; message = nil
        operation = Task { @MainActor in
            defer { working = false }
            do {
                guard mounted, isCurrent, !Task.isCancelled else { throw PlaylistRecoveryError.staleReview }
                let result = try await model.resolveRemotePlaylistRecovery(review, choice: choice)
                guard mounted, model.matchesRemotePlaylistContext(review.context), !Task.isCancelled else { return }
                if !result.newOperationIDs.isEmpty { try? await model.synchronizeRemotePlaylist(result.scope, context: review.context) }
                guard mounted, model.matchesRemotePlaylistContext(review.context), !Task.isCancelled else { return }
                dismiss()
            } catch is CancellationError { }
            catch { if mounted, model.matchesRemotePlaylistContext(review.context), !Task.isCancelled { message = MacRemotePlaylistUI.safeMessage(error) + " Close this sheet and prepare a new review before another decision." } }
        }
    }
    private var canAppendInReview: Bool {
        let unknown = Set(review.review.unknownOperationIDs)
        return !(current?.journal ?? []).contains { record in
            unknown.contains(record.id) && record.attempts.contains { attempt in
                guard [.dispatching, .uncertain, .verifying].contains(attempt.state) else { return false }
                if case .append = attempt.request.command { return true }
                return false
            }
        }
    }
    private func discard() {
        let ids = MacRemotePlaylistUI.unsentSuffix(current)
        guard mounted, isCurrent, !working, !ids.isEmpty else { return }
        working = true; message = nil
        operation = Task { @MainActor in
            defer { working = false }
            do {
                guard mounted, isCurrent, !Task.isCancelled, MacRemotePlaylistUI.unsentSuffix(current) == ids else { throw PlaylistRecoveryError.staleReview }
                _ = try await model.discardUnsentRemotePlaylistChanges(review.review.scope, operationIDs: ids, expectedRevision: review.review.expectedRevision, context: review.context)
                guard mounted, model.matchesRemotePlaylistContext(review.context), !Task.isCancelled else { return }
                dismiss()
            } catch is CancellationError { }
            catch { if mounted, model.matchesRemotePlaylistContext(review.context), !Task.isCancelled { message = MacRemotePlaylistUI.safeMessage(error) } }
        }
    }
}

struct MacRemotePlaylistStatus: View {
    let presentation: MacRemotePlaylistPresentation
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(MacRemotePlaylistUI.statusTitle(presentation), systemImage: MacRemotePlaylistUI.statusSymbol(presentation))
                .font(.callout.weight(.semibold))
            Text(MacRemotePlaylistUI.statusDetail(presentation)).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }
}
private struct MacRemotePlaylistNotice: View {
    let message: String
    var body: some View {
        Label(message, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("remote-playlist-message")
    }
}

/// Presentation helpers never create authorization, dispatch a request, or infer remote provenance.
@MainActor
enum MacRemotePlaylistUI {
    static func presentation(_ model: MacAppModel, scope: PlaylistMutationScope,
                             context: MacRemotePlaylistContext) -> MacRemotePlaylistPresentation? {
        model.remotePlaylistPresentations.first { $0.context == context && ($0.scope == scope || $0.document?.acknowledged?.scope == scope) }
    }
    static func validTitle(_ value: String) -> Bool {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && text.count <= 200 && text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }
    static func activeJournal(_ value: MacRemotePlaylistPresentation?) -> [PlaylistMutationRecord] {
        guard let value, let document = value.document else { return [] }
        return value.journal.filter { $0.status != .cancelled && !document.quarantinedOperationIDs.contains($0.id) }
    }
    static func canEdit(_ value: MacRemotePlaylistPresentation?) -> Bool {
        guard let value, value.canEdit, value.commandState == nil else { return false }
        return !activeJournal(value).contains { [.dispatching, .uncertain, .verifying, .conflicted, .failed].contains($0.status) }
    }
    static func undoCandidate(_ value: MacRemotePlaylistPresentation?) -> PlaylistMutationRecord? {
        guard let last = activeJournal(value).last, last.compensationIDs.isEmpty, !last.undoRequested,
              [.pending, .retryable, .applied].contains(last.status) else { return nil }
        if last.status == .applied, case .delete = last.intent { return nil }
        return last
    }
    private static func unresolvedCandidate(_ value: MacRemotePlaylistPresentation?) -> PlaylistMutationRecord? {
        guard let first = activeJournal(value).first(where: { $0.status != .applied }),
              let attempt = first.attempts.last, attempt.step == first.confirmedSteps,
              [.dispatching, .uncertain, .verifying].contains(attempt.state) else { return nil }
        return first
    }
    static func hasKnownRemoteIdentity(_ value: MacRemotePlaylistPresentation?) -> Bool {
        guard let value, let document = value.document else { return false }
        if document.acknowledged != nil { return true }
        if case .playlist = document.scope.target { return true }
        return value.journal.contains { record in
            !document.quarantinedOperationIDs.contains(record.id) && record.attempts.contains { attempt in
                if case .create = attempt.request.command, let key = attempt.receipt?.createdPlaylistKey {
                    return PlaylistMutationScope.safeID(key)
                }
                return false
            }
        }
    }
    static func checkCandidate(_ value: MacRemotePlaylistPresentation?) -> PlaylistMutationRecord? {
        hasKnownRemoteIdentity(value) ? unresolvedCandidate(value) : nil
    }
    static func canSynchronize(_ value: MacRemotePlaylistPresentation?) -> Bool {
        guard let value, value.commandState == nil, value.readState != .loading,
              let first = activeJournal(value).first(where: { $0.status != .applied }) else { return false }
        return [.pending, .retryable].contains(first.status)
    }
    static func unsentSuffix(_ value: MacRemotePlaylistPresentation?) -> [UUID] {
        let active = activeJournal(value).filter { $0.status != .applied }
        var ids: [UUID] = []
        for record in active.reversed() {
            guard record.attempts.allSatisfy({ $0.state == .confirmed || ($0.state == .notSent && $0.receipt == nil) }) else { break }
            ids.insert(record.id, at: 0)
        }
        return ids
    }
    static func syncAccepted(_ model: MacAppModel, receipt: MacRemotePlaylistCommandReceipt) async throws {
        guard !Task.isCancelled, model.matchesRemotePlaylistContext(receipt.context),
              canSynchronize(presentation(model, scope: receipt.scope, context: receipt.context)) else { return }
        try await model.synchronizeRemotePlaylist(receipt.scope, context: receipt.context)
    }
    static func statusTitle(_ value: MacRemotePlaylistPresentation) -> String {
        if let command = value.commandState {
            return switch command {
            case .saving: "Saving on this Mac…"
            case .undoing: "Saving Undo…"
            case .synchronizing: "Checking synchronization…"
            case .checking: "Checking the uncertain outcome…"
            case .reviewing: "Preparing a recovery review…"
            case .resolving: "Saving the recovery decision…"
            }
        }
        let journal = activeJournal(value)
        if unresolvedCandidate(value) != nil, !hasKnownRemoteIdentity(value) { return "Plex identity is unconfirmed" }
        if checkCandidate(value) != nil { return "Outcome needs checking" }
        if value.document?.conflictedCopy != nil || journal.contains(where: { [.conflicted, .failed].contains($0.status) }) { return "Saved copy needs attention" }
        if value.document?.projection.isDeleted == true { return "Playlist deletion saved" }
        if journal.contains(where: { [.pending, .retryable].contains($0.status) }) { return "Saved on this Mac · Waiting for Plex" }
        return switch value.readState {
        case .loading: "Reading from Plex…"
        case .notVisible: "Plex playlist is not visible"
        case .unavailable(.readOnly): "Read-only Plex playlist"
        case .unavailable: "Plex is unavailable"
        case .savedLocally: "Saved playlist copy"
        case .pendingChanges: "Saved changes retained"
        case .current: "Plex version checked"
        }
    }
    static func statusSymbol(_ value: MacRemotePlaylistPresentation) -> String {
        if unresolvedCandidate(value) != nil { return "questionmark.circle" }
        if value.document?.conflictedCopy != nil { return "exclamationmark.triangle" }
        return canSynchronize(value) ? "clock" : "music.note.list"
    }
    static func statusDetail(_ value: MacRemotePlaylistPresentation) -> String {
        let active = activeJournal(value).filter { $0.status != .applied }
        if unresolvedCandidate(value) != nil, !hasKnownRemoteIdentity(value) {
            return "Plex may have created this playlist, but no confirmed identity is available to check or review. The saved draft is kept and the create request will not be replayed. Inspect Plex before making a separate new playlist."
        }
        if let first = active.first, first.confirmedSteps > 0 {
            return "\(first.confirmedSteps) of \(first.steps.count) steps confirmed. The remaining changes are saved; this is not full batch completion."
        }
        if checkCandidate(value) != nil { return "Check reads Plex without sending the change again. A lost reply does not prove the change failed." }
        if value.document?.acknowledgedMissing == true || value.readState == .notVisible { return "The retained copy is kept. An unavailable read is not proof that deletion succeeded." }
        if value.document?.conflictedCopy != nil { return "Review the current Plex version before choosing new edits. Your saved copy and dispatch history are retained." }
        if value.readState == .loading { return "Editing waits for a complete, current playlist read." }
        if case .unavailable(.readOnly) = value.readState { return "Plex does not allow editing this playlist. Its loaded server occurrences remain available to browse and play; a loaded count does not prove a complete read." }
        if !active.isEmpty { return "Local saving and remote application are separate. Sync saved changes explicitly when Plex is available." }
        return "Song order and each repeated occurrence have separate identities. Songs and protected downloads remain untouched by playlist edits."
    }
    static func outcomeMessage(_ result: PlaylistOutcomeCheck) -> String {
        switch result {
        case .nothingToCheck: "There is no uncertain change to check."
        case .confirmed(_, let remaining): remaining == 0 ? "The checked change is confirmed." : "The checked step is confirmed; \(remaining) steps remain. Choose Sync Saved Changes to continue."
        case .stillUnknown: "The outcome is still uncertain. The saved change will not be blindly replayed."
        case .unavailable: "Plex could not provide a complete outcome check. The saved changes are retained."
        }
    }
    static func safeMessage(_ error: any Error) -> String {
        if let error = error as? MacRemotePlaylistError { return error.errorDescription ?? "This playlist action is unavailable." }
        if let error = error as? PlaylistMutationError {
            return switch error {
            case .busy: "Another playlist action is running. Wait for it to finish before trying again."
            case .readOnly: "This playlist is read-only, smart, or waiting for a complete read. Its saved content is kept."
            case .missingOccurrence: "The selected occurrence or move anchor changed. Choose the songs again."
            case .undoNeedsResolution: "Undo needs a recovery review before it can change this playlist."
            case .sessionChanged: "The Plex person or library changed. Saved changes remain with their original playlist."
            case .incompleteSnapshot: "Plex did not provide a complete playlist read. No partial edit was saved."
            default: "This playlist action could not be saved. Reload the playlist and review its current state."
            }
        }
        if let error = error as? PlaylistRecoveryError {
            return switch error {
            case .staleReview: "The playlist or review changed. Prepare a fresh recovery review."
            case .ambiguousWrite: "An earlier write has an uncertain outcome. Check it before choosing a new edit plan."
            case .unknownCreate: "Plex may have created this playlist, but its identity is unconfirmed. No create request will be replayed. Inspect Plex before making a separate new playlist."
            case .sessionChanged: "The selected person changed. The saved copy is kept with its original person."
            default: "This recovery choice is unavailable. The saved copy and earlier dispatch evidence are kept."
            }
        }
        return "This playlist action could not finish. Your saved changes are retained; check the playlist state before retrying."
    }
}
