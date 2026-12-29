import Foundation
import RevAMPedDomain

/// Exact stored Original selection. These values express expectations, never permission.
public enum ReceiverOriginalSelection: Sendable {
    /// The recording carries its genuine device-library identity; no registry is created here.
    case device(recording: LocalMusicID, expectedContent: VerifiedOriginalContentID)
    /// Complete part metadata must match the retained Original and its stored recording scope.
    case plex(recording: MediaID, part: MediaPart, expectedContent: VerifiedOriginalContentID)
}

/// Token-free recording metadata; neither case grants Plex Home, offline or receiver access.
public enum ReceiverStoredRecording: Hashable, Sendable {
    case device(LocalMusicID)
    case plex(MediaID, partID: String)
}

/// Safe storage-only failures. No source URL or underlying provider message is included.
public enum ReceiverDeliveryLeaseError: Error, Hashable, Sendable {
    case invalidSelection, contentMismatch, referenceCapacity, foreignLease, unknownLease
    case originalUnavailable, collectionFailed
}

/// A unique, process-local Store receipt for ONE existing pin, not an artifact identifier.
/// Non-Codable and not publicly constructible. Copying this value does not acquire another pin.
/// This is NOT receiver authorization, same-FD hash evidence or a borrower-drain witness.
public struct ReceiverDeliveryLease: Hashable, Sendable, Identifiable, CustomStringConvertible,
                                     CustomDebugStringConvertible, CustomReflectable {
    /// Fresh opaque acquire identity, unrelated to the managed artifact identifier.
    public let id: UUID
    /// Exact stored recording and part; token-free metadata, never active authorization.
    public let recording: ReceiverStoredRecording
    /// Acquire-time expected hash/length, not evidence for a subsequently opened FD.
    public let expectedContent: VerifiedOriginalContentID
    /// The stored selection is Original; this says nothing about receiver decoding or output.
    public var quality: DownloadQuality { .original }
    fileprivate let issuer: UUID
    fileprivate let sequence: UInt64

    fileprivate init(recording: ReceiverStoredRecording, expectedContent: VerifiedOriginalContentID,
                     issuer: UUID, sequence: UInt64) {
        id = UUID(); self.recording = recording; self.expectedContent = expectedContent
        self.issuer = issuer; self.sequence = sequence
    }

    public var description: String { "ReceiverDeliveryLease(storage pin; contents redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["state": description]) }
}

/// Bookkeeping only: no duplicate cancellation, borrower, FD or generic release lifecycle.
struct ReceiverDeliveryReference: Sendable {
    let receipt: ReceiverDeliveryLease
    let artifactID: UUID
    let url: URL
}

extension LibraryStore {
    /// Bounds only active process-local receipts. Consumed sequence identities are never reused.
    public nonisolated static var maximumReceiverDeliveryReferences: Int { 1_024 }

    /// Reads the expected content of the same first retained Plex Original used by acquisition.
    /// This is manifest metadata only: no pin, file read, registry or permission is created.
    /// Missing on-disk bytes can still have metadata; the later acquire and opened reader must
    /// revalidate identity/content. A returned selection does not grant Home, offline or receiver use.
    public func receiverOriginalSelection(for recording: MediaID,
                                         part: MediaPart) throws -> ReceiverOriginalSelection? {
        do {
            try Task.checkCancellation()
            guard let record = try receiverPlexOriginalRecord(for: recording, part: part) else { return nil }
            let content: VerifiedOriginalContentID
            do { content = try .init(sha256: record.sha256, bytes: record.item.bytes) }
            catch { throw ReceiverDeliveryLeaseError.invalidSelection }
            return .plex(recording: recording, part: part, expectedContent: content)
        } catch let error as ReceiverDeliveryLeaseError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw ReceiverDeliveryLeaseError.originalUnavailable }
    }

    /// Acquires one genuine retained Original pin after exact stored identity/content checks.
    /// Returns nil for an absent, removed or unretained recording. No registry is auto-created.
    /// The actor method has no suspension/reentry between validation and acquisition.
    /// Pathname hashing is NOT same-FD evidence; delivery remains unavailable until a genuine
    /// reader binds expectedContent on its opened FD and accepted acquisition drains borrowers.
    public func acquireReceiverDeliveryLease(for selection: ReceiverOriginalSelection) throws -> ReceiverDeliveryLease? {
        do { return try acquireReceiverDeliveryReference(for: selection) }
        catch let error as ReceiverDeliveryLeaseError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch MusicError.cancelled { throw CancellationError() }
        catch { throw ReceiverDeliveryLeaseError.originalUnavailable }
    }

    private func acquireReceiverDeliveryReference(for selection: ReceiverOriginalSelection) throws -> ReceiverDeliveryLease? {
        try Task.checkCancellation()
        guard receiverDeliveryReferences.count < Self.maximumReceiverDeliveryReferences,
              receiverDeliveryNextSequence < UInt64.max else { throw ReceiverDeliveryLeaseError.referenceCapacity }
        let pin: (id: UUID, url: URL)
        let recording: ReceiverStoredRecording
        let content: VerifiedOriginalContentID
        switch selection {
        case let .device(id, expected):
            guard validateDeviceLibrary(id.libraryID), let state = manifest.deviceMusic else {
                throw ReceiverDeliveryLeaseError.invalidSelection
            }
            guard let record = state.records.first(where: { $0.id == id && $0.availability != .removed }),
                  let original = state.originals.first(where: { $0.artifactID == record.artifactID && $0.retained }) else { return nil }
            guard original.recordingID == id, record.originalSHA256 == original.sha256,
                  record.bytes == original.bytes else { throw ReceiverDeliveryLeaseError.invalidSelection }
            guard expected.sha256 == original.sha256, expected.bytes == original.bytes else {
                throw ReceiverDeliveryLeaseError.contentMismatch
            }
            guard leases[original.artifactID, default: 0] < Int.max else { throw ReceiverDeliveryLeaseError.referenceCapacity }
            guard let acquired = try acquireLocalMusicPlaybackLease(for: id, in: id.libraryID) else { return nil }
            pin = acquired; recording = .device(id); content = expected
        case let .plex(id, part, expected):
            guard let record = try receiverPlexOriginalRecord(for: id, part: part) else { return nil }
            guard expected.sha256 == record.sha256, expected.bytes == record.item.bytes else {
                throw ReceiverDeliveryLeaseError.contentMismatch
            }
            guard leases[record.item.artifactID, default: 0] < Int.max else { throw ReceiverDeliveryLeaseError.referenceCapacity }
            guard let acquired = try acquirePlaybackLease(for: id) else { return nil }
            pin = acquired; recording = .plex(id, partID: part.id); content = expected
        }
        receiverDeliveryNextSequence += 1
        let receipt = ReceiverDeliveryLease(recording: recording, expectedContent: content,
            issuer: receiverDeliveryStoreID, sequence: receiverDeliveryNextSequence)
        receiverDeliveryReferences[receipt.sequence] = .init(receipt: receipt, artifactID: pin.id, url: pin.url)
        do { try Task.checkCancellation() }
        catch {
            // The exact new receipt is consumed even if collection throws; no replayable cleanup.
            _ = try releaseReceiverDeliveryLease(receipt)
            throw error
        }
        return receipt
    }

    /// Sender-only operational pathname for a still-issued pin. Never send it as receiver metadata.
    /// It is the acquire-time verified pathname, NOT a current FD/content/permission witness.
    /// A later reader must bind expectedContent to that same open FD before use.
    public func receiverDeliveryURL(for receipt: ReceiverDeliveryLease) throws -> URL {
        try Task.checkCancellation()
        return try receiverDeliveryReference(receipt).url
    }

    /// Consumes ONE exact issued receipt before decrementing the existing pin and collecting.
    /// Call only after genuine readers/borrowers have drained; this storage primitive cannot
    /// certify drain. Failed drain must keep this receipt/pin held in the accepted acquisition.
    /// Duplicate release returns false; foreign Stores throw without touching either Store.
    /// A safe collectionFailed error is observable, but the decrement is terminal and must NOT be retried.
    /// It does not collect unrelated files on a duplicate, and never persists receipt identity.
    @discardableResult
    public func releaseReceiverDeliveryLease(_ receipt: ReceiverDeliveryLease) throws -> Bool {
        guard receipt.issuer == receiverDeliveryStoreID else { throw ReceiverDeliveryLeaseError.foreignLease }
        guard let reference = receiverDeliveryReferences[receipt.sequence] else { return false }
        guard reference.receipt == receipt else { throw ReceiverDeliveryLeaseError.unknownLease }
        receiverDeliveryReferences.removeValue(forKey: receipt.sequence)
        do { try releasePlaybackLease(reference.artifactID) }
        catch { throw ReceiverDeliveryLeaseError.collectionFailed }
        return true
    }

    private func receiverDeliveryReference(_ receipt: ReceiverDeliveryLease) throws -> ReceiverDeliveryReference {
        guard receipt.issuer == receiverDeliveryStoreID else { throw ReceiverDeliveryLeaseError.foreignLease }
        guard let reference = receiverDeliveryReferences[receipt.sequence], reference.receipt == receipt else {
            throw ReceiverDeliveryLeaseError.unknownLease
        }
        return reference
    }

    /// One shared selection rule; the legacy playback resolver also takes the first retained item.
    /// Never skip a mismatched first artifact to choose a later convenient source or representation.
    private func receiverPlexOriginalRecord(for id: MediaID, part: MediaPart) throws -> ArtifactRecord? {
        guard !id.account.isEmpty, !id.server.isEmpty, !id.library.isEmpty, !id.key.isEmpty else {
            throw ReceiverDeliveryLeaseError.invalidSelection
        }
        guard !part.id.isEmpty, !part.path.isEmpty else { throw ReceiverDeliveryLeaseError.invalidSelection }
        guard let record = manifest.artifacts.first(where: { $0.item.id == id && !$0.retentionIDs.isEmpty }) else { return nil }
        try Self.validateMetadata(record.item.track)
        guard record.item.quality == .original, let stored = record.selectedOriginal?.parts.first,
              stored == part, stored.id.utf8.elementsEqual(part.id.utf8),
              stored.path.utf8.elementsEqual(part.path.utf8) else { throw ReceiverDeliveryLeaseError.invalidSelection }
        return record
    }
}
