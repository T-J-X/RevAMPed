import Foundation

/// What an audio item permits the system to spatialize. The listener's system
/// controls, output, and source layout determine what is actually rendered.
public enum SpatialAudioPreference: String, CaseIterable, Sendable {
    case systemDefault, includeStereo, off

    private static let key = "RevAMPed.spatialAudioPreference.v1"

    static func load(from defaults: UserDefaults?) -> Self {
        guard let value = defaults?.string(forKey: key) else { return .systemDefault }
        return Self(rawValue: value) ?? .systemDefault
    }

    func persist(to defaults: UserDefaults?) {
        defaults?.set(rawValue, forKey: Self.key)
    }

    public var title: String {
        switch self {
        case .systemDefault: "System"
        case .includeStereo: "Include stereo"
        case .off: "Off"
        }
    }
    public var detail: String {
        switch self {
        case .systemDefault: "Use the system’s spatial audio settings for this recording."
        case .includeStereo: "Allow spatial effects for eligible mono and stereo recordings too."
        case .off: "Ask the system to leave spatial effects off for this player."
        }
    }
}

/// Read at the time the current audio session changes. Never persist an output
/// name, identifier, motion sample, or historical rendering observation.
public struct SpatialPlaybackObservation: Sendable, Equatable {
    public enum Route: Sendable, Equatable { case airPlay, carAudio, other }
    public enum Mode: Sendable, Equatable {
        case monoStereo, surround, spatialAudio, dolbyAudio, dolbyAtmos

        var title: String {
            switch self {
            case .monoStereo: "Mono or stereo"
            case .surround: "Surround"
            case .spatialAudio: "Spatial audio"
            case .dolbyAudio: "Dolby Audio"
            case .dolbyAtmos: "Dolby Atmos"
            }
        }
    }
    public let route: Route
    public let mode: Mode?
    public let spatialAudioEnabled: Bool

    public init(route: Route, mode: Mode?, spatialAudioEnabled: Bool) {
        self.route = route
        self.mode = route == .other ? nil : mode
        self.spatialAudioEnabled = spatialAudioEnabled
    }

    /// AVAudioSession reports a rendering mode only on eligible routes.
    var renderingSummary: String? { mode?.title }
}

/// Each row describes the stream, never a catalog tag, file extension, or an output route.
struct PlaybackStreamDescription: Equatable, Sendable {
    enum Layout: Sendable { case conventional, binaural, other }
    let format: UInt32
    let channels: UInt32
    let rate: Double
    let layout: Layout

    var plausible: Bool {
        format != 0 && (1...256).contains(channels) && rate.isFinite && rate > 0
    }

    // Core Audio four-character IDs. The extended format list can carry
    // ec+3 even when the stream's baseline format is the ec-3 core.
    static let ac3: UInt32 = 0x61632D33
    static let enhancedAC3: UInt32 = 0x65632D33
    static let joc: UInt32 = 0x65632B33
    var dolbyFamily: Bool { [Self.ac3, Self.enhancedAC3, Self.joc].contains(format) }

    var ordinaryFamily: UInt32? {
        switch format {
        case 0x61616320, 0x61616368, 0x61616370: 0x61616320  // AAC LC, HE, HE v2
        case 0x6C70636D, 0x616C6163, 0x666C6163,             // PCM, ALAC, FLAC
             0x2E6D7033, 0x6F707573, 0x766F7262,             // MP3, Opus, Vorbis
             0x616C6177, 0x756C6177: format                  // A-law, μ-law
        default: nil
        }
    }
}

/// Make the decision before installing a mix-wide tap. Turning off the
/// filters after installation cannot restore compressed object metadata.
enum PlaybackSignalPath: Sendable, Equatable {
    case ordinary(channels: UInt32)
    case multichannel(channels: UInt32)
    case binaural
    case dolbyDigital(enhanced: Bool)
    case joc(decoder: JOCDecoder)
    case protectedContent
    case unverified

    enum JOCDecoder: Equatable, Sendable { case objectFormat, core, unknown }
    enum Spatialization: Equatable { case systemDefault, includeStereo, off }

    static let maximumFormats = 32

    /// Size is in bytes. Reject malformed lengths before reading a single
    /// element. A missing optional list is distinct from an invalid pointer.
    static func formatCount(bytes: Int, stride: Int, hasPointer: Bool) -> Int? {
        guard stride > 0, bytes >= 0 else { return nil }
        guard hasPointer else { return bytes == 0 ? 0 : nil }
        guard bytes > 0, bytes % stride == 0, bytes / stride <= maximumFormats else { return nil }
        return bytes / stride
    }

    static func inspect(_ primary: PlaybackStreamDescription, alternatives: [PlaybackStreamDescription],
                        richest: PlaybackStreamDescription?) -> Self {
        guard primary.plausible, alternatives.count <= maximumFormats,
              alternatives.allSatisfy(\.plausible) else { return .unverified }
        let streams = [primary] + alternatives
        if streams.contains(where: \.dolbyFamily) {
            // A legacy AC-3 presentation cannot establish an Enhanced AC-3
            // object extension. Contradictory layouts never disable system effects.
            guard streams.allSatisfy({ $0.dolbyFamily && $0.layout != .binaural }) else { return .unverified }
            if streams.contains(where: { $0.format == PlaybackStreamDescription.ac3 }) {
                return streams.allSatisfy { $0.format == PlaybackStreamDescription.ac3 }
                    ? .dolbyDigital(enhanced: false) : .unverified
            }
            // Do not infer JOC from a richer decoder, channel count, or
            // metadata on an unrelated representation.
            if alternatives.contains(where: { $0.format == PlaybackStreamDescription.joc }) {
                let decoder: JOCDecoder
                if let richest, richest.plausible, richest.dolbyFamily,
                   richest.format != PlaybackStreamDescription.ac3, richest.layout != .binaural {
                    decoder = richest.format == PlaybackStreamDescription.joc ? .objectFormat : .core
                } else { decoder = .unknown }
                return .joc(decoder: decoder)
            }
            guard !streams.contains(where: { $0.format == PlaybackStreamDescription.joc }) else { return .unverified }
            return .dolbyDigital(enhanced: true)
        }
        guard let family = primary.ordinaryFamily, streams.allSatisfy({ $0.ordinaryFamily == family }) else {
            return .unverified
        }
        let channels = primary.channels
        guard streams.allSatisfy({ $0.channels == channels }) else { return .unverified }
        if streams.contains(where: { $0.layout == .binaural }) {
            guard channels == 2, streams.allSatisfy({ $0.layout != .other }) else { return .unverified }
            if let richest {
                guard richest.plausible, richest.ordinaryFamily == family,
                      richest.channels == channels, richest.layout != .other else { return .unverified }
            }
            return .binaural
        }
        if channels > 2 { return .multichannel(channels: channels) }
        guard streams.allSatisfy({ $0.layout == .conventional }) else { return .unverified }
        if let richest {
            guard richest.plausible, richest.ordinaryFamily == family, richest.channels == channels,
                  richest.layout == .conventional else { return .unverified }
        }
        return .ordinary(channels: channels)
    }

    var allowsPCM: Bool {
        if case .ordinary = self { return true }
        return false
    }
    func spatialization(for preference: SpatialAudioPreference) -> Spatialization {
        if preference == .off || self == .binaural { return .off }
        if preference == .includeStereo, allowsPCM { return .includeStereo }
        return .systemDefault
    }
    var sourceSummary: String? {
        switch self {
        case .ordinary(let channels): channels == 1 ? "Mono" : "Stereo"
        case .multichannel(let channels): "Multichannel · \(channels) channels"
        case .binaural: "Binaural"
        case .dolbyDigital(let enhanced): enhanced ? "Dolby Digital Plus" : "Dolby Digital"
        case .joc: "Dolby Digital Plus with Dolby Atmos (JOC)"
        case .protectedContent, .unverified: nil
        }
    }

    var systemProcessingReason: String? {
        switch self {
        case .ordinary: return nil
        case .unverified: return "Audio layout unverified. EQ and level metering are bypassed."
        case .joc(.core): return "The available decoder reports a Dolby core format. EQ and level metering are bypassed."
        case .joc(.unknown): return "Object decoding is unconfirmed. EQ and level metering are bypassed."
        default: return "The system handles this mix. EQ and level metering are bypassed."
        }
    }
}

/// An observation is evidence only for the current playing item on its current
/// route. A device preference is never proof that head tracking is engaged.
struct SpatialPlaybackState: Equatable, Sendable {
    private(set) var observation: SpatialPlaybackObservation?
    private var source: UUID?
    private var route: UUID?

    mutating func publish(_ value: SpatialPlaybackObservation?, source: UUID, route: UUID, active: Bool) {
        guard active, let value else { self = Self(); return }
        self.source = source
        self.route = route
        observation = value
    }

    func current(source: UUID, route: UUID, active: Bool) -> SpatialPlaybackObservation? {
        guard active, source == self.source, route == self.route else { return nil }
        return observation
    }

    static func trackingSummary(_ value: SpatialPlaybackObservation?, preference: SpatialAudioPreference,
                                binaural: Bool) -> String {
        if binaural { return "This recording is already binaural. Additional spatial effects are off." }
        if preference == .off { return "Spatial effects are off in RevAMPed. System settings may override this preference." }
        if let value {
            if value.route != .other { return "Head tracking is managed by the system on compatible headphones." }
            if value.spatialAudioEnabled {
                return "Spatial audio is enabled for this output. Check Control Center for the current head tracking setting."
            }
        }
        return "With compatible headphones, choose Fixed or Head Tracked in Control Center."
    }
}
