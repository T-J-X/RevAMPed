import Foundation
import RevAMPedDomain

/// A bounded reader for one consumed acquisition and its verified opened Original.
/// This is byte evidence only; it does not grant Store, Home or receiver permission.
/// Close this reader on every terminal path. Its existing acquisition owns release.
@MainActor
public final class PlaybackOriginalByteReader: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Identity of the one acquisition, never a shared recording or artifact identity.
    public nonisolated let id: UUID
    /// Entire content verified on the opened FD during preparation, not a permission.
    public nonisolated let content: VerifiedOriginalContentID
    /// Existing acquisition state; there is no independent reader lifecycle.
    public var state: PlaybackSourceAcquisitionState { claim.acquisition.state }
    private let claim: PlaybackSourceClaim
    private let loader: ManagedLocalMediaLoader

    /// Internal only: the factory claims and registers the real borrower first.
    init(claim: PlaybackSourceClaim, loader: ManagedLocalMediaLoader, content: VerifiedOriginalContentID) {
        self.claim = claim
        self.loader = loader
        id = claim.acquisition.id
        self.content = content
    }

    /// Returns independently copied bytes after the existing FD/retirement gates.
    /// One call is limited to 256KiB; exact EOF returns empty Data.
    public func readRange(offset: Int64, count: Int64) async throws -> Data {
        guard state == .consumed else { throw PlaybackSourceAcquisitionError.retired }
        var received: Data?
        try await loader.readRange(offset: offset, count: count,
                                   requestIsCancelled: { self.state != .consumed }) { bytes, _ in
            received = bytes
        }
        guard state == .consumed else { throw PlaybackSourceAcquisitionError.retired }
        try Task.checkCancellation()
        guard let received else { throw PlaybackSourceAcquisitionError.readFailed }
        return received
    }

    /// Stops new byte admission synchronously through the original claim.
    public func retire() { claim.acquisition.beginRetirement(receipt: claim.receipt) }

    /// Coalesces through the existing acquisition's real borrower drain and release.
    /// Failed drain retains protection; a release failure is terminal and never replayed.
    public func close() async throws { try await claim.acquisition.close(receipt: claim.receipt).get() }

    /// Redacted diagnostics never expose the operational URL or expected hash.
    public nonisolated var description: String { "PlaybackOriginalByteReader(opened Original; details redacted)" }
    public nonisolated var debugDescription: String { description }
    public nonisolated var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}

/// Safe byte-reader preparation errors contain no file paths or authorization details.
public enum PlaybackOriginalByteReaderError: Error, Equatable, Sendable, LocalizedError {
    case requiresManagedLocalAcquisition
    case contentMismatch

    public var errorDescription: String? {
        switch self {
        case .requiresManagedLocalAcquisition: "An independently managed local Original is required."
        case .contentMismatch: "The opened Original does not match the expected complete content."
        }
    }
}
