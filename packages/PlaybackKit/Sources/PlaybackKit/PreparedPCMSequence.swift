import AVFoundation
import Foundation

/// A sample-defined section of a prepared local composition.
public struct PreparedPCMSegment: Equatable, Sendable, Identifiable {
    public let id: Int
    public let startFrame: Int64
    public let frameCount: Int64
    public let sampleRate: Int32
    public var startTime: CMTime { CMTime(value: startFrame, timescale: sampleRate) }
    public var duration: CMTime { CMTime(value: frameCount, timescale: sampleRate) }
}

/// Preparation failures do not silently convert or trim the source.
public enum PreparedPCMSequenceError: Error, Equatable, Sendable, LocalizedError {
    case invalidCount, notLocal, unsupportedFormat, mismatchedFormat, impreciseDuration, tooLong, unavailable
    public var errorDescription: String? {
        switch self {
        case .invalidCount: "Prepare between two and 64 local PCM tracks."
        case .notLocal: "This prepared sequence requires verified local audio files."
        case .unsupportedFormat: "This sequence path currently requires one mono or stereo linear PCM audio track per file."
        case .mismatchedFormat: "These files use different PCM formats. A qualified conversion policy is required."
        case .impreciseDuration: "The exact sample boundaries could not be established for these files."
        case .tooLong: "This prepared sequence exceeds the six-hour preparation limit."
        case .unavailable: "The local sequence could not be prepared. The original files are unchanged."
        }
    }
}

/// Builds one continuous native composition from already-local, sample-aligned PCM.
/// This is a renderer building block, not a competing player or automatic queue policy.
/// Callers must retain playback leases for every source until the composition is released.
@MainActor
public final class PreparedPCMSequence {
    public let asset: AVComposition
    public let segments: [PreparedPCMSegment]
    public let sampleRate: Int32
    public let channelCount: UInt32
    public let totalFrames: Int64
    private let sources: [AVURLAsset]

    private init(asset: AVComposition, segments: [PreparedPCMSegment], sampleRate: Int32, channels: UInt32, totalFrames: Int64, sources: [AVURLAsset]) {
        self.asset = asset; self.segments = segments; self.sampleRate = sampleRate
        channelCount = channels; self.totalFrames = totalFrames; self.sources = sources
    }
    /// Uses actual SDK format descriptions and track timing, never filename extensions.
    public static func prepare(files: [URL]) async throws -> PreparedPCMSequence {
        guard (2...64).contains(files.count) else { throw PreparedPCMSequenceError.invalidCount }
        guard files.allSatisfy(\.isFileURL) else { throw PreparedPCMSequenceError.notLocal }
        let composition = AVMutableComposition()
        guard let destination = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw PreparedPCMSequenceError.unavailable }
        var sources: [AVURLAsset] = []; var segments: [PreparedPCMSegment] = []
        var expected: AudioStreamBasicDescription?
        var position: Int64 = 0
        do {
            for (index, url) in files.enumerated() {
                try Task.checkCancellation()
                let source = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                guard try await source.load(.isComposable) else { throw PreparedPCMSequenceError.unsupportedFormat }
                let audioTracks = try await source.loadTracks(withMediaType: .audio)
                guard audioTracks.count == 1, let track = audioTracks.first else { throw PreparedPCMSequenceError.unsupportedFormat }
                let descriptions = try await track.load(.formatDescriptions)
                guard descriptions.count == 1, let description = descriptions.first,
                      let formatPointer = CMAudioFormatDescriptionGetStreamBasicDescription(description) else { throw PreparedPCMSequenceError.unsupportedFormat }
                let format = formatPointer.pointee
                guard format.mFormatID == kAudioFormatLinearPCM, (1...2).contains(format.mChannelsPerFrame),
                      format.mSampleRate.isFinite, (8_000...192_000).contains(format.mSampleRate),
                      format.mSampleRate.rounded() == format.mSampleRate else { throw PreparedPCMSequenceError.unsupportedFormat }
                if let expected, !sameFormat(expected, format) { throw PreparedPCMSequenceError.mismatchedFormat }
                expected = format
                let rate = Int32(format.mSampleRate)
                let range = try await track.load(.timeRange)
                let sampleStart = CMTimeConvertScale(range.start, timescale: rate, method: .roundHalfAwayFromZero)
                let sampleDuration = CMTimeConvertScale(range.duration, timescale: rate, method: .roundHalfAwayFromZero)
                guard sampleStart.isNumeric, sampleStart.value >= 0, CMTimeCompare(sampleStart, range.start) == 0,
                      sampleDuration.isNumeric, sampleDuration.value > 0,
                      CMTimeCompare(sampleDuration, range.duration) == 0 else { throw PreparedPCMSequenceError.impreciseDuration }
                let (end, overflow) = position.addingReportingOverflow(sampleDuration.value)
                guard !overflow, end <= Int64(rate) * 6 * 3600 else { throw PreparedPCMSequenceError.tooLong }
                try destination.insertTimeRange(range, of: track, at: CMTime(value: position, timescale: rate))
                segments.append(.init(id: index, startFrame: position, frameCount: sampleDuration.value, sampleRate: rate))
                sources.append(source); position = end
            }
            guard let format = expected, let immutable = composition.copy() as? AVComposition else { throw PreparedPCMSequenceError.unavailable }
            return PreparedPCMSequence(asset: immutable, segments: segments, sampleRate: Int32(format.mSampleRate), channels: format.mChannelsPerFrame, totalFrames: position, sources: sources)
        } catch let error as PreparedPCMSequenceError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw PreparedPCMSequenceError.unavailable }
    }
    /// Maps the composition timeline to an original occurrence without dropping boundary samples.
    public func segment(at time: CMTime) -> PreparedPCMSegment? {
        guard time.isNumeric, CMTimeCompare(time, .zero) >= 0 else { return nil }
        let frame = CMTimeConvertScale(time, timescale: sampleRate, method: .roundTowardZero).value
        guard frame >= 0, frame < totalFrames else { return nil }
        return segments.last { $0.startFrame <= frame }
    }
    private static func sameFormat(_ lhs: AudioStreamBasicDescription, _ rhs: AudioStreamBasicDescription) -> Bool {
        lhs.mSampleRate == rhs.mSampleRate && lhs.mFormatID == rhs.mFormatID && lhs.mFormatFlags == rhs.mFormatFlags &&
        lhs.mBytesPerPacket == rhs.mBytesPerPacket && lhs.mFramesPerPacket == rhs.mFramesPerPacket &&
        lhs.mBytesPerFrame == rhs.mBytesPerFrame && lhs.mChannelsPerFrame == rhs.mChannelsPerFrame && lhs.mBitsPerChannel == rhs.mBitsPerChannel
    }
}
