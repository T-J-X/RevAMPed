import CryptoKit
import Foundation

/// An explicitly selected device library, independent of Plex authorization.
public struct DeviceLibraryID: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: UUID
    public init(rawValue: UUID) { self.rawValue = rawValue }
}

/// Permanent local recording identity; queue occurrences retain their own UUIDs.
public struct LocalMusicID: Codable, Hashable, Sendable {
    public let libraryID: DeviceLibraryID
    public let rawValue: UUID
    public init(libraryID: DeviceLibraryID, rawValue: UUID) { self.libraryID = libraryID; self.rawValue = rawValue }
    /// A compatibility projection, never a proof of authorization or an inferred origin.
    public var mediaID: MediaID {
        MediaID(account: "device-library.\(libraryID.rawValue.uuidString)", server: "device-original",
                library: libraryID.rawValue.uuidString, key: rawValue.uuidString)
    }
}

/// Remote identity only; a verified Plex person session must authorize its selection.
public struct PlexLibraryScope: Codable, Hashable, Sendable {
    public let account: String
    public let server: String
    public let library: String
    public init(account: String, server: String, library: String) {
        self.account = account; self.server = server; self.library = library
    }
}

/// Selection of one isolated library. A device selection never unlocks Plex Home.
public enum MusicLibraryContext: Codable, Hashable, Sendable {
    case device(DeviceLibraryID)
    case plex(PlexLibraryScope)
}

/// Available embedded tags; missing values are not invented provider metadata.
public struct LocalMusicMetadata: Codable, Hashable, Sendable {
    public var title: String?
    public var artist: String?
    public var album: String?
    public var albumArtist: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    public var year: Int?
    public var genres: [String]
    public init(title: String? = nil, artist: String? = nil, album: String? = nil, albumArtist: String? = nil,
                trackNumber: Int? = nil, discNumber: Int? = nil, year: Int? = nil, genres: [String] = []) {
        self.title = title; self.artist = artist; self.album = album; self.albumArtist = albumArtist
        self.trackNumber = trackNumber; self.discNumber = discNumber; self.year = year; self.genres = genres
    }
    public var isValid: Bool {
        [title, artist, album, albumArtist].compactMap { $0 }.allSatisfy(Self.validText) &&
        genres.count <= 128 && genres.allSatisfy(Self.validText) &&
        [trackNumber, discNumber].compactMap { $0 }.allSatisfy { $0 > 0 && $0 <= 1_000_000 } &&
        (year == nil || (1...9_999).contains(year!))
    }
    static func validText(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= 65_536 &&
        !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

/// Provenance of a presented metadata value.
public enum LocalMusicMetadataOrigin: String, Codable, Hashable, Sendable { case embedded, filename, unavailable }
/// Availability of an owned original, distinct from its previous format/decoder evidence.
public enum LocalMusicAvailability: String, Codable, Hashable, Sendable { case ready, missing, removed }

/// A bounded real native PCM decode probe, not whole-file or physical-output qualification.
public struct LocalMusicDecoderEvidence: Codable, Hashable, Sendable {
    public let backend: String
    public let version: Int
    public let decodedFrames: Int
    public let sampleRate: Double
    public let channels: Int
    public init(backend: String = "AVFoundation", version: Int = 1, decodedFrames: Int, sampleRate: Double, channels: Int) {
        self.backend = backend; self.version = version; self.decodedFrames = decodedFrames
        self.sampleRate = sampleRate; self.channels = channels
    }
    public var isValid: Bool {
        backend == "AVFoundation" && version == 1 && (1...4_096).contains(decodedFrames) &&
        sampleRate.isFinite && sampleRate > 0 && (1...64).contains(channels)
    }
}

/// A bounded embedded sidecar reference. Bytes are reopened from the protected original.
public struct LocalMusicEmbeddedReference: Codable, Hashable, Sendable {
    public let sha256: String
    public let bytes: Int
    public init(sha256: String, bytes: Int) { self.sha256 = sha256; self.bytes = bytes }
    public var isValid: Bool { LocalMusicRecord.isSHA256(sha256) && bytes > 0 }
}

/// One retained original and its real inspected facts, without an external file URL/bookmark.
public struct LocalMusicRecord: Codable, Hashable, Sendable, Identifiable {
    public let id: LocalMusicID
    public let artifactID: UUID
    public let originalSHA256: String
    public let bytes: Int64
    public let displayFilename: String
    public let metadata: LocalMusicMetadata
    public let sourceFormat: AudioQuality
    public let decoder: LocalMusicDecoderEvidence
    public let duration: Double?
    public let artwork: LocalMusicEmbeddedReference?
    public let embeddedLyrics: LocalMusicEmbeddedReference?
    public let addedAt: Date
    public var availability: LocalMusicAvailability
    public init(id: LocalMusicID, artifactID: UUID, originalSHA256: String, bytes: Int64,
                displayFilename: String, metadata: LocalMusicMetadata, sourceFormat: AudioQuality,
                decoder: LocalMusicDecoderEvidence, duration: Double? = nil,
                artwork: LocalMusicEmbeddedReference? = nil, embeddedLyrics: LocalMusicEmbeddedReference? = nil,
                addedAt: Date = .now, availability: LocalMusicAvailability = .ready) {
        self.id = id; self.artifactID = artifactID; self.originalSHA256 = originalSHA256; self.bytes = bytes
        self.displayFilename = displayFilename; self.metadata = metadata; self.sourceFormat = sourceFormat
        self.decoder = decoder; self.duration = duration; self.artwork = artwork; self.embeddedLyrics = embeddedLyrics
        self.addedAt = addedAt; self.availability = availability
    }
    public var titleOrigin: LocalMusicMetadataOrigin { metadata.title == nil ? .filename : .embedded }
    public var artistOrigin: LocalMusicMetadataOrigin { metadata.artist == nil ? .unavailable : .embedded }
    public var albumOrigin: LocalMusicMetadataOrigin { metadata.album == nil ? .unavailable : .embedded }
    public var isPlayable: Bool { availability == .ready && decoder.isValid }
    public var lyricsRecording: LyricsRecording { .init(mediaID: id.mediaID, sourcePartID: originalSHA256) }

    /// Known embedded artist/album tags group deterministically. Unknown grouping remains
    /// recording-specific; equal filename titles cannot merge unrelated music.
    public var track: Track {
        let artistID = groupedID(kind: "artist", fields: metadata.artist.map { [$0] })
        let albumFields: [String]?
        if let album = metadata.album, let artist = metadata.albumArtist ?? metadata.artist {
            albumFields = [album, artist, metadata.year.map(String.init) ?? ""]
        } else { albumFields = nil }
        let fallback = URL(fileURLWithPath: displayFilename).deletingPathExtension().lastPathComponent
        return Track(id: id.mediaID, title: metadata.title ?? (fallback.isEmpty ? "Imported music" : fallback),
                     artist: metadata.artist ?? "Unknown Artist", album: metadata.album ?? "Unknown Album",
                     albumID: groupedID(kind: "album", fields: albumFields), artistID: artistID,
                     duration: duration, discNumber: metadata.discNumber, trackNumber: metadata.trackNumber,
                     year: metadata.year, genres: metadata.genres)
    }
    public var isValid: Bool {
        Self.isSHA256(originalSHA256) && bytes > 0 && LocalMusicMetadata.validText(displayFilename) &&
        displayFilename == URL(fileURLWithPath: displayFilename).lastPathComponent &&
        metadata.isValid && decoder.isValid && (duration == nil || (duration!.isFinite && duration! >= 0)) &&
        (sourceFormat.sampleRate == nil || (sourceFormat.sampleRate!.isFinite && sourceFormat.sampleRate! > 0)) &&
        (sourceFormat.channels == nil || (1...64).contains(sourceFormat.channels!)) &&
        (sourceFormat.bitDepth == nil || (1...64).contains(sourceFormat.bitDepth!)) &&
        [sourceFormat.codec, sourceFormat.container].compactMap { $0 }.allSatisfy { LocalMusicMetadata.validText($0) && $0.utf8.count <= 128 } &&
        (sourceFormat.bitrateKbps == nil || sourceFormat.bitrateKbps! > 0) &&
        (artwork == nil || (artwork!.isValid && artwork!.bytes <= 12 * 1_024 * 1_024)) &&
        (embeddedLyrics == nil || (embeddedLyrics!.isValid && embeddedLyrics!.bytes <= 1_048_576))
    }
    public static func isSHA256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private func groupedID(kind: String, fields: [String]?) -> MediaID {
        let key: String
        if let fields {
            let framed = (["device-tag-group-v1", kind] + fields).reduce(into: Data()) { data, value in
                let bytes = Data(value.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping.utf8)
                data.append(contentsOf: String(bytes.count).utf8); data.append(0); data.append(bytes)
            }
            key = kind + "." + SHA256.hash(data: framed).map { String(format: "%02x", $0) }.joined()
        } else { key = kind + ".recording." + id.rawValue.uuidString }
        return MediaID(account: id.mediaID.account, server: id.mediaID.server, library: id.mediaID.library, key: key)
    }
}

/// Exact-byte reuse is scoped to this device library; Keep Both preserves separate recordings.
public enum LocalMusicDuplicatePolicy: String, Codable, Sendable { case reuseExactOriginal, keepBoth }
/// Resource bounds; these are not a codec allowlist.
public struct LocalMusicImportPolicy: Codable, Hashable, Sendable {
    public var maximumFiles: Int
    public var maximumFileBytes: Int64
    public var maximumBatchBytes: Int64
    public var minimumFreeBytes: Int64
    public var duplicates: LocalMusicDuplicatePolicy
    public init(maximumFiles: Int = 256, maximumFileBytes: Int64 = 2_147_483_648,
                maximumBatchBytes: Int64 = 8_589_934_592, minimumFreeBytes: Int64 = 2_147_483_648,
                duplicates: LocalMusicDuplicatePolicy = .reuseExactOriginal) {
        self.maximumFiles = maximumFiles; self.maximumFileBytes = maximumFileBytes
        self.maximumBatchBytes = maximumBatchBytes; self.minimumFreeBytes = minimumFreeBytes; self.duplicates = duplicates
    }
    public var isValid: Bool { (1...256).contains(maximumFiles) && maximumFileBytes > 0 && maximumBatchBytes > 0 && minimumFreeBytes >= 0 }
}
/// Safe import failures never carry URLs, paths, media metadata or underlying provider errors.
public enum LocalMusicImportError: String, Error, Codable, Hashable, Sendable, LocalizedError {
    case invalidLibrary, invalidPolicy, invalidBatch, accessUnavailable, insufficientSpace, tooLarge
    case changedInput, invalidMedia, protectedContent, unsupportedDecoder, cancelled, storageFailure, corruptOriginal
    public var errorDescription: String? {
        switch self {
        case .invalidLibrary: "Choose the device library before importing music."
        case .invalidPolicy: "The import limits are invalid."
        case .invalidBatch: "This import is unavailable or already running."
        case .accessUnavailable: "This file is unavailable. Choose it again when its provider is ready."
        case .insufficientSpace: "There is not enough free space to protect this original safely."
        case .tooLarge: "This selection exceeds the configured import limits."
        case .changedInput: "This file changed during import. Its original was left untouched."
        case .invalidMedia: "This file contains no valid audio for import."
        case .protectedContent: "Protected music cannot be imported through this audio path."
        case .unsupportedDecoder: "This music is not supported by the currently verified decoder."
        case .cancelled: "The import was cancelled. Completed originals remain available."
        case .storageFailure: "The import could not be saved. Previously saved music remains available."
        case .corruptOriginal: "This imported original is missing or damaged. Import the source again."
        }
    }
}
public enum LocalMusicImportDisposition: String, Codable, Sendable { case queued, imported, alreadyPresent, failed, cancelled }
public struct LocalMusicImportOutcome: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let displayFilename: String
    public var disposition: LocalMusicImportDisposition
    public var recordingID: LocalMusicID?
    public var error: LocalMusicImportError?
    public init(id: UUID = UUID(), displayFilename: String, disposition: LocalMusicImportDisposition = .queued,
                recordingID: LocalMusicID? = nil, error: LocalMusicImportError? = nil) {
        self.id = id; self.displayFilename = displayFilename; self.disposition = disposition; self.recordingID = recordingID; self.error = error
    }
}
public enum LocalMusicImportState: String, Codable, Sendable { case running, completed, cancelled, interrupted }
public struct LocalMusicImportBatch: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let libraryID: DeviceLibraryID
    public var state: LocalMusicImportState
    public var outcomes: [LocalMusicImportOutcome]
    public let createdAt: Date
    public init(id: UUID, libraryID: DeviceLibraryID, state: LocalMusicImportState = .running,
                outcomes: [LocalMusicImportOutcome], createdAt: Date = .now) {
        self.id = id; self.libraryID = libraryID; self.state = state; self.outcomes = outcomes; self.createdAt = createdAt
    }
}
public struct LocalMusicImportProgress: Sendable {
    public let batchID: UUID
    public let itemID: UUID
    public let completedItems: Int
    public let totalItems: Int
    public let bytesCopied: Int64
    public init(batchID: UUID, itemID: UUID, completedItems: Int, totalItems: Int, bytesCopied: Int64) {
        self.batchID = batchID; self.itemID = itemID; self.completedItems = completedItems
        self.totalItems = totalItems; self.bytesCopied = bytesCopied
    }
}
