import Foundation

/// A fixed request boundary, never a URL, path or provider identifier.
public enum PlexDiagnosticStage: Sendable, Equatable {
    case homeDirectory, homeSwitch, homeVerification, resources, serverIdentity, serverRead
}

/// The authority class contacted, without its address or credential.
public enum PlexDiagnosticOriginKind: Sendable, Equatable {
    case plexHome, plexAccount, plexServer
}

/// Whether this boundary's existing schema validation completed.
public enum PlexDiagnosticSchema: Sendable, Equatable {
    case notChecked, accepted, rejected
}

/// The result of an existing explicit identity comparison, without either identity.
public enum PlexDiagnosticIdentity: Sendable, Equatable {
    case notChecked, matched, mismatched
}

/// A fixed boundary outcome; acceptance does not grant playback or offline rights.
public enum PlexDiagnosticDisposition: Sendable, Equatable {
    case accepted, httpRejected, schemaRejected, identityMismatch
    case transportFailed, unsafeOrigin, cancelled, unavailable
}

/// An immutable, memory-only observation with no provider or personal identifiers.
/// It deliberately has no serialization, free-form text or credential fields.
public struct PlexDiagnosticReceipt: Sendable, Equatable {
    /// Generated locally for one operation, shared by its nested boundaries.
    public let operationID: UUID
    /// One-based append order within that operation, including evicted observations.
    public let ordinal: UInt64
    /// The fixed boundary observed.
    public let stage: PlexDiagnosticStage
    /// The fixed class of remote authority.
    public let originKind: PlexDiagnosticOriginKind
    /// An actual HTTPResult status in 100...599, or nil when none is available.
    /// A transport rejection before HTTPResult never fabricates a redirect status.
    public let status: Int?
    /// Schema validation facts available at this boundary only.
    public let schema: PlexDiagnosticSchema
    /// Explicit comparison facts available at this boundary only.
    public let identity: PlexDiagnosticIdentity
    /// The boundary outcome, not an overall authentication or playback verdict.
    public let disposition: PlexDiagnosticDisposition
}

// Owned by PlexClient's actor. No callbacks, persistence, logging or extra tasks.
struct PlexDiagnosticJournal {
    private(set) var receipts: [PlexDiagnosticReceipt] = []
    private(set) var revision = UUID()

    mutating func append(_ receipt: PlexDiagnosticReceipt) {
        if receipts.count == 64 { receipts.removeFirst() }
        receipts.append(receipt)
    }

    mutating func reset() {
        receipts.removeAll(keepingCapacity: true)
        revision = UUID()
    }
}
