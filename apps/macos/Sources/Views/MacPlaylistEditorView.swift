import AppKit
import SwiftUI
import Observation
import LibraryStore
import RevAMPedDomain
import UniformTypeIdentifiers

@MainActor @Observable
final class MacPlaylistPresentation {
    var request: MacPlaylistRequest?
    var songMix: MacSongMixPresentation?
    var downloadRemoval: MacDownloadRemoval?

    func presentAdd(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        request = MacPlaylistRequest(purpose: .add(tracks))
    }

    /// Capture device admission at the user action; historical Plex presentation stays compatible.
    @discardableResult
    func presentAdd(_ tracks: [Track], model: MacAppModel) -> Bool {
        guard !tracks.isEmpty else { return false }
        if model.isUsingDeviceLibrary {
            guard let addition = MacDevicePlaylistAdditionRequest(model: model, tracks: tracks) else { return false }
            presentAdd(addition)
        } else {
            presentAdd(tracks)
        }
        return true
    }

    func presentAdd(_ addition: MacDevicePlaylistAdditionRequest) {
        request = MacPlaylistRequest(purpose: .deviceAdd(addition))
    }

    /// The model captures the selected Plex person and complete batch at the original action.
    func presentAdd(_ addition: MacRemotePlaylistAdditionRequest) {
        request = MacPlaylistRequest(purpose: .remoteAdd(addition))
    }

    func presentSaveQueue(_ addition: MacRemotePlaylistAdditionRequest, suggestedTitle: String = "") {
        request = MacPlaylistRequest(purpose: .remoteSaveQueue(addition, suggestedTitle))
    }

    func presentRemoteCreate(context: MacRemotePlaylistContext,
                             addition: MacRemotePlaylistAdditionRequest? = nil, suggestedTitle: String = "") {
        guard addition == nil || addition?.context == context else { return }
        request = MacPlaylistRequest(purpose: .remoteCreate(context, addition, suggestedTitle))
    }

    /// The caller supplies the full authoritative queue order; this only opens an editable draft.
    @discardableResult
    func presentSaveQueue(_ tracks: [Track], model: MacAppModel, suggestedTitle: String = "") -> Bool {
        guard !tracks.isEmpty else { return false }
        if model.isUsingDeviceLibrary {
            guard let addition = MacDevicePlaylistAdditionRequest(model: model, tracks: tracks) else { return false }
            presentSaveQueue(addition, suggestedTitle: suggestedTitle)
        } else {
            presentCreate(tracks: tracks, suggestedTitle: suggestedTitle)
        }
        return true
    }

    func presentSaveQueue(_ addition: MacDevicePlaylistAdditionRequest, suggestedTitle: String = "") {
        request = MacPlaylistRequest(purpose: .deviceSaveQueue(addition, suggestedTitle))
    }

    func presentCreate(tracks: [Track] = [], suggestedTitle: String = "") {
        request = MacPlaylistRequest(purpose: .create(tracks, suggestedTitle))
    }

    func presentRename(_ playlist: LocalPlaylist) {
        request = MacPlaylistRequest(purpose: .rename(playlist.id, playlist.title))
    }

    func presentImport() {
        request = MacPlaylistRequest(purpose: .importPlaylist)
    }
}

struct MacPlaylistRequest: Identifiable {
    enum Purpose {
        case add([Track])
        case create([Track], String)
        case deviceAdd(MacDevicePlaylistAdditionRequest)
        case deviceSaveQueue(MacDevicePlaylistAdditionRequest, String)
        case remoteAdd(MacRemotePlaylistAdditionRequest)
        case remoteSaveQueue(MacRemotePlaylistAdditionRequest, String)
        case remoteCreate(MacRemotePlaylistContext, MacRemotePlaylistAdditionRequest?, String)
        case rename(UUID, String)
        case importPlaylist
    }
    let id = UUID()
    let purpose: Purpose
}

struct MacPlaylistSheet: View {
    let model: MacAppModel
    let request: MacPlaylistRequest
    let onCreated: (UUID) -> Void
    var onRemoteCreated: (MacRemotePlaylistCommandReceipt) -> Void = { _ in }

    var body: some View {
        Group {
            switch request.purpose {
            case .add(let tracks):
                MacAddToPlaylistSheet(model: model, tracks: tracks)
            case .deviceAdd(let addition):
                MacAddToPlaylistSheet(model: model, request: addition)
            case .deviceSaveQueue(let addition, let title):
                MacAddToPlaylistSheet(model: model, request: addition, purpose: .saveQueue, suggestedTitle: title)
            case .remoteAdd(let addition):
                MacRemoteAddToPlaylistSheet(model: model, addition: addition, onCreated: onRemoteCreated)
            case .remoteSaveQueue(let addition, let title):
                MacRemoteAddToPlaylistSheet(model: model, addition: addition, purpose: .saveQueue,
                                            suggestedTitle: title, onCreated: onRemoteCreated)
            case .remoteCreate(let context, let addition, let title):
                MacRemotePlaylistCreateSheet(model: model, context: context, addition: addition,
                                            suggestedTitle: title, onCreated: onRemoteCreated)
            case .create(let tracks, let title):
                MacPlaylistNameSheet(model: model, title: "New Playlist", message: "Saved on this Mac for your Plex account. Your Plex playlists stay as they are.", initialName: title) { name in
                    let id = try await model.createLocalPlaylist(title: name, tracks: tracks)
                    onCreated(id)
                }
            case .rename(let id, let title):
                MacPlaylistNameSheet(model: model, title: "Rename Playlist", message: "Choose a name for this playlist on your Mac.", initialName: title) { name in
                    try await model.renameLocalPlaylist(id: id, title: name)
                }
            case .importPlaylist:
                MacPlaylistImportSheet(model: model, onCreated: onCreated)
            }
        }
    }
}

private struct MacPlaylistImportSheet: View {
    let model: MacAppModel
    let onCreated: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var data: Data?
    @State private var preview: PlaylistImportPreview?
    @State private var title = ""
    @State private var filename: String?
    @State private var isReading = false
    @State private var isImporting = false
    @State private var didStart = false
    @State private var errorMessage: String?
    @State private var operation: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Import Playlist", systemImage: "square.and.arrow.down")
                .font(.system(size: 24, weight: .bold, design: .rounded))
            Text("Create a new playlist on this Mac from a RevAMPed JSON backup. Your Plex playlists stay unchanged.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let filename {
                Label(filename, systemImage: "doc.text")
                    .font(.callout).lineLimit(1).truncationMode(.middle)
            }
            if isReading {
                ProgressView("Reviewing playlist…").controlSize(.small)
            }
            if let preview {
                TextField("Playlist name", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isReading || isImporting)
                    .accessibilityIdentifier("import-playlist-name")
                MacPlaylistImportPreviewContent(preview: preview)
            } else if !isReading {
                Text("Choose a JSON backup, up to 5 MiB, to review its songs before importing.")
                    .foregroundStyle(.secondary)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("playlist-import-error")
            }
            HStack {
                Button(preview == nil ? "Choose File…" : "Choose Another File…") { chooseFile() }
                    .disabled(isReading || isImporting || model.isEditingLocalPlaylists)
                    .accessibilityIdentifier("choose-playlist-import-file")
                Spacer()
                Button("Cancel", role: .cancel) {
                    operation?.cancel()
                    dismiss()
                }
                .disabled(isImporting)
                Button(isImporting ? "Importing…" : "Import Playlist") { commit() }
                    .buttonStyle(.glassProminent)
                    .disabled(!canImport)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("confirm-playlist-import")
            }
        }
        .padding(26)
        .frame(width: 530)
        .interactiveDismissDisabled(isImporting)
        .task {
            guard !didStart else { return }
            didStart = true
            chooseFile()
        }
        .onDisappear { operation?.cancel() }
    }

    private var canImport: Bool {
        guard !isReading, !isImporting, !model.isEditingLocalPlaylists,
              model.canEditLocalPlaylists, data != nil, let preview else { return false }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return preview.unresolved.isEmpty && preview.matched.count == preview.totalCount
            && !name.isEmpty && name.count <= 200
            && name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }

    private func chooseFile() {
        guard !isReading, !isImporting else { return }
        isReading = true
        errorMessage = nil
        operation = Task {
            defer { isReading = false }
            do {
                guard let source = try await MacPlaylistImportFiles.source() else {
                    if preview == nil { dismiss() }
                    return
                }
                data = nil
                preview = nil
                filename = source.lastPathComponent
                let contents = try await MacPlaylistImportFiles.read(source)
                let result = try await model.previewLocalPlaylistImport(contents)
                try Task.checkCancellation()
                data = contents
                preview = result
                title = result.title
            } catch is CancellationError {
                return
            } catch { errorMessage = importMessage(for: error) }
        }
    }

    private func commit() {
        guard canImport, let data else { return }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        isImporting = true
        errorMessage = nil
        operation = Task {
            defer { isImporting = false }
            do {
                let id = try await model.importLocalPlaylist(data, title: name)
                onCreated(id)
                dismiss()
            } catch is CancellationError {
                return
            } catch { errorMessage = importMessage(for: error) }
        }
    }

    private func importMessage(for error: any Error) -> String {
        if let error = error as? MacPlaylistImportFileError { return error.localizedDescription }
        if let error = error as? MacLocalPlaylistError { return error.localizedDescription }
        return "This playlist couldn’t be imported. Choose a RevAMPed JSON backup and check that its songs are available in the active library."
    }
}

private struct MacPlaylistImportPreviewContent: View {
    let preview: PlaylistImportPreview

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(preview.totalCount) songs · \(preview.matched.count) matched · \(preview.unresolved.count) unresolved")
                .font(.callout.weight(.semibold))
                .accessibilityIdentifier("playlist-import-counts")
            if preview.unresolved.isEmpty {
                Label("Ready to import", systemImage: "checkmark.circle")
                    .font(.callout)
                Text("Song order and repeated songs will be preserved.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("These songs weren’t found in this account’s saved library. Refresh the original server’s library, then choose the file again. Every song must match before importing.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                List(preview.unresolved) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.track.title.isEmpty ? "Untitled song" : entry.track.title).fontWeight(.medium)
                        Text("\(entry.track.artist) · \(entry.track.album)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                    .accessibilityElement(children: .combine)
                }
                .frame(height: 170)
                .clipShape(.rect(cornerRadius: 9))
                .accessibilityIdentifier("playlist-import-unresolved")
            }
        }
    }
}

private enum MacPlaylistImportFileError: LocalizedError {
    case notRegularJSON, tooLarge, unavailable

    var errorDescription: String? {
        switch self {
        case .notRegularJSON: "Choose a regular JSON file exported by RevAMPed."
        case .tooLarge: "This backup is larger than the 5 MiB import limit. Choose a smaller playlist backup."
        case .unavailable: "The file couldn’t be opened. Choose it again or save a local copy first."
        }
    }
}

private enum MacPlaylistImportFiles {
    @MainActor
    static func source() async throws -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Import Playlist"
        panel.message = "Choose a RevAMPed JSON playlist backup to review."
        panel.prompt = "Review Playlist"
        panel.allowedContentTypes = [.json]
        panel.allowsOtherFileTypes = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let source = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL?, any Error>) in
                panel.begin { response in
                    switch response {
                    case .OK:
                        guard let url = panel.url else {
                            continuation.resume(throwing: MacPlaylistImportFileError.unavailable)
                            return
                        }
                        continuation.resume(returning: url)
                    case .cancel:
                        continuation.resume(returning: nil)
                    default:
                        continuation.resume(throwing: MacPlaylistImportFileError.unavailable)
                    }
                }
            }
            try Task.checkCancellation()
            return source
        } onCancel: {
            Task { @MainActor in panel.cancel(nil) }
        }
    }

    @concurrent
    static func read(_ source: URL) async throws -> Data {
        try Task.checkCancellation()
        let maximumBytes = 5_242_880
        guard source.isFileURL, source.pathExtension.lowercased() == "json" else {
            throw MacPlaylistImportFileError.notRegularJSON
        }
        let hasScopedAccess = source.startAccessingSecurityScopedResource()
        defer { if hasScopedAccess { source.stopAccessingSecurityScopedResource() } }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var readResult: Result<Data, any Error> = .failure(MacPlaylistImportFileError.unavailable)
        coordinator.coordinate(readingItemAt: source, options: [], error: &coordinationError) { url in
            readResult = Result {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true else { throw MacPlaylistImportFileError.notRegularJSON }
                if let size = values.fileSize, size > maximumBytes { throw MacPlaylistImportFileError.tooLarge }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                var contents = Data()
                while contents.count <= maximumBytes {
                    try Task.checkCancellation()
                    let limit = min(65_536, maximumBytes + 1 - contents.count)
                    guard let chunk = try file.read(upToCount: limit), !chunk.isEmpty else { return contents }
                    contents.append(chunk)
                }
                throw MacPlaylistImportFileError.tooLarge
            }
        }
        if let coordinationError { throw coordinationError }
        return try readResult.get()
    }
}

struct MacPlaylistNameSheet: View {
    let model: MacAppModel
    let title: String
    let message: String
    var initialName = ""
    let save: @MainActor (String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var didInitialize = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Label(title, systemImage: "music.note.list")
                .font(.system(size: 24, weight: .bold, design: .rounded))
            Text(message).foregroundStyle(.secondary)
            TextField("Playlist name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
                .onSubmit { commit() }
                .accessibilityIdentifier("playlist-name-field")
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text("On This Mac").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.disabled(isSaving)
                Button("Save") { commit() }
                    .buttonStyle(.glassProminent)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving || model.isEditingLocalPlaylists)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("playlist-name-save")
            }
        }
        .padding(28)
        .frame(width: 450)
        .interactiveDismissDisabled(isSaving)
        .task {
            guard !didInitialize else { return }
            name = initialName
            didInitialize = true
            nameFocused = true
        }
    }

    private func commit() {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !isSaving, !model.isEditingLocalPlaylists else { return }
        isSaving = true
        errorMessage = nil
        Task {
            do {
                try await save(title)
                dismiss()
            } catch { errorMessage = macPlaylistError(error) }
            isSaving = false
        }
    }
}

struct MacAddToPlaylistSheet: View {
    let model: MacAppModel
    let tracks: [Track]
    private let usesDeviceLibrary: Bool
    private let deviceRequest: MacDevicePlaylistAdditionRequest?
    private let remoteRequest: MacRemotePlaylistAdditionRequest?
    private let remotePurpose: MacRemotePlaylistAdditionPurpose
    private let purpose: MacDevicePlaylistAdditionPurpose
    private let suggestedTitle: String
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: UUID?
    @State private var createNew = false
    @State private var newName = ""
    @State private var skipExisting = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(model: MacAppModel, tracks: [Track]) {
        self.model = model; self.tracks = tracks
        self.usesDeviceLibrary = model.isUsingDeviceLibrary
        self.deviceRequest = model.isUsingDeviceLibrary ? MacDevicePlaylistAdditionRequest(model: model, tracks: tracks) : nil
        self.remoteRequest = nil; self.remotePurpose = .add
        self.purpose = .add; self.suggestedTitle = ""
    }

    init(model: MacAppModel, request: MacDevicePlaylistAdditionRequest,
         purpose: MacDevicePlaylistAdditionPurpose = .add, suggestedTitle: String = "") {
        self.model = model; self.tracks = request.tracks; self.usesDeviceLibrary = true
        self.deviceRequest = request; self.purpose = purpose; self.suggestedTitle = suggestedTitle
        self.remoteRequest = nil; self.remotePurpose = .add
    }

    init(model: MacAppModel, request: MacRemotePlaylistAdditionRequest,
         purpose: MacRemotePlaylistAdditionPurpose = .add, suggestedTitle: String = "") {
        self.model = model; self.tracks = request.tracks; self.usesDeviceLibrary = false
        self.deviceRequest = nil; self.remoteRequest = request; self.remotePurpose = purpose
        self.purpose = .add; self.suggestedTitle = suggestedTitle
    }

    private var selectedPlaylist: LocalPlaylist? {
        model.localPlaylists.first { $0.id == selectedID }
    }

    private var existingTrackIDs: Set<MediaID> {
        Set(selectedPlaylist?.entries.map { $0.track.id } ?? [])
    }

    private var repeatedCount: Int { tracks.count { existingTrackIDs.contains($0.id) } }

    @ViewBuilder
    var body: some View {
        if let remoteRequest {
            MacRemoteAddToPlaylistSheet(model: model, addition: remoteRequest, purpose: remotePurpose,
                                        suggestedTitle: suggestedTitle)
        } else if usesDeviceLibrary {
            if let deviceRequest {
                MacDeviceAddToPlaylistSheet(model: model, request: deviceRequest, purpose: purpose, suggestedTitle: suggestedTitle)
            } else {
                MacDevicePlaylistAdditionUnavailable()
            }
        } else {
            plexContent
        }
    }

    private var plexContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                MacPlaylistArtwork(model: model, tracks: tracks, seed: "Add music", size: 56)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Add to Playlist")
                        .font(.system(.title2, design: .rounded).weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    Text("\(tracks.count) selected songs · On This Mac")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("Choose a playlist saved on this Mac. This action does not change a Plex playlist.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !model.localPlaylists.isEmpty {
                List(selection: $selectedID) {
                    ForEach(model.localPlaylists) { playlist in
                        HStack(spacing: 12) {
                            MacPlaylistArtwork(model: model, tracks: playlist.entries.map(\.track), seed: playlist.id.uuidString, size: 40)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(playlist.title).fontWeight(.medium)
                                Text("\(playlist.entries.count) songs").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 3)
                        .tag(playlist.id)
                    }
                }
                .frame(minHeight: 110, maxHeight: 230)
                .disabled(createNew || isSaving)
                .clipShape(.rect(cornerRadius: 9))
                .accessibilityIdentifier("add-to-playlist-destinations")
            }
            Toggle("Create a new playlist", isOn: $createNew)
                .disabled(isSaving || model.localPlaylists.isEmpty)
            if createNew {
                TextField("Playlist name", text: $newName).textFieldStyle(.roundedBorder)
                    .disabled(isSaving)
                    .accessibilityIdentifier("add-to-playlist-new-name")
            } else if repeatedCount > 0 {
                MacPlaylistDuplicatePolicy(selectedCount: tracks.count, repeatedCount: repeatedCount, skipExisting: $skipExisting)
                    .disabled(isSaving)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("add-to-playlist-error")
            }
            if isSaving {
                ProgressView("Saving playlist changes…").controlSize(.small)
            }
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Spacer(minLength: 12)
                    Button("Cancel", role: .cancel) { dismiss() }
                        .buttonStyle(.glass)
                        .disabled(isSaving)
                    Button(createNew ? "Create and Add" : "Add Songs") { commit() }
                        .buttonStyle(.glassProminent)
                        .disabled(!canSubmit)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("add-to-playlist-confirm")
                }
            }
            .controlSize(.regular)
        }
        .padding(26)
        .frame(minWidth: 380, idealWidth: 470, maxWidth: 600)
        .interactiveDismissDisabled(isSaving)
        .task { createNew = model.localPlaylists.isEmpty }
    }

    private var canSubmit: Bool {
        guard !isSaving, !model.isEditingLocalPlaylists, model.canEditLocalPlaylists, !tracks.isEmpty else { return false }
        return createNew ? !newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : selectedID != nil && (!skipExisting || repeatedCount < tracks.count)
    }

    private func commit() {
        guard canSubmit else { return }
        let selectedTracks = !createNew && skipExisting ? tracks.filter { !existingTrackIDs.contains($0.id) } : tracks
        let destination = selectedID
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldCreate = createNew
        isSaving = true
        errorMessage = nil
        Task {
            do {
                if shouldCreate { _ = try await model.createLocalPlaylist(title: name, tracks: selectedTracks) }
                else if let destination { try await model.appendToLocalPlaylist(id: destination, tracks: selectedTracks) }
                dismiss()
            } catch { errorMessage = macPlaylistError(error) }
            isSaving = false
        }
    }
}

struct MacLocalPlaylistView: View {
    let model: MacAppModel
    let playlistID: UUID
    @State private var selection: Set<String> = []
    @State private var filtered = MacLocalPlaylistFilter()
    @State private var query = ""
    @State private var page = "songs"
    @State private var showsMusicPicker = false
    @State private var showsDeleteConfirmation = false
    @State private var isExporting = false
    @State private var exportedPlaylistID: UUID?
    @State private var errorMessage: String?

    private var playlist: LocalPlaylist? { model.localPlaylists.first { $0.id == playlistID } }

    /// Invalidate a stale keyboard or menu target in the *same* input event,
    /// even if SwiftUI coalesces several keystrokes before the next render.
    private var playlistQuery: Binding<String> {
        Binding(get: { query }, set: { next in
            guard next != query else { return }
            query = next
            guard let playlist else { filtered.retire(); return }
            filtered.update(playlist, query: next) { ids in selection.formIntersection(ids) }
        })
    }

    var body: some View {
        Group {
            if let playlist {
                VStack(spacing: 0) {
                    MacLocalPlaylistHeader(model: model, playlist: playlist, addMusic: { showsMusicPicker = true })
                    MacLocalPlaylistToolbar(
                        model: model, playlist: playlist, page: $page, query: playlistQuery,
                        isExporting: isExporting,
                        undo: { perform { try await model.undoLocalPlaylistEdit(id: playlistID) } },
                        export: { export(playlist) }, delete: { showsDeleteConfirmation = true }
                    )
                    .padding(.horizontal, 20)
                    .padding(.bottom, 14)
                    if let errorMessage {
                        MacPlaylistErrorBanner(message: errorMessage, dismiss: { self.errorMessage = nil })
                    }
                    if exportedPlaylistID == playlistID {
                        Label("Playlist exported as JSON.", systemImage: "checkmark.circle")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 24)
                            .padding(.bottom, 12)
                            .accessibilityIdentifier("playlist-export-complete")
                    }
                    Divider()
                    if page == "suggestions" {
                        MacPlaylistSuggestionsView(model: model, playlist: playlist, addMusic: { showsMusicPicker = true })
                    } else {
                        MacPlaylistEntries(model: model, playlist: playlist, filtered: filtered, query: $query, selection: $selection, addMusic: { showsMusicPicker = true }, reportError: { errorMessage = $0 })
                    }
                }
                .sheet(isPresented: $showsMusicPicker) {
                    MacPlaylistMusicPicker(model: model, playlistID: playlistID)
                }
                .confirmationDialog("Delete “\(playlist.title)” from this Mac?", isPresented: $showsDeleteConfirmation, titleVisibility: .visible) {
                    Button("Delete Playlist", role: .destructive) {
                        perform { try await model.deleteLocalPlaylist(id: playlistID) }
                    }
                } message: {
                    Text("This removes the local playlist. Your music files, downloads, and Plex playlists stay unchanged.")
                }
            } else {
                MacEmptyState(title: "This playlist is no longer on your Mac", symbol: "music.note.list", message: "Go back to Playlists to choose another collection.")
            }
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        errorMessage = nil
        Task {
            do { try await operation() }
            catch { errorMessage = macPlaylistError(error) }
        }
    }

    private func export(_ playlist: LocalPlaylist) {
        guard !isExporting, !model.isEditingLocalPlaylists, model.canEditLocalPlaylists else { return }
        isExporting = true
        exportedPlaylistID = nil
        errorMessage = nil
        Task {
            defer { isExporting = false }
            do {
                let data = try await model.exportLocalPlaylist(id: playlist.id)
                guard let destination = try await MacPlaylistExport.destination(for: playlist.title) else { return }
                try await MacPlaylistExport.write(data, to: destination)
                exportedPlaylistID = playlist.id
            } catch is CancellationError {
                return
            } catch {
                errorMessage = MacPlaylistExport.message(for: error)
            }
        }
    }
}

private enum MacPlaylistExport {
    @MainActor
    static func destination(for title: String) async throws -> URL? {
        try Task.checkCancellation()
        let panel = NSSavePanel()
        panel.title = "Export Playlist"
        panel.message = "Save this playlist’s song references and order. Audio files are not included."
        panel.prompt = "Export"
        panel.allowedContentTypes = [.json]
        panel.allowsOtherFileTypes = false
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.showsTagField = false
        panel.nameFieldStringValue = filename(for: title)
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL?, any Error>) in
            panel.begin { response in
                switch response {
                case .OK:
                    guard let url = panel.url else {
                        continuation.resume(throwing: CocoaError(.fileWriteUnknown))
                        return
                    }
                    continuation.resume(returning: url)
                case .cancel:
                    continuation.resume(returning: nil)
                default:
                    continuation.resume(throwing: CocoaError(.fileWriteUnknown))
                }
            }
        }
    }

    @concurrent
    static func write(_ data: Data, to destination: URL) async throws {
        try Task.checkCancellation()
        let hasScopedAccess = destination.startAccessingSecurityScopedResource()
        defer { if hasScopedAccess { destination.stopAccessingSecurityScopedResource() } }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var writeResult: Result<Void, any Error> = .failure(CocoaError(.fileWriteUnknown))
        coordinator.coordinate(writingItemAt: destination, options: .forReplacing, error: &coordinationError) { url in
            writeResult = Result {
                try Task.checkCancellation()
                try data.write(to: url, options: .atomic)
            }
        }
        if let coordinationError { throw coordinationError }
        try writeResult.get()
    }

    static func filename(for title: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)
        let cleaned = title.components(separatedBy: forbidden).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var name = ""
        for character in cleaned {
            guard name.utf8.count + String(character).utf8.count <= 180 else { break }
            name.append(character)
        }
        if name.lowercased().hasSuffix(".json") { name.removeLast(5) }
        return (name.isEmpty ? "RevAMPed Playlist" : name) + ".json"
    }

    static func message(for error: any Error) -> String {
        if let cocoaError = error as? CocoaError {
            switch cocoaError.code {
            case .fileWriteNoPermission: return "The playlist couldn’t be exported to that location. Choose a folder you can save to."
            case .fileWriteOutOfSpace: return "There isn’t enough free space to export the playlist. Free some space or choose another drive."
            default: break
            }
        }
        return "The playlist couldn’t be exported. Try again, or choose another location."
    }
}

private struct MacLocalPlaylistHeader: View {
    let model: MacAppModel
    let playlist: LocalPlaylist
    let addMusic: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 20) {
                MacPlaylistArtwork(model: model, tracks: playlist.entries.map(\.track), seed: playlist.id.uuidString, size: 104)
                    .accessibilityHidden(true)
                MacLocalPlaylistHeaderCopy(model: model, playlist: playlist, addMusic: addMusic)
                    .frame(minWidth: 250, maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .top, spacing: 16) {
                MacPlaylistArtwork(model: model, tracks: playlist.entries.map(\.track), seed: playlist.id.uuidString, size: 72)
                    .accessibilityHidden(true)
                MacLocalPlaylistHeaderCopy(model: model, playlist: playlist, addMusic: addMusic)
                    .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)
            }
            MacLocalPlaylistHeaderCopy(model: model, playlist: playlist, addMusic: addMusic)
        }
        .padding(20)
    }
}

private struct MacLocalPlaylistHeaderCopy: View {
    let model: MacAppModel
    let playlist: LocalPlaylist
    let addMusic: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("On This Mac", systemImage: "desktopcomputer")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(playlist.title)
                .font(.system(.title, design: .rounded).weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .help(playlist.title)
            Text("\(playlist.entries.count) songs · Local playlist")
                .font(.callout)
                .foregroundStyle(.secondary)
            MacLocalPlaylistHeaderActions(model: model, playlist: playlist, addMusic: addMusic)
            if model.isEditingLocalPlaylists {
                ProgressView("Saving playlist changes…")
                    .controlSize(.small)
            }
        }
    }
}

private struct MacLocalPlaylistHeaderActions: View {
    let model: MacAppModel
    let playlist: LocalPlaylist
    let addMusic: () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    MacLocalPlaylistHeaderButtons(model: model, playlist: playlist, addMusic: addMusic)
                }
                VStack(alignment: .leading, spacing: 10) {
                    MacLocalPlaylistHeaderButtons(model: model, playlist: playlist, addMusic: addMusic)
                }
            }
        }
    }
}

private struct MacLocalPlaylistHeaderButtons: View {
    @Environment(\.macPlaybackPolicy) private var policy
    @Environment(\.macSearchAdmission) private var search
    let model: MacAppModel
    let playlist: LocalPlaylist
    let addMusic: () -> Void

    var body: some View {
        let choice = MacLocalPlaylistAdmission.whole(playlist)?.selection(
            policy: policy, presentation: model.libraryPresentationID, search: search)
        let available = choice.map { model.canQueue($0) } ?? false
        Group {
            Button("Play", systemImage: "play.fill") {
                if let choice { model.play(choice) }
            }
                .buttonStyle(.glassProminent)
                .contextMenu {
                    if let choice { MacTrackActions(model: model, selection: choice) }
                }
                .accessibilityActions {
                    if let choice { MacLibraryPlaybackCommands(model: model, selection: choice, includePlay: false) }
                }
                .accessibilityLabel("Play entire playlist")
                .help(!available && policy == .downloadedOnly
                    ? "Some originals are missing. Select saved songs to play them."
                    : "Play the entire playlist in its saved order")
                .disabled(!available)
                .accessibilityIdentifier("local-playlist-play")
            Button("Add Music", systemImage: "plus", action: addMusic)
                .buttonStyle(.glass)
                .disabled(!model.canEditLocalPlaylists || model.isEditingLocalPlaylists)
                .accessibilityIdentifier("playlist-add-music")
        }
    }
}

private struct MacLocalPlaylistToolbar: View {
    let model: MacAppModel
    let playlist: LocalPlaylist
    @Binding var page: String
    @Binding var query: String
    let isExporting: Bool
    let undo: () -> Void
    let export: () -> Void
    let delete: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                MacLocalPlaylistBrowseControls(page: $page, query: $query)
                Spacer(minLength: 12)
                MacLocalPlaylistUtilityActions(model: model, playlist: playlist, isExporting: isExporting, undo: undo, export: export, delete: delete)
            }
            VStack(alignment: .leading, spacing: 12) {
                MacLocalPlaylistBrowseControls(page: $page, query: $query)
                MacLocalPlaylistUtilityActions(model: model, playlist: playlist, isExporting: isExporting, undo: undo, export: export, delete: delete)
            }
        }
    }
}

private struct MacLocalPlaylistBrowseControls: View {
    @Binding var page: String
    @Binding var query: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                MacLocalPlaylistPagePicker(page: $page)
                if page == "songs" {
                    MacLocalPlaylistSearch(query: $query)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                MacLocalPlaylistPagePicker(page: $page)
                if page == "songs" {
                    MacLocalPlaylistSearch(query: $query)
                }
            }
        }
    }
}

private struct MacLocalPlaylistPagePicker: View {
    @Binding var page: String

    var body: some View {
        Picker("Playlist view", selection: $page) {
            Text("Songs").tag("songs")
            Text("Suggestions").tag("suggestions")
        }
        .pickerStyle(.segmented)
        .frame(minWidth: 180, idealWidth: 210, maxWidth: 240)
        .accessibilityIdentifier("local-playlist-page")
    }
}

private struct MacLocalPlaylistSearch: View {
    @Binding var query: String

    var body: some View {
        TextField("Find in playlist", text: $query)
            .textFieldStyle(.roundedBorder)
            .frame(minWidth: 160, idealWidth: 220, maxWidth: 260)
            .accessibilityIdentifier("local-playlist-search")
    }
}

private struct MacLocalPlaylistUtilityActions: View {
    let model: MacAppModel
    let playlist: LocalPlaylist
    let isExporting: Bool
    let undo: () -> Void
    let export: () -> Void
    let delete: () -> Void
    @Environment(MacPlaylistPresentation.self) private var presentation

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button("Undo", systemImage: "arrow.uturn.backward", action: undo)
                    .buttonStyle(.glass)
                    .disabled(!model.canUndoLocalPlaylist(playlist.id) || model.isEditingLocalPlaylists)
                    .accessibilityIdentifier("local-playlist-undo")
                if isExporting {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Exporting playlist")
                }
                Menu("Playlist Actions", systemImage: "ellipsis") {
                    Button("Rename") { presentation.presentRename(playlist) }
                    Button("Add Playlist to Another…") { presentation.presentAdd(playlist.entries.map(\.track)) }
                        .disabled(playlist.entries.isEmpty)
                    Divider()
                    Button("Export Playlist…", systemImage: "square.and.arrow.up", action: export)
                        .disabled(isExporting || !model.canEditLocalPlaylists)
                        .help("Save the playlist’s song references and order as JSON. Audio files are not included.")
                        .accessibilityIdentifier("export-local-playlist")
                    Divider()
                    Button("Delete from This Mac", role: .destructive, action: delete)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .disabled(model.isEditingLocalPlaylists)
                .accessibilityIdentifier("local-playlist-actions")
            }
        }
    }
}

private struct MacPlaylistErrorBanner: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Label(message, systemImage: "exclamationmark.circle")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Dismiss", systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .accessibilityLabel("Dismiss playlist error")
        }
        .padding(12)
        .background { Color.orange.opacity(0.08) }
        .accessibilityIdentifier("local-playlist-error")
    }
}

private func macPlaylistError(_ error: any Error) -> String {
    (error as? any LocalizedError)?.errorDescription ?? "This change couldn’t be saved. Your playlist is unchanged. Try again."
}

private struct MacPlaylistEntries: View {
    @Environment(\.macPlaybackPolicy) private var policy
    @Environment(\.macSearchAdmission) private var search
    let model: MacAppModel
    let playlist: LocalPlaylist
    let filtered: MacLocalPlaylistFilter
    @Binding var query: String
    @Binding var selection: Set<String>
    let addMusic: () -> Void
    let reportError: (String) -> Void
    private var visibleEntries: [MacNumberedPlaylistEntry] { filtered.rows }

    private func action(_ ids: Set<String>) -> MacLocalPlaylistAdmission? {
        guard !model.isEditingLocalPlaylists,
              let current = model.localPlaylists.first(where: { $0.id == playlist.id }), current == playlist else { return nil }
        return filtered.capture(ids, in: current, query: query)
    }

    private func queue(_ target: MacLocalPlaylistAdmission, presentation: UUID) -> MacQueueSelection {
        target.selection(policy: policy, presentation: presentation, search: search)
    }

    var body: some View {
        let context = model.libraryPresentationID
        let chosen = action(selection)
        let canEdit = model.canEditLocalPlaylists && !model.isEditingLocalPlaylists
        let reorderable = canEdit && query.isEmpty && filtered.isCurrent(playlist, query: query)
        let focus = chosen.map { MacSelectionActions(model: model,
            selection: queue($0, presentation: context), enabled: !model.isDemo) }
        VStack(spacing: 0) {
            MacPlaylistEntryControls(
                selectionCount: chosen?.ids.count ?? 0, isSearching: !query.isEmpty,
                canMoveEarlier: canEdit && chosen != nil && canMoveEarlier,
                canMoveLater: canEdit && chosen != nil && canMoveLater,
                canRemove: canEdit && chosen != nil,
                moveEarlier: { if let chosen { moveSelection(chosen, later: false) } },
                moveLater: { if let chosen { moveSelection(chosen, later: true) } },
                remove: { if let chosen, selection == chosen.ids { edit(chosen, .remove) } }
            )
            .controlSize(.small)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            List(selection: $selection) {
                ForEach(visibleEntries) { row in
                    let target = action([row.id])
                    MacPlaylistOccurrenceRow(model: model, row: row)
                        .tag(row.id)
                        .accessibilityActions {
                            if let target {
                                MacLibraryPlaybackCommands(model: model, selection: queue(target, presentation: context))
                                if canEdit {
                                    Button("Remove from This Playlist", role: .destructive) { edit(target, .remove) }
                                }
                            }
                        }
                }
                .reorderable()
            }
            .listStyle(.inset)
            .reorderContainer(for: MacNumberedPlaylistEntry.self, isEnabled: reorderable) { difference in
                let moving = Set(difference.sources)
                guard let target = action(moving), target.allowsReordering else { return }
                let remaining = playlist.entries.filter { !moving.contains($0.id) }
                let anchor: String?
                switch difference.destination.position {
                case .before(let id):
                    guard let index = remaining.firstIndex(where: { $0.id == id }) else { return }
                    anchor = index > 0 ? remaining[index - 1].id : nil
                case .end:
                    anchor = remaining.last?.id
                @unknown default: return
                }
                edit(target, .move(after: anchor))
            }
            .contextMenu(forSelectionType: String.self) { ids in
                if let target = action(ids) {
                    MacTrackActions(model: model, selection: queue(target, presentation: context))
                    Divider()
                    Button("Move to Beginning") { edit(target, .move(after: nil)) }
                        .disabled(!canEdit || !target.allowsReordering)
                    Button("Move to End") {
                        edit(target, .move(after: playlist.entries.last { !ids.contains($0.id) }?.id))
                    }
                    .disabled(!canEdit || !target.allowsReordering)
                    Button("Remove from This Playlist", role: .destructive) { edit(target, .remove) }
                        .disabled(!canEdit)
                }
            } primaryAction: { ids in
                guard let target = action(ids) else { return }
                model.play(queue(target, presentation: context))
            }
            .onDeleteCommand(perform: deleteCommand(chosen))
            .overlay {
                if playlist.entries.isEmpty {
                    ContentUnavailableView {
                        Label("Give this playlist its first song", systemImage: "music.note.list")
                    } description: {
                        Text("Add songs, entire albums, or another playlist. Your chosen order and repeated songs are kept.")
                    } actions: {
                        Button("Add Music", systemImage: "plus", action: addMusic)
                            .buttonStyle(.glassProminent)
                            .disabled(!model.canEditLocalPlaylists || model.isEditingLocalPlaylists)
                            .accessibilityIdentifier("empty-playlist-add-music")
                    }
                } else if filtered.isSearching {
                    ProgressView("Searching…")
                } else if visibleEntries.isEmpty {
                    MacEmptyState(title: "No matching songs", symbol: "magnifyingglass", message: "Try another title, album, or artist in the playlist search.")
                }
            }
            .accessibilityIdentifier("local-playlist-entries")
        }
        .focusedSceneValue(\.macSelection, focus)
        .onChange(of: playlist, initial: true) { _, updated in
            filtered.update(updated, query: query) { ids in selection.formIntersection(ids) }
        }
        .onDisappear { filtered.retire() }
    }

    private var canMoveEarlier: Bool {
        guard query.isEmpty, !model.isEditingLocalPlaylists,
              let index = playlist.entries.firstIndex(where: { selection.contains($0.id) }) else { return false }
        return index > 0
    }

    private var canMoveLater: Bool {
        guard query.isEmpty, !model.isEditingLocalPlaylists,
              let index = playlist.entries.lastIndex(where: { selection.contains($0.id) }) else { return false }
        return index < playlist.entries.count - 1
    }

    private func moveSelection(_ target: MacLocalPlaylistAdmission, later: Bool) {
        guard target.ids == selection, target.allowsReordering,
              later ? canMoveLater : canMoveEarlier else { return }
        let entries = playlist.entries
        if later, let last = entries.lastIndex(where: { selection.contains($0.id) }) {
            edit(target, .move(after: entries[last + 1].id))
        } else if let first = entries.firstIndex(where: { selection.contains($0.id) }) {
            edit(target, .move(after: first > 1 ? entries[first - 2].id : nil))
        }
    }

    private func deleteCommand(_ target: MacLocalPlaylistAdmission?) -> (() -> Void)? {
        guard let target, model.canEditLocalPlaylists else { return nil }
        return {
            guard selection == target.ids else { return }
            edit(target, .remove)
        }
    }

    private func edit(_ target: MacLocalPlaylistAdmission, _ operation: MacLocalPlaylistAdmission.Edit) {
        guard action(target.ids) == target, model.canEditLocalPlaylists else { return }
        Task {
            guard action(target.ids) == target else { return }
            do { try await model.editVisibleLocalPlaylist(target, edit: operation) }
            catch { reportError(macPlaylistError(error)) }
        }
    }
}

private struct MacPlaylistEntryControls: View {
    let selectionCount: Int
    let isSearching: Bool
    let canMoveEarlier: Bool
    let canMoveLater: Bool
    let canRemove: Bool
    let moveEarlier: () -> Void
    let moveLater: () -> Void
    let remove: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                MacPlaylistEntrySummary(selectionCount: selectionCount, isSearching: isSearching)
                Spacer(minLength: 12)
                MacPlaylistEntryButtons(canMoveEarlier: canMoveEarlier, canMoveLater: canMoveLater, canRemove: canRemove, moveEarlier: moveEarlier, moveLater: moveLater, remove: remove)
            }
            VStack(alignment: .leading, spacing: 10) {
                MacPlaylistEntrySummary(selectionCount: selectionCount, isSearching: isSearching)
                MacPlaylistEntryButtons(canMoveEarlier: canMoveEarlier, canMoveLater: canMoveLater, canRemove: canRemove, moveEarlier: moveEarlier, moveLater: moveLater, remove: remove)
            }
        }
    }
}

private struct MacPlaylistEntrySummary: View {
    let selectionCount: Int
    let isSearching: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(summary)
                .font(.caption.weight(.medium))
            if isSearching {
                Label("Clear search to reorder", systemImage: "line.3.horizontal.decrease")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(.secondary)
    }

    private var summary: LocalizedStringKey {
        selectionCount == 0 ? "Playlist order" : "\(selectionCount) selected"
    }
}

private struct MacPlaylistEntryButtons: View {
    let canMoveEarlier: Bool
    let canMoveLater: Bool
    let canRemove: Bool
    let moveEarlier: () -> Void
    let moveLater: () -> Void
    let remove: () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button("Move Earlier", systemImage: "arrow.up", action: moveEarlier)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .help("Move the selected songs earlier")
                    .disabled(!canMoveEarlier)
                    .accessibilityIdentifier("playlist-move-earlier")
                Button("Move Later", systemImage: "arrow.down", action: moveLater)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .help("Move the selected songs later")
                    .disabled(!canMoveLater)
                    .accessibilityIdentifier("playlist-move-later")
                Button("Remove", systemImage: "minus.circle", action: remove)
                    .buttonStyle(.glass)
                    .disabled(!canRemove)
                    .accessibilityIdentifier("playlist-remove-selected")
            }
        }
    }
}

private struct MacPlaylistOccurrenceRow: View {
    @Environment(\.macPlaybackPolicy) private var policy
    let model: MacAppModel
    let row: MacNumberedPlaylistEntry

    var body: some View {
        HStack(spacing: 12) {
            Text(row.number, format: .number.grouping(.never))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(minWidth: 28, alignment: .trailing)
                .accessibilityLabel("Playlist position \(row.number)")
            MacTrackArtwork(model: model, track: row.entry.track, size: 38).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.entry.track.title).fontWeight(.medium).lineLimit(1)
                Text(row.entry.track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                MacSongLabelLine(model: model, track: row.entry.track, compact: true)
            }
            Spacer(minLength: 16)
            Text(row.entry.track.album).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                .frame(maxWidth: 180, alignment: .leading)
            if policy == .downloadedOnly {
                Image(systemName: model.hasRetainedOriginal(for: row.entry.track)
                    ? "checkmark.circle.fill" : "icloud.slash")
                    .accessibilityLabel(model.hasRetainedOriginal(for: row.entry.track)
                        ? "Saved original available" : "Saved original missing")
            }
            Text(row.entry.track.duration.map(MacTime.string) ?? "—")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}

private struct MacPlaylistSuggestionsView: View {
    let model: MacAppModel
    let playlist: LocalPlaylist
    let addMusic: () -> Void
    @State private var suggestions: [MacPlaylistSuggestion] = []
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("A little more of what fits", systemImage: "sparkles")
                        .font(.system(.title2, design: .rounded).weight(.bold))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text("Based on artist and genre metadata in the music loaded on this Mac. Add only the songs you want.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 600, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let errorMessage { MacPlaylistErrorBanner(message: errorMessage, dismiss: { self.errorMessage = nil }) }
                LazyVStack(spacing: 0) {
                    ForEach(suggestions) { suggestion in
                        MacPlaylistSuggestionRow(model: model, suggestion: suggestion, playlistTitle: playlist.title, add: { add(suggestion.track) })
                    }
                }
                if suggestions.isEmpty && model.isBusy {
                    ProgressView("Loading your library…")
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if suggestions.isEmpty {
                    ContentUnavailableView {
                        Label(playlist.entries.isEmpty ? "Start with a few favourites" : "No clear matches yet", systemImage: "sparkles")
                    } description: {
                        Text(playlist.entries.isEmpty ? "Add a few songs so there’s an artist or genre to work from." : "There aren’t other songs with matching artists or genres in the music loaded on this Mac.")
                    } actions: {
                        Button("Browse Music", action: addMusic)
                            .buttonStyle(.glass)
                            .disabled(!model.canEditLocalPlaylists || model.isEditingLocalPlaylists)
                            .accessibilityIdentifier("playlist-suggestions-browse")
                    }
                }
            }
            .padding(24)
        }
        .onChange(of: playlist.entries, initial: true) { _, _ in updateSuggestions() }
        .onChange(of: model.tracks) { _, _ in updateSuggestions() }
        .onChange(of: model.downloadedTracks) { _, _ in updateSuggestions() }
    }

    private func updateSuggestions() {
        suggestions = model.playlistSuggestions(relatedTo: playlist.entries.map(\.track), excluding: Set(playlist.entries.map { $0.track.id }))
    }

    private func add(_ track: Track) {
        errorMessage = nil
        Task {
            do { try await model.appendToLocalPlaylist(id: playlist.id, tracks: [track]) }
            catch { errorMessage = macPlaylistError(error) }
        }
    }
}

private struct MacPlaylistSuggestionRow: View {
    let model: MacAppModel
    let suggestion: MacPlaylistSuggestion
    let playlistTitle: String
    let add: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 14) {
                    MacTrackArtwork(model: model, track: suggestion.track, size: 48)
                        .accessibilityHidden(true)
                    MacPlaylistSuggestionCopy(track: suggestion.track, reason: suggestion.reason)
                        .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)
                    MacPlaylistSuggestionAddButton(title: suggestion.track.title, playlistTitle: playlistTitle, canAdd: model.canEditLocalPlaylists && !model.isEditingLocalPlaylists, add: add)
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 12) {
                        MacTrackArtwork(model: model, track: suggestion.track, size: 40)
                            .accessibilityHidden(true)
                        MacPlaylistSuggestionCopy(track: suggestion.track, reason: suggestion.reason)
                    }
                    MacPlaylistSuggestionAddButton(title: suggestion.track.title, playlistTitle: playlistTitle, canAdd: model.canEditLocalPlaylists && !model.isEditingLocalPlaylists, add: add)
                }
            }
            .padding(.vertical, 12)
            Divider()
        }
    }
}

private struct MacPlaylistSuggestionCopy: View {
    let track: Track
    let reason: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(track.title).font(.headline).lineLimit(2)
            Text(track.artist).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            Text(reason).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .help("\(track.title) — \(track.artist)")
        .accessibilityElement(children: .combine)
    }
}

private struct MacPlaylistSuggestionAddButton: View {
    let title: String
    let playlistTitle: String
    let canAdd: Bool
    let add: () -> Void

    var body: some View {
        Button("Add", systemImage: "plus", action: add)
            .buttonStyle(.glass)
            .disabled(!canAdd)
            .accessibilityLabel("Add \(title) to \(playlistTitle)")
            .accessibilityIdentifier("playlist-suggestion-add")
    }
}

private struct MacMusicPickerCollection: Identifiable, Sendable {
    enum ID: Hashable {
        case album(MediaID)
        case local(UUID)
        case plex(MediaID)
    }
    let id: ID
    let title: String
    let subtitle: String
    let tracks: [Track]
    let seed: String
}

private struct MacPlaylistMusicPicker: View {
    let model: MacAppModel
    let playlistID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var mode = "songs"
    @State private var query = ""
    @State private var allTracks: [Track] = []
    @State private var filtered = MacOrderedSearch<Track>()
    private var visibleTracks: [Track] { filtered.rows }
    @State private var allCollections: [MacMusicPickerCollection] = []
    @State private var filteredCollections = MacOrderedSearch<MacMusicPickerCollection>()
    private var visibleCollections: [MacMusicPickerCollection] { filteredCollections.rows }
    @State private var selectedTracks: Set<MediaID> = []
    @State private var selectedCollections: Set<MacMusicPickerCollection.ID> = []
    @State private var skipExisting = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var chosenTracks: [Track] {
        if mode == "songs" { return allTracks.filter { selectedTracks.contains($0.id) } }
        return allCollections.filter { selectedCollections.contains($0.id) }.flatMap(\.tracks)
    }

    private var existingIDs: Set<MediaID> {
        Set(model.localPlaylists.first(where: { $0.id == playlistID })?.entries.map { $0.track.id } ?? [])
    }

    private var repeatedCount: Int { chosenTracks.count { existingIDs.contains($0.id) } }

    private var hiddenSelectionCount: Int {
        if mode == "songs" {
            selectedTracks.subtracting(Set(visibleTracks.map(\.id))).count
        } else {
            selectedCollections.subtracting(Set(visibleCollections.map(\.id))).count
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            MacPlaylistMusicPickerHeading(playlistTitle: model.localPlaylists.first(where: { $0.id == playlistID })?.title)
            MacPlaylistMusicPickerControls(mode: $mode, query: $query)
                .disabled(isSaving)
            MacPlaylistMusicPickerBrowser(
                model: model, mode: mode, tracks: visibleTracks, collections: visibleCollections,
                selectedTracks: $selectedTracks, selectedCollections: $selectedCollections,
                hasSources: mode == "songs" ? !allTracks.isEmpty : !allCollections.isEmpty,
                isSearching: !query.isEmpty, isLoading: model.isBusy, clearSearch: { query = "" }
            )
            .disabled(isSaving)
            if mode == "playlists" {
                Text("Plex playlists appear after their songs have been opened and fully loaded. Repeated songs keep their order.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            MacPlaylistMusicPickerSelection(
                selectedCount: chosenTracks.count, hiddenCount: hiddenSelectionCount,
                hasSelection: mode == "songs" ? !selectedTracks.isEmpty : !selectedCollections.isEmpty,
                selectsCollections: mode != "songs", repeatedCount: repeatedCount,
                skipExisting: $skipExisting,
                clearSelection: { selectedTracks = []; selectedCollections = [] }
            )
            .disabled(isSaving)
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("playlist-add-error")
            }
            if !model.canEditLocalPlaylists || !model.localPlaylists.contains(where: { $0.id == playlistID }) {
                Text("This playlist isn’t available for editing. Close this sheet and choose a playlist for the active person.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            MacPlaylistMusicPickerFooter(
                additionCount: chosenTracks.count - (skipExisting ? repeatedCount : 0), isSaving: isSaving,
                canAdd: !chosenTracks.isEmpty && !isSaving && !model.isEditingLocalPlaylists
                    && model.canEditLocalPlaylists && model.localPlaylists.contains(where: { $0.id == playlistID })
                    && (!skipExisting || repeatedCount < chosenTracks.count),
                cancel: { dismiss() }, add: commit
            )
        }
        .padding(26)
        .frame(minWidth: 420, idealWidth: 560, maxWidth: 700)
        .interactiveDismissDisabled(isSaving)
        .onChange(of: model.tracks, initial: true) { _, _ in updateMusic() }
        .onChange(of: model.downloadedTracks) { _, _ in updateMusic() }
        .onChange(of: model.localPlaylists) { _, _ in updateMusic() }
        .onChange(of: model.playlists) { _, _ in updateMusic() }
        .onChange(of: query) { _, _ in filterMusic() }
        .onDisappear { filtered.retire(); filteredCollections.retire() }
        .onChange(of: mode) { _, _ in
            selectedTracks = []
            selectedCollections = []
            updateMusic()
        }
    }

    private func filterMusic() {
        filtered.update(allTracks, term: query, accepts: { track, query in query.matches(track) })
        filteredCollections.update(allCollections, term: query, accepts: { row, query in
            if case .album = row.id { return row.tracks.contains { query.matches($0) } }
            return query.matches(playlistTitle: row.title)
        })
    }

    private func updateMusic() {
        var seen: Set<MediaID> = []
        allTracks = (model.tracks + model.downloadedTracks).filter { seen.insert($0.id).inserted }

        if mode == "albums" {
            allCollections = MacAlbum.grouped(allTracks).map { MacMusicPickerCollection(id: .album($0.id), title: $0.title, subtitle: $0.artist, tracks: $0.tracks, seed: $0.id.key) }
        } else {
            let local = model.localPlaylists.filter { $0.id != playlistID }.map { MacMusicPickerCollection(id: .local($0.id), title: $0.title, subtitle: "On This Mac", tracks: $0.entries.map(\.track), seed: $0.id.uuidString) }
            let remote = model.playlists.filter { !$0.entries.isEmpty && $0.totalCount == $0.entries.count }.map { MacMusicPickerCollection(id: .plex($0.id), title: $0.title, subtitle: "From Plex", tracks: $0.entries.map(\.track), seed: $0.id.key) }
            allCollections = local + remote
        }
        filterMusic()
        selectedTracks.formIntersection(Set(allTracks.map(\.id)))
        selectedCollections.formIntersection(Set(allCollections.map(\.id)))
    }

    private func commit() {
        guard !isSaving, !model.isEditingLocalPlaylists else { return }
        let tracks = skipExisting ? chosenTracks.filter { !existingIDs.contains($0.id) } : chosenTracks
        guard !tracks.isEmpty else { return }
        isSaving = true
        errorMessage = nil
        Task {
            do {
                try await model.appendToLocalPlaylist(id: playlistID, tracks: tracks)
                dismiss()
            } catch { errorMessage = macPlaylistError(error) }
            isSaving = false
        }
    }
}

private struct MacPlaylistMusicPickerHeading: View {
    let playlistTitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("On This Mac", systemImage: "desktopcomputer")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text("Add Music")
                .font(.system(.title2, design: .rounded).weight(.bold))
                .accessibilityAddTraits(.isHeader)
            if let playlistTitle {
                Text("To \(playlistTitle)")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct MacPlaylistMusicPickerControls: View {
    @Binding var mode: String
    @Binding var query: String

    var body: some View {
        VStack(spacing: 10) {
            Picker("Browse", selection: $mode) {
                Text("Songs").tag("songs")
                Text("Albums").tag("albums")
                Text("Playlists").tag("playlists")
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("playlist-add-browse-mode")
            TextField("Search your music", text: $query)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("playlist-add-search")
        }
    }
}

private struct MacPlaylistMusicPickerBrowser: View {
    let model: MacAppModel
    let mode: String
    let tracks: [Track]
    let collections: [MacMusicPickerCollection]
    @Binding var selectedTracks: Set<MediaID>
    @Binding var selectedCollections: Set<MacMusicPickerCollection.ID>
    let hasSources: Bool
    let isSearching: Bool
    let isLoading: Bool
    let clearSearch: () -> Void

    var body: some View {
        Group {
            if mode == "songs" {
                List(tracks, selection: $selectedTracks) { track in
                    MacPlaylistMusicPickerSongRow(model: model, track: track)
                        .tag(track.id)
                }
            } else {
                List(collections, selection: $selectedCollections) { collection in
                    MacPlaylistMusicPickerCollectionRow(model: model, collection: collection)
                        .tag(collection.id)
                }
            }
        }
        .listStyle(.inset)
        .frame(minHeight: 140, idealHeight: 240, maxHeight: 300)
        .clipShape(.rect(cornerRadius: 10))
        .overlay {
            if mode == "songs" ? tracks.isEmpty : collections.isEmpty {
                MacPlaylistMusicPickerEmptyState(mode: mode, hasSources: hasSources, isSearching: isSearching, isLoading: isLoading, clearSearch: clearSearch)
            }
        }
        .accessibilityIdentifier("playlist-add-browser")
    }
}

private struct MacPlaylistMusicPickerSongRow: View {
    let model: MacAppModel
    let track: Track

    var body: some View {
        HStack(spacing: 10) {
            MacTrackArtwork(model: model, track: track, size: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title).fontWeight(.medium).lineLimit(1)
                Text("\(track.artist) · \(track.album)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
        }
        .padding(.vertical, 3)
        .help("\(track.title) — \(track.artist) · \(track.album)")
        .accessibilityElement(children: .combine)
    }
}

private struct MacPlaylistMusicPickerCollectionRow: View {
    let model: MacAppModel
    let collection: MacMusicPickerCollection

    var body: some View {
        HStack(spacing: 12) {
            MacPlaylistArtwork(model: model, tracks: collection.tracks, seed: collection.seed, size: 46)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(collection.title).fontWeight(.medium).lineLimit(1)
                Text(collection.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text("\(collection.tracks.count) songs")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .help("\(collection.title) — \(collection.subtitle)")
        .accessibilityElement(children: .combine)
    }
}

private struct MacPlaylistMusicPickerEmptyState: View {
    let mode: String
    let hasSources: Bool
    let isSearching: Bool
    let isLoading: Bool
    let clearSearch: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            if isLoading && !hasSources {
                ProgressView("Loading music…").controlSize(.small)
            } else {
                Image(systemName: isSearching && hasSources ? "magnifyingglass" : "music.note.list")
                    .font(.title2).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(title).font(.headline)
                Text(message).font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if isSearching && hasSources {
                    Button("Clear Search", action: clearSearch)
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("playlist-add-clear-search")
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var title: LocalizedStringKey {
        if isSearching && hasSources {
            "No matching music"
        } else if mode == "playlists" {
            "No playlists ready to add"
        } else {
            "No music loaded yet"
        }
    }

    private var message: LocalizedStringKey {
        if isSearching && hasSources {
            "Try another name or clear the search. Your selection is kept."
        } else if mode == "playlists" {
            "Choose Songs or Albums, or open a Plex playlist to load its songs before returning here."
        } else {
            "Choose a music library or downloaded music, then return here to add songs."
        }
    }
}

private struct MacPlaylistMusicPickerSelection: View {
    let selectedCount: Int
    let hiddenCount: Int
    let hasSelection: Bool
    let selectsCollections: Bool
    let repeatedCount: Int
    @Binding var skipExisting: Bool
    let clearSelection: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("\(selectedCount) songs selected")
                    .font(.callout.weight(.medium))
                    .accessibilityIdentifier("playlist-add-selected-count")
                Spacer(minLength: 8)
                Button("Clear Selection", action: clearSelection)
                    .buttonStyle(.bordered)
                    .disabled(!hasSelection)
                    .accessibilityIdentifier("playlist-add-clear-selection")
            }
            if hiddenCount > 0 {
                Text(hiddenSelectionDetail)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("playlist-add-hidden-selection")
            }
            if selectedCount > 0 {
                Text("Songs are added in browse order. Albums and playlists keep their song order.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if repeatedCount > 0 {
                MacPlaylistDuplicatePolicy(selectedCount: selectedCount, repeatedCount: repeatedCount, skipExisting: $skipExisting)
            }
        }
    }

    private var hiddenSelectionDetail: LocalizedStringKey {
        if selectsCollections {
            "\(hiddenCount) selected collections are hidden by this search."
        } else {
            "\(hiddenCount) selected songs are hidden by this search."
        }
    }
}

private struct MacPlaylistDuplicatePolicy: View {
    let selectedCount: Int
    let repeatedCount: Int
    @Binding var skipExisting: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(repeatedCount) selected songs already appear in this playlist.")
                .font(.callout.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            Picker("Repeated songs", selection: $skipExisting) {
                Text("Add Again").tag(false)
                Text("Skip Existing").tag(true)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("playlist-add-duplicate-policy")
            if skipExisting {
                Text("\(selectedCount - repeatedCount) songs will be added; \(repeatedCount) already in this playlist will be skipped.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("All \(selectedCount) selected songs will be added in order, including repeats.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct MacPlaylistMusicPickerFooter: View {
    let additionCount: Int
    let isSaving: Bool
    let canAdd: Bool
    let cancel: () -> Void
    let add: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                MacPlaylistMusicPickerSaveStatus(additionCount: additionCount, isSaving: isSaving)
                Spacer(minLength: 12)
                MacPlaylistMusicPickerCommitButtons(isSaving: isSaving, canAdd: canAdd, cancel: cancel, add: add)
            }
            VStack(alignment: .leading, spacing: 12) {
                MacPlaylistMusicPickerSaveStatus(additionCount: additionCount, isSaving: isSaving)
                MacPlaylistMusicPickerCommitButtons(isSaving: isSaving, canAdd: canAdd, cancel: cancel, add: add)
            }
        }
        .controlSize(.regular)
    }
}

private struct MacPlaylistMusicPickerSaveStatus: View {
    let additionCount: Int
    let isSaving: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isSaving {
                ProgressView("Adding songs…").controlSize(.small)
            } else {
                Text("\(additionCount) songs to add")
                    .font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("playlist-add-preview-count")
            }
        }
    }
}

private struct MacPlaylistMusicPickerCommitButtons: View {
    let isSaving: Bool
    let canAdd: Bool
    let cancel: () -> Void
    let add: () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button("Cancel", role: .cancel, action: cancel)
                    .buttonStyle(.glass)
                    .disabled(isSaving)
                Button("Add Songs", action: add)
                    .buttonStyle(.glassProminent)
                    .disabled(!canAdd)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("playlist-add-confirm")
            }
        }
    }
}
