#if canImport(AVFoundation)
import AVFoundation
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import PlexKit
import RevAMPedDomain

/// Internal acquisition seam; production uses the unchanged native URLSession transfer below.
typealias OriginalDownloadTransfer = @Sendable (AuthorizedRequest, Bool, Int64,
    (@Sendable (Int64, Int64?) -> Void)?) async throws -> (URL, URLResponse)

private extension DownloadJob {
    /// Recheck the captured owner after suspension. Swift text equality can fold distinct provider IDs.
    func matchesTransfer(track: Track, retentionID: String) -> Bool {
        self.retentionID.utf8.elementsEqual(retentionID.utf8) && self.track.matchesDisplayedTrack(track)
    }
}

/// The actual atomic Store publication plus its privately retained Client completion.
/// It conveys no offline access and exports neither a temporary path nor authorization.
public struct VerifiedPlexOriginalImport: Sendable, CustomStringConvertible, CustomReflectable {
    public let item: OfflineTrack
    fileprivate let owner: LibraryStore
    fileprivate let client: PlexClient
    fileprivate let completion: PlexVerifiedOriginalDownload
    // Read-only broker access. Construction remains private to actual atomic import.
    var protectedOfflineOwner: LibraryStore { owner }
    var protectedOfflineClient: PlexClient { client }
    var protectedOfflineCompletion: PlexVerifiedOriginalDownload { completion }
    fileprivate init(item: OfflineTrack, owner: LibraryStore, client: PlexClient, completion: PlexVerifiedOriginalDownload) {
        self.item = item; self.owner = owner; self.client = client; self.completion = completion
    }
    public var description: String { "VerifiedPlexOriginalImport(process-local; details redacted)" }
    public var customMirror: Mirror { Mirror(self, children: ["state": description]) }
}

extension LibraryStore {
    /// Publishes one genuinely delivered, selected-person Original through the existing
    /// managed-copy, native inspection and atomic manifest transaction. Offline unlock
    /// and a persistent protected enrollment remain separate requirements.
    public func downloadProtectedOriginal(track: Track, part: MediaPart, enrollment: PlexVerifiedHomeEnrollment,
        client: PlexClient, retentionID: String, wifiOnly: Bool = true,
        maximumBytes: Int64 = 2_147_483_648, minimumFreeBytes: Int64 = 2_147_483_648,
        progress: (@Sendable (Int64, Int64?) -> Void)? = nil) async throws -> VerifiedPlexOriginalImport {
        try await downloadProtectedOriginal(track: track, part: part, enrollment: enrollment, client: client,
            retentionID: retentionID, wifiOnly: wifiOnly, maximumBytes: maximumBytes, minimumFreeBytes: minimumFreeBytes,
            progress: progress, metadataInspector: Self.inspectManagedOriginalMetadata)
    }

    /// Test-only copy/metadata gates; actual Client completion and Store publication are unchanged.
    func downloadProtectedOriginal(track: Track, part: MediaPart, enrollment: PlexVerifiedHomeEnrollment,
        client: PlexClient, retentionID: String, wifiOnly: Bool = true,
        maximumBytes: Int64 = 2_147_483_648, minimumFreeBytes: Int64 = 2_147_483_648,
        progress: (@Sendable (Int64, Int64?) -> Void)? = nil,
        beforeCoordinatedCopy: (@Sendable () async throws -> Void)? = nil,
        metadataInspector: @escaping @Sendable (URL) async throws -> AudioQuality) async throws -> VerifiedPlexOriginalImport {
        try Self.checkDownloadCancellation()
        try await client.validateVerifiedHomeEnrollment(enrollment)
        try Self.checkDownloadCancellation()
        try Self.validateMetadata(track)
        guard track.id.account.utf8.elementsEqual(enrollment.profileID.utf8),
              track.parts.first?.matchesOriginalPart(part) == true, !retentionID.isEmpty else {
            throw LibraryStoreError.invalidScope
        }
        guard !activeDownloads.contains(track.id) else { throw LibraryStoreError.downloadInProgress }
        guard maximumBytes > 0, minimumFreeBytes >= 0,
              part.size == nil || (part.size! > 0 && part.size! <= maximumBytes) else { throw LibraryStoreError.transferTooLarge }
        try checkDownloadCollection(track: track, retentionID: retentionID)
        let capacity = try ManagedOriginalEnvironment.capacity(at: root)
        let reservation = part.size ?? maximumBytes
        guard let capacity, capacity >= minimumFreeBytes, reservation <= capacity - minimumFreeBytes else {
            throw LibraryStoreError.insufficientSpace
        }
        let retentionKey = Self.scopeKey([track.id.account, retentionID])
        let retentionGeneration = retentionGenerations[retentionKey, default: 0]
        let job = DownloadJob(id: UUID(), track: track, retentionID: retentionID, state: .downloading,
            bytesReceived: 0, expectedBytes: part.size, createdAt: .now)
        var next = manifest
        retireAbandonedDownloadJobs(in: &next, trackID: track.id); next.jobs.append(job)
        try Self.checkDownloadCancellation(); try commit(next)
        activeDownloads.insert(track.id); defer { activeDownloads.remove(track.id) }
        var completion: PlexVerifiedOriginalDownload?
        do {
            let delivered = try await client.downloadOriginalForEnrollment(track: track, part: part,
                enrollment: enrollment, wifiOnly: wifiOnly, maximumBytes: maximumBytes, progress: progress)
            completion = delivered
            guard retentionGenerations[retentionKey, default: 0] == retentionGeneration else { throw MusicError.cancelled }
            try Self.checkDownloadCancellation()
            try updateJob(job.id, state: .verifying, bytes: delivered.content.bytes, expected: job)
            let item = try await client.withVerifiedOriginalDownload(delivered) { source, expected in
                try await self.importOriginalFile(source, track: track, part: part, retentionID: retentionID,
                    beforeCoordinatedCopy: beforeCoordinatedCopy, completionJobID: job.id,
                    expectedRetentionGeneration: retentionGeneration,
                    expectedContent: expected, verifiedCompletion: delivered,
                    validateProtectedEnrollment: { try await client.validateVerifiedOriginalDownload(delivered) },
                    metadataInspector: metadataInspector)
            }
            return .init(item: item, owner: self, client: client, completion: delivered)
        } catch {
            if let completion { _ = try? await client.releaseVerifiedOriginalDownload(completion) }
            let mapped = Self.mapOriginalAcquisitionError(error)
            let cancelled = (mapped as? LibraryStoreError) != .transferTooLarge && Self.isDownloadCancellation(mapped)
            let safeError: any Error
            if (mapped as? LibraryStoreError) == .transferTooLarge { safeError = LibraryStoreError.transferTooLarge }
            else if cancelled { safeError = MusicError.cancelled }
            else if let typed = mapped as? LibraryStoreError { safeError = typed }
            else if let typed = mapped as? MusicError { safeError = typed }
            else { safeError = LibraryStoreError.transferFailed }
            try updateJob(job.id, state: cancelled ? .cancelled : .failed, message: safeError.localizedDescription, expected: job)
            throw safeError
        }
    }

    /// Returns acquisition ownership to its exact issuing Client. This leaves retained
    /// managed music and all existing queue/retention metadata intact.
    @discardableResult public func releaseProtectedOriginalImport(_ publication: VerifiedPlexOriginalImport) async throws -> Bool {
        guard publication.owner === self else { throw LibraryStoreError.invalidScope }
        return try await publication.client.releaseVerifiedOriginalDownload(publication.completion)
    }

    /// Downloads one selected original with an in-memory authorized request. This foreground-only
    /// path never silently transcodes or claims resumability. Retry always starts a fresh transfer.
    public func downloadOriginal(
        track: Track,
        part: MediaPart,
        request: AuthorizedRequest,
        retentionID: String,
        wifiOnly: Bool = true,
        maximumBytes: Int64 = 2_147_483_648,
        minimumFreeBytes: Int64 = 2_147_483_648,
        progress: (@Sendable (Int64, Int64?) -> Void)? = nil
    ) async throws -> OfflineTrack {
        try Self.checkDownloadCancellation()
        try PlexOriginalAcquisition.validateTransferRequest(request)
        return try await downloadOriginal(track: track, part: part, request: request, retentionID: retentionID,
            wifiOnly: wifiOnly, maximumBytes: maximumBytes, minimumFreeBytes: minimumFreeBytes,
            progress: progress, transfer: Self.transferOriginal, metadataInspector: Self.inspectManagedOriginalMetadata)
    }

    /// The real transfer and final manifest transaction, with only acquisition/inspection injected.
    /// A fixture transfer must return an owned temporary file; this operation removes it.
    func downloadOriginal(track: Track, part: MediaPart, request: AuthorizedRequest, retentionID: String,
                          wifiOnly: Bool = true, maximumBytes: Int64 = 2_147_483_648,
                          minimumFreeBytes: Int64 = 2_147_483_648,
                          progress: (@Sendable (Int64, Int64?) -> Void)? = nil,
                          transfer: OriginalDownloadTransfer,
                          metadataInspector: @Sendable (URL) async throws -> AudioQuality) async throws -> OfflineTrack {
        try Self.checkDownloadCancellation()
        try Self.validateMetadata(track)
        guard let selected = track.selectingOriginal(part), !retentionID.isEmpty else { throw LibraryStoreError.invalidScope }
        try checkDownloadCollection(track: selected, bytes: part.size, retentionID: retentionID)
        guard !activeDownloads.contains(track.id) else { throw LibraryStoreError.downloadInProgress }
        guard request.isCurrent else { throw MusicError.cancelled }
        guard request.url.scheme?.lowercased() == "https", request.url.host != nil,
              request.url.user == nil, request.url.password == nil, request.url.fragment == nil,
              let path = URLComponents(string: part.path)?.percentEncodedPath,
              let requested = URLComponents(url: request.url, resolvingAgainstBaseURL: false),
              requested.percentEncodedPath == path else { throw MusicError.unsafeURL }
        guard maximumBytes > 0, minimumFreeBytes >= 0,
              part.size == nil || (part.size! > 0 && part.size! <= maximumBytes) else { throw LibraryStoreError.transferTooLarge }
        if let index = manifest.artifacts.firstIndex(where: {
            guard $0.item.id == track.id, !$0.retentionIDs.isEmpty,
                  let stored = $0.selectedOriginal?.parts.first else { return false }
            return stored.id.utf8.elementsEqual(part.id.utf8) && stored.path.utf8.elementsEqual(part.path.utf8)
                && stored.size == part.size && stored.sameOriginalVersion(as: part)
        }), (try? verifiedURL(manifest.artifacts[index])) != nil {
            guard let item = manifest.artifacts[index].selectedItem else { throw LibraryStoreError.invalidManifest }
            try checkDownloadCollection(track: item.track, bytes: item.bytes, retentionID: retentionID)
            var next = manifest
            retireAbandonedDownloadJobs(in: &next, trackID: track.id)
            next.artifacts[index].retentionIDs.insert(retentionID)
            next.jobs.append(DownloadJob(id: UUID(), track: track, retentionID: retentionID, state: .ready,
                bytesReceived: 0, expectedBytes: part.size, createdAt: .now,
                completedArtifactID: item.artifactID, completionKind: .reused))
            try Self.checkDownloadCancellation()
            guard request.isCurrent else { throw MusicError.cancelled }
            try commit(next)
            return item
        }
        let capacity = try ManagedOriginalEnvironment.capacity(at: root)
        let reservation = part.size ?? maximumBytes
        guard let capacity, capacity >= minimumFreeBytes, reservation <= capacity - minimumFreeBytes else {
            throw LibraryStoreError.insufficientSpace
        }
        let retentionKey = Self.scopeKey([track.id.account, retentionID])
        let retentionGeneration = retentionGenerations[retentionKey, default: 0]
        let job = DownloadJob(id: UUID(), track: track, retentionID: retentionID, state: .downloading,
                              bytesReceived: 0, expectedBytes: part.size, createdAt: .now)
        var next = manifest
        retireAbandonedDownloadJobs(in: &next, trackID: track.id)
        next.jobs.append(job)
        try Self.checkDownloadCancellation()
        try commit(next)
        activeDownloads.insert(track.id); defer { activeDownloads.remove(track.id) }
        var temporaryFile: URL?
        do {
            let (temporary, response) = try await transfer(request, wifiOnly, maximumBytes, progress)
            temporaryFile = temporary
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard let response = response as? HTTPURLResponse, Self.sameOriginalRequestTarget(response.url, request.url) else {
                throw LibraryStoreError.transferFailed
            }
            guard request.observeResponse(status: response.statusCode) else { throw MusicError.cancelled }
            try Self.checkDownloadCancellation()
            guard response.statusCode == 200,
                  response.value(forHTTPHeaderField: "Content-Range") == nil,
                  response.value(forHTTPHeaderField: "Content-Encoding").map({ $0.lowercased() == "identity" }) ?? true else {
                if response.statusCode == 401 || response.statusCode == 498 { throw MusicError.authenticationRequired }
                if response.statusCode == 403 { throw MusicError.forbidden }
                throw LibraryStoreError.transferFailed
            }
            let count = Int64(try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            guard count > 0, count <= maximumBytes else { throw LibraryStoreError.transferTooLarge }
            if let expected = part.size, count != expected { throw LibraryStoreError.sizeMismatch }
            if response.expectedContentLength >= 0, response.expectedContentLength != count { throw LibraryStoreError.sizeMismatch }
            guard retentionGenerations[retentionKey, default: 0] == retentionGeneration else { throw MusicError.cancelled }
            try Self.checkDownloadCancellation()
            try updateJob(job.id, state: .verifying, bytes: count, expected: job)
            return try await importOriginalFile(temporary, track: track, part: part, retentionID: retentionID,
                completionJobID: job.id, requestIsCurrent: { request.isCurrent }, metadataInspector: metadataInspector)
        } catch {
            if let temporaryFile { try? FileManager.default.removeItem(at: temporaryFile) }
            let cancelled = (error as? LibraryStoreError) != .transferTooLarge && Self.isDownloadCancellation(error)
            let safeError: any Error
            if (error as? LibraryStoreError) == .transferTooLarge { safeError = LibraryStoreError.transferTooLarge }
            else if cancelled { safeError = MusicError.cancelled }
            else if let error = error as? LibraryStoreError { safeError = error }
            else if let error = error as? MusicError { safeError = error }
            else { safeError = LibraryStoreError.transferFailed }
            // A failed terminal write is a storage failure, never a fictitious saved cancellation.
            try updateJob(job.id, state: cancelled ? .cancelled : .failed, message: safeError.localizedDescription, expected: job)
            throw safeError
        }
    }

    static func checkDownloadCancellation() throws {
        if Task.isCancelled { throw MusicError.cancelled }
    }

    static func isDownloadCancellation(_ error: any Error) -> Bool {
        Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled || (error as? MusicError) == .cancelled
    }

    private func retireAbandonedDownloadJobs(in next: inout StoreManifest, trackID: MediaID) {
        // Only a new explicit request reaches this boundary, after proving no active worker owns this track.
        for index in next.jobs.indices where next.jobs[index].track.id.hasSameSource(as: trackID) {
            switch next.jobs[index].state {
            case .queued, .downloading, .verifying:
                next.jobs[index].state = .failed
                next.jobs[index].message = "The previous transfer was interrupted. This explicit retry starts a new transfer."
            case .ready, .failed, .cancelled: break
            }
        }
    }

    func checkDownloadCollection(track: Track, bytes: Int64? = nil, retentionID: String) throws {
        try requireCurrentManifest()
        // Swift dictionary keys fold Unicode spelling. Never let two different
        // resources alias a single active recording, including after suspension.
        guard !manifest.artifacts.contains(where: {
            $0.item.id == track.id && !$0.item.id.hasSameSource(as: track.id)
        }) else { throw LibraryStoreError.invalidScope }
        if let collection = manifest.collections.first(where: { $0.account.utf8.elementsEqual(track.id.account.utf8) && $0.id == retentionID }),
           !collection.protects(track, bytes: bytes) { throw MusicError.cancelled }
    }

    /// Keeps the established request, redirect, progress and session policy on the production path.
    @concurrent static func transferOriginal(_ request: AuthorizedRequest, _ wifiOnly: Bool, _ maximumBytes: Int64,
        _ progress: (@Sendable (Int64, Int64?) -> Void)?) async throws -> (URL, URLResponse) {
        do { return try await PlexOriginalAcquisition.transfer(request, wifiOnly, maximumBytes, progress) }
        catch { throw mapOriginalAcquisitionError(error) }
    }

    static func mapOriginalAcquisitionError(_ error: any Error) -> any Error {
        guard let typed = error as? PlexOriginalAcquisitionError else { return error }
        switch typed {
        case .transferTooLarge: return LibraryStoreError.transferTooLarge
        case .sizeMismatch: return LibraryStoreError.sizeMismatch
        case .corruptFile: return LibraryStoreError.corruptFile
        case .busy: return LibraryStoreError.downloadInProgress
        case .invalidCompletion: return MusicError.cancelled
        case .transferFailed: return LibraryStoreError.transferFailed
        }
    }

    /// Validates and copies a selected original into managed storage. The caller owns the source.
    /// Used by authorized transfer completion and deterministic local fixtures; no URL is persisted.
    public func importOriginalFile(_ source: URL, track: Track, part: MediaPart, retentionID: String) async throws -> OfflineTrack {
        try await importOriginalFile(source, track: track, part: part, retentionID: retentionID,
                                     metadataInspector: Self.inspectManagedOriginalMetadata)
    }

    /// A narrow fixture seam holds actual metadata completion without another store authority.
    /// The public path always uses the native inspector below.
    func importOriginalFile(_ source: URL, track: Track, part: MediaPart, retentionID: String,
                            beforeCoordinatedCopy: (@Sendable () async throws -> Void)? = nil,
                            completionJobID: UUID? = nil,
                            expectedRetentionGeneration: Int? = nil,
                            requestIsCurrent: @Sendable () -> Bool = { true },
                            expectedContent: VerifiedOriginalContentID? = nil,
                            verifiedCompletion: PlexVerifiedOriginalDownload? = nil,
                            validateProtectedEnrollment: (@Sendable () async throws -> Void)? = nil,
                            metadataInspector: @Sendable (URL) async throws -> AudioQuality) async throws -> OfflineTrack {
        try Self.checkDownloadCancellation()
        try Self.validateMetadata(track)
        let retentionKey = Self.scopeKey([track.id.account, retentionID])
        let retentionGeneration = expectedRetentionGeneration ?? retentionGenerations[retentionKey, default: 0]
        guard retentionGenerations[retentionKey, default: 0] == retentionGeneration else { throw MusicError.cancelled }
        guard source.isFileURL, !retentionID.isEmpty, let selected = track.selectingOriginal(part) else {
            throw LibraryStoreError.invalidScope
        }
        let values = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw LibraryStoreError.corruptFile }
        let bytes = Int64(values.fileSize ?? 0)
        guard bytes > 0, part.size == nil || part.size == bytes else { throw LibraryStoreError.sizeMismatch }
        try checkDownloadCollection(track: selected, bytes: bytes, retentionID: retentionID)
        let control = ManagedOriginalControl()
        let copied: ManagedOriginal
        do {
            copied = try await withTaskCancellationHandler {
                try await beforeCoordinatedCopy?()
                return try await ManagedOriginal.copy(source: source, directory: mediaDirectory,
                    suffix: URL(fileURLWithPath: part.path).pathExtension, maximumBytes: bytes, minimumFreeBytes: 0,
                    control: control, environment: .init())
            } onCancel: { control.cancel() }
        } catch LocalMusicImportError.cancelled { throw MusicError.cancelled }
        catch LocalMusicImportError.insufficientSpace { throw LibraryStoreError.insufficientSpace }
        catch {
            if Self.isDownloadCancellation(error) { throw MusicError.cancelled }
            throw LibraryStoreError.corruptFile
        }
        let id = copied.artifactID
        let filename = copied.filename
        let destination = copied.url
        do {
            guard copied.bytes > 0, part.size == nil || copied.bytes == part.size else { throw LibraryStoreError.sizeMismatch }
            if let expectedContent {
                guard copied.bytes == expectedContent.bytes, copied.sha256 == expectedContent.sha256 else { throw LibraryStoreError.corruptFile }
            }
            try await validateProtectedEnrollment?()
            let storedQuality = try await metadataInspector(destination)
            try await validateProtectedEnrollment?()
            // Metadata loading suspends the actor. Do not publish an original whose
            // size, path, source SHA or contents changed during that inspection.
            let scope = PlexLibraryScope(account: track.id.account, server: track.id.server, library: track.id.library)
            let possible = track.parts.count == 1 && !part.id.isEmpty && !part.path.isEmpty
                ? await inspectExistingOriginal(for: copied, in: .plex(scope), control: control) : nil
            try await copied.validate(control: control)
            let shared = currentExistingOriginal(possible)
            // No further suspension follows the final copied-byte scan. The synchronous
            // completion fence rechecks current enrollment through the actual commit.
            try Self.checkDownloadCancellation()
            guard retentionGenerations[retentionKey, default: 0] == retentionGeneration else { throw MusicError.cancelled }
            try checkDownloadCollection(track: selected, bytes: copied.bytes, retentionID: retentionID)
            let hash = copied.sha256
            let verifiedDate = copied.modificationDate
            let item = OfflineTrack(artifactID: id, track: selected, bytes: copied.bytes, quality: .original, storedAudioQuality: storedQuality, addedAt: .now)
            // Actor reentrancy during AVFoundation inspection is safe: merge against current state.
            let previous = manifest.artifacts.filter { $0.item.id == track.id && !$0.retentionIDs.isEmpty }
            var retention = previous.reduce(into: Set([retentionID])) { $0.formUnion($1.retentionIDs) }
            for collection in manifest.collections where collection.account.utf8.elementsEqual(track.id.account.utf8) {
                if collection.protects(selected, bytes: copied.bytes) { retention.insert(collection.id) }
                else if collection.kind == .playlist { retention.remove(collection.id) }
            }
            var next = manifest
            for index in next.artifacts.indices where next.artifacts[index].item.id == track.id { next.artifacts[index].retentionIDs = [] }
            next.artifacts.append(.init(item: item, filename: shared?.filename ?? filename, sharedAssetID: shared?.fileID,
                                       sha256: hash, sourcePartID: part.id, sourceSize: part.size, sourcePath: part.path,
                                       verifiedModificationDate: shared == nil ? verifiedDate : nil, retentionIDs: retention))
            if let completionJobID {
                guard let index = next.jobs.firstIndex(where: { $0.id == completionJobID }),
                      next.jobs[index].matchesTransfer(track: track, retentionID: retentionID),
                      next.jobs[index].state == .verifying, next.jobs[index].bytesReceived == copied.bytes else {
                    throw MusicError.cancelled
                }
                next.jobs[index].state = .ready
                next.jobs[index].message = nil
                next.jobs[index].completedArtifactID = id
                next.jobs[index].completionKind = .downloaded
            }
            try Self.checkDownloadCancellation()
            guard requestIsCurrent() else { throw MusicError.cancelled }
            if let verifiedCompletion { try verifiedCompletion.withCurrentEnrollment { try commit(next) } }
            else { try commit(next) }
            if shared != nil { discardManagedOriginal(copied) }
            try? collectUnretained()
            return item
        } catch {
            discardManagedOriginal(copied)
            let error = Self.mapOriginalAcquisitionError(error)
            if Self.isDownloadCancellation(error) || (error as? LocalMusicImportError) == .cancelled { throw MusicError.cancelled }
            if (error as? LocalMusicImportError) == .corruptOriginal { throw LibraryStoreError.corruptFile }
            if let error = error as? LibraryStoreError { throw error }
            if let error = error as? MusicError { throw error }
            throw LibraryStoreError.unplayable
        }
    }

    @concurrent static func inspectManagedOriginalMetadata(_ url: URL) async throws -> AudioQuality {
        #if canImport(AVFoundation)
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard try await asset.load(.isPlayable), let audioTrack = audioTracks.first else { throw LibraryStoreError.unplayable }
        let descriptions = try await audioTrack.load(.formatDescriptions)
        var quality = AudioQuality()
        if let description = descriptions.first,
           let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
            let code = stream.mFormatID
            let bytes = [UInt8((code >> 24) & 255), UInt8((code >> 16) & 255), UInt8((code >> 8) & 255), UInt8(code & 255)]
            quality.codec = String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces)
            quality.sampleRate = stream.mSampleRate > 0 ? stream.mSampleRate : nil
            quality.channels = stream.mChannelsPerFrame > 0 ? Int(stream.mChannelsPerFrame) : nil
            quality.bitDepth = stream.mBitsPerChannel > 0 ? Int(stream.mBitsPerChannel) : nil
        }
        return quality
        #else
        return try await PortableWaveInspector().inspect(url, control: ManagedOriginalControl()).sourceFormat
        #endif
    }

    func updateJob(_ id: UUID, state: DownloadState, bytes: Int64? = nil, message: String? = nil,
                   expected: DownloadJob? = nil) throws {
        guard let index = manifest.jobs.firstIndex(where: { $0.id == id }) else {
            if state == .verifying { throw MusicError.cancelled }
            return
        }
        let current = manifest.jobs[index]
        if let expected, !current.matchesTransfer(track: expected.track, retentionID: expected.retentionID) {
            if state == .verifying { throw MusicError.cancelled }
            return
        }
        if state == .verifying {
            guard current.state == .downloading else { throw MusicError.cancelled }
        } else {
            guard current.state == .queued || current.state == .downloading || current.state == .verifying else { return }
        }
        var next = manifest
        next.jobs[index].state = state; next.jobs[index].message = message
        if let bytes { next.jobs[index].bytesReceived = bytes }
        try commit(next)
    }

    static func sameOrigin(_ left: URL?, _ right: URL) -> Bool {
        guard let left else { return false }
        return left.scheme?.lowercased() == right.scheme?.lowercased() && left.host?.lowercased() == right.host?.lowercased()
            && (left.port ?? 443) == (right.port ?? 443)
    }

    /// Keep every rendition/version selector, including duplicate keys and their order.
    static func sameOriginalRequestTarget(_ left: URL?, _ right: URL) -> Bool {
        PlexOriginalAcquisition.matchesTarget(left, right)
    }
}
