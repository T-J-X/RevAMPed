#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
@_spi(ProtectedOfflineStore) import PlexKit
import RevAMPedDomain

extension LibraryStore {
    /// Seals only this Store's genuine atomic selected-person publication. Existing
    /// retained media and manifest remain unchanged; the MAC authenticates a grant,
    /// and does not encrypt music, artwork, metadata, playlists or saved queues.
    public func sealProtectedOfflineEnrollment(_ publication: VerifiedPlexOriginalImport,
        enrollment: PlexVerifiedHomeEnrollment) async throws -> UUID {
        try Self.checkDownloadCancellation()
        guard publication.protectedOfflineOwner === self else { throw ProtectedOfflineError.invalidBinding }
        guard activeProtectedOfflineSeal == nil else { throw LibraryStoreError.downloadInProgress }
        let token = UUID(); activeProtectedOfflineSeal = token
        defer {
            if activeProtectedOfflineSeal == token { activeProtectedOfflineSeal = nil }
            if protectedOfflineStagedCandidate?.token == token { protectedOfflineStagedCandidate = nil }
        }
        let completion = publication.protectedOfflineCompletion
        let client = publication.protectedOfflineClient
        try await client.validateVerifiedHomeEnrollment(enrollment)
        try await client.validateVerifiedOriginalDownload(completion)
        let descriptor = try protectedOfflineDescriptor(publication, enrollment: enrollment)
        // Reuse the existing single-reference pin; no second lease authority is added.
        guard let pin = try acquirePlaybackLease(for: publication.item.id), pin.id == publication.item.artifactID else {
            throw ProtectedOfflineError.invalidBinding
        }
        defer { try? releasePlaybackLease(pin.id) }
        var candidate: (url: URL, bytes: Data)?
        var activated: ProtectedOfflineEnvelope?
        do {
            let envelope = try await client.sealProtectedOfflineEnrollment(enrollment: enrollment, download: completion,
                storedArtifact: descriptor) { envelope in
                try await self.persistProtectedOfflineCandidate(envelope, publication: publication, enrollment: enrollment, token: token)
            }
            activated = envelope
            let url = try protectedOfflineGrantURL(envelope.grantID, createDirectory: false)
            candidate = (url, envelope.data)
            // Removal/replacement during presence or the persist callback must never
            // turn an old publication into authorization for a newly chosen artifact.
            _ = try protectedOfflineDescriptor(publication, enrollment: enrollment)
            return envelope.grantID
        } catch {
            if let candidate { removeProtectedOfflineCandidate(candidate.url, matching: candidate.bytes) }
            // Persistence may have succeeded before Client activation failed. Capture
            // only our own token's UUID candidate, never remove an older grant file.
            if let staged = protectedOfflineStagedCandidate, staged.token == token {
                removeProtectedOfflineCandidate(staged.url, matching: staged.bytes)
            }
            if let activated {
                // A post-activation Store retirement cannot become a successful seal.
                // If negative persistence fails, surface that durable failure honestly.
                try await client.revokeProtectedOfflineAccess(activated)
            }
            throw error
        }
    }

    /// Denied/missing/corrupt grants still leave the Client in downloaded-only intent.
    /// No catalog, queue, artwork or metadata is published by this shared operation.
    public func unlockProtectedOfflineAccess(grantID: UUID, client: PlexClient) async throws -> PlexDownloadedOnlySession {
        await client.lockProtectedOfflineAccess()
        let envelope = try protectedOfflineEnvelope(grantID)
        return try await client.unlockProtectedOfflineAccess(envelope)
    }

    /// Keeps the independent tombstone even if an old grant file is restored later.
    /// Durable failure is reported; retained playable bytes and queue are preserved.
    public func revokeProtectedOfflineAccess(grantID: UUID, client: PlexClient) async throws {
        await client.lockProtectedOfflineAccess()
        let envelope = try protectedOfflineEnvelope(grantID)
        try await client.revokeProtectedOfflineAccess(envelope)
    }

    /// Matches the exact issuing Client, current session, Store, person, recording,
    /// part and complete content before the existing once-reference acquisition.
    /// Session retirement/revocation is fenced through the actual pin with no await.
    public func acquireProtectedOfflinePlaybackLease(_ session: PlexDownloadedOnlySession,
        artifactID: UUID, client: PlexClient) async throws -> (id: UUID, url: URL)? {
        try await acquireProtectedOfflinePlaybackLease(session, artifactID: artifactID, client: client, beforeAcquisition: nil)
    }

    /// Fixture-only suspension at the validation→pin gap. Both paths use the same
    /// current session fence and existing lease acquisition below.
    func acquireProtectedOfflinePlaybackLease(_ session: PlexDownloadedOnlySession,
        artifactID: UUID, client: PlexClient, beforeAcquisition: (@Sendable () async throws -> Void)?) async throws -> (id: UUID, url: URL)? {
        try await client.validateDownloadedOnlySession(session)
        try await beforeAcquisition?()
        let storeID = try protectedOfflineIdentity(create: false)
        return try session.withCurrentAccess {
            let descriptor = session.storedArtifact
            guard descriptor.storeID == storeID, descriptor.artifactID == artifactID,
                  let record = manifest.artifacts.first(where: { $0.item.artifactID == artifactID && !$0.retentionIDs.isEmpty }),
                  record.item.quality == .original, record.item.bytes == descriptor.content.bytes,
                  record.sha256 == descriptor.content.sha256, record.sourcePartID == descriptor.partID,
                  Self.protectedOfflineTrack(record.item.track, matches: descriptor.recording),
                  manifest.artifacts.first(where: { $0.item.id == record.item.id && !$0.retentionIDs.isEmpty })?.item.artifactID == artifactID else {
                throw ProtectedOfflineError.invalidBinding
            }
            return try acquirePlaybackLease(for: record.item.id)
        }
    }

    private func protectedOfflineDescriptor(_ publication: VerifiedPlexOriginalImport,
        enrollment: PlexVerifiedHomeEnrollment) throws -> ProtectedOfflineStoredArtifact {
        let completion = publication.protectedOfflineCompletion
        guard publication.protectedOfflineOwner === self, completion.enrollmentID == enrollment.id,
              completion.recording.principal.bootstrapAccountID == enrollment.authorizationAccountID,
              completion.recording.principal.personID == enrollment.profileID,
              publication.item.quality == .original,
              let record = manifest.artifacts.first(where: { $0.item == publication.item && !$0.retentionIDs.isEmpty }),
              manifest.artifacts.first(where: { $0.item.id == publication.item.id && !$0.retentionIDs.isEmpty })?.item == publication.item,
              record.sha256 == completion.content.sha256, record.item.bytes == completion.content.bytes,
              record.sourcePartID == completion.partID,
              record.item.track.parts.first?.id == completion.partID,
              record.item.track.parts.first?.path == record.sourcePath,
              Self.protectedOfflineTrack(record.item.track, matches: completion.recording) else {
            throw ProtectedOfflineError.invalidBinding
        }
        _ = try verifiedURL(record)
        return try ProtectedOfflineStoredArtifact(storeID: protectedOfflineIdentity(create: true),
            artifactID: record.item.artifactID, recording: completion.recording,
            partID: completion.partID, content: completion.content)
    }

    private func persistProtectedOfflineCandidate(_ envelope: ProtectedOfflineEnvelope,
        publication: VerifiedPlexOriginalImport, enrollment: PlexVerifiedHomeEnrollment, token: UUID) throws {
        try Self.checkDownloadCancellation()
        guard activeProtectedOfflineSeal == token,
              try protectedOfflineDescriptor(publication, enrollment: enrollment) == envelope.storedArtifact else {
            throw ProtectedOfflineError.invalidBinding
        }
        let url = try protectedOfflineGrantURL(envelope.grantID, createDirectory: true)
        var existing = stat()
        guard lstat(url.path, &existing) != 0, errno == ENOENT else { throw ProtectedOfflineError.concurrentChange }
        protectedOfflineStagedCandidate = (token, url, envelope.data)
        try protectedOfflineWriter(envelope.data, url)
        guard try Self.readProtectedOfflineFile(url, maximumBytes: 65_536) == envelope.data else {
            throw ProtectedOfflineError.invalidEnvelope
        }
    }

    private static func protectedOfflineTrack(_ track: Track, matches recording: PlexListeningRecording) -> Bool {
        track.id.account == recording.principal.personID && track.id.server == recording.serverMachineID
            && track.id.library == recording.libraryID && track.id.key == recording.recordingKey
    }

    private func protectedOfflineEnvelope(_ id: UUID) throws -> ProtectedOfflineEnvelope {
        let storeID = try protectedOfflineIdentity(create: false)
        let url = try protectedOfflineGrantURL(id, createDirectory: false)
        let envelope = try ProtectedOfflineEnvelope(untrustedData: Self.readProtectedOfflineFile(url, maximumBytes: 65_536))
        guard envelope.grantID == id, envelope.storedArtifact.storeID == storeID else { throw ProtectedOfflineError.invalidBinding }
        return envelope
    }

    private func protectedOfflineIdentity(create: Bool) throws -> UUID {
        try requireCurrentManifest()
        let directory = try protectedOfflineDirectory(create: create)
        let url = directory.appendingPathComponent("store-v1.id")
        var info = stat()
        let result = lstat(url.path, &info)
        if result == 0 {
            let bytes = try Self.readProtectedOfflineFile(url, maximumBytes: 64)
            guard let id = UUID(uuidString: String(decoding: bytes, as: UTF8.self)), bytes == Data(id.uuidString.utf8),
                  protectedOfflineStoreID == nil || protectedOfflineStoreID == id else { throw ProtectedOfflineError.invalidBinding }
            protectedOfflineStoreID = id; return id
        }
        guard errno == ENOENT, create, protectedOfflineStoreID == nil else { throw ProtectedOfflineError.invalidBinding }
        let id = UUID(); let bytes = Data(id.uuidString.utf8)
        try protectedOfflineWriter(bytes, url)
        guard try Self.readProtectedOfflineFile(url, maximumBytes: 64) == bytes else { throw ProtectedOfflineError.invalidBinding }
        protectedOfflineStoreID = id; return id
    }

    private func protectedOfflineDirectory(create: Bool) throws -> URL {
        var parent = stat()
        guard lstat(root.path, &parent) == 0, (parent.st_mode & S_IFMT) == S_IFDIR else { throw ProtectedOfflineError.invalidBinding }
        let directory = root.appendingPathComponent("ProtectedOffline", isDirectory: true)
        var info = stat()
        if lstat(directory.path, &info) != 0 {
            guard errno == ENOENT, create else { throw ProtectedOfflineError.invalidBinding }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try Self.excludeFromBackup(directory)
        }
        guard lstat(directory.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { throw ProtectedOfflineError.invalidBinding }
        return directory
    }
    private func protectedOfflineGrantURL(_ id: UUID, createDirectory: Bool) throws -> URL {
        try protectedOfflineDirectory(create: createDirectory).appendingPathComponent(id.uuidString + ".json")
    }
    static func readProtectedOfflineFile(_ url: URL, maximumBytes: Int) throws -> Data {
        guard maximumBytes > 0, maximumBytes < Int.max else { throw ProtectedOfflineError.invalidEnvelope }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw ProtectedOfflineError.invalidEnvelope }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true); defer { try? file.close() }
        var before = stat()
        guard fstat(descriptor, &before) == 0, (before.st_mode & S_IFMT) == S_IFREG,
              before.st_nlink == 1, before.st_size > 0, before.st_size <= maximumBytes else { throw ProtectedOfflineError.invalidEnvelope }
        let bytes = try file.read(upToCount: maximumBytes + 1) ?? Data()
        var after = stat()
        guard fstat(descriptor, &after) == 0, ManagedOriginal.sameFile(before, after),
              bytes.count == before.st_size else { throw ProtectedOfflineError.invalidEnvelope }
        return bytes
    }
    private func removeProtectedOfflineCandidate(_ url: URL, matching bytes: Data) {
        // App-owned UUID paths only. Preserve replacements observed before removal;
        // there is no POSIX atomic unlink-if-inode promise against hostile renames.
        guard UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
              (try? Self.readProtectedOfflineFile(url, maximumBytes: 65_536)) == bytes else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: - Aggregate protected library

/// Same-process lifetime only. Mutable slots are accessed under the one
/// synchronous lock. Never enter the Client or vault while holding this lock.
final class ProtectedLibraryRegistry: @unchecked Sendable {
    let owner = UUID()
    private let lock = NSLock()
    private struct State {
        var epoch = UUID()
        var presentation: UUID?
        var session: UUID?
        var revision: UInt64?
    }
    private var entries: [ProtectedOfflineLibraryLocator: State] = [:]
    private struct Item: Equatable {
        let value: OfflineTrack
        let part: String
        let path: String
        let size: Int64?
        let file: String
        let digest: String
        let retained: Set<String>
    }
    private struct Collection: Equatable {
        let id: String
        let title: String
        let date: Date
        let kind: DownloadCollection.Kind
        let tracks: [Track]
        let origin: DownloadPlaylistOrigin?
        let occurrences: [UUID]?
    }

    func begin(_ source: ProtectedOfflineLibraryLocator) -> UUID {
        lock.withLock {
            if let state = entries[source] { return state.epoch }
            let initial = State()
            entries[source] = initial
            return initial.epoch
        }
    }

    /// Fresh presence is the only path that can replace the current owner.
    /// Rotate before suspension so a slower earlier unlock cannot publish last.
    func beginUnlock(_ source: ProtectedOfflineLibraryLocator) -> UUID {
        lock.withLock {
            let next = State()
            entries[source] = next
            return next.epoch
        }
    }

    func retireAll() {
        lock.withLock { entries.removeAll() }
    }

    func checkOwner(_ session: PlexDownloadedOnlyLibrarySession, epoch: UUID) throws {
        try lock.withLock {
            guard let state = entries[session.source], state.epoch == epoch,
                  state.session == session.id else { throw ProtectedOfflineError.sessionRetired }
        }
    }

    func verify(_ source: ProtectedOfflineLibraryLocator, epoch: UUID) throws {
        try lock.withLock {
            guard entries[source]?.epoch == epoch else { throw ProtectedOfflineError.sessionRetired }
        }
    }

    /// Only registered scopes need comparison. Transfer counters, device imports,
    /// unrelated people and other libraries' catalogue changes leave tokens intact.
    func changes(from old: StoreManifest, to next: StoreManifest) -> [ProtectedOfflineLibraryLocator] {
        let registered = lock.withLock { Array(entries.keys) }
        return registered.filter { source in
            let account = source.principal.personID
            func belongs(_ track: Track) -> Bool {
                track.id.account == account && track.id.server == source.serverMachineID && track.id.library == source.libraryID
            }
            func items(_ state: StoreManifest) -> [Item] {
                state.artifacts.compactMap { record in
                    guard belongs(record.item.track), !record.retentionIDs.isEmpty else { return nil }
                    return Item(value: record.item, part: record.sourcePartID, path: record.sourcePath, size: record.sourceSize,
                                file: record.filename, digest: record.sha256, retained: record.retentionIDs)
                }
            }
            func collections(_ state: StoreManifest) -> [Collection] {
                state.collections.compactMap { item in
                    guard item.account == account, item.tracks.contains(where: belongs) else { return nil }
                    return Collection(id: item.id, title: item.title, date: item.savedAt, kind: item.kind,
                                      tracks: item.tracks, origin: item.playlistOrigin, occurrences: item.playlistOccurrenceIDs)
                }
            }
            func lists(_ state: StoreManifest) -> [LocalPlaylist] {
                state.playlists.filter { list in
                    list.account == account && list.entries.contains { belongs($0.track) }
                }
            }
            let queue = LibraryStore.scopeKey([account])
            let catalog = LibraryStore.scopeKey([account, source.serverMachineID, source.libraryID])
            return old.queues[queue] != next.queues[queue] ||
                old.catalogs[catalog]?.tracks != next.catalogs[catalog]?.tracks ||
                items(old) != items(next) || collections(old) != collections(next) || lists(old) != lists(next)
        }
    }

    func commit(_ affected: [ProtectedOfflineLibraryLocator], _ assign: () -> Void) {
        guard !affected.isEmpty else { assign(); return }
        lock.withLock {
            // A content change invalidates the view and pins, but allows the
            // current session alone to re-verify a narrower view.
            for source in affected { entries[source] = State(session: entries[source]?.session) }
            assign()
        }
    }

    func publish(_ session: PlexDownloadedOnlyLibrarySession, epoch: UUID, snapshot: ProtectedOfflineLibrarySnapshot,
                 revision: UInt64, newUnlock: Bool = false) throws -> ProtectedOfflineLibraryProjection {
        try lock.withLock {
            guard !Task.isCancelled, owner == session.issuingStoreOwnerID, session.source == snapshot.source,
                  let state = entries[session.source], state.epoch == epoch,
                  newUnlock ? state.session == nil : state.session == session.id,
                  let expiry = snapshot.members.map(\.expiresAtMillis).min() else {
                throw ProtectedOfflineError.sessionRetired
            }
            let id = UUID()
            entries[session.source] = State(epoch: epoch, presentation: id, session: session.id, revision: revision)
            return ProtectedOfflineLibraryProjection(id: id, registry: self, session: session, revision: revision,
                validUntil: Date(timeIntervalSince1970: Double(expiry) / 1_000))
        }
    }

    func withProjection<Result>(_ projection: ProtectedOfflineLibraryProjection,
                                _ operation: () throws -> Result) throws -> Result {
        try lock.withLock {
            guard !Task.isCancelled, projection.registry === self,
                  let state = entries[projection.source], state.presentation == projection.id,
                  state.session == projection.session.id, state.revision == projection.revision else {
                throw ProtectedOfflineError.sessionRetired
            }
            return try operation()
        }
    }

    func withPin<Result>(_ session: PlexDownloadedOnlyLibrarySession, epoch: UUID,
                         _ operation: () throws -> Result) throws -> Result {
        try lock.withLock {
            guard !Task.isCancelled, owner == session.issuingStoreOwnerID,
                  let state = entries[session.source], state.epoch == epoch,
                  state.presentation != nil, state.session == session.id else {
                throw ProtectedOfflineError.sessionRetired
            }
            return try operation()
        }
    }
}

public struct ProtectedOfflineLibraryProjection: Identifiable, Sendable, CustomStringConvertible, CustomReflectable {
    public let id: UUID
    public let validUntil: Date
    public var source: ProtectedOfflineLibraryLocator { session.source }
    fileprivate let registry: ProtectedLibraryRegistry
    fileprivate let session: PlexDownloadedOnlyLibrarySession
    fileprivate let revision: UInt64
    fileprivate init(id: UUID, registry: ProtectedLibraryRegistry, session: PlexDownloadedOnlyLibrarySession,
                     revision: UInt64, validUntil: Date) {
        self.id = id
        self.registry = registry
        self.session = session
        self.revision = revision
        self.validUntil = validUntil
    }

    /// The returned metadata is passive. Reenter this fence immediately before
    /// publishing. The body cannot await, play files, reenter a fence or escape.
    public func withCurrentAccess<Result>(_ operation: (ProtectedOfflineLibrarySnapshot) throws -> Result) throws -> Result {
        try session.withCurrentStoreSnapshot(revision: revision) { snapshot, _ in
            try registry.withProjection(self) { try operation(snapshot) }
        }
    }

    public var description: String { "ProtectedOfflineLibraryProjection(process-local, redacted)" }
    public var customMirror: Mirror { Mirror(self, children: ["state": description]) }
}

public struct ProtectedOfflineLibraryUnlock: Sendable, CustomStringConvertible, CustomReflectable {
    public let session: PlexDownloadedOnlyLibrarySession
    public let projection: ProtectedOfflineLibraryProjection
    fileprivate init(session: PlexDownloadedOnlyLibrarySession, projection: ProtectedOfflineLibraryProjection) {
        self.session = session
        self.projection = projection
    }
    public var description: String { "ProtectedOfflineLibraryUnlock(process-local, redacted)" }
    public var customMirror: Mirror { Mirror(self, children: ["state": description]) }
}

private extension ProtectedOfflineLibraryLocator {
    func owns(_ id: MediaID) -> Bool {
        id.account == principal.personID && id.server == serverMachineID && id.library == libraryID
    }
}

private extension LibraryStore {
    struct ProtectedFiles {
        let grants: [UUID: ProtectedOfflineEnvelope]
        let projection: Data?
        let artwork: [ProtectedOfflineArtworkReference]
    }

    static func protectedDigest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func projectionURL(_ id: UUID) throws -> URL {
        try protectedOfflineDirectory(create: false).appendingPathComponent(id.uuidString + ".listing")
    }

    func protectedArtworkURL(_ id: UUID) throws -> URL {
        try protectedOfflineDirectory(create: false).appendingPathComponent(id.uuidString + ".art")
    }

    func readProtectedArt(_ reference: ProtectedOfflineArtworkReference) throws -> Data {
        let bytes = try Self.readProtectedOfflineFile(protectedArtworkURL(reference.id), maximumBytes: 4_194_304)
        guard bytes.count == reference.bytes, Self.protectedDigest(bytes) == reference.sha256 else {
            throw ProtectedOfflineError.invalidEnvelope
        }
        return bytes
    }

    func listingFiles(_ inventory: ProtectedOfflineLibraryInventory, source: ProtectedOfflineLibraryLocator,
                      includesOldArt: Bool) throws -> ProtectedFiles {
        var grants: [UUID: ProtectedOfflineEnvelope] = [:]
        guard inventory.grantIDs.count <= 1_024, inventory.artworkIDs.count <= 64 else {
            throw ProtectedOfflineError.capacity
        }
        for id in inventory.grantIDs {
            try Task.checkCancellation()
            if let grant = try? protectedOfflineEnvelope(id),
               grant.storedArtifact.recording.principal == source.principal,
               grant.storedArtifact.recording.serverMachineID == source.serverMachineID,
               grant.storedArtifact.recording.libraryID == source.libraryID {
                grants[id] = grant
            }
        }
        let projection = try inventory.projectionID.flatMap { id -> Data? in
            let url = try projectionURL(id)
            guard let data = try? Self.readProtectedOfflineFile(url, maximumBytes: 1_048_576),
                  Self.protectedDigest(data) == inventory.projectionDigest else { return nil }
            return data
        }
        // These are only candidates. The vault accepts references present in
        // the exact authenticated prior frame and still owned by its source.
        var refs = [ProtectedOfflineArtworkReference]()
        if includesOldArt, let projection {
            struct Listing: Decodable {
                struct Claims: Decodable {
                    struct Snapshot: Decodable { let artwork: [ProtectedOfflineArtworkReference] }
                    let snapshot: Snapshot
                }
                let claims: Claims
            }
            let prior = try? JSONDecoder().decode(Listing.self, from: projection)
            if let entries = prior?.claims.snapshot.artwork, entries.count <= 64 {
                for ref in entries where ref.target.source == source && inventory.artworkIDs.contains(ref.id) {
                    if (try? readProtectedArt(ref)) != nil { refs.append(ref) }
                }
            }
        }
        return .init(grants: grants, projection: projection, artwork: refs)
    }

    func protectedCapture(_ source: ProtectedOfflineLibraryLocator, files: ProtectedFiles,
                          delivered: ProtectedOfflineStoredArtifact) throws -> ProtectedOfflineLibraryCapture {
        var items = [ProtectedOfflineLibraryCapturedItem]()
        var issues = [ProtectedOfflineLibraryIssue]()
        var selected = [MediaID: ArtifactRecord]()
        var seen = Set<MediaID>()
        let eligible = Set(files.grants.values.map { $0.storedArtifact.artifactID }).union([delivered.artifactID])
        for record in manifest.artifacts where !record.retentionIDs.isEmpty && source.owns(record.item.id) {
            let track = record.item.track
            guard seen.insert(track.id).inserted, eligible.contains(record.item.artifactID) else { continue }
            try Task.checkCancellation()
            guard record.item.quality == .original, let part = track.parts.first,
                  part.id == record.sourcePartID, part.path == record.sourcePath,
                  part.size.map({ $0 == record.item.bytes }) ?? true,
                  record.sourceSize.map({ $0 == record.item.bytes }) ?? true,
                  (try? Self.validateMetadata(track)) != nil, (try? verifiedURL(record)) != nil else {
                issues.append(try .init(kind: .corrupt))
                continue
            }
            let recording = try PlexListeningRecording(principal: source.principal, serverMachineID: track.id.server,
                                                        libraryID: track.id.library, recordingKey: track.id.key)
            let artifact = try ProtectedOfflineStoredArtifact(storeID: source.storeID, artifactID: record.item.artifactID,
                recording: recording, partID: record.sourcePartID,
                content: VerifiedOriginalContentID(sha256: record.sha256, bytes: record.item.bytes))
            func scoped(_ id: MediaID?) -> MediaID? {
                guard let id, source.owns(id),
                      (try? PlexListeningRecording(principal: source.principal, serverMachineID: id.server,
                          libraryID: id.library, recordingKey: id.key)) != nil else { return nil }
                return id
            }
            let duration = track.duration.flatMap { $0.isFinite && (0...604_800).contains($0) ? $0 : nil }
            let disc = track.discNumber.flatMap { (1...65_535).contains($0) ? $0 : nil }
            let index = track.trackNumber.flatMap { (1...65_535).contains($0) ? $0 : nil }
            let year = track.year.flatMap { (0...9_999).contains($0) ? $0 : nil }
            if duration != track.duration || disc != track.discNumber || index != track.trackNumber ||
                year != track.year || scoped(track.albumID) != track.albumID || scoped(track.artistID) != track.artistID {
                issues.append(try .init(kind: .invalidMetadata))
            }
            let presentation = try ProtectedOfflinePresentation(title: track.title, artist: track.artist, album: track.album,
                albumID: scoped(track.albumID), artistID: scoped(track.artistID), durationSeconds: duration,
                discNumber: disc, trackNumber: index, year: year, genres: track.genres)
            let quality = try ProtectedOfflineQualityFacts(sourceReported: part.quality, storedInspected: record.item.storedAudioQuality)
            items.append(.init(artifact: artifact, selectedPartPathSHA256: Self.protectedDigest(Data(record.sourcePath.utf8)),
                               presentation: presentation, quality: quality))
            selected[track.id] = record
        }
        guard items.count <= 1_024 else { throw ProtectedOfflineError.capacity }
        let selectedItems = selected
        func row(_ track: Track, id: UUID, index: Int, intent: QueueEntryPlaybackPolicy) throws -> ProtectedOfflineLibraryOccurrence {
            guard source.owns(track.id) else {
                return try .init(id: id, ordinal: index, capturedSourceIntent: intent, availability: .foreignSource)
            }
            guard let item = selectedItems[track.id], let part = track.parts.first,
                  part.id.utf8.elementsEqual(item.sourcePartID.utf8),
                  part.path.utf8.elementsEqual(item.sourcePath.utf8) else {
                return try .init(id: id, ordinal: index, capturedSourceIntent: intent, availability: .unsealed)
            }
            // A new edition can reuse the same part, path and byte count.
            // Keep legacy rows eligible when either side lacks a version.
            guard track.matchesRetainedOriginal(item.item.track, bytes: item.item.bytes) else {
                return try .init(id: id, ordinal: index, capturedSourceIntent: intent, availability: .ambiguousRepresentation)
            }
            return try .init(id: id, ordinal: index, selectedArtifactID: item.item.artifactID,
                             capturedSourceIntent: intent, availability: .ready)
        }
        let account = source.principal.personID
        let queue = queue(account: account)
        guard queue.entries.count <= 4_096 else { throw ProtectedOfflineError.capacity }
        let entries = try queue.entries.enumerated().map { index, entry in
            try row(entry.track, id: entry.id, index: index, intent: entry.playbackPolicy)
        }
        let queueView = try ProtectedOfflineLibraryQueue(occurrences: entries, capturedCurrentOccurrenceID: queue.currentID,
                                                         capturedPositionSeconds: queue.position)
        var collections = [ProtectedOfflineLibraryCollection]()
        var remaining = 4_096 - entries.count
        for item in manifest.collections where item.account == account && item.tracks.contains(where: { source.owns($0.id) }) {
            // Never invent stable occurrences for legacy lists. A bare account
            // or local UUID cannot authenticate an unscoped saved playlist.
            guard item.kind == .playlist, let ids = item.playlistOccurrenceIDs, ids.count == item.tracks.count,
                  item.tracks.allSatisfy({ source.owns($0.id) }) else {
                issues.append(try .init(kind: .unsealed))
                continue
            }
            let origin: ProtectedOfflineLibraryCollectionOrigin
            switch item.playlistOrigin {
            case .plex(let id) where source.owns(id):
                origin = .plex(id)
            case .localPlaylist(let issued, let id) where issued == account:
                guard let actual = manifest.playlists.first(where: { $0.id == id && $0.account == account }),
                      actual.entries.map(\.track.id) == item.tracks.map(\.id) else {
                    issues.append(try .init(kind: .unsealed))
                    continue
                }
                origin = .localPlaylist(source: source, id: id)
            default:
                issues.append(try .init(kind: .unsealed))
                continue
            }
            let milliseconds = item.savedAt.timeIntervalSince1970 * 1_000
            guard collections.count < 256, item.tracks.count <= remaining, milliseconds.isFinite,
                  milliseconds >= 0, milliseconds < Double(Int64.max) else { throw ProtectedOfflineError.capacity }
            let rows = try item.tracks.enumerated().map { index, track in
                try row(track, id: ids[index], index: index, intent: .downloadedOnly)
            }
            remaining -= rows.count
            collections.append(try .init(id: item.id, kind: .playlist, savedAtMillis: Int64(milliseconds),
                title: item.title, origin: origin, occurrences: rows))
        }
        return .init(source: source, storeOwnerID: protectedLibraryRegistry.owner, items: items, collections: collections,
                     queue: queueView, artwork: files.artwork, issues: issues)
    }

    func retainedRecord(_ member: ProtectedOfflineLibraryMember, source: ProtectedOfflineLibraryLocator) throws -> ArtifactRecord {
        let descriptor = member.storedArtifact
        guard descriptor.storeID == source.storeID, descriptor.recording.principal == source.principal,
              let selected = manifest.artifacts.first(where: { !$0.retentionIDs.isEmpty &&
                  Self.protectedOfflineTrack($0.item.track, matches: descriptor.recording) }),
              selected.item.artifactID == descriptor.artifactID, selected.item.quality == .original,
              selected.item.bytes == descriptor.content.bytes, selected.sha256 == descriptor.content.sha256,
              selected.sourceSize.map({ $0 == descriptor.content.bytes }) ?? true,
              selected.item.track.parts.first?.size.map({ $0 == descriptor.content.bytes }) ?? true,
              selected.sourcePartID == descriptor.partID, selected.item.track.parts.first?.id == descriptor.partID,
              selected.item.track.parts.first?.path == selected.sourcePath,
              Self.protectedDigest(Data(selected.sourcePath.utf8)) == member.selectedPartPathSHA256 else {
            throw ProtectedOfflineError.invalidBinding
        }
        return selected
    }

    /// Hash potentially large originals before taking any Client/vault lock.
    /// The final pin repeats real file verification inside its lifetime fence.
    func verifyLibraryFiles(_ snapshot: ProtectedOfflineLibrarySnapshot) throws -> (members: Set<UUID>, artwork: Set<UUID>) {
        guard try protectedOfflineIdentity(create: false) == snapshot.source.storeID else {
            throw ProtectedOfflineError.invalidBinding
        }
        var members = Set<UUID>(), art = Set<UUID>()
        for member in snapshot.members {
            try Task.checkCancellation()
            guard let envelope = try? protectedOfflineEnvelope(member.grantID),
                  Self.protectedDigest(envelope.data) == member.grantFrameSHA256,
                  let record = try? retainedRecord(member, source: snapshot.source),
                  (try? verifiedURL(record)) != nil else { continue }
            members.insert(record.item.artifactID)
        }
        for reference in snapshot.artwork {
            try Task.checkCancellation()
            if (try? readProtectedArt(reference)) != nil { art.insert(reference.id) }
        }
        return (members, art)
    }
}

extension LibraryStore {
    /// Uses the same held-directory, no-replacement publication as the lyric
    /// store. The names are minted here, never derived from server paths.
    static func writeNewProtectedFile(_ bytes: Data, _ url: URL) throws {
        let folder = url.deletingLastPathComponent()
        guard folder.lastPathComponent == "ProtectedOffline" else { throw ProtectedOfflineError.invalidBinding }
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ProtectedOfflineError.invalidBinding }
        defer { close(fd) }
        try LyricsStore.writeAtomically(bytes, fd, url.lastPathComponent, false)
    }

    /// Seals an authenticated listing from an actual selected-person delivery.
    /// This authenticates local metadata. It does not encrypt the retained files.
    /// Ownership of the admitted publication is returned to its Client on all exits.
    public func sealProtectedOfflineLibraryEnrollment(
        _ publication: VerifiedPlexOriginalImport, enrollment: PlexVerifiedHomeEnrollment,
        artwork: [ProtectedOfflineArtworkCandidate] = []
    ) async throws -> (grantID: UUID, locator: ProtectedOfflineLibraryLocator) {
        guard publication.protectedOfflineOwner === self else { throw ProtectedOfflineError.invalidBinding }
        guard activeProtectedOfflineSeal == nil else { throw LibraryStoreError.downloadInProgress }
        let token = UUID()
        activeProtectedOfflineSeal = token
        defer { if activeProtectedOfflineSeal == token { activeProtectedOfflineSeal = nil } }
        do {
            let result = try await sealProtectedLibrary(publication, token: token, enrollment: enrollment, artwork: artwork)
            try await releaseProtectedOriginalImport(publication)
            return result
        } catch {
            _ = try? await releaseProtectedOriginalImport(publication)
            throw error
        }
    }
}

private extension LibraryStore {
    struct StagedFile {
        enum Kind { case grant, projection, artwork(UUID) }
        let kind: Kind
        let url: URL
        let bytes: Data

        func mayRemove(_ recovery: ProtectedOfflineLibraryReconciliation) -> Bool {
            switch kind {
            case .grant: return recovery.mayRemoveGrant
            case .projection: return recovery.mayRemoveProjection
            case .artwork(let id): return recovery.removableArtworkIDs.contains(id)
            }
        }

        func stillMatches() -> Bool {
            (try? LibraryStore.readProtectedOfflineFile(url, maximumBytes: bytes.count)) == bytes
        }
    }

    func stagedFiles(_ operation: ProtectedOfflineLibrarySealOperation) throws -> [StagedFile] {
        guard operation.envelope.data.count <= 65_536, operation.projectionData.count <= 1_048_576,
              operation.newArtwork.count <= 64 else { throw ProtectedOfflineError.capacity }
        var files = [
            StagedFile(kind: .grant, url: try protectedOfflineGrantURL(operation.envelope.grantID, createDirectory: false),
                       bytes: operation.envelope.data),
            StagedFile(kind: .projection, url: try projectionURL(operation.projectionID), bytes: operation.projectionData)
        ]
        var remaining = 16_777_216
        for new in operation.newArtwork {
            guard new.data.count <= remaining, new.data.count <= 4_194_304, new.data.count == new.reference.bytes,
                  Self.protectedDigest(new.data) == new.reference.sha256 else { throw ProtectedOfflineError.capacity }
            remaining -= new.data.count
            files.append(.init(kind: .artwork(new.reference.id), url: try protectedArtworkURL(new.reference.id), bytes: new.data))
        }
        guard Set(files.map(\.url)).count == files.count else { throw ProtectedOfflineError.invalidBinding }
        for file in files {
            var status = stat()
            guard lstat(file.url.path, &status) != 0, errno == ENOENT else { throw ProtectedOfflineError.concurrentChange }
        }
        return files
    }

    func sealProtectedLibrary(_ publication: VerifiedPlexOriginalImport, token: UUID,
                              enrollment: PlexVerifiedHomeEnrollment, artwork: [ProtectedOfflineArtworkCandidate])
    async throws -> (grantID: UUID, locator: ProtectedOfflineLibraryLocator) {
        try Task.checkCancellation()
        let client = publication.protectedOfflineClient
        let completion = publication.protectedOfflineCompletion
        let descriptor = try protectedOfflineDescriptor(publication, enrollment: enrollment)
        let source = try ProtectedOfflineLibraryLocator(principal: descriptor.recording.principal,
            storeID: descriptor.storeID, serverMachineID: descriptor.recording.serverMachineID,
            libraryID: descriptor.recording.libraryID)
        let epoch = protectedLibraryRegistry.begin(source)
        guard let pin = try acquirePlaybackLease(for: publication.item.id) else { throw ProtectedOfflineError.invalidBinding }
        defer { try? releasePlaybackLease(pin.id) }
        guard pin.id == descriptor.artifactID else { throw ProtectedOfflineError.invalidBinding }

        func verifyPublication() throws {
            try Task.checkCancellation()
            try protectedLibraryRegistry.verify(source, epoch: epoch)
            guard activeProtectedOfflineSeal == token,
                  try protectedOfflineDescriptor(publication, enrollment: enrollment) == descriptor else {
                throw ProtectedOfflineError.invalidBinding
            }
        }
        let inventory = try await client.protectedLibraryInventory(source, download: completion)
        try verifyPublication()
        let files = try listingFiles(inventory, source: source, includesOldArt: true)
        let capture = try protectedCapture(source, files: files, delivered: descriptor)
        let proposal = try await client.prepareProtectedLibrary(enrollment: enrollment, download: completion,
            artifact: descriptor, capture: capture, inventory: inventory,
            grants: files.grants, prior: files.projection, artwork: artwork)
        var attempted = [StagedFile]()
        do {
            try verifyPublication()
            guard proposal.storeOwnerID == protectedLibraryRegistry.owner, proposal.source == source,
                  proposal.envelope.storedArtifact == descriptor else { throw ProtectedOfflineError.invalidBinding }
            for file in try stagedFiles(proposal) {
                try Task.checkCancellation()
                // The writer may commit and then throw. Own the receipt first.
                attempted.append(file)
                try protectedOfflineWriter(file.bytes, file.url)
                guard file.stillMatches() else { throw ProtectedOfflineError.invalidEnvelope }
            }
            try await client.activateProtectedLibrary(proposal, download: completion)
            try verifyPublication()
            guard attempted.allSatisfy({ $0.stillMatches() }) else { throw ProtectedOfflineError.invalidEnvelope }
            return try completion.withCurrentEnrollment {
                try Task.checkCancellation()
                try protectedLibraryRegistry.verify(source, epoch: epoch)
                return (proposal.envelope.grantID, source)
            }
        } catch {
            let failure = Self.sanitizedPrimary(error)
            let previous = inventory.projectionID.flatMap { id -> Data? in
                try? Self.readProtectedOfflineFile(projectionURL(id), maximumBytes: 1_048_576)
            }
            let recovery = try? await client.reconcileProtectedLibrary(proposal, prior: previous)
            let cleanup = cleanOwnedCandidates(attempted, recovery: recovery)
            throw ProtectedOfflineError.librarySealFailed(.init(
                primary: recovery?.disposition == .foreignHeadPreserved ? .concurrentChange : failure,
                disposition: recovery?.disposition ?? .unresolved,
                compensationFailed: recovery?.compensationFailed ?? true, cleanup: cleanup))
        }
    }

    static func sanitizedPrimary(_ error: any Error) -> ProtectedOfflineLibrarySealPrimary {
        if Self.isDownloadCancellation(error) { return .cancelled }
        switch error as? ProtectedOfflineError {
        case .capacity: return .capacity
        case .concurrentChange, .sessionRetired: return .concurrentChange
        case .invalidBinding: return .invalidBinding
        case .presenceUnavailable, .expired, .revoked, .clockRollback: return .authentication
        case .unavailable, .downloadedOnly: return .unavailable
        default: return .storage
        }
    }

    func cleanOwnedCandidates(_ attempted: [StagedFile], recovery: ProtectedOfflineLibraryReconciliation?)
    -> ProtectedOfflineLibraryCleanupDisposition {
        guard let recovery, recovery.disposition != .unresolved,
              (try? protectedOfflineDirectory(create: false)) != nil else { return .preserved }
        var removed = 0
        for file in attempted where file.mayRemove(recovery) {
            var status = stat()
            if lstat(file.url.path, &status) != 0, errno == ENOENT { removed += 1; continue }
            guard file.stillMatches(), UUID(uuidString: file.url.deletingPathExtension().lastPathComponent) != nil else { continue }
            do { try FileManager.default.removeItem(at: file.url); removed += 1 } catch { continue }
        }
        if removed == attempted.count { return .removed }
        return removed == 0 ? .preserved : .partial
    }
}

extension LibraryStore {
    /// Enter sticky downloaded-only mode before looking at even the Store ID.
    /// Until both the Store and the issuer have verified the same view there is
    /// no public session, and failed attempts do not restore HTTP access.
    public func unlockProtectedOfflineLibraryAccess(
        locator: ProtectedOfflineLibraryLocator, client: PlexClient
    ) async throws -> ProtectedOfflineLibraryUnlock {
        let intent = try await client.beginProtectedLibraryUnlock(locator)
        do {
            try Task.checkCancellation()
            try requireCurrentManifest()
            guard try protectedOfflineIdentity(create: false) == locator.storeID else {
                throw ProtectedOfflineError.invalidBinding
            }
            let registry = protectedLibraryRegistry
            let epoch = registry.beginUnlock(locator)
            let files = try listingFiles(intent.inventory, source: locator, includesOldArt: false)
            guard let bytes = files.projection else { throw ProtectedOfflineError.unsealedListing }
            let candidate = try await client.prepareProtectedLibraryUnlock(locator, epoch: intent.epoch,
                storeOwnerID: registry.owner, projection: bytes, grants: files.grants)
            try registry.verify(locator, epoch: epoch)
            guard candidate.storeOwnerID == registry.owner, candidate.snapshot.source == locator,
                  intent.inventory.projectionID == candidate.snapshot.projectionID,
                  try Self.readProtectedOfflineFile(projectionURL(candidate.snapshot.projectionID),
                                                     maximumBytes: 1_048_576) == bytes else {
                throw ProtectedOfflineError.invalidBinding
            }
            let checked = try verifyLibraryFiles(candidate.snapshot)
            let result = try await client.publishProtectedLibrary(candidate, memberIDs: checked.members,
                                                                  artworkIDs: checked.artwork) { session, snapshot, revision in
                let view = try registry.publish(session, epoch: epoch, snapshot: snapshot, revision: revision,
                                                newUnlock: true)
                return ProtectedOfflineLibraryUnlock(session: session, projection: view)
            }
            try result.projection.withCurrentAccess { _ in }
            return result
        } catch {
            await client.abandonProtectedLibraryUnlock(intent.epoch)
            throw error
        }
    }

    /// Verify the original capture against today's retained files. A refresh can
    /// narrow a session, never restore members, re-sign changes or extend expiry.
    public func refreshProtectedOfflineLibraryProjection(
        _ session: PlexDownloadedOnlyLibrarySession, client: PlexClient
    ) async throws -> ProtectedOfflineLibraryProjection {
        let registry = protectedLibraryRegistry
        guard session.issuingStoreOwnerID == registry.owner else { throw ProtectedOfflineError.invalidBinding }
        try requireCurrentManifest()
        let epoch = registry.begin(session.source)
        try registry.checkOwner(session, epoch: epoch)
        try await client.validateDownloadedOnlyLibrarySession(session)
        try registry.checkOwner(session, epoch: epoch)
        let (snapshot, revision) = try session.withCurrentStoreSnapshot { ($0, $1) }
        guard (try? protectedOfflineIdentity(create: false)) == session.source.storeID,
              let listing = try? Self.readProtectedOfflineFile(projectionURL(session.projectionID), maximumBytes: 1_048_576),
              session.validatesListing(listing) else {
            // Even a byte-for-byte repair requires a new explicit unlock.
            _ = try? session.withVerifiedStoreAccess(memberIDs: [], artworkIDs: []) { _, _ in }
            throw ProtectedOfflineError.unsealedListing
        }
        let checked = try verifyLibraryFiles(snapshot)
        return try session.withVerifiedStoreAccess(memberIDs: checked.members, artworkIDs: checked.artwork,
                                                    expectedRevision: revision) { visible, version in
            try registry.publish(session, epoch: epoch, snapshot: visible, revision: version)
        }
    }

    public func acquireProtectedOfflinePlaybackLease(
        _ session: PlexDownloadedOnlyLibrarySession, artifactID: UUID, client: PlexClient
    ) async throws -> (id: UUID, url: URL)? {
        try await acquireProtectedOfflinePlaybackLease(session, artifactID: artifactID, client: client,
                                                        beforeAcquisition: nil)
    }

    func acquireProtectedOfflinePlaybackLease(
        _ session: PlexDownloadedOnlyLibrarySession, artifactID: UUID, client: PlexClient,
        beforeAcquisition: (@Sendable () async throws -> Void)?
    ) async throws -> (id: UUID, url: URL)? {
        let registry = protectedLibraryRegistry
        guard session.issuingStoreOwnerID == registry.owner else { throw ProtectedOfflineError.invalidBinding }
        try requireCurrentManifest()
        let epoch = registry.begin(session.source)
        try registry.checkOwner(session, epoch: epoch)
        try await client.validateDownloadedOnlyLibrarySession(session)
        try await beforeAcquisition?()
        try registry.checkOwner(session, epoch: epoch)
        guard (try? protectedOfflineIdentity(create: false)) == session.source.storeID else {
            // The whole view depends on this identity. A later file restore
            // still requires a fresh unlock before any item can be accessed.
            _ = try? session.withVerifiedStoreAccess(memberIDs: [], artworkIDs: []) { _, _ in }
            throw ProtectedOfflineError.invalidBinding
        }
        return try session.withStorePin(artifactID: artifactID) { member, failed in
            try registry.withPin(session, epoch: epoch) {
                do {
                    let record = try retainedRecord(member, source: session.source)
                    guard let grant = try? protectedOfflineEnvelope(member.grantID),
                          Self.protectedDigest(grant.data) == member.grantFrameSHA256,
                          let pin = try acquirePlaybackLease(for: record.item.id) else {
                        throw ProtectedOfflineError.invalidBinding
                    }
                    return pin
                } catch {
                    failed = !Self.isDownloadCancellation(error)
                    throw error
                }
            }
        }
    }

    /// Artwork has its own shrinkable lifetime. Its loss must not silence a
    /// verified track. UI publication still requires projection.withCurrentAccess.
    public func protectedOfflineArtwork(
        _ projection: ProtectedOfflineLibraryProjection, artworkID: UUID, client: PlexClient
    ) async throws -> Data? {
        guard projection.registry === protectedLibraryRegistry else { throw ProtectedOfflineError.invalidBinding }
        let session = projection.session
        try await client.validateDownloadedOnlyLibrarySession(session)
        let snapshot = try projection.withCurrentAccess { $0 }
        guard let ref = snapshot.artwork.first(where: { $0.id == artworkID }) else { return nil }
        guard let data = try? readProtectedArt(ref) else {
            let art = Set(snapshot.artwork.map(\.id)).subtracting([artworkID])
            try session.withVerifiedStoreAccess(memberIDs: Set(snapshot.members.map { $0.storedArtifact.artifactID }),
                artworkIDs: art, expectedRevision: projection.revision) { _, _ in }
            return nil
        }
        return try projection.withCurrentAccess { _ in data }
    }
}
