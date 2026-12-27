import AudioDSP
#if canImport(AVFoundation)
import AVFoundation
import MediaToolbox
#endif

/// Latest completed post-EQ/mix PCM block, before device volume and physical output.
/// This is a block meter, not a frequency spectrum, loudness measurement or true-peak meter.
public struct PlaybackVisualizationLevels: Equatable, Sendable {
    /// Root-mean-square amplitude across all frames and channels in this block.
    public let rms: Double
    /// Largest absolute sample amplitude in this block. Values above one are preserved.
    public let peak: Double
    /// False while disabled, unprepared, empty, invalid or being updated concurrently.
    public let isAvailable: Bool
    /// Observed PCM rate; nil when no valid current block is available.
    public let sampleRate: Double?
    /// Number of PCM channels contributing to the measurement.
    public let channelCount: Int

    /// An empty observation. Silence is instead available with zero RMS and peak.
    public static let unavailable = Self(rms: 0, peak: 0, isAvailable: false, sampleRate: nil, channelCount: 0)
}

/// One coherent completed PCM block identity and its actual aggregate sample levels.
/// Sequence/epoch come from the existing DSP reader, never from a UI or playback-progress guess.
public struct PlaybackVisualizationBlock: Equatable, Sendable {
    /// Actual post-EQ/mix PCM sample amplitudes and negotiated format.
    public let levels: PlaybackVisualizationLevels
    /// Stable even DSP publication sequence, scoped to this tap/meter epoch.
    public let sequence: UInt64
    /// Current DSP enable epoch accepted by the coherent read.
    public let epoch: UInt64

    init?(raw: REVEQVisualizationLevels) {
        guard raw.isAvailable, raw.sequence & 1 == 0,
              raw.rms.isFinite, raw.peak.isFinite, raw.rms >= 0, raw.peak >= 0,
              raw.rms <= raw.peak + max(1, raw.peak) * 1e-9,
              raw.sampleRate.isFinite, (8_000...768_000).contains(raw.sampleRate),
              (1...UInt32(REVEQMaximumChannels)).contains(raw.channelCount) else { return nil }
        levels = .init(rms: raw.rms, peak: raw.peak, isAvailable: true,
                       sampleRate: raw.sampleRate, channelCount: Int(raw.channelCount))
        sequence = raw.sequence
        epoch = raw.epoch
    }
}

/// Observed tap state. Requested EQ settings alone do not prove applied processing.
public struct EqualizerProcessingStatus: Equatable, Sendable {
    /// The observed PCM render rate; nil until a tap is prepared.
    public let sampleRate: Double?
    /// Observed PCM channel count, not a claim about the physical output device.
    public let channelCount: Int
    /// Whether the negotiated representation is a supported native-endian float layout.
    public let formatSupported: Bool
    /// Whether the latest rendered buffer included EQ or a bypass transition.
    public let isProcessing: Bool
    /// Cumulative processed samples exceeding ±1, or invalid filter output.
    public let overloadSampleCount: UInt64
    /// The latest source-read OSStatus; zero means no observed source-read error.
    public let sourceError: Int32
}

/// Creation failures are recoverable; playback must not claim EQ was applied.
public enum EqualizerTapError: Error, Equatable, Sendable {
    /// DSP state allocation failed.
    case allocationFailed
    /// MediaToolbox could not create the audio tap.
    case creationFailed(Int32)
}

#if canImport(AVFoundation)
/// One item tap controlled by the process's single playback authority.
/// Its C render callback owns filter state and never invokes Swift or an actor.
@MainActor
public final class EqualizerTap {
    /// The normalized controls most recently submitted by the authority.
    public private(set) var settings: EqualizerSettings
    private let state: OpaquePointer
    private let tap: MTAudioProcessingTap
    private var publishedSampleRate: Double = 0
    private var observedFormatGeneration: UInt64 = 0

    /// Creates a tap without requesting a sample-rate or channel-count conversion.
    /// Status reports the observed format; unsupported sample layouts bypass.
    public init(settings: EqualizerSettings = .init()) throws {
        guard let state = REVEQCreate() else { throw EqualizerTapError.allocationFailed }
        var createdTap: Unmanaged<MTAudioProcessingTap>?
        let result = REVEQCreateTap(state, &createdTap)
        guard result == noErr, let createdTap else {
            REVEQRelease(state)
            throw EqualizerTapError.creationFailed(result)
        }
        self.state = state
        self.tap = createdTap.takeRetainedValue()
        self.settings = settings.normalized
        publish(sampleRate: 48_000)
    }

    isolated deinit { REVEQRelease(state) }

    /// Applies this tap to the complete audio-track mix, including streaming assets.
    /// Attach the returned mix to one AVPlayerItem; make a separate tap for another item.
    public func makeAudioMix() -> AVAudioMix {
        let parameters = AVMutableAudioMixInputParameters()
        parameters.trackID = AVAudioMixInputParametersTrackID.mixID.rawValue
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }

    /// Publishes precomputed coefficients; the render thread applies a 20 ms crossfade.
    /// Repeated updates coalesce while an existing bank transition finishes.
    public func update(settings: EqualizerSettings) {
        self.settings = settings.normalized
        let rate = REVEQSampleRate(state)
        publish(sampleRate: rate > 0 ? rate : 48_000)
    }

    /// Enables block metering; off initially. Disable when its UI is not active.
    /// Toggling invalidates old levels immediately, without changing playback or EQ.
    public func setVisualizationEnabled(_ enabled: Bool) {
        REVEQSetVisualizationEnabled(state, enabled)
    }

    /// Reads one coherent completed block with bounded retries and no render-thread wait.
    /// Bypassed EQ is still metered. Display smoothing/clamping belongs to the UI.
    /// Native player mute may already silence this tap's PCM; available zero is valid.
    public var visualizationLevels: PlaybackVisualizationLevels {
        visualizationBlock?.levels ?? .unavailable
    }

    /// Reads levels and their completed-block sequence/epoch together, without creating a sampler.
    /// No timestamp is invented here: the existing playback sampler observes this identity.
    public var visualizationBlock: PlaybackVisualizationBlock? {
        PlaybackVisualizationBlock(raw: REVEQReadVisualizationLevels(state))
    }

    /// Read on the playback authority's existing periodic snapshot tick.
    /// A newly negotiated sample rate triggers coefficient preparation here, outside render.
    /// Until preparation reaches render, processing remains bypassed.
    public var status: EqualizerProcessingStatus {
        let generation = REVEQFormatGeneration(state)
        let rate = REVEQSampleRate(state)
        if rate.isFinite, (8_000...768_000).contains(rate),
           rate != publishedSampleRate || generation != observedFormatGeneration {
            publish(sampleRate: rate)
            observedFormatGeneration = generation
        }
        if rate == 0 { publishedSampleRate = 0 }
        return EqualizerProcessingStatus(sampleRate: rate > 0 ? rate : nil,
            channelCount: Int(REVEQChannelCount(state)), formatSupported: REVEQFormatSupported(state),
            isProcessing: REVEQIsProcessing(state), overloadSampleCount: REVEQOverloadCount(state),
            sourceError: REVEQLastSourceError(state))
    }

    private func publish(sampleRate: Double) {
        var configuration = settings.configuration(sampleRate: sampleRate)
        if REVEQPublish(state, &configuration) { publishedSampleRate = sampleRate }
    }
}

#endif
