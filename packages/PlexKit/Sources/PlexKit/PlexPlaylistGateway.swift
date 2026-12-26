import Foundation
import RevAMPedDomain
import Synchronization

/// Adapts the durable playlist coordinator to the process's existing Plex authorization.
/// A complete read is a bounded observation, never a server transaction or conditional write.
public final class PlexPlaylistGateway: PlaylistMutationGateway, Sendable {
    private struct Baseline: Sendable {
        let fingerprint: String
        let occurrences: Set<String>
        let metadata: PlexPlaylistWire.Metadata
        let readID: UUID
    }
    private struct State: Sendable {
        var lease: PlaylistMutationLease?
        var activation = UUID()
        var baselines: [PlaylistMutationScope: Baseline] = [:]
        var readOwners: [PlaylistMutationScope: UUID] = [:]
    }
    private struct ReadOwnership: Sendable {
        let scope: PlaylistMutationScope
        let id: UUID
    }
    private struct Admission: Sendable {
        let lease: PlaylistMutationLease
        let activation: UUID
        let readOwnership: ReadOwnership?
    }
    private enum ObservationFailure: Error { case notVisible }

    private let client: PlexClient
    private let state = Mutex(State())

    /// Construction performs no network request and creates no credentials or persistence authority.
    public init(client: PlexClient) { self.client = client }

    /// Retires old admission synchronously, including a nil-to-same-lease activation cycle.
    /// Call before suspending to activate or retire the durable coordinator.
    public func activate(_ lease: PlaylistMutationLease?) {
        state.withLock { current in
            current.lease = lease; current.activation = UUID()
            current.baselines.removeAll(); current.readOwners.removeAll()
        }
    }

    /// Observes two complete ordered scans bounded by matching playlist metadata.
    public func read(_ scope: PlaylistMutationScope, lease: PlaylistMutationLease) async throws -> PlaylistMutationRead {
        try scope.validate()
        guard case .playlist(let key) = scope.target else { throw PlaylistMutationError.invalidScope }
        _ = try PlexWire.pathID(key)
        let admission = try beginRead(scope, lease: lease)
        defer { releaseUnusedOwnership(admission) }
        do {
            let before = try await metadata(key: key, admission: admission)
            guard before.canEdit else { return .unavailable(.readOnly) }
            let first = try await scan(scope, count: before.count, admission: admission)
            let middle = try await metadata(key: key, admission: admission)
            let second = try await scan(scope, count: middle.count, admission: admission)
            let after = try await metadata(key: key, admission: admission)
            try check(admission)
            let stable = before == middle && middle == after && first == second
            let snapshot = PlaylistServerSnapshot(scope: scope, title: after.title, isSmart: after.smart,
                                                   canEdit: after.canEdit, entries: second,
                                                   evidence: stable ? .stableComplete : .unstable)
            if stable {
                try snapshot.validate()
                guard let ownership = admission.readOwnership else { throw PlaylistMutationError.invalidSnapshot }
                let baseline = Baseline(fingerprint: try snapshot.fingerprint(),
                                        occurrences: Set(snapshot.entries.map(\.id)), metadata: after, readID: ownership.id)
                state.withLock { current in
                    guard current.lease == admission.lease, current.activation == admission.activation,
                          current.readOwners[scope] == ownership.id else { return }
                    if current.baselines.count >= 16 {
                        for (evictedScope, evicted) in current.baselines where current.readOwners[evictedScope] == evicted.readID {
                            current.readOwners[evictedScope] = nil
                        }
                        current.baselines.removeAll()
                    }
                    current.baselines[scope] = baseline
                }
            }
            try check(admission)
            return .snapshot(snapshot)
        } catch ObservationFailure.notVisible {
            try check(admission)
            return .notVisible
        } catch let error as PlexError where error == .homeProfileSelectionRequired {
            throw error
        } catch let error as PlaylistMutationError where error == .sessionChanged {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try check(admission)
            let authorization = error as? MusicError == .forbidden || error as? MusicError == .authenticationRequired
                || error as? PlexError == .serverAccessRejected
            return .unavailable(authorization ? .authorization : .invalidResponse)
        }
    }

    /// Sends one coordinator command through the existing Client and never automatically retries a write.
    public func send(_ request: PlaylistMutationRequest,
                     lease: PlaylistMutationLease) async throws -> PlaylistMutationDelivery {
        let captured: Admission
        let command: PlexPlaylistWire.Command
        do {
            captured = try capture(request.scope, lease: lease)
            command = try PlexPlaylistWire.command(request)
        } catch {
            return .notSent(error is CancellationError || error as? PlaylistMutationError == .sessionChanged
                            ? .authorization : .invalidResponse)
        }
        let baseline: Baseline?
        let admission: Admission
        if case .create = request.command {
            guard request.preDispatchFingerprint == nil else { return .notSent(.invalidResponse) }
            baseline = nil; admission = captured
        } else {
            baseline = state.withLock { current in
                guard current.lease == captured.lease, current.activation == captured.activation,
                      let baseline = current.baselines[request.scope],
                      current.readOwners[request.scope] == baseline.readID,
                      request.preDispatchFingerprint == baseline.fingerprint else { return nil }
                current.baselines[request.scope] = nil
                return baseline
            }
            guard let baseline, baseline.metadata.canEdit else { return .notSent(.invalidResponse) }
            admission = Admission(lease: captured.lease, activation: captured.activation,
                                  readOwnership: ReadOwnership(scope: request.scope, id: baseline.readID))
        }
        defer { releaseUnusedOwnership(admission) }
        if let baseline {
            switch request.command {
            case .remove(let id):
                guard baseline.occurrences.contains(id) else { return .notSent(.missingOccurrence) }
            case .move(let id, let after):
                guard baseline.occurrences.contains(id), after.map(baseline.occurrences.contains) ?? true else {
                    return .notSent(.missingOccurrence)
                }
            case .append:
                guard baseline.metadata.count < 10_000 else { return .notSent(.invalidResponse) }
            default: break
            }
        }
        let dispatch = await client.playlistSendResponse(lease: lease, command: command,
            admission: { self.permits(admission) }, responseAdmission: { self.permitsResponse(admission) })
        switch dispatch {
        case .notSent(let issue): return .notSent(issue)
        case .possiblyApplied: return .possiblyApplied
        case .response(let result):
            guard permitsResponse(admission) else { return .possiblyApplied }
            do {
                let receipt: PlaylistMutationReceipt
                switch request.command {
                case .create(let title):
                    guard result.status == 200 else { return .possiblyApplied }
                    let created = try PlexPlaylistWire.metadata(result.data)
                    guard created.canEdit, created.count == 0, created.title == title else { return .possiblyApplied }
                    receipt = .init(createdPlaylistKey: created.key)
                case .rename:
                    guard result.status == 204 else { return .possiblyApplied }
                    receipt = .init()
                case .delete:
                    guard result.status == 204, case .playlist(let key) = request.scope.target else {
                        return .possiblyApplied
                    }
                    receipt = .init(acknowledgement: .delete(playlistKey: key))
                case .append, .remove, .move:
                    guard result.status == 200, let baseline,
                          case .playlist(let key) = request.scope.target else { return .possiblyApplied }
                    let metadata = try PlexPlaylistWire.metadata(result.data, expectedKey: key)
                    guard metadata.title == baseline.metadata.title, metadata.smart == baseline.metadata.smart,
                          metadata.specialType == baseline.metadata.specialType, metadata.canEdit else {
                        return .possiblyApplied
                    }
                    switch request.command {
                    case .append:
                        guard metadata.count == baseline.metadata.count + 1 else { return .possiblyApplied }
                        receipt = .init(acknowledgement: .append(playlistKey: key, leafCount: metadata.count,
                                                                baselineFingerprint: baseline.fingerprint))
                    case .remove:
                        guard metadata.count == baseline.metadata.count - 1 else { return .possiblyApplied }
                        receipt = .init()
                    case .move:
                        guard metadata.count == baseline.metadata.count else { return .possiblyApplied }
                        receipt = .init()
                    default: return .possiblyApplied
                    }
                }
                try receipt.validateAcknowledgement(for: request)
                return .responded(receipt)
            } catch { return .possiblyApplied }
        }
    }

    private func capture(_ scope: PlaylistMutationScope, lease: PlaylistMutationLease) throws -> Admission {
        try Task.checkCancellation(); try scope.validate()
        return try state.withLock { current in
            guard current.lease == lease, lease.authorizes(scope) else { throw PlaylistMutationError.sessionChanged }
            return Admission(lease: lease, activation: current.activation, readOwnership: nil)
        }
    }

    private func beginRead(_ scope: PlaylistMutationScope, lease: PlaylistMutationLease) throws -> Admission {
        try Task.checkCancellation()
        return try state.withLock { current in
            guard current.lease == lease, lease.authorizes(scope) else { throw PlaylistMutationError.sessionChanged }
            let ownership = ReadOwnership(scope: scope, id: UUID())
            current.readOwners[scope] = ownership.id
            current.baselines[scope] = nil
            return Admission(lease: lease, activation: current.activation, readOwnership: ownership)
        }
    }

    private func permits(_ admission: Admission) -> Bool {
        state.withLock { current in
            guard current.lease == admission.lease, current.activation == admission.activation else { return false }
            return admission.readOwnership.map { current.readOwners[$0.scope] == $0.id } ?? true
        }
    }

    // A newer read cannot revoke the actual response evidence of an already dispatched request.
    private func permitsResponse(_ admission: Admission) -> Bool {
        state.withLock { $0.lease == admission.lease && $0.activation == admission.activation }
    }

    private func releaseUnusedOwnership(_ admission: Admission) {
        guard let ownership = admission.readOwnership else { return }
        state.withLock { current in
            guard current.lease == admission.lease, current.activation == admission.activation,
                  current.readOwners[ownership.scope] == ownership.id,
                  current.baselines[ownership.scope] == nil else { return }
            current.readOwners[ownership.scope] = nil
        }
    }

    private func check(_ admission: Admission) throws {
        try Task.checkCancellation()
        guard permits(admission) else { throw PlaylistMutationError.sessionChanged }
    }

    private func metadata(key: String, admission: Admission) async throws -> PlexPlaylistWire.Metadata {
        let result = try await client.playlistReadResponse(lease: admission.lease, path: "/playlists/\(key)",
                                                         admission: { self.permits(admission) })
        try check(admission)
        if result.status == 404 { throw ObservationFailure.notVisible }
        guard result.status == 200 else { throw MusicError.invalidResponse }
        return try PlexPlaylistWire.metadata(result.data, expectedKey: key)
    }

    private func scan(_ scope: PlaylistMutationScope, count: Int, admission: Admission) async throws -> [PlaylistEntry] {
        guard case .playlist(let key) = scope.target else { throw PlaylistMutationError.invalidScope }
        var offset = 0
        var entries: [PlaylistEntry] = []
        var occurrences: Set<String> = []
        var totalBytes = 0
        for _ in 0..<80 {
            try check(admission)
            let result = try await client.playlistReadResponse(lease: admission.lease,
                path: "/playlists/\(key)/items", start: offset, admission: { self.permits(admission) })
            try check(admission)
            guard result.status == 200 else { throw PlexError.paginationChanged }
            totalBytes += result.data.count
            guard totalBytes <= 32 * 1_024 * 1_024 else { throw PlexError.incompatibleResponse }
            let page = try PlexPlaylistWire.page(result, scope: scope, start: offset, expectedCount: count)
            for entry in page.entries {
                guard occurrences.insert(entry.id).inserted else { throw PlexError.paginationChanged }
                entries.append(entry)
            }
            guard entries.count <= 10_000 else { throw PlexError.incompatibleResponse }
            guard let next = page.next else {
                guard entries.count == count else { throw PlexError.paginationChanged }
                return entries
            }
            guard next > offset else { throw PlexError.paginationChanged }
            offset = next
        }
        throw PlexError.incompatibleResponse
    }
}
