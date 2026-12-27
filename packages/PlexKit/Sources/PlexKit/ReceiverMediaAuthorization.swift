import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RevAMPedDomain
import Synchronization

/// The existing Original request policy, not permission to redistribute media.
public enum ReceiverMediaRequestPurpose: Sendable, Equatable {
    /// Requires the server's affirmative, matching direct-play decision.
    case directPlayOriginal
    /// Requests the server's download endpoint; its response still decides access.
    case downloadOriginal
}

/// An ephemeral authorization issued by one PlexClient. It exports no URL or credential.
/// Previously published bytes cannot be revoked; future reads must use the issuing Client.
public final class ReceiverMediaAuthorization: Sendable, CustomStringConvertible, CustomReflectable {
    /// The effective-person-scoped recording admitted by the Client.
    public let mediaID: MediaID
    /// The actual selected original part.
    public let partID: String
    /// The request policy checked at issuance.
    public let purpose: ReceiverMediaRequestPurpose
    /// Synchronous retirement status. This is not receiver-use or offline permission.
    public var isCurrent: Bool { lifetime.contains(epoch) && request.isCurrent }
    public var description: String { "ReceiverMediaAuthorization" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    let lifetime: ReceiverMediaLifetime
    let epoch: UUID
    let capture: ReceiverMediaCapture
    let request: AuthorizedRequest

    init(mediaID: MediaID, partID: String, purpose: ReceiverMediaRequestPurpose,
         lifetime: ReceiverMediaLifetime, epoch: UUID, capture: ReceiverMediaCapture,
         request: AuthorizedRequest) {
        self.mediaID = mediaID; self.partID = partID; self.purpose = purpose
        self.lifetime = lifetime; self.epoch = epoch; self.capture = capture; self.request = request
    }
}

/// One bounded sender-side response. These octets are not an integrity or receiver grant.
public struct ReceiverMediaResponse: Sendable {
    /// At most 256 KiB, from the same Client transport and original request.
    public let data: Data
    /// A successful whole-object or range response (200 or 206).
    public let status: Int
    /// Only entity/range headers; authentication, cookies and redirects are never exported.
    public let headers: [String: String]

    init(_ result: HTTPResult) {
        data = result.data; status = result.status
        let allowed: Set<String> = ["content-range", "content-length", "content-type", "content-encoding",
                                    "etag", "last-modified", "accept-ranges"]
        headers = result.headers.filter { allowed.contains($0.key.lowercased()) }
    }
}

// Owned by the same Client; no task, secret, transport or receiver is created here.
final class ReceiverMediaLifetime: Sendable {
    private let epoch = Mutex(UUID())
    // Internal, one-shot deterministic fixture assistance. Every public/normal path is nil.
    private let dispatchAdmissionHook = Mutex<(@Sendable () async -> Void)?>(nil)
    func holdNextDispatch(using hook: @escaping @Sendable () async -> Void) {
        dispatchAdmissionHook.withLock { $0 = hook }
    }
    func takeDispatchAdmissionHook() -> (@Sendable () async -> Void)? {
        dispatchAdmissionHook.withLock { state in
            let hook = state; state = nil; return hook
        }
    }
    func snapshot() -> UUID { epoch.withLock { $0 } }
    func retire() { epoch.withLock { $0 = UUID() } }
    func contains(_ captured: UUID) -> Bool { epoch.withLock { $0 == captured } }
    func admit(_ captured: UUID) throws {
        let admitted = epoch.withLock { $0 == captured && !Task.isCancelled }
        guard admitted else { throw CancellationError() }
    }
}

struct ReceiverMediaCapture: Sendable, Equatable {
    let generation: UUID
    let clientID: String
    let bootstrapAccountID: String
    let effectiveAccountID: String
    let bootstrapToken: String
    let effectiveToken: String
    let serverID: String
    let serverToken: String
    let connection: ServerConnection
}

enum ReceiverMediaDispatch {
    // This admission is immediately inside the transport operation, after any executor hop.
    // Retirement after admission may overlap physical I/O; no zero-byte guarantee is made.
    static func send(_ request: URLRequest, maximumBytes: Int, transport: any PlexTransport,
                     lifetime: ReceiverMediaLifetime, epoch: UUID, grant: AuthorizedRequest) async throws -> HTTPResult {
        if let hook = lifetime.takeDispatchAdmissionHook() { await hook() }
        try lifetime.admit(epoch)
        guard grant.isCurrent else { throw CancellationError() }
        do {
            let result = try await transport.send(request, maximumBytes: maximumBytes)
            guard grant.observeResponse(status: result.status) else { throw CancellationError() }
            try lifetime.admit(epoch)
            return result
        } catch {
            try lifetime.admit(epoch)
            throw error
        }
    }
}
