import Foundation

/// Permanent identity independent of connection addresses and credentials.
public struct MediaID: Codable, Hashable, Sendable, Identifiable {
    public let account: String
    public let server: String
    public let library: String
    public let key: String
    public var id: Self { self }
    public init(account: String, server: String, library: String, key: String) {
        self.account = account; self.server = server; self.library = library; self.key = key
    }
}

/// Metadata as reported by a source; unknown fields remain nil.
public struct AudioQuality: Codable, Hashable, Sendable {
    public var codec: String?
    public var container: String?
    public var sampleRate: Double?
    public var bitDepth: Int?
    public var channels: Int?
    public var bitrateKbps: Int?
    public init(codec: String? = nil, container: String? = nil, sampleRate: Double? = nil, bitDepth: Int? = nil, channels: Int? = nil, bitrateKbps: Int? = nil) {
        self.codec = codec; self.container = container; self.sampleRate = sampleRate
        self.bitDepth = bitDepth; self.channels = channels; self.bitrateKbps = bitrateKbps
    }
}

/// One available media representation and its server-relative resource path.
public struct MediaPart: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let path: String
    public let size: Int64?
    public let quality: AudioQuality
    public init(id: String, path: String, size: Int64? = nil, quality: AudioQuality = .init()) {
        self.id = id; self.path = path; self.size = size; self.quality = quality
    }
}

/// A track is metadata, independent of queue occurrences and retained files.
public struct Track: Codable, Hashable, Sendable, Identifiable {
    public let id: MediaID
    public var title: String
    public var artist: String
    public var album: String
    public var albumID: MediaID?
    public var artistID: MediaID?
    public var duration: Double?
    public var discNumber: Int?
    public var trackNumber: Int?
    public var year: Int?
    public var genres: [String]
    public var artworkPath: String?
    public var parts: [MediaPart]
    public var rating: Rating?
    public init(id: MediaID, title: String, artist: String, album: String, albumID: MediaID? = nil, artistID: MediaID? = nil, duration: Double? = nil, discNumber: Int? = nil, trackNumber: Int? = nil, year: Int? = nil, genres: [String] = [], artworkPath: String? = nil, parts: [MediaPart] = [], rating: Rating? = nil) {
        self.id = id; self.title = title; self.artist = artist; self.album = album
        self.albumID = albumID; self.artistID = artistID; self.duration = duration
        self.discNumber = discNumber; self.trackNumber = trackNumber; self.year = year
        self.genres = genres; self.artworkPath = artworkPath; self.parts = parts; self.rating = rating
    }
}

/// Canonical half-star score; absence means unrated.
public struct Rating: Codable, Hashable, Sendable {
    public let halfStars: Int
    public var stars: Double { Double(halfStars) / 2 }
    public init?(halfStars: Int) { guard (1...10).contains(halfStars) else { return nil }; self.halfStars = halfStars }
    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer().decode(Int.self)
        guard (1...10).contains(value) else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid rating")) }
        halfStars = value
    }
    public func encode(to encoder: any Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(halfStars) }
}

/// Per-occurrence source intent, not download availability or authorization evidence.
public enum QueueEntryPlaybackPolicy: String, Codable, Hashable, Sendable {
    case automatic, downloadedOnly
}

/// Each repeated queued song has its own persistent identity and source intent.
public struct QueueEntry: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let track: Track
    public let playbackPolicy: QueueEntryPlaybackPolicy
    public init(id: UUID = UUID(), track: Track, playbackPolicy: QueueEntryPlaybackPolicy = .automatic) {
        self.id = id; self.track = track; self.playbackPolicy = playbackPolicy
    }

    private enum CodingKeys: String, CodingKey { case id, track, playbackPolicy }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        track = try container.decode(Track.self, forKey: .track)
        // Only an absent old-version key means automatic. Present null/unknown values fail closed.
        playbackPolicy = container.contains(.playbackPolicy)
            ? try container.decode(QueueEntryPlaybackPolicy.self, forKey: .playbackPolicy) : .automatic
    }

    /// A repeat/history occurrence retains source intent while receiving a new occurrence identity.
    public func repeatedOccurrence() -> QueueEntry {
        .init(track: track, playbackPolicy: playbackPolicy)
    }
}

/// Durable queue snapshot; restoring it never implies autoplay.
public struct QueueSnapshot: Codable, Equatable, Sendable {
    public var entries: [QueueEntry]
    public var currentID: UUID?
    public var position: Double
    public init(entries: [QueueEntry] = [], currentID: UUID? = nil, position: Double = 0) {
        self.entries = entries; self.currentID = currentID; self.position = position
    }
}

/// A playlist occurrence is separate from its referenced library track.
public struct PlaylistEntry: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let track: Track
    public init(id: String, track: Track) { self.id = id; self.track = track }
}

/// Snapshot of a selected Plex playlist; membership may be incomplete until paged.
public struct MusicPlaylist: Codable, Hashable, Sendable, Identifiable {
    public let id: MediaID
    public var title: String
    public var summary: String
    public var isSmart: Bool
    public var entries: [PlaylistEntry]
    public var totalCount: Int?
    public init(id: MediaID, title: String, summary: String = "", isSmart: Bool = false, entries: [PlaylistEntry] = [], totalCount: Int? = nil) {
        self.id = id; self.title = title; self.summary = summary; self.isSmart = isSmart; self.entries = entries; self.totalCount = totalCount
    }
}

/// Public server metadata. Tokens live in a credential store, not this value.
public struct PlexServer: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public var name: String
    public var connections: [ServerConnection]
    public init(id: String, name: String, connections: [ServerConnection]) { self.id = id; self.name = name; self.connections = connections }
}

/// Discovered candidate; a URL is not itself proof of reachability.
public struct ServerConnection: Codable, Hashable, Sendable {
    public let url: URL
    public let isLocal: Bool
    public let isRelay: Bool
    public init(url: URL, isLocal: Bool = false, isRelay: Bool = false) { self.url = url; self.isLocal = isLocal; self.isRelay = isRelay }
}

/// A music section within an explicitly selected server.
public struct MusicLibrary: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public init(id: String, title: String) { self.id = id; self.title = title }
}

/// In-memory authorization scoped to a single HTTPS origin. Never persist or log it.
public struct AuthorizedRequest: Sendable {
    public let url: URL
    public let headers: [String: String]
    public init(url: URL, headers: [String: String]) { self.url = url; self.headers = headers }
}

/// Clear user-facing failure categories without server addresses or secret URLs.
public enum MusicError: Error, Equatable, Sendable, LocalizedError {
    case authenticationRequired, forbidden, serverUnavailable, invalidResponse, unsafeURL, unsupportedMedia, cancelled
    case storage(String)
    public var errorDescription: String? {
        switch self {
        case .authenticationRequired: "Connect to Plex to continue."
        case .forbidden: "Your server has not allowed this action."
        case .serverUnavailable: "Your server is unavailable. Downloaded music is still on this device."
        case .invalidResponse: "The server returned an unexpected response. Try refreshing."
        case .unsafeURL: "This connection could not be verified securely."
        case .unsupportedMedia: "This audio format is not available for playback through the current path."
        case .cancelled: "The action was cancelled."
        case .storage(let message): message
        }
    }
}
