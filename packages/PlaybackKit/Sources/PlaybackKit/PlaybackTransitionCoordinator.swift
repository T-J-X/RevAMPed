import Foundation
import RevAMPedDomain

/// Every accepted boundary fact, including occurrence values rather than only IDs.
/// Position is deliberately excluded: ordinary elapsed time does not supersede a
/// boundary. Seek supplies a fresh completion cycle. No URLs or tokens are stored.
struct PlaybackLookaheadCapture: Equatable, Sendable {
    let generation: UUID
    let registrationID: UUID
    let queueRevision: UInt64
    let queueRevisionID: UUID
    let completionCycle: UUID
    let outgoing: QueueEntry
    let incoming: QueueEntry
    let repeatMode: RepeatMode
    let outputGeneration: UUID
    let routeGeneration: UUID
    let routeContext: UUID?
    var sourceTicket: PlaybackSourceResolutionTicket { .init(generation: generation, entry: incoming) }
}

/// Asset custody beneath the sole PlaybackController. There is no player, queue,
/// transport intent, DSP or renderer here. At most one incoming slot and one old
/// promoted-current retirement exist. A failed/ignored drain keeps its capacity.
@MainActor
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
    private var promotion: Promotion?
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

    /// Deliberate resume/sleep-policy edits may retry an unchanged boundary after
    /// real retirement. Ordinary ticks and failed deadlines keep their attempt
    /// fence, so a failed incoming source cannot create an automatic retry loop.
    func permitNewAttempt() { attempted = nil }

    /// This synchronous entry only schedules work after the Controller's accepted
    /// audible-current installation. Compatibility callbacks are never speculated.
    func prepare(capture: PlaybackLookaheadCapture, using resolver: PlaybackSourceResolver,
                 currentCapture: @escaping @MainActor () -> PlaybackLookaheadCapture?) {
        guard !Task.isCancelled, case .acquisition = resolver, currentCapture() == capture else { return }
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

    func canAdopt(_ prepared: Promotion) -> Bool {
        promotion === prepared && !prepared.slot.retiring
            && prepared.claim.acquisition.state == .consumed
            && prepared.lifetime.active?.receipt == prepared.claim.receipt
    }

    /// Outgoing was synchronously retired by the Controller before transfer. The
    /// incoming claim/borrower/asset/lifecycle are transferred whole, never claimed
    /// again. No further speculation is admitted until the old current drains.
    func adopt(_ prepared: Promotion, retiring old: PlaybackSourceLifecycle) -> Bool {
        guard canAdopt(prepared), outgoing == nil, old !== prepared.lifetime,
              old.active == nil || old.active?.acquisition.state == .retiring else { return false }
        promotion = nil; state = .empty
        if old.active == nil, old.retired == nil { return true }
        outgoing = old
        let context = old.contextID
        outgoingCleanup = Task { @MainActor [self, old] in
            do {
                try await old.waitUntilAvailable(context: context)
                if let failure = old.lastReleaseFailure { lastReleaseFailure = failure }
                if outgoing === old { outgoing = nil }
            } catch {
                lastReleaseFailure = old.lastReleaseFailure ?? error
                state = .blocked
            }
            outgoingCleanup = nil
        }
        return true
    }

    func discard(_ prepared: Promotion) {
        guard promotion === prepared else { return }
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
