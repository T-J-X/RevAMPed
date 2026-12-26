import Foundation
import RevAMPedDomain
import Testing
@testable import PlaybackKit

/// The same incoming owner/factory consumed by PlaybackController. Assets are
/// retained byte adapters, never a claim about decoding or an audible boundary.
@MainActor @Suite(.serialized)
struct PlaybackLookaheadTests {
    @Test func distinctSameFileAcquisitionsTransferWholeLifecycleWithoutResolvingAgain() async throws {
        let file = try LookaheadFile(); defer { file.remove() }
        let releases = LookaheadCounter(), calls = LookaheadCounter()
        let factory = PreparedPlaybackAssetFactory(), current = PlaybackSourceLifecycle()
        let box = LookaheadContext(), owner = PlaybackTransitionCoordinator(factory: factory)
        let first = PlaybackSourceAcquisition(source: .local(file.url)) { await releases.increment() }
        let second = PlaybackSourceAcquisition(source: .local(file.url)) { await releases.increment() }
        let outgoingTicket = PlaybackSourceResolutionTicket(generation: box.capture.generation, entry: box.capture.outgoing)
        let (outgoingClaim, retainedCurrent) = try await current.prepare(ticket: outgoingTicket,
            using: .acquisition { _ in first }, currentTicket: { outgoingTicket }) { claim in
                try await factory.prepare(claim: claim, isCurrent: { true })
            }
        let expectedIncoming = box.capture.incoming
        owner.prepare(capture: box.capture, using: .acquisition { entry in
            #expect(entry == expectedIncoming)
            await calls.increment(); return second
        }, currentCapture: { box.capture })
        await owner.waitForPreparation()
        #expect(owner.state == .assetPrepared && first.state == .consumed && second.state == .consumed)
        #expect(first.id != second.id && current.active?.receipt == outgoingClaim.receipt)
        #expect(await releases.value == 0)
        #expect(await calls.value == 1)
        let preparedCandidate = owner.takeForPromotion(capture: box.capture, currentCapture: { box.capture })
        let prepared = try #require(preparedCandidate)
        #expect(prepared.lifetime !== current && prepared.claim.acquisition === second)
        #expect(prepared.asset.asset.url.scheme == "revamped-local")
        #expect(owner.takeForPromotion(capture: box.capture, currentCapture: { box.capture }) == nil)
        #expect(!owner.adopt(prepared, retiring: current))
        current.retireCurrent()
        #expect(owner.adopt(prepared, retiring: current))
        try await owner.waitUntilRetired(context: owner.contextID)
        #expect(first.state == .released && second.state == .consumed)
        #expect(await releases.value == 1)
        #expect(await calls.value == 1)
        #expect(retainedCurrent.asset.url.scheme == "revamped-local")
        prepared.lifetime.retireCurrent()
        try await prepared.lifetime.waitUntilAvailable(context: prepared.lifetime.contextID)
        #expect(await releases.value == 2)
        #expect(await calls.value == 1)
        #expect(second.state == .released)
    }

    @Test func ignoredCancellationKeepsCapacityUntilLateSuccessActuallyCloses() async throws {
        let box = LookaheadContext(), gate = LookaheadResolverGate(), calls = LookaheadCounter(), releases = LookaheadCounter()
        defer { gate.finish(error: true) }
        var factories = 0
        let factory = PreparedPlaybackAssetFactory(makeLocal: {
            factories += 1; return ManagedLocalMediaLoader()
        })
        let owner = PlaybackTransitionCoordinator(factory: factory)
        let source = PlaybackSourceAcquisition(source: .local(URL(fileURLWithPath: "/unused-finite-lookahead.bin"))) { await releases.increment() }
        let resolve: PlaybackSourceResolver = .acquisition { _ in
            await calls.increment(); return try await gate.resolve()
        }
        owner.prepare(capture: box.capture, using: resolve, currentCapture: { box.capture })
        try await gate.entered.wait()
        box.capture = lookaheadCapture(replacing: box.capture, change: .queueRevision)
        owner.retireIncoming()
        let context = owner.contextID
        owner.prepare(capture: box.capture, using: resolve, currentCapture: { box.capture })
        #expect(owner.state == .retiring && factories == 0)
        #expect(await calls.value == 1)
        #expect(await releases.value == 0)
        gate.finish(source: source)
        try await owner.waitUntilRetired(context: context)
        #expect(source.state == .released && factories == 0)
        #expect(await calls.value == 1)
        #expect(await releases.value == 1)
        #expect(owner.state == .empty)
    }

    @Test func deliberateResumeCanPrepareSameBoundaryAfterActualRetirement() async throws {
        let file = try LookaheadFile(); defer { file.remove() }
        let box = LookaheadContext(), owner = PlaybackTransitionCoordinator(), calls = LookaheadCounter(), releases = LookaheadCounter()
        let first = PlaybackSourceAcquisition(source: .local(file.url)) { await releases.increment() }
        let second = PlaybackSourceAcquisition(source: .local(file.url)) { await releases.increment() }
        owner.prepare(capture: box.capture, using: .acquisition { _ in await calls.increment(); return first }, currentCapture: { box.capture })
        await owner.waitForPreparation()
        owner.retireIncoming()
        try await owner.waitUntilRetired(context: owner.contextID)
        // Unchanged periodic notifications keep the failed/cancelled attempt fence.
        owner.prepare(capture: box.capture, using: .acquisition { _ in await calls.increment(); return second }, currentCapture: { box.capture })
        #expect(await calls.value == 1)
        owner.permitNewAttempt() // same production operation used by explicit resume
        owner.prepare(capture: box.capture, using: .acquisition { _ in await calls.increment(); return second }, currentCapture: { box.capture })
        await owner.waitForPreparation()
        #expect(await calls.value == 2)
        #expect(owner.state == .assetPrepared && first.state == .released && second.state == .consumed)
        owner.retireIncoming(); try await owner.waitUntilRetired(context: owner.contextID)
        #expect(await releases.value == 2)
    }

    @Test(arguments: LookaheadChange.allCases, [false, true])
    fileprivate func completeBoundaryRejectsEveryObsoleteResolverResult(change: LookaheadChange, providerError: Bool) async throws {
        let box = LookaheadContext(), gate = LookaheadResolverGate(), releases = LookaheadCounter()
        defer { gate.finish(error: true) }
        var factories = 0
        let owner = PlaybackTransitionCoordinator(factory: PreparedPlaybackAssetFactory(makeLocal: {
            factories += 1; return ManagedLocalMediaLoader()
        }))
        let source = PlaybackSourceAcquisition(source: .local(URL(fileURLWithPath: "/unused-finite-lookahead.bin"))) { await releases.increment() }
        owner.prepare(capture: box.capture, using: .acquisition { _ in try await gate.resolve() }, currentCapture: { box.capture })
        try await gate.entered.wait()
        box.capture = lookaheadCapture(replacing: box.capture, change: change)
        gate.finish(source: source, error: providerError)
        await owner.waitForPreparation()
        try await owner.waitUntilRetired(context: owner.contextID)
        #expect(factories == 0 && owner.state != .assetPrepared)
        #expect(await releases.value == (providerError ? 0 : 1))
        if providerError { try await source.close() }
        #expect(source.state == .released)
    }

    @Test func queueABAUsesFreshRevisionIdentityEvenWhenBothOccurrencesReturn() async throws {
        let box = LookaheadContext(), original = box.capture, gate = LookaheadResolverGate(), releases = LookaheadCounter()
        defer { gate.finish(error: true) }
        let owner = PlaybackTransitionCoordinator()
        let source = PlaybackSourceAcquisition(source: .local(URL(fileURLWithPath: "/unused-finite-lookahead.bin"))) { await releases.increment() }
        owner.prepare(capture: original, using: .acquisition { _ in try await gate.resolve() }, currentCapture: { box.capture })
        try await gate.entered.wait()
        box.capture = lookaheadCapture(replacing: original, change: .incomingRecording)
        box.capture = lookaheadCapture(replacing: original, change: .queueRevisionID)
        #expect(box.capture.outgoing == original.outgoing && box.capture.incoming == original.incoming)
        gate.finish(source: source)
        await owner.waitForPreparation(); try await owner.waitUntilRetired(context: owner.contextID)
        #expect(source.state == .released && owner.state != .assetPrepared)
        #expect(await releases.value == 1)
    }

    @Test func downloadedOnlyCannotReachRemoteFactoryAndDoesNotRetireHealthyCurrent() async throws {
        let box = LookaheadContext(), releases = LookaheadCounter(), current = PlaybackSourceLifecycle()
        box.capture = lookaheadCapture(replacing: box.capture, change: .incomingPolicy)
        let existing = PlaybackSourceAcquisition(source: .local(URL(fileURLWithPath: "/current-owned-reference.bin"))) {}
        let ticket = PlaybackSourceResolutionTicket(generation: box.capture.generation, entry: box.capture.outgoing)
        _ = try await current.prepare(ticket: ticket, using: .acquisition { _ in existing }, currentTicket: { ticket }) { _ in () }
        var factories = 0
        let factory = PreparedPlaybackAssetFactory(makeRemote: { request in
            factories += 1; return try AuthorizedMediaLoader(authorization: request)
        })
        let owner = PlaybackTransitionCoordinator(factory: factory)
        let incoming = PlaybackSourceAcquisition(source: .remote(lookaheadAuthorization())) { await releases.increment() }
        owner.prepare(capture: box.capture, using: .acquisition { _ in incoming }, currentCapture: { box.capture })
        await owner.waitForPreparation(); try await owner.waitUntilRetired(context: owner.contextID)
        #expect(factories == 0 && incoming.state == .released && owner.state == .declined)
        #expect(existing.state == .consumed && current.active?.acquisition === existing)
        #expect(await releases.value == 1)
        current.retireCurrent(); try await current.waitUntilAvailable(context: current.contextID)
    }

    @Test func capturedExpiryRetiresIgnoredResolverAndOldExpiryCannotRetireReadyAsset() async throws {
        let file = try LookaheadFile(); defer { file.remove() }
        let box = LookaheadContext(), gate = LookaheadResolverGate(), releases = LookaheadCounter()
        defer { gate.finish(error: true) }
        let owner = PlaybackTransitionCoordinator()
        let firstCapture = box.capture
        let unused = PlaybackSourceAcquisition(source: .local(file.url)) { await releases.increment() }
        owner.prepare(capture: firstCapture, using: .acquisition { _ in try await gate.resolve() }, currentCapture: { box.capture })
        try await gate.entered.wait()
        // Delivers the same internal expiry callback used by the production timer;
        // it proves expiry fencing, not wall-clock scheduler precision.
        owner.preparationDeadlineReached(capture: firstCapture)
        #expect(owner.state == .retiring)
        gate.finish(source: unused)
        try await owner.waitUntilRetired(context: owner.contextID)
        #expect(unused.state == .released)
        box.capture = lookaheadCapture(replacing: firstCapture, change: .completionCycle)
        let ready = PlaybackSourceAcquisition(source: .local(file.url)) { await releases.increment() }
        owner.prepare(capture: box.capture, using: .acquisition { _ in ready }, currentCapture: { box.capture })
        await owner.waitForPreparation()
        owner.preparationDeadlineReached(capture: firstCapture)
        owner.preparationDeadlineReached(capture: box.capture)
        #expect(owner.state == .assetPrepared && ready.state == .consumed)
        owner.retireIncoming(); try await owner.waitUntilRetired(context: owner.contextID)
        #expect(await releases.value == 2)
    }

    @Test func failedOutgoingByteDrainBlocksNewLookaheadAndNeverRetriesRelease() async throws {
        let file = try LookaheadFile(); defer { file.remove() }
        let box = LookaheadContext(), old = PlaybackSourceLifecycle(), releases = LookaheadCounter(), calls = LookaheadCounter()
        let oldSource = PlaybackSourceAcquisition(source: .local(file.url)) { await releases.increment() }
        let oldTicket = PlaybackSourceResolutionTicket(generation: box.capture.generation, entry: box.capture.outgoing)
        let borrower = LookaheadFailedDrain()
        _ = try await old.prepare(ticket: oldTicket, using: .acquisition { _ in oldSource }, currentTicket: { oldTicket }) { claim in
            try claim.acquisition.register(borrower, receipt: claim.receipt)
        }
        let owner = PlaybackTransitionCoordinator()
        let incoming = PlaybackSourceAcquisition(source: .local(file.url)) { await releases.increment() }
        owner.prepare(capture: box.capture, using: .acquisition { _ in incoming }, currentCapture: { box.capture })
        await owner.waitForPreparation()
        let promotionCandidate = owner.takeForPromotion(capture: box.capture, currentCapture: { box.capture })
        let promotion = try #require(promotionCandidate)
        old.retireCurrent(); #expect(owner.adopt(promotion, retiring: old))
        do { try await owner.waitUntilRetired(context: owner.contextID); Issue.record("Failed outgoing drain lost custody") }
        catch { #expect(error is CancellationError) }
        #expect(owner.state == .blocked && owner.lastReleaseFailure != nil)
        #expect(oldSource.state == .releaseFailed && !oldSource.isByteDrainComplete && borrower.drains == 1)
        #expect(await releases.value == 0 && incoming.state == .consumed)
        box.capture = lookaheadCapture(replacing: box.capture, change: .generation)
        owner.prepare(capture: box.capture, using: .acquisition { _ in await calls.increment(); return incoming }, currentCapture: { box.capture })
        #expect(await calls.value == 0 && borrower.drains == 1)
        promotion.lifetime.retireCurrent()
        try await promotion.lifetime.waitUntilAvailable(context: promotion.lifetime.contextID)
        #expect(await releases.value == 1 && oldSource.state == .releaseFailed)
    }

    @Test func terminalReleaseFailureIsRecordedWithoutRetryAndDoesNotOccupyUndrainedCapacity() async throws {
        let file = try LookaheadFile(); defer { file.remove() }
        let box = LookaheadContext(), owner = PlaybackTransitionCoordinator(), calls = LookaheadCounter()
        let source = PlaybackSourceAcquisition(source: .local(file.url)) {
            await calls.increment(); throw LookaheadFailure.release
        }
        owner.prepare(capture: box.capture, using: .acquisition { _ in source }, currentCapture: { box.capture })
        await owner.waitForPreparation()
        owner.retireIncoming(); try await owner.waitUntilRetired(context: owner.contextID)
        owner.retireIncoming(); try await owner.waitUntilRetired(context: owner.contextID)
        #expect(source.state == .releaseFailed && source.isByteDrainComplete && owner.lastReleaseFailure != nil)
        #expect(await calls.value == 1)
    }

    @Test func coldRestorePauseAndCompatibilityCallbacksNeverResolveLookahead() async throws {
        let controller = PlaybackController(), calls = LookaheadCounter(), box = LookaheadContext()
        let snapshot = QueueSnapshot(entries: [box.capture.outgoing, box.capture.incoming], currentID: box.capture.outgoing.id)
        controller.restore(entries: snapshot, acquisitionResolver: { _ in
            await calls.increment(); throw MusicError.serverUnavailable
        })
        controller.pause(); controller.repeatMode = .all
        controller.move(box.capture.incoming.id, before: box.capture.outgoing.id)
        controller.seek(to: 4); controller.setSleepTimer(endOfTrack: true)
        #expect(controller.phase == .paused && !controller.isPlaybackRequested)
        #expect(await calls.value == 0)
        controller.clear()
        let owner = PlaybackTransitionCoordinator()
        owner.prepare(capture: box.capture, using: .legacyTrack { _ in
            await calls.increment(); throw MusicError.serverUnavailable
        }, currentCapture: { box.capture })
        owner.prepare(capture: box.capture, using: .queueEntry { _ in
            await calls.increment(); throw MusicError.serverUnavailable
        }, currentCapture: { box.capture })
        await owner.waitForPreparation()
        #expect(await calls.value == 0 && owner.state == .empty)
    }
}

private actor LookaheadCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}
private enum LookaheadFailure: Error { case provider, release, drain, deadline }
@MainActor private final class LookaheadContext { var capture = lookaheadCapture() }
@MainActor private final class LookaheadFailedDrain: PlaybackSourceByteBorrower {
    private(set) var drains = 0
    func retire() {}
    func retireAndDrain() async throws { drains += 1; throw LookaheadFailure.drain }
}
@MainActor private final class LookaheadEvent {
    private var signalled = false
    private var waiter: CheckedContinuation<Void, any Error>?
    private var deadline: Task<Void, Never>?
    func signal() {
        signalled = true; deadline?.cancel(); deadline = nil
        let completion = waiter; waiter = nil; completion?.resume()
    }
    func wait() async throws {
        if signalled { return }
        try await withCheckedThrowingContinuation { continuation in
            waiter = continuation
            deadline = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                guard let self else { return }
                let completion = waiter; waiter = nil
                completion?.resume(throwing: LookaheadFailure.deadline)
            }
        }
    }
}
@MainActor private final class LookaheadResolverGate {
    let entered = LookaheadEvent()
    private var continuation: CheckedContinuation<PlaybackSourceAcquisition, any Error>?
    private var deadline: Task<Void, Never>?
    func resolve() async throws -> PlaybackSourceAcquisition {
        guard continuation == nil else { throw LookaheadFailure.provider }
        return try await withCheckedThrowingContinuation { pending in
            continuation = pending; entered.signal()
            deadline = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                self?.finish(error: true)
            }
        }
    }
    func finish(source: PlaybackSourceAcquisition? = nil, error: Bool = false) {
        deadline?.cancel(); deadline = nil
        let completion = continuation; continuation = nil
        if !error, let source { completion?.resume(returning: source) }
        else { completion?.resume(throwing: LookaheadFailure.provider) }
    }
}
private struct LookaheadFile {
    let root: URL
    let url: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-lookahead-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        url = root.appendingPathComponent("unencoded.bin")
        try Data((0..<64).map { UInt8($0) }).write(to: url)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}
private enum LookaheadChange: CaseIterable, Sendable {
    case generation, registration, queueRevision, queueRevisionID, completionCycle
    case outgoingRecording, incomingRecording, incomingPolicy, repeatMode, output, route, routeContext
}
private func lookaheadCapture() -> PlaybackLookaheadCapture {
    .init(generation: UUID(), registrationID: UUID(), queueRevision: 1, queueRevisionID: UUID(),
          completionCycle: UUID(), outgoing: lookaheadEntry("one"), incoming: lookaheadEntry("two"),
          repeatMode: .off, outputGeneration: UUID(), routeGeneration: UUID(), routeContext: nil)
}
private func lookaheadCapture(replacing value: PlaybackLookaheadCapture, change: LookaheadChange) -> PlaybackLookaheadCapture {
    .init(generation: change == .generation ? UUID() : value.generation,
          registrationID: change == .registration ? UUID() : value.registrationID,
          queueRevision: change == .queueRevision ? value.queueRevision + 1 : value.queueRevision,
          queueRevisionID: change == .queueRevisionID ? UUID() : value.queueRevisionID,
          completionCycle: change == .completionCycle ? UUID() : value.completionCycle,
          outgoing: change == .outgoingRecording ? lookaheadEntry("different-outgoing", id: value.outgoing.id) : value.outgoing,
          incoming: change == .incomingRecording ? lookaheadEntry("different-incoming", id: value.incoming.id) :
              (change == .incomingPolicy ? .init(id: value.incoming.id, track: value.incoming.track, playbackPolicy: .downloadedOnly) : value.incoming),
          repeatMode: change == .repeatMode ? .all : value.repeatMode,
          outputGeneration: change == .output ? UUID() : value.outputGeneration,
          routeGeneration: change == .route ? UUID() : value.routeGeneration,
          routeContext: change == .routeContext ? UUID() : value.routeContext)
}
private func lookaheadEntry(_ key: String, id: UUID = UUID()) -> QueueEntry {
    .init(id: id, track: .init(id: .init(account: "fixture", server: "finite", library: "music", key: key), title: key, artist: "Fixture", album: "Synthetic"))
}
private func lookaheadAuthorization() -> AuthorizedRequest {
    .init(url: URL(string: "https://lookahead-fixture.invalid/original")!, headers: ["X-RevAMPed-Fixture": "finite-only"])
}
