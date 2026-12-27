#if os(Linux)
import AudioDSP
import Foundation
import RevAMPedDomain
@testable import PlaybackKit

/// Two short, generated diagnostics. No playback resolver, file or account
/// is opened. The separate adapter also supplies complete decoded WAV bytes.
@MainActor
struct FinitePCMFixture {
    enum Defect: CaseIterable {
        case unknownLength, unverifiedTrim, prefixOnly, missingEnd, falseEnd, offset,
             missingChunk, shortBytes, nonfinite, changedFormat, foreignTicket,
             foreignBudget, mismatchedReceipt, tooSmall, uncounted
    }

    let queue: PlaybackQueue
    let timer = PlaybackSleepTimer()
    let ticket: PCMManualAdmission
    var controls: PCMManualControls {
        let b = ticket.boundary
        return .init(generation: b.generation, registrationID: b.registrationID, completionCycle: b.completionCycle,
                     repeatMode: b.repeatMode, outputGeneration: b.outputGeneration, routeGeneration: b.routeGeneration,
                     routeContext: b.routeContext, timer: timer, mode: .gapless, transportEpoch: ticket.transportEpoch)
    }
    let budget: PreparedPCMResidencyBudget
    let a: (PlaybackSourceClaim, PreparedPCMWindow)
    let b: (PlaybackSourceClaim, PreparedPCMWindow)
    let expected: [Float]
    let split: Int
    let channels: Int

    static func samples(frames: Int, channels: Int, incoming: Bool) -> [Float] {
        var result = [Float]()
        result.reserveCapacity(frames * channels)
        for frame in 0..<frames {
            let zero = frame < (incoming ? 17 : 9) || (67...87).contains(frame) ||
                       frame >= frames - (incoming ? 7 : 23)
            for channel in 0..<channels {
                let n = (frame * 379 + channel * 919 + (incoming ? 311 : 0)) % 30_001 - 15_000
                result.append(zero ? 0 : Float(n) / 32_768)
            }
        }
        return result
    }

    init(channels: Int = 2, rate: Int = 48_000, framesA: Int = 4_093, framesB: Int = 4_109,
         budgetBytes: Int = 64 * 1_024 * 1_024, defect: Defect? = nil,
         decoded: (Data, Data)? = nil, sameRecording: Bool = false) throws {
        func entry(_ key: String) -> QueueEntry {
            let identity = MediaID(account: "fixture", server: "finite", library: "test", key: key)
            return .init(track: Track(id: identity, title: key, artist: "Study", album: "Impulse"),
                         playbackPolicy: .downloadedOnly)
        }
        let first = entry("a"), second = entry(sameRecording ? "a" : "b")
        let queue = PlaybackQueue(snapshot: .init(entries: [first, second], currentID: first.id))
        let boundary = PlaybackLookaheadCapture(generation: UUID(), registrationID: UUID(),
            queueRevision: queue.revision, queueRevisionID: queue.revisionID, completionCycle: UUID(),
            outgoing: first, incoming: second, repeatMode: .off, outputGeneration: UUID(),
            routeGeneration: UUID(), routeContext: nil)
        let ticket = PCMManualAdmission(boundary: boundary, queue: queue, timer: timer,
                                       intent: .newStart, mode: .gapless, transportEpoch: UUID())!
        let shared = PreparedPCMResidencyBudget(maximumBytes: budgetBytes)
        let l = Self.samples(frames: framesA, channels: channels, incoming: false)
        let r = Self.samples(frames: framesB, channels: channels, incoming: true)

        func make(_ samples: [Float], raw: Data?, incoming: Bool, issue: Defect?) throws
            -> (PlaybackSourceClaim, PreparedPCMWindow) {
            let source = PlaybackSourceAcquisition(source: .local(URL(fileURLWithPath: "/synthetic/finite"))) {}
            let claim = try source.claim()
            let format = PreparedPCMFormat(.init(mSampleRate: Double(rate + (issue == .changedFormat ? 1 : 0)),
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
                mBytesPerPacket: UInt32(channels * 4), mFramesPerPacket: 1,
                mBytesPerFrame: UInt32(channels * 4), mChannelsPerFrame: UInt32(channels),
                mBitsPerChannel: 32, mReserved: 0))!
            var values = samples
            if issue == .nonfinite { values[0] = .infinity }
            let data = raw ?? values.withUnsafeBytes { Data($0) }
            precondition(data.count == samples.count * 4)
            let frames = UInt64(samples.count / channels)
            let pin = PreparedPCMReservation(budget: issue == .foreignBudget ? .init() : shared,
                maximumBytes: issue == .tooSmall ? data.count : 32 * 1_024 * 1_024)
            precondition(pin.reserve(data.count - (issue == .uncounted ? 1 : 0)))
            let stride = 4 * channels
            var chunks = [PreparedPCMChunk]()
            var cursor = 0
            for limit in [1, 131, 769, Int(frames)] {
                let stop = min(limit, Int(frames))
                guard cursor < stop else { continue }
                let delta = issue == .offset && cursor == 1 ? 1 : 0
                let end = stride * stop - (issue == .shortBytes && cursor == 1 ? 1 : 0)
                chunks.append(.init(startFrame: UInt64(cursor + delta), frames: UInt64(stop - cursor),
                                    bytes: data.subdata(in: (stride * cursor)..<end)))
                cursor = stop
            }
            if issue == .missingChunk { chunks.removeLast() }
            let length = frames + (issue == .prefixOnly ? 1 : 0)
            let current = incoming && issue != .foreignTicket ? ticket.boundary : ticket.currentHead
            return (claim, PreparedPCMWindow(capture: current, receipt: issue == .mismatchedReceipt ? UUID() : claim.receipt,
                format: format, coordinates: issue == .unverifiedTrim ? .unqualifiedDecoded(originValue: 0,
                    originTimescale: Int32(rate)) : .verifiedLinearPCM,
                length: issue == .unknownLength ? .unknown : .verifiedPostTrimFrames(length),
                frames: frames, chunks: chunks, observedDecodedEndFrame: issue == .missingEnd ? nil :
                    length + (issue == .falseEnd ? 1 : 0), reservation: pin))
        }
        self.a = try make(l, raw: decoded?.0, incoming: false, issue: nil)
        self.b = try make(r, raw: decoded?.1, incoming: true, issue: defect)
        self.ticket = ticket
        self.queue = queue
        self.budget = shared
        self.expected = l + r
        self.split = framesA
        self.channels = channels
    }

    func start(_ settings: EqualizerSettings = .init()) -> PCMPlaybackTransport? {
        PCMPlaybackTransport.prepareFixture(ticket, current: a, next: b, settings: settings)
    }

    func close() async {
        for source in [a.0, b.0] { _ = await source.acquisition.close(receipt: source.receipt) }
    }
}
#endif
