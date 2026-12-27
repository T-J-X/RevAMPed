#if os(Linux)
import Foundation
import RevAMPedDomain
import Testing
@testable import PlaybackKit

@MainActor @Suite("One finite PCM render clock")
struct PCMPlaybackTransportTests {
    typealias Fixture = FinitePCMFixture

    private func render(_ owner: PCMPlaybackTransport, _ state: PCMManualControls, _ queue: inout PlaybackQueue,
                        _ count: Int,
                        _ values: inout [Float]) -> PCMPlaybackTransport.Receipt? {
        values.withUnsafeMutableBufferPointer { buffer in
            owner.render(into: buffer, frames: UInt32(count), controls: state, queue: &queue)
        }
    }

    @Test func exactIntegerPCMWithAuthoredSilenceSurvivesEveryPartition() async throws {
        for (rate, channels, count) in [(8_000, 1, 1), (44_100, 2, 7), (48_000, 2, 127),
                                        (96_000, 2, 4_096), (192_000, 1, 16_384)] {
            let f = try Fixture(channels: channels, rate: rate)
            let original = f.expected.count * 4
            #expect(f.budget.retainedBytes == original)
            var queue = f.queue
            let owner = try #require(f.start())
            #expect(f.budget.retainedBytes == 2 * original)
            #expect(f.start() == nil)
            #expect(owner.setPaused(false, controls: f.controls, queue: queue))
            var cursor = 0, eventsA = 0, eventsB = 0
            var actual = [Float]()
            let total = f.expected.count / channels
            while cursor < total {
                var output = [Float](repeating: 9, count: count * channels)
                let receipt = try #require(render(owner, f.controls, &queue, count, &output))
                let n = min(count, total - cursor)
                let nA = min(n, max(0, f.split - cursor))
                let valid = receipt.firstFrame == UInt64(cursor) && receipt.nextFrame == UInt64(cursor + n) &&
                    receipt.rendered == UInt32(n) && receipt.consumedA == UInt32(nA) &&
                    receipt.consumedB == UInt32(n - nA) && receipt.positionB == UInt64(max(0, cursor + n - f.split))
                if !valid { Issue.record("Incorrect receipt at frame \(cursor)"); break }
                if receipt.completedA { eventsA += 1 }
                if receipt.completedB { eventsB += 1 }
                actual.append(contentsOf: output.prefix(n * channels))
                if n < count { #expect(output.dropFirst(n * channels).allSatisfy { $0 == 0 }) }
                cursor += n
            }
            #expect(actual == f.expected)
            #expect(cursor == 8_202 && eventsA == 1 && eventsB == 1 && owner.retired)
            #expect(queue.revision == f.queue.revision + 1 && queue.revisionID != f.queue.revisionID)
            #expect(queue.current == f.ticket.boundary.incoming)
            #expect(queue.snapshot.position == 4_109 / Double(rate))
            #expect(f.budget.retainedBytes == original)
            await f.close()
        }
    }

    @Test func crossingTheBoundaryReleasesOnlyTheFinishedVoice() async throws {
        let f = try Fixture(sameRecording: true)
        var queue = f.queue
        let owner = try #require(f.start())
        var out = [Float](repeating: 42, count: 8_192)
        let held = try #require(render(owner, f.controls, &queue, 4_096, &out))
        #expect(held.rendered == 0 && held.nextFrame == 0 && out.allSatisfy { $0 == 0 })
        #expect(owner.setPaused(false, controls: f.controls, queue: queue))
        let split = try #require(render(owner, f.controls, &queue, 4_096, &out))
        #expect(split.consumedA == 4_093 && split.consumedB == 3 && split.completedA)
        #expect(split.positionB == 3 && !split.completedB)
        #expect(queue.current == f.ticket.boundary.incoming && queue.snapshot.position == 3.0 / 48_000)
        let selectedRevision = queue.revisionID
        #expect(f.budget.retainedBytes == f.expected.count * 4 + 4_109 * 8)
        _ = await f.a.0.acquisition.close(receipt: f.a.0.receipt)
        #expect(f.a.0.acquisition.state == .released && f.b.0.acquisition.state == .consumed)
        let next = try #require(render(owner, f.controls, &queue, 31, &out))
        #expect(next.positionB == 34 && next.consumedA == 0 && !next.completedA)
        #expect(queue.revisionID == selectedRevision && queue.snapshot.position == 34.0 / 48_000)
        #expect(Array(out.prefix(62)) == Array(f.expected[8192..<8254]))
        owner.retire()
        await f.close()
    }

    @Test func pauseFreezesBothClockAndPersistentPostMixEQ() async throws {
        let f = try Fixture()
        func collect(_ pause: Bool) throws -> [Float] {
            var queue = f.queue
            let owner = try #require(f.start(.bassBoost))
            #expect(owner.setPaused(false, controls: f.controls, queue: queue))
            var result = [Float]()
            for size in [4092, 117, 3993] {
                var output = [Float](repeating: -3, count: size * 2)
                if size == 117 && pause {
                    #expect(owner.setPaused(true, controls: f.controls, queue: queue))
                    let wait = try #require(render(owner, f.controls, &queue, size, &output))
                    #expect(wait.firstFrame == 4092 && wait.nextFrame == 4092 && wait.rendered == 0)
                    #expect(output.allSatisfy { $0 == 0 })
                    #expect(owner.setPaused(false, controls: f.controls, queue: queue))
                }
                let receipt = try #require(render(owner, f.controls, &queue, size, &output))
                #expect(receipt.rendered == UInt32(size))
                result += output
            }
            #expect(owner.retired)
            return result
        }
        let active = try collect(false)
        #expect(active != f.expected)
        #expect(try collect(true) == active)
        await f.close()
    }

    @Test func skipsAndExpiredAdmissionsNeverForgeCompletionOrPosition() async throws {
        let f = try Fixture()
        var out = [Float](repeating: 5, count: 40)
        for changed in [false, true] {
            var queue = f.queue
            let owner = try #require(f.start())
            #expect(owner.setPaused(false, controls: f.controls, queue: queue))
            #expect(render(owner, f.controls, &queue, 21, &out) == nil)
            #expect(owner.nextFrame == 0)
            #expect(render(owner, f.controls, &queue, 20, &out)?.nextFrame == 20)
            if !changed { owner.retire() }
            let before = out
            var state = f.controls
            if changed { state.transportEpoch = UUID() }
            #expect(render(owner, state, &queue, 20, &out) == nil)
            #expect(owner.retired && owner.nextFrame == 20 && out == before)
            #expect(!owner.setPaused(false, controls: f.controls, queue: queue))
            owner.retire()
            #expect(f.budget.retainedBytes == f.expected.count * 4)
        }
        await f.close()
    }

    @Test(arguments: [false, true])
    func pauseRejectsARecreatedQueueOrSameOccurrenceReselection(recreate: Bool) async throws {
        let f = try Fixture()
        var queue = f.queue
        let owner = try #require(f.start())
        #expect(owner.setPaused(false, controls: f.controls, queue: queue))
        if recreate {
            queue = PlaybackQueue(snapshot: queue.snapshot, initialRevision: queue.revision)
            #expect(queue.revision == f.queue.revision)
        } else {
            queue.select(f.ticket.boundary.outgoing.id)
        }
        #expect(queue.snapshot == f.queue.snapshot && queue.revisionID != f.queue.revisionID)
        #expect(!owner.setPaused(true, controls: f.controls, queue: queue))
        #expect(owner.retired && owner.nextFrame == 0)
        await f.close()
    }

    @Test func aManualPairReservesOneUsableQueueRevision() async throws {
        let f = try Fixture()
        let b = f.ticket.boundary
        for revision in [UInt64.max - 2, UInt64.max - 1, UInt64.max] {
            let queue = PlaybackQueue(snapshot: f.queue.snapshot, initialRevision: revision)
            let boundary = PlaybackLookaheadCapture(generation: b.generation, registrationID: b.registrationID,
                queueRevision: queue.revision, queueRevisionID: queue.revisionID, completionCycle: b.completionCycle,
                outgoing: b.outgoing, incoming: b.incoming, repeatMode: b.repeatMode,
                outputGeneration: b.outputGeneration, routeGeneration: b.routeGeneration, routeContext: b.routeContext)
            let admitted = PCMManualAdmission(boundary: boundary, queue: queue, timer: f.timer,
                intent: .newStart, mode: .gapless, transportEpoch: f.ticket.transportEpoch)
            #expect((admitted != nil) == (revision == UInt64.max - 2))
        }
        await f.close()
    }

    @Test func cancelledPullCannotSelectOrWritePastTheSplit() async throws {
        let f = try Fixture()
        let owner = try #require(f.start())
        let task = Task { @MainActor in
            var queue = f.queue
            var out = [Float](repeating: 3, count: f.expected.count)
            #expect(owner.setPaused(false, controls: f.controls, queue: queue))
            let first = try #require(render(owner, f.controls, &queue, f.split - 1, &out))
            let before = out, stamp = queue.revisionID, snapshot = queue.snapshot
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(render(owner, f.controls, &queue, 127, &out) == nil)
            #expect(queue.snapshot == snapshot && queue.revisionID == stamp)
            #expect(out == before && owner.retired && owner.nextFrame == first.nextFrame)
        }
        try await task.value
        await f.close()
    }

    @Test func sourceRetirementStopsAnEnteredPairBeforeTheNextRead() async throws {
        for incoming in [true, false] {
            let f = try Fixture()
            var queue = f.queue
            let owner = try #require(f.start())
            #expect(owner.setPaused(false, controls: f.controls, queue: queue))
            let claim = incoming ? f.b.0 : f.a.0
            claim.acquisition.beginRetirement(receipt: claim.receipt)
            var out = [Float](repeating: 5, count: 10)
            #expect(render(owner, f.controls, &queue, 5, &out) == nil)
            #expect(owner.retired && owner.nextFrame == 0 && out.allSatisfy { $0 == 5 })
            #expect(f.start() == nil)
            await f.close()
        }
    }

    @Test func exactSplitBelongsToSecondOccurrenceAtPositionZero() async throws {
        let f = try Fixture(sameRecording: true)
        var queue = f.queue
        let owner = try #require(f.start())
        var out = [Float](repeating: -9, count: f.expected.count)
        #expect(owner.setPaused(false, controls: f.controls, queue: queue))
        let a = try #require(render(owner, f.controls, &queue, f.split, &out))
        #expect(a.completedA && a.consumedB == 0 && a.positionB == 0)
        #expect(queue.current == f.ticket.boundary.incoming && queue.snapshot.position == 0)
        #expect(queue.current?.id != f.queue.current?.id && queue.current?.track.id == f.queue.current?.track.id)
        let stamp = queue.revisionID
        #expect(owner.setPaused(true, controls: f.controls, queue: queue))
        let held = try #require(render(owner, f.controls, &queue, 7, &out))
        #expect(held.rendered == 0 && !held.completedA && queue.snapshot.position == 0)
        #expect(owner.setPaused(false, controls: f.controls, queue: queue))
        let b = try #require(render(owner, f.controls, &queue, 4_109, &out))
        #expect(b.completedB && !b.completedA && queue.revisionID == stamp)
        #expect(queue.snapshot.position == 4_109.0 / 48_000 && owner.retired)
        let before = out
        #expect(render(owner, f.controls, &queue, 1, &out) == nil)
        #expect(out == before && queue.revisionID == stamp)
        await f.close()
    }

    enum ExternalChange: CaseIterable {
        case selectA, selectB, editAndUndo, seek, registration, generation, completionCycle, output
        case route, routeContext, epoch, repeatPolicy, overlap, armedTimer, cancelledTimer
    }

    @Test(arguments: ExternalChange.allCases, [false, true])
    func liveChangesRetireBeforeAnotherSample(change: ExternalChange, crossed: Bool) async throws {
        let f = try Fixture(sameRecording: true)
        var queue = f.queue
        var state = f.controls
        let owner = try #require(f.start())
        var out = [Float](repeating: -9, count: f.expected.count)
        #expect(owner.setPaused(false, controls: state, queue: queue))
        let n = crossed ? f.split + 126 : f.split - 1
        let receipt = try #require(render(owner, state, &queue, n, &out))
        #expect(receipt.completedA == crossed)
        #expect(queue.snapshot.position == Double(crossed ? 126 : n) / 48_000)
        switch change {
        case .selectA: queue.select(f.ticket.boundary.outgoing.id)
        case .selectB: queue.select(f.ticket.boundary.incoming.id)
        case .editAndUndo:
            let before = queue.snapshot
            queue.append([f.ticket.boundary.incoming.track])
            queue.undo()
            #expect(queue.snapshot == before)
        case .seek: queue.setPosition(0.031)
        case .registration: state.registrationID = UUID()
        case .generation: state.generation = UUID()
        case .completionCycle: state.completionCycle = UUID()
        case .output: state.outputGeneration = UUID()
        case .route: state.routeGeneration = UUID()
        case .routeContext: state.routeContext = UUID()
        case .epoch: state.transportEpoch = UUID()
        case .repeatPolicy: state.repeatMode = .one
        case .overlap: state.mode = .crossfade(seconds: 1)
        case .armedTimer, .cancelledTimer:
            let armed = state.timer.configure(queue: queue, endOfTrack: true)
            #expect(armed)
            if change == .cancelledTimer { state.timer.configure(queue: queue) }
        }
        let latest = queue.snapshot, stamp = queue.revisionID
        let original = out
        #expect(render(owner, state, &queue, 127, &out) == nil)
        #expect(out == original && owner.retired && owner.nextFrame == UInt64(n))
        #expect(queue.snapshot == latest && queue.revisionID == stamp)
        #expect(!owner.setPaused(false, controls: f.controls, queue: queue))
        await f.close()
    }

    @Test func malformedWindowsAndDuplicateReceiptsRollbackCopyPins() async throws {
        for error in Fixture.Defect.allCases {
            let f = try Fixture(defect: error)
            let original = f.budget.retainedBytes
            #expect(f.start() == nil, "Accepted invalid voice \(error)")
            #expect(f.budget.retainedBytes == original)
            await f.close()
        }
        let f = try Fixture()
        #expect(PCMPlaybackTransport.prepareFixture(f.ticket, current: f.a, next: f.a) == nil)
        let other = PlaybackSourceClaim(acquisition: f.a.0.acquisition, receipt: f.b.0.receipt)
        #expect(!other.acquisition.holdsManagedClaim(other))
        await f.close()
    }

    @Test func combinedVoiceBudgetRespectsTheExactByteLimitAndUnwindsOnDeinit() async throws {
        for delta in [-1, 0] {
            let f = try Fixture(budgetBytes: 8_202 * 8 * 2 + delta)
            let initial = f.budget.retainedBytes
            do {
                let transport = f.start()
                #expect((transport != nil) == (delta == 0))
                withExtendedLifetime(transport) {
                    #expect(f.budget.retainedBytes == initial * (delta == 0 ? 2 : 1))
                }
            }
            #expect(f.budget.retainedBytes == initial)
            await f.close()
        }
    }

    @Test func noImplicitStartOnRestoreRepeatedQueueSleepOrOverlap() async throws {
        let f = try Fixture()
        let boundary = f.ticket.boundary
        func admits(_ intent: PCMManualAdmission.Intent = .newStart, mode: PreparedBoundaryMode = .gapless,
                    queue: PlaybackQueue? = nil, timer: PlaybackSleepTimer? = nil) -> Bool {
            PCMManualAdmission(boundary: boundary, queue: queue ?? f.queue, timer: timer ?? f.timer,
                               intent: intent, mode: mode, transportEpoch: UUID()) != nil
        }
        #expect(admits())
        #expect(!admits(.restore) && !admits(.seek) && !admits(.resume))
        #expect(!admits(mode: .crossfade(seconds: 4)) && !admits(mode: .smart(maximumSeconds: 6)))
        var timer = f.timer
        let armed = timer.configure(queue: f.queue, endOfTrack: true)
        #expect(armed && !admits(timer: timer))
        var queue = f.queue
        let restored = queue.replace(entries: f.queue.snapshot.entries, startingAt: f.queue.snapshot.currentID)
        #expect(restored && !admits(queue: queue))
        await f.close()
    }
}
#endif
