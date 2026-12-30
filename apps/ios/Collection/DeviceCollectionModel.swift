import Foundation
import Observation
import LibraryStore
import RevAMPedDomain

/// Presents device playlist metadata from the app's existing store; never authorizes Plex.
@MainActor @Observable
final class DeviceCollectionModel {
    private(set) var libraryID: DeviceLibraryID?
    /// A lifetime, including leaving and returning to the same library; refresh keeps it.
    private(set) var librarySessionID = UUID()
    private(set) var playlists: [DevicePlaylist] = []
    private(set) var journal: [DevicePlaylistOperation] = []
    private(set) var undoablePlaylistIDs: Set<DevicePlaylistID> = []
    private(set) var lastEditedPlaylistID: DevicePlaylistID?
    private(set) var isLoading = false
    private(set) var isWorking = false
    var error: String?

    @ObservationIgnored private let store: LibraryStore?
    @ObservationIgnored private var registryValidated = false
    @ObservationIgnored private var recordsByTrack: [MediaID: LocalMusicID] = [:]
    @ObservationIgnored private var availableRecords: [LocalMusicRecord] = []
    @ObservationIgnored private var pendingRecords: [LocalMusicRecord]?
    @ObservationIgnored private var readID = UUID()
    @ObservationIgnored private var operationID: UUID?
    @ObservationIgnored private let checkpoint: (@MainActor (Checkpoint) async -> Void)?
    @ObservationIgnored private let readCheckpoint: (@MainActor (LibraryStore, DeviceLibraryID) async throws -> Void)?

    /// Optional suspension points let isolated fixtures examine real store work, not replace it.
    enum Checkpoint { case beforeRead, afterWrite }

    init(store: LibraryStore?, checkpoint: (@MainActor (Checkpoint) async -> Void)? = nil,
         readCheckpoint: (@MainActor (LibraryStore, DeviceLibraryID) async throws -> Void)? = nil) {
        self.store = store
        self.checkpoint = checkpoint
        self.readCheckpoint = readCheckpoint
    }

    var canEdit: Bool { store != nil && libraryID != nil && registryValidated && !isLoading && !isWorking }

    /// Retires presentation synchronously. Already admitted durable writes are not cancelled.
    func deactivate() {
        librarySessionID = UUID(); readID = UUID(); operationID = nil
        libraryID = nil; registryValidated = false
        playlists = []; journal = []; undoablePlaylistIDs = []; lastEditedPlaylistID = nil
        recordsByTrack = [:]; availableRecords = []; pendingRecords = nil
        isLoading = false; isWorking = false; error = nil
    }

    func activate(library: DeviceLibraryID, records: [LocalMusicRecord]) async {
        if libraryID != library { deactivate(); libraryID = library }
        await refresh(records: records)
    }

    /// Same-library refresh neither replaces the edit lifetime nor interrupts its commit.
    func refresh(records: [LocalMusicRecord]) async {
        guard let libraryID else { return }
        if isWorking { pendingRecords = records; return }
        error = nil
        await load(library: libraryID, session: librarySessionID, records: records)
    }

    func playlist(_ id: DevicePlaylistID) -> DevicePlaylist? {
        guard id.libraryID == libraryID else { return nil }
        return playlists.first { $0.id == id }
    }

    func snapshot(_ id: DevicePlaylistID, expectedSessionID: UUID? = nil) async -> DevicePlaylistSnapshot? {
        guard let context = readContext(expectedSessionID), id.libraryID == context.library else { return nil }
        do {
            let value = try await context.store.devicePlaylist(id, in: context.library)
            return isCurrentRead(context) ? value : nil
        } catch { report(error, read: context); return nil }
    }

    @discardableResult
    func create(title: String, tracks: [Track] = [], expectedSessionID: UUID? = nil) async -> DevicePlaylist? {
        guard let context = begin(expectedSessionID), let recordings = recordingIDs(tracks, context: context) else { return nil }
        return await perform(.create(title, recordings), context: context)?.playlist
    }

    /// Saves the supplied order and repeats without issuing any playback or queue command.
    @discardableResult
    func createFromQueue(_ tracks: [Track], title: String, expectedSessionID: UUID? = nil) async -> DevicePlaylist? {
        await create(title: title, tracks: tracks, expectedSessionID: expectedSessionID)
    }

    @discardableResult
    func append(_ tracks: [Track], to id: DevicePlaylistID, expectedSessionID: UUID? = nil) async -> Bool {
        guard !tracks.isEmpty, let context = begin(expectedSessionID) else { return false }
        guard id.libraryID == context.library, let recordings = recordingIDs(tracks, context: context) else {
            finish(context); return false
        }
        return await perform(.edit(id, .append(recordings.map { .init(recordingID: $0) })), context: context) != nil
    }

    @discardableResult
    func rename(_ id: DevicePlaylistID, title: String, expectedSessionID: UUID? = nil) async -> Bool {
        await edit(id, intent: .rename(title), expectedSessionID: expectedSessionID)
    }

    @discardableResult
    func remove(_ occurrenceIDs: Set<UUID>, from reviewed: DevicePlaylist, expectedSessionID: UUID? = nil) async -> Bool {
        guard !occurrenceIDs.isEmpty else { return false }
        return await edit(reviewed.id, intent: .remove(Array(occurrenceIDs)), reviewed: reviewed, expectedSessionID: expectedSessionID)
    }

    @discardableResult
    func move(_ occurrenceIDs: Set<UUID>, in reviewed: DevicePlaylist, after anchor: UUID?, expectedSessionID: UUID? = nil) async -> Bool {
        guard !occurrenceIDs.isEmpty else { return false }
        return await edit(reviewed.id, intent: .move(Array(occurrenceIDs), after: anchor), reviewed: reviewed, expectedSessionID: expectedSessionID)
    }

    @discardableResult
    func delete(_ id: DevicePlaylistID, expectedSessionID: UUID? = nil) async -> Bool {
        await edit(id, intent: .delete, expectedSessionID: expectedSessionID)
    }

    @discardableResult
    func undo(_ id: DevicePlaylistID, expectedSessionID: UUID? = nil) async -> Bool {
        guard let context = begin(expectedSessionID) else { return false }
        guard id.libraryID == context.library, undoablePlaylistIDs.contains(id) else { finish(context); return false }
        return await perform(.undo(id), context: context) != nil
    }

    func export(_ id: DevicePlaylistID, expectedSessionID: UUID? = nil) async -> Data? {
        guard let context = readContext(expectedSessionID), id.libraryID == context.library else { return nil }
        do {
            let data = try await context.store.exportDevicePlaylist(id, in: context.library)
            return isCurrentRead(context) ? data : nil
        } catch { report(error, read: context); return nil }
    }

    func previewImport(_ data: Data, expectedSessionID: UUID? = nil) async -> DevicePlaylistImportPreview? {
        guard let context = readContext(expectedSessionID) else { return nil }
        do {
            let preview = try await context.store.previewDevicePlaylistImport(data, in: context.library)
            return isCurrentRead(context) ? preview : nil
        } catch { report(error, read: context); return nil }
    }

    /// Commits original backup bytes through the store's current-scope revalidation.
    @discardableResult
    func importBackup(_ data: Data, title: String? = nil, expectedSessionID: UUID? = nil) async -> DevicePlaylist? {
        guard let context = begin(expectedSessionID) else { return nil }
        return await perform(.importBackup(data, title), context: context)?.playlist
    }

    private struct Context {
        let store: LibraryStore
        let library: DeviceLibraryID
        let session: UUID
        let request: UUID
    }
    private struct State: Sendable {
        let recordsByTrack: [MediaID: LocalMusicID]
        let playlists: [DevicePlaylist]
        let journal: [DevicePlaylistOperation]
    }
    private struct Outcome: Sendable {
        let playlist: DevicePlaylist?
        let state: State
    }
    private struct PlaylistChanged: Error {}
    private enum Mutation: Sendable {
        case create(String, [LocalMusicID])
        case edit(DevicePlaylistID, DevicePlaylistIntent, reviewed: DevicePlaylist? = nil)
        case undo(DevicePlaylistID), importBackup(Data, String?)
    }

    private func readContext(_ expectedSessionID: UUID?) -> Context? {
        guard !Task.isCancelled, expectedSessionID == nil || expectedSessionID == librarySessionID,
              registryValidated, !isWorking, let libraryID, let store else { return nil }
        return .init(store: store, library: libraryID, session: librarySessionID, request: readID)
    }

    private func begin(_ expectedSessionID: UUID?) -> Context? {
        guard !Task.isCancelled, expectedSessionID == nil || expectedSessionID == librarySessionID,
              canEdit, let libraryID, let store else { return nil }
        let operation = UUID()
        operationID = operation; readID = UUID(); isWorking = true; error = nil
        return .init(store: store, library: libraryID, session: librarySessionID, request: operation)
    }

    private func isCurrent(_ context: Context) -> Bool {
        libraryID == context.library && librarySessionID == context.session && operationID == context.request
    }
    private func isCurrentRead(_ context: Context) -> Bool {
        !Task.isCancelled && libraryID == context.library && librarySessionID == context.session && readID == context.request
    }
    private func finish(_ context: Context) {
        guard isCurrent(context) else { return }
        operationID = nil; isWorking = false
    }

    /// Rejects the entire selection, preserving each admitted repeat in its original order.
    private func recordingIDs(_ tracks: [Track], context: Context) -> [LocalMusicID]? {
        var ids: [LocalMusicID] = []
        for track in tracks {
            guard let record = recordsByTrack[track.id], record.libraryID == context.library else {
                error = DevicePlaylistError.missingRecording.errorDescription
                finish(context); return nil
            }
            ids.append(record)
        }
        return ids
    }

    private func edit(_ id: DevicePlaylistID, intent: DevicePlaylistIntent, reviewed: DevicePlaylist? = nil, expectedSessionID: UUID?) async -> Bool {
        guard let context = begin(expectedSessionID) else { return false }
        guard id.libraryID == context.library else { finish(context); return false }
        return await perform(.edit(id, intent, reviewed: reviewed), context: context) != nil
    }

    private func perform(_ mutation: Mutation, context: Context) async -> Outcome? {
        defer { finish(context) }
        do {
            // Commit and read its canonical presentation in one visit to the same actor.
            let outcome = try await Self.commit(mutation, store: context.store, library: context.library, records: availableRecords)
            await checkpoint?(.afterWrite)
            guard isCurrent(context) else { return nil }
            publish(outcome.state)
            switch mutation {
            case .create, .importBackup: lastEditedPlaylistID = outcome.playlist?.id
            case .edit(let id, _, _), .undo(let id): lastEditedPlaylistID = id
            }
            await flushPending(context)
            return isCurrent(context) && !Task.isCancelled ? outcome : nil
        } catch {
            if isCurrent(context), !(error is CancellationError) {
                self.error = safeMessage(error)
                if error is PlaylistChanged, pendingRecords == nil { pendingRecords = availableRecords }
            }
            await flushPending(context)
            return nil
        }
    }

    private func flushPending(_ context: Context) async {
        while isCurrent(context), let records = pendingRecords {
            pendingRecords = nil
            await load(library: context.library, session: context.session, records: records)
        }
    }

    private func load(library: DeviceLibraryID, session: UUID, records: [LocalMusicRecord]) async {
        guard let store else {
            error = String(localized: "Your device library is unavailable. Playlist changes cannot be saved.")
            return
        }
        let ticket = UUID(); readID = ticket; isLoading = true
        defer { if readID == ticket { isLoading = false } }
        await checkpoint?(.beforeRead)
        guard libraryID == library, librarySessionID == session, readID == ticket, !Task.isCancelled else { return }
        do {
            let state = try await Self.read(store: store, library: library, records: records)
            try await readCheckpoint?(store, library)
            guard libraryID == library, librarySessionID == session, readID == ticket, !Task.isCancelled else { return }
            registryValidated = true; availableRecords = records
            publish(state)
        } catch {
            guard libraryID == library, librarySessionID == session, readID == ticket, !Task.isCancelled else { return }
            if error as? DevicePlaylistError == .invalidLibrary { registryValidated = false; recordsByTrack = [:] }
            if !(error is CancellationError) { self.error = safeMessage(error) }
        }
    }

    private func publish(_ state: State) {
        playlists = state.playlists; journal = state.journal
        undoablePlaylistIDs = Set(state.journal.map(\.playlistID))
        recordsByTrack = state.recordsByTrack
    }
    private func report(_ error: any Error, read context: Context) {
        if isCurrentRead(context), !(error is CancellationError) { self.error = safeMessage(error) }
    }
    private func safeMessage(_ error: any Error) -> String {
        if error is PlaylistChanged { return String(localized: "The playlist changed. Review the songs and their order before trying again.") }
        return (error as? DevicePlaylistError)?.errorDescription ?? String(localized: "Your device playlists could not be loaded or saved. Previously saved music remains available.")
    }

    /// Actor isolation keeps the playlist and journal read consistent without another store.
    private static func read(store: isolated LibraryStore, library: DeviceLibraryID, records: [LocalMusicRecord]) throws -> State {
        guard store.validateDeviceLibrary(library) else { throw DevicePlaylistError.invalidLibrary }
        let requested = Set(records.filter { $0.id.libraryID == library }.map(\.id))
        let current = store.localMusic(in: library).filter { requested.contains($0.id) }
        let index = Dictionary(current.lazy.map { ($0.id.mediaID, $0.id) }, uniquingKeysWith: { first, _ in first })
        return .init(recordsByTrack: index, playlists: try store.devicePlaylists(in: library),
                     journal: try store.devicePlaylistJournal(in: library))
    }

    private static func commit(_ mutation: Mutation, store: isolated LibraryStore, library: DeviceLibraryID, records: [LocalMusicRecord]) throws -> Outcome {
        guard store.validateDeviceLibrary(library) else { throw DevicePlaylistError.invalidLibrary }
        let playlist: DevicePlaylist?
        switch mutation {
        case .create(let title, let ids): playlist = try store.createDevicePlaylist(title: title, recordings: ids, in: library)
        case .edit(let id, let intent, let reviewed):
            // A drag or removal dialog can outlive a reorder of two identical songs.
            // Compare the reviewed occurrences and commit in one store actor turn.
            if let reviewed, try store.devicePlaylists(in: library).first(where: { $0.id == id }) != reviewed {
                throw PlaylistChanged()
            }
            playlist = try store.editDevicePlaylist(id, in: library, intent: intent)
        case .undo(let id): playlist = try store.undoDevicePlaylistEdit(id, in: library)
        case .importBackup(let data, let title): playlist = try store.importDevicePlaylist(data, title: title, in: library)
        }
        return .init(playlist: playlist, state: try read(store: store, library: library, records: records))
    }
}
