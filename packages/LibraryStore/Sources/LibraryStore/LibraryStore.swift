#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
import RevAMPedDomain

/// One reference to a verified original. Carry its exact byte identity to
/// the opened descriptor. The content proof alone grants no library access.
/// Release the reference once, after the consumer's byte operations drain.
public struct OriginalPlaybackLease: Sendable {
    public let id: UUID
    public let url: URL
    public let content: VerifiedOriginalContentID
}

/// A serialized, versioned local store. Every metadata mutation commits one atomic snapshot.
/// File promotion precedes the snapshot commit; an interrupted promotion can leave only an orphan,
/// never a ready record pointing at an incomplete file. This is not a remote sync transaction.
public actor LibraryStore {
    let root: URL
    let mediaDirectory: URL
    let manifestURL: URL
    var manifest: StoreManifest
    private var savedManifest: (size: Int, digest: Data)?
    private(set) var manifestRevision = UUID()
    var isOptimizingOriginals = false
    /// An unconfirmed change retired this snapshot. Reopen the store before
    /// offering writes again, even when the prior rows are still visible.
    public private(set) var manifestRequiresReopen = false
    var leases: [UUID: Int] = [:]
    // Process-local receipt identity only; the existing leases remain the pin authority.
    let receiverDeliveryStoreID = UUID()
    var receiverDeliveryNextSequence: UInt64 = 0
    var receiverDeliveryReferences: [UInt64: ReceiverDeliveryReference] = [:]
    var activeDownloads: Set<MediaID> = []
    var retentionGenerations: [String: Int] = [:]
    var verifiedModificationDates: [UUID: Date] = [:]
    let manifestWriter: @Sendable (Data, URL) throws -> Void
    var playlistMutationLease: PlaylistMutationLease?
    var activeLocalMusicImport: (id: UUID, control: ManagedOriginalControl)?
    #if canImport(AVFoundation)
    var localMusicInspector: any LocalMusicInspecting = NativeLocalMusicInspector()
    #else
    var localMusicInspector: any LocalMusicInspecting = PortableWaveInspector()
    #endif
    var localMusicCopyEnvironment = ManagedOriginalEnvironment()
    // Independent protected grant files; the existing manifest format stays unchanged.
    let protectedLibraryRegistry = ProtectedLibraryRegistry()
    var protectedOfflineStoreID: UUID?
    var activeProtectedOfflineSeal: UUID?
    var protectedOfflineStagedCandidate: (token: UUID, url: URL, bytes: Data)?
    let protectedOfflineWriter: @Sendable (Data, URL) throws -> Void
    /// Startup recovery messages are safe to display and never contain credential-bearing URLs.
    public private(set) var recoveryMessages: [String] = []

    /// Opens or creates a store. A corrupt manifest is preserved for recovery; a new empty store opens.
    public init(root: URL) throws {
        try self.init(root: root, manifestWriter: { data, url in try data.write(to: url, options: .atomic) })
    }

    /// Narrow fixture seam; production continues to atomically write the complete manifest.
    init(root: URL, manifestWriter: @escaping @Sendable (Data, URL) throws -> Void,
         protectedOfflineWriter: @escaping @Sendable (Data, URL) throws -> Void = LibraryStore.writeNewProtectedFile) throws {
        guard root.isFileURL else { throw LibraryStoreError.invalidManifest }
        self.root = root.standardizedFileURL
        mediaDirectory = root.appendingPathComponent("Media", isDirectory: true)
        manifestURL = root.appendingPathComponent("library-v1.json")
        self.manifestWriter = manifestWriter
        self.protectedOfflineWriter = protectedOfflineWriter
        try FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
        guard try mediaDirectory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw LibraryStoreError.invalidManifest
        }
        var restored = StoreManifest()
        if FileManager.default.fileExists(atPath: manifestURL.path) {
            guard try manifestURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw LibraryStoreError.invalidManifest
            }
            do {
                restored = try JSONDecoder().decode(StoreManifest.self, from: Data(contentsOf: manifestURL))
                for index in restored.remotePlaylistMutations.indices {
                    if [.dispatching, .verifying].contains(restored.remotePlaylistMutations[index].status) {
                        restored.remotePlaylistMutations[index].status = .uncertain
                    }
                    for attempt in restored.remotePlaylistMutations[index].attempts.indices {
                        if [.dispatching, .verifying].contains(restored.remotePlaylistMutations[index].attempts[attempt].state) {
                            restored.remotePlaylistMutations[index].attempts[attempt].state = .uncertain
                        }
                    }
                }
                try PlaylistMutationDocument.validate(documents: restored.playlistMutationDocuments, records: restored.remotePlaylistMutations)
            } catch LibraryStoreError.unsupportedVersion {
                throw LibraryStoreError.unsupportedVersion
            } catch {
                let recovery = root.appendingPathComponent("recovery-\(UUID().uuidString).json")
                try FileManager.default.copyItem(at: manifestURL, to: recovery)
                recoveryMessages = [LibraryStoreError.invalidManifest.localizedDescription]
                restored = StoreManifest()
            }
        }
        // A foreground task cannot be resumed merely because its last progress value was persisted.
        for index in restored.jobs.indices where [.queued, .downloading, .verifying].contains(restored.jobs[index].state) {
            restored.jobs[index].state = .failed
            restored.jobs[index].message = "The app closed before this foreground transfer completed. Retry to start again."
        }
        if var device = restored.deviceMusic {
            // Decoder leases are process-local. Removed originals need no protection after
            // a cold reopen; record/queue tombstones keep their occurrence identities.
            device.originals.removeAll { !$0.retained }
            for index in device.batches.indices where device.batches[index].state == .running {
                device.batches[index].state = .interrupted
                for item in device.batches[index].outcomes.indices where device.batches[index].outcomes[item].disposition == .queued {
                    device.batches[index].outcomes[item].disposition = .cancelled
                    device.batches[index].outcomes[item].error = .cancelled
                }
            }
            restored.deviceMusic = device
        }
        if restored.retainedAssetsVersion == 1 {
            restored.artifacts.removeAll { $0.retentionIDs.isEmpty }
            try restored.validateRetainedAssets()
        }
        // Persist legacy playlist occurrence IDs in the existing startup transaction, never in decoding.
        restored.collections = try restored.collections.map { try $0.normalizedPlaylistMetadata() }
        try restored.collections.forEach { try $0.validatePlaylistMetadata(allowLegacy: false) }
        manifest = restored
        let data = try JSONEncoder().encode(restored)
        try manifestWriter(data, manifestURL)
        savedManifest = (data.count, Data(SHA256.hash(data: data)))
        try Self.excludeFromBackup(mediaDirectory)
        // Only app-owned UUID files are eligible. A corrupt manifest's originals remain
        // untouched for recovery. This store has one process owner, not competing writers.
        if recoveryMessages.isEmpty, (restored.deviceMusic != nil || restored.retainedAssetsVersion == 1),
           try !FileManager.default.contentsOfDirectory(atPath: root.path).contains(where: {
               $0.hasPrefix("recovery-") && $0.hasSuffix(".json")
           }) {
            let referenced = Set(restored.artifacts.map(\.filename) + (restored.deviceMusic?.originals.map(\.filename) ?? []))
            for candidate in try FileManager.default.contentsOfDirectory(at: mediaDirectory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) {
                let filename = candidate.lastPathComponent
                let components = filename.split(separator: ".", omittingEmptySubsequences: false)
                guard components.count == 2, UUID(uuidString: String(components[0])) != nil,
                      !referenced.contains(filename),
                      (try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map({ $0.isRegularFile == true && $0.isSymbolicLink != true }) == true else { continue }
                try? FileManager.default.removeItem(at: candidate)
            }
        }
    }

    /// Replaces a complete account/server/library catalog after validating its scope.
    public func saveCatalog(_ tracks: [Track], account: String, server: String, library: String) throws {
        guard !account.isEmpty, !server.isEmpty, !library.isEmpty,
              tracks.allSatisfy({ $0.id.account.utf8.elementsEqual(account.utf8) &&
                  $0.id.server.utf8.elementsEqual(server.utf8) && $0.id.library.utf8.elementsEqual(library.utf8) }),
              Set(tracks.map(\.id)).count == tracks.count else { throw LibraryStoreError.invalidScope }
        try tracks.forEach(Self.validateMetadata)
        var next = manifest
        next.catalogs[Self.scopeKey([account, server, library])] = .init(account: account, server: server, library: library, tracks: tracks)
        try commit(next)
    }

    /// Returns only the requested library's last successfully persisted catalog.
    public func catalog(account: String, server: String, library: String) -> [Track] {
        manifest.catalogs[Self.scopeKey([account, server, library])]?.tracks ?? []
    }

    /// Persists the remote playlist index separately from device-local curation.
    public func saveRemotePlaylists(_ playlists: [MusicPlaylist], account: String, server: String, library: String) throws {
        guard !account.isEmpty, !server.isEmpty, !library.isEmpty,
              Set(playlists.map(\.id)).count == playlists.count,
              playlists.allSatisfy({ $0.id.account.utf8.elementsEqual(account.utf8) &&
                  $0.id.server.utf8.elementsEqual(server.utf8) && $0.id.library.utf8.elementsEqual(library.utf8) }) else {
            throw LibraryStoreError.invalidScope
        }
        for playlist in playlists {
            guard Set(playlist.entries.map(\.id)).count == playlist.entries.count,
                  playlist.entries.allSatisfy({ $0.track.id.account.utf8.elementsEqual(account.utf8) &&
                      $0.track.id.server.utf8.elementsEqual(server.utf8) }) else {
                throw LibraryStoreError.invalidScope
            }
            try playlist.entries.forEach { try Self.validateMetadata($0.track) }
        }
        var next = manifest
        next.remotePlaylists[Self.scopeKey([account, server, library])] = .init(account: account, server: server, library: library, playlists: playlists)
        try commit(next)
    }

    /// Returns the selected library's last persisted remote playlist index for disconnected browsing.
    public func remotePlaylists(account: String, server: String, library: String) -> [MusicPlaylist] {
        manifest.remotePlaylists[Self.scopeKey([account, server, library])]?.playlists ?? []
    }

    /// Stores duplicate-safe queue state without a playback/autoplay flag.
    public func saveQueue(_ queue: QueueSnapshot, account: String) throws {
        guard !account.isEmpty, queue.entries.allSatisfy({
            $0.listeningReference == nil && $0.track.id.account.utf8.elementsEqual(account.utf8)
        }),
              Set(queue.entries.map(\.id)).count == queue.entries.count,
              queue.position.isFinite, queue.position >= 0,
              queue.currentID == nil || queue.entries.contains(where: { $0.id == queue.currentID }) else {
            throw LibraryStoreError.invalidScope
        }
        try queue.entries.forEach { try Self.validateMetadata($0.track) }
        var next = manifest; next.queues[Self.scopeKey([account])] = queue; try commit(next)
    }

    /// Restores the selected account's queue; the caller must keep playback paused.
    public func queue(account: String) -> QueueSnapshot { manifest.queues[Self.scopeKey([account])] ?? .init() }

    /// Nonthrowing inventory is also used for retention and recovery. Cancellation
    /// must never turn an intact original into a missing row on those paths.
    public func downloads(account: String) -> [OfflineTrack] {
        (try? retainedTracks(account: account, verification: .complete)) ?? []
    }

    func retainedTracks(account: String, verification: OriginalVerification) throws -> [OfflineTrack] {
        guard !manifestRequiresReopen else { return [] }
        var tracks: [OfflineTrack] = []
        // Profile IDs are opaque provider values, even when Swift considers two spellings equal.
        for record in manifest.artifacts where record.item.id.account.utf8.elementsEqual(account.utf8) && !record.retentionIDs.isEmpty {
            if let listed = try listedItem(record, verification: verification) { tracks.append(listed.item) }
        }
        try verification.check()
        return tracks.sorted { $0.addedAt > $1.addedAt }
    }

    /// Resolves a retained file only after its byte count and SHA-256 have been verified.
    public func localURL(for id: MediaID) throws -> URL? {
        try requireCurrentManifest()
        try Self.checkDownloadCancellation()
        guard let record = manifest.artifacts.first(where: { $0.item.id.hasSameSource(as: id) && !$0.retentionIDs.isEmpty }) else { return nil }
        return try verifiedURL(record, verification: .cancellable)
    }

    /// Protects an artifact from removal while a decoder owns its URL. Release after playback.
    public func acquirePlaybackLease(for id: MediaID) throws -> (id: UUID, url: URL)? {
        try requireCurrentManifest()
        try Self.checkDownloadCancellation()
        guard let record = manifest.artifacts.first(where: { $0.item.id.hasSameSource(as: id) && !$0.retentionIDs.isEmpty }) else { return nil }
        let url = try verifiedURL(record, verification: .cancellable)
        try Self.checkDownloadCancellation()
        leases[record.item.artifactID, default: 0] += 1
        return (record.item.artifactID, url)
    }

    /// Compatibility for clients requiring only a pin. Decoders use the
    /// original lease so they can verify the file they actually open.
    public func acquirePlaybackLease(matching track: Track) throws -> (id: UUID, url: URL)? {
        try acquireOriginalPlaybackLease(matching: track).map { ($0.id, $0.url) }
    }

    /// A visible download can be replaced by a different original with the
    /// same recording, part and length. Never substitute it during admission.
    private func retainedOriginal(matching track: Track, expectedArtifactID: UUID?) throws -> ArtifactRecord? {
        try requireCurrentManifest()
        var matches = manifest.artifacts.lazy.filter { $0.item.id == track.id && !$0.retentionIDs.isEmpty }.makeIterator()
        guard let record = matches.next(), matches.next() == nil,
              expectedArtifactID == nil || record.item.artifactID == expectedArtifactID,
              record.item.quality == .original,
              let selected = record.selectedOriginal,
              track.matchesRetainedOriginal(selected, bytes: record.item.bytes),
              record.sourceSize.map({ $0 == record.item.bytes }) ?? true else { return nil }
        return record
    }

    /// Validate the displayed retained edition before replacing the queue.
    /// Playback independently obtains a verified lease when opening the file.
    public func verifyOriginal(_ track: Track, expectedArtifactID: UUID) throws {
        try Self.checkDownloadCancellation()
        guard let record = try retainedOriginal(matching: track, expectedArtifactID: expectedArtifactID) else {
            throw LibraryStoreError.corruptFile
        }
        _ = try verifiedURL(record, verification: .cancellable)
        try Self.checkDownloadCancellation()
    }

    /// The optional selection is transient. Restored queues still require an
    /// exact part and length, a unique retained original and full integrity.
    public func acquireOriginalPlaybackLease(matching track: Track, expectedArtifactID: UUID? = nil) throws -> OriginalPlaybackLease? {
        try Self.checkDownloadCancellation()
        guard let record = try retainedOriginal(matching: track, expectedArtifactID: expectedArtifactID) else { return nil }
        let url = try verifiedURL(record, verification: .cancellable)
        let content = try VerifiedOriginalContentID(sha256: record.sha256, bytes: record.item.bytes)
        try Self.checkDownloadCancellation()
        leases[record.item.artifactID, default: 0] += 1
        return OriginalPlaybackLease(id: record.item.artifactID, url: url, content: content)
    }

    /// Releases one playback reference and collects unretained files after the last lease.
    public func releasePlaybackLease(_ id: UUID) throws {
        if let count = leases[id] { leases[id] = count > 1 ? count - 1 : nil }
        try collectUnretained()
    }

    /// Adds an independent reason to retain the same physical original file.
    public func retain(trackID: MediaID, retentionID: String) throws {
        try Self.checkDownloadCancellation()
        guard !retentionID.isEmpty, let index = manifest.artifacts.lastIndex(where: { $0.item.id.hasSameSource(as: trackID) }) else {
            throw LibraryStoreError.corruptFile
        }
        let record = manifest.artifacts[index]
        guard let item = record.selectedItem else { throw LibraryStoreError.corruptFile }
        if record.retentionIDs.isEmpty, manifest.collections.contains(where: {
            $0.account.utf8.elementsEqual(trackID.account.utf8) && $0.id == retentionID && $0.kind == .playlist
        }) { throw MusicError.cancelled }
        try checkDownloadCollection(track: item.track, bytes: item.bytes, retentionID: retentionID)
        _ = try verifiedURL(record)
        var next = manifest
        next.artifacts[index].retentionIDs.insert(retentionID)
        try Self.checkDownloadCancellation()
        try commit(next)
    }

    /// Retains exactly the unchanged, already protected Original from a captured snapshot.
    /// This checks local integrity and metadata; callers still establish source/profile authorization.
    public func retain(original: OfflineTrack, retentionID: String) throws {
        try Self.checkDownloadCancellation()
        guard !retentionID.isEmpty, original.quality == .original,
              let index = manifest.artifacts.firstIndex(where: {
                  $0.selectedItem == original && !$0.retentionIDs.isEmpty
              }) else { throw LibraryStoreError.corruptFile }
        guard let item = manifest.artifacts[index].selectedItem, item.track.matchesDisplayedTrack(original.track) else {
            throw LibraryStoreError.corruptFile
        }
        try checkDownloadCollection(track: item.track, bytes: item.bytes, retentionID: retentionID)
        _ = try verifiedURL(manifest.artifacts[index])
        var next = manifest
        next.artifacts[index].retentionIDs.insert(retentionID)
        try Self.checkDownloadCancellation()
        try commit(next)
    }

    /// Compare and remove a single captured, independently owned reason in
    /// one Store turn. Never apply a stale confirmation to a newer download,
    /// a playlist or another record sharing the same physical bytes.
    public func removeRetention(_ retentionID: String, account: String, matching original: OfflineTrack) throws {
        try requireCurrentManifest()
        try Self.checkDownloadCancellation()
        guard !account.isEmpty, !retentionID.isEmpty, original.id.account.utf8.elementsEqual(account.utf8),
              !manifest.collections.contains(where: { $0.account.utf8.elementsEqual(account.utf8) && $0.id == retentionID }) else {
            throw LibraryStoreError.invalidScope
        }
        guard let index = manifest.artifacts.firstIndex(where: { $0.item.artifactID == original.artifactID }),
              let selected = manifest.artifacts[index].selectedItem, selected == original,
              selected.track.matchesDisplayedTrack(original.track), original.retainedEdition != nil,
              manifest.artifacts[index].retentionIDs.contains(retentionID) else {
            throw LibraryStoreError.corruptFile
        }
        var next = manifest
        removeOwner(retentionID, account: account, from: &next, indices: index...index)
        try Self.checkDownloadCancellation()
        try commit(next)
        retentionGenerations[Self.scopeKey([account, retentionID]), default: 0] += 1
        try collectUnretained()
    }

    /// Removes only one account's retention reason; other collections and active playback keep bytes.
    public func removeRetention(_ retentionID: String, account: String) throws {
        try requireCurrentManifest()
        var next = manifest
        let indices = next.artifacts.indices
        removeOwner(retentionID, account: account, from: &next, indices: indices)
        next.collections.removeAll { $0.account.utf8.elementsEqual(account.utf8) && $0.id == retentionID }
        try commit(next)
        retentionGenerations[Self.scopeKey([account, retentionID]), default: 0] += 1
        try collectUnretained()
    }

    /// Older manifests could pin a replacement solely by recording ID. Reconcile
    /// only records touched by an explicit removal. Index each remaining playlist
    /// at most once, leaving manual and non-playlist owners alone.
    private func removeOwner(_ owner: String, account: String, from next: inout StoreManifest,
                             indices: some Sequence<Int>) {
        var playlists = [String: DownloadCollection]()
        for list in next.collections where list.account.utf8.elementsEqual(account.utf8) && list.kind == .playlist {
            playlists[list.id] = list
        }
        var membership = [String: [MediaID: [Track]]]()
        for index in indices where next.artifacts[index].item.id.account.utf8.elementsEqual(account.utf8) {
            guard next.artifacts[index].retentionIDs.remove(owner) != nil,
                  let item = next.artifacts[index].selectedItem else { continue }
            for reason in next.artifacts[index].retentionIDs {
                guard let list = playlists[reason] else { continue }
                if membership[reason] == nil { membership[reason] = Dictionary(grouping: list.tracks, by: \.id) }
                if !list.protects(item.track, bytes: item.bytes, candidates: membership[reason]?[item.id] ?? []) {
                    next.artifacts[index].retentionIDs.remove(reason)
                }
            }
        }
    }

    /// Saves collection membership and protects any existing matching originals atomically.
    public func saveDownloadCollection(_ collection: DownloadCollection) throws {
        guard !collection.account.isEmpty, !collection.id.isEmpty,
              collection.tracks.allSatisfy({ $0.id.account.utf8.elementsEqual(collection.account.utf8) }) else { throw LibraryStoreError.invalidScope }
        try collection.tracks.forEach(Self.validateMetadata)
        let previous = manifest.collections.first { $0.id == collection.id && $0.account.utf8.elementsEqual(collection.account.utf8) }
        let collection = try collection.normalizedPlaylistMetadata(preserving: previous)
        var next = manifest
        next.collections.removeAll { $0.id == collection.id && $0.account.utf8.elementsEqual(collection.account.utf8) }
        next.collections.append(collection)
        let rows = Dictionary(grouping: collection.tracks, by: \.id)
        for index in next.artifacts.indices {
            let record = next.artifacts[index]
            // A fixed playlist never revives a superseded copy still playing.
            // Other collections can explicitly protect every retained version.
            guard record.item.id.account.utf8.elementsEqual(collection.account.utf8),
                  collection.kind != .playlist || !record.retentionIDs.isEmpty else { continue }
            if let candidates = rows[record.item.id],
               let track = collection.kind == .playlist ? record.selectedOriginal : record.item.track,
               collection.protects(track, bytes: record.item.bytes, candidates: candidates) {
                next.artifacts[index].retentionIDs.insert(collection.id)
            } else {
                next.artifacts[index].retentionIDs.remove(collection.id)
            }
        }
        try commit(next)
        try collectUnretained()
    }

    /// Creates a named fixed snapshot, or returns an identical capture without changing its saved date.
    /// A conflicting capture or an independent manual reason with the same account/ID is never overwritten.
    @discardableResult
    public func saveDownloadedPlaylistSnapshot(collectionID: String, account: String, title: String,
                                               origin: DownloadPlaylistOrigin? = nil,
                                               occurrences: [DownloadedPlaylistOccurrence],
                                               savedAt: Date = .now) throws -> DownloadCollection {
        try Self.checkDownloadCancellation()
        try requireCurrentManifest()
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LibraryStoreError.invalidPlaylist }
        let collection = DownloadCollection(id: collectionID, account: account, title: title, kind: .playlist,
            tracks: occurrences.map(\.track), savedAt: savedAt,
            playlistOccurrenceIDs: occurrences.map(\.id), playlistOrigin: origin)
        try collection.validatePlaylistMetadata(allowLegacy: false)
        try collection.tracks.forEach(Self.validateMetadata)
        if let previous = manifest.collections.first(where: { $0.id == collectionID && $0.account.utf8.elementsEqual(account.utf8) }) {
            guard previous.kind == .playlist, previous.title == title,
                  previous.id.utf8.elementsEqual(collectionID.utf8),
                  previous.playlistOccurrenceIDs == collection.playlistOccurrenceIDs,
                  previous.hasSameTracks(as: collection), previous.hasSameOrigin(as: collection) else {
                throw LibraryStoreError.invalidPlaylist
            }
            return previous
        }
        guard !manifest.artifacts.contains(where: { $0.item.id.account.utf8.elementsEqual(account.utf8) && $0.retentionIDs.contains(collectionID) })
        else { throw LibraryStoreError.invalidPlaylist }
        try Self.checkDownloadCancellation()
        try saveDownloadCollection(collection)
        return collection
    }

    /// Reads saved playlist occurrences and actual cached listing state without live membership requests.
    public func downloadedPlaylistSnapshots(account: String) throws -> [DownloadedPlaylistSnapshot] {
        try requireCurrentManifest()
        let stored = try downloadsSnapshot(account: account)
        var saved = [MediaID: OfflineTrack]()
        for original in stored.offlineTracks {
            guard saved.updateValue(original, forKey: original.id) == nil else { throw LibraryStoreError.invalidManifest }
        }
        return try stored.collections.filter { $0.kind == .playlist }.map {
            try Self.playlistSnapshot($0, originals: saved)
        }
    }

    private static func playlistSnapshot(_ collection: DownloadCollection,
                                          originals: [MediaID: OfflineTrack]) throws -> DownloadedPlaylistSnapshot {
        try collection.validatePlaylistMetadata(allowLegacy: false)
        guard collection.kind == .playlist, let ids = collection.playlistOccurrenceIDs else {
            throw LibraryStoreError.invalidPlaylist
        }
        let occurrences = zip(ids, collection.tracks).map { DownloadedPlaylistOccurrence(id: $0.0, track: $0.1) }
        var available = Set<UUID>()
        var artifacts = [MediaID: UUID]()
        for row in occurrences {
            try checkDownloadCancellation()
            guard let local = originals[row.track.id], local.quality == .original,
                  row.track.matchesRetainedOriginal(local.track, bytes: local.bytes) else { continue }
            available.insert(row.id)
            artifacts[local.id] = local.artifactID
        }
        return DownloadedPlaylistSnapshot(collection: collection, occurrences: occurrences,
            availableOccurrenceIDs: available, availableArtifacts: artifacts)
    }

    /// Revalidate a displayed saved playlist in one Store turn. Only inspect
    /// files in this selection. Keep repetitions, reject changed availability,
    /// and verify the chosen starting file before any queue mutation.
    public func verifiedDownloadedPlaylist(_ expected: DownloadedPlaylistSnapshot, account: String,
                                            startingAt occurrenceID: UUID? = nil,
                                            selectedOccurrenceIDs: Set<UUID>? = nil) throws -> [Track] {
        try requireCurrentManifest()
        try Self.checkDownloadCancellation()
        guard !account.isEmpty, expected.collection.account.utf8.elementsEqual(account.utf8) else {
            throw LibraryStoreError.invalidScope
        }
        var matches = manifest.collections.lazy.filter {
            $0.account.utf8.elementsEqual(account.utf8) && $0.id == expected.id
        }.makeIterator()
        guard let collection = matches.next(), matches.next() == nil else { throw LibraryStoreError.missingPlaylist }
        let required = Set(collection.tracks.map(\.id))
        // Use the displayed start only to schedule work. Validate the exact
        // occurrence and edition against current membership before admission.
        let plannedStart = expected.occurrences.first {
            expected.availableOccurrenceIDs.contains($0.id) && selectedOccurrenceIDs?.contains($0.id) != false &&
                (occurrenceID == nil || $0.id == occurrenceID)
        }?.track.id
        var originals = [MediaID: OfflineTrack]()
        for record in manifest.artifacts where required.contains(record.item.id) && !record.retentionIDs.isEmpty {
            try Self.checkDownloadCancellation()
            let candidate: OfflineTrack?
            if record.item.id == plannedStart {
                // Check all other files before reading the first song. A long
                // library scan must not leave that file's earlier digest stale.
                candidate = record.selectedItem
            } else {
                candidate = try listedItem(record, verification: .cancellable)?.item
            }
            guard let item = candidate else { continue }
            guard originals.updateValue(item, forKey: item.id) == nil else { throw LibraryStoreError.invalidManifest }
        }
        let current = try Self.playlistSnapshot(collection, originals: originals)
        guard current.hasSamePlaybackSelection(as: expected) else { throw LibraryStoreError.missingOccurrence }
        // A selection can include known unavailable rows. Unknown rows
        // belong to a different read and must never be silently dropped.
        if let selectedOccurrenceIDs, !selectedOccurrenceIDs.isSubset(of: current.occurrences.map(\.id)) {
            throw LibraryStoreError.missingOccurrence
        }
        let available = current.occurrences.filter {
            current.availableOccurrenceIDs.contains($0.id) && selectedOccurrenceIDs?.contains($0.id) != false
        }
        guard let first = available.first(where: { occurrenceID == nil || $0.id == occurrenceID }),
              let artifact = current.availableArtifacts[first.track.id] else { throw LibraryStoreError.missingOccurrence }
        // A touched file needs exactly one full hash here. A cached date
        // cannot satisfy playback verification, even for a repeated occurrence.
        guard first.track.id == plannedStart,
              let record = try retainedOriginal(matching: first.track, expectedArtifactID: artifact),
              let listing = try listedItem(record, verification: .cancellable) else {
            throw LibraryStoreError.missingOccurrence
        }
        if !listing.readContents { _ = try verifiedURL(record, verification: .cancellable) }
        try Self.checkDownloadCancellation()
        return available.map(\.track)
    }

    /// Snapshot collections remain available offline, even if some members failed to download.
    public func downloadCollections(account: String) -> [DownloadCollection] {
        manifest.collections.filter { $0.account.utf8.elementsEqual(account.utf8) }
    }
    /// Jobs are separate from the retained music library.
    public func downloadJobs(account: String) -> [DownloadJob] {
        manifest.jobs.filter { $0.track.id.account.utf8.elementsEqual(account.utf8) }
    }
    /// Unique bytes count each physical representation once, regardless of memberships.
    public func retainedBytes(account: String) -> Int64 { uniqueRetainedBytes(for: downloads(account: account)) }

    private static let recoveryMessage = "The last save could not be confirmed. Reopen your library before making more changes."

    func requireCurrentManifest() throws {
        guard !manifestRequiresReopen else { throw MusicError.storage(Self.recoveryMessage) }
    }

    func commit(_ next: StoreManifest) throws {
        try requireCurrentManifest()
        try next.collections.forEach { try $0.validatePlaylistMetadata(allowLegacy: false) }
        try PlaylistMutationDocument.validate(documents: next.playlistMutationDocuments, records: next.remotePlaylistMutations)
        try next.jobs.forEach { try $0.validateCompletion() }
        try next.deviceMusic?.validate()
        try next.validateRetainedAssets()
        try next.validateListeningShelf()
        try next.favourites.validate(deviceLibraryID: next.deviceMusic?.id)
        let affected = protectedLibraryRegistry.changes(from: manifest, to: next)
        let bytes: Data
        do { bytes = try JSONEncoder().encode(next) }
        catch { throw MusicError.storage("The library change could not be saved.") }
        do { try manifestWriter(bytes, manifestURL) }
        catch {
            // A write can fail before *or after* replacing the old file. Only
            // the exact last confirmed snapshot is safe to keep using here.
            // Do not replay writes or remove a possibly committed original.
            if let savedManifest,
               let persisted = try? Self.readProtectedOfflineFile(manifestURL, maximumBytes: savedManifest.size),
               persisted.count == savedManifest.size,
               Data(SHA256.hash(data: persisted)) == savedManifest.digest {
                throw MusicError.storage("The local library could not be saved. Your previous saved state remains available.")
            }
            manifestRequiresReopen = true
            protectedLibraryRegistry.retireAll()
            recoveryMessages.append(Self.recoveryMessage)
            throw MusicError.storage(Self.recoveryMessage)
        }
        savedManifest = (bytes.count, Data(SHA256.hash(data: bytes)))
        protectedLibraryRegistry.commit(affected) { manifest = next }
        manifestRevision = UUID()
    }

    func collectUnretained() throws {
        guard !manifestRequiresReopen else { return }
        let removed = manifest.artifacts.filter { $0.retentionIDs.isEmpty && leases[$0.item.artifactID, default: 0] == 0 }
        let localRemoved = manifest.deviceMusic?.originals.filter { !$0.retained && leases[$0.artifactID, default: 0] == 0 } ?? []
        guard !removed.isEmpty || !localRemoved.isEmpty else { return }
        let ids = Set(removed.map { $0.item.artifactID })
        let localIDs = Set(localRemoved.map(\.artifactID))
        var next = manifest; next.artifacts.removeAll { ids.contains($0.item.artifactID) }
        next.deviceMusic?.originals.removeAll { localIDs.contains($0.artifactID) }
        try commit(next)
        // A physical file can outlive the logical artifact that first brought it in.
        // Pinned tombstones remain in next, so both lease and durable ownership count.
        let unbound = Set(removed.map(\.filename) + localRemoved.map(\.filename)).subtracting(next.boundOriginalFilenames)
        for filename in unbound {
            if let url = try? safeMediaURL(filename) { try? FileManager.default.removeItem(at: url) }
        }
        for id in ids.union(localIDs) { verifiedModificationDates.removeValue(forKey: id) }
    }

    func safeMediaURL(_ filename: String) throws -> URL {
        var directory = stat()
        guard lstat(mediaDirectory.path, &directory) == 0, (directory.st_mode & S_IFMT) == S_IFDIR else { throw LibraryStoreError.corruptFile }
        guard filename == URL(fileURLWithPath: filename).lastPathComponent,
              !filename.contains("/"), !filename.contains("\\"), !filename.contains(".."),
              UUID(uuidString: String(filename.split(separator: ".").first ?? "")) != nil else {
            throw LibraryStoreError.corruptFile
        }
        let url = mediaDirectory.appendingPathComponent(filename)
        guard url.resolvingSymlinksInPath().deletingLastPathComponent() == mediaDirectory.resolvingSymlinksInPath() else {
            throw LibraryStoreError.corruptFile
        }
        return url
    }

    /// A read used to open music or publish a throwing snapshot can be
    /// withdrawn. Inventory, reuse, enrollment and cleanup keep their original
    /// full-read behavior, including callers that interpret errors as absence.
    enum OriginalVerification {
        case complete, cancellable

        func check() throws {
            if case .cancellable = self { try LibraryStore.checkDownloadCancellation() }
        }
    }

    #if DEBUG
    /// A task-local observation point for deterministic cancellation tests.
    /// Only the byte count is visible, never the file, digest or location.
    @TaskLocal static var didReadOriginalChunk: (@Sendable (Int) -> Void)?
    #endif

    func verifiedURL(_ record: ArtifactRecord, verification: OriginalVerification = .complete) throws -> URL {
        try verification.check()
        let url = try safeMediaURL(record.filename)
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink != true,
              Int64(values?.fileSize ?? -1) == record.item.bytes,
              try Self.digest(url, verification: verification) == record.sha256 else { throw LibraryStoreError.corruptFile }
        try verification.check()
        return url
    }

    private func listedItem(_ record: ArtifactRecord, verification: OriginalVerification) throws
        -> (item: OfflineTrack, readContents: Bool)? {
        try verification.check()
        guard let item = record.selectedItem else { return nil }
        do {
            let read = try inspectListing(record, verification: verification)
            return (item, read.readContents)
        } catch MusicError.cancelled {
            throw MusicError.cancelled
        } catch {
            try verification.check()
            return nil
        }
    }

    func listedURL(_ record: ArtifactRecord) throws -> URL {
        try inspectListing(record, verification: .complete).url
    }

    // Listing unchanged originals needs only a stat. A changed or unknown
    // modification date requires reading the complete file again.
    private func inspectListing(_ record: ArtifactRecord, verification: OriginalVerification) throws
        -> (url: URL, readContents: Bool) {
        let url = try safeMediaURL(record.filename)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              Int64(values.fileSize ?? -1) == record.item.bytes else { throw LibraryStoreError.corruptFile }
        if let date = values.contentModificationDate,
           date == record.verifiedModificationDate || date == verifiedModificationDates[record.item.artifactID] {
            return (url, false)
        }
        _ = try verifiedURL(record, verification: verification)
        try verification.check()
        if let date = values.contentModificationDate { verifiedModificationDates[record.item.artifactID] = date }
        return (url, true)
    }

    static func digest(_ url: URL, verification: OriginalVerification = .complete) throws -> String {
        try verification.check()
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while true {
            try verification.check()
            guard let data = try handle.read(upToCount: 1_048_576), !data.isEmpty else { break }
            #if DEBUG
            didReadOriginalChunk?(data.count)
            #endif
            try verification.check()
            hash.update(data: data)
        }
        try verification.check()
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func scopeKey(_ fields: [String]) -> String {
        let data = (try? JSONEncoder().encode(fields)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func validateMetadata(_ track: Track) throws {
        guard !track.id.account.isEmpty, !track.id.server.isEmpty, !track.id.library.isEmpty, !track.id.key.isEmpty else {
            throw LibraryStoreError.invalidScope
        }
        for path in track.parts.map(\.path) + [track.artworkPath].compactMap({ $0 }) {
            guard path.hasPrefix("/"), !path.hasPrefix("//"),
                  !path.contains("?"), !path.contains("#"), !path.contains("\\"),
                  !path.lowercased().contains("%3f"), !path.lowercased().contains("%23"),
                  !(path.removingPercentEncoding ?? path).split(separator: "/").contains("..") else {
                throw LibraryStoreError.unsafeMetadata
            }
        }
    }

    static func excludeFromBackup(_ url: URL) throws {
        #if canImport(Darwin)
        var mutableURL = url; var values = URLResourceValues(); values.isExcludedFromBackup = true
        try mutableURL.setResourceValues(values)
        #endif
    }
}
