import Foundation
import LibraryStore
import PlaybackKit
import RevAMPedDomain

/// Native library facts, not a receiver, file or permission authority.
struct MacDeviceReceiverSourceContext: Equatable, Sendable {
    let library: DeviceLibraryID
    let presentation: UUID
    let librarySession: UUID
    let operation: UUID
    let store: ObjectIdentifier
}

/// Capture at the actual route command's origin; delaying it never adopts a newer context.
struct MacDeviceReceiverUseCommand: Equatable, Sendable {
    let context: MacDeviceReceiverSourceContext
    let entry: QueueEntry
}

/// Only this source owner issues a current user command receipt. Copying it grants nothing.
struct MacDeviceReceiverUseReceipt: Equatable, Sendable {
    fileprivate let owner: UUID
    fileprivate let command: UUID
}

enum MacReceiverDeliverySourceOwnerError: Error, Equatable, Sendable {
    case unavailable, staleSource, originalUnavailable, releaseUnavailable
}

/// Composes the existing Store/acquisition/reader/admission for imported Originals only.
/// Construction and metadata projection never mint a route-use intent or acquire a file.
@MainActor
final class MacReceiverDeliverySourceOwner {
    typealias CurrentContext = @MainActor @Sendable () -> MacDeviceReceiverSourceContext?
    typealias CurrentRecord = @MainActor @Sendable (MediaID) -> LocalMusicRecord?
    typealias CurrentEntry = @MainActor @Sendable () -> QueueEntry?

    let context: MacDeviceReceiverSourceContext
    private let store: LibraryStore
    private let currentContext: CurrentContext
    private let currentRecord: CurrentRecord
    private let currentEntry: CurrentEntry
    private let identity = UUID()
    private var operation = UUID()
    private var isRetired = false
    private var intent: MacDeviceReceiverUseReceipt?
    private var admissionStorage: ReceiverMediaDeliveryAdmission?
    private(set) var lastReleaseFailure: (any Error)?

    init(store: LibraryStore, context: MacDeviceReceiverSourceContext,
         currentContext: @escaping CurrentContext, currentRecord: @escaping CurrentRecord,
         currentEntry: @escaping CurrentEntry) {
        self.store = store
        self.context = context
        self.currentContext = currentContext
        self.currentRecord = currentRecord
        self.currentEntry = currentEntry
    }

    var admission: ReceiverMediaDeliveryAdmission {
        if let admissionStorage { return admissionStorage }
        let value = ReceiverMediaDeliveryAdmission(metadata: { [weak self] entry in
            guard let self else { throw MacReceiverDeliverySourceOwnerError.unavailable }
            return try self.metadata(for: entry)
        }, acquireOriginal: { [weak self] metadata in
            guard let self else { throw MacReceiverDeliverySourceOwnerError.unavailable }
            return try await self.acquireOriginal(for: metadata)
        }, isCurrent: { [weak self] metadata in
            self?.isCurrent(metadata) == true
        })
        admissionStorage = value
        return value
    }

    /// Called only by the actual user route-use command, never a getter or menu opening.
    /// The issuing current occurrence is validated; B2 separately admits current/adjacent offers.
    func beginCurrentUserRouteUse(for entry: QueueEntry) throws -> MacDeviceReceiverUseReceipt {
        let expectedContext = context
        let originalOperation = operation
        try check(operation: originalOperation)
        guard currentContext() == expectedContext, currentEntry() == entry else {
            throw MacReceiverDeliverySourceOwnerError.staleSource
        }
        try check(operation: originalOperation)
        let expectedOperation = invalidateIntent()
        try check(operation: expectedOperation)
        guard currentContext() == expectedContext, currentEntry() == entry else {
            throw MacReceiverDeliverySourceOwnerError.staleSource
        }
        guard try metadata(for: entry) != nil else { throw MacReceiverDeliverySourceOwnerError.unavailable }
        try check(operation: expectedOperation)
        guard currentEntry() == entry else { throw MacReceiverDeliverySourceOwnerError.staleSource }
        try check(operation: expectedOperation)
        let receipt = MacDeviceReceiverUseReceipt(owner: identity, command: UUID())
        intent = receipt
        return receipt
    }

    /// An obsolete failed registration cannot cancel a newer user command on this owner.
    @discardableResult
    func cancel(_ receipt: MacDeviceReceiverUseReceipt) -> UUID? {
        guard receipt.owner == identity, intent == receipt else { return nil }
        return invalidateIntent()
    }

    func isCurrentCancellation(_ expected: UUID) -> Bool {
        do { try check(operation: expected); return intent == nil }
        catch { return false }
    }

    func isCurrentUserRouteUse(_ receipt: MacDeviceReceiverUseReceipt) -> Bool {
        guard receipt.owner == identity, intent == receipt else { return false }
        let expectedOperation = operation
        do { try check(operation: expectedOperation); return intent == receipt }
        catch { return false }
    }

    func retire() {
        isRetired = true
        _ = invalidateIntent()
    }

    private func invalidateIntent() -> UUID {
        let expected = UUID()
        operation = expected
        intent = nil
        admissionStorage?.retire()
        return expected
    }

    /// Complete canonical metadata may be known even while bytes are missing or removed.
    /// Projection does no Store visit, pathname access, speculative pin or Client call.
    func metadata(for entry: QueueEntry) throws -> ReceiverDeliveryMetadata? {
        let expectedOperation = operation
        try check(operation: expectedOperation)
        let record = currentRecord(entry.track.id)
        try check(operation: expectedOperation)
        guard let record, record.id.libraryID == context.library, record.isValid,
              record.track == entry.track else { return nil }
        let content = try VerifiedOriginalContentID(sha256: record.originalSHA256, bytes: record.bytes)
        let recording = try ListeningRecordingReference(recordingID: .device(record.id),
            representation: .deviceOriginal(evidence: .originalContent(content)))
        return try ReceiverDeliveryMetadata(entry: entry, recording: recording,
            context: .device(context.library), ownerLifetimeID: expectedOperation)
    }

    func isCurrent(_ metadata: ReceiverDeliveryMetadata) -> Bool {
        guard let expectedIntent = intent, expectedIntent.owner == identity,
              metadata.ownerLifetimeID == operation else { return false }
        let expectedOperation = operation
        do {
            try check(operation: expectedOperation)
            guard let actual = try self.metadata(for: metadata.entry), actual == metadata else { return false }
            try check(operation: expectedOperation)
            return intent == expectedIntent
        } catch { return false }
    }

    /// ONE fresh Store receipt is immediately bound to its own acquisition release callback.
    /// Reader4, not this helper or the pathname, subsequently proves the opened bytes and drain.
    func acquireOriginal(for metadata: ReceiverDeliveryMetadata) async throws -> ReceiverDeliveryOriginal? {
        try Task.checkCancellation()
        guard isCurrent(metadata), case .device(let recording) = metadata.recording.recordingID,
              case .originalContent(let content) = metadata.recording.representation.evidence else {
            throw MacReceiverDeliverySourceOwnerError.unavailable
        }
        let expectedOperation = operation
        let selected = currentRecord(metadata.entry.track.id)
        guard isCurrent(metadata), selected?.id == recording, selected?.availability == .ready else {
            throw MacReceiverDeliverySourceOwnerError.originalUnavailable
        }
        let reference: (receipt: ReceiverDeliveryLease, url: URL)?
        do {
            reference = try await Self.acquireReference(in: store,
                selection: .device(recording: recording, expectedContent: content))
        } catch {
            if error as? MacReceiverDeliverySourceOwnerError == .releaseUnavailable { lastReleaseFailure = error }
            try checkCurrent(metadata, operation: expectedOperation)
            if error is CancellationError { throw CancellationError() }
            if error as? MacReceiverDeliverySourceOwnerError == .releaseUnavailable { throw error }
            throw MacReceiverDeliverySourceOwnerError.originalUnavailable
        }
        guard let reference else {
            try checkCurrent(metadata, operation: expectedOperation)
            return nil
        }
        // No suspension or callback lies between the actor's transfer and acquisition custody.
        let receipt = reference.receipt
        let acquisition = PlaybackSourceAcquisition(source: .local(reference.url), release: { [store] in
            guard try await store.releaseReceiverDeliveryLease(receipt) else {
                throw MacReceiverDeliverySourceOwnerError.releaseUnavailable
            }
        })
        do {
            try checkCurrent(metadata, operation: expectedOperation)
            guard receipt.recording == .device(recording), receipt.expectedContent == content else {
                throw MacReceiverDeliverySourceOwnerError.originalUnavailable
            }
            return .init(acquisition: acquisition, content: content)
        } catch {
            let originalError = error
            var cleanupError: (any Error)?
            do { try await acquisition.close() }
            catch { cleanupError = error; lastReleaseFailure = error }
            try checkCurrent(metadata, operation: expectedOperation)
            if let cleanupError { throw cleanupError }
            throw originalError
        }
    }

    /// Both synchronous Store calls run in one actor turn. A failed URL lookup consumes the
    /// unused receipt there; a returned receipt has no intervening suspension before custody.
    private static func acquireReference(in store: isolated LibraryStore,
        selection: ReceiverOriginalSelection) throws -> (receipt: ReceiverDeliveryLease, url: URL)? {
        let acquired: ReceiverDeliveryLease?
        do { acquired = try store.acquireReceiverDeliveryLease(for: selection) }
        catch ReceiverDeliveryLeaseError.collectionFailed {
            // Store already consumed its receipt while unwinding a cancelled acquire.
            throw MacReceiverDeliverySourceOwnerError.releaseUnavailable
        }
        guard let receipt = acquired else { return nil }
        do { return (receipt, try store.receiverDeliveryURL(for: receipt)) }
        catch {
            let lookupError = error
            do {
                guard try store.releaseReceiverDeliveryLease(receipt) else {
                    throw MacReceiverDeliverySourceOwnerError.releaseUnavailable
                }
            } catch { throw MacReceiverDeliverySourceOwnerError.releaseUnavailable }
            throw lookupError
        }
    }

    private func check(operation expected: UUID) throws {
        let actualContext = currentContext()
        guard !isRetired, expected == operation, actualContext == context,
              ObjectIdentifier(store) == context.store else {
            throw MacReceiverDeliverySourceOwnerError.staleSource
        }
    }

    private func checkCurrent(_ metadata: ReceiverDeliveryMetadata, operation expected: UUID) throws {
        try Task.checkCancellation()
        try check(operation: expected)
        guard isCurrent(metadata) else { throw MacReceiverDeliverySourceOwnerError.staleSource }
    }

    /// The ordinary Model consumes this exact branch, so offline policy precedes Client access.
    static func resolveRetainedOrStreamed(_ entry: QueueEntry,
        retained: @MainActor @Sendable () async throws -> PlaybackSource?,
        streamed: @MainActor @Sendable () async throws -> PlaybackSource) async throws -> PlaybackSource {
        try Task.checkCancellation()
        if let source = try await retained() {
            try Task.checkCancellation()
            if entry.playbackPolicy == .downloadedOnly {
                guard case .local(let url) = source, url.isFileURL else {
                    throw PlaybackSourceResolutionError.downloadedOnlyRequiresLocalFile
                }
            }
            return source
        }
        try Task.checkCancellation()
        guard entry.playbackPolicy == .automatic else {
            throw PlaybackSourceResolutionError.downloadedOnlyRequiresLocalFile
        }
        let source = try await streamed()
        try Task.checkCancellation()
        return source
    }
}
