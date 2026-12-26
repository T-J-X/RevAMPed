import AVFoundation
import CryptoKit
import Darwin
import Foundation
import RevAMPedDomain

/// A serialized, versioned local store. Every metadata mutation commits one atomic snapshot.
/// File promotion precedes the snapshot commit; an interrupted promotion can leave only an orphan,
/// never a ready record pointing at an incomplete file. This is not a remote sync transaction.
public actor LibraryStore {
    let root: URL
    let mediaDirectory: URL
    let manifestURL: URL
    var manifest: StoreManifest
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
    var localMusicInspector: any LocalMusicInspecting = NativeLocalMusicInspector()
    var localMusicCopyEnvironment = ManagedOriginalEnvironment()
    // Independent protected grant files; the existing manifest format stays unchanged.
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
         protectedOfflineWriter: @escaping @Sendable (Data, URL) throws -> Void = { data, url in try data.write(to: url, options: .atomic) }) throws {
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
                guard restored.version == 1 else { throw LibraryStoreError.unsupportedVersion }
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
        // Persist legacy playlist occurrence IDs in the existing startup transaction, never in decoding.
        restored.collections = try restored.collections.map { try $0.normalizedPlaylistMetadata() }
        try restored.collections.forEach { try $0.validatePlaylistMetadata(allowLegacy: false) }
        manifest = restored
        let data = try JSONEncoder().encode(restored)
        try manifestWriter(data, manifestURL)
        try Self.excludeFromBackup(mediaDirectory)
        // Only app-owned UUID files are eligible. A corrupt manifest's originals remain
        // untouched for recovery. This store has one process owner, not competing writers.
        if recoveryMessages.isEmpty, restored.deviceMusic != nil {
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
              tracks.allSatisfy({ $0.id.account == account && $0.id.server == server && $0.id.library == library }),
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
              playlists.allSatisfy({ $0.id.account == account && $0.id.server == server && $0.id.library == library }) else {
            throw LibraryStoreError.invalidScope
        }
        for playlist in playlists {
            guard Set(playlist.entries.map(\.id)).count == playlist.entries.count,
                  playlist.entries.allSatisfy({ $0.track.id.account == account && $0.track.id.server == server }) else {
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
        guard !account.isEmpty, queue.entries.allSatisfy({ $0.track.id.account == account }),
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

    /// Returns verified retained tracks, excluding corrupt or missing files.
    public func downloads(account: String) -> [OfflineTrack] {
        manifest.artifacts.compactMap { record in
            guard record.item.track.id.account == account, !record.retentionIDs.isEmpty,
                  (try? listedURL(record)) != nil else { return nil }
            return record.item
        }.sorted { $0.addedAt > $1.addedAt }
    }

    /// Resolves a retained file only after its byte count and SHA-256 have been verified.
    public func localURL(for id: MediaID) throws -> URL? {
        guard let record = manifest.artifacts.first(where: { $0.item.id == id && !$0.retentionIDs.isEmpty }) else { return nil }
        return try verifiedURL(record)
    }

    /// Protects an artifact from removal while a decoder owns its URL. Release after playback.
    public func acquirePlaybackLease(for id: MediaID) throws -> (id: UUID, url: URL)? {
        guard let record = manifest.artifacts.first(where: { $0.item.id == id && !$0.retentionIDs.isEmpty }) else { return nil }
        let url = try verifiedURL(record)
        leases[record.item.artifactID, default: 0] += 1
        return (record.item.artifactID, url)
    }

    /// Releases one playback reference and collects unretained files after the last lease.
    public func releasePlaybackLease(_ id: UUID) throws {
        if let count = leases[id] { leases[id] = count > 1 ? count - 1 : nil }
        try collectUnretained()
    }

    /// Adds an independent reason to retain the same physical original file.
    public func retain(trackID: MediaID, retentionID: String) throws {
        try Self.checkDownloadCancellation()
        guard !retentionID.isEmpty, let index = manifest.artifacts.lastIndex(where: { $0.item.id == trackID }) else {
            throw LibraryStoreError.corruptFile
        }
        _ = try verifiedURL(manifest.artifacts[index])
        var next = manifest; next.artifacts[index].retentionIDs.insert(retentionID)
        try Self.checkDownloadCancellation()
        try commit(next)
    }

    /// Retains exactly the unchanged, already protected Original from a captured snapshot.
    /// This checks local integrity and metadata; callers still establish source/profile authorization.
    public func retain(original: OfflineTrack, retentionID: String) throws {
        try Self.checkDownloadCancellation()
        guard !retentionID.isEmpty, original.quality == .original,
              let index = manifest.artifacts.firstIndex(where: {
                  $0.item == original && !$0.retentionIDs.isEmpty
              }) else { throw LibraryStoreError.corruptFile }
        _ = try verifiedURL(manifest.artifacts[index])
        var next = manifest
        next.artifacts[index].retentionIDs.insert(retentionID)
        try Self.checkDownloadCancellation()
        try commit(next)
    }

    /// Removes only one account's retention reason; other collections and active playback keep bytes.
    public func removeRetention(_ retentionID: String, account: String) throws {
        var next = manifest
        for index in next.artifacts.indices where next.artifacts[index].item.track.id.account == account {
            next.artifacts[index].retentionIDs.remove(retentionID)
        }
        next.collections.removeAll { $0.account == account && $0.id == retentionID }
        try commit(next)
        retentionGenerations[Self.scopeKey([account, retentionID]), default: 0] += 1
        try collectUnretained()
    }

    /// Saves collection membership and protects any existing matching originals atomically.
    public func saveDownloadCollection(_ collection: DownloadCollection) throws {
        guard !collection.account.isEmpty, !collection.id.isEmpty,
              collection.tracks.allSatisfy({ $0.id.account == collection.account }) else { throw LibraryStoreError.invalidScope }
        try collection.tracks.forEach(Self.validateMetadata)
        let previous = manifest.collections.first { $0.id == collection.id && $0.account == collection.account }
        let collection = try collection.normalizedPlaylistMetadata(preserving: previous)
        var next = manifest
        next.collections.removeAll { $0.id == collection.id && $0.account == collection.account }
        next.collections.append(collection)
        let ids = Set(collection.tracks.map(\.id))
        for index in next.artifacts.indices where next.artifacts[index].item.track.id.account == collection.account {
            if ids.contains(next.artifacts[index].item.id) { next.artifacts[index].retentionIDs.insert(collection.id) }
            else { next.artifacts[index].retentionIDs.remove(collection.id) }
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
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LibraryStoreError.invalidPlaylist }
        let collection = DownloadCollection(id: collectionID, account: account, title: title, kind: .playlist,
            tracks: occurrences.map(\.track), savedAt: savedAt,
            playlistOccurrenceIDs: occurrences.map(\.id), playlistOrigin: origin)
        try collection.validatePlaylistMetadata(allowLegacy: false)
        try collection.tracks.forEach(Self.validateMetadata)
        if let previous = manifest.collections.first(where: { $0.id == collectionID && $0.account == account }) {
            guard previous.kind == .playlist, previous.title == title, previous.tracks == collection.tracks,
                  previous.playlistOccurrenceIDs == collection.playlistOccurrenceIDs,
                  previous.playlistOrigin == origin else { throw LibraryStoreError.invalidPlaylist }
            return previous
        }
        guard !manifest.artifacts.contains(where: { $0.item.id.account == account && $0.retentionIDs.contains(collectionID) })
        else { throw LibraryStoreError.invalidPlaylist }
        try Self.checkDownloadCancellation()
        try saveDownloadCollection(collection)
        return collection
    }

    /// Reads saved playlist occurrences and actual cached listing state without live membership requests.
    public func downloadedPlaylistSnapshots(account: String) throws -> [DownloadedPlaylistSnapshot] {
        let stored = try downloadsSnapshot(account: account)
        let available = Set(stored.offlineTracks.map(\.id))
        return try stored.collections.filter { $0.kind == .playlist }.map { collection in
            try collection.validatePlaylistMetadata(allowLegacy: false)
            guard let ids = collection.playlistOccurrenceIDs else { throw LibraryStoreError.invalidPlaylist }
            let occurrences = zip(ids, collection.tracks).map { DownloadedPlaylistOccurrence(id: $0.0, track: $0.1) }
            return DownloadedPlaylistSnapshot(collection: collection, occurrences: occurrences,
                availableOccurrenceIDs: Set(occurrences.filter { available.contains($0.track.id) }.map(\.id)))
        }
    }

    /// Snapshot collections remain available offline, even if some members failed to download.
    public func downloadCollections(account: String) -> [DownloadCollection] { manifest.collections.filter { $0.account == account } }
    /// Jobs are separate from the retained music library.
    public func downloadJobs(account: String) -> [DownloadJob] { manifest.jobs.filter { $0.track.id.account == account } }
    /// Unique bytes count each physical representation once, regardless of memberships.
    public func retainedBytes(account: String) -> Int64 { downloads(account: account).reduce(0) { $0 + $1.bytes } }

    func commit(_ next: StoreManifest) throws {
        try next.collections.forEach { try $0.validatePlaylistMetadata(allowLegacy: false) }
        try PlaylistMutationDocument.validate(documents: next.playlistMutationDocuments, records: next.remotePlaylistMutations)
        try next.jobs.forEach { try $0.validateCompletion() }
        try next.deviceMusic?.validate()
        try next.favourites.validate(deviceLibraryID: next.deviceMusic?.id)
        do { try manifestWriter(JSONEncoder().encode(next), manifestURL) }
        catch { throw MusicError.storage("The local library could not be saved. Your previous saved state remains available.") }
        manifest = next
    }

    func collectUnretained() throws {
        let removed = manifest.artifacts.filter { $0.retentionIDs.isEmpty && leases[$0.item.artifactID, default: 0] == 0 }
        let localRemoved = manifest.deviceMusic?.originals.filter { !$0.retained && leases[$0.artifactID, default: 0] == 0 } ?? []
        guard !removed.isEmpty || !localRemoved.isEmpty else { return }
        let ids = Set(removed.map { $0.item.artifactID })
        let localIDs = Set(localRemoved.map(\.artifactID))
        var next = manifest; next.artifacts.removeAll { ids.contains($0.item.artifactID) }
        next.deviceMusic?.originals.removeAll { localIDs.contains($0.artifactID) }
        try commit(next)
        for record in removed {
            if let url = try? safeMediaURL(record.filename) { try? FileManager.default.removeItem(at: url) }
        }
        for record in localRemoved {
            if let url = try? safeMediaURL(record.filename) { try? FileManager.default.removeItem(at: url) }
        }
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

    func verifiedURL(_ record: ArtifactRecord) throws -> URL {
        let url = try safeMediaURL(record.filename)
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink != true,
              Int64(values?.fileSize ?? -1) == record.item.bytes,
              try Self.digest(url) == record.sha256 else { throw LibraryStoreError.corruptFile }
        return url
    }

    // Listing unchanged, previously verified files performs only a stat. Playback always verifies
    // the complete hash. Changed files are rehashed once, so transfer refreshes do not reread an
    // ever-growing offline library. A touched but intact file can retain its cached verification.
    func listedURL(_ record: ArtifactRecord) throws -> URL {
        let url = try safeMediaURL(record.filename)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              Int64(values.fileSize ?? -1) == record.item.bytes else { throw LibraryStoreError.corruptFile }
        if let date = values.contentModificationDate {
            if date == record.verifiedModificationDate || date == verifiedModificationDates[record.item.artifactID] { return url }
            _ = try verifiedURL(record)
            verifiedModificationDates[record.item.artifactID] = date
            return url
        }
        return try verifiedURL(record)
    }

    static func digest(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty { hash.update(data: data) }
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
        var mutableURL = url; var values = URLResourceValues(); values.isExcludedFromBackup = true
        try mutableURL.setResourceValues(values)
    }
}
