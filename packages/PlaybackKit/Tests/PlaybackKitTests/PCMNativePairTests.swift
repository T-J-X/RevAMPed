import Foundation
import Observation
import RevAMPedDomain
@testable import PlaybackKit
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(AVFoundation)
import AVFoundation
import Testing
#endif

/// This same journey uses the original AVFoundation factory on Apple. Linux
/// substitutes only the decoder side of the factory in tests/LinuxAdapters.
/// All source bytes are generated here. Nothing opens a playback device.
@MainActor
enum PCMFiniteProof {
    enum Failure: Error { case fixture, admit, prepare, render, receipt, sample, ownership }

    enum Signal: String, Codable, Sendable { case authoredSilence, splitImpulses }

    enum Exercise: String, Codable, CaseIterable, Sendable {
        case cancelBeforeStart, cancelBeforeSplit, cancelAtSplit, cancelOnB, bothInOnePull
        case reentrantStop, lateDiscard, newPreparation
        case reentrantPause, reentrantEpochChange, reentrantRouteChange
        case retireAgainAfterSplit, retireAgainDuringAdoption

        var frames: Int {
            switch self {
            case .cancelBeforeStart: 0
            case .cancelBeforeSplit, .reentrantStop, .reentrantPause, .reentrantEpochChange, .reentrantRouteChange: 4_092
            case .cancelAtSplit: 4_093
            case .cancelOnB, .lateDiscard, .newPreparation, .retireAgainAfterSplit, .retireAgainDuringAdoption: 4_219
            case .bothInOnePull: 8_202
            }
        }
    }

    @MainActor private final class Callback {
        var count = 0
        var controls: PCMManualControls
        var pauseAccepted: Bool?

        init(_ controls: PCMManualControls) { self.controls = controls }
    }

    struct Result: Equatable, Codable {
        let exercise: Exercise?
        let signal: Signal
        let heldOutgoingRelease: Bool
        let alteredOutputsRejected: Int
        let frames: Int
        let samples: Int
        let split: Int?
        let crossed: [Int]
        let resolutions: Int
        let releases: Int
        let skipped: Bool
        let naturalSelections: Int
        let positionBFrames: Int
        let preservedUserSelection: Bool
    }

    private actor Counts {
        var resolutions = 0
        var releases = 0
        private var held: CheckedContinuation<Void, Never>?
        private var permitted = false
        func resolve() { resolutions += 1 }
        func release(hold: Bool) async {
            if hold && !permitted {
                await withCheckedContinuation { held = $0 }
            }
            releases += 1
        }
        func waitForHeldRelease() async throws {
            // A bounded wait makes a missing callback a test failure.
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while held == nil {
                guard ContinuousClock.now < deadline else { throw Failure.ownership }
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        func allowRelease() {
            permitted = true
            held?.resume()
            held = nil
        }
    }

    private static func synthetic(_ url: URL, incoming: Bool, signal: Signal) throws -> [Float] {
        let frames = incoming ? 4_109 : 4_093
        var bytes = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ n: T) {
            var v = n.littleEndian
            withUnsafeBytes(of: &v) { bytes.append(contentsOf: $0) }
        }
        append(UInt32(36 + frames * 4))
        bytes.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16)); append(UInt16(1)); append(UInt16(2))
        append(UInt32(48_000)); append(UInt32(192_000)); append(UInt16(4)); append(UInt16(16))
        bytes.append(contentsOf: "data".utf8)
        append(UInt32(frames * 4))
        // Distinct stereo impulses at A[-2], A[-1], B[0], B[1] make
        // a dropped or repeated frame visible to the sample comparator.
        let markers = incoming
            ? [0: 18_201, 1: -13_777, 125: 9_264, 126: -7_582, 4_108: 21_797]
            : [0: -16_777, 4_091: 6_242, 4_092: -24_232]
        var exact = [Float]()
        for frame in 0..<frames {
            let authoredSilence = frame < (incoming ? 17 : 9) || (67...87).contains(frame)
                || frame >= frames - (incoming ? 7 : 23)
            for channel in 0...1 {
                let n = (frame * 379 + channel * 919 + (incoming ? 311 : 0)) % 30_001 - 15_000
                let impulse = markers[frame] ?? 0
                let value: Int16 = switch signal {
                case .authoredSilence: Int16(authoredSilence ? 0 : n)
                case .splitImpulses: Int16(channel == 0 ? impulse : -(impulse / 2))
                }
                append(value)
                exact.append(Float(value) / 32_768)
            }
        }
        try bytes.write(to: url, options: .withoutOverwriting)
        return exact
    }

    /// The grant identifies B before the factory opens its descriptor. An
    /// equal-length replacement must never become the next prepared occurrence.
    static func rejectReplacedIncoming() async throws -> Result {
        let directory = FileManager.default.temporaryDirectory.appending(path: "finite-replacement-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let aURL = directory.appending(path: "a.wav"), bURL = directory.appending(path: "b.wav")
        _ = try synthetic(aURL, incoming: false, signal: .splitImpulses)
        _ = try synthetic(bURL, incoming: true, signal: .splitImpulses)
        func content(_ bytes: Data) throws -> VerifiedOriginalContentID {
            try .init(sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
                      bytes: Int64(bytes.count))
        }
        let original = try Data(contentsOf: bURL)
        guard original.count == 44 + 4_109 * 4 else { throw Failure.fixture }
        let aID = try content(Data(contentsOf: aURL)), bID = try content(original)
        func entry(_ key: String) -> QueueEntry {
            let id = MediaID(account: "fixture", server: "local", library: "test", key: key)
            return .init(track: .init(id: id, title: key, artist: "Fixture", album: "Impulse"),
                         playbackPolicy: .downloadedOnly)
        }
        let a = entry("A"), b = entry("B")
        let queue = PlaybackQueue(snapshot: .init(entries: [a, b], currentID: a.id))
        let boundary = PlaybackLookaheadCapture(generation: UUID(), registrationID: UUID(),
            queueRevision: queue.revision, queueRevisionID: queue.revisionID, completionCycle: UUID(),
            outgoing: a, incoming: b, repeatMode: .off, outputGeneration: UUID(),
            routeGeneration: UUID(), routeContext: nil)
        guard let ticket = PCMManualAdmission(boundary: boundary, queue: queue, timer: .init(),
            intent: .newStart, mode: .gapless, transportEpoch: UUID()) else { throw Failure.admit }
        let aCounts = Counts(), bCounts = Counts()
        let first = PlaybackSourceAcquisition(localFile: aURL, expectedOriginal: aID) {
            await aCounts.release(hold: false)
        }
        let next = PlaybackSourceAcquisition(localFile: bURL, expectedOriginal: bID) {
            await bCounts.release(hold: true)
        }
        let resolver = PlaybackSourceResolver.acquisition { entry in
            if entry == a { await aCounts.resolve(); return first }
            guard entry == b else { throw Failure.fixture }
            // Change only the sign bit of B's first left-channel PCM16 impulse.
            var replacement = original
            replacement[45] ^= 0x80
            try replacement.write(to: bURL, options: .atomic)
            guard try Data(contentsOf: bURL) == replacement, replacement != original else { throw Failure.fixture }
            await bCounts.resolve()
            return next
        }
        let factory = PreparedPlaybackAssetFactory(), owner = PlaybackSourceLifecycle()
        let coordinator = PlaybackTransitionCoordinator(factory: factory)
        do {
            let head = ticket.currentHead
            let (claim, asset) = try await owner.prepare(ticket: head.sourceTicket, using: resolver,
                                                        currentTicket: { head.sourceTicket }) { claim in
                let asset = try await factory.prepare(claim: claim, isCurrent: { true })
                guard case .decoded = try await asset.prepareDecodedHead(capture: head, isCurrent: { true }) else {
                    throw Failure.prepare
                }
                return asset
            }
            coordinator.prepare(capture: boundary, using: resolver) { boundary }
            await coordinator.waitForPreparation()
            guard coordinator.preparedWindow(for: boundary) == nil,
                  coordinator.takeForPromotion(capture: boundary, currentCapture: { boundary }) == nil else {
                throw Failure.prepare
            }
            try await bCounts.waitForHeldRelease()
            guard next.state == .retiring, next.isByteDrainComplete, await bCounts.releases == 0 else {
                throw Failure.ownership
            }
            await bCounts.allowRelease()
            try await coordinator.waitUntilRetired(context: coordinator.contextID)
            let preserved = owner.active?.receipt == claim.receipt && first.holdsManagedClaim(claim)
                && asset.decodedHead?.receipt == claim.receipt && asset.decodedHead?.capture == head
                && asset.decodedHead?.length == .verifiedPostTrimFrames(4_093)
            guard preserved, factory.retainedPCMBytes == 4_093 * 8, await aCounts.releases == 0,
                  coordinator.state == .declined, coordinator.lastReleaseFailure == nil,
                  next.state == .released, await bCounts.releases == 1 else { throw Failure.ownership }
            owner.retire(claim)
            try await owner.waitUntilAvailable(context: owner.contextID)
            let resolvedA = await aCounts.resolutions, resolvedB = await bCounts.resolutions
            let releasedA = await aCounts.releases, releasedB = await bCounts.releases
            guard resolvedA == 1, resolvedB == 1, releasedA == 1, releasedB == 1,
                  first.state == .released, first.isByteDrainComplete else { throw Failure.ownership }
            return Result(exercise: nil, signal: .splitImpulses, heldOutgoingRelease: false,
                          alteredOutputsRejected: 0, frames: 0, samples: 0, split: nil, crossed: [],
                          resolutions: resolvedA + resolvedB, releases: releasedA + releasedB,
                          skipped: false, naturalSelections: 0, positionBFrames: 0, preservedUserSelection: preserved)
        } catch {
            coordinator.retireIncoming()
            owner.retireCurrent()
            await bCounts.allowRelease()
            try? await coordinator.waitUntilRetired(context: coordinator.contextID)
            try? await owner.waitUntilAvailable(context: owner.contextID)
            if next.state == .available { try? await next.close() }
            if first.state == .available { try? await first.close() }
            throw error
        }
    }

    static func run(skip: Bool, signal: Signal = .authoredSilence, exercise: Exercise? = nil) async throws -> Result {
        guard exercise == nil || (!skip && signal == .authoredSilence) else { throw Failure.fixture }
        let holdRelease = signal == .splitImpulses && !skip
        let directory = FileManager.default.temporaryDirectory.appending(path: "finite-pair-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let aURL = directory.appending(path: "a.wav"), bURL = directory.appending(path: "b.wav")
        let expectedA = try synthetic(aURL, incoming: false, signal: signal)
        let expectedB = try synthetic(bURL, incoming: true, signal: signal)
        let expected = expectedA + expectedB
        func entry(_ title: String) -> QueueEntry {
            let identity = MediaID(account: "fixture", server: "local", library: "test", key: title)
            return .init(track: .init(id: identity, title: title, artist: "Fixture", album: "Impulse"),
                         playbackPolicy: .downloadedOnly)
        }
        let a = entry("A"), b = entry("B")
        var queue = PlaybackQueue(snapshot: .init(entries: [a, b], currentID: a.id))
        let boundary = PlaybackLookaheadCapture(generation: UUID(), registrationID: UUID(),
            queueRevision: queue.revision, queueRevisionID: queue.revisionID, completionCycle: UUID(),
            outgoing: a, incoming: b, repeatMode: .off, outputGeneration: UUID(),
            routeGeneration: UUID(), routeContext: nil)
        let controls = PCMManualControls(generation: boundary.generation, registrationID: boundary.registrationID,
            completionCycle: boundary.completionCycle, repeatMode: .off, outputGeneration: boundary.outputGeneration,
            routeGeneration: boundary.routeGeneration, routeContext: nil, timer: .init(), mode: .gapless, transportEpoch: UUID())
        guard let ticket = PCMManualAdmission(boundary: boundary, queue: queue, timer: controls.timer,
            intent: .newStart, mode: .gapless, transportEpoch: controls.transportEpoch) else { throw Failure.admit }
        let counts = Counts()
        let resolver = PlaybackSourceResolver.acquisition { entry in
            await counts.resolve()
            guard entry == a || entry == b else { throw Failure.fixture }
            return await PlaybackSourceAcquisition(source: .local(entry == a ? aURL : bURL)) {
                await counts.release(hold: holdRelease && entry == a)
            }
        }
        let factory = PreparedPlaybackAssetFactory(), owner = PlaybackSourceLifecycle()
        let coordinator = PlaybackTransitionCoordinator(factory: factory)
        var session: PCMManualSession?
        var preparing: PlaybackSourceClaim?
        func finish() async throws {
            if let session {
                session.retire()
            } else {
                // A failed preparation never transferred the current claim.
                coordinator.retireIncoming()
                if let preparing { owner.retire(preparing) }
            }
            await counts.allowRelease()
            let task = Task { @MainActor in
                let currentContext = owner.contextID
                let context = coordinator.contextID
                do {
                    try await session?.finish()
                    try await owner.waitUntilAvailable(context: currentContext)
                } catch {
                    try? await coordinator.waitUntilRetired(context: context)
                    throw error
                }
                try await coordinator.waitUntilRetired(context: context)
                guard owner.lastReleaseFailure == nil, coordinator.lastReleaseFailure == nil else { throw Failure.ownership }
            }
            try await task.value
        }
        do {
            let head = ticket.currentHead
            let current = try await owner.prepare(ticket: head.sourceTicket, using: resolver,
                                                   currentTicket: { head.sourceTicket }) { claim in
                let asset = try await factory.prepare(claim: claim, isCurrent: { true })
                guard case .decoded = try await asset.prepareDecodedHead(capture: head, isCurrent: { true }) else {
                    throw Failure.prepare
                }
                return asset
            }
            preparing = current.0
            coordinator.prepare(capture: boundary, using: resolver) { boundary }
            await coordinator.waitForPreparation()
            guard coordinator.preparedWindow(for: boundary)?.windowFrames == 4_109,
                  let next = coordinator.takeForPromotion(capture: boundary, currentCapture: { boundary }),
                  coordinator.canAdopt(next), next.claim.receipt != current.0.receipt,
                  let player = PCMManualSession(ticket, owner: owner, current: current, coordinator: coordinator,
                        next: next, settings: .init()) else { throw Failure.prepare }
            session = player
            preparing = nil
            guard factory.retainedPCMBytes == expected.count * 8 else { throw Failure.ownership }
            // A duplicate cannot discard this run's detached promotion.
            guard PCMManualSession(ticket, owner: owner, current: current, coordinator: coordinator,
                                   next: next, settings: .init()) == nil else { throw Failure.ownership }
            var actual = [Float]()
            var crossing = [Int]()
            var split: Int?
            var ended = false
            var naturalSelections = 0
            var preservedUserSelection = false
            func block(_ frames: Int, held: Bool = false) throws {
                var output = [Float](repeating: 9, count: frames * 2)
                let result = output.withUnsafeMutableBufferPointer {
                    player.render(into: $0, frames: UInt32(frames), controls: { controls }, queue: &queue)
                }
                guard let r = result else { throw Failure.render }
                let cursor = actual.count / 2
                let count = held ? 0 : min(frames, expected.count / 2 - cursor)
                let aCount = min(count, max(0, expectedA.count / 2 - cursor))
                guard r.firstFrame == UInt64(cursor), r.rendered == UInt32(count), player.nextFrame == r.nextFrame,
                      r.nextFrame == UInt64(cursor + count), r.consumedA == UInt32(aCount),
                      r.consumedB == UInt32(count - aCount),
                      r.positionB == UInt64(max(0, cursor + count - expectedA.count / 2)) else {
                    throw Failure.receipt
                }
                let moved = cursor + count >= expectedA.count / 2
                let position = moved ? cursor + count - expectedA.count / 2 : cursor + count
                guard queue.current == (moved ? b : a), queue.revision == (moved ? 1 : 0),
                      queue.snapshot.position == Double(position) / 48_000 else { throw Failure.receipt }
                guard output.dropFirst(count * 2).allSatisfy({ $0 == 0 }) else { throw Failure.sample }
                if r.completedA {
                    guard split == nil else { throw Failure.receipt }
                    naturalSelections += 1
                    split = cursor + Int(r.consumedA)
                    crossing = [Int(r.consumedA), Int(r.consumedB)]
                }
                if r.completedB {
                    guard !ended else { throw Failure.receipt }
                    ended = true
                }
                actual.append(contentsOf: output.prefix(count * 2))
            }

            if let exercise {
                let callback = Callback(controls)
                let first = current.0.acquisition
                guard player.setPaused(false, controls: controls, queue: queue) else { throw Failure.render }
                switch exercise {
                case .cancelBeforeStart:
                    break
                case .cancelBeforeSplit, .cancelAtSplit, .cancelOnB, .bothInOnePull:
                    try block(exercise.frames)
                    guard ended == (exercise == .bothInOnePull) else { throw Failure.receipt }
                    if !ended {
                        guard player.setPaused(true, controls: controls, queue: queue) else { throw Failure.render }
                        try block(3, held: true)
                    }
                case .retireAgainAfterSplit:
                    try block(4_092)
                    try block(127)
                    // Still in the same turn, before the outgoing drain can run.
                    guard owner.active == nil, owner.retired?.receipt == current.0.receipt else { throw Failure.ownership }
                    owner.retireCurrent()
                case .reentrantStop, .reentrantPause, .reentrantEpochChange, .reentrantRouteChange,
                     .lateDiscard, .newPreparation, .retireAgainDuringAdoption:
                    try block(4_092)
                    let saved = queue
                    // Observation delivers before the triggering setter returns.
                    withObservationTracking {
                        if exercise == .newPreparation || exercise == .retireAgainDuringAdoption { _ = coordinator.state }
                        else { _ = first.state }
                    } onChange: {
                        MainActor.assumeIsolated {
                            switch exercise {
                            case .newPreparation:
                                coordinator.permitNewAttempt()
                                coordinator.prepare(capture: boundary, using: resolver) { boundary }
                            case .lateDiscard:
                                coordinator.discard(next)
                            case .retireAgainDuringAdoption:
                                guard owner.active == nil, owner.retired?.receipt == current.0.receipt else { return }
                                owner.retireCurrent()
                            case .reentrantPause:
                                callback.pauseAccepted = player.setPaused(true, controls: controls, queue: saved)
                            case .reentrantEpochChange:
                                callback.controls.transportEpoch = UUID()
                            case .reentrantRouteChange:
                                callback.controls.routeGeneration = UUID()
                            case .reentrantStop:
                                player.retire()
                            default:
                                return
                            }
                            callback.count += 1
                        }
                    }
                    if exercise.frames == 4_092 {
                        var untouched = [Float](repeating: -7, count: 254)
                        let refused = untouched.withUnsafeMutableBufferPointer {
                            player.render(into: $0, frames: 127, controls: { callback.controls }, queue: &queue)
                        }
                        guard refused == nil, player.retired, player.nextFrame == 4_092,
                              exercise != .reentrantPause || callback.pauseAccepted == false,
                              untouched.allSatisfy({ $0 == -7 }),
                              queue.revision == saved.revision, queue.revisionID == saved.revisionID,
                              queue.snapshot == saved.snapshot else {
                            throw Failure.receipt
                        }
                    } else {
                        try block(127)
                        await coordinator.waitForPreparation()
                        guard coordinator.state == .empty, next.claim.acquisition.state == .consumed else {
                            throw Failure.ownership
                        }
                    }
                    guard callback.count == 1 else { throw Failure.ownership }
                }
                // Cancel this caller only. The assertion after finish observes
                // both actual close callbacks before the outer fixture cleans up.
                let cancelled = Task { @MainActor in
                    withUnsafeCurrentTask { $0?.cancel() }
                    guard Task.isCancelled else { throw Failure.fixture }
                    try await player.finish()
                    try await player.finish()
                    guard player.retired, first.state == .released, next.claim.acquisition.state == .released,
                          first.isByteDrainComplete, next.claim.acquisition.isByteDrainComplete,
                          await counts.releases == 2 else { throw Failure.ownership }
                }
                try await cancelled.value
                if exercise == .retireAgainAfterSplit || exercise == .retireAgainDuringAdoption {
                    try await coordinator.waitUntilRetired(context: coordinator.contextID)
                    guard coordinator.state == .empty, coordinator.lastReleaseFailure == nil,
                          split == 4_093, crossing == [1, 126], naturalSelections == 1 else { throw Failure.ownership }
                    // Prove capacity is available, then cancel synchronously so
                    // the retry cannot resolve or release a third acquisition.
                    coordinator.permitNewAttempt()
                    coordinator.prepare(capture: boundary, using: resolver) { boundary }
                    guard coordinator.state == .preparing else { throw Failure.ownership }
                    coordinator.retireIncoming()
                    try await coordinator.waitUntilRetired(context: coordinator.contextID)
                    guard coordinator.state == .empty else { throw Failure.ownership }
                }
            } else {
                try block(5, held: true)
                guard player.setPaused(false, controls: controls, queue: queue) else { throw Failure.render }
                try block(4_092)
                guard player.setPaused(true, controls: controls, queue: queue) else { throw Failure.render }
                try block(31, held: true)
                guard player.nextFrame == 4_092, !ended, split == nil else { throw Failure.receipt }
                if skip {
                    // A user selection invalidates the run even when it points to
                    // the same entry the finite clock would have chosen naturally.
                    queue.select(b.id)
                    let userSelection = queue.revisionID
                    var untouched: [Float] = [2, 3]
                    let stale = untouched.withUnsafeMutableBufferPointer {
                        player.render(into: $0, frames: 1, controls: { controls }, queue: &queue)
                    }
                    guard stale == nil, untouched == [2, 3], player.retired, player.nextFrame == 4_092,
                          queue.current == b, queue.snapshot.position == 0,
                          queue.revisionID == userSelection else { throw Failure.receipt }
                    preservedUserSelection = true
                } else {
                    guard player.setPaused(false, controls: controls, queue: queue) else { throw Failure.render }
                    try block(127)
                    guard crossing == [1, 126], split == 4_093, !ended, !coordinator.canAdopt(next),
                          next.lifetime.active?.receipt == next.claim.receipt,
                          factory.retainedPCMBytes <= (expected.count + expectedB.count) * 4 else {
                        throw Failure.receipt
                    }
                    guard player.setPaused(true, controls: controls, queue: queue) else { throw Failure.render }
                    try block(11, held: true)
                    if holdRelease {
                        // The same clock can end B while A's asynchronous release
                        // is held. B must still close exactly once at its own end.
                        try await counts.waitForHeldRelease()
                        guard current.0.acquisition.state == .retiring,
                              current.0.acquisition.isByteDrainComplete else { throw Failure.ownership }
                    } else {
                        try await coordinator.waitUntilRetired(context: coordinator.contextID)
                        guard current.0.acquisition.state == .released, current.0.acquisition.isByteDrainComplete,
                              next.claim.acquisition.state == .consumed, await counts.releases == 1 else { throw Failure.ownership }
                    }
                    guard player.setPaused(false, controls: controls, queue: queue) else { throw Failure.render }
                    if holdRelease {
                        for frames in [1, 159, 1_024, 4_096] { try block(frames) }
                        guard current.0.acquisition.state == .retiring else { throw Failure.ownership }
                        await counts.allowRelease()
                    } else {
                        try block(4_096)
                    }
                    guard ended, player.retired, player.nextFrame == 8_202 else { throw Failure.receipt }
                }
            }
            func matches(_ samples: [Float]) -> Bool {
                samples.elementsEqual(expected.prefix(exercise.map { $0.frames * 2 } ?? (skip ? 8_184 : 16_404)))
            }
            guard matches(actual) else { throw Failure.sample }
            var rejected = 0
            if signal == .splitImpulses, !skip {
                // Negative controls alter the captured samples only.
                for frame in 4_091...4_094 {
                    var missing = actual
                    missing[frame * 2] = 0
                    missing[frame * 2 + 1] = 0
                    guard !matches(missing) else { throw Failure.sample }
                    rejected += 1
                }
                var swapped = actual
                for channel in 0...1 { swapped.swapAt(4_092 * 2 + channel, 4_093 * 2 + channel) }
                guard !matches(swapped) else { throw Failure.sample }
                rejected += 1
            }
            try await finish()
            let resolutions = await counts.resolutions
            let releases = await counts.releases
            guard resolutions == 2, releases == 2,
                  next.claim.acquisition.isByteDrainComplete, next.claim.acquisition.state == .released else {
                throw Failure.ownership
            }
            return Result(exercise: exercise, signal: signal, heldOutgoingRelease: holdRelease, alteredOutputsRejected: rejected,
                          frames: actual.count / 2, samples: actual.count, split: split, crossed: crossing,
                          resolutions: resolutions, releases: releases, skipped: skip,
                          naturalSelections: naturalSelections,
                          positionBFrames: queue.current == b ? Int((queue.snapshot.position * 48_000).rounded()) : 0,
                          preservedUserSelection: preservedUserSelection)
        } catch {
            try await finish()
            throw error
        }
    }
}

#if canImport(AVFoundation)
@MainActor @Suite("Managed AVFoundation decode through one finite manual PCM clock")
struct PCMNativePairTests {
    @Test func sameLengthReplacementIsRefusedBeforeIncomingPromotion() async throws {
        let proof = try await PCMFiniteProof.rejectReplacedIncoming()
        #expect(proof.preservedUserSelection && proof.naturalSelections == 0)
        #expect(proof.frames == 0 && proof.split == nil && proof.crossed.isEmpty)
        #expect(proof.resolutions == 2 && proof.releases == 2)
    }

    @Test func exactSplitAndPause() async throws {
        let proof = try await PCMFiniteProof.run(skip: false)
        #expect(proof.frames == 8_202 && proof.samples == 16_404)
        #expect(proof.split == 4_093 && proof.crossed == [1, 126])
        #expect(proof.naturalSelections == 1 && proof.positionBFrames == 4_109)
        #expect(proof.resolutions == 2 && proof.releases == 2)
    }

    @Test func markedCutContinuesWhileTheFirstReleaseIsHeld() async throws {
        let proof = try await PCMFiniteProof.run(skip: false, signal: .splitImpulses)
        #expect(proof.frames == 8_202 && proof.samples == 16_404)
        #expect(proof.split == 4_093 && proof.crossed == [1, 126])
        #expect(proof.naturalSelections == 1 && proof.positionBFrames == 4_109)
        #expect(proof.heldOutgoingRelease && proof.alteredOutputsRejected == 5)
        #expect(proof.resolutions == 2 && proof.releases == 2)
    }

    @Test(arguments: PCMFiniteProof.Exercise.allCases)
    func manualCustodySurvivesCancellationAndReentrantCallbacks(_ exercise: PCMFiniteProof.Exercise) async throws {
        let proof = try await PCMFiniteProof.run(skip: false, exercise: exercise)
        #expect(proof.frames == exercise.frames && proof.samples == exercise.frames * 2)
        #expect(proof.naturalSelections == (exercise.frames >= 4_093 ? 1 : 0))
        #expect(proof.resolutions == 2 && proof.releases == 2)
    }

    @Test func skipDoesNotCompleteOrReadIncoming() async throws {
        let proof = try await PCMFiniteProof.run(skip: true)
        #expect(proof.frames == 4_092 && proof.split == nil && proof.crossed.isEmpty)
        #expect(proof.naturalSelections == 0 && proof.positionBFrames == 0 && proof.preservedUserSelection)
        #expect(proof.resolutions == 2 && proof.releases == 2)
    }
}
#endif
