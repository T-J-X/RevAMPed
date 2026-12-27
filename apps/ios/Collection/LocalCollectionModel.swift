import Foundation
import Observation
import LibraryStore
import RevAMPedDomain

/// UI authority for account-scoped, device-local curation. It never submits edits to Plex.
@MainActor @Observable
final class LocalCollectionModel {
    private(set) var account: String?
    /// Changes across account lifetimes, including A → B → A; ordinary reloads keep it.
    private(set) var accountSessionID = UUID()
    private(set) var playlists: [LocalPlaylist] = []
    private(set) var smartCollections: [SmartCollection] = []
    private(set) var bookmarks: [ListeningBookmark] = []
    private(set) var tracks: [Track] = []
    private(set) var cachedTrackCount = 0
    private(set) var isLoading = false
    private(set) var isWorking = false
    private(set) var undoablePlaylistIDs: Set<UUID> = []
    private(set) var lastEditedPlaylistID: UUID?
    private(set) var playlistPositions: [UUID: [String: Int]] = [:]
    var error: String?

    @ObservationIgnored private let store: LibraryStore?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var operationID: UUID?
    @ObservationIgnored private var availableTracks: [Track] = []

    private let listeningHistory: PrivateListeningHistory?

    init(store: LibraryStore?, listeningHistory: PrivateListeningHistory? = nil) {
        self.store = store
        self.listeningHistory = listeningHistory
    }

    var listeningChangeID: UUID? { listeningHistory?.changeID }
    var hasListeningHistory: Bool {
        guard let account else { return false }
        return listeningHistory?.hasPermission(for: account) == true
    }

    var canEdit: Bool { account != nil && store != nil && !isWorking && !isLoading }

    /// Retires visible account state synchronously; durable edits and originals stay in the store.
    func deactivate() {
        generation = UUID()
        accountSessionID = UUID()
        operationID = nil
        account = nil
        playlists = []; smartCollections = []; bookmarks = []; tracks = []
        availableTracks = []
        cachedTrackCount = 0
        undoablePlaylistIDs = []; lastEditedPlaylistID = nil
        playlistPositions = [:]
        isLoading = false; isWorking = false; error = nil
    }

    /// Account changes clear private state immediately. Late responses cannot repopulate it.
    func activate(account: String?, tracks: [Track]) async {
        let ticket = UUID()
        generation = ticket
        if self.account != account {
            accountSessionID = UUID()
            cachedTrackCount = 0
            playlists = []; smartCollections = []; bookmarks = []; self.tracks = []
            undoablePlaylistIDs = []; lastEditedPlaylistID = nil
            playlistPositions = [:]
            operationID = nil; isWorking = false
        }
        self.account = account
        error = nil
        availableTracks = tracks.filter { $0.id.account == account }
        guard let account, let store else {
            cachedTrackCount = 0; isLoading = false
            if account != nil { error = String(localized: "Your local library is unavailable. Changes cannot be saved.") }
            return
        }
        isLoading = true
        await reload(store: store, account: account, ticket: ticket)
        if generation == ticket { isLoading = false }
    }

    func playlist(_ id: UUID) -> LocalPlaylist? { playlists.first { $0.id == id } }

    @discardableResult
    func create(title: String, tracks: [Track] = [], expectedAccountSessionID: UUID? = nil) async -> LocalPlaylist? {
        guard let context = begin(expectedAccountSessionID: expectedAccountSessionID) else { return nil }
        defer { finish(context.operation) }
        do {
            let playlist = try await context.store.createLocalPlaylist(
                title: title.trimmingCharacters(in: .whitespacesAndNewlines), account: context.account, tracks: tracks
            )
            await reloadAfterChange(context)
            return isCurrent(context) ? playlist : nil
        } catch { reportFailure(context); return nil }
    }

    @discardableResult
    func createFromQueue(_ tracks: [Track], title: String) async -> LocalPlaylist? {
        await create(title: title, tracks: tracks)
    }

    @discardableResult
    func append(_ tracks: [Track], to id: UUID, expectedAccountSessionID: UUID? = nil) async -> Bool {
        guard !tracks.isEmpty else { return false }
        return await edit(id, intent: .append(tracks.map { .init(id: UUID().uuidString, track: $0) }),
                          expectedAccountSessionID: expectedAccountSessionID)
    }

    @discardableResult
    func rename(_ id: UUID, title: String) async -> Bool {
        await edit(id, intent: .rename(title.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    @discardableResult
    func remove(_ occurrenceIDs: Set<String>, from id: UUID) async -> Bool {
        guard !occurrenceIDs.isEmpty else { return false }
        return await edit(id, intent: .remove(Array(occurrenceIDs)))
    }

    @discardableResult
    func move(_ occurrenceIDs: Set<String>, in id: UUID, after anchor: String?) async -> Bool {
        guard !occurrenceIDs.isEmpty else { return false }
        return await edit(id, intent: .move(Array(occurrenceIDs), after: anchor))
    }

    @discardableResult
    func delete(_ id: UUID) async -> Bool { await edit(id, intent: .delete) }

    func undo(_ id: UUID) async {
        guard let context = begin() else { return }
        defer { finish(context.operation) }
        do {
            try await context.store.undoLocalPlaylistEdit(id, account: context.account)
            await reloadAfterChange(context)
        } catch { reportFailure(context) }
    }

    func export(_ id: UUID) async -> Data? {
        guard let account, let store else { return nil }
        let ticket = generation
        do {
            let data = try await store.exportLocalPlaylist(id, account: account)
            return generation == ticket ? data : nil
        } catch { reportFailure(ticket); return nil }
    }

    func previewImport(_ data: Data) async -> PlaylistImportPreview? {
        guard let account, let store else { return nil }
        let ticket = generation
        do {
            let preview = try await store.previewPlaylistImport(data, account: account)
            return generation == ticket ? preview : nil
        } catch {
            if generation == ticket { self.error = String(localized: "This file is not a supported RevAMPed playlist backup. Choose a version 1 JSON backup smaller than 5 MB.") }
            return nil
        }
    }

    /// Resolve again at commit time; only a complete, current-account match may be imported.
    func importPlaylist(_ data: Data, title: String) async -> LocalPlaylist? {
        guard let context = begin() else { return nil }
        defer { finish(context.operation) }
        do {
            let previewGeneration = generation
            let preview = try await context.store.previewPlaylistImport(data, account: context.account)
            guard isCurrent(context), generation == previewGeneration else { return nil }
            guard preview.unresolved.isEmpty, preview.matched.count == preview.totalCount else {
                error = String(localized: "Some tracks are unavailable in your cached library. Nothing was imported. Keep the original backup and refresh the matching library before trying again.")
                return nil
            }
            let playlist = try await context.store.createLocalPlaylist(
                title: title.trimmingCharacters(in: .whitespacesAndNewlines), account: context.account,
                tracks: preview.matched.map(\.track)
            )
            await reloadAfterChange(context)
            return isCurrent(context) ? playlist : nil
        } catch { reportFailure(context); return nil }
    }

    func evaluate(_ rules: [SmartRule]) async -> [Track] {
        guard let account, let store else { return [] }
        let ticket = generation
        let usesHistory = rules.contains(.unplayed)
        let version = listeningChangeID
        let evidence = usesHistory ? listeningHistory?.playedIDs(for: account) : nil
        let result = await store.evaluate(.init(account: account, title: "Preview", rules: rules), knownListening: evidence)
        guard generation == ticket, !usesHistory || version == listeningChangeID else { return [] }
        return result
    }

    @discardableResult
    func saveSmartCollection(title: String, rules: [SmartRule]) async -> Bool {
        guard !rules.isEmpty, !rules.contains(.unplayed) || hasListeningHistory, let context = begin() else { return false }
        defer { finish(context.operation) }
        do {
            try await context.store.saveSmartCollection(.init(
                account: context.account, title: title.trimmingCharacters(in: .whitespacesAndNewlines), rules: rules
            ))
            await reloadAfterChange(context)
            return isCurrent(context)
        } catch { reportFailure(context); return false }
    }

    /// A bookmark is tied to the exact source part, not a title or a different edition.
    @discardableResult
    func bookmark(track: Track, sourcePartID: String, position: Double, title: String) async -> Bool {
        guard track.parts.contains(where: { $0.id == sourcePartID }), position.isFinite, position >= 0,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let context = begin() else { return false }
        defer { finish(context.operation) }
        do {
            try await context.store.saveBookmark(.init(
                trackID: track.id, sourcePartID: sourcePartID,
                title: title.trimmingCharacters(in: .whitespacesAndNewlines), position: position
            ), account: context.account)
            await reloadAfterChange(context)
            return isCurrent(context)
        } catch { reportFailure(context); return false }
    }

    private struct Context {
        let store: LibraryStore
        let account: String
        let accountSessionID: UUID
        let operation: UUID
    }

    private func begin(expectedAccountSessionID: UUID? = nil) -> Context? {
        guard expectedAccountSessionID == nil || expectedAccountSessionID == accountSessionID,
              canEdit, let store, let account else { return nil }
        let operation = UUID()
        operationID = operation; isWorking = true; error = nil
        return .init(store: store, account: account, accountSessionID: accountSessionID, operation: operation)
    }

    private func finish(_ operation: UUID) {
        guard operationID == operation else { return }
        operationID = nil; isWorking = false
    }

    private func edit(_ id: UUID, intent: PlaylistOperation.Intent, expectedAccountSessionID: UUID? = nil) async -> Bool {
        guard let context = begin(expectedAccountSessionID: expectedAccountSessionID) else { return false }
        defer { finish(context.operation) }
        do {
            _ = try await context.store.editLocalPlaylist(id, account: context.account, intent: intent)
            await reloadAfterChange(context)
            return isCurrent(context)
        } catch { reportFailure(context); return false }
    }

    private func reloadAfterChange(_ context: Context) async {
        guard isCurrent(context) else { return }
        await reload(store: context.store, account: context.account, ticket: generation)
    }

    private func reload(store: LibraryStore, account: String, ticket: UUID) async {
        let playlists = await store.localPlaylists(account: account)
        let journal = await store.playlistJournal(account: account)
        let smart = await store.smartCollections(account: account)
        let bookmarks = await store.bookmarks(account: account)
        let cached = await store.evaluate(.init(account: account, title: "Cached library", rules: []))
        guard generation == ticket else { return }
        let prepared = await CollectionCatalogIndex.prepare(playlists: playlists, cached: cached, available: availableTracks)
        guard generation == ticket else { return }
        self.playlists = prepared.playlists
        playlistPositions = prepared.positions
        smartCollections = smart
        self.bookmarks = bookmarks
        undoablePlaylistIDs = Set(journal.map(\.playlistID))
        lastEditedPlaylistID = journal.last?.playlistID
        cachedTrackCount = cached.count
        tracks = prepared.tracks
    }

    private func isCurrent(_ context: Context) -> Bool {
        account == context.account && accountSessionID == context.accountSessionID
            && operationID == context.operation
    }

    private func reportFailure(_ context: Context) {
        guard isCurrent(context) else { return }
        error = String(localized: "The change could not be saved. Your previous saved collection is still available. Please try again.")
    }

    private func reportFailure(_ ticket: UUID) {
        guard generation == ticket else { return }
        error = String(localized: "The change could not be saved. Your previous saved collection is still available. Please try again.")
    }
}

/// Skipping existing songs never collapses repetitions within the incoming authored sequence.
enum LocalPlaylistAdditionDuplicatePolicy {
    case addAgain, skipExisting

    func tracksToAdd(_ incoming: [Track], existing: Set<MediaID>) -> [Track] {
        switch self {
        case .addAgain: incoming
        case .skipExisting: incoming.filter { !existing.contains($0.id) }
        }
    }
}

private struct CollectionCatalogIndex: Sendable {
    let playlists: [LocalPlaylist]
    let positions: [UUID: [String: Int]]
    let tracks: [Track]

    @concurrent static func prepare(playlists: [LocalPlaylist], cached: [Track], available: [Track]) async -> Self {
        let positions = Dictionary(playlists.map { playlist in
            (playlist.id, Dictionary(playlist.entries.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first }))
        }, uniquingKeysWith: { first, _ in first })
        var unique: [MediaID: Track] = [:]
        for track in cached { unique[track.id] = track }
        for track in available { unique[track.id] = track }
        let tracks = unique.values.sorted {
            if $0.title != $1.title { return $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            if $0.artist != $1.artist { return $0.artist.localizedStandardCompare($1.artist) == .orderedAscending }
            return [$0.id.server, $0.id.library, $0.id.key].lexicographicallyPrecedes([$1.id.server, $1.id.library, $1.id.key])
        }
        return .init(playlists: playlists.sorted { $0.updatedAt > $1.updatedAt }, positions: positions, tracks: tracks)
    }
}

enum CollectionFileReader {
    @concurrent static func read(_ url: URL) async throws -> Data {
        guard url.isFileURL else { throw LibraryStoreError.invalidPlaylist }
        #if canImport(Darwin)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #endif
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 5_242_881) ?? Data()
        guard data.count <= 5_242_880 else { throw LibraryStoreError.invalidPlaylist }
        return data
    }
}
