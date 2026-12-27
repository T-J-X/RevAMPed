import AudioDSP
#if canImport(AudioToolbox)
import AudioToolbox
#endif
import Foundation
import RevAMPedDomain
import Testing
@testable import PlaybackKit

@Suite("Verified PCM window measurements")
@MainActor struct PreparedBoundaryMeasurementTests {
    private func track(_ key: String, account: String = "study", album: String? = nil,
                       disc: Int? = 1, number: Int? = 1) -> Track {
        func scoped(_ value: String) -> MediaID {
            .init(account: account, server: "local", library: "one", key: value)
        }
        return Track(id: scoped(key), title: key, artist: "Fixture", album: "Same visible title",
                     albumID: album.map(scoped), duration: 2, discNumber: disc, trackNumber: number)
    }

    private func capture(_ from: QueueEntry, _ to: QueueEntry, replacing value: PlaybackLookaheadCapture? = nil,
                         seek: Bool = false, reroute: Bool = false, edit: Bool = false) -> PlaybackLookaheadCapture {
        .init(generation: value?.generation ?? UUID(), registrationID: value?.registrationID ?? UUID(),
              queueRevision: value?.queueRevision ?? 3, queueRevisionID: edit ? UUID() : (value?.queueRevisionID ?? UUID()),
              completionCycle: seek ? UUID() : (value?.completionCycle ?? UUID()), outgoing: from, incoming: to,
              repeatMode: .off, outputGeneration: value?.outputGeneration ?? UUID(),
              routeGeneration: reroute ? UUID() : (value?.routeGeneration ?? UUID()), routeContext: nil)
    }

    private func window(_ capture: PlaybackLookaheadCapture, fadesOut: Bool = false, attack: Bool = false,
                        rate: UInt32 = 8_000, confirmed: Bool = true, end: UInt64? = 16_000,
                        malformed: Bool = false, nonfinite: Bool = false) throws -> PreparedPCMWindow {
        let format = try #require(PreparedPCMFormat(.init(mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32,
            mReserved: 0)))
        let budget = PreparedPCMResidencyBudget()
        let reservation = PreparedPCMReservation(budget: budget, maximumBytes: 16_000 * 8)
        var chunks = [PreparedPCMChunk]()
        var start = 0
        for count in [1, 6_731, 2_807, 6_461] {
            var samples = [Float]()
            for i in start..<(start + count) {
                let quiet = fadesOut ? i >= 12_800 : i < 3_200
                let gain: Float = quiet ? 0.05 : 0.4
                samples.append(i == 400 && nonfinite ? .nan : gain)
                samples.append(i == 0 && attack ? 0.85 : -gain)
            }
            let data = samples.withUnsafeBytes { Data($0) }
            try #require(reservation.reserve(data.count))
            chunks.append(.init(startFrame: UInt64(start + (malformed && start == 1 ? 1 : 0)),
                                frames: UInt64(count), bytes: data))
            start += count
        }
        return .init(capture: capture, receipt: UUID(), format: format,
                     coordinates: confirmed ? .verifiedLinearPCM : .unqualifiedDecoded(originValue: 0, originTimescale: 8_000),
                     length: end.map { .verifiedPostTrimFrames($0) } ?? .unknown, frames: 16_000, chunks: chunks,
                     observedDecodedEndFrame: end, reservation: reservation)
    }

    @Test func measuresTheDecodedEdgesAndBoundsBothModesWithRealFrames() async throws {
        let p = QueueEntry(track: track("p")), a = QueueEntry(track: track("a")), b = QueueEntry(track: track("b"))
        let boundary = capture(a, b)
        let left = try window(capture(p, a), fadesOut: true), right = try window(boundary)
        let exit = try #require(try await PreparedBoundaryMeasurement.inspect(left))
        let intro = try #require(try await PreparedBoundaryMeasurement.inspect(right))
        #expect(exit.tail?.quietFrames == 3_200)
        #expect(intro.head.quietFrames == 3_200)
        let inspection = UpcomingAudioInspection(intro)
        #expect(inspection.id == right.receipt && inspection.seconds == 2)
        #expect(abs((inspection.samplePeakDBFS ?? 0) - 20 * log10(0.4)) < 0.0001)
        #expect((inspection.rmsDBFS ?? 0) < (inspection.samplePeakDBFS ?? 0))
        func plan(_ mode: PreparedBoundaryMode, supported: Bool = true,
                  speech: Bool = false, continuous: Bool = false) -> PreparedBoundaryPlan {
            .choose(capture: boundary, outgoing: exit, outgoingReceipt: left.receipt,
                    incoming: intro, incomingReceipt: right.receipt, mode: mode, rendererSupportsOverlap: supported,
                    trustedContinuousSequence: continuous, knownSpoken: speech)
        }
        let smart = plan(.smart(maximumSeconds: 6))
        #expect(smart.frames == 3_200 && smart.reason == .measured)
        let manual = plan(.crossfade(seconds: 12))
        #expect(manual.frames == 8_000 && manual.reason == .manual)
        #expect(plan(.smart(maximumSeconds: 6), supported: false).reason == .route)
        #expect(plan(.gapless).reason == .gapless)
        #expect(plan(.smart(maximumSeconds: 12), speech: true).reason == .spoken)
        #expect(plan(.crossfade(seconds: 4), continuous: true).reason == .album)
        #expect(plan(.crossfade(seconds: 13)).frames == 0)
        #expect(plan(.smart(maximumSeconds: 0)).frames == 0)
    }

    @Test func aPartialHeadCanNeverSupplyTheOutgoingTail() async throws {
        let a = QueueEntry(track: track("a")), b = QueueEntry(track: track("b"))
        let ab = capture(a, b)
        for length in [nil, UInt64(20_000)] {
            let prefix = try window(ab, end: length)
            let partial = try #require(try await PreparedBoundaryMeasurement.inspect(prefix))
            #expect(partial.head.frames == 16_000 && partial.tail == nil)
        }
        for invalid in [try window(ab, confirmed: false), try window(ab, end: 15_999),
                        try window(ab, malformed: true), try window(ab, nonfinite: true)] {
            let invalidResult = try await PreparedBoundaryMeasurement.inspect(invalid)
            #expect(invalidResult == nil)
        }
        let valid = try window(ab)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await PreparedBoundaryMeasurement.inspect(valid)
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func changingOneSourceFactInvalidatesPreparedEvidence() async throws {
        let p = QueueEntry(track: track("p")), a = QueueEntry(track: track("a")), b = QueueEntry(track: track("b"))
        let ab = capture(a, b)
        let outgoing = try window(capture(p, a), fadesOut: true)
        let incoming = try window(ab, attack: true)
        let before = try await PreparedBoundaryMeasurement.inspect(outgoing)
        let after = try await PreparedBoundaryMeasurement.inspect(incoming)
        func plan(_ current: PlaybackLookaheadCapture, receipt: UUID? = nil) -> PreparedBoundaryPlan {
            .choose(capture: current, outgoing: before, outgoingReceipt: outgoing.receipt,
                    incoming: after, incomingReceipt: receipt ?? incoming.receipt,
                    mode: .smart(maximumSeconds: 6), rendererSupportsOverlap: true)
        }
        #expect(plan(ab).reason == .immediateAttack)
        #expect(plan(ab, receipt: UUID()).reason == .sourceChanged)
        let changed = QueueEntry(id: b.id, track: b.track, playbackPolicy: .downloadedOnly)
        for stale in [capture(a, b, replacing: ab, seek: true), capture(a, b, replacing: ab, reroute: true),
                      capture(a, b, replacing: ab, edit: true), capture(a, changed, replacing: ab)] {
            #expect(plan(stale).reason == .sourceChanged && plan(stale).frames == 0)
        }
        #expect(plan(capture(a, QueueEntry(track: track("b", account: "other")))).reason == .scopeChanged)
        #expect(plan(capture(a, QueueEntry(track: a.track))).reason == .repeated)
        let mixed = try window(ab, rate: 48_000)
        let differentRate = try await PreparedBoundaryMeasurement.inspect(mixed)
        let preserved = PreparedBoundaryPlan.choose(capture: ab, outgoing: before, outgoingReceipt: outgoing.receipt,
            incoming: differentRate, incomingReceipt: mixed.receipt, mode: .crossfade(seconds: 5), rendererSupportsOverlap: true)
        #expect(preserved.reason == .formatChanged)
    }

    @Test func continuityRespectsIdentityMissingTagsAndDiscChanges() {
        let a = track("a", album: "one", disc: 1, number: 3)
        for b in [track("b", album: "one", disc: 1, number: 4), track("b", album: "one", disc: 2, number: 1),
                  track("b", album: "one", disc: nil, number: 8), track("b", album: "one", disc: 1, number: nil),
                  track("b", album: "one", disc: 0, number: 9), track("b", album: "one", disc: 1, number: .max)] {
            #expect(TransitionPolicy.preservesAlbumOrder(from: a, to: b))
        }
        for b in [track("b", album: "two", disc: 1, number: 4), track("b", album: "one", disc: 1, number: 5),
                  track("b", album: "one", disc: 2, number: 3), track("b", album: nil, disc: 1, number: 4)] {
            #expect(!TransitionPolicy.preservesAlbumOrder(from: a, to: b))
        }
        var foreign = track("b", account: "foreign", album: "one", disc: 1, number: 4)
        foreign.albumID = a.albumID
        #expect(!TransitionPolicy.preservesAlbumOrder(from: a, to: foreign))
    }
}
