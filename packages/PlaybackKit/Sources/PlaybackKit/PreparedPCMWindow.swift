import AudioDSP
#if canImport(AudioToolbox)
import AudioToolbox
#endif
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

/// Actual native decoder output, independent of the encoded source and endpoint.
struct PreparedPCMFormat: Equatable, Sendable {
    let sampleRate: Double
    let formatID: UInt32
    let flags: UInt32
    let bytesPerPacket: UInt32
    let framesPerPacket: UInt32
    let bytesPerFrame: UInt32
    let channels: UInt32
    let bitsPerChannel: UInt32

    init?(_ format: AudioStreamBasicDescription) {
        guard format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mFormatFlags & kAudioFormatFlagIsPacked != 0,
              format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
              format.mFormatFlags & kAudioFormatFlagIsBigEndian == kAudioFormatFlagsNativeEndian,
              format.mBitsPerChannel == 32, format.mFramesPerPacket == 1,
              format.mChannelsPerFrame > 0, format.mChannelsPerFrame <= UInt32(REVEQMaximumChannels),
              format.mBytesPerFrame == format.mChannelsPerFrame * 4,
              format.mBytesPerPacket == format.mBytesPerFrame,
              format.mSampleRate.isFinite, (8_000...768_000).contains(format.mSampleRate),
              format.mSampleRate.rounded() == format.mSampleRate else { return nil }
        sampleRate = format.mSampleRate; formatID = format.mFormatID; flags = format.mFormatFlags
        bytesPerPacket = format.mBytesPerPacket; framesPerPacket = format.mFramesPerPacket
        bytesPerFrame = format.mBytesPerFrame; channels = format.mChannelsPerFrame
        bitsPerChannel = format.mBitsPerChannel
    }

    var streamDescription: AudioStreamBasicDescription {
        .init(mSampleRate: sampleRate, mFormatID: formatID, mFormatFlags: flags,
              mBytesPerPacket: bytesPerPacket, mFramesPerPacket: framesPerPacket,
              mBytesPerFrame: bytesPerFrame, mChannelsPerFrame: channels,
              mBitsPerChannel: bitsPerChannel, mReserved: 0)
    }
}

struct PreparedPCMChunk: Sendable {
    let startFrame: UInt64
    let frames: UInt64
    let bytes: Data
}

/// Retains copied PCM and its shared residency reservation together. A copied
/// window never releases its memory budget merely because its source was closed.
struct PreparedPCMWindow: Sendable {
    enum Coordinates: Equatable, Sendable {
        case unqualifiedDecoded(originValue: Int64, originTimescale: Int32)
        case verifiedLinearPCM
    }
    enum Length: Equatable, Sendable {
        case unknown
        case verifiedPostTrimFrames(UInt64)
    }
    let capture: PlaybackLookaheadCapture
    let receipt: UUID
    let format: PreparedPCMFormat
    let coordinates: Coordinates
    let length: Length
    let windowStartFrame: UInt64
    let windowFrames: UInt64
    let chunks: [PreparedPCMChunk]
    let observedDecodedEndFrame: UInt64?
    private let reservation: PreparedPCMReservation

    @MainActor
    init(capture: PlaybackLookaheadCapture, receipt: UUID, format: PreparedPCMFormat,
         coordinates: Coordinates, length: Length, frames: UInt64,
         chunks: [PreparedPCMChunk], observedDecodedEndFrame: UInt64?,
         reservation: PreparedPCMReservation) {
        self.capture = capture; self.receipt = receipt; self.format = format
        self.coordinates = coordinates; self.length = length
        windowStartFrame = 0; windowFrames = frames; self.chunks = chunks
        self.observedDecodedEndFrame = observedDecodedEndFrame; self.reservation = reservation
    }

    @MainActor
    func sharesBudget(with other: Self) -> Bool { reservation.budget === other.reservation.budget }

    /// Only the control side may request a second, aligned render copy.
    /// The original remains pinned independently for any retained window.
    @MainActor
    func makeRenderCopyReservation(bytes: Int) -> PCMRenderCopyReservation? {
        reservation.renderCopy(bytes: bytes)
    }

    var copiedBytes: Int { chunks.reduce(0) { $0 + $1.bytes.count } }
    var qualifiesPostTrimTimeline: Bool { coordinates == .verifiedLinearPCM }
}

enum PreparedPCMDecline: Equatable, Sendable {
    case nativeDecoderUnavailable, ambiguousAudioTracks, unsupportedPCMFormat, noSamples
    case residencyBudget, excessiveNativeBuffer, excessiveChunks
    case unqualifiedTimeline, changingPCMFormat
}

enum PreparedPCMHeadOutcome: Sendable {
    case decoded(PreparedPCMWindow)
    case declined(PreparedPCMDecline)
}

enum DecodedPCMPreparationError: Error, Sendable {
    case invalidTimeline, invalidPCM, changedFormat, mediaReadFailed
}

struct PreparedPCMHeadRequest: Sendable {
    let seconds: Double
    let maximumBytes: Int
    let maximumChunks: Int
    let maximumNativeBufferBytes: Int

    init(seconds: Double = 12, maximumBytes: Int = 32 * 1_024 * 1_024,
         maximumChunks: Int = 256, maximumNativeBufferBytes: Int = 32 * 1_024 * 1_024) {
        self.seconds = seconds.isFinite ? min(12, max(0, seconds)) : 0
        self.maximumBytes = min(32 * 1_024 * 1_024, max(0, maximumBytes))
        self.maximumChunks = min(256, max(0, maximumChunks))
        self.maximumNativeBufferBytes = min(32 * 1_024 * 1_024, max(0, maximumNativeBufferBytes))
    }
}

@MainActor
final class PreparedPCMResidencyBudget {
    private let maximumBytes: Int
    private(set) var retainedBytes = 0

    init(maximumBytes: Int = 64 * 1_024 * 1_024) {
        self.maximumBytes = min(64 * 1_024 * 1_024, max(0, maximumBytes))
    }
    fileprivate func reserve(_ bytes: Int) -> Bool {
        guard bytes > 0, bytes <= maximumBytes - retainedBytes else { return false }
        retainedBytes += bytes; return true
    }
    fileprivate func release(_ bytes: Int) { retainedBytes -= bytes }
}

@MainActor
final class PreparedPCMReservation {
    fileprivate let budget: PreparedPCMResidencyBudget
    private let maximumBytes: Int
    private weak var copy: PCMRenderCopyReservation?
    private(set) var bytes = 0

    init(budget: PreparedPCMResidencyBudget, maximumBytes: Int) {
        self.budget = budget; self.maximumBytes = maximumBytes
    }
    func reserve(_ count: Int) -> Bool {
        guard copy == nil, count > 0, count <= maximumBytes - bytes, budget.reserve(count) else { return false }
        bytes += count; return true
    }
    fileprivate func renderCopy(bytes count: Int) -> PCMRenderCopyReservation? {
        guard copy == nil, count > 0, count == bytes,
              count <= min(32 * 1_024 * 1_024, maximumBytes) - bytes, budget.reserve(count) else { return nil }
        let pin = PCMRenderCopyReservation(parent: self, bytes: count)
        copy = pin
        return pin
    }
    isolated deinit { budget.release(bytes) }
}

@MainActor
final class PCMRenderCopyReservation {
    private let parent: PreparedPCMReservation
    private let bytes: Int

    fileprivate init(parent: PreparedPCMReservation, bytes: Int) {
        self.parent = parent
        self.bytes = bytes
    }
    isolated deinit { parent.budget.release(bytes) }
}
