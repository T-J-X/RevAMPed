import Foundation
import Observation
import RevAMPedDomain

/// A fresh, independently owned media reference returned for one queue occurrence.
/// The release callback must release exactly this acquisition's reference, never a
/// previous/current global reference. Native producers own any Store-specific errors.
@MainActor @Observable
public final class PlaybackSourceAcquisition {
    /// Independent acquisition identity; never a recording or shared artifact identity.
    public nonisolated let id = UUID()
    /// Ephemeral resolved source. This value is never included in queue persistence.
    public nonisolated let source: PlaybackSource
    /// Set only after the Store has admitted the exact typed occurrence.
    public nonisolated let listeningReference: ListeningRecordingReference?
    /// Evidence for the descriptor that will supply bytes. A device or
    /// retained recording can have this proof without a personal queue.
    nonisolated let expectedOriginal: VerifiedOriginalContentID?
    /// Terminal release status remains observable even when the controller retires it.
    public private(set) var state: PlaybackSourceAcquisitionState = .available
    /// A failed release is retained and never automatically retried.
    public private(set) var releaseFailure: (any Error)?
    @ObservationIgnored private let release: (@Sendable () async throws -> Void)?
    @ObservationIgnored private var receipt: UUID?
    @ObservationIgnored private var borrower: (any PlaybackSourceByteBorrower)?
    @ObservationIgnored private var closeTask: Task<Result<Void, any Error>, Never>?
    @ObservationIgnored private(set) var isByteDrainComplete = false

    /// Creates one managed reference. Use a new instance for every genuine acquire.
    public init(source: PlaybackSource, listeningReference: ListeningRecordingReference? = nil,
                release: @escaping @Sendable () async throws -> Void) {
        self.source = source
        self.listeningReference = listeningReference
        if case .originalContent(let content) = listeningReference?.representation.evidence {
            expectedOriginal = content
        } else {
            expectedOriginal = nil
        }
        self.release = release
    }

    /// Only for a local original already authorized and pinned by its owner.
    /// Verify again on open. The path can change between those actor turns.
    public init(localFile url: URL, expectedOriginal: VerifiedOriginalContentID,
                release: @escaping @Sendable () async throws -> Void) {
        source = .local(url)
        listeningReference = nil
        self.expectedOriginal = expectedOriginal
        self.release = release
    }

    private init(unmanaged source: PlaybackSource) {
        self.source = source
        listeningReference = nil
        expectedOriginal = nil
        release = nil
    }

    var isManaged: Bool { release != nil }
    func holdsManagedClaim(_ claim: PlaybackSourceClaim) -> Bool {
        claim.acquisition === self && isManaged && state == .consumed && receipt == claim.receipt
    }
    /// Release may fail *after* the borrower drained. Keep the failure for
    /// the caller, but that completed drain no longer consumes byte capacity.
    fileprivate func completedRetirement(of claim: PlaybackSourceClaim) -> Bool {
        claim.acquisition === self && claim.receipt == receipt && isByteDrainComplete
            && (state == .released || state == .releaseFailed)
    }

    static func unmanaged(_ source: PlaybackSource) -> PlaybackSourceAcquisition { .init(unmanaged: source) }

    /// Closes an unused reference, or awaits its already started close. A consumed
    /// reference belongs to its first consumer and cannot be closed by a later caller.
    public func close() async throws {
        guard receipt == nil else { throw PlaybackSourceAcquisitionError.alreadyConsumed }
        beginRetirement()
        try await finishClosing().get()
    }

    /// Consumes this managed local acquisition once and verifies its entire
    /// Original on the same opened descriptor used by the bounded byte reader.
    /// Expected content is not Store, Home, offline or receiver authorization.
    public func openOriginalReader(expectedContent: VerifiedOriginalContentID) async throws -> PlaybackOriginalByteReader {
        try await openOriginalReader(expectedContent: expectedContent, loader: ManagedLocalMediaLoader())
    }

    /// Internal fixtures inject only the genuine loader's finite IO hooks.
    func openOriginalReader(expectedContent: VerifiedOriginalContentID,
                            loader: ManagedLocalMediaLoader) async throws -> PlaybackOriginalByteReader {
        let originalClaim = try claim()
        do {
            try Task.checkCancellation()
            guard isManaged, case .local(let url) = source,
                  expectedOriginal == expectedContent || (expectedOriginal == nil && listeningReference == nil) else {
                throw PlaybackOriginalByteReaderError.requiresManagedLocalAcquisition
            }
            try register(loader, receipt: originalClaim.receipt)
            try await loader.prepare(fileURL: url, expectedContent: expectedContent)
            try Task.checkCancellation()
            guard receipt == originalClaim.receipt, state == .consumed else { throw PlaybackSourceAcquisitionError.retired }
            return PlaybackOriginalByteReader(claim: originalClaim, loader: loader, content: expectedContent)
        } catch {
            let preparationFailure = error
            // The original claim owns the already registered real borrower.
            // Await the existing drain and once-only release even on cancellation.
            try await close(receipt: originalClaim.receipt).get()
            throw preparationFailure
        }
    }

    func claim() throws -> PlaybackSourceClaim {
        guard state == .available, receipt == nil else { throw PlaybackSourceAcquisitionError.alreadyConsumed }
        let token = UUID()
        receipt = token
        state = .consumed
        return .init(acquisition: self, receipt: token)
    }

    func register(_ borrower: any PlaybackSourceByteBorrower, receipt: UUID) throws {
        guard self.receipt == receipt, state == .consumed, self.borrower == nil else {
            borrower.retire()
            throw PlaybackSourceAcquisitionError.retired
        }
        // The actual loader is strongly owned before its preparation can suspend.
        self.borrower = borrower
    }

    func beginRetirement(receipt: UUID) {
        guard self.receipt == receipt else { return }
        beginRetirement()
    }

    func close(receipt: UUID) async -> Result<Void, any Error> {
        guard self.receipt == receipt else { return .failure(PlaybackSourceAcquisitionError.alreadyConsumed) }
        beginRetirement()
        return await finishClosing()
    }

    private func beginRetirement() {
        guard state == .available || state == .consumed else { return }
        state = .retiring
        borrower?.retire()
    }

    private func finishClosing() async -> Result<Void, any Error> {
        if let closeTask { return await closeTask.value }
        let task = Task { @MainActor [self] in
            do { try await borrower?.retireAndDrain() }
            catch {
                // An unconfirmed FD close cannot authorize storage release. Retain
                // the borrower and bounded retired slot instead of leaking new slots.
                releaseFailure = error
                state = .releaseFailed
                return Result<Void, any Error>.failure(error)
            }
            isByteDrainComplete = true
            // The callback can decrement a Store reference and then throw during
            // collection. Record that terminal failure; never repeat the decrement.
            do {
                try await release?()
                state = .released
                borrower = nil
                return Result<Void, any Error>.success(())
            } catch {
                releaseFailure = error
                state = .releaseFailed
                borrower = nil
                return .failure(error)
            }
        }
        closeTask = task
        return await task.value
    }
}

/// Observable state of one reference, independent of audible/native output state.
public enum PlaybackSourceAcquisitionState: String, Sendable {
    case available, consumed, retiring, released, releaseFailed
}

/// Safe acquisition failures contain no file paths or authorization details.
public enum PlaybackSourceAcquisitionError: Error, Equatable, Sendable, LocalizedError {
    case alreadyConsumed, retired, invalidLocalFile, changedLocalFile, invalidRange, tooManyRequests, readFailed
    public var errorDescription: String? {
        switch self {
        case .alreadyConsumed: "This media reference has already been used. Acquire a new reference and retry."
        case .retired: "This media reference is no longer active."
        case .invalidLocalFile: "The managed media file is unavailable or is not a regular file."
        case .changedLocalFile: "The managed media file changed. Verify the original and retry."
        case .invalidRange: "The requested media range is invalid."
        case .tooManyRequests: "Too many media reads are pending. Retry this representation."
        case .readFailed: "The managed media bytes could not be read."
        }
    }
}

/// Resolves one independent reference, retaining exact occurrence and source policy.
public typealias PlaybackQueueEntryAcquisitionResolver = @Sendable (QueueEntry) async throws -> PlaybackSourceAcquisition

@MainActor
protocol PlaybackSourceByteBorrower: AnyObject {
    func retire()
    func retireAndDrain() async throws
}

struct PlaybackSourceClaim: Sendable {
    let acquisition: PlaybackSourceAcquisition
    let receipt: UUID
}

/// The actual controller's source owner. Tests exercise this same bounded handoff
/// without creating an AVPlayer, asset, loading request or output session.
@MainActor
final class PlaybackSourceLifecycle {
    private(set) var contextID = UUID()
    private(set) var active: PlaybackSourceClaim?
    private(set) var retired: PlaybackSourceClaim?
    private(set) var lastReleaseFailure: (any Error)?
    private var activeIsRetiring = false
    private var cleanupTask: Task<Void, Never>?

    func retireCurrent() {
        contextID = UUID()
        if let active {
            active.acquisition.beginRetirement(receipt: active.receipt)
            activeIsRetiring = true
            if retired == nil {
                retired = active
                self.active = nil
                activeIsRetiring = false
            }
        }
        startCleanup()
    }

    func retire(_ claim: PlaybackSourceClaim) {
        guard active?.receipt == claim.receipt else { return }
        retireCurrent()
    }

    func waitUntilAvailable(context: UUID) async throws {
        while let cleanupTask {
            await cleanupTask.value
            try Task.checkCancellation()
            guard contextID == context else { throw CancellationError() }
        }
        try Task.checkCancellation()
        guard contextID == context, active == nil, retired == nil else { throw CancellationError() }
    }

    /// Join a claim already detached by its owner. A later command can
    /// change the context (or attach a new source) without undoing its drain.
    /// This wait cannot admit a resolver, initiate a close or release storage.
    func waitForRetirement(of claim: PlaybackSourceClaim) async throws {
        if retired?.receipt == claim.receipt || (activeIsRetiring && active?.receipt == claim.receipt) {
            await cleanupTask?.value
        }
        try Task.checkCancellation()
        guard claim.acquisition.completedRetirement(of: claim) else {
            throw claim.acquisition.releaseFailure ?? CancellationError()
        }
    }

    /// Admission and registration happen before the real resource factory suspends.
    func prepare<Value>(ticket: PlaybackSourceResolutionTicket, using resolver: PlaybackSourceResolver,
                        currentTicket: @MainActor () -> PlaybackSourceResolutionTicket?,
                        body: @MainActor (PlaybackSourceClaim) async throws -> Value) async throws -> (PlaybackSourceClaim, Value) {
        let context = contextID
        try await waitUntilAvailable(context: context)
        let acquisition = try await PlaybackSourceResolutionPolicy.acquire(
            ticket: ticket, using: resolver, onReleaseFailure: { self.lastReleaseFailure = $0 },
            currentTicket: currentTicket)
        var admitted: PlaybackSourceClaim?
        do {
            try Task.checkCancellation()
            guard contextID == context, currentTicket() == ticket, active == nil else { throw CancellationError() }
            let claim = try acquisition.claim()
            active = claim
            admitted = claim
            let value = try await body(claim)
            try Task.checkCancellation()
            guard contextID == context, currentTicket() == ticket,
                  active?.receipt == claim.receipt, !activeIsRetiring else { throw CancellationError() }
            return (claim, value)
        } catch {
            if let admitted { retire(admitted) }
            else if acquisition.state == .available {
                // close() records terminal release errors on the returned handle.
                do { try await acquisition.close() } catch { lastReleaseFailure = error }
            }
            throw error
        }
    }

    private func startCleanup() {
        guard cleanupTask == nil, retired != nil || activeIsRetiring else { return }
        cleanupTask = Task { @MainActor [self] in
            while true {
                if retired == nil, activeIsRetiring {
                    retired = active
                    active = nil
                    activeIsRetiring = false
                }
                guard let claim = retired else { break }
                let result = await claim.acquisition.close(receipt: claim.receipt)
                if case .failure(let error) = result { lastReleaseFailure = error }
                guard claim.acquisition.isByteDrainComplete else { break }
                if retired?.receipt == claim.receipt { retired = nil }
            }
            cleanupTask = nil
        }
    }
}
