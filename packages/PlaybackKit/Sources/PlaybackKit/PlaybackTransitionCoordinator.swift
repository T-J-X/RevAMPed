import Foundation
import Observation
import RevAMPedDomain

/// Asset custody beneath the sole PlaybackController. There is no player, queue,
/// transport intent, DSP or renderer here. At most one incoming slot and one old
/// promoted-current retirement exist. A failed/ignored drain keeps its capacity.
@MainActor @Observable
final class PlaybackTransitionCoordinator {
    enum State: Equatable { case empty, preparing, assetPrepared, retiring, declined, blocked }
    @MainActor fileprivate final class Slot {
        let capture: PlaybackLookaheadCapture
        let lifetime = PlaybackSourceLifecycle()
        var preparation: Task<Void, Never>?
        var deadline: Task<Void, Never>?
        var cleanup: Task<Void, Never>?
        var value: (PlaybackSourceClaim, PreparedPlaybackAsset)?
        var retiring = false
        var failed = false
        init(_ capture: PlaybackLookaheadCapture) { self.capture = capture }
    }
    @MainActor final class Promotion {
        fileprivate let slot: Slot
        fileprivate var manualReservation: UUID?
        let claim: PlaybackSourceClaim
        let asset: PreparedPlaybackAsset
        fileprivate init(_ slot: Slot, claim: PlaybackSourceClaim, asset: PreparedPlaybackAsset) {
            self.slot = slot; self.claim = claim; self.asset = asset
        }
        var lifetime: PlaybackSourceLifecycle { slot.lifetime }
        var capture: PlaybackLookaheadCapture { slot.capture }
    }
    private let factory: PreparedPlaybackAssetFactory
    private let preparationDeadline: Duration
    private var slot: Slot?
    @ObservationIgnored private var promotion: Promotion?
    @ObservationIgnored private var transferring = false
    private var outgoing: PlaybackSourceLifecycle?
    private var outgoingCleanup: Task<Void, Never>?
    private var attempted: PlaybackLookaheadCapture?
    private(set) var contextID = UUID()
    private(set) var state: State = .empty
    private(set) var lastReleaseFailure: (any Error)?

    init(factory: PreparedPlaybackAssetFactory = PreparedPlaybackAssetFactory(),
         preparationDeadline: Duration = .seconds(30)) {
        self.factory = factory; self.preparationDeadline = preparationDeadline
    }

    /// A read-only inspection borrows just the in-memory decoded value. It
    /// never initiates preparation or transfers custody of either source.
    func preparedWindow(for capture: PlaybackLookaheadCapture) -> PreparedPCMWindow? {
        guard state == .assetPrepared, let slot, !slot.retiring, slot.capture == capture,
              slot.preparation == nil, let (claim, asset) = slot.value,
              claim.acquisition.state == .consumed, slot.lifetime.active?.receipt == claim.receipt,
              let window = asset.decodedHead, window.capture == capture, window.receipt == claim.receipt,
              window.qualifiesPostTrimTimeline else { return nil }
        return window
    }

    func inspectUpcomingAudio(id: UUID, capture: PlaybackLookaheadCapture,
                              currentCapture: @MainActor () -> PlaybackLookaheadCapture?) async -> UpcomingAudioInspection? {
        guard !Task.isCancelled, currentCapture() == capture,
              let window = preparedWindow(for: capture), window.receipt == id,
              let analysis = try? await PreparedBoundaryMeasurement.inspect(window),
              !Task.isCancelled, currentCapture() == capture,
              preparedWindow(for: capture)?.receipt == id else { return nil }
        return UpcomingAudioInspection(analysis)
    }

    /// Deliberate resume/sleep-policy edits may retry an unchanged boundary after
    /// real retirement. Ordinary ticks and failed deadlines keep their attempt
    /// fence, so a failed incoming source cannot create an automatic retry loop.
    func permitNewAttempt() { attempted = nil }

    /// This synchronous entry only schedules work after the Controller's accepted
    /// audible-current installation. Compatibility callbacks are never speculated.
    func prepare(capture: PlaybackLookaheadCapture, using resolver: PlaybackSourceResolver,
                 currentCapture: @escaping @MainActor () -> PlaybackLookaheadCapture?) {
        guard !transferring, !Task.isCancelled, case .acquisition = resolver, currentCapture() == capture else { return }
        if let slot, slot.capture == capture, !slot.retiring { return }
        if slot != nil { retireIncoming() }
        guard slot == nil, promotion == nil, outgoing == nil, attempted != capture else { return }
        attempted = capture
        let incoming = Slot(capture)
        slot = incoming; state = .preparing
        incoming.preparation = Task { @MainActor [self, incoming] in
            do {
                let prepared = try await incoming.lifetime.prepare(ticket: capture.sourceTicket, using: resolver,
                    currentTicket: {
                        guard !incoming.retiring, currentCapture() == capture else { return nil }
                        return capture.sourceTicket
                    }) { claim in
                        let asset = try await factory.prepare(claim: claim, isCurrent: {
                            !incoming.retiring && currentCapture() == capture
                        })
                        #if canImport(AVFoundation)
                        let path = try await PlaybackSpatialProbe.inspect(asset.asset) {
                            !incoming.retiring && currentCapture() == capture && claim.acquisition.state == .consumed
                        }
                        // Keep the original item eligible for promotion, without
                        // opening a PCM reader on a system-managed mix.
                        guard path.allowsPCM else { return asset }
                        #endif
                        _ = try await asset.prepareDecodedHead(capture: capture, isCurrent: {
                            !incoming.retiring && currentCapture() == capture
                                && claim.acquisition.state == .consumed
                        })
                        return asset
                    }
                try Task.checkCancellation()
                guard slot === incoming, !incoming.retiring, currentCapture() == capture else { throw CancellationError() }
                incoming.value = prepared
                incoming.deadline?.cancel(); incoming.deadline = nil
                incoming.preparation = nil; state = .assetPrepared
            } catch {
                incoming.preparation = nil
                incoming.failed = !(error is CancellationError)
                beginRetirement(incoming)
                startCleanup(incoming)
            }
        }
        let deadline = preparationDeadline
        incoming.deadline = Task { @MainActor [weak self, weak incoming] in
            do { try await Task.sleep(for: deadline) } catch { return }
            guard let self, let incoming, slot === incoming, incoming.preparation != nil else { return }
            preparationDeadlineReached(capture: incoming.capture)
        }
    }

    /// The real timer and finite owner fixtures deliver the same captured expiry.
    /// An old timer may never retire a newer or already-prepared boundary.
    func preparationDeadlineReached(capture: PlaybackLookaheadCapture) {
        guard let slot, slot.capture == capture, slot.preparation != nil else { return }
        retireIncoming()
    }

    /// Taking is atomic with full revalidation. The detached slot still occupies
    /// promotion capacity until the Controller adopts it or explicitly discards it.
    func takeForPromotion(capture: PlaybackLookaheadCapture,
                          currentCapture: @MainActor () -> PlaybackLookaheadCapture?) -> Promotion? {
        guard !Task.isCancelled, currentCapture() == capture, let slot, slot.capture == capture,
              !slot.retiring, slot.preparation == nil, let value = slot.value,
              outgoing == nil, promotion == nil else { return nil }
        let result = Promotion(slot, claim: value.0, asset: value.1)
        self.slot = nil; promotion = result
        slot.deadline?.cancel(); slot.deadline = nil
        return result
    }

    /// At most one manual session can attach to this detached promotion.
    /// Losing a second attachment attempt must not discard the winner.
    func reserveManualPromotion(_ prepared: Promotion) -> UUID? {
        guard canAdopt(prepared) else { return nil }
        let reservation = UUID()
        prepared.manualReservation = reservation
        return reservation
    }

    func canAdopt(_ prepared: Promotion, reservation: UUID? = nil) -> Bool {
        !transferring && promotion === prepared && prepared.manualReservation == reservation
            && !prepared.slot.retiring
            && prepared.claim.acquisition.state == .consumed
            && prepared.lifetime.active?.receipt == prepared.claim.receipt
    }

    /// The ordinary Controller already retired the old source. A manual pair
    /// supplies the exact live claim to retire inside this transfer. Observation
    /// callbacks can run synchronously. Reserve the slot through retirement and
    /// publish the new state only after establishing the outgoing drain.
    func adopt(_ prepared: Promotion, retiring old: PlaybackSourceLifecycle,
               claim: PlaybackSourceClaim? = nil, reservation: UUID? = nil) -> Bool {
        guard canAdopt(prepared, reservation: reservation), outgoing == nil,
              old !== prepared.lifetime else { return false }
        if let claim {
            guard old.active?.receipt == claim.receipt, old.retired == nil,
                  claim.acquisition.holdsManagedClaim(claim) else { return false }
        } else if let active = old.active, active.acquisition.state != .retiring {
            return false
        }
        transferring = true
        defer { transferring = false }
        promotion = nil
        if let claim { old.retire(claim) }
        if old.active == nil, old.retired == nil { state = .empty; return true }
        outgoing = old
        let context = old.contextID
        outgoingCleanup = Task { @MainActor [self, old] in
            do {
                if let claim {
                    try await old.waitForRetirement(of: claim)
                } else {
                    try await old.waitUntilAvailable(context: context)
                }
                let failure = if let claim { claim.acquisition.releaseFailure } else { old.lastReleaseFailure }
                if let failure { lastReleaseFailure = failure }
                if outgoing === old { outgoing = nil }
            } catch {
                let failure = if let claim { claim.acquisition.releaseFailure } else { old.lastReleaseFailure }
                lastReleaseFailure = failure ?? error
                state = .blocked
            }
            outgoingCleanup = nil
        }
        state = .empty
        return true
    }

    func discard(_ prepared: Promotion, reservation: UUID? = nil) {
        guard promotion === prepared, prepared.manualReservation == reservation else { return }
        promotion = nil; slot = prepared.slot
        retireIncoming()
    }

    /// Cancellation is not drain completion. Pending resolver/open tasks retain
    /// this same slot until their actual return; ready slots join byte borrowers.
    func retireIncoming(preserving prepared: Promotion? = nil) {
        if let promotion, promotion !== prepared {
            self.promotion = nil; slot = promotion.slot
        }
        guard let slot, !slot.retiring else { return }
        contextID = UUID()
        beginRetirement(slot)
        if slot.preparation == nil { startCleanup(slot) }
    }
    private func startCleanup(_ slot: Slot) {
        guard slot.cleanup == nil else { return }
        // Never run a join inside a cancelled preparation task: its cancellation
        // check would incorrectly turn a completed drain into a blocked slot.
        slot.cleanup = Task { @MainActor [self, slot] in await finishRetirement(slot) }
    }
    private func beginRetirement(_ slot: Slot) {
        guard !slot.retiring else { return }
        slot.retiring = true; state = .retiring
        slot.deadline?.cancel(); slot.deadline = nil
        slot.preparation?.cancel()
        slot.lifetime.retireCurrent()
    }
    private func finishRetirement(_ incoming: Slot) async {
        let context = incoming.lifetime.contextID
        do {
            try await incoming.lifetime.waitUntilAvailable(context: context)
            if let failure = incoming.lifetime.lastReleaseFailure { lastReleaseFailure = failure }
            incoming.value = nil
            if slot === incoming { slot = nil; state = incoming.failed ? .declined : .empty }
        } catch {
            lastReleaseFailure = incoming.lifetime.lastReleaseFailure ?? error
            state = .blocked
        }
        incoming.cleanup = nil
    }

    /// Finite joining seam used by the actual receiver takeover and owner tests.
    /// Superseding commands invalidate the join; failed drains stay conservative.
    func waitUntilRetired(context: UUID) async throws {
        if let preparation = slot?.preparation { await preparation.value }
        if let cleanup = slot?.cleanup { await cleanup.value }
        if let outgoingCleanup { await outgoingCleanup.value }
        try Task.checkCancellation()
        guard contextID == context, slot == nil, promotion == nil, outgoing == nil else { throw CancellationError() }
    }

    /// Observe completion without inventing IO/polling ordering in finite fixtures.
    func waitForPreparation() async { if let preparation = slot?.preparation { await preparation.value } }
}
