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
    private(set) var snapshotID = UUID()

    var snapshot: PlexConnectionChecks { .init(id: snapshotID, receipts: receipts) }

    mutating func append(_ receipt: PlexDiagnosticReceipt) {
        if receipts.count == 64 { receipts.removeFirst() }
        receipts.append(receipt)
        snapshotID = UUID()
    }

    mutating func reset() {
        receipts.removeAll(keepingCapacity: true)
        revision = UUID()
        snapshotID = UUID()
    }
}

/// Bounded, memory-only detail for Connected Services. No serialization, clock,
/// listening metadata, server names, URLs, payloads or account identifiers.
public struct PlexConnectionChecks: Sendable, Equatable, Identifiable, CustomReflectable, CustomStringConvertible {
    public struct Operation: Sendable, Equatable, Identifiable {
        public let id: UUID
        public let steps: [PlexDiagnosticReceipt]
        public var startsMidway: Bool { (steps.first?.ordinal ?? 1) > 1 }

        /// Describe only the last observed boundary. Library access still
        /// depends on the selected listener, server and requested item.
        public var guidance: String? {
            guard let last = steps.last else { return nil }
            switch last.disposition {
            case .accepted, .cancelled:
                return nil
            case .identityMismatch:
                return "The identity did not match. Check your selected profile and server."
            case .schemaRejected:
                return "Plex returned an unexpected response. Refresh the connection and try again."
            case .unsafeOrigin:
                return "A secure connection could not be verified. Check the server’s secure connection settings."
            case .transportFailed, .unavailable:
                return "Check your connection and whether the server is available, then try again."
            case .httpRejected:
                if last.stage == .homeVerification {
                    return "Plex could not confirm this listener. The profile remains locked."
                }
                switch last.status {
                case 401, 498: return "Access was declined. Reconnect in Connected Services."
                case 403: return "Plex denied this request. Check the selected profile’s access."
                case 429: return "Plex asked for fewer requests. Wait a little before trying again."
                default: return "Plex declined this request. Check the connection before trying again."
                }
            }
        }
    }

    public let id: UUID
    public let operations: [Operation]
    public let stepCount: Int
    public var description: String { "PlexConnectionChecks(memory only)" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    init(id: UUID, receipts: [PlexDiagnosticReceipt]) {
        self.id = id
        // Completion order can interleave. Preserve each operation's original
        // order while placing the most recently observed operation first.
        let retained = receipts.suffix(64)
        stepCount = retained.count
        let groups = Dictionary(grouping: retained, by: \.operationID)
        var seen = Set<UUID>()
        operations = retained.reversed().compactMap { receipt in
            guard seen.insert(receipt.operationID).inserted, let steps = groups[receipt.operationID] else { return nil }
            return Operation(id: receipt.operationID, steps: steps)
        }
    }
}

public extension PlexDiagnosticReceipt {
    var checkName: String {
        switch stage {
        case .homeDirectory: "Load profiles"
        case .homeSwitch: "Select profile"
        case .homeVerification: "Verify listener"
        case .resources: "Find servers"
        case .serverIdentity: "Check server identity"
        case .serverRead: "Read from server"
        }
    }

    var outcome: String {
        switch disposition {
        case .accepted: "Accepted"
        case .httpRejected: "Declined"
        case .schemaRejected: "Unexpected response"
        case .identityMismatch: "Identity mismatch"
        case .transportFailed: "Connection failed"
        case .unsafeOrigin: "Unverified address"
        case .cancelled: "Cancelled"
        case .unavailable: "Unavailable"
        }
    }
}
