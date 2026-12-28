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

/// A bounded caption for one recording. It never supplies a media identity
/// or replaces the metadata used to verify availability and playback.
public struct SongCredit: Equatable, Sendable {
    public let title: String
    public let artist: String?
    public let album: String?

    /// Supply the localized title to use for a blank or unusable tag.
    public init(_ track: Track, untitled: String) {
        title = Self.caption(track.title, id: track.id) ?? untitled
        artist = Self.caption(track.artist, id: track.id, placeholder: "unknown artist")
        album = Self.caption(track.album, id: track.id, placeholder: "unknown album")
    }

    public var detail: String? {
        switch (artist, album) {
        case let (artist?, album?): return artist + " · " + album
        case let (artist?, nil): return artist
        case let (nil, album?): return album
        case (nil, nil): return nil
        }
    }

    /// Use on an action whose accessible name would otherwise hide the artist.
    /// Omit absent fields instead of guessing from a path, server or filename.
    public var spokenName: String {
        [title, artist, album].compactMap { $0 }.joined(separator: ", ")
    }

    private static let recordingExtensions: Set<String> = [
        "aac", "aif", "aiff", "alac", "ape", "caf", "flac", "m4a", "mp3", "mp4", "ogg", "opus", "wav", "wv",
    ]

    private static func caption(_ value: String, id: MediaID, placeholder: String? = nil) -> String? {
        guard value.utf8.count <= 1_024,
              !value.unicodeScalars.contains(where: { scalar in
                  switch scalar.properties.generalCategory {
                  case .control, .lineSeparator, .paragraphSeparator: return true
                  // Keep legitimate script and emoji joiners, reject direction overrides.
                  case .format: return scalar.value != 0x200C && scalar.value != 0x200D
                  default: return false
                  }
              }) else { return nil }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.unicodeScalars.contains(where: {
            !CharacterSet.whitespaces.contains($0) && $0.properties.generalCategory != .format
        }) else { return nil }
        let key = text.lowercased()
        if let placeholder, key == placeholder || key == "unknown" || key == "(unknown)" { return nil }
        // Metadata imported from a file manager can contain a link,
        // projected device identifier or path. Preserve ordinary slashes
        // in artist names, dates and subtitles.
        if id.server == "device-original" {
            for part in [id.key, id.account, id.library, id.server] where !part.isEmpty {
                let token = part.lowercased()
                if key == token || (UUID(uuidString: token) != nil && key.contains(token)) { return nil }
            }
        }
        guard !key.contains("://"), !key.contains("\\"), !key.contains(":/") else { return nil }
        for word in key.split(whereSeparator: { character in
            if character.isWhitespace || character == "\"" || character == "'" { return true }
            switch character.unicodeScalars.first?.properties.generalCategory {
            case .openPunctuation, .initialPunctuation: return true
            default: return false
            }
        }) {
            if word.count > 1 && word.hasPrefix("/") { return nil }
            if word.hasPrefix("~/") || word.hasPrefix("./") || word.hasPrefix("../") ||
                word.hasPrefix("file:") || word.hasPrefix("http:") || word.hasPrefix("https:") ||
                word.hasPrefix("www.") { return nil }
        }
        if key.contains("/"), key.contains(".") {
            for suffix in key.split(separator: ".", omittingEmptySubsequences: false).dropFirst() {
                let ext = suffix.prefix { $0.isLetter || $0.isNumber }
                if recordingExtensions.contains(String(ext)) { return nil }
            }
        }
        return text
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
