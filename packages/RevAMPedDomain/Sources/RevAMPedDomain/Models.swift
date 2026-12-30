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

public extension MediaID {
    /// Provider identifiers are opaque. Equivalent Unicode spellings may name different resources.
    func hasSameSource(as other: MediaID) -> Bool {
        hasSameScope(as: other) && key.utf8.elementsEqual(other.key.utf8)
    }

    /// The exact account, server and library, without comparing the item key.
    func hasSameScope(as other: MediaID) -> Bool {
        account.utf8.elementsEqual(other.account.utf8) && server.utf8.elementsEqual(other.server.utf8) &&
            library.utf8.elementsEqual(other.library.utf8)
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
    /// Optional catalogue Media.id. Older queues omit this field. It can
    /// distinguish editions but cannot prove file contents or download rights.
    public let mediaVersionID: String?
    public init(id: String, path: String, size: Int64? = nil, quality: AudioQuality = .init(),
                mediaVersionID: String? = nil) {
        self.id = id; self.path = path; self.size = size; self.quality = quality
        self.mediaVersionID = mediaVersionID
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
    public var advisory: ContentAdvisory?
    public init(id: MediaID, title: String, artist: String, album: String, albumID: MediaID? = nil, artistID: MediaID? = nil, duration: Double? = nil, discNumber: Int? = nil, trackNumber: Int? = nil, year: Int? = nil, genres: [String] = [], artworkPath: String? = nil, parts: [MediaPart] = [], rating: Rating? = nil, advisory: ContentAdvisory? = nil) {
        self.id = id; self.title = title; self.artist = artist; self.album = album
        self.albumID = albumID; self.artistID = artistID; self.duration = duration
        self.discNumber = discNumber; self.trackNumber = trackNumber; self.year = year
        self.genres = genres; self.artworkPath = artworkPath; self.parts = parts; self.rating = rating; self.advisory = advisory
    }
}

public extension Track {
    /// Recheck a displayed or saved choice, including every alternative part.
    /// This does not grant permission to transfer or open the recording.
    func matchesDisplayedTrack(_ other: Track) -> Bool {
        guard self == other, id.hasSameSource(as: other.id) else { return false }
        for (lhs, rhs) in zip(parts, other.parts) {
            guard lhs.id.utf8.elementsEqual(rhs.id.utf8), lhs.path.utf8.elementsEqual(rhs.path.utf8) else { return false }
            if let x = lhs.mediaVersionID, let y = rhs.mediaVersionID, !x.utf8.elementsEqual(y.utf8) { return false }
        }
        return true
    }

    /// Bind a read-only matching copy to the measured length of a verified
    /// original. The server's stored metadata and optional declaration stay
    /// untouched. Never repair a conflicting or incomplete part here.
    func retainedEdition(bytes: Int64) -> Track? {
        guard let part = parts.first, matchesRetainedOriginal(self, bytes: bytes) else { return nil }
        guard part.size == nil else { return self }
        var edition = self
        edition.parts[0] = MediaPart(id: part.id, path: part.path, size: bytes, quality: part.quality,
                                     mediaVersionID: part.mediaVersionID)
        return edition
    }

    /// Compare a requested occurrence with the selected, already retained
    /// recording. Ratings and display metadata may change without replacing
    /// a part. A partial catalogue row can rely on a unique stored part, but
    /// a known change of edition, part, path or byte count never matches by ID alone.
    /// A legacy copy without a version remains usable with the same part and
    /// verified bytes. Do not infer or copy a missing version from the other row.
    /// Callers must still verify the file and acquire its playback lease.
    func matchesRetainedOriginal(_ retained: Track, bytes: Int64? = nil) -> Bool {
        guard id.hasSameSource(as: retained.id), let local = retained.parts.first,
              !local.id.isEmpty, !local.path.isEmpty else { return false }
        if let bytes, bytes <= 0 { return false }
        if let size = local.size, size <= 0 || bytes.map({ $0 != size }) == true { return false }
        guard let requested = parts.first else { return true }
        guard requested.id.utf8.elementsEqual(local.id.utf8),
              requested.path.utf8.elementsEqual(local.path.utf8) else { return false }
        if let known = requested.mediaVersionID, let stored = local.mediaVersionID,
           !known.utf8.elementsEqual(stored.utf8) { return false }
        if let size = requested.size {
            guard size > 0, (bytes ?? local.size).map({ $0 == size }) ?? true else { return false }
        }
        return true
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
    /// Present only for an explicit, typed personal session. Never inferred from a MediaID.
    public let listeningReference: ListeningRecordingReference?

    public init(id: UUID = UUID(), track: Track, playbackPolicy: QueueEntryPlaybackPolicy = .automatic) {
        self.id = id; self.track = track; self.playbackPolicy = playbackPolicy
        listeningReference = nil
    }

    public init(occurrence: ListeningOccurrence, track: Track) throws {
        guard occurrence.reference.representsRetainedEdition(of: track) else { throw ListeningCollectionError.invalid }
        id = occurrence.id
        listeningReference = occurrence.reference
        self.track = track
        playbackPolicy = .downloadedOnly
    }

    private init(repeating entry: QueueEntry) {
        id = UUID()
        track = entry.track
        playbackPolicy = entry.playbackPolicy
        listeningReference = entry.listeningReference
    }

    public var listeningOccurrence: ListeningOccurrence? {
        listeningReference.map { .init(id: id, reference: $0) }
    }

    private enum CodingKeys: String, CodingKey { case id, track, playbackPolicy, listeningReference }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        track = try container.decode(Track.self, forKey: .track)
        // Only an absent old-version key means automatic. Present null/unknown values fail closed.
        playbackPolicy = container.contains(.playbackPolicy)
            ? try container.decode(QueueEntryPlaybackPolicy.self, forKey: .playbackPolicy) : .automatic
        if container.contains(.listeningReference) {
            let ref = try container.decode(ListeningRecordingReference.self, forKey: .listeningReference)
            guard playbackPolicy == .downloadedOnly, ref.representsRetainedEdition(of: track) else {
                throw ListeningCollectionError.invalid
            }
            listeningReference = ref
        } else { listeningReference = nil }
    }

    /// A repeat/history occurrence retains source intent while receiving a new occurrence identity.
    public func repeatedOccurrence() -> QueueEntry {
        .init(repeating: self)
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

public extension MusicPlaylist {
    /// A changed note does not revoke a choice. A renamed or replaced list does.
    /// Embedded rows may be incomplete until the client finishes paging.
    func hasSameListing(as other: MusicPlaylist) -> Bool {
        id.hasSameSource(as: other.id) && title == other.title && isSmart == other.isSmart &&
            totalCount == other.totalCount && Self.sameRows(entries, other.entries)
    }

    /// A Plex playlist can cross music sections, but not listeners or servers.
    /// A missing total is distinct from a confirmed empty list.
    func acceptsEntries(_ rows: [PlaylistEntry]) -> Bool {
        guard !id.account.isEmpty, !id.server.isEmpty, !id.library.isEmpty, !id.key.isEmpty,
              totalCount == nil || totalCount == rows.count else { return false }
        var seen = Set<String>(minimumCapacity: rows.count)
        for row in rows {
            let track = row.track.id
            guard !row.id.isEmpty, seen.insert(row.id).inserted,
                  track.account.utf8.elementsEqual(id.account.utf8),
                  track.server.utf8.elementsEqual(id.server.utf8),
                  !track.library.isEmpty, !track.key.isEmpty else { return false }
        }
        return true
    }

    /// Compare exactly the occurrences the listener chose. Successful comparison
    /// is independent of permission to transfer a file or use an existing copy.
    func matchesDisplayedEntries(_ displayed: [PlaylistEntry], fetched: [PlaylistEntry]) -> Bool {
        acceptsEntries(fetched) && Self.sameRows(displayed, fetched)
    }

    private static func sameRows(_ lhs: [PlaylistEntry], _ rhs: [PlaylistEntry]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { left, right in
            left.id.utf8.elementsEqual(right.id.utf8) && left.track.matchesDisplayedTrack(right.track)
        }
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
public struct AuthorizedRequest: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let url: URL
    public let headers: [String: String]
    /// Prevent accidental interchange of playback and download requests. This
    /// type alone is never evidence of server permission or ownership.
    public enum Purpose: Sendable, Equatable { case read, originalDownload, syntheticOriginal }
    public let purpose: Purpose
    /// Known byte count for the selected direct-play representation. This
    /// in-memory check grants no rights and is never sent as a request header.
    public let expectedOriginalBytes: Int64?
    private let current: @Sendable () -> Bool
    private let reject: @Sendable () -> Bool

    public init(url: URL, headers: [String: String]) {
        self.init(url: url, headers: headers, isCurrent: { true }, reject: { true })
    }

    /// Nonsecret lifetime callbacks travel with the request, including copies
    /// handed to independent artwork and audio loaders.
    public init(url: URL, headers: [String: String], purpose: Purpose = .read,
                expectedOriginalBytes: Int64? = nil,
                isCurrent: @escaping @Sendable () -> Bool,
                reject: @escaping @Sendable () -> Bool) {
        self.url = url
        self.headers = headers
        self.purpose = purpose
        self.expectedOriginalBytes = expectedOriginalBytes
        self.current = isCurrent
        self.reject = reject
    }

    public var isCurrent: Bool { current() }

    /// Observe a verified same-origin status before cancellation or body
    /// handling. False means the response belongs to an obsolete grant.
    /// A forbidden item does not imply an expired server credential.
    @discardableResult public func observeResponse(status: Int) -> Bool {
        status == 401 || status == 498 ? reject() : current()
    }

    public var description: String { "AuthorizedRequest(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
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
