#if os(Linux)
import AudioDSP
import Foundation
import RevAMPedDomain
@testable import PlaybackKit

// The runner supplies @testable import PlaybackKit to the production
// coordinator. Only the AVURLAsset and native decoder are substituted.
@MainActor final class PreparedPlaybackAssetFactory {
    enum Mode: CaseIterable { case confirmed, unverified, staleReceipt, expired }
    var mode = Mode.confirmed
    func prepare(claim: PlaybackSourceClaim, isCurrent: @escaping @MainActor () -> Bool) async throws -> PreparedPlaybackAsset {
        guard isCurrent(), mode != .expired else { throw CancellationError() }
        return PreparedPlaybackAsset(receipt: claim.receipt, mode: mode)
    }
}

@MainActor final class PreparedPlaybackAsset {
    let receipt: UUID
    let mode: PreparedPlaybackAssetFactory.Mode
    var decodedHead: PreparedPCMWindow?
    init(receipt: UUID, mode: PreparedPlaybackAssetFactory.Mode) { self.receipt = receipt; self.mode = mode }
    func prepareDecodedHead(capture: PlaybackLookaheadCapture,
                            isCurrent: @escaping @MainActor () -> Bool) async throws -> PreparedPCMHeadOutcome {
        guard isCurrent() else { throw CancellationError() }
        let format = PreparedPCMFormat(.init(mSampleRate: 8_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1,
            mBitsPerChannel: 32, mReserved: 0))!
        let samples = [Float](repeating: 0.5, count: 8_000)
        let bytes = samples.withUnsafeBytes { Data($0) }
        let reservation = PreparedPCMReservation(budget: PreparedPCMResidencyBudget(), maximumBytes: bytes.count)
        precondition(reservation.reserve(bytes.count))
        let window = PreparedPCMWindow(capture: capture, receipt: mode == .staleReceipt ? UUID() : receipt,
            format: format, coordinates: mode == .unverified ? .unqualifiedDecoded(originValue: 0, originTimescale: 8_000)
                : .verifiedLinearPCM, length: .verifiedPostTrimFrames(8_000), frames: 8_000,
            chunks: [.init(startFrame: 0, frames: 8_000, bytes: bytes)], observedDecodedEndFrame: 8_000, reservation: reservation)
        decodedHead = window
        return .decoded(window)
    }
}

private actor Counter {
    var count = 0
    func release() { count += 1 }
}

/// Deterministic resolver suspension. The deadline retires the request
/// before its owner returns a usable (but now stale) acquisition.
@MainActor
private final class LateResolver {
    enum Failure: Error { case close }
    private var gate: CheckedContinuation<Void, Never>?
    private var notify: CheckedContinuation<Void, Never>?
    private(set) var releases = 0

    func wait() async {
        await withCheckedContinuation { continuation in
            gate = continuation
            notify?.resume()
            notify = nil
        }
    }
    func entered() async {
        if gate == nil { await withCheckedContinuation { notify = $0 } }
    }
    func resume() {
        gate?.resume()
        gate = nil
    }
    func release(fails: Bool) throws {
        releases += 1
        if fails { throw Failure.close }
    }
}

@main enum PreparedBoundaryJourney {
    @MainActor static func main() async throws {
        func entry(_ id: String) -> QueueEntry {
            let key = MediaID(account: "f", server: "s", library: "l", key: id)
            return QueueEntry(track: Track(id: key, title: "Study", artist: "", album: ""), playbackPolicy: .downloadedOnly)
        }
        let a = entry("a"), b = entry("b")
        func capture() -> PlaybackLookaheadCapture {
            .init(generation: UUID(), registrationID: UUID(), queueRevision: 2, queueRevisionID: UUID(),
                  completionCycle: UUID(), outgoing: a, incoming: b, repeatMode: .off, outputGeneration: UUID(),
                  routeGeneration: UUID(), routeContext: nil)
        }
        for mode in PreparedPlaybackAssetFactory.Mode.allCases {
            let current = capture(), foreign = capture(), counter = Counter()
            let factory = PreparedPlaybackAssetFactory()
            factory.mode = mode
            let coordinator = PlaybackTransitionCoordinator(factory: factory)
            let resolver: PlaybackSourceResolver = .acquisition { _ in
                await PlaybackSourceAcquisition(source: .local(URL(fileURLWithPath: "/synthetic/unused"))) {
                    await counter.release()
                }
            }
            precondition(coordinator.preparedWindow(for: current) == nil)
            coordinator.prepare(capture: current, using: resolver) { current }
            precondition(coordinator.preparedWindow(for: current) == nil)
            await coordinator.waitForPreparation()
            precondition(coordinator.preparedWindow(for: foreign) == nil)
            if mode == .confirmed {
                guard let window = coordinator.preparedWindow(for: current),
                      let inspection = await coordinator.inspectUpcomingAudio(id: window.receipt, capture: current,
                                                                               currentCapture: { current }) else {
                    fatalError("Missing inspected window")
                }
                let stale = await coordinator.inspectUpcomingAudio(id: UUID(), capture: current) { current }
                precondition(stale == nil)
                var reads = 0
                let changed = await coordinator.inspectUpcomingAudio(id: window.receipt, capture: current) {
                    reads += 1
                    return reads == 1 ? current : foreign
                }
                precondition(reads == 2 && changed == nil)
                precondition(inspection.id == window.receipt && inspection.seconds == 1)
                precondition(abs((inspection.rmsDBFS ?? 0) + 6.02059991328) < 0.0001)
                precondition(inspection.samplePeakDBFS == inspection.rmsDBFS)
                guard let promotion = coordinator.takeForPromotion(capture: current, currentCapture: { current }) else {
                    fatalError("Missing promotion")
                }
                precondition(coordinator.preparedWindow(for: current) == nil)
                let retired = await coordinator.inspectUpcomingAudio(id: window.receipt, capture: current) { current }
                precondition(retired == nil)
                coordinator.discard(promotion)
            } else {
                precondition(coordinator.preparedWindow(for: current) == nil)
            }
            coordinator.retireIncoming()
            precondition(coordinator.preparedWindow(for: current) == nil)
            try await coordinator.waitUntilRetired(context: coordinator.contextID)
            let count = await counter.count
            precondition(count == 1)
        }
        for fails in [false, true] {
            let current = capture()
            let delayed = LateResolver()
            let source = PlaybackSourceAcquisition(source: .local(URL(fileURLWithPath: "/unused"))) {
                try await delayed.release(fails: fails)
            }
            let coordinator = PlaybackTransitionCoordinator()
            coordinator.prepare(capture: current, using: .acquisition { _ in
                await delayed.wait()
                return source
            }) { current }
            await delayed.entered()
            coordinator.preparationDeadlineReached(capture: current)
            precondition(coordinator.state == .retiring && delayed.releases == 0)
            delayed.resume()
            try await coordinator.waitUntilRetired(context: coordinator.contextID)
            precondition(coordinator.state == .empty && coordinator.preparedWindow(for: current) == nil)
            precondition(source.isByteDrainComplete && delayed.releases == 1)
            precondition((source.releaseFailure is LateResolver.Failure) == fails)
            precondition((coordinator.lastReleaseFailure is LateResolver.Failure) == fails)
            try await coordinator.waitUntilRetired(context: coordinator.contextID)
            precondition(delayed.releases == 1)
        }
        print("PreparedBoundaryJourney passed 6 synthetic lifetimes")
    }
}
#endif
