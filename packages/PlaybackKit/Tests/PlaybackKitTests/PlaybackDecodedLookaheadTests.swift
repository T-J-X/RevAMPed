import Foundation
import RevAMPedDomain
import Testing
@testable import PlaybackKit

/// Exercises the ordinary coordinator and actual factory/native requested ranges.
/// No alternate prepared callback, AVPlayer, audio engine or live HTTP is used.
@MainActor @Suite
struct PlaybackDecodedLookaheadTests {
    @Test func ordinaryIncomingReallyDecodesBeforePromotionAndTransfersItsExactReceipt() async throws {
        let fixture = try PCMDecodeFile(); defer { fixture.remove() }
        let ranges = PCMDecodeRanges(bytes: fixture.bytes), capture = pcmDecodeCapture()
        let releases = PCMDecodeCounter(), calls = PCMDecodeCounter()
        let factory = PreparedPlaybackAssetFactory(makeRemote: { request in
            try AuthorizedMediaLoader(authorization: request, transport: { request, count in
                try await ranges.send(request, count: count)
            })
        })
        let owner = PlaybackTransitionCoordinator(factory: factory)
        let source = PlaybackSourceAcquisition(source: .remote(pcmDecodeAuthorization())) { await releases.increment() }
        owner.prepare(capture: capture, using: .acquisition { entry in
            #expect(entry == capture.incoming); await calls.increment(); return source
        }, currentCapture: { capture })
        await owner.waitForPreparation()
        #expect(owner.state == .assetPrepared && source.state == .consumed)
        guard let promotion = owner.takeForPromotion(capture: capture, currentCapture: { capture }),
              let window = promotion.asset.decodedHead else {
            Issue.record("Ordinary incoming did not retain genuine decoded PCM")
            owner.retireIncoming(); try? await owner.waitUntilRetired(context: owner.contextID); return
        }
        #expect(window.capture == capture && window.receipt == promotion.claim.receipt)
        #expect(pcmDecodeSamples(window) == fixture.samples)
        #expect(await ranges.requests > 0)
        #expect(await calls.value == 1)
        let old = PlaybackSourceLifecycle()
        #expect(owner.adopt(promotion, retiring: old))
        #expect(promotion.claim.acquisition === source)
        #expect(await releases.value == 0)
        await pcmDecodeClose(promotion.lifetime)
        #expect(await releases.value == 1)
        #expect(source.state == .released)
    }

    @Test(arguments: PCMDecodeMutation.allCases, [false, true])
    func staleNativeCompletionCannotPrepareOrPromoteAcrossAnyFullCaptureBoundary(
        mutation: PCMDecodeMutation, lateError: Bool
    ) async throws {
        let fixture = try PCMDecodeFile(); defer { fixture.remove() }
        let entered = PCMDecodeEvent("ordinary incoming native range registered")
        let ranges = PCMDecodeRanges(bytes: fixture.bytes, hold: true, entered: entered)
        let box = PCMDecodeContext(), initial = box.capture
        let releases = PCMDecodeCounter(), calls = PCMDecodeCounter()
        let factory = PreparedPlaybackAssetFactory(makeRemote: { request in
            try AuthorizedMediaLoader(authorization: request, transport: { request, count in
                try await ranges.send(request, count: count)
            })
        })
        let owner = PlaybackTransitionCoordinator(factory: factory)
        let source = PlaybackSourceAcquisition(source: .remote(pcmDecodeAuthorization())) { await releases.increment() }
        owner.prepare(capture: initial, using: .acquisition { _ in await calls.increment(); return source },
                      currentCapture: { box.capture })
        do { try await entered.wait() }
        catch {
            await ranges.finish(error: true); owner.retireIncoming()
            try? await owner.waitUntilRetired(context: owner.contextID)
            throw error
        }
        box.capture = pcmDecodeMutate(initial, mutation)
        owner.retireIncoming()
        let retirement = owner.contextID
        #expect(owner.state == .retiring && source.state == .retiring)
        #expect(await releases.value == 0)
        owner.prepare(capture: box.capture, using: .acquisition { _ in await calls.increment(); return source },
                      currentCapture: { box.capture })
        #expect(await calls.value == 1) // held old work still owns the only incoming capacity
        await ranges.finish(error: lateError)
        try await owner.waitUntilRetired(context: retirement)
        #expect(source.state == .released && owner.state == .empty)
        #expect(await releases.value == 1)
        #expect(owner.takeForPromotion(capture: box.capture, currentCapture: { box.capture }) == nil)
        #expect(factory.retainedPCMBytes == 0)
    }

    @Test func capturedPreparationDeadlineRetainsNativeAndBytePinUntilActualHeldReturn() async throws {
        let fixture = try PCMDecodeFile(); defer { fixture.remove() }
        let entered = PCMDecodeEvent("deadline native range registered")
        let ranges = PCMDecodeRanges(bytes: fixture.bytes, hold: true, entered: entered)
        let capture = pcmDecodeCapture(), releases = PCMDecodeCounter()
        let factory = PreparedPlaybackAssetFactory(makeRemote: { request in
            try AuthorizedMediaLoader(authorization: request, transport: { request, count in
                try await ranges.send(request, count: count)
            })
        })
        let owner = PlaybackTransitionCoordinator(factory: factory)
        let source = PlaybackSourceAcquisition(source: .remote(pcmDecodeAuthorization())) { await releases.increment() }
        owner.prepare(capture: capture, using: .acquisition { _ in source }, currentCapture: { capture })
        do { try await entered.wait() }
        catch {
            await ranges.finish(error: true); owner.retireIncoming()
            try? await owner.waitUntilRetired(context: owner.contextID); throw error
        }
        owner.preparationDeadlineReached(capture: capture)
        let context = owner.contextID
        #expect(source.state == .retiring && owner.state == .retiring)
        #expect(await releases.value == 0)
        #expect(owner.takeForPromotion(capture: capture, currentCapture: { capture }) == nil)
        await ranges.finish()
        try await owner.waitUntilRetired(context: context)
        let releaseCount = await releases.value
        #expect(source.state == .released && releaseCount == 1)
        owner.prepare(capture: capture, using: .acquisition { _ in source }, currentCapture: { capture })
        #expect(owner.state == .empty) // the deadline does not clear the attempt fence
    }

    @Test func PCMDeclinePreservesGenuineCurrentAndNativeIncomingFallback() async throws {
        let fixture = try PCMDecodeFile(); defer { fixture.remove() }
        let capture = pcmDecodeCapture(), releases = PCMDecodeCounter()
        let factory = PreparedPlaybackAssetFactory(headRequest: .init(maximumBytes: 1))
        let current = PlaybackSourceLifecycle(), owner = PlaybackTransitionCoordinator(factory: factory)
        let first = PlaybackSourceAcquisition(source: .local(fixture.url)) { await releases.increment() }
        let second = PlaybackSourceAcquisition(source: .local(fixture.url)) { await releases.increment() }
        let (currentClaim, asset) = try await pcmDecodeAsset(first, capture: capture, owner: current,
                                                          factory: factory, entry: capture.outgoing)
        owner.prepare(capture: capture, using: .acquisition { _ in second }, currentCapture: { capture })
        await owner.waitForPreparation()
        #expect(first.state == .consumed && current.active?.receipt == currentClaim.receipt)
        #expect(asset.asset.url.scheme == "revamped-local")
        #expect(await releases.value == 0)
        guard let promotion = owner.takeForPromotion(capture: capture, currentCapture: { capture }) else {
            Issue.record("PCM decline removed native promotion custody")
            owner.retireIncoming(); try? await owner.waitUntilRetired(context: owner.contextID)
            await pcmDecodeClose(current); return
        }
        #expect(promotion.asset.decodedHead == nil && promotion.asset.decodedHeadDecline == .residencyBudget)
        #expect(promotion.claim.acquisition === second && second.state == .consumed)
        owner.discard(promotion)
        try await owner.waitUntilRetired(context: owner.contextID)
        #expect(first.state == .consumed && second.state == .released)
        await pcmDecodeClose(current)
        #expect(await releases.value == 2)
    }

    @Test func corruptIncomingRangesRetireWithoutDisturbingCurrentReceipt() async throws {
        let fixture = try PCMDecodeFile(); defer { fixture.remove() }
        let capture = pcmDecodeCapture(), releases = PCMDecodeCounter()
        let ranges = PCMDecodeRanges(bytes: fixture.bytes, corruptRange: true)
        let factory = PreparedPlaybackAssetFactory(makeRemote: { request in
            try AuthorizedMediaLoader(authorization: request, transport: { request, count in
                try await ranges.send(request, count: count)
            })
        })
        let current = PlaybackSourceLifecycle(), owner = PlaybackTransitionCoordinator(factory: factory)
        let first = PlaybackSourceAcquisition(source: .local(fixture.url)) { await releases.increment() }
        let second = PlaybackSourceAcquisition(source: .remote(pcmDecodeAuthorization())) { await releases.increment() }
        let (claim, _) = try await pcmDecodeAsset(first, capture: capture, owner: current,
                                               factory: factory, entry: capture.outgoing)
        owner.prepare(capture: capture, using: .acquisition { _ in second }, currentCapture: { capture })
        await owner.waitForPreparation()
        do { try await owner.waitUntilRetired(context: owner.contextID) }
        catch { await pcmDecodeClose(current); throw error }
        #expect(owner.state == .declined && second.state == .released)
        #expect(current.active?.receipt == claim.receipt && first.state == .consumed)
        #expect(owner.takeForPromotion(capture: capture, currentCapture: { capture }) == nil)
        #expect(await ranges.requests > 0)
        #expect(await releases.value == 1)
        await pcmDecodeClose(current)
        #expect(await releases.value == 2)
    }
}

@MainActor
private final class PCMDecodeContext { var capture = pcmDecodeCapture() }

enum PCMDecodeMutation: CaseIterable, Equatable, Sendable {
    case generation, registration, numericRevision, revisionID, completionCycle
    case incomingOccurrence, incomingValue, outgoingValue, incomingPolicy, outgoingPolicy
    case repeatMode, outputGeneration, routeGeneration, routeContext
}

private func pcmDecodeMutate(_ value: PlaybackLookaheadCapture, _ mutation: PCMDecodeMutation) -> PlaybackLookaheadCapture {
    func edited(_ entry: QueueEntry) -> QueueEntry {
        .init(id: entry.id, track: .init(id: entry.track.id, title: "Changed complete occurrence", artist: entry.track.artist, album: entry.track.album))
    }
    return .init(generation: mutation == .generation ? UUID() : value.generation,
                 registrationID: mutation == .registration ? UUID() : value.registrationID,
                 queueRevision: mutation == .numericRevision ? value.queueRevision + 1 : value.queueRevision,
                 queueRevisionID: mutation == .revisionID ? UUID() : value.queueRevisionID,
                 completionCycle: mutation == .completionCycle ? UUID() : value.completionCycle,
                 outgoing: mutation == .outgoingValue ? edited(value.outgoing)
                    : (mutation == .outgoingPolicy ? .init(id: value.outgoing.id, track: value.outgoing.track, playbackPolicy: .downloadedOnly) : value.outgoing),
                 incoming: mutation == .incomingValue ? edited(value.incoming)
                    : (mutation == .incomingOccurrence ? .init(track: value.incoming.track)
                        : (mutation == .incomingPolicy ? .init(id: value.incoming.id, track: value.incoming.track, playbackPolicy: .downloadedOnly) : value.incoming)),
                 repeatMode: mutation == .repeatMode ? .one : value.repeatMode,
                 outputGeneration: mutation == .outputGeneration ? UUID() : value.outputGeneration,
                 routeGeneration: mutation == .routeGeneration ? UUID() : value.routeGeneration,
                 routeContext: mutation == .routeContext ? UUID() : value.routeContext)
}
