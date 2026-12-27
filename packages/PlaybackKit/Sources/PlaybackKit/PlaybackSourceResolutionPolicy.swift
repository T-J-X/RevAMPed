import Foundation
import RevAMPedDomain

/// Resolved media stays in memory; queue persistence contains metadata only.
public enum PlaybackSource: Sendable { case remote(AuthorizedRequest), local(URL) }

/// Current transport state, distinct from the user's retained queue.
public enum PlaybackPhase: String, Sendable { case idle, preparing, buffering, playing, paused, ended, failed }

/// A legacy Track callback has no occurrence-policy input and is automatic-only.
public typealias PlaybackTrackSourceResolver = @Sendable (Track) async throws -> PlaybackSource
/// The existing source owner must honor policy and verify authorization and protected originals.
public typealias PlaybackQueueEntrySourceResolver = @Sendable (QueueEntry) async throws -> PlaybackSource

/// One resolver registration on the existing controller; these are not separate playback authorities.
public enum PlaybackSourceResolver: Sendable {
    case legacyTrack(PlaybackTrackSourceResolver)
    case queueEntry(PlaybackQueueEntrySourceResolver)
    /// Managed references may be consumed only by the acquisition lifetime path.
    case acquisition(PlaybackQueueEntryAcquisitionResolver)
}

/// A rejected source policy preserves the queue and never asks a legacy callback to authorize/stream.
public enum PlaybackSourceResolutionError: Error, Equatable, Sendable, LocalizedError {
    case downloadedOnlyRequiresEntryResolver, downloadedOnlyRequiresLocalFile, acquisitionRequiresLifetimeOwner
    case directPlayUnavailable
    case invalidPlaybackPosition
    public var errorDescription: String? {
        switch self {
        case .downloadedOnlyRequiresEntryResolver:
            "Downloaded-only playback is unavailable for this queue occurrence. Your queue is preserved."
        case .downloadedOnlyRequiresLocalFile:
            "A downloaded original is required for this queue occurrence. It will not stream. Your queue is preserved."
        case .invalidPlaybackPosition:
            "The saved position is out of range. Choose Play to start this track from the beginning."
        case .directPlayUnavailable:
            "Plex couldn’t confirm direct play for this version. Choose Play to try again or select another version."
        case .acquisitionRequiresLifetimeOwner:
            "This media reference requires the managed playback lifetime path. Your queue is preserved."
        }
    }
}

/// An in-memory attempt on the existing transport generation, never a new playback authority.
/// The full occurrence value prevents a same-UUID policy/recording replacement from admitting
/// a source resolved under different intent. Neither this ticket nor source URLs are persisted.
struct PlaybackSourceResolutionTicket: Equatable, Sendable {
    let generation: UUID
    let entry: QueueEntry
    func isCurrent(generation: UUID, entry: QueueEntry?) -> Bool {
        self.generation == generation && self.entry == entry
    }
}

/// Pure dispatch/admission used by the sole controller before native loader/item creation.
/// File-URL structure is not proof of retained bytes, authorization, integrity or playable media.
public enum PlaybackSourceResolutionPolicy {
    /// Returns a still-unconsumed reference. Stale/rejected newly returned references
    /// close here; a reused, already consumed reference is never closed by this attempt.
    @MainActor
    static func acquire(ticket: PlaybackSourceResolutionTicket, using resolver: PlaybackSourceResolver,
                        onReleaseFailure: @MainActor (any Error) -> Void = { _ in },
                        currentTicket: @MainActor () -> PlaybackSourceResolutionTicket?) async throws -> PlaybackSourceAcquisition {
        try Task.checkCancellation()
        guard currentTicket() == ticket else { throw CancellationError() }
        var received: PlaybackSourceAcquisition?
        do {
            let acquisition: PlaybackSourceAcquisition
            switch resolver {
            case .acquisition(let resolve): acquisition = try await resolve(ticket.entry)
            case .legacyTrack, .queueEntry:
                acquisition = .unmanaged(try await resolve(ticket.entry, using: resolver))
            }
            received = acquisition
            try Task.checkCancellation()
            guard currentTicket() == ticket else { throw CancellationError() }
            guard acquisition.listeningReference == ticket.entry.listeningReference,
                  ticket.entry.listeningReference == nil || (acquisition.isManaged && acquisition.expectedOriginal != nil) else {
                throw PlaybackSourceResolutionError.acquisitionRequiresLifetimeOwner
            }
            if ticket.entry.playbackPolicy == .downloadedOnly {
                guard case .local(let url) = acquisition.source, url.isFileURL else {
                    throw PlaybackSourceResolutionError.downloadedOnlyRequiresLocalFile
                }
            }
            return acquisition
        } catch {
            let resolutionFailure = error
            var releaseFailure: (any Error)?
            if let received, received.state == .available {
                // A late resolver can finish after cancellation and before the
                // lifetime gets its claim. Record the one close failure here.
                // Keep the original cancellation result for the caller.
                do { try await received.close() }
                catch {
                    releaseFailure = error
                    onReleaseFailure(error)
                }
            }
            try Task.checkCancellation()
            guard currentTicket() == ticket else { throw CancellationError() }
            throw releaseFailure ?? resolutionFailure
        }
    }

    /// The actual controller uses this admission boundary around provider suspension/errors.
    /// An obsolete success or failure becomes cancellation and cannot publish source state.
    @MainActor
    static func resolve(ticket: PlaybackSourceResolutionTicket, using resolver: PlaybackSourceResolver,
                        currentTicket: @MainActor @Sendable () -> PlaybackSourceResolutionTicket?) async throws -> PlaybackSource {
        try Task.checkCancellation()
        guard currentTicket() == ticket else { throw CancellationError() }
        do {
            let source = try await resolve(ticket.entry, using: resolver)
            try Task.checkCancellation()
            guard currentTicket() == ticket else { throw CancellationError() }
            return source
        } catch {
            try Task.checkCancellation()
            guard currentTicket() == ticket else { throw CancellationError() }
            throw error
        }
    }

    public static func resolve(_ entry: QueueEntry, using resolver: PlaybackSourceResolver) async throws -> PlaybackSource {
        try Task.checkCancellation()
        guard entry.listeningReference == nil else {
            throw PlaybackSourceResolutionError.acquisitionRequiresLifetimeOwner
        }
        let source: PlaybackSource
        do {
            switch resolver {
            case .legacyTrack(let resolveTrack):
                guard entry.playbackPolicy == .automatic else {
                    throw PlaybackSourceResolutionError.downloadedOnlyRequiresEntryResolver
                }
                source = try await resolveTrack(entry.track)
            case .queueEntry(let resolveEntry):
                source = try await resolveEntry(entry)
            case .acquisition:
                // Do not call a managed producer only to throw away its lifetime.
                throw PlaybackSourceResolutionError.acquisitionRequiresLifetimeOwner
            }
        } catch {
            try Task.checkCancellation()
            throw error
        }
        try Task.checkCancellation()
        if entry.playbackPolicy == .downloadedOnly {
            guard case .local(let url) = source, url.isFileURL else {
                throw PlaybackSourceResolutionError.downloadedOnlyRequiresLocalFile
            }
        }
        return source
    }
}
