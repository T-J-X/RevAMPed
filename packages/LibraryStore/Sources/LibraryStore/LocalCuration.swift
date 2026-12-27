import Foundation
import RevAMPedDomain

/// An explicitly device-local static playlist. It has no implied Plex synchronization status.
public struct LocalPlaylist: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let account: String
    public var title: String
    public var entries: [PlaylistEntry]
    public var updatedAt: Date
    public init(id: UUID = UUID(), account: String, title: String, entries: [PlaylistEntry] = [], updatedAt: Date = .now) {
        self.id = id; self.account = account; self.title = title; self.entries = entries; self.updatedAt = updatedAt
    }
}

/// A durable local change journal. Local operation IDs do not imply remote idempotency.
public struct PlaylistOperation: Codable, Sendable, Identifiable {
    public enum Intent: Codable, Sendable { case create, rename(String), append([PlaylistEntry]), remove([String]), move([String], after: String?), delete }
    public let id: UUID
    public let account: String
    public let playlistID: UUID
    public let base: LocalPlaylist?
    public let intent: Intent
    public let createdAt: Date
    /// Remote submission is intentionally unavailable until verified reconciliation is implemented.
    public var isLocalOnly: Bool { true }
}

/// Named playback position tied to a specific source part, rather than a title match.
public struct ListeningBookmark: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let trackID: MediaID
    public let sourcePartID: String
    public var title: String
    public var position: Double
    public init(id: UUID = UUID(), trackID: MediaID, sourcePartID: String, title: String, position: Double) {
        self.id = id; self.trackID = trackID; self.sourcePartID = sourcePartID; self.title = title; self.position = position
    }
}

/// Actual listened time supplied once by the playback authority; seeking is not listened time.
public struct ListeningEvent: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let trackID: MediaID
    public let listenedSeconds: Double
    public let endedAt: Date
    public init(id: UUID, trackID: MediaID, listenedSeconds: Double, endedAt: Date = .now) {
        self.id = id; self.trackID = trackID; self.listenedSeconds = listenedSeconds; self.endedAt = endedAt
    }
}

/// Explainable local predicates. Missing values never masquerade as zero.
public enum SmartRule: Codable, Hashable, Sendable {
    case minimumRating(Int), genre(String), years(ClosedRange<Int>), downloaded, unplayed, text(String)
}

/// A saved rule evaluated only over this device's cached catalog and retained files.
public struct SmartCollection: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let account: String
    public var title: String
    public var rules: [SmartRule]
    public init(id: UUID = UUID(), account: String, title: String, rules: [SmartRule]) {
        self.id = id; self.account = account; self.title = title; self.rules = rules
    }
}

/// A bounded backup import never silently drops unresolved occurrences.
public struct PlaylistImportPreview: Sendable {
    public let title: String
    public let matched: [PlaylistEntry]
    public let unresolved: [PlaylistEntry]
    public let totalCount: Int
}

private struct PlaylistBackup: Codable {
    let version: Int
    let playlist: LocalPlaylist
}

extension LibraryStore {
    /// Device-local playlists for the selected account, never another account's curation.
    public func localPlaylists(account: String) -> [LocalPlaylist] { manifest.playlists.filter { $0.account == account } }
    /// Pending local intent remains exportable and inspectable even when Plex is unavailable.
    public func playlistJournal(account: String) -> [PlaylistOperation] { manifest.outbox.filter { $0.account == account } }

    /// Creates an empty or populated local playlist in the same transaction as its recovery journal.
    @discardableResult public func createLocalPlaylist(title: String, account: String, tracks: [Track] = []) throws -> LocalPlaylist {
        let entries = tracks.map { PlaylistEntry(id: UUID().uuidString, track: $0) }
        let playlist = LocalPlaylist(account: account, title: title, entries: entries)
        try validatePlaylist(playlist)
        var next = manifest; next.playlists.append(playlist)
        next.outbox.append(.init(id: UUID(), account: account, playlistID: playlist.id, base: nil, intent: .create, createdAt: .now))
        try commit(next); return playlist
    }

    /// Applies an occurrence-based edit and its recoverable base atomically. Move order follows the
    /// canonical playlist, never the order of a filtered UI selection. A nil anchor means the front.
    @discardableResult public func editLocalPlaylist(_ id: UUID, account: String, intent: PlaylistOperation.Intent) throws -> LocalPlaylist? {
        guard let index = manifest.playlists.firstIndex(where: { $0.id == id && $0.account == account }) else { throw LibraryStoreError.missingPlaylist }
        let base = manifest.playlists[index]
        var edited = base
        switch intent {
        case .create: throw LibraryStoreError.invalidPlaylist
        case .rename(let title): edited.title = title
        case .append(let entries): edited.entries.append(contentsOf: entries)
        case .remove(let ids):
            let selected = Set(ids)
            guard selected.isSubset(of: Set(edited.entries.map(\.id))) else { throw LibraryStoreError.missingOccurrence }
            edited.entries.removeAll { selected.contains($0.id) }
        case .move(let ids, let anchor):
            let selected = Set(ids)
            guard !selected.isEmpty, selected.count == ids.count, selected.isSubset(of: Set(edited.entries.map(\.id))),
                  anchor == nil || (!selected.contains(anchor!) && edited.entries.contains(where: { $0.id == anchor })) else {
                throw LibraryStoreError.missingOccurrence
            }
            let moved = edited.entries.filter { selected.contains($0.id) }
            edited.entries.removeAll { selected.contains($0.id) }
            let target = anchor.flatMap { value in edited.entries.firstIndex(where: { $0.id == value }).map { $0 + 1 } } ?? 0
            edited.entries.insert(contentsOf: moved, at: target)
        case .delete: break
        }
        edited.updatedAt = .now
        try validatePlaylist(edited)
        var next = manifest
        if case .delete = intent { next.playlists.remove(at: index) } else { next.playlists[index] = edited }
        next.outbox.append(.init(id: UUID(), account: account, playlistID: id, base: base, intent: intent, createdAt: .now))
        try commit(next)
        if case .delete = intent { return nil }
        return edited
    }

    /// Undoes only the latest local edit to a playlist; its base is restored with duplicates intact.
    public func undoLocalPlaylistEdit(_ id: UUID, account: String) throws {
        guard let operationIndex = manifest.outbox.lastIndex(where: { $0.playlistID == id && $0.account == account }) else { return }
        let operation = manifest.outbox[operationIndex]
        var next = manifest
        next.playlists.removeAll { $0.id == id && $0.account == account }
        if let base = operation.base { next.playlists.append(base) }
        next.outbox.remove(at: operationIndex)
        try commit(next)
    }

    /// Exports versioned JSON with stable identities/order and no media or artwork URLs.
    public func exportLocalPlaylist(_ id: UUID, account: String) throws -> Data {
        guard var playlist = manifest.playlists.first(where: { $0.id == id && $0.account == account }) else { throw LibraryStoreError.missingPlaylist }
        playlist.entries = playlist.entries.map { entry in
            var track = entry.track; track.parts = []; track.artworkPath = nil
            return .init(id: entry.id, track: track)
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(PlaylistBackup(version: 1, playlist: playlist))
    }

    /// Resolves exact scoped identities from a bounded backup. Unmatched entries remain explicit.
    public func previewPlaylistImport(_ data: Data, account: String) throws -> PlaylistImportPreview {
        guard data.count <= 5_242_880 else { throw LibraryStoreError.invalidPlaylist }
        let backup: PlaylistBackup
        do { backup = try JSONDecoder().decode(PlaylistBackup.self, from: data) } catch { throw LibraryStoreError.invalidPlaylist }
        guard backup.version == 1, backup.playlist.entries.count <= 10_000,
              Set(backup.playlist.entries.map(\.id)).count == backup.playlist.entries.count,
              backup.playlist.entries.allSatisfy({ !$0.id.isEmpty }) else { throw LibraryStoreError.invalidPlaylist }
        let catalog = manifest.catalogs.values.filter { $0.account == account }.flatMap(\.tracks)
        var byID: [MediaID: Track] = [:]
        for track in catalog { byID[track.id] = track }
        var matched: [PlaylistEntry] = []; var unresolved: [PlaylistEntry] = []
        for entry in backup.playlist.entries {
            if let track = byID[entry.track.id] { matched.append(.init(id: entry.id, track: track)) }
            else {
                var metadata = entry.track; metadata.parts = []; metadata.artworkPath = nil
                unresolved.append(.init(id: entry.id, track: metadata))
            }
        }
        return .init(title: backup.playlist.title, matched: matched, unresolved: unresolved, totalCount: backup.playlist.entries.count)
    }

    /// Saves or edits a named passage only within the bookmark's original account.
    public func saveBookmark(_ bookmark: ListeningBookmark, account: String) throws {
        guard bookmark.trackID.account == account, bookmark.position.isFinite, bookmark.position >= 0,
              !bookmark.sourcePartID.isEmpty else { throw LibraryStoreError.invalidScope }
        var next = manifest
        next.bookmarks.removeAll { $0.id == bookmark.id && $0.trackID.account == account }
        next.bookmarks.append(bookmark); try commit(next)
    }
    /// Lists only the selected account's named passages.
    public func bookmarks(account: String) -> [ListeningBookmark] { manifest.bookmarks.filter { $0.trackID.account == account } }
    /// Removes a bookmark without changing music or playback.
    public func removeBookmark(_ id: UUID, account: String) throws {
        var next = manifest; next.bookmarks.removeAll { $0.id == id && $0.trackID.account == account }; try commit(next)
    }
    /// Deduplicates a completed playback event by its authority-provided stable session ID.
    public func recordListening(_ event: ListeningEvent, account: String) throws {
        guard event.trackID.account == account, event.listenedSeconds.isFinite, event.listenedSeconds > 0 else { throw LibraryStoreError.invalidScope }
        guard !manifest.listeningEvents.contains(where: { $0.id == event.id && $0.trackID.account == account }) else { return }
        var next = manifest; next.listeningEvents.append(event); try commit(next)
    }
    /// Device-local listened time; these events are not Plex play counts.
    public func listeningEvents(account: String) -> [ListeningEvent] { manifest.listeningEvents.filter { $0.trackID.account == account } }
    /// Explicit reset clears only local statistics, leaving queues, bookmarks and Plex untouched.
    public func resetListeningHistory(account: String) throws {
        var next = manifest; next.listeningEvents.removeAll { $0.trackID.account == account }; try commit(next)
    }
    /// Stores an explainable local rule collection; no server smart playlist is mutated.
    public func saveSmartCollection(_ collection: SmartCollection) throws {
        guard !collection.account.isEmpty, !collection.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LibraryStoreError.invalidScope }
        var next = manifest; next.smartCollections.removeAll { $0.id == collection.id && $0.account == collection.account }
        next.smartCollections.append(collection); try commit(next)
    }
    /// Lists the selected account's saved local rules.
    public func smartCollections(account: String) -> [SmartCollection] { manifest.smartCollections.filter { $0.account == account } }
    /// Rules are combined with AND against this device's available catalog; unknown values fail a predicate.
    public func evaluate(_ collection: SmartCollection) -> [Track] {
        let played = Set(manifest.listeningEvents.filter { $0.trackID.account == collection.account }.map(\.trackID))
        return evaluate(collection, knownListening: played)
    }

    /// Composed clients supply only the active Home person's opt-in evidence.
    /// A missing permission can never turn the entire catalogue into "unplayed".
    public func evaluate(_ collection: SmartCollection, knownListening: Set<MediaID>?) -> [Track] {
        if collection.rules.contains(.unplayed), knownListening == nil { return [] }
        let downloaded = Set(downloads(account: collection.account).map(\.id))
        var unique: [MediaID: Track] = [:]
        for catalog in manifest.catalogs.values where catalog.account == collection.account {
            for track in catalog.tracks { unique[track.id] = track }
        }
        return unique.values.filter { track in
            collection.rules.allSatisfy { rule in
                switch rule {
                case .minimumRating(let minimum): track.rating.map { $0.halfStars >= minimum } ?? false
                case .genre(let genre): track.genres.contains { $0.localizedCaseInsensitiveCompare(genre) == .orderedSame }
                case .years(let range): track.year.map(range.contains) ?? false
                case .downloaded: downloaded.contains(track.id)
                case .unplayed: knownListening?.contains(track.id) == false
                case .text(let query): [track.title, track.album, track.artist].contains { $0.localizedStandardContains(query) }
                }
            }
        }.sorted {
            if $0.title != $1.title { return $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            return Self.scopeKey([$0.id.account, $0.id.server, $0.id.library, $0.id.key]) < Self.scopeKey([$1.id.account, $1.id.server, $1.id.library, $1.id.key])
        }
    }

    private func validatePlaylist(_ playlist: LocalPlaylist) throws {
        guard !playlist.account.isEmpty, !playlist.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              playlist.entries.count <= 10_000, Set(playlist.entries.map(\.id)).count == playlist.entries.count,
              playlist.entries.allSatisfy({ !$0.id.isEmpty && $0.track.id.account == playlist.account }) else {
            throw LibraryStoreError.invalidPlaylist
        }
        try playlist.entries.forEach { try Self.validateMetadata($0.track) }
    }
}
