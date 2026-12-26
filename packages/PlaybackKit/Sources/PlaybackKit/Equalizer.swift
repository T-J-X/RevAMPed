import AudioDSP
import Foundation

/// User controls shared by streamed and downloaded PCM playback.
public struct EqualizerSettings: Codable, Equatable, Sendable {
    /// The ten filter centers, in hertz. Centers at or above Nyquist are inactive.
    public static let centerFrequencies: [Double] = [31, 63, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]

    /// Bypass retains the user's controls and ramps to an unprocessed signal.
    public var enabled: Bool
    /// Gain per center frequency, normalized to ten finite values in −12…12 dB.
    public var gains: [Double]
    /// Manual attenuation in −24…0 dB, applied before the filters.
    public var preampDB: Double
    /// Applies response-derived attenuation with a 1 dB margin when needed.
    /// This is a headroom estimate, not a true-peak limiter or clipping guarantee.
    public var autoHeadroom: Bool

    /// Creates controls. Invalid gains become neutral; missing bands become zero.
    public init(enabled: Bool = false, gains: [Double] = Array(repeating: 0, count: 10),
                preampDB: Double = 0, autoHeadroom: Bool = true) {
        self.enabled = enabled
        self.gains = Self.centerFrequencies.indices.map { index in
            guard gains.indices.contains(index), gains[index].isFinite else { return 0 }
            return min(12, max(-12, gains[index]))
        }
        self.preampDB = preampDB.isFinite ? min(0, max(-24, preampDB)) : 0
        self.autoHeadroom = autoHeadroom
    }

    /// A validated copy for persisted or directly edited values.
    public var normalized: Self {
        Self(enabled: enabled, gains: gains, preampDB: preampDB, autoHeadroom: autoHeadroom)
    }

    /// Neutral filters with processing enabled; distinct from bypass.
    public static let flat = Self(enabled: true)
    /// A restrained low-frequency lift, with automatic headroom enabled.
    public static let bassBoost = Self(enabled: true, gains: [3, 3, 2, 1, 0, 0, 0, 0, 0, 0])
    /// A restrained presence lift; not a hearing-correction profile.
    public static let vocal = Self(enabled: true, gains: [-1, -1, 0, 0, 1, 2, 2, 1, 0, 0])
    /// A restrained upper-frequency lift.
    public static let bright = Self(enabled: true, gains: [0, 0, 0, 0, 0, 0, 1, 2, 2, 2])

    /// The steady-state response of the actual coefficients, including preamp and headroom.
    /// Returns nil outside the valid sample-rate or frequency range.
    public func response(at frequency: Double, sampleRate: Double) -> Double? {
        guard validSampleRate(sampleRate), frequency.isFinite, frequency > 0, frequency < sampleRate / 2 else { return nil }
        var coefficients = configuration(sampleRate: sampleRate)
        return REVEQResponseDB(&coefficients, frequency)
    }

    /// Log-spaced points suitable for a response curve; not a measured audio spectrum.
    public func responseCurve(sampleRate: Double, pointCount: Int = 128) -> [EqualizerResponsePoint] {
        guard validSampleRate(sampleRate) else { return [] }
        var coefficients = configuration(sampleRate: sampleRate)
        let count = min(2_048, max(2, pointCount))
        let upperFrequency = min(20_000, sampleRate / 2 * 0.999)
        return (0..<count).map { index in
            let frequency = 20 * pow(upperFrequency / 20, Double(index) / Double(count - 1))
            return EqualizerResponsePoint(frequency: frequency, decibels: REVEQResponseDB(&coefficients, frequency))
        }
    }

    /// Extra attenuation selected by Auto headroom, excluding the manual preamp.
    public func headroomAttenuationDB(sampleRate: Double) -> Double {
        guard enabled, validSampleRate(sampleRate) else { return 0 }
        return configuration(sampleRate: sampleRate).headroomDB
    }

    /// Which controls have meaningful centers at the current render rate.
    public func activeBandIndices(sampleRate: Double) -> [Int] {
        guard validSampleRate(sampleRate) else { return [] }
        return Self.centerFrequencies.indices.filter { Self.centerFrequencies[$0] < sampleRate / 2 }
    }

    func configuration(sampleRate: Double) -> REVEQConfiguration {
        let settings = normalized
        var configuration = REVEQConfiguration()
        settings.gains.withUnsafeBufferPointer { gains in
            REVEQMakeConfiguration(sampleRate, gains.baseAddress, settings.preampDB,
                                   settings.autoHeadroom, settings.enabled, &configuration)
        }
        return configuration
    }

    private func validSampleRate(_ sampleRate: Double) -> Bool {
        sampleRate.isFinite && (8_000...768_000).contains(sampleRate)
    }
}

/// One point on the filter response, in hertz and decibels.
public struct EqualizerResponsePoint: Equatable, Sendable {
    /// Horizontal coordinate, in hertz.
    public let frequency: Double
    /// Vertical coordinate, in decibels.
    public let decibels: Double
}
