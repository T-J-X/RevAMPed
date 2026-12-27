import SwiftUI
import DesignSystem
import LibraryStore
import RevAMPedDomain

struct LocalPlaylistDetailView: View {
    let model: LocalCollectionModel
    let playlistID: UUID
    let play: @MainActor ([Track], Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<String> = []
    @State private var editMode = EditMode.inactive
    @State private var addsTracks = false
    @State private var renamesPlaylist = false
    @State private var confirmsDelete = false
    @State private var exportsFile = false
    @State private var backup: CollectionBackupDocument?

    var body: some View {
        VStack(spacing: 0) {
            if let playlist = model.playlist(playlistID) {
                List(selection: $selection) {
                    LocalPlaylistHeader(playlist: playlist, play: play)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                    if let error = model.error { CollectionErrorRow(message: error) }
                    if playlist.entries.isEmpty {
                        CollectionEmptyRow(title: "Every mix starts somewhere.", message: "Add music from your cached library. You can add a favourite again whenever it belongs in the sequence.")
                    }
                    ForEach(playlist.entries) { entry in
                        PlaylistOccurrenceRow(entry: entry, position: model.playlistPositions[playlistID]?[entry.id] ?? 0, isEditing: editMode.isEditing) {
                            guard let current = model.playlist(playlistID),
                                  let index = current.entries.firstIndex(where: { $0.id == entry.id }) else { return }
                            play(current.entries.map(\.track), index)
                        }
                        .tag(entry.id)
                        .contextMenu {
                            Button("Move to start", systemImage: "arrow.up.to.line") {
                                Task { await model.move([entry.id], in: playlistID, after: nil) }
                            }
                            .disabled(!model.canEdit)
                            Button("Move to end", systemImage: "arrow.down.to.line") {
                                let anchor = playlist.entries.last { $0.id != entry.id }?.id
                                Task { await model.move([entry.id], in: playlistID, after: anchor) }
                            }
                            .disabled(!model.canEdit)
                            Button("Remove from playlist", systemImage: "minus.circle", role: .destructive) {
                                Task { await model.remove([entry.id], from: playlistID) }
                            }
                            .disabled(!model.canEdit)
                        }
                        .deleteDisabled(!model.canEdit)
                        .moveDisabled(!model.canEdit)
                    }
                    .onDelete { offsets in
                        let ids = Set(offsets.compactMap { playlist.entries.indices.contains($0) ? playlist.entries[$0].id : nil })
                        Task { await model.remove(ids, from: playlistID) }
                    }
                    .onMove { offsets, destination in
                        let ids = Set(offsets.compactMap { playlist.entries.indices.contains($0) ? playlist.entries[$0].id : nil })
                        let remaining = playlist.entries.filter { !ids.contains($0.id) }
                        let insertion = destination - offsets.count { $0 < destination }
                        let anchor = insertion > 0 && insertion <= remaining.count ? remaining[insertion - 1].id : nil
                        Task { await model.move(ids, in: playlistID, after: anchor) }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.editMode, $editMode)
                .navigationTitle(playlist.title)
                .safeAreaInset(edge: .bottom) {
                    if editMode.isEditing && !selection.isEmpty {
                        CollectionSelectionBar(count: selection.count, isEnabled: model.canEdit) {
                            Task { if await model.move(selection, in: playlistID, after: nil) { selection = [] } }
                        } moveToEnd: {
                            let anchor = playlist.entries.last { !selection.contains($0.id) }?.id
                            Task { if await model.move(selection, in: playlistID, after: anchor) { selection = [] } }
                        } remove: {
                            Task { if await model.remove(selection, from: playlistID) { selection = [] } }
                        }
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Add music", systemImage: "plus") { addsTracks = true }.disabled(!model.canEdit)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button(editMode.isEditing ? "Finish selecting" : "Select and reorder", systemImage: "checkmark.circle") {
                                editMode = editMode.isEditing ? .inactive : .active
                                selection = []
                            }
                            if editMode.isEditing {
                                Button("Select all", systemImage: "checkmark.circle.fill") { selection = Set(playlist.entries.map(\.id)) }
                                Button("Deselect all", systemImage: "circle") { selection = [] }
                            }
                            Button("Rename", systemImage: "pencil") { renamesPlaylist = true }
                            Button("Undo last change", systemImage: "arrow.uturn.backward") {
                                selection = []
                                Task { await model.undo(playlistID) }
                            }
                            .disabled(!model.undoablePlaylistIDs.contains(playlistID))
                            Button("Export JSON backup", systemImage: "square.and.arrow.up") {
                                Task {
                                    if let data = await model.export(playlistID) { backup = .init(data: data); exportsFile = true }
                                }
                            }
                            Button("Delete local playlist", systemImage: "trash", role: .destructive) { confirmsDelete = true }
                        } label: {
                            Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44)
                        }
                        .disabled(!model.canEdit)
                        .accessibilityLabel("Playlist actions")
                    }
                }
                .sheet(isPresented: $addsTracks) { CollectionTrackPicker(model: model, playlistID: playlistID) }
                .sheet(isPresented: $renamesPlaylist) {
                    CollectionNameView(title: "Rename playlist", initialName: playlist.title, model: model) {
                        await model.rename(playlistID, title: $0)
                    }
                }
                .fileExporter(isPresented: $exportsFile, document: backup, contentType: .json, defaultFilename: "RevAMPed Playlist") { result in
                    if case .failure = result { model.error = String(localized: "The backup could not be exported. Your playlist is still saved on this device.") }
                }
                .confirmationDialog("Delete this local playlist?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                    Button("Delete playlist", role: .destructive) {
                        Task { if await model.delete(playlistID) { dismiss() } }
                    }
                } message: {
                    Text("This removes the playlist from this device. Music files and Plex playlists stay unchanged. You can undo the change from Your collection.")
                }
                .onChange(of: playlist.entries) { _, entries in selection.formIntersection(entries.map(\.id)) }
            } else {
                ContentUnavailableView("Playlist removed", systemImage: "music.note.list", description: Text("Your music is unchanged. Return to your collection to undo its latest change."))
            }
        }
        .background { PrismBackground() }
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LocalPlaylistHeader: View {
    let playlist: LocalPlaylist
    let play: @MainActor ([Track], Int) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            CollectionGlyph(symbol: "music.note.list", color: Prism.orchid)
            Text(playlist.title).font(.largeTitle.bold()).fontDesign(.rounded)
            Text("\(playlist.entries.count) tracks · On this device")
                .font(.subheadline).foregroundStyle(.secondary)
            Text("Not synced to Plex").font(.caption).foregroundStyle(.secondary)
            Button("Play playlist", systemImage: "play.fill") {
                play(playlist.entries.map(\.track), 0)
            }
            .buttonStyle(.glassProminent).controlSize(.large).tint(Prism.orchid)
            .disabled(playlist.entries.isEmpty)
        }
        .padding(.vertical, 20)
    }
}

private struct PlaylistOccurrenceRow: View {
    var labels = SongLabelSettings()
    let entry: PlaylistEntry
    let position: Int
    let isEditing: Bool
    let play: () -> Void
    var body: some View {
        HStack {
            if isEditing {
                Text((position + 1).formatted()).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityLabel("Track \(position + 1)")
                CollectionTrackText(track: entry.track)
            } else {
                Button(action: play) {
                    HStack(spacing: 14) {
                        Text((position + 1).formatted()).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        CollectionTrackText(track: entry.track)
                        Image(systemName: "play.fill").font(.caption).foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play track \(position + 1), \(entry.track.title), \(entry.track.artist)")
                .accessibilityValue(Text(verbatim: labels.line(for: entry.track).spoken))
            }
        }
    }
}

private struct CollectionSelectionBar: View {
    let count: Int
    let isEnabled: Bool
    let moveToStart: () -> Void
    let moveToEnd: () -> Void
    let remove: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(spacing: 16))
        VStack(spacing: 12) {
            Text("\(count) selected").font(.subheadline.weight(.semibold))
            layout {
                Menu("Move", systemImage: "arrow.up.arrow.down") {
                    Button("To start", systemImage: "arrow.up.to.line", action: moveToStart)
                    Button("To end", systemImage: "arrow.down.to.line", action: moveToEnd)
                }
                .frame(maxWidth: .infinity)
                Button("Remove", systemImage: "minus.circle", role: .destructive, action: remove)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass).controlSize(.large)
        }
        .disabled(!isEnabled)
        .padding()
        .frame(maxWidth: .infinity)
        .background(.background)
    }
}

struct CollectionTrackPicker: View {
    let model: LocalCollectionModel
    let playlistID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [Track] = []
    @State private var staged: [QueueEntry] = []
    @State private var counts: [MediaID: Int] = [:]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        CollectionSequenceEditor(entries: $staged)
                    } label: {
                        Label("Review order · \(staged.count) tracks", systemImage: "list.number")
                            .font(.headline).padding(.vertical, 8)
                    }
                    .disabled(staged.isEmpty)
                } footer: { Text("Tap + to add a track. Tap again to add another occurrence. Nothing is saved until you tap Add.") }
                if let error = model.error { CollectionErrorRow(message: error) }
                Section("Cached music") {
                    ForEach(results) { track in
                        HStack(spacing: 12) {
                            CollectionTrackText(track: track)
                            if let count = counts[track.id] { Text(count.formatted()).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                            Button {
                                staged.append(.init(track: track))
                            } label: {
                                Image(systemName: "plus.circle.fill")
                                    .font(.title2).foregroundStyle(Prism.orchid)
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Add \(track.title)")
                            .accessibilityHint("Adds another occurrence each time")
                        }
                    }
                    if results.isEmpty {
                        ContentUnavailableView("No matching cached music", systemImage: "magnifyingglass", description: Text("Load music in Library to make it available here, or try another search."))
                    }
                }
            }
            .navigationTitle("Add music").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Track, artist or album")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add \(staged.count)") {
                        Task { if await model.append(staged.map(\.track), to: playlistID) { dismiss() } }
                    }
                    .disabled(staged.isEmpty || !model.canEdit)
                }
            }
            .task(id: CollectionSearch(tracks: model.tracks, query: query)) {
                let filtered = await CollectionSearch.match(model.tracks, query: query)
                guard !Task.isCancelled else { return }
                results = filtered
            }
            .onChange(of: staged) { _, entries in counts = entries.reduce(into: [:]) { $0[$1.track.id, default: 0] += 1 } }
        }
    }
}

private struct CollectionSequenceEditor: View {
    @Binding var entries: [QueueEntry]
    var body: some View {
        List {
            Section {
                ForEach(entries) { entry in CollectionTrackText(track: entry.track) }
                    .onDelete { entries.remove(atOffsets: $0) }
                    .onMove { entries.move(fromOffsets: $0, toOffset: $1) }
            } footer: { Text("This is your draft. Repeated tracks stay separate, and your playlist changes only when you tap Add.") }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Review order").navigationBarTitleDisplayMode(.inline)
    }
}

private struct CollectionSearch: Hashable {
    let tracks: [Track]
    let query: String
    @concurrent static func match(_ tracks: [Track], query: String) async -> [Track] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return tracks }
        return tracks.filter {
            $0.title.localizedStandardContains(trimmed) || $0.artist.localizedStandardContains(trimmed) || $0.album.localizedStandardContains(trimmed)
        }
    }
}

/// Captured once by the initiating action. Preview occurrences are independent of saved playlist entries.
struct LocalPlaylistAdditionRequest: Identifiable, Sendable {
    let id = UUID()
    let account: String
    let accountSessionID: UUID
    let tracks: [Track]
    let preview: [QueueEntry]
    let isAccountScoped: Bool

    init(account: String, accountSessionID: UUID, tracks: [Track]) {
        self.account = account
        self.accountSessionID = accountSessionID
        self.tracks = tracks
        preview = tracks.map { QueueEntry(track: $0) }
        isAccountScoped = !tracks.isEmpty && tracks.allSatisfy { $0.id.account == account }
    }
}

/// The same destination sheet can receive a song, an authored album sequence or a playlist snapshot.
struct AddTracksToLocalPlaylistView: View {
    let model: LocalCollectionModel
    let request: LocalPlaylistAdditionRequest
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var destinations: [LocalPlaylistAdditionDestination] = []
    @State private var isSearching = true
    @State private var createsPlaylist = false
    @State private var newPlaylistTitle = ""
    @State private var isSubmitting = false
    @State private var pendingDuplicates: LocalPlaylistAdditionOverlap?
    @State private var retryAttempt: LocalPlaylistAdditionAttempt?
    @State private var errorMessage: String?
    @State private var receipt: LocalPlaylistAdditionReceipt?
    @State private var saveTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            content
            .navigationTitle("Add to playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if receipt == nil {
                        Button("Cancel") { dismiss() }.disabled(isSubmitting)
                    } else {
                        Button("Done") { dismiss() }
                    }
                }
            }
        }
        .background { PrismBackground() }
        .tint(Prism.orchid)
        .interactiveDismissDisabled(isSubmitting)
        .confirmationDialog("Some tracks are already here", item: $pendingDuplicates, titleVisibility: .visible) { overlap in
            Button("Add again") { submit(.existing(overlap.id, policy: .addAgain)) }
            Button("Skip existing") { submit(.existing(overlap.id, policy: .skipExisting)) }
            Button("Cancel", role: .cancel) {}
        } message: { overlap in
            Text("\(overlap.count) of these tracks are already in “\(overlap.title)”. Add another occurrence of each, or add only tracks that are not already in this playlist.")
        }
        .onChange(of: model.accountSessionID, initial: true) { _, session in
            guard session != request.accountSessionID else { return }
            saveTask?.cancel()
            destinations = []; newPlaylistTitle = ""; pendingDuplicates = nil
            retryAttempt = nil; receipt = nil; errorMessage = nil
            dismiss()
        }
        .onDisappear { saveTask?.cancel() }
    }

    private var contextIsCurrent: Bool {
        request.isAccountScoped && model.account == request.account
            && model.accountSessionID == request.accountSessionID
    }

    private var canSubmit: Bool { contextIsCurrent && model.canEdit && !isSubmitting }

    @ViewBuilder private var content: some View {
        if !contextIsCurrent {
            ContentUnavailableView("This music belongs to another profile", systemImage: "person.crop.circle", description: Text("Close this sheet and choose music from your active profile."))
        } else if let receipt {
            LocalPlaylistAdditionConfirmation(receipt: receipt)
        } else {
            destinationList
        }
    }

    private var destinationList: some View {
        List {
            LocalPlaylistAdditionHeader(entries: request.preview)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            operationStatus
            if let message = errorMessage ?? model.error {
                LocalPlaylistAdditionFailure(message: message, canRetry: retryAttempt != nil && canSubmit) {
                    if let retryAttempt { submit(retryAttempt) }
                }
            }
            LocalPlaylistAdditionCreation(
                isExpanded: $createsPlaylist, title: $newPlaylistTitle, isEnabled: canSubmit
            ) { submit(.create) }
            destinationSection
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .searchable(text: $query, prompt: "Search your local playlists")
        .task(id: LocalPlaylistAdditionSearch(account: request.account, playlists: model.playlists, query: query)) {
            isSearching = true
            let matches = await LocalPlaylistAdditionSearch.match(model.playlists, account: request.account, query: query)
            guard !Task.isCancelled, contextIsCurrent else { return }
            destinations = matches
            isSearching = false
        }
    }

    @ViewBuilder private var operationStatus: some View {
        if model.isLoading { ProgressView("Opening your playlists…") }
        if isSubmitting {
            ProgressView("Saving on this device…")
                .accessibilityIdentifier("playlist.add.progress")
        } else if model.isWorking {
            ProgressView("Finishing another playlist change…")
        }
    }

    private var destinationSection: some View {
        Section {
            ForEach(destinations) { destination in
                LocalPlaylistAdditionDestinationRow(destination: destination, isEnabled: canSubmit) {
                    submit(.existing(destination.id, policy: nil))
                }
            }
            if isSearching && !model.isLoading {
                ProgressView("Finding your playlists…")
            } else if destinations.isEmpty && !model.isLoading {
                LocalPlaylistAdditionEmpty(hasPlaylists: !model.playlists.isEmpty, query: query)
            }
        } header: {
            Text("Your playlists")
        } footer: {
            Text("On this device · Not synced to Plex. Smart collections generate their own music and are not destinations here.")
        }
    }

    private func submit(_ attempt: LocalPlaylistAdditionAttempt) {
        guard canSubmit else { return }
        isSubmitting = true
        errorMessage = nil
        saveTask = Task { @MainActor in
            defer { isSubmitting = false; saveTask = nil }
            guard !Task.isCancelled, contextIsCurrent else { return }
            switch attempt {
            case .create:
                let title = newPlaylistTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return }
                let created = await model.create(title: title, tracks: request.tracks, expectedAccountSessionID: request.accountSessionID)
                guard !Task.isCancelled, contextIsCurrent else { return }
                if let created {
                    receipt = .init(title: created.title, addedCount: request.tracks.count, skippedCount: 0, wasCreated: true)
                } else {
                    reportFailure(attempt)
                }
            case .existing(let id, let policy):
                guard let destination = model.playlist(id), destination.account == request.account else {
                    errorMessage = String(localized: "This local playlist is no longer available. Choose another destination; your music has not changed.")
                    retryAttempt = nil
                    return
                }
                let existing = Set(destination.entries.map(\.track.id))
                let overlappingCount = request.tracks.count { existing.contains($0.id) }
                if policy == nil && overlappingCount > 0 {
                    pendingDuplicates = .init(id: id, title: destination.title, count: overlappingCount)
                    return
                }
                let tracks = (policy ?? .addAgain).tracksToAdd(request.tracks, existing: existing)
                if tracks.isEmpty {
                    receipt = .init(title: destination.title, addedCount: 0, skippedCount: request.tracks.count, wasCreated: false)
                    return
                }
                let added = await model.append(tracks, to: id, expectedAccountSessionID: request.accountSessionID)
                guard !Task.isCancelled, contextIsCurrent else { return }
                if added {
                    receipt = .init(title: destination.title, addedCount: tracks.count,
                                    skippedCount: request.tracks.count - tracks.count, wasCreated: false)
                } else {
                    reportFailure(attempt)
                }
            }
        }
    }

    private func reportFailure(_ attempt: LocalPlaylistAdditionAttempt) {
        retryAttempt = attempt
        errorMessage = model.error ?? String(localized: "The tracks could not be added. Your saved playlist is unchanged. Try again when local storage is available.")
    }
}

private enum LocalPlaylistAdditionAttempt { case create, existing(UUID, policy: LocalPlaylistAdditionDuplicatePolicy?) }
private struct LocalPlaylistAdditionOverlap { let id: UUID; let title: String; let count: Int }
private struct LocalPlaylistAdditionReceipt { let title: String; let addedCount: Int; let skippedCount: Int; let wasCreated: Bool }
private struct LocalPlaylistAdditionDestination: Identifiable, Sendable {
    let id: UUID
    let title: String
    let count: Int
}

private struct LocalPlaylistAdditionSearch: Hashable {
    let account: String
    let playlists: [LocalPlaylist]
    let query: String

    @concurrent static func match(_ playlists: [LocalPlaylist], account: String, query: String) async -> [LocalPlaylistAdditionDestination] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return playlists.compactMap { playlist in
            guard playlist.account == account, trimmed.isEmpty || playlist.title.localizedStandardContains(trimmed) else { return nil }
            return .init(id: playlist.id, title: playlist.title, count: playlist.entries.count)
        }
    }
}

private struct LocalPlaylistAdditionHeader: View {
    let entries: [QueueEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                if entries.count == 1 { Text("Add this track") }
                else { Text("Add these tracks") }
            } icon: {
                Image(systemName: "text.badge.plus")
            }
                .font(.title2.weight(.semibold)).foregroundStyle(Prism.orchid)
            if entries.count == 1, let entry = entries.first {
                CollectionTrackText(track: entry.track)
            } else {
                DisclosureGroup("Review \(entries.count) tracks in order") {
                    ForEach(entries) { entry in CollectionTrackText(track: entry.track).padding(.vertical, 4) }
                }
            }
            Text("Choose a playlist on this device, or make a new one. Repeated tracks stay separate.")
                .font(.subheadline).foregroundStyle(Prism.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 8)
    }
}

private struct LocalPlaylistAdditionCreation: View {
    @Binding var isExpanded: Bool
    @Binding var title: String
    let isEnabled: Bool
    let create: () -> Void

    var body: some View {
        Section {
            if isExpanded {
                TextField("Playlist name", text: $title)
                    .textInputAutocapitalization(.sentences).submitLabel(.done)
                    .accessibilityIdentifier("playlist.add.name")
                    .disabled(!isEnabled)
                    .onSubmit { if isEnabled && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { create() } }
                Button("Create playlist and add music", systemImage: "plus") { create() }
                    .buttonStyle(.glassProminent)
                    .disabled(!isEnabled || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("playlist.add.create")
                Button("Choose an existing playlist") { isExpanded = false }
                    .disabled(!isEnabled)
            } else {
                Button("New playlist", systemImage: "plus") { isExpanded = true }
                    .disabled(!isEnabled)
                    .accessibilityIdentifier("playlist.add.new")
            }
        }
    }
}

private struct LocalPlaylistAdditionDestinationRow: View {
    let destination: LocalPlaylistAdditionDestination
    let isEnabled: Bool
    let add: () -> Void

    var body: some View {
        Button(action: add) {
            HStack(spacing: 14) {
                Image(systemName: "music.note.list")
                    .font(.title3).foregroundStyle(Prism.orchid)
                    .frame(width: 40, height: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(destination.title).font(.headline).foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Group {
                        if destination.count == 1 { Text("1 track · On this device") }
                        else { Text("\(destination.count) tracks · On this device") }
                    }
                        .font(.subheadline).foregroundStyle(Prism.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "plus.circle").font(.title3).foregroundStyle(Prism.orchid)
            }
            .frame(minHeight: 44).contentShape(.rect)
        }
        .disabled(!isEnabled)
        .accessibilityLabel(destination.count == 1
            ? Text("Add to \(destination.title), 1 track, on this device")
            : Text("Add to \(destination.title), \(destination.count) tracks, on this device"))
        .accessibilityHint("Keeps the incoming order. You can choose how to handle tracks already in this playlist.")
        .accessibilityIdentifier("playlist.add.destination.\(destination.id.uuidString)")
    }
}

private struct LocalPlaylistAdditionEmpty: View {
    let hasPlaylists: Bool
    let query: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if hasPlaylists && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Label("No matching playlists", systemImage: "magnifyingglass").font(.headline)
                Text("Try another name, or create a new local playlist.").foregroundStyle(Prism.secondaryText)
            } else {
                Label("Start a new mix", systemImage: "music.note.list").font(.headline)
                Text("Give your first playlist a name above. These tracks will be saved together on this device.").foregroundStyle(Prism.secondaryText)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 8)
    }
}

private struct LocalPlaylistAdditionFailure: View {
    let message: String
    let canRetry: Bool
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(message, systemImage: "exclamationmark.triangle")
                .fixedSize(horizontal: false, vertical: true)
            if canRetry { Button("Try again", systemImage: "arrow.clockwise", action: retry).buttonStyle(.glass) }
        }
        .accessibilityIdentifier("playlist.add.error")
    }
}

private struct LocalPlaylistAdditionConfirmation: View {
    let receipt: LocalPlaylistAdditionReceipt

    var body: some View {
        ScrollView {
        VStack(spacing: 18) {
            Image(systemName: receipt.addedCount == 0 ? "checkmark.circle" : "checkmark.circle.fill")
                .font(.system(size: 56)).foregroundStyle(Prism.orchid).accessibilityHidden(true)
            if receipt.addedCount == 0 {
                Text("Already in your playlist").font(.title2.weight(.semibold))
                Text("No tracks were added to “\(receipt.title)”. Your saved order is unchanged.")
            } else {
                if receipt.wasCreated { Text("Playlist created").font(.title2.weight(.semibold)) }
                else { Text("Added to playlist").font(.title2.weight(.semibold)) }
                if receipt.addedCount == 1 { Text("1 track added to “\(receipt.title)”.") }
                else { Text("\(receipt.addedCount) tracks added to “\(receipt.title)” in order.") }
            }
            if receipt.skippedCount > 0 { Text("\(receipt.skippedCount) existing tracks skipped.").foregroundStyle(Prism.secondaryText) }
            Text("On this device · Not synced to Plex").font(.subheadline).foregroundStyle(Prism.secondaryText)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(28)
        .frame(maxWidth: 600)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("playlist.add.success")
        }
    }
}

/// A queue snapshot is intentionally separate from future queue changes and playlist edits.
struct SaveQueueCollectionView: View {
    let model: LocalCollectionModel
    let tracks: [Track]
    var source: CollectionSnapshotSource = .queue
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var preview: [QueueEntry] = []
    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Playlist name", text: $name)
                } footer: {
                    Text(source.explanation)
                }
                if let error = model.error { CollectionErrorRow(message: error) }
                Section("Exact order · \(preview.count) tracks") {
                    ForEach(preview) { entry in CollectionTrackText(track: entry.track) }
                }
            }
            .navigationTitle(Text(source.title)).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task { if await model.createFromQueue(preview.map(\.track), title: name) != nil { dismiss() } }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || preview.isEmpty || !model.canEdit)
                }
            }
            .task { if preview.isEmpty { preview = tracks.map { .init(track: $0) } } }
            .onChange(of: model.account) { _, _ in dismiss() }
        }
    }
}

enum CollectionSnapshotSource {
    case queue, smartCollection
    var title: LocalizedStringResource {
        switch self {
        case .queue: "Save queue"
        case .smartCollection: "Save matching tracks"
        }
    }
    var explanation: LocalizedStringResource {
        switch self {
        case .queue: "Saves the displayed queue order, including repeated tracks, as a new playlist on this device. Not synced to Plex."
        case .smartCollection: "Saves these matching tracks as a fixed playlist on this device. Future rule results do not change this snapshot. Not synced to Plex."
        }
    }
}
