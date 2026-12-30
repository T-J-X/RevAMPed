import AudioDSP
import Foundation

/// User controls shared by streamed and downloaded PCM playback.
public struct EqualizerSettings: Codable, Equatable, Sendable {
    /// The ten filter centers, in hertz. A band needs a stable filter below Nyquist.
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

    /// A calculated response curve. At normal display resolutions include
    /// each active center even if the peak is narrower than one grid interval.
    public func responseCurve(sampleRate: Double, pointCount: Int = 128) -> [EqualizerResponsePoint] {
        guard validSampleRate(sampleRate) else { return [] }
        var coefficients = configuration(sampleRate: sampleRate)
        let count = min(2_048, max(2, pointCount))
        let centers = activeBandIndices(sampleRate: sampleRate).map { Self.centerFrequencies[$0] }
        let nyquist = sampleRate / 2
        let last = centers.last ?? 20
        let gap = nyquist - last
        let upperFrequency = min(20_000, max(nyquist * 0.999, last + 0.97 * gap))
        // Pin the centers and both shoulders of a narrow final band. Otherwise
        // a line from the preceding logarithmic tick exaggerates its bandwidth.
        var anchors = [20.0]
        if count >= 32 {
            anchors += centers.dropLast()
            if gap < last * 0.25 {
                let offsets = [-12.0, -5, -2, -1, -0.5, -0.2, -0.08, 0, 0.08, 0.2, 0.4, 0.65, 0.83]
                let lower = anchors.last ?? 20
                anchors += offsets.map { last + $0 * gap }.filter { $0 > lower && $0 < upperFrequency }
            } else if !centers.isEmpty {
                anchors.append(last)
            }
        }
        anchors.append(upperFrequency)
        // Distribute the remaining samples by logarithmic width. Rounding
        // cumulative positions keeps the requested count at every rate.
        let spare = count - anchors.count
        var frequencies = [20.0]
        var used = 0
        for (low, high) in zip(anchors, anchors.dropFirst()) {
            let fraction = log(high / 20) / log(upperFrequency / 20)
            let target = Int((Double(spare) * fraction).rounded())
            let steps = target - used + 1
            for i in 1..<steps {
                frequencies.append(low * pow(high / low, Double(i) / Double(steps)))
            }
            frequencies.append(high)
            used = target
        }
        return frequencies.map { frequency in
            EqualizerResponsePoint(frequency: frequency, decibels: REVEQResponseDB(&coefficients, frequency))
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
        return Self.centerFrequencies.indices.filter { REVEQBandIsActive(sampleRate, UInt32($0)) }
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

/// A basic control moves a group of the existing ten filters together.
/// This is a view of the current output profile. There is only one DSP curve.
public enum EqualizerZone: String, CaseIterable, Identifiable, Sendable {
    case bass, midrange, treble

    public var id: String { rawValue }

    fileprivate var indices: Range<Int> {
        switch self {
        case .bass: 0..<3
        case .midrange: 3..<7
        case .treble: 7..<10
        }
    }
}

public struct EqualizerZoneControl: Equatable, Sendable {
    /// Mean of the active slider gains, not measured acoustic response.
    public let gainDB: Double
    /// Common shift limits. A zone containing both extremes has no room to move.
    public let rangeDB: ClosedRange<Double>
    public let activeFrequencies: [Double]
}

extension EqualizerSettings {
    /// Before a render rate is available, edits apply to the complete preset.
    /// A reported rate must be valid. Dormant bands retain their saved values.
    public func zoneControl(_ zone: EqualizerZone, sampleRate: Double?) -> EqualizerZoneControl? {
        let active = sampleRate.map { activeBandIndices(sampleRate: $0) } ?? Array(Self.centerFrequencies.indices)
        let indices = zone.indices.filter { active.contains($0) }
        let levels = normalized.gains
        let values = indices.map { levels[$0] }
        guard let low = values.min(), let high = values.max() else { return nil }
        let mean = values.reduce(0, +) / Double(values.count)
        let lower = max(-12, mean - (low + 12))
        let upper = min(12, mean + (12 - high))
        return EqualizerZoneControl(gainDB: mean, rangeDB: lower...upper,
                                    activeFrequencies: indices.map { Self.centerFrequencies[$0] })
    }

    /// Apply one bounded delta to preserve fine adjustments within the zone.
    /// Neither changing modes nor editing a bypassed profile enables processing.
    public mutating func setZoneGain(_ value: Double, for zone: EqualizerZone, sampleRate: Double?) {
        guard value.isFinite, let control = zoneControl(zone, sampleRate: sampleRate) else { return }
        let delta = min(control.rangeDB.upperBound, max(control.rangeDB.lowerBound, value)) - control.gainDB
        guard delta != 0 else { return }
        var settings = normalized
        for index in zone.indices where control.activeFrequencies.contains(Self.centerFrequencies[index]) {
            settings.gains[index] = min(12, max(-12, settings.gains[index] + delta))
        }
        self = settings
    }
}

/// One point on the filter response, in hertz and decibels.
public struct EqualizerResponsePoint: Equatable, Sendable {
    /// Horizontal coordinate, in hertz.
    public let frequency: Double
    /// Vertical coordinate, in decibels.
    public let decibels: Double
}
