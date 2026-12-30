import Foundation
import LibraryStore
import Observation
import RevAMPedDomain

/// Device playlist presentation using the app's existing durable store and recording registry.
@MainActor
@Observable
final class MacDeviceCollectionModel {
    private(set) var libraryID: DeviceLibraryID?
    private(set) var librarySessionID = UUID()
    private(set) var playlists: [DevicePlaylist] = []
    private(set) var journal: [DevicePlaylistOperation] = []
    private(set) var undoablePlaylistIDs: Set<DevicePlaylistID> = []
    private(set) var lastEditedPlaylistID: DevicePlaylistID?
    private(set) var isLoading = false
    private(set) var isWorking = false
    /// Creating a different list must not silence a pending Play. Only
    /// edits and undo can invalidate an already displayed playlist.
    private(set) var editingPlaylistID: DevicePlaylistID?
    private(set) var error: String?

    struct StoredState: Sendable {
        let playlists: [DevicePlaylist]
        let journal: [DevicePlaylistOperation]
    }

    typealias StateReader = @Sendable (LibraryStore, DeviceLibraryID) async throws -> StoredState
    @ObservationIgnored private var store: LibraryStore?
    @ObservationIgnored private var catalog: DeviceMusicProjection?
    @ObservationIgnored private var catalogRequest = UUID()
    @ObservationIgnored private var readID = UUID()
    @ObservationIgnored private var publicationID = UUID()
    @ObservationIgnored private var operationID: UUID?
    @ObservationIgnored private let stateReader: StateReader
    @ObservationIgnored private let beforeCommit: @Sendable () async -> Void
    @ObservationIgnored private let afterCommit: @Sendable () async -> Void
    private var isReady = false
    private var isCatalogValid = false

    var canEdit: Bool { libraryID != nil && store != nil && isReady && isCatalogValid && !isWorking }

    /// Optional hooks suspend actual store operations for isolated lifetime fixtures only.
    init(store: LibraryStore?, stateReader: StateReader? = nil,
         beforeCommit: (@Sendable () async -> Void)? = nil,
         afterCommit: (@Sendable () async -> Void)? = nil) {
        self.store = store
        self.stateReader = stateReader ?? { store, library in
            try await Self.readState(store: store, library: library)
        }
        self.beforeCommit = beforeCommit ?? {}
        self.afterCommit = afterCommit ?? {}
    }

    /// Binds the same actor opened by MacAppModel; changing storage invalidates presentation.
    func configure(store: LibraryStore?) {
        guard self.store !== store else { return }
        deactivate()
        self.store = store
    }

    /// Invalidation is synchronous. Already admitted durable edits are not cancelled.
    func deactivate() {
        librarySessionID = UUID()
        libraryID = nil
        catalog = nil
        catalogRequest = UUID()
        playlists = []
        journal = []
        undoablePlaylistIDs = []
        lastEditedPlaylistID = nil
        readID = UUID()
        publicationID = UUID()
        operationID = nil
        isReady = false
        isCatalogValid = false
        isLoading = false
        editingPlaylistID = nil
        isWorking = false
        error = nil
    }

    func activate(library: DeviceLibraryID, records: [LocalMusicRecord]) async {
        if libraryID != library {
            deactivate()
            libraryID = library
        }
        await refresh(records: records)
    }

    /// The app publishes this exact projection to search, playback and
    /// playlists. Direct record readers prepare with the same off-main API.
    func activate(library: DeviceLibraryID, projection: DeviceMusicProjection) async {
        if libraryID != library {
            deactivate()
            libraryID = library
        }
        await refresh(projection: projection)
    }

    func refresh(records: [LocalMusicRecord]) async {
        guard let library = libraryID else { return }
        let generation = UUID()
        catalogRequest = generation
        let result = try? await DeviceMusicProjection.prepare(library: library, records: records)
        guard libraryID == library, catalogRequest == generation, !Task.isCancelled else { return }
        await refresh(projection: result)
    }

    /// Catalog reloads preserve the library lifetime and any accepted edit.
    func refresh(projection: DeviceMusicProjection?) async {
        guard let library = libraryID else { return }
        catalogRequest = UUID()
        catalog = projection?.libraryID == library ? projection : nil
        isCatalogValid = catalog != nil
        guard let store else {
            error = "Music storage is unavailable. Saved playlists and originals have been preserved."
            return
        }
        let session = librarySessionID, request = UUID(), publication = publicationID
        let pendingOperation = operationID
        readID = request
        isLoading = true
        defer { if librarySessionID == session, readID == request { isLoading = false } }
        do {
            let state = try await stateReader(store, library)
            guard matches(library: library, session: session), readID == request,
                  publicationID == publication, operationID == pendingOperation, !isWorking, !Task.isCancelled else { return }
            publish(state)
            isReady = true
            error = isCatalogValid ? nil : DevicePlaylistError.invalidLibrary.localizedDescription
        } catch {
            guard matches(library: library, session: session), readID == request,
                  publicationID == publication, operationID == pendingOperation, !isWorking, !Task.isCancelled else { return }
            self.error = Self.safeMessage(error)
        }
    }

    func playlist(_ id: DevicePlaylistID) -> DevicePlaylist? {
        guard id.libraryID == libraryID else { return nil }
        return playlists.first { $0.id == id }
    }

    func snapshot(_ id: DevicePlaylistID, expectedSessionID: UUID? = nil) async -> DevicePlaylistSnapshot? {
        await read(expectedSessionID: expectedSessionID, playlistID: id) { store, library in
            try await store.devicePlaylist(id, in: library)
        } ?? nil
    }

    func create(title: String, tracks: [Track] = [], expectedSessionID: UUID? = nil) async -> DevicePlaylist? {
        guard accepts(expectedSessionID), let ids = resolve(tracks) else { return nil }
        return await mutate(expectedSessionID: expectedSessionID) { store, library in
            let playlist = try store.createDevicePlaylist(title: title, recordings: ids, in: library)
            return MutationOutcome(playlist: playlist, id: playlist.id)
        }?.playlist
    }

    func createFromQueue(_ tracks: [Track], title: String, expectedSessionID: UUID? = nil) async -> DevicePlaylist? {
        await create(title: title, tracks: tracks, expectedSessionID: expectedSessionID)
    }

    func append(_ tracks: [Track], to id: DevicePlaylistID, expectedSessionID: UUID? = nil) async -> Bool {
        guard accepts(expectedSessionID), let ids = resolve(tracks) else { return false }
        return await edit(id, intent: .append(ids.map { DevicePlaylistEntry(recordingID: $0) }),
                          expectedSessionID: expectedSessionID)
    }

    func rename(_ id: DevicePlaylistID, title: String, expectedSessionID: UUID? = nil) async -> Bool {
        await edit(id, intent: .rename(title), expectedSessionID: expectedSessionID)
    }

    private struct PlaylistChanged: Error {}

    func remove(_ occurrenceIDs: Set<UUID>, from reviewed: DevicePlaylist, expectedSessionID: UUID? = nil) async -> Bool {
        await editRows(occurrenceIDs, in: reviewed, expectedSessionID: expectedSessionID) { .remove($0) }
    }

    func move(_ occurrenceIDs: Set<UUID>, in reviewed: DevicePlaylist, after anchor: UUID?, expectedSessionID: UUID? = nil) async -> Bool {
        await editRows(occurrenceIDs, in: reviewed, expectedSessionID: expectedSessionID) { .move($0, after: anchor) }
    }

    private func editRows(_ occurrenceIDs: Set<UUID>, in reviewed: DevicePlaylist, expectedSessionID: UUID?,
                          intent: ([UUID]) -> DevicePlaylistIntent) async -> Bool {
        guard accepts(expectedSessionID), reviewed.id.libraryID == libraryID, !occurrenceIDs.isEmpty else { return false }
        guard !isLoading, playlist(reviewed.id) == reviewed else {
            error = Self.safeMessage(PlaylistChanged())
            return false
        }
        let change = intent(occurrenceIDs.sorted { $0.uuidString < $1.uuidString })
        return await mutate(expectedSessionID: expectedSessionID, editing: reviewed.id) { store, library in
            // A second window can change the order without retiring any of the
            // selected occurrences or the anchor. Compare and edit in one store turn.
            guard try store.devicePlaylists(in: library).first(where: { $0.id == reviewed.id }) == reviewed else {
                throw PlaylistChanged()
            }
            let result = try store.editDevicePlaylist(reviewed.id, in: library, intent: change)
            return MutationOutcome(playlist: result, id: reviewed.id)
        } != nil
    }

    func delete(_ id: DevicePlaylistID, expectedSessionID: UUID? = nil) async -> Bool {
        await edit(id, intent: .delete, expectedSessionID: expectedSessionID)
    }

    func undo(_ id: DevicePlaylistID, expectedSessionID: UUID? = nil) async -> Bool {
        guard accepts(expectedSessionID), id.libraryID == libraryID, undoablePlaylistIDs.contains(id) else { return false }
        return await mutate(expectedSessionID: expectedSessionID, editing: id) { store, library in
            MutationOutcome(playlist: try store.undoDevicePlaylistEdit(id, in: library), id: id)
        } != nil
    }

    func export(_ id: DevicePlaylistID, expectedSessionID: UUID? = nil) async -> Data? {
        await read(expectedSessionID: expectedSessionID, playlistID: id) { store, library in
            try await store.exportDevicePlaylist(id, in: library)
        }
    }

    func previewImport(_ data: Data, expectedSessionID: UUID? = nil) async -> DevicePlaylistImportPreview? {
        await read(expectedSessionID: expectedSessionID) { store, library in
            try await store.previewDevicePlaylistImport(data, in: library)
        }
    }

    func importBackup(_ data: Data, title: String? = nil, expectedSessionID: UUID? = nil) async -> DevicePlaylist? {
        await mutate(expectedSessionID: expectedSessionID) { store, library in
            let playlist = try store.importDevicePlaylist(data, title: title, in: library)
            return MutationOutcome(playlist: playlist, id: playlist.id)
        }?.playlist
    }

    private struct MutationOutcome: Sendable {
        let playlist: DevicePlaylist?
        let id: DevicePlaylistID
    }
    private struct CommittedState: Sendable {
        let outcome: MutationOutcome
        let state: StoredState
    }

    private func edit(_ id: DevicePlaylistID, intent: DevicePlaylistIntent, expectedSessionID: UUID?) async -> Bool {
        guard accepts(expectedSessionID), id.libraryID == libraryID else { return false }
        return await mutate(expectedSessionID: expectedSessionID, editing: id) { store, library in
            MutationOutcome(playlist: try store.editDevicePlaylist(id, in: library, intent: intent), id: id)
        } != nil
    }

    private func mutate(expectedSessionID: UUID?, editing target: DevicePlaylistID? = nil,
                        operation: @escaping @Sendable (isolated LibraryStore, DeviceLibraryID) throws -> MutationOutcome) async -> MutationOutcome? {
        guard accepts(expectedSessionID), let library = libraryID, let store else { return nil }
        guard canEdit else {
            error = isWorking ? "A playlist change is still being saved." : "Open this device library before editing playlists."
            return nil
        }
        guard !Task.isCancelled else { error = "The playlist task was cancelled."; return nil }
        let session = librarySessionID, mutation = UUID()
        operationID = mutation
        publicationID = UUID()
        readID = UUID()
        isLoading = false
        editingPlaylistID = target
        isWorking = true
        error = nil
        do {
            await beforeCommit()
            // Admission captured this library. A departing accepted edit stays in
            // that store scope; only its later presentation is invalidated.
            let committed = try await Self.commit(store: store, library: library, operation: operation)
            await afterCommit()
            guard matches(library: library, session: session), operationID == mutation else { return nil }
            publish(committed.state)
            lastEditedPlaylistID = committed.outcome.id
            operationID = nil
            publicationID = UUID()
            editingPlaylistID = nil
            isWorking = false
            error = nil
            return committed.outcome
        } catch {
            guard matches(library: library, session: session), operationID == mutation else { return nil }
            operationID = nil
            publicationID = UUID()
            editingPlaylistID = nil
            isWorking = false
            self.error = Self.safeMessage(error)
            return nil
        }
    }

    private func read<Value: Sendable>(expectedSessionID: UUID?, playlistID: DevicePlaylistID? = nil,
                                     operation: @escaping @Sendable (LibraryStore, DeviceLibraryID) async throws -> Value) async -> Value? {
        guard accepts(expectedSessionID), let library = libraryID, let store, isReady,
              playlistID == nil || playlistID?.libraryID == library else { return nil }
        let session = librarySessionID, publication = publicationID
        do {
            let value = try await operation(store, library)
            guard matches(library: library, session: session), publicationID == publication, !Task.isCancelled else { return nil }
            return value
        } catch {
            guard matches(library: library, session: session), publicationID == publication, !Task.isCancelled else { return nil }
            self.error = Self.safeMessage(error)
            return nil
        }
    }

    /// Both reads execute in one actor turn, with no suspension between snapshots.
    static func readState(store: isolated LibraryStore, library: DeviceLibraryID) throws -> StoredState {
        StoredState(playlists: try store.devicePlaylists(in: library), journal: try store.devicePlaylistJournal(in: library))
    }

    private static func commit(store: isolated LibraryStore, library: DeviceLibraryID,
                               operation: @Sendable (isolated LibraryStore, DeviceLibraryID) throws -> MutationOutcome) throws -> CommittedState {
        let outcome = try operation(store, library)
        return CommittedState(outcome: outcome, state: try readState(store: store, library: library))
    }

    private func publish(_ state: StoredState) {
        playlists = state.playlists
        journal = state.journal
        undoablePlaylistIDs = Set(state.journal.map(\.playlistID))
    }

    private func resolve(_ tracks: [Track]) -> [LocalMusicID]? {
        guard let selected = catalog?.playlistIDs(for: tracks, in: libraryID) else {
            error = DevicePlaylistError.missingRecording.localizedDescription
            return nil
        }
        return tracks.compactMap { selected[$0.id] }
    }

    private func accepts(_ expectedSessionID: UUID?) -> Bool {
        expectedSessionID == nil || expectedSessionID == librarySessionID
    }

    private func matches(library: DeviceLibraryID, session: UUID) -> Bool {
        libraryID == library && librarySessionID == session
    }

    private static func safeMessage(_ error: any Error) -> String {
        if error is PlaylistChanged { return "The playlist changed. Reload it and review the selected songs and their order before trying again." }
        if let error = error as? DevicePlaylistError { return error.localizedDescription }
        if error is CancellationError { return "The playlist task was cancelled. Saved music remains available." }
        return "The playlist task could not finish. Saved playlists and originals have been preserved."
    }
}

extension DeviceMusicProjection {
    /// Query only the selected songs. Missing registered rows remain valid
    /// playlist members but never qualify for playback. Preserve repetitions
    /// by walking the chosen sequence after this membership check.
    func playlistIDs(for tracks: [Track], in library: DeviceLibraryID?) -> [MediaID: LocalMusicID]? {
        guard libraryID == library else { return nil }
        var selected: [MediaID: LocalMusicID] = [:]
        for track in tracks {
            guard let record = record(for: track.id), (playableTrack(for: track.id) ?? record.track) == track
            else { return nil }
            selected[track.id] = record.id
        }
        return selected
    }
}
