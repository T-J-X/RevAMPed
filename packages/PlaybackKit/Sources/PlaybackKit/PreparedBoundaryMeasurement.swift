import AudioDSP
import Foundation
import RevAMPedDomain

/// Audio Details reports just the already decoded, verified opening.
/// The values are sample-based dBFS before EQ, gain or output conversion.
public struct UpcomingAudioInspection: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let seconds: Double
    public let samplePeakDBFS: Double?
    public let rmsDBFS: Double?

    init(_ measurement: PreparedBoundaryMeasurement) {
        let head = measurement.head
        id = measurement.receipt
        seconds = Double(head.frames) / Double(head.sampleRate)
        samplePeakDBFS = head.peak > 0 ? 20 * log10(head.peak) : nil
        rmsDBFS = head.rms > 0 ? 20 * log10(head.rms) : nil
    }
}

/// Ephemeral control-side measurements. No file is opened and no samples
/// survive in this value. A receipt ties it to one exact acquisition.
struct PreparedBoundaryMeasurement: Sendable {
    let capture: PlaybackLookaheadCapture
    let receipt: UUID
    let format: PreparedPCMFormat
    let sourceFrames: UInt64?
    let head: REVPCMEdgeSummary
    let tail: REVPCMEdgeSummary?

    /// Only a verified origin qualifies as a head. A prefix never qualifies
    /// as a tail unless it also reaches an independently verified decoded EOF.
    @concurrent static func inspect(_ window: PreparedPCMWindow) async throws -> Self? {
        try Task.checkCancellation()
        guard window.qualifiesPostTrimTimeline, window.windowStartFrame == 0,
              let frames = UInt32(exactly: window.windowFrames), frames > 0,
              (1...256).contains(window.chunks.count) else { return nil }
        let sourceFrames: UInt64?
        switch window.length {
        case .unknown: sourceFrames = nil
        case .verifiedPostTrimFrames(let length):
            guard window.observedDecodedEndFrame == length, length >= window.windowFrames else { return nil }
            sourceFrames = length
        }
        let coversTail = sourceFrames == window.windowFrames
        var format = window.format.streamDescription
        var head = REVPCMEdgeMeter(), tail = REVPCMEdgeMeter()
        guard REVPCMStartEdge(&head, &format, frames, REVPCMIncomingHead) == REVPCMOK else { return nil }
        if coversTail && REVPCMStartEdge(&tail, &format, frames, REVPCMOutgoingTail) != REVPCMOK { return nil }
        // Split long chunks for bounded cancellation and memory residency.
        let stride = Int(window.format.bytesPerFrame)
        var next: UInt32 = 0
        for chunk in window.chunks {
            guard chunk.startFrame == UInt64(next), let count = UInt32(exactly: chunk.frames),
                  count > 0, count <= frames - next, chunk.bytes.count == Int(count) * stride else { return nil }
            let valid = try chunk.bytes.withUnsafeBytes { (samples: UnsafeRawBufferPointer) throws -> Bool in
                guard let base = samples.baseAddress else { return false }
                var offset: UInt32 = 0
                while offset < count {
                    try Task.checkCancellation()
                    let n = min(count - offset, 4_096)
                    let bytes = UInt32(Int(n) * stride)
                    let data = base.advanced(by: Int(offset) * stride)
                    guard REVPCMAppendEdge(&head, next, data, bytes) == REVPCMOK else { return false }
                    if coversTail && REVPCMAppendEdge(&tail, next, data, bytes) != REVPCMOK { return false }
                    next += n
                    offset += n
                }
                return true
            }
            guard valid else { return nil }
        }
        try Task.checkCancellation()
        guard next == frames else { return nil }
        let intro = REVPCMFinishEdge(&head)
        let exit = coversTail ? REVPCMFinishEdge(&tail) : nil
        let expectedVersion = UInt32(REVPCMAnalysisVersion)
        guard intro.version == expectedVersion, !coversTail || exit?.version == expectedVersion else { return nil }
        return .init(capture: window.capture, receipt: window.receipt, format: window.format,
                     sourceFrames: sourceFrames, head: intro, tail: exit)
    }
}

enum PreparedBoundaryMode: Equatable, Sendable {
    case gapless
    case smart(maximumSeconds: Int)
    case crossfade(seconds: Int)
}

enum PreparedBoundaryReason: Equatable, Sendable {
    case route, gapless, album, repeated, spoken, sourceChanged, scopeChanged, unverified, formatChanged
    case notReady, tooShort, overload, silence, levelDifference, immediateAttack, activeBoundary
    case manual, measured
}

struct PreparedBoundaryPlan: Equatable, Sendable {
    let frames: UInt64
    let reason: PreparedBoundaryReason
    private init(_ reason: PreparedBoundaryReason, frames: UInt64 = 0) {
        self.frames = frames
        self.reason = reason
    }

    /// Preview only. One qualified renderer must own any actual handoff.
    /// Changing the receipt, occurrence, queue, route or completion cycle
    /// invalidates an old proposal, even when the recording key is identical.
    static func choose(capture: PlaybackLookaheadCapture,
                       outgoing: PreparedBoundaryMeasurement?, outgoingReceipt: UUID,
                       incoming: PreparedBoundaryMeasurement?, incomingReceipt: UUID,
                       mode: PreparedBoundaryMode, rendererSupportsOverlap: Bool,
                       respectAlbum: Bool = true, trustedContinuousSequence: Bool = false,
                       knownSpoken: Bool = false) -> Self {
        guard rendererSupportsOverlap else { return .init(.route) }
        guard mode != .gapless else { return .init(.gapless) }
        let from = capture.outgoing.track, to = capture.incoming.track
        guard from.id.account == to.id.account else { return .init(.scopeChanged) }
        guard capture.outgoing.id != capture.incoming.id, from.id != to.id else { return .init(.repeated) }
        if trustedContinuousSequence || (respectAlbum && TransitionPolicy.preservesAlbumOrder(from: from, to: to)) {
            return .init(.album)
        }
        guard let outgoing, let incoming else { return .init(.notReady) }
        guard outgoingReceipt != incomingReceipt, outgoing.receipt == outgoingReceipt, incoming.receipt == incomingReceipt,
              outgoing.capture.incoming == capture.outgoing, incoming.capture == capture else { return .init(.sourceChanged) }
        guard outgoing.format == incoming.format else { return .init(.formatChanged) }
        guard let a = outgoing.sourceFrames, let b = incoming.sourceFrames, var exit = outgoing.tail else {
            return .init(.unverified)
        }
        var intro = incoming.head
        let seconds: Int
        switch mode {
        case .gapless: return .init(.gapless)
        case let .smart(maximum): seconds = maximum
        case let .crossfade(duration): seconds = duration
        }
        guard (1...12).contains(seconds) else { return .init(.unverified) }
        var format = incoming.format.streamDescription
        var request = REVPCMOverlapRequest(outgoingFrames: a, incomingFrames: b,
            preparedOutgoingFrames: UInt64(exit.frames), preparedIncomingFrames: UInt64(intro.frames),
            seconds: Double(seconds), mode: REVPCMSmart, intensity: REVPCMPronounced,
            analysisValid: false, incomingReady: true)
        if case .crossfade = mode {
            request.mode = REVPCMManual
            var frames: UInt64 = 0
            guard REVPCMChooseOverlap(&format, &request, &frames) == REVPCMOK, frames > 1 else { return .init(.tooShort) }
            return .init(.manual, frames: frames)
        }
        let answer = REVPCMChooseMeasuredOverlap(&format, &request, &exit, &intro, true, knownSpoken)
        switch answer.reason {
        case REVPCMSmartMeasured where answer.frames > 1: return .init(.measured, frames: answer.frames)
        case REVPCMSmartProtectedSpeech: return .init(.spoken)
        case REVPCMSmartWaiting: return .init(.notReady)
        case REVPCMSmartMismatchedFormat: return .init(.formatChanged)
        case REVPCMSmartShortWindow: return .init(.tooShort)
        case REVPCMSmartOverload: return .init(.overload)
        case REVPCMSmartPreserveSilence: return .init(.silence)
        case REVPCMSmartLevelDifference: return .init(.levelDifference)
        case REVPCMSmartImmediateAttack: return .init(.immediateAttack)
        case REVPCMSmartActiveBoundary: return .init(.activeBoundary)
        default: return .init(.unverified)
        }
    }
}
