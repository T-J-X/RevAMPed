#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import RevAMPedDomain

extension LibraryStore {
    /// Only an explicit user flow calls this. Opening the store never creates/selects a device library.
    public func deviceLibrary() throws -> DeviceLibraryID {
        if let id = savedDeviceLibraryID() { return id }
        let id = DeviceLibraryID(rawValue: UUID())
        var next = manifest; next.deviceMusic = DeviceMusicLibraryState(id: id)
        do { try commit(next) } catch { throw LocalMusicImportError.storageFailure }
        return id
    }
    /// Registry validation only; neither creation nor Plex authorization is inferred.
    public func savedDeviceLibraryID() -> DeviceLibraryID? {
        guard let state = manifest.deviceMusic, (try? state.validate()) != nil else { return nil }
        return state.id
    }
    public func validateDeviceLibrary(_ id: DeviceLibraryID) -> Bool { savedDeviceLibraryID() == id }

    public func localMusic(in library: DeviceLibraryID) -> [LocalMusicRecord] {
        guard validateDeviceLibrary(library), let state = manifest.deviceMusic else { return [] }
        // validateDeviceLibrary guarantees unique artifact IDs. Address each
        // retained logical owner directly, even when two share physical bytes.
        let owners = Dictionary(uniqueKeysWithValues: state.originals.indices.lazy.compactMap {
            state.originals[$0].retained ? (state.originals[$0].artifactID, $0) : nil
        })
        var rows = [LocalMusicRecord]()
        rows.reserveCapacity(state.records.count)
        for record in state.records where record.availability != .removed {
            let original = owners[record.artifactID].map { state.originals[$0] }
            rows.append(availableRecord(record, original: original))
        }
        rows.sort { $0.addedAt > $1.addedAt }
        return rows
    }
    public func localMusicRecord(for mediaID: MediaID, in library: DeviceLibraryID) -> LocalMusicRecord? {
        guard validateDeviceLibrary(library), let state = manifest.deviceMusic,
              let record = state.records.first(where: { $0.id.mediaID == mediaID }) else { return nil }
        let original = state.originals.first { $0.retained && $0.artifactID == record.artifactID }
        return availableRecord(record, original: original)
    }
    public func localMusicImportBatches(in library: DeviceLibraryID) -> [LocalMusicImportBatch] {
        guard validateDeviceLibrary(library) else { return [] }
        return manifest.deviceMusic?.batches.sorted { $0.createdAt > $1.createdAt } ?? []
    }

    public func importLocalMusic(_ sources: [URL], into library: DeviceLibraryID, batchID: UUID,
                                 policy: LocalMusicImportPolicy = .init(),
                                 progress: (@Sendable (LocalMusicImportProgress) -> Void)? = nil) async throws -> LocalMusicImportBatch {
        guard validateDeviceLibrary(library) else { throw LocalMusicImportError.invalidLibrary }
        guard policy.isValid else { throw LocalMusicImportError.invalidPolicy }
        guard sources.count <= policy.maximumFiles else { throw LocalMusicImportError.tooManyFiles }
        guard !sources.isEmpty, sources.allSatisfy(\.isFileURL),
              activeLocalMusicImport == nil,
              manifest.deviceMusic?.batches.contains(where: { $0.id == batchID }) == false else { throw LocalMusicImportError.invalidBatch }
        try Task.checkCancellation()
        // A storage failure can end the worker before its terminal state commits. An
        // explicit new attempt repairs that abandoned journal first, never pretending
        // to cancel a live worker or replaying sources from the previous batch.
        if manifest.deviceMusic?.batches.contains(where: { $0.state == .running }) == true {
            var recovered = manifest
            if var state = recovered.deviceMusic {
                for index in state.batches.indices where state.batches[index].state == .running {
                    state.batches[index].state = .interrupted
                    for item in state.batches[index].outcomes.indices where state.batches[index].outcomes[item].disposition == .queued {
                        state.batches[index].outcomes[item].disposition = .cancelled
                        state.batches[index].outcomes[item].error = .cancelled
                    }
                }
                recovered.deviceMusic = state
            }
            do { try commit(recovered) } catch { throw LocalMusicImportError.storageFailure }
        }
        let control = ManagedOriginalControl()
        let batch = LocalMusicImportBatch(id: batchID, libraryID: library,
                                         outcomes: sources.map { .init(displayFilename: Self.displayFilename($0)) })
        var next = manifest
        next.deviceMusic?.batches.append(batch)
        if let count = next.deviceMusic?.batches.count, count > 64 { next.deviceMusic?.batches.removeFirst(count - 64) }
        do { try commit(next) } catch { throw LocalMusicImportError.storageFailure }
        activeLocalMusicImport = (batchID, control)
        defer { if activeLocalMusicImport?.id == batchID { activeLocalMusicImport = nil } }
        return try await withTaskCancellationHandler {
            var consumed: Int64 = 0
            for index in sources.indices {
                if (try? control.check()) == nil { break }
                let itemID = batch.outcomes[index].id
                let observed = StoreStateLock(initialState: Int64(0))
                var candidate: ManagedOriginal?
                do {
                    guard consumed < policy.maximumBatchBytes else { throw LocalMusicImportError.tooLarge }
                    candidate = try await ManagedOriginal.copy(source: sources[index], directory: mediaDirectory,
                        maximumBytes: min(policy.maximumFileBytes, policy.maximumBatchBytes - consumed),
                        minimumFreeBytes: policy.minimumFreeBytes, control: control, environment: localMusicCopyEnvironment,
                        progress: { bytes in
                            observed.withLock { $0 = bytes }
                            progress?(.init(batchID: batchID, itemID: itemID, completedItems: index, totalItems: sources.count, bytesCopied: bytes))
                        })
                    consumed += observed.withLock { $0 }
                    guard let original = candidate else { throw LocalMusicImportError.storageFailure }
                    try control.check()
                    // Exact-byte reuse never needs a second decode and never spans library contexts.
                    if policy.duplicates == .reuseExactOriginal,
                       let existing = manifest.deviceMusic?.records.first(where: { $0.originalSHA256 == original.sha256 && $0.bytes == original.bytes && $0.availability != .removed }),
                       let retained = manifest.deviceMusic?.originals.first(where: { $0.artifactID == existing.artifactID && $0.retained }),
                       let retainedURL = try? safeMediaURL(retained.filename) {
                        // Listing may trust unchanged stat metadata, but reuse may not:
                        // same-size corruption can preserve the original modification date.
                        let retainedCopy = ManagedOriginal(artifactID: retained.artifactID, filename: retained.filename,
                            url: retainedURL, bytes: retained.bytes, sha256: retained.sha256, modificationDate: retained.verifiedModificationDate)
                        let verified = (try? await retainedCopy.validate(control: control)) != nil
                        try control.check()
                        guard manifest.deviceMusic?.records.contains(where: { $0.id == existing.id && $0.artifactID == existing.artifactID && $0.availability == existing.availability }) == true else {
                            throw LocalMusicImportError.cancelled
                        }
                        if verified {
                            try finishImportItem(batchID: batchID, itemID: itemID, disposition: .alreadyPresent, recording: existing.id)
                            discardManagedOriginal(original); candidate = nil
                            continue
                        }
                    }
                    let inspected = try await localMusicInspector.inspect(original.url, control: control)
                    let possible = await inspectExistingOriginal(for: original, in: .device(library), control: control)
                    try await original.validate(control: control)
                    let shared = currentExistingOriginal(possible)
                    try control.check()
                    guard activeLocalMusicImport?.id == batchID, validateDeviceLibrary(library),
                          manifest.deviceMusic?.batches.first(where: { $0.id == batchID })?.state == .running else { throw LocalMusicImportError.cancelled }
                    let previous = policy.duplicates == .reuseExactOriginal ? manifest.deviceMusic?.records.first(where: { $0.originalSHA256 == original.sha256 && $0.bytes == original.bytes }) : nil
                    let recordingID = previous?.id ?? LocalMusicID(libraryID: library, rawValue: UUID())
                    let record = LocalMusicRecord(id: recordingID, artifactID: original.artifactID, originalSHA256: original.sha256,
                        bytes: original.bytes, displayFilename: previous?.displayFilename ?? batch.outcomes[index].displayFilename,
                        metadata: previous?.metadata ?? inspected.metadata, sourceFormat: inspected.sourceFormat, decoder: inspected.decoder,
                        duration: inspected.duration, artwork: Self.reference(inspected.artwork),
                        embeddedLyrics: Self.reference(inspected.lyrics.map { Data($0.utf8) }), addedAt: previous?.addedAt ?? .now)
                    guard record.isValid else { throw LocalMusicImportError.invalidMedia }
                    var current = manifest
                    current.deviceMusic?.records.removeAll { $0.id == recordingID }
                    current.deviceMusic?.records.append(record)
                    if var state = current.deviceMusic {
                        for item in state.originals.indices where state.originals[item].recordingID == recordingID { state.originals[item].retained = false }
                        state.originals.append(.init(artifactID: original.artifactID, recordingID: recordingID,
                            filename: shared?.filename ?? original.filename, sharedAssetID: shared?.fileID,
                            sha256: original.sha256, bytes: original.bytes,
                            verifiedModificationDate: shared == nil ? original.modificationDate : nil, retained: true))
                        // Repair the recording, preserving each occurrence's own source policy.
                        state.queue.entries = state.queue.entries.map { entry in
                            guard entry.track.id == recordingID.mediaID else { return entry }
                            return QueueEntry(id: entry.id, track: record.track, playbackPolicy: entry.playbackPolicy)
                        }
                        current.deviceMusic = state
                    }
                    try setImportItem(&current, batchID: batchID, itemID: itemID, disposition: .imported, recording: recordingID)
                    try control.check()
                    do { try commit(current) } catch { throw LocalMusicImportError.storageFailure }
                    if shared != nil { discardManagedOriginal(original) }
                    candidate = nil // The committed manifest now owns its verified file.
                    try? collectUnretained()
                } catch {
                    if let candidate { discardManagedOriginal(candidate) }
                    if candidate == nil { consumed += observed.withLock { $0 } }
                    let safe = (error as? LocalMusicImportError) ?? (error is CancellationError ? .cancelled : .storageFailure)
                    if safe == .storageFailure { throw safe }
                    if safe == .cancelled { control.cancel(); break }
                    try finishImportItem(batchID: batchID, itemID: itemID, disposition: .failed, error: safe)
                }
            }
            let cancelled = (try? control.check()) == nil
            var final = manifest
            guard let batchIndex = final.deviceMusic?.batches.firstIndex(where: { $0.id == batchID }) else { throw LocalMusicImportError.invalidBatch }
            final.deviceMusic?.batches[batchIndex].state = cancelled ? .cancelled : .completed
            if var state = final.deviceMusic {
                for item in state.batches[batchIndex].outcomes.indices where state.batches[batchIndex].outcomes[item].disposition == .queued {
                    state.batches[batchIndex].outcomes[item].disposition = .cancelled
                    state.batches[batchIndex].outcomes[item].error = .cancelled
                }
                final.deviceMusic = state
            }
            do { try commit(final) } catch { throw LocalMusicImportError.storageFailure }
            return final.deviceMusic!.batches[batchIndex]
        } onCancel: { control.cancel() }
    }

    public func cancelLocalMusicImport(_ batchID: UUID) throws {
        if activeLocalMusicImport?.id == batchID { activeLocalMusicImport?.control.cancel() }
        guard let index = manifest.deviceMusic?.batches.firstIndex(where: { $0.id == batchID && $0.state == .running }) else { return }
        var next = manifest
        next.deviceMusic?.batches[index].state = .cancelled
        if var state = next.deviceMusic {
            for item in state.batches[index].outcomes.indices where state.batches[index].outcomes[item].disposition == .queued {
                state.batches[index].outcomes[item].disposition = .cancelled; state.batches[index].outcomes[item].error = .cancelled
            }
            next.deviceMusic = state
        }
        do { try commit(next) } catch { throw LocalMusicImportError.storageFailure }
    }

    public func localMusicQueue(in library: DeviceLibraryID) -> QueueSnapshot {
        validateDeviceLibrary(library) ? manifest.deviceMusic!.queue : .init()
    }
    public func saveLocalMusicQueue(_ queue: QueueSnapshot, in library: DeviceLibraryID) throws {
        guard validateDeviceLibrary(library), queue.entries.allSatisfy({ $0.listeningReference == nil }),
              Set(queue.entries.map(\.id)).count == queue.entries.count,
              queue.position.isFinite, queue.position >= 0,
              queue.currentID == nil || queue.entries.contains(where: { $0.id == queue.currentID }) else { throw LocalMusicImportError.invalidLibrary }
        var canonical = queue
        canonical.entries = try queue.entries.map { entry in
            guard let record = manifest.deviceMusic?.records.first(where: { $0.id.mediaID == entry.track.id }) else { throw LocalMusicImportError.invalidLibrary }
            return QueueEntry(id: entry.id, track: record.track, playbackPolicy: entry.playbackPolicy)
        }
        var next = manifest; next.deviceMusic?.queue = canonical
        do { try commit(next) } catch { throw LocalMusicImportError.storageFailure }
    }

    public func acquireLocalMusicPlaybackLease(for id: LocalMusicID, in library: DeviceLibraryID) throws -> (id: UUID, url: URL)? {
        try acquireLocalOriginalPlaybackLease(for: id, in: library).map { ($0.id, $0.url) }
    }

    /// Pin and verify the exact artifact and its recording before a decoder
    /// takes ownership. A projected media identifier is insufficient.
    public func acquireLocalOriginalPlaybackLease(for id: LocalMusicID, in library: DeviceLibraryID) throws -> OriginalPlaybackLease? {
        try requireCurrentManifest()
        try Self.checkDownloadCancellation()
        guard validateDeviceLibrary(library), id.libraryID == library else { throw LocalMusicImportError.invalidLibrary }
        guard let state = manifest.deviceMusic, let record = state.records.first(where: { $0.id == id && $0.availability != .removed }),
              let original = state.originals.first(where: { $0.artifactID == record.artifactID && $0.retained }) else { return nil }
        guard original.recordingID == id, record.bytes == original.bytes,
              record.originalSHA256 == original.sha256 else { throw LocalMusicImportError.corruptOriginal }
        let url = try verifiedLocalMusicURL(original, verification: .cancellable)
        let content = try VerifiedOriginalContentID(sha256: original.sha256, bytes: original.bytes)
        try Self.checkDownloadCancellation()
        leases[original.artifactID, default: 0] += 1
        return OriginalPlaybackLease(id: original.artifactID, url: url, content: content)
    }

    public func removeLocalMusic(_ id: LocalMusicID, in library: DeviceLibraryID) throws {
        guard validateDeviceLibrary(library), id.libraryID == library,
              let index = manifest.deviceMusic?.records.firstIndex(where: { $0.id == id }) else { throw LocalMusicImportError.invalidLibrary }
        var next = manifest; next.deviceMusic?.records[index].availability = .removed
        if var state = next.deviceMusic {
            for index in state.originals.indices where state.originals[index].recordingID == id { state.originals[index].retained = false }
            next.deviceMusic = state
        }
        do { try commit(next); try collectUnretained() } catch { throw LocalMusicImportError.storageFailure }
    }

    public func localMusicArtworkData(for id: LocalMusicID, in library: DeviceLibraryID) async throws -> Data? {
        guard let record = localMusicRecord(for: id.mediaID, in: library), id.libraryID == library else { throw LocalMusicImportError.invalidLibrary }
        guard let reference = record.artwork else { return nil }
        let embedded = try await localMusicEmbedded(id, in: library, expectedArtifact: record.artifactID)
        guard let data = embedded.artwork, data.count <= 12 * 1_024 * 1_024, Self.reference(data) == reference else { return nil }
        return data
    }
    public func localMusicEmbeddedLyrics(for id: LocalMusicID, in library: DeviceLibraryID) async throws -> String? {
        guard let record = localMusicRecord(for: id.mediaID, in: library), id.libraryID == library else { throw LocalMusicImportError.invalidLibrary }
        guard let reference = record.embeddedLyrics else { return nil }
        let embedded = try await localMusicEmbedded(id, in: library, expectedArtifact: record.artifactID)
        guard let text = embedded.lyrics, text.utf8.count <= 1_048_576, Self.reference(Data(text.utf8)) == reference else { return nil }
        return text
    }
    private func localMusicEmbedded(_ id: LocalMusicID, in library: DeviceLibraryID, expectedArtifact: UUID) async throws -> (artwork: Data?, lyrics: String?) {
        guard let lease = try acquireLocalMusicPlaybackLease(for: id, in: library) else { throw LocalMusicImportError.corruptOriginal }
        defer { try? releasePlaybackLease(lease.id) }
        let control = ManagedOriginalControl()
        let result = try await withTaskCancellationHandler { try await localMusicInspector.embedded(lease.url, control: control) } onCancel: { control.cancel() }
        try control.check()
        guard validateDeviceLibrary(library), let latest = manifest.deviceMusic?.records.first(where: { $0.id == id }),
              latest.artifactID == expectedArtifact, latest.availability != .removed else { throw LocalMusicImportError.cancelled }
        return result
    }
    private func availableRecord(_ record: LocalMusicRecord, original: DeviceOriginalRecord?) -> LocalMusicRecord {
        guard record.availability != .removed else { return record }
        var result = record
        if let original, (try? listedLocalMusicURL(original)) != nil { result.availability = .ready }
        else { result.availability = .missing }
        return result
    }
    func discardManagedOriginal(_ original: ManagedOriginal) {
        guard !manifestRequiresReopen else { return }
        // Never follow a changed Media directory when discarding an uncommitted candidate.
        guard let url = try? safeMediaURL(original.filename), url == original.url else { return }
        try? FileManager.default.removeItem(at: url)
    }
    private func verifiedLocalMusicURL(_ original: DeviceOriginalRecord,
                                       verification: OriginalVerification = .complete) throws -> URL {
        try verification.check()
        do {
            let url = try safeMediaURL(original.filename)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, Int64(values.fileSize ?? -1) == original.bytes,
                  try Self.digest(url, verification: verification) == original.sha256 else { throw LocalMusicImportError.corruptOriginal }
            try verification.check()
            return url
        } catch MusicError.cancelled {
            throw MusicError.cancelled
        } catch { throw LocalMusicImportError.corruptOriginal }
    }
    func listedLocalMusicURL(_ original: DeviceOriginalRecord) throws -> URL {
        let url = try safeMediaURL(original.filename)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, Int64(values.fileSize ?? -1) == original.bytes else { throw LocalMusicImportError.corruptOriginal }
        if let date = values.contentModificationDate, date == original.verifiedModificationDate || date == verifiedModificationDates[original.artifactID] { return url }
        _ = try verifiedLocalMusicURL(original)
        if let date = values.contentModificationDate { verifiedModificationDates[original.artifactID] = date }
        return url
    }
    private func finishImportItem(batchID: UUID, itemID: UUID, disposition: LocalMusicImportDisposition,
                                  recording: LocalMusicID? = nil, error: LocalMusicImportError? = nil) throws {
        var next = manifest
        try setImportItem(&next, batchID: batchID, itemID: itemID, disposition: disposition, recording: recording, error: error)
        do { try commit(next) } catch { throw LocalMusicImportError.storageFailure }
    }
    private func setImportItem(_ next: inout StoreManifest, batchID: UUID, itemID: UUID, disposition: LocalMusicImportDisposition,
                               recording: LocalMusicID? = nil, error: LocalMusicImportError? = nil) throws {
        guard let batch = next.deviceMusic?.batches.firstIndex(where: { $0.id == batchID && $0.state == .running }),
              let item = next.deviceMusic?.batches[batch].outcomes.firstIndex(where: { $0.id == itemID && $0.disposition == .queued }) else { throw LocalMusicImportError.cancelled }
        next.deviceMusic?.batches[batch].outcomes[item].disposition = disposition
        next.deviceMusic?.batches[batch].outcomes[item].recordingID = recording
        next.deviceMusic?.batches[batch].outcomes[item].error = error
    }
    private static func reference(_ data: Data?) -> LocalMusicEmbeddedReference? {
        guard let data, !data.isEmpty else { return nil }
        return .init(sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), bytes: data.count)
    }
    private static func displayFilename(_ url: URL) -> String {
        let value = url.lastPathComponent
        guard !value.isEmpty, value.utf8.count <= 65_536, !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return "Imported music" }
        return value
    }
}
