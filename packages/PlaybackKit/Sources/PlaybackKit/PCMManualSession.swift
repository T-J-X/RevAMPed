import AudioDSP
import Foundation
import RevAMPedDomain

/// An explicitly enrolled, finite manual pull. No device, realtime callback,
/// resolver, queue owner or new byte borrower is created here. The caller
/// retains its normal playback route when this attachment declines.
@MainActor
final class PCMManualSession {
    private let transport: PCMPlaybackTransport
    private let coordinator: PlaybackTransitionCoordinator
    private let channels: Int
    private let reservation: UUID
    private var owner: PlaybackSourceLifecycle
    private var current: PlaybackSourceClaim
    private var pending: PlaybackTransitionCoordinator.Promotion?
    private var pulling = false
    private var outgoing: Task<Void, any Error>?
    private var closing: Task<Void, any Error>?
    private(set) var retired = false
    private(set) var nextFrame: UInt64 = 0

    /// A failed attachment returns A to the caller untouched and discards
    /// only this detached B. Success transfers both claims to this session.
    init?(_ ticket: PCMManualAdmission, owner: PlaybackSourceLifecycle,
          current: (PlaybackSourceClaim, PreparedPlaybackAsset),
          coordinator: PlaybackTransitionCoordinator, next: PlaybackTransitionCoordinator.Promotion,
          settings: EqualizerSettings) {
        guard let reservation = coordinator.reserveManualPromotion(next) else { return nil }
        guard owner.active?.receipt == current.0.receipt, owner.retired == nil,
              owner !== next.lifetime, next.capture == ticket.boundary,
              let channels = current.1.decodedHead?.format.channels,
              let transport = PCMPlaybackTransport.prepare(ticket, current: current,
                    next: (next.claim, next.asset), settings: settings) else {
            coordinator.discard(next, reservation: reservation)
            return nil
        }
        self.transport = transport
        self.coordinator = coordinator
        self.channels = Int(channels)
        self.reservation = reservation
        self.owner = owner
        self.current = current.0
        self.pending = next
    }

    private var ownsSources: Bool {
        owner.active?.receipt == current.receipt && current.acquisition.holdsManagedClaim(current)
            && (pending.map { coordinator.canAdopt($0, reservation: reservation) } ?? true)
    }

    func setPaused(_ paused: Bool, controls: PCMManualControls, queue: PlaybackQueue) -> Bool {
        guard !retired else { return false }
        // At a split the outgoing claim may already be retiring. A nested
        // pause must prevent publication even though rewinding is unsafe.
        guard !pulling else {
            if paused { retire() }
            return false
        }
        guard ownsSources, transport.setPaused(paused, controls: controls, queue: queue) else {
            retire()
            return false
        }
        return true
    }

    /// Keep samples and the candidate queue private across a split. Synchronous
    /// observers can retire the session during a claim transfer. In that case
    /// neither an unowned selection nor its samples can escape this operation.
    /// Supply a synchronous read of the live controls, independent of the
    /// exclusively borrowed queue. The final read follows all claim callbacks.
    func render(into samples: UnsafeMutableBufferPointer<Float>, frames: UInt32,
                controls: @MainActor () -> PCMManualControls,
                queue: inout PlaybackQueue) -> PCMPlaybackTransport.Receipt? {
        guard !retired, !pulling else { return nil }
        guard ownsSources else { retire(); return nil }
        guard frames <= REVPCMMaximumRenderFrames, Int(frames) * channels <= samples.count else { return nil }
        pulling = true
        defer {
            pulling = false
            if retired { startClosing() }
        }
        let initial = controls()
        guard !retired, ownsSources else { retire(); return nil }
        var projected = queue
        var block = [Float](repeating: 0, count: Int(frames) * channels)
        guard let result = block.withUnsafeMutableBufferPointer({
            transport.render(into: $0, frames: frames, controls: initial, queue: &projected)
        }) else {
            if transport.retired { retire() }
            return nil
        }
        if result.completedA {
            guard let next = pending, coordinator.adopt(next, retiring: owner, claim: current, reservation: reservation) else {
                retire()
                return nil
            }
            outgoing = Self.join(owner, current)
            owner = next.lifetime
            current = next.claim
            pending = nil
        }
        guard !retired else { return nil }
        let latest = controls()
        guard !retired, transport.permitsPublication(latest), !Task.isCancelled, ownsSources else {
            retire()
            return nil
        }
        if !block.isEmpty {
            block.withUnsafeBufferPointer { samples.baseAddress!.update(from: $0.baseAddress!, count: block.count) }
        }
        queue = projected
        nextFrame = result.nextFrame
        if result.completedB { retire() }
        return result
    }

    /// A pause never comes through here. A skip, failed command or terminal
    /// block releases just the references still owned by this run.
    func retire() {
        guard !retired else { return }
        retired = true
        if !pulling { startClosing() }
    }

    private func startClosing() {
        guard closing == nil else { return }
        transport.retire()
        let held = pending
        pending = nil
        if let held { coordinator.discard(held, reservation: reservation) }
        owner.retire(current)
        // Never join an unrelated replacement slot. Both drains start
        // outside the caller's cancellation context, even if one fails.
        let other = outgoing ?? held.map { Self.join($0.lifetime, $0.claim) }
        let last = Self.join(owner, current)
        closing = Task { @MainActor in
            let previous = await other?.result
            let current = await last.result
            try previous?.get()
            try current.get()
        }
    }

    private static func join(_ lifetime: PlaybackSourceLifecycle,
                             _ claim: PlaybackSourceClaim) -> Task<Void, any Error> {
        Task { @MainActor in
            try await lifetime.waitForRetirement(of: claim)
            if let failure = claim.acquisition.releaseFailure { throw failure }
        }
    }

    func finish() async throws {
        retire()
        try await closing?.value
    }

    isolated deinit { retire() }
}
