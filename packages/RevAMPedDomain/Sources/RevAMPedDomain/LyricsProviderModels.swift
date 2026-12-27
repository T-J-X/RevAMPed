#if os(Linux)
import Crypto
#else
import CryptoKit
#endif
import Foundation

/// Musical metadata explicitly supplied by the authorized recording authority, never display fallbacks.
public struct LyricsLookupDescriptor: Hashable, Sendable {
    public let recording: LyricsRecording
    public let title: String
    public let artist: String
    public let album: String?
    public let durationSeconds: Double
    public let metadataFingerprint: String

    public init?(recording: LyricsRecording, title: String, artist: String, album: String?, durationSeconds: Double) {
        guard recording.isValid, Self.validText(title), Self.validText(artist),
              album.map(Self.validText) ?? true, durationSeconds.isFinite, (1...3600).contains(durationSeconds) else { return nil }
        self.recording = recording; self.title = title; self.artist = artist; self.album = album
        self.durationSeconds = durationSeconds
        var framed = Data()
        for value in [title, artist, album ?? "", String(durationSeconds.bitPattern)] {
            let bytes = Data(value.utf8)
            framed.append(contentsOf: String(bytes.count).utf8); framed.append(0); framed.append(bytes)
        }
        metadataFingerprint = SHA256.hash(data: framed).map { String(format: "%02x", $0) }.joined()
    }

    /// Normalization preserves punctuation and edition/version qualifiers.
    public func matches(title: String, artist: String, album: String?, duration: Double) -> Bool {
        Self.validText(title) && Self.validText(artist) && duration.isFinite && (1...3600).contains(duration)
            && Self.normalized(title) == Self.normalized(self.title)
            && Self.normalized(artist) == Self.normalized(self.artist)
            && (self.album == nil || album.map { Self.normalized($0) == Self.normalized(self.album!) } == true)
            && abs(duration - durationSeconds) <= 2
    }

    private static func validText(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= 2048
            && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            && !["unknown artist", "unknown album", "imported music", "untitled track"].contains(normalized(value))
    }
    private static func normalized(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .lowercased(with: Locale(identifier: "en_US_POSIX"))
    }
}

/// Required operational identity. The caller must verify that the supplied contact is genuine.
public struct LyricsClientIdentity: Hashable, Sendable {
    public let headerValue: String
    public init?(name: String, version: String, contactURI: URL) {
        guard [name, version].allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128
            && !$0.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) }),
              contactURI.absoluteString.utf8.count <= 256, contactURI.query == nil, contactURI.fragment == nil,
              contactURI.user == nil, contactURI.password == nil else { return nil }
        switch contactURI.scheme?.lowercased() {
        case "https": guard contactURI.host?.isEmpty == false else { return nil }
        case "mailto": guard contactURI.path.contains("@"), !contactURI.path.contains(" ") else { return nil }
        default: return nil
        }
        headerValue = "\(name)/\(version) (\(contactURI.absoluteString))"
    }
}

/// A metadata match from LRCLIB, not proof of unique audio edition or a content-rights license.
public struct LyricsProviderProvenance: Equatable, Sendable {
    public let providerID = "lrclib"
    public let recordID: Int64
    public let fetchedAt: Date
    public let descriptor: LyricsLookupDescriptor
    public let retention = LyricsProviderRetention.sessionOnly
    public init?(recordID: Int64, fetchedAt: Date, descriptor: LyricsLookupDescriptor) {
        guard recordID > 0, fetchedAt.timeIntervalSinceReferenceDate.isFinite else { return nil }
        self.recordID = recordID; self.fetchedAt = fetchedAt; self.descriptor = descriptor
    }
}

public enum LyricsProviderRetention: Sendable { case sessionOnly }
public enum LyricsProvenance: Equatable, Sendable {
    case supplied(LyricsSource)
    case provider(LyricsProviderProvenance)
}

/// Readable content from the same parser; provider payloads are never supplied-store documents.
public struct LyricsResolvedContent: Equatable, Sendable {
    public let recording: LyricsRecording
    public let format: LyricsFormat
    public let rawText: String
    public let lines: [LyricsLine]
    public let metadata: [String: String]
    public let provenance: LyricsProvenance
    public var isTimed: Bool { format == .lrc }
    public init(supplied document: LyricsDocument) {
        self.init(recording: document.recording, format: document.format, rawText: document.rawText,
                  lines: document.lines, metadata: document.metadata, provenance: .supplied(document.source))
    }
    init(recording: LyricsRecording, format: LyricsFormat, rawText: String, lines: [LyricsLine],
         metadata: [String: String], provenance: LyricsProvenance) {
        self.recording = recording; self.format = format; self.rawText = rawText; self.lines = lines
        self.metadata = metadata; self.provenance = provenance
    }
    public func activeCues(at position: Double) -> [LyricsLine] {
        LyricsParser.activeCues(in: lines, isTimed: isTimed, at: position)
    }
}

public enum LyricsLookupFailure: Equatable, Sendable {
    case timeout, invalidResponse, unavailable, tooManyRequests, busy
    case rateLimited(until: Date), serverBusy(until: Date)
    case deferred(until: Date)
}
public enum LyricsLookupState: Equatable, Sendable {
    case idle, waitingForLocal, loading, available, instrumental, noMatch, incompleteMetadata, ambiguous
    case notConfigured, disabled, offline, cancelled
    case failed(LyricsLookupFailure)
}
public enum LyricsLookupOutcome: Equatable, Sendable {
    case available(LyricsResolvedContent), instrumental(LyricsProviderProvenance), noMatch, ambiguous
    case notConfigured, cancelled, failed(LyricsLookupFailure)
}
