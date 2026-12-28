import Foundation
import LibraryStore
import RevAMPedDomain

/// A selected library on one store, in one presentation of the verified
/// listener or device registry. Never persist or print these identifiers.
struct MacMusicStorageSession: Hashable, Sendable, CustomStringConvertible, CustomReflectable {
    let presentation: UUID
    let profile: UUID
    let pane: UUID
    let source: MusicLibraryContext
    private let storeIdentity: ObjectIdentifier

    init(presentation: UUID, profile: UUID, source: MusicLibraryContext, store: LibraryStore, pane: UUID? = nil) {
        self.presentation = presentation
        self.profile = profile
        self.pane = pane ?? presentation
        self.source = source
        storeIdentity = ObjectIdentifier(store)
    }

    var description: String { "Music storage session (private)" }
    var customMirror: Mirror { Mirror(self, children: ["state": description]) }

    /// Checking counts is read-only. A device library is never created here.
    /// Only an explicit cross-library choice includes the local import registry.
    func review(in store: LibraryStore, includeImports: Bool) async throws -> MacMusicStorageReview {
        try Task.checkCancellation()
        guard ObjectIdentifier(store) == storeIdentity else { throw CancellationError() }
        let device: DeviceLibraryID?
        if case .plex = source { device = await store.savedDeviceLibraryID() }
        else { device = nil }
        try Task.checkCancellation()
        let ticket: OriginalStorageReview
        if includeImports {
            guard let device else { throw OriginalStorageError.changed }
            ticket = try await store.reviewOriginalStorage(for: source, includingDevice: device)
        } else {
            ticket = try await store.reviewOriginalStorage(for: source)
        }
        try Task.checkCancellation()
        return .init(session: self, ticket: ticket, canIncludeImports: device != nil)
    }

    fileprivate func matches(_ store: LibraryStore) -> Bool { ObjectIdentifier(store) == storeIdentity }
}

/// A native confirmation is valid for precisely the selected review. A
/// changed manifest is also rejected by the store before any file is touched.
struct MacMusicStorageReview: Identifiable, Sendable, CustomStringConvertible, CustomReflectable {
    let id = UUID()
    fileprivate let session: MacMusicStorageSession
    fileprivate let ticket: OriginalStorageReview
    let canIncludeImports: Bool

    var summary: OriginalStorageSummary { ticket.summary }
    var includesImports: Bool { ticket.includesDevice }
    var description: String { "Music storage review (private)" }
    var customMirror: Mirror { Mirror(self, children: ["state": description]) }

    func accepts(_ current: MacMusicStorageSession?, confirmation: UUID, includeImports: Bool) -> Bool {
        session == current && confirmation == id && includeImports == includesImports &&
        summary.possibleDuplicateFiles > 0
    }

    func optimize(in store: LibraryStore, current: MacMusicStorageSession?,
                  confirmation: UUID, includeImports: Bool) async throws -> OriginalStorageResult {
        try Task.checkCancellation()
        guard session.matches(store), accepts(current, confirmation: confirmation, includeImports: includeImports)
        else { throw CancellationError() }
        return try await store.optimizeOriginalStorage(ticket)
    }
}

/// Display metadata is kept verbatim. Only the matching copy receives a
/// missing part size from the measured, retained file. Never infer a manual
/// download from a playlist's independent ownership of the same bytes.
struct MacRetainedMusic: Equatable, Sendable {
    let files: [MediaID: OfflineTrack]
    let tracks: [Track]
    let editions: [MediaID: Track]
    let ids: Set<MediaID>
    fileprivate let individual: Set<UUID>

    static let empty = Self(files: [:], tracks: [], editions: [:], ids: [], individual: [])

    static func retentionID(for id: MediaID) -> String {
        // Preserve the established per-account reason across upgrades.
        let identity = [id.account, id.server, id.library, id.key]
        return "mac-manual:" + ((try? JSONEncoder().encode(identity).base64EncodedString()) ?? "")
    }

    static func read(in store: isolated LibraryStore, account: String) throws -> Self {
        let snapshot = try store.downloadsSnapshot(account: account)
        let unique = macUniqueMediaIndex(snapshot.offlineTracks, id: \.id)
        var files = [MediaID: OfflineTrack]()
        var tracks = [Track]()
        var editions = [MediaID: Track]()
        var individual = Set<UUID>()
        let collections = Set(snapshot.collections.map(\.id))
        for (index, file) in snapshot.offlineTracks.enumerated() {
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            guard file.id.account == account, unique[file.id] != nil, let edition = file.retainedEdition else { continue }
            files[file.id] = file
            tracks.append(file.track)
            editions[file.id] = edition
            let reason = retentionID(for: file.id)
            if !collections.contains(reason), snapshot.retains(file.artifactID, for: reason) {
                individual.insert(file.artifactID)
            }
        }
        return Self(files: files, tracks: tracks, editions: editions, ids: Set(editions.keys), individual: individual)
    }

    func file(for track: Track) -> OfflineTrack? {
        guard let file = files[track.id], let edition = editions[track.id],
              track.matchesRetainedOriginal(edition) else { return nil }
        return file
    }

    /// Capture the retained edition at the click. Repeated songs have
    /// independent queue occurrences, even when they share the same file.
    func playbackOriginals(for entries: [QueueEntry]) -> [UUID: UUID]? {
        guard entries.first?.playbackPolicy == .downloadedOnly else { return [:] }
        var ids = [UUID: UUID](minimumCapacity: entries.count)
        for entry in entries {
            guard entry.playbackPolicy == .downloadedOnly, entry.listeningReference == nil,
                  let original = file(for: entry.track),
                  ids.updateValue(original.artifactID, forKey: entry.id) == nil else { return nil }
        }
        return ids
    }
}

enum MacDownloadRemovalError: LocalizedError {
    case changed
    var errorDescription: String? { "These downloads changed. Review the current copies before removing them." }
}

/// Captured by the menu and confirmed by the library window. A repeated
/// playlist occurrence represents one manual reason. A new artifact under
/// the same recording key never inherits the previous confirmation.
struct MacDownloadRemoval: Identifiable, Sendable, CustomStringConvertible, CustomReflectable {
    let id = UUID()
    let selection: MacQueueSelection
    private let scope: MacMusicSearchScope
    private let account: String
    private let originals: [OfflineTrack]
    var tracks: [Track] { originals.map(\.track) }
    var count: Int { originals.count }
    var description: String { "Individual download removal (private)" }
    var customMirror: Mirror { Mirror(self, children: ["state": description]) }

    init?(_ selection: MacQueueSelection, scope: MacMusicSearchScope, retained: MacRetainedMusic) {
        guard scope.presentation == selection.presentation,
              case .server(let account, _, _, .some) = scope.access, !account.isEmpty,
              selection.tracks.allSatisfy({ $0.id.account == account }) else { return nil }
        var seen = Set<UUID>()
        let files = selection.tracks.compactMap { track -> OfflineTrack? in
            guard let file = retained.file(for: track), retained.individual.contains(file.artifactID),
                  seen.insert(file.artifactID).inserted else { return nil }
            return file
        }
        guard !files.isEmpty else { return nil }
        self.selection = selection
        self.scope = scope
        self.account = account
        originals = files
    }

    func accepts(_ current: MacMusicSearchScope, retained: MacRetainedMusic, confirmation: UUID) -> Bool {
        confirmation == id && current == scope &&
        originals.allSatisfy { retained.files[$0.id] == $0 && retained.individual.contains($0.artifactID) }
    }

    /// Check the entire request again before removing any individual reason.
    /// No suspension between preflight and each store-level compare and remove.
    func remove(in store: isolated LibraryStore, current: MacMusicSearchScope, confirmation: UUID) throws {
        try Task.checkCancellation()
        guard current == scope, id == confirmation else { throw CancellationError() }
        let retained = try MacRetainedMusic.read(in: store, account: account)
        guard accepts(current, retained: retained, confirmation: confirmation) else {
            throw MacDownloadRemovalError.changed
        }
        for original in originals {
            try store.removeRetention(MacRetainedMusic.retentionID(for: original.id),
                                      account: account, matching: original)
        }
    }
}

/// Publish saved playlist availability and song search inventory together.
/// Both reads execute in one store turn. Files can still disappear outside
/// the store, so playback must acquire its exact verified lease as usual.
struct MacSavedMusicInventory: Sendable {
    let playlists: [DownloadedPlaylistSnapshot]
    let retained: MacRetainedMusic
    var originals: [OfflineTrack] { retained.tracks.compactMap { retained.files[$0.id] } }

    static func read(in store: isolated LibraryStore, account: String) throws -> Self {
        try Task.checkCancellation()
        let playlists = try store.downloadedPlaylistSnapshots(account: account)
        try Task.checkCancellation()
        return Self(playlists: playlists, retained: try MacRetainedMusic.read(in: store, account: account))
    }
}
