import Foundation
import RevAMPedDomain

/// Complete per-occurrence facts. Construction reuses the receiver's structural validator;
/// it grants neither receiver use, offline access nor permission to open the media.
public struct ReceiverDeliveryMetadata: Equatable, Sendable, CustomReflectable {
    let occurrence: NetworkReceiverOccurrence
    public var entry: QueueEntry { occurrence.entry }
    public var recording: ListeningRecordingReference { occurrence.recording }
    public var context: MusicLibraryContext { occurrence.owner.context }
    public var principal: PlexListeningPrincipal? { occurrence.owner.principal }
    public var ownerLifetimeID: UUID { occurrence.owner.lifetimeID }

    public init(entry: QueueEntry, recording: ListeningRecordingReference,
                context: MusicLibraryContext, principal: PlexListeningPrincipal? = nil,
                ownerLifetimeID: UUID) throws {
        do {
            occurrence = try .init(entry: entry, recording: recording,
                owner: .init(context: context, principal: principal, lifetimeID: ownerLifetimeID))
        } catch { throw ReceiverMediaDeliveryAdmissionError.invalidMetadata }
    }
    public var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}

/// A genuine fresh reference from the registered native source owner. The content value is
/// a declaration; the existing Original reader verifies all bytes on its opened descriptor.
@MainActor
public struct ReceiverDeliveryOriginal {
    public let acquisition: PlaybackSourceAcquisition
    public let content: VerifiedOriginalContentID
    public init(acquisition: PlaybackSourceAcquisition, content: VerifiedOriginalContentID) {
        self.acquisition = acquisition; self.content = content
    }
}

/// Safe failures never include a media URL, hash, credential or underlying filesystem error.
public enum ReceiverMediaDeliveryAdmissionError: Error, Equatable, Sendable, LocalizedError {
    case invalidMetadata, unavailable, staleOwner, capacity, requiresFreshOriginal, preparationFailed, retirementFailed
    public var errorDescription: String? {
        switch self {
        case .invalidMetadata: "The occurrence's source identity is unavailable."
        case .unavailable: "This source owner has not authorized receiver use of this Original."
        case .staleOwner: "The source or receiver changed. Retry the current selection."
        case .capacity: "Previous receiver media is still draining. Wait before retrying."
        case .requiresFreshOriginal: "An independently acquired, verified Original is required."
        case .preparationFailed: "The authorized Original could not be prepared."
        case .retirementFailed: "Media retirement could not be confirmed. Its protection is retained where required."
        }
    }
}

/// Native-facing callbacks composed into the existing sole controller/producer. Metadata is
/// separate from the owner's real permission callback. There is no public offer-ID read API.
/// The existing acquisition owns its borrower, descriptor drain and once-only storage release.
@MainActor
public final class ReceiverMediaDeliveryAdmission {
    public typealias Metadata = @MainActor @Sendable (QueueEntry) throws -> ReceiverDeliveryMetadata?
    public typealias AcquireOriginal = @MainActor @Sendable (ReceiverDeliveryMetadata) async throws -> ReceiverDeliveryOriginal?
    public typealias IsCurrent = @MainActor @Sendable (ReceiverDeliveryMetadata) -> Bool
    private let metadata: Metadata
    private let acquireOriginal: AcquireOriginal
    private let isCurrent: IsCurrent
    private let openReader: @MainActor @Sendable (ReceiverDeliveryOriginal) async throws -> PlaybackOriginalByteReader
    private var generation = UUID()
    private var registration = UUID()
    private var admissionID: UUID?
    private var admissionTask: Task<NetworkReceiverMediaOffer?, any Error>?
    private var cleanupTask: Task<Void, Never>?
    private var bindings: [UUID: Binding] = [:]
    public var residentBindingCount: Int { bindings.count }
    public var isAdmissionInFlight: Bool { admissionTask != nil }
    public private(set) var lastRetirementError: ReceiverMediaDeliveryAdmissionError?

    private struct Binding {
        let metadata: ReceiverDeliveryMetadata
        let acquisition: PlaybackSourceAcquisition
        var reader: PlaybackOriginalByteReader?
        var retiring = false
    }

    public convenience init(metadata: @escaping Metadata, acquireOriginal: @escaping AcquireOriginal,
                            isCurrent: @escaping IsCurrent) {
        self.init(metadata: metadata, acquireOriginal: acquireOriginal, isCurrent: isCurrent,
                  openReader: { try await $0.acquisition.openOriginalReader(expectedContent: $0.content) })
    }

    /// Tests inject the genuine existing reader factory with finite actual FD IO hooks only.
    init(metadata: @escaping Metadata, acquireOriginal: @escaping AcquireOriginal,
         isCurrent: @escaping IsCurrent,
         openReader: @escaping @MainActor @Sendable (ReceiverDeliveryOriginal) async throws -> PlaybackOriginalByteReader) {
        self.metadata = metadata; self.acquireOriginal = acquireOriginal
        self.isCurrent = isCurrent; self.openReader = openReader
    }

    /// Invalidate active admission before signalling existing borrowers. Cancellation is not
    /// a drain witness: outstanding preparation and bindings continue occupying bounded slots.
    public func retire() {
        generation = UUID(); admissionID = nil
        admissionTask?.cancel()
        let ids = Array(bindings.keys)
        for id in ids { bindings[id]?.retiring = true }
        let readers = ids.compactMap { bindings[$0]?.reader }
        for reader in readers { reader.retire() }
        startCleanup()
    }

    /// Wait for real acquisition/reader retirement. A terminal collection failure is observable
    /// and never replays release; unconfirmed byte drain continues to refuse replacement.
    public func retireAndDrain() async throws {
        retire()
        if let cleanupTask { await cleanupTask.value }
        try Task.checkCancellation()
        guard isDrained, lastRetirementError == nil else {
            throw ReceiverMediaDeliveryAdmissionError.retirementFailed
        }
    }

    /// The sole producer retains a departing registration until this is true. Replacing an
    /// adapter therefore cannot bypass the two-binding limit with a new empty instance.
    private var isDrained: Bool { bindings.isEmpty && admissionTask == nil && cleanupTask == nil }

    func makeRegistration() -> NetworkReceiverSourceRegistration {
        let token = UUID()
        registration = token
        retire()
        return .init(metadata: { [self] entry in
            guard registration == token else { return nil }
            let epoch = generation
            let value: ReceiverDeliveryMetadata?
            do { value = try metadata(entry) }
            catch {
                guard registration == token, generation == epoch else { throw ReceiverMediaDeliveryAdmissionError.staleOwner }
                throw ReceiverMediaDeliveryAdmissionError.unavailable
            }
            guard registration == token, generation == epoch, value?.entry == entry else { return nil }
            return value?.occurrence
        }, admit: { _ in
            // A callback without the original producer stamp cannot admit media.
            throw ReceiverMediaDeliveryAdmissionError.staleOwner
        }, isCurrent: { [self] occurrence, offer in
            guard registration == token else { return false }
            let epoch = generation
            guard let value = try? metadata(occurrence.entry), value.occurrence == occurrence,
                  registration == token, generation == epoch else { return false }
            // Full-queue metadata projection never asks permission or acquires future media.
            guard let offer else { return true }
            guard let binding = bindings[offer.offerID], binding.metadata == value, !binding.retiring,
                  binding.reader?.state == .consumed else { return false }
            let permitted = isCurrent(value)
            return permitted && registration == token && generation == epoch
                && bindings[offer.offerID]?.reader?.state == .consumed
        }, admitCaptured: { [self] occurrence, captureIsCurrent in
            try await admit(occurrence, registration: token, captureIsCurrent: captureIsCurrent)
        }, retire: { [self] in
            guard registration == token else { return }
            retire()
        }, isDrained: { [self] in isDrained })
    }

    private func admit(_ occurrence: NetworkReceiverOccurrence, registration token: UUID,
                       captureIsCurrent: @escaping @MainActor @Sendable () -> Bool) async throws -> NetworkReceiverMediaOffer? {
        guard registration == token, captureIsCurrent() else { throw ReceiverMediaDeliveryAdmissionError.staleOwner }
        if let cleanupTask { await cleanupTask.value }
        try Task.checkCancellation()
        guard registration == token, captureIsCurrent(), admissionTask == nil else {
            throw ReceiverMediaDeliveryAdmissionError.staleOwner
        }
        guard bindings.count < 2 else { throw ReceiverMediaDeliveryAdmissionError.capacity }
        let epoch = generation, id = UUID()
        admissionID = id
        let task = Task<NetworkReceiverMediaOffer?, any Error> { @MainActor [self] in
            try await acquire(occurrence, token: token, epoch: epoch, id: id, captureIsCurrent: captureIsCurrent)
        }
        admissionTask = task
        defer {
            if admissionID == id { admissionID = nil }
            // No newer task is admitted until this physical outstanding task returns.
            admissionTask = nil
        }
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    }

    private func acquire(_ occurrence: NetworkReceiverOccurrence, token: UUID, epoch: UUID, id: UUID,
                         captureIsCurrent: @escaping @MainActor @Sendable () -> Bool) async throws -> NetworkReceiverMediaOffer? {
        func check() throws {
            try Task.checkCancellation()
            guard registration == token, generation == epoch, admissionID == id, captureIsCurrent() else {
                throw ReceiverMediaDeliveryAdmissionError.staleOwner
            }
        }
        try check()
        let value: ReceiverDeliveryMetadata?
        do { value = try metadata(occurrence.entry) }
        catch { try check(); throw ReceiverMediaDeliveryAdmissionError.unavailable }
        try check()
        guard let value, value.occurrence == occurrence else { throw ReceiverMediaDeliveryAdmissionError.invalidMetadata }
        let permitted = isCurrent(value)
        try check()
        guard permitted else { throw ReceiverMediaDeliveryAdmissionError.unavailable }
        guard case .originalContent(let expected) = value.recording.representation.evidence,
              value.recording.representation.kind != .plexEncoded,
              value.recording.representation.partID.map({ part in value.entry.track.parts.contains { $0.id == part } }) ?? true else {
            throw ReceiverMediaDeliveryAdmissionError.requiresFreshOriginal
        }
        let original: ReceiverDeliveryOriginal?
        do { original = try await acquireOriginal(value) }
        catch { try check(); throw ReceiverMediaDeliveryAdmissionError.unavailable }
        // A newly returned unused reference must be closed on stale success. Never close
        // a duplicate/foreign consumed handle whose original consumer owns retirement.
        guard let original else { try check(); throw ReceiverMediaDeliveryAdmissionError.unavailable }
        guard original.acquisition.state == .available, original.acquisition.isManaged,
              !bindings.values.contains(where: { $0.acquisition.id == original.acquisition.id }) else {
            try check(); throw ReceiverMediaDeliveryAdmissionError.requiresFreshOriginal
        }
        let offerID = UUID()
        bindings[offerID] = .init(metadata: value, acquisition: original.acquisition)
        do {
            try check()
            guard original.content == expected else { throw ReceiverMediaDeliveryAdmissionError.requiresFreshOriginal }
            let stillPermitted = isCurrent(value)
            try check()
            guard stillPermitted else { throw ReceiverMediaDeliveryAdmissionError.unavailable }
            let reader = try await openReader(original)
            bindings[offerID]?.reader = reader
            try check()
            let current = isCurrent(value)
            try check()
            guard current, reader.content == expected, reader.id == original.acquisition.id else {
                throw ReceiverMediaDeliveryAdmissionError.unavailable
            }
            return .init(occurrence: occurrence, offerID: offerID)
        } catch {
            bindings[offerID]?.retiring = true
            await closeBinding(offerID)
            try check()
            if let safe = error as? ReceiverMediaDeliveryAdmissionError { throw safe }
            throw ReceiverMediaDeliveryAdmissionError.preparationFailed
        }
    }

    private func startCleanup() {
        guard cleanupTask == nil,
              admissionTask != nil || bindings.values.contains(where: { $0.retiring }) else { return }
        cleanupTask = Task { @MainActor [self] in
            // The factory owns its claimed borrower during held hash preparation.
            // Waiting for it is mandatory before treating a cancelled reservation as free.
            if let admissionTask { _ = await admissionTask.result }
            let ids = bindings.filter { $0.value.retiring }.map(\.key)
            for id in ids { await closeBinding(id) }
            cleanupTask = nil
        }
    }

    private func closeBinding(_ id: UUID) async {
        guard let binding = bindings[id], binding.retiring else { return }
        binding.reader?.retire()
        do {
            if let reader = binding.reader { try await reader.close() }
            else if binding.acquisition.state == .available { try await binding.acquisition.close() }
            // A failed reader factory already awaited its original claimed close. Do not
            // replay a consumed reference through unused-close or another consumer.
        } catch { lastRetirementError = .retirementFailed }
        if binding.acquisition.isByteDrainComplete {
            bindings.removeValue(forKey: id)
        } else {
            lastRetirementError = .retirementFailed
        }
    }
}
