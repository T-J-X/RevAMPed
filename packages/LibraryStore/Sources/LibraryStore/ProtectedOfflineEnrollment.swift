import Darwin
import Foundation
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
    private static func readProtectedOfflineFile(_ url: URL, maximumBytes: Int) throws -> Data {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw ProtectedOfflineError.invalidEnvelope }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true); defer { try? file.close() }
        var before = stat()
        guard fstat(descriptor, &before) == 0, (before.st_mode & S_IFMT) == S_IFREG,
              before.st_size > 0, before.st_size <= maximumBytes else { throw ProtectedOfflineError.invalidEnvelope }
        let bytes = try file.read(upToCount: maximumBytes + 1) ?? Data()
        var after = stat()
        guard fstat(descriptor, &after) == 0, before.st_dev == after.st_dev, before.st_ino == after.st_ino,
              before.st_size == after.st_size, before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec,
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
