import Foundation
import RevAMPedDomain

/// Stored representations currently verified by this implementation.
public enum DownloadQuality: String, Codable, Sendable { case original }

/// A complete, locally verified retained representation. URLs are resolved by the store.
public struct OfflineTrack: Codable, Hashable, Sendable, Identifiable {
    public let artifactID: UUID
    public let track: Track
    public let bytes: Int64
    public let quality: DownloadQuality
    /// Format details inspected from the local audio track; unknown container/bitrate stay nil.
    public let storedAudioQuality: AudioQuality
    public let addedAt: Date
    public var id: MediaID { track.id }
    /// The retained copy preserves all source fields and alternatives. Its
    /// selected part comes first. Measured length belongs only to this
    /// read-only projection for lists, search and playback eligibility.
    public var retainedEdition: Track? {
        guard quality == .original else { return nil }
        return track.retainedEdition(bytes: bytes)
    }
}

/// Foreground transfer state; interrupted jobs require an explicit fresh retry.
public enum DownloadState: String, Codable, Sendable {
    case queued, downloading, verifying, ready, failed, cancelled
}

/// Whether a completed job transferred bytes or reused a fully verified managed original.
public enum DownloadCompletionKind: String, Codable, Sendable { case downloaded, reused }

/// Durable transfer status contains no request URLs or authorization headers.
public struct DownloadJob: Codable, Sendable, Identifiable {
    public let id: UUID
    public let track: Track
    public let retentionID: String
    public var state: DownloadState
    public var bytesReceived: Int64
    public let expectedBytes: Int64?
    public var message: String?
    public let createdAt: Date
    /// Nil for legacy jobs whose artifact association was not durably recorded.
    public var completedArtifactID: UUID?
    /// Nil for legacy jobs; reuse records zero transferred bytes.
    public var completionKind: DownloadCompletionKind?

    public init(id: UUID, track: Track, retentionID: String, state: DownloadState,
                bytesReceived: Int64, expectedBytes: Int64?, message: String? = nil,
                createdAt: Date, completedArtifactID: UUID? = nil,
                completionKind: DownloadCompletionKind? = nil) {
        self.id = id; self.track = track; self.retentionID = retentionID; self.state = state
        self.bytesReceived = bytesReceived; self.expectedBytes = expectedBytes
        self.message = message; self.createdAt = createdAt
        self.completedArtifactID = completedArtifactID; self.completionKind = completionKind
    }

    private enum CodingKeys: String, CodingKey {
        case id, track, retentionID, state, bytesReceived, expectedBytes, message, createdAt
        case completedArtifactID, completionKind
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        track = try values.decode(Track.self, forKey: .track)
        retentionID = try values.decode(String.self, forKey: .retentionID)
        state = try values.decode(DownloadState.self, forKey: .state)
        bytesReceived = try values.decode(Int64.self, forKey: .bytesReceived)
        expectedBytes = try values.decodeIfPresent(Int64.self, forKey: .expectedBytes)
        message = try values.decodeIfPresent(String.self, forKey: .message)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        if values.contains(.completedArtifactID) || values.contains(.completionKind) {
            completedArtifactID = try values.decode(UUID.self, forKey: .completedArtifactID)
            completionKind = try values.decode(DownloadCompletionKind.self, forKey: .completionKind)
        } else {
            completedArtifactID = nil; completionKind = nil
        }
        try validateCompletion()
    }

    func validateCompletion() throws {
        guard (completedArtifactID == nil) == (completionKind == nil) else { throw LibraryStoreError.invalidManifest }
        guard let completionKind else { return }
        guard state == .ready, !retentionID.isEmpty, bytesReceived >= 0,
              expectedBytes == nil || expectedBytes! > 0 else { throw LibraryStoreError.invalidManifest }
        switch completionKind {
        case .downloaded:
            guard bytesReceived > 0, expectedBytes == nil || bytesReceived == expectedBytes else { throw LibraryStoreError.invalidManifest }
        case .reused:
            guard bytesReceived == 0 else { throw LibraryStoreError.invalidManifest }
        }
    }
}

/// Declared playlist provenance, never authorization or proof of current live membership.
public enum DownloadPlaylistOrigin: Codable, Hashable, Sendable {
    case plex(MediaID)
    case localPlaylist(account: String, id: UUID)

    func matches(_ other: Self) -> Bool {
        switch (self, other) {
        case let (.plex(lhs), .plex(rhs)): lhs.hasSameSource(as: rhs)
        case let (.localPlaylist(a, x), .localPlaylist(b, y)): a.utf8.elementsEqual(b.utf8) && x == y
        default: false
        }
    }

    func validate(account: String, tracks: [Track]) throws {
        switch self {
        case .plex(let id):
            guard id.account.utf8.elementsEqual(account.utf8), !id.server.isEmpty, !id.library.isEmpty, !id.key.isEmpty,
                  tracks.allSatisfy({ $0.id.server.utf8.elementsEqual(id.server.utf8) }) else { throw LibraryStoreError.invalidScope }
        case .localPlaylist(let sourceAccount, _):
            guard sourceAccount.utf8.elementsEqual(account.utf8) else { throw LibraryStoreError.invalidScope }
        }
    }
}

/// A retained collection is a fixed ordered snapshot, including repeated occurrences.
public struct DownloadCollection: Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case album, artist, playlist, manual }
    public let id: String
    public let account: String
    public let title: String
    public let kind: Kind
    public let tracks: [Track]
    public let savedAt: Date
    /// Playlist-only stable IDs paired with tracks in saved order; nil is explicit legacy state.
    public let playlistOccurrenceIDs: [UUID]?
    /// Nil means no source provenance was supplied; it does not imply a local or live playlist.
    public let playlistOrigin: DownloadPlaylistOrigin?
    public init(id: String, account: String, title: String, kind: Kind, tracks: [Track], savedAt: Date = .now,
                playlistOccurrenceIDs: [UUID]? = nil, playlistOrigin: DownloadPlaylistOrigin? = nil) {
        self.id = id; self.account = account; self.title = title; self.kind = kind
        self.tracks = tracks; self.savedAt = savedAt
        self.playlistOccurrenceIDs = playlistOccurrenceIDs; self.playlistOrigin = playlistOrigin
    }

    private enum CodingKeys: String, CodingKey {
        case id, account, title, kind, tracks, savedAt, playlistOccurrenceIDs, playlistOrigin
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        account = try values.decode(String.self, forKey: .account)
        title = try values.decode(String.self, forKey: .title)
        kind = try values.decode(Kind.self, forKey: .kind)
        tracks = try values.decode([Track].self, forKey: .tracks)
        savedAt = try values.decode(Date.self, forKey: .savedAt)
        // Only absence is legacy. Present null or invalid metadata fails closed; no IDs are generated here.
        playlistOccurrenceIDs = values.contains(.playlistOccurrenceIDs)
            ? try values.decode([UUID].self, forKey: .playlistOccurrenceIDs) : nil
        playlistOrigin = values.contains(.playlistOrigin)
            ? try values.decode(DownloadPlaylistOrigin.self, forKey: .playlistOrigin) : nil
        try validatePlaylistMetadata()
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id); try values.encode(account, forKey: .account)
        try values.encode(title, forKey: .title); try values.encode(kind, forKey: .kind)
        try values.encode(tracks, forKey: .tracks); try values.encode(savedAt, forKey: .savedAt)
        try values.encodeIfPresent(playlistOccurrenceIDs, forKey: .playlistOccurrenceIDs)
        try values.encodeIfPresent(playlistOrigin, forKey: .playlistOrigin)
    }

    func validatePlaylistMetadata(allowLegacy: Bool = true) throws {
        guard kind == .playlist else {
            guard playlistOccurrenceIDs == nil, playlistOrigin == nil else { throw LibraryStoreError.invalidPlaylist }
            return
        }
        guard !id.isEmpty, !account.isEmpty, tracks.allSatisfy({
            $0.id.account.utf8.elementsEqual(account.utf8) && !$0.id.server.isEmpty && !$0.id.library.isEmpty && !$0.id.key.isEmpty
        }) else {
            throw LibraryStoreError.invalidScope
        }
        guard savedAt.timeIntervalSinceReferenceDate.isFinite else { throw LibraryStoreError.invalidPlaylist }
        if let ids = playlistOccurrenceIDs {
            guard ids.count == tracks.count, Set(ids).count == ids.count else { throw LibraryStoreError.invalidPlaylist }
        } else {
            guard allowLegacy, playlistOrigin == nil else { throw LibraryStoreError.invalidPlaylist }
        }
        try playlistOrigin?.validate(account: account, tracks: tracks)
    }

    func hasSameTracks(as other: DownloadCollection) -> Bool {
        tracks.count == other.tracks.count && zip(tracks, other.tracks).allSatisfy { $0.matchesDisplayedTrack($1) }
    }

    func hasSameOrigin(as other: DownloadCollection) -> Bool {
        switch (playlistOrigin, other.playlistOrigin) {
        case (nil, nil): true
        case let (lhs?, rhs?): lhs.matches(rhs)
        default: false
        }
    }

    /// Called only by startup/admission, whose atomic writer persists any newly issued IDs.
    func normalizedPlaylistMetadata(preserving previous: DownloadCollection? = nil) throws -> DownloadCollection {
        try validatePlaylistMetadata()
        guard kind == .playlist, playlistOccurrenceIDs == nil else { return self }
        let unchanged = previous?.kind == .playlist && previous?.hasSameTracks(as: self) == true
        let ids = unchanged ? previous?.playlistOccurrenceIDs : nil
        return DownloadCollection(id: id, account: account, title: title, kind: kind, tracks: tracks,
            savedAt: savedAt, playlistOccurrenceIDs: ids ?? tracks.map { _ in UUID() },
            playlistOrigin: unchanged ? previous?.playlistOrigin : nil)
    }
}

/// One saved playlist occurrence, independent of both Track identity and queue occurrence identity.
public struct DownloadedPlaylistOccurrence: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let track: Track
    public init(id: UUID = UUID(), track: Track) { self.id = id; self.track = track }
}

/// Local saved membership and cached listing availability; playback still verifies a Store lease.
public struct DownloadedPlaylistSnapshot: Sendable, Identifiable {
    public let collection: DownloadCollection
    public let occurrences: [DownloadedPlaylistOccurrence]
    public let availableOccurrenceIDs: Set<UUID>
    public var id: String { collection.id }
    public var totalOccurrenceCount: Int { occurrences.count }
    public var availableOccurrenceCount: Int { availableOccurrenceIDs.count }
    // Only a transient listing retains these identities. Repeated occurrences
    // of a recording share one entry. Never include them in routes or queues.
    let availableArtifacts: [MediaID: UUID]
    public var availableOriginalCount: Int { availableArtifacts.count }

    /// A replacement can have identical metadata, part, version and byte count.
    /// The player still verifies the file and leases it at acquisition time.
    public func containsOriginal(_ item: OfflineTrack) -> Bool {
        availableArtifacts[item.id] == item.artifactID
    }

    /// Equality for a displayed playback choice. An identical reread stays usable.
    /// Occurrences carry the saved order, exact tracks and stable occurrence IDs.
    public func hasSamePlaybackSelection(as other: DownloadedPlaylistSnapshot) -> Bool {
        id.utf8.elementsEqual(other.id.utf8) && collection.account.utf8.elementsEqual(other.collection.account.utf8) &&
            collection.kind == other.collection.kind && collection.title == other.collection.title &&
            collection.savedAt == other.collection.savedAt && collection.hasSameOrigin(as: other.collection) &&
            occurrences.count == other.occurrences.count && zip(occurrences, other.occurrences).allSatisfy {
                $0.id == $1.id && $0.track.matchesDisplayedTrack($1.track)
            } && availableOccurrenceIDs == other.availableOccurrenceIDs && availableArtifacts == other.availableArtifacts
    }

    /// Bind an ordered selection to its displayed originals for this player
    /// session only. The queue entries themselves remain safe to persist.
    public func playbackOriginals(for entries: [QueueEntry]) throws -> [UUID: UUID] {
        guard !entries.isEmpty else { throw LibraryStoreError.missingOccurrence }
        var result = [UUID: UUID](minimumCapacity: entries.count)
        var next = 0
        for row in occurrences where availableOccurrenceIDs.contains(row.id) {
            let entry = entries[next]
            guard entry.track.matchesDisplayedTrack(row.track) else { continue }
            guard entry.listeningReference == nil, entry.playbackPolicy == .downloadedOnly,
                  let artifact = availableArtifacts[entry.track.id],
                  result.updateValue(artifact, forKey: entry.id) == nil else { throw LibraryStoreError.invalidPlaylist }
            next += 1
            if next == entries.count { break }
        }
        guard next == entries.count else { throw LibraryStoreError.missingOccurrence }
        return result
    }

    /// Creates independent queue IDs in saved order with offline-only intent; changes no player/queue state.
    public func makeAvailableQueueEntries() -> [QueueEntry] {
        occurrences.filter { availableOccurrenceIDs.contains($0.id) }
            .map { QueueEntry(track: $0.track, playbackPolicy: .downloadedOnly) }
    }
}

/// Failure categories deliberately omit paths, remote URLs and credentials.
public enum LibraryStoreError: Error, LocalizedError, Equatable, Sendable {
    case invalidScope, unsafeMetadata, invalidManifest, corruptFile, sizeMismatch, unplayable
    case transferTooLarge, insufficientSpace, transferFailed, unsupportedVersion
    case invalidPlaylist, missingPlaylist, playlistReadOnly, missingOccurrence, downloadInProgress
    public var errorDescription: String? {
        switch self {
        case .invalidScope: "This item belongs to another music account or library."
        case .unsafeMetadata: "The item's stored metadata contains an unsupported resource reference."
        case .invalidManifest: "Saved library data could not be read. A recovery copy was preserved."
        case .corruptFile: "The local file is missing or damaged. Download it again."
        case .sizeMismatch: "The transfer size does not match the selected original file."
        case .unplayable: "The downloaded original is not playable through the current audio path."
        case .transferTooLarge: "This transfer exceeds the configured file size limit."
        case .insufficientSpace: "There is not enough free space to retain this download safely."
        case .transferFailed: "The download failed. Retry to start a new transfer."
        case .unsupportedVersion: "This library was saved by a newer version of RevAMPed."
        case .invalidPlaylist: "This playlist's entries or import file are invalid."
        case .missingPlaylist: "The local playlist could not be found."
        case .playlistReadOnly: "This playlist cannot be edited as a local static playlist."
        case .missingOccurrence: "The selected occurrence is no longer present."
        case .downloadInProgress: "This track already has a transfer in progress."
        }
    }
}

struct CatalogSnapshot: Codable, Sendable {
    let account: String
    let server: String
    let library: String
    let tracks: [Track]
}

extension DownloadCollection {
    /// A fixed playlist keeps the same editions it could offer for offline play.
    /// Album and artist collections still follow the recording across replacements.
    func protects(_ selected: Track, bytes: Int64?, candidates: [Track]? = nil) -> Bool {
        guard account.utf8.elementsEqual(selected.id.account.utf8) else { return false }
        return (candidates ?? tracks).contains {
            $0.id.hasSameSource(as: selected.id) && (kind != .playlist || $0.matchesRetainedOriginal(selected, bytes: bytes))
        }
    }
}

extension MediaPart {
    /// Provider identifiers are opaque even when two spellings compare equal as Swift text.
    func matchesOriginalPart(_ other: MediaPart) -> Bool {
        guard self == other, id.utf8.elementsEqual(other.id.utf8),
              path.utf8.elementsEqual(other.path.utf8) else { return false }
        return sameOriginalVersion(as: other)
    }

    func sameOriginalVersion(as other: MediaPart) -> Bool {
        switch (mediaVersionID, other.mediaVersionID) {
        case (nil, nil): true
        case let (lhs?, rhs?): lhs.utf8.elementsEqual(rhs.utf8)
        default: false
        }
    }
}

extension Track {
    /// A retained copy must lead with the actual selection even when two
    /// editions use the same part and byte count. Never reorder the catalogue.
    func selectingOriginal(_ part: MediaPart) -> Track? {
        guard let index = parts.firstIndex(where: { $0.matchesOriginalPart(part) }) else { return nil }
        guard index > 0 else { return self }
        var selected = self
        let first = selected.parts.remove(at: index)
        selected.parts.insert(first, at: 0)
        return selected
    }
}

struct ArtifactRecord: Codable, Sendable {
    let item: OfflineTrack
    var filename: String
    // A pooled copy keeps its own durable artifact ID, owners and lease pins.
    var sharedAssetID: UUID? = nil
    var fileID: UUID { sharedAssetID ?? item.artifactID }
    let sha256: String
    let sourcePartID: String
    let sourceSize: Int64?
    let sourcePath: String
    let verifiedModificationDate: Date?
    var retentionIDs: Set<String>

    /// Earlier records could store the requested part later in the list.
    /// Resolve that legacy selection from the saved facts alone. Never search
    /// other editions for a match supplied by a new playback request.
    var selectedOriginal: Track? {
        func matches(_ part: MediaPart) -> Bool {
            part.id.utf8.elementsEqual(sourcePartID.utf8)
                && part.path.utf8.elementsEqual(sourcePath.utf8) && part.size == sourceSize
        }
        let track = item.track
        if let first = track.parts.first, matches(first) { return track }
        var other = track.parts.dropFirst().lazy.filter(matches).makeIterator()
        guard let only = other.next(), other.next() == nil else { return nil }
        return track.selectingOriginal(only)
    }

    /// Older records retain their exact on-disk metadata. Reads and later
    /// compare-and-change operations use this same selected edition.
    var selectedItem: OfflineTrack? {
        guard let selected = selectedOriginal else { return nil }
        return OfflineTrack(artifactID: item.artifactID, track: selected, bytes: item.bytes,
                            quality: item.quality, storedAudioQuality: item.storedAudioQuality,
                            addedAt: item.addedAt)
    }
}

struct RemotePlaylistSnapshot: Codable, Sendable {
    let account: String
    let server: String
    let library: String
    let playlists: [MusicPlaylist]
}

struct DeviceOriginalRecord: Codable, Sendable {
    let artifactID: UUID
    let recordingID: LocalMusicID
    var filename: String
    // A pooled copy keeps its own durable artifact ID, owners and lease pins.
    var sharedAssetID: UUID? = nil
    var fileID: UUID { sharedAssetID ?? artifactID }
    let sha256: String
    let bytes: Int64
    let verifiedModificationDate: Date?
    var retained: Bool
}

struct DeviceMusicLibraryState: Codable, Sendable {
    let id: DeviceLibraryID
    var records: [LocalMusicRecord] = []
    var originals: [DeviceOriginalRecord] = []
    var queue = QueueSnapshot()
    var batches: [LocalMusicImportBatch] = []
    var playlists: [DevicePlaylist] = []
    var playlistJournal: [DevicePlaylistOperation] = []
    var bookmarks: [DeviceListeningBookmark] = []

    init(id: DeviceLibraryID) { self.id = id }

    enum CodingKeys: String, CodingKey { case id, records, originals, queue, batches, playlists, playlistJournal, bookmarks }

    // Existing device libraries predate curation; malformed present fields still fail decoding.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(DeviceLibraryID.self, forKey: .id)
        records = try values.decode([LocalMusicRecord].self, forKey: .records)
        originals = try values.decode([DeviceOriginalRecord].self, forKey: .originals)
        queue = try values.decode(QueueSnapshot.self, forKey: .queue)
        batches = try values.decode([LocalMusicImportBatch].self, forKey: .batches)
        if values.contains(.playlists) { playlists = try values.decode([DevicePlaylist].self, forKey: .playlists) }
        else { playlists = [] }
        if values.contains(.playlistJournal) { playlistJournal = try values.decode([DevicePlaylistOperation].self, forKey: .playlistJournal) }
        else { playlistJournal = [] }
        if values.contains(.bookmarks) { bookmarks = try values.decode([DeviceListeningBookmark].self, forKey: .bookmarks) }
        else { bookmarks = [] }
    }

    func validate() throws {
        guard Set(records.map(\.id)).count == records.count,
              records.allSatisfy({ $0.id.libraryID == id && $0.isValid }),
              Set(originals.map(\.artifactID)).count == originals.count else { throw LibraryStoreError.invalidManifest }
        // Reject duplicates before indexing. A keep-both library can contain many
        // distinct logical records for the same file, including repeated queue entries.
        let registered = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        let retained = Dictionary(uniqueKeysWithValues: originals.filter(\.retained).map { ($0.artifactID, $0.recordingID) })
        let queued = Set(queue.entries.map(\.track.id))
        let byMediaID = Dictionary(uniqueKeysWithValues: records.compactMap {
            queued.contains($0.id.mediaID) ? ($0.id.mediaID, $0.track) : nil
        })
        guard originals.allSatisfy({ original in
                  original.recordingID.libraryID == id && original.bytes > 0 && LocalMusicRecord.isSHA256(original.sha256) &&
                  original.filename == URL(fileURLWithPath: original.filename).lastPathComponent &&
                  !original.filename.contains("/") && !original.filename.contains("\\") && !original.filename.contains("..") &&
                  original.filename.hasPrefix(original.fileID.uuidString + ".") &&
                  registered[original.recordingID].map { record in
                      !original.retained || (record.artifactID == original.artifactID && record.availability != .removed &&
                          record.originalSHA256 == original.sha256 && record.bytes == original.bytes)
                  } == true
              }),
              records.allSatisfy({ record in record.availability == .removed || retained[record.artifactID] == record.id }),
              Set(queue.entries.map(\.id)).count == queue.entries.count,
              queue.position.isFinite && queue.position >= 0,
              queue.currentID == nil || queue.entries.contains(where: { $0.id == queue.currentID }),
              queue.entries.allSatisfy({ entry in entry.listeningReference == nil && byMediaID[entry.track.id] == entry.track }),
              batches.count <= 64, Set(batches.map(\.id)).count == batches.count,
              batches.filter({ $0.state == .running }).count <= 1,
              batches.allSatisfy({ batch in
                  batch.libraryID == id && !batch.outcomes.isEmpty && batch.outcomes.count <= LocalMusicImportPolicy.fileLimit &&
                  Set(batch.outcomes.map(\.id)).count == batch.outcomes.count &&
                  batch.outcomes.allSatisfy({ outcome in
                      outcome.displayFilename == URL(fileURLWithPath: outcome.displayFilename).lastPathComponent &&
                      outcome.displayFilename.utf8.count <= 65_536 &&
                      (outcome.recordingID.map { registered[$0] != nil } ?? true) &&
                      (batch.state == .running || outcome.disposition != .queued) &&
                      (([.imported, .alreadyPresent].contains(outcome.disposition) && outcome.recordingID != nil && outcome.error == nil) ||
                       (outcome.disposition == .queued && outcome.recordingID == nil && outcome.error == nil) ||
                       ([.failed, .cancelled].contains(outcome.disposition) && outcome.recordingID == nil && outcome.error != nil))
                  })
              }) else { throw LibraryStoreError.invalidManifest }
        try validateDeviceCuration()
        try validateDeviceBookmarks()
    }

    private func validateDeviceBookmarks() throws {
        guard bookmarks.count <= DeviceListeningBookmark.maximumCount,
              Set(bookmarks.map(\.id)).count == bookmarks.count else { throw LibraryStoreError.invalidManifest }
        do {
            for bookmark in bookmarks {
                try bookmark.validate()
                guard bookmark.id.libraryID == id else { throw LibraryStoreError.invalidManifest }
            }
        } catch { throw LibraryStoreError.invalidManifest }
        // Missing registry references and changed originals remain unavailable saved passages.
        // Admission verifies genuine membership; decoding never authorizes automatic relinking.
    }

    private func validateDeviceCuration() throws {
        let registered = Set(records.map(\.id))
        guard Set(playlists.map(\.id)).count == playlists.count,
              Set(playlistJournal.map(\.id)).count == playlistJournal.count else { throw LibraryStoreError.invalidManifest }
        func validatePlaylist(_ value: DevicePlaylist) throws {
            try value.validate()
            guard value.id.libraryID == id, value.entries.allSatisfy({ registered.contains($0.recordingID) }) else { throw LibraryStoreError.invalidManifest }
        }
        do {
            try playlists.forEach(validatePlaylist)
            let byID = Dictionary(uniqueKeysWithValues: playlists.map { ($0.id, $0) })
            let histories = Dictionary(grouping: playlistJournal, by: \.playlistID)
            guard playlists.allSatisfy({ histories[$0.id] != nil }) else { throw LibraryStoreError.invalidManifest }
            for (playlistID, history) in histories {
                guard playlistID.libraryID == id, let first = history.first,
                      first.base == nil, first.baseIndex == nil, first.intent == .create,
                      let created = first.createdPlaylist,
                      created.id == playlistID, created.updatedAt == first.createdAt else { throw LibraryStoreError.invalidManifest }
                try validatePlaylist(created)
                var projected: DevicePlaylist? = created
                for operation in history {
                    guard operation.createdAt.timeIntervalSinceReferenceDate.isFinite else { throw LibraryStoreError.invalidManifest }
                    if operation.id == first.id { continue }
                    guard let base = operation.base, base.id == playlistID, base == projected,
                          let index = operation.baseIndex, index >= 0, operation.intent != .create,
                          operation.createdPlaylist == nil else { throw LibraryStoreError.invalidManifest }
                    try validatePlaylist(base)
                    let next = try base.applying(operation.intent, at: operation.createdAt)
                    guard next != base else { throw LibraryStoreError.invalidManifest }
                    projected = next
                    if let next { try validatePlaylist(next) }
                }
                guard projected == byID[playlistID] else { throw LibraryStoreError.invalidManifest }
            }
        } catch { throw LibraryStoreError.invalidManifest }
    }
}

struct StoreManifest: Codable, Sendable {
    var version = 1
    // Older builds refuse v2 before decoding and therefore cannot collect a shared original.
    var retainedAssetsVersion: Int?
    // v3 protects personal lists from older builds that would discard them.
    // It does not enable storage optimization automatically.
    var listeningShelf: ListeningShelf?
    var catalogs: [String: CatalogSnapshot] = [:]
    var queues: [String: QueueSnapshot] = [:]
    var artifacts: [ArtifactRecord] = []
    var jobs: [DownloadJob] = []
    var collections: [DownloadCollection] = []
    var playlists: [LocalPlaylist] = []
    var outbox: [PlaylistOperation] = []
    var bookmarks: [ListeningBookmark] = []
    var listeningEvents: [ListeningEvent] = []
    var smartCollections: [SmartCollection] = []
    var remotePlaylists: [String: RemotePlaylistSnapshot] = [:]
    var playlistMutationDocuments: [PlaylistMutationDocument] = []
    var remotePlaylistMutations: [PlaylistMutationRecord] = []
    var deviceMusic: DeviceMusicLibraryState?
    var favourites = FavouriteTracksState()

    init() { }

    enum CodingKeys: String, CodingKey {
        case version, retainedAssetsVersion, listeningShelf, catalogs, queues, artifacts, jobs, collections, playlists, outbox
        case bookmarks, listeningEvents, smartCollections, remotePlaylists
        case playlistMutationDocuments, remotePlaylistMutations, deviceMusic, favourites
    }

    // Additive v1 fields default safely when opening an earlier snapshot from this implementation.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        guard (1...3).contains(version), (version == 3) == values.contains(.listeningShelf) else {
            throw LibraryStoreError.unsupportedVersion
        }
        if version == 2 || values.contains(.retainedAssetsVersion) {
            guard version >= 2, try values.decodeIfPresent(Int.self, forKey: .retainedAssetsVersion) == 1 else {
                throw LibraryStoreError.unsupportedVersion
            }
            retainedAssetsVersion = 1
        }
        if version == 3 {
            // Never overwrite a newer or unsupported shelf with an empty manifest.
            do { listeningShelf = try values.decode(ListeningShelf.self, forKey: .listeningShelf) }
            catch { throw LibraryStoreError.unsupportedVersion }
        }
        catalogs = try values.decodeIfPresent([String: CatalogSnapshot].self, forKey: .catalogs) ?? [:]
        queues = try values.decodeIfPresent([String: QueueSnapshot].self, forKey: .queues) ?? [:]
        guard queues.values.allSatisfy({ $0.entries.allSatisfy { $0.listeningReference == nil } }) else {
            throw LibraryStoreError.invalidManifest
        }
        artifacts = try values.decodeIfPresent([ArtifactRecord].self, forKey: .artifacts) ?? []
        jobs = try values.decodeIfPresent([DownloadJob].self, forKey: .jobs) ?? []
        collections = try values.decodeIfPresent([DownloadCollection].self, forKey: .collections) ?? []
        playlists = try values.decodeIfPresent([LocalPlaylist].self, forKey: .playlists) ?? []
        outbox = try values.decodeIfPresent([PlaylistOperation].self, forKey: .outbox) ?? []
        bookmarks = try values.decodeIfPresent([ListeningBookmark].self, forKey: .bookmarks) ?? []
        listeningEvents = try values.decodeIfPresent([ListeningEvent].self, forKey: .listeningEvents) ?? []
        smartCollections = try values.decodeIfPresent([SmartCollection].self, forKey: .smartCollections) ?? []
        remotePlaylists = try values.decodeIfPresent([String: RemotePlaylistSnapshot].self, forKey: .remotePlaylists) ?? [:]
        playlistMutationDocuments = try values.decodeIfPresent([PlaylistMutationDocument].self, forKey: .playlistMutationDocuments) ?? []
        remotePlaylistMutations = try values.decodeIfPresent([PlaylistMutationRecord].self, forKey: .remotePlaylistMutations) ?? []
        deviceMusic = try values.decodeIfPresent(DeviceMusicLibraryState.self, forKey: .deviceMusic)
        favourites = values.contains(.favourites) ? try values.decode(FavouriteTracksState.self, forKey: .favourites) : .init()
        try PlaylistMutationDocument.validate(documents: playlistMutationDocuments, records: remotePlaylistMutations)
        try jobs.forEach { try $0.validateCompletion() }
        try deviceMusic?.validate()
        try validateRetainedAssets()
        try validateListeningShelf()
        try favourites.validate(deviceLibraryID: deviceMusic?.id)
    }
}
