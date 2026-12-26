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
    private(set) var error: String?

    struct StoredState: Sendable {
        let playlists: [DevicePlaylist]
        let journal: [DevicePlaylistOperation]
    }

    typealias StateReader = @Sendable (LibraryStore, DeviceLibraryID) async throws -> StoredState
    @ObservationIgnored private var store: LibraryStore?
    @ObservationIgnored private var recordingIDs: [MediaID: LocalMusicID] = [:]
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
        recordingIDs = [:]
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

    /// Catalog reloads preserve the library lifetime and any accepted edit.
    func refresh(records: [LocalMusicRecord]) async {
        guard let library = libraryID else { return }
        updateRecordingIndex(records, library: library)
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

    func remove(_ occurrenceIDs: Set<UUID>, from id: DevicePlaylistID, expectedSessionID: UUID? = nil) async -> Bool {
        await edit(id, intent: .remove(occurrenceIDs.sorted { $0.uuidString < $1.uuidString }), expectedSessionID: expectedSessionID)
    }

    func move(_ occurrenceIDs: Set<UUID>, in id: DevicePlaylistID, after anchor: UUID?, expectedSessionID: UUID? = nil) async -> Bool {
        await edit(id, intent: .move(occurrenceIDs.sorted { $0.uuidString < $1.uuidString }, after: anchor),
                   expectedSessionID: expectedSessionID)
    }

    func delete(_ id: DevicePlaylistID, expectedSessionID: UUID? = nil) async -> Bool {
        await edit(id, intent: .delete, expectedSessionID: expectedSessionID)
    }

    func undo(_ id: DevicePlaylistID, expectedSessionID: UUID? = nil) async -> Bool {
        guard accepts(expectedSessionID), id.libraryID == libraryID, undoablePlaylistIDs.contains(id) else { return false }
        return await mutate(expectedSessionID: expectedSessionID) { store, library in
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
        return await mutate(expectedSessionID: expectedSessionID) { store, library in
            MutationOutcome(playlist: try store.editDevicePlaylist(id, in: library, intent: intent), id: id)
        } != nil
    }

    private func mutate(expectedSessionID: UUID?,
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
            isWorking = false
            error = nil
            return committed.outcome
        } catch {
            guard matches(library: library, session: session), operationID == mutation else { return nil }
            operationID = nil
            publicationID = UUID()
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

    private func updateRecordingIndex(_ records: [LocalMusicRecord], library: DeviceLibraryID) {
        var index: [MediaID: LocalMusicID] = [:]
        for record in records {
            guard record.id.libraryID == library, record.isValid else { recordingIDs = [:]; isCatalogValid = false; return }
            if record.availability == .removed { continue }
            guard index.updateValue(record.id, forKey: record.id.mediaID) == nil else { recordingIDs = [:]; isCatalogValid = false; return }
        }
        recordingIDs = index
        isCatalogValid = true
    }

    private func resolve(_ tracks: [Track]) -> [LocalMusicID]? {
        var result: [LocalMusicID] = []
        result.reserveCapacity(tracks.count)
        for track in tracks {
            guard let recording = recordingIDs[track.id] else {
                error = DevicePlaylistError.missingRecording.localizedDescription
                return nil
            }
            result.append(recording)
        }
        return result
    }

    private func accepts(_ expectedSessionID: UUID?) -> Bool {
        expectedSessionID == nil || expectedSessionID == librarySessionID
    }

    private func matches(library: DeviceLibraryID, session: UUID) -> Bool {
        libraryID == library && librarySessionID == session
    }

    private static func safeMessage(_ error: any Error) -> String {
        if let error = error as? DevicePlaylistError { return error.localizedDescription }
        if error is CancellationError { return "The playlist task was cancelled. Saved music remains available." }
        return "The playlist task could not finish. Saved playlists and originals have been preserved."
    }
}
