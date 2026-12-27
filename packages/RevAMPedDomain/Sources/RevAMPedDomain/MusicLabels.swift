import Foundation

/// Positive source metadata only. Missing, numeric and scheme-specific ratings
/// are unknown unless a provider has a supported, unambiguous mapping.
public enum ContentAdvisory: String, Codable, Sendable, Hashable {
    case explicit, clean

    public init?(declaredText value: String?) {
        guard let value, value.utf8.count <= 64 else { return nil }
        self.init(rawValue: value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}

public struct MusicLabelPreferences: Equatable, Sendable {
    // Inline facts are optional. Detailed inspection stays available on demand.
    public static let explicitKey = "musicLabels.explicit"
    public static let qualityKey = "musicLabels.quality"
    public static let codecKey = "musicLabels.codec"

    public var showExplicit: Bool
    public var showQuality: Bool
    public var showCodec: Bool

    public init(showExplicit: Bool = true, showQuality: Bool = false, showCodec: Bool = false) {
        self.showExplicit = showExplicit
        self.showQuality = showQuality
        self.showCodec = showCodec
    }

    /// A title, filename, URL or container never supplies a codec or advisory.
    /// This intentionally makes no inference about output routes or losslessness.
    public func labels(advisory: ContentAdvisory?, source: AudioQuality?, locale: Locale = .current) -> MusicLabels {
        let format = showCodec ? source?.compactCodec : nil
        var facts = [String]()
        if showQuality, let source {
            if let bits = source.bitDepth, (1...64).contains(bits) { facts.append("\(bits)-bit") }
            if let rate = source.sampleRate, rate.isFinite, (1_000...1_536_000).contains(rate) {
                let number = (rate / 1_000).formatted(.number.locale(locale).grouping(.never).precision(.fractionLength(0...3)))
                facts.append("\(number) kHz")
            }
            if facts.isEmpty, let bitrate = source.bitrateKbps, (1...1_000_000).contains(bitrate) {
                facts.append("\(bitrate) kbps")
            }
        }
        return .init(explicit: showExplicit && advisory == .explicit, codec: format,
                     quality: facts.isEmpty ? nil : facts.joined(separator: " · "))
    }
}

public struct MusicLabels: Equatable, Sendable {
    public let explicit: Bool
    public let codec: String?
    public let quality: String?
    public var sourceText: String? {
        let labels = [codec, quality].compactMap { $0 }
        return labels.isEmpty ? nil : labels.joined(separator: " · ")
    }
}

private extension AudioQuality {
    var compactCodec: String? {
        guard let codec, codec.utf8.count <= 32 else { return nil }
        // Only known source identifiers are useful as a compact label. Preserve
        // raw unknown values for a separate inspection view, never a row badge.
        switch codec.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "alac": return "ALAC"
        case "flac": return "FLAC"
        case "lpcm", "pcm", "pcm_s16le", "pcm_s24le", "pcm_s32le", "pcm_s16be",
             "pcm_s24be", "pcm_s32be", "pcm_f32le", "pcm_f64le": return "PCM"
        case "mp3", ".mp3": return "MP3"
        case "aac", "aac-lc": return "AAC"
        case "he-aac": return "HE-AAC"
        case "aac-eld": return "AAC-ELD"
        case "opus": return "Opus"
        case "vorbis": return "Vorbis"
        case "wavpack": return "WavPack"
        case "ape": return "APE"
        case "tta": return "TTA"
        case "ac-3", "ac3": return "AC-3"
        case "eac3", "ec-3": return "E-AC-3"
        default: return nil
        }
    }
}
