import Foundation
import RevAMPedDomain
import Synchronization

/// In-memory revocation shared by PMS requests, artwork and audio. This
/// registry owns no tokens, requests, URLs or references to the account.
/// Reject only the exact grant observed by the caller. A discovery response
/// started before rejection cannot reinstate the rejected grant.
final class PlexServerGrants: Sendable {
    private struct State: Sendable {
        var revision = UUID()
        var committedFrom: UUID?
        var grants: [String: UUID] = [:]
    }
    private let state = Mutex(State())

    var revision: UUID { state.withLock { $0.revision } }

    func id(for server: String) -> UUID? { state.withLock { $0.grants[server] } }

    /// Keep a long-running verification tied to its exact admission without
    /// retaining a URL, request headers or any credential in the receipt.
    struct Observation: Sendable, Equatable {
        fileprivate let registry: PlexServerGrants
        fileprivate let server: String
        fileprivate let id: UUID
        var isCurrent: Bool { registry.id(for: server) == id }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.registry === rhs.registry && lhs.server == rhs.server && lhs.id == rhs.id
        }
    }

    func observe(_ server: String) throws -> Observation {
        guard let grant = id(for: server) else { throw CancellationError() }
        return Observation(registry: self, server: server, id: grant)
    }

    func observe(_ server: String, matching response: HTTPResult) throws -> Observation {
        let observation = try observe(server)
        guard observation.id == response.serverGrant else { throw CancellationError() }
        return observation
    }

    /// Concurrent equivalent listings can share a successful publication.
    /// Never perform another save or reinstall after a rejection or rotation.
    func replace(servers: Set<String>, preserving: Set<String>, expected: UUID) throws -> Bool {
        try state.withLock { state in
            guard state.revision == expected else {
                if state.committedFrom == expected, preserving == servers, Set(state.grants.keys) == servers {
                    return false
                }
                throw CancellationError()
            }
            var next: [String: UUID] = [:]
            for server in servers {
                if preserving.contains(server), let retained = state.grants[server] {
                    next[server] = retained
                } else {
                    next[server] = UUID()
                }
            }
            state.grants = next
            state.committedFrom = expected
            state.revision = UUID()
            return true
        }
    }

    func retireAll() {
        state.withLock { $0 = State() }
    }

    private func reject(server: String, grant: UUID) -> Bool {
        state.withLock { state in
            guard state.grants[server] == grant else { return false }
            state.grants[server] = nil
            state.committedFrom = nil
            state.revision = UUID()
            return true
        }
    }

    func request(server: String, url: URL, headers: [String: String],
                 purpose: AuthorizedRequest.Purpose, expectedOriginalBytes: Int64? = nil) throws -> AuthorizedRequest {
        guard let grant = id(for: server) else { throw CancellationError() }
        return AuthorizedRequest(url: url, headers: headers, purpose: purpose,
                                 expectedOriginalBytes: expectedOriginalBytes, isCurrent: { [self] in
            id(for: server) == grant
        }, reject: { [self] in
            reject(server: server, grant: grant)
        })
    }
}
