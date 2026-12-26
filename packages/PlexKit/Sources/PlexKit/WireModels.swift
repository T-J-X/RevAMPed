import Foundation
import RevAMPedDomain

/// A cancellable, time-limited hosted Plex sign-in attempt. Does not contain an account token.
public struct PINAuthorization: Sendable, Equatable {
    public let id: Int
    public let code: String
    public let browserURL: URL
    public let expiresAt: Date
}

/// One authoritative page. A next offset means additional results remain to fetch.
public struct TrackPage: Sendable {
    public let items: [Track]
    public let total: Int?
    public let nextOffset: Int?
}

/// Safe operational messages; no server URLs or raw transport errors escape the adapter.
public enum PlexError: Error, LocalizedError, Equatable, Sendable {
    case pinExpired, credentialStorage, rateLimited, incompatibleResponse, paginationChanged, serverAccessRejected
    case homeProfileSelectionRequired, homePINRequired, homeUnlockRejected, homeUnlockUnsupported, homeDiscoveryUnavailable
    case homeProfileVerificationFailed, homeProfileIdentityMismatch
    public var errorDescription: String? {
        switch self {
        case .pinExpired: "This sign-in attempt expired. Start a new Plex sign-in."
        case .credentialStorage: "Your Plex credentials could not be saved securely. Try again after unlocking this device."
        case .rateLimited: "Plex is receiving too many requests. Wait a moment before trying again."
        case .incompatibleResponse: "This server returned data this version of RevAMPed cannot safely use."
        case .paginationChanged: "The collection changed while it was loading. Refresh to try again."
        case .serverAccessRejected: "This Plex server rejected access. Your account is still saved. Check your server access or choose another server, then retry."
        case .homeProfileSelectionRequired: "Choose and unlock your Plex Home profile to continue."
        case .homePINRequired: "Enter this profile's four-digit Plex Home PIN."
        case .homeUnlockRejected: "Plex did not accept this profile switch. Your account is still saved."
        case .homeUnlockUnsupported: "Plex Home unlocking is not supported by this connection. Your account is still saved."
        case .homeDiscoveryUnavailable: "Plex Home profiles could not be loaded. Your account is still saved. Try again."
        case .homeProfileVerificationFailed: "RevAMPed could not verify the selected Plex profile after switching. Your account is still saved and the profile remains locked."
        case .homeProfileIdentityMismatch: "Plex returned a different profile after switching. Your account is still saved and the selected profile remains locked."
        }
    }
}

/// Flexible wire scalars preserve IDs that Plex serializes as either strings or integers.
enum JSONValue: Codable, Sendable, Equatable {
    case string(String), integer(Int64), decimal(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null
    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Int64.self) { self = .integer(value) }
        else if let value = try? container.decode(Double.self) { self = .decimal(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([String: JSONValue].self) { self = .object(value) }
        else { self = .array(try container.decode([JSONValue].self)) }
    }
    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .decimal(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
    var string: String? {
        switch self { case .string(let value): value; case .integer(let value): String(value); default: nil }
    }
    var double: Double? {
        switch self { case .integer(let value): Double(value); case .decimal(let value): value; case .string(let value): Double(value); default: nil }
    }
    var int: Int? {
        guard let number = double, number.isFinite, number >= Double(Int.min), number < Double(Int.max), number.rounded() == number else { return nil }
        return Int(number)
    }
    var bool: Bool? {
        switch self { case .bool(let value): value; case .integer(let value): value != 0; case .string(let value): value == "1" || value == "true"; default: nil }
    }
    var object: [String: JSONValue]? { if case .object(let value) = self { value } else { nil } }
    var array: [JSONValue]? { if case .array(let value) = self { value } else { nil } }
}

typealias WireObject = [String: JSONValue]

extension Dictionary where Key == String, Value == JSONValue {
    func text(_ key: String) -> String? { self[key]?.string }
    func number(_ key: String) -> Int? { self[key]?.int }
    func requiredObjects(_ key: String) throws -> [WireObject] {
        guard let value = self[key] else {
            guard number("size") == 0 else { throw MusicError.invalidResponse }
            return []
        }
        guard let array = value.array else { throw MusicError.invalidResponse }
        return try array.map { guard let object = $0.object else { throw MusicError.invalidResponse }; return object }
    }
    func objects(_ key: String) -> [WireObject] { self[key]?.array?.compactMap(\.object) ?? [] }
}

enum PlexWire {
    static func decode(_ data: Data) throws -> JSONValue {
        do { return try JSONDecoder().decode(JSONValue.self, from: data) }
        catch { throw MusicError.invalidResponse }
    }
    static func container(_ root: JSONValue) throws -> WireObject {
        guard let value = root.object?["MediaContainer"]?.object else { throw MusicError.invalidResponse }
        return value
    }
    static func identifier(_ value: String?) throws -> String {
        guard let value, !value.isEmpty, value.count <= 512,
              !value.contains(where: { $0.isNewline || $0.isASCII && $0.asciiValue.map({ $0 < 32 }) == true }) else { throw MusicError.invalidResponse }
        return value
    }
    static func pathID(_ value: String) throws -> String {
        guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }) else { throw MusicError.invalidResponse }
        return value
    }
    static func track(_ item: WireObject, account: String, server: String, library: String) throws -> Track {
        guard item.text("type").map({ $0 == "track" }) ?? true else { throw PlexError.incompatibleResponse }
        let key = try identifier(item.text("ratingKey"))
        let section = item.text("librarySectionID") ?? library
        let id = MediaID(account: account, server: server, library: section, key: key)
        func relatedID(_ key: String) -> MediaID? {
            item.text(key).map { MediaID(account: account, server: server, library: section, key: $0) }
        }
        let media = item.objects("Media")
        let parts: [MediaPart] = try media.flatMap { version in
            try version.objects("Part").map { part in
                let stream = part.objects("Stream").first { $0.number("streamType") == 2 }
                let quality = AudioQuality(codec: stream?.text("codec") ?? version.text("audioCodec"),
                    container: part.text("container") ?? version.text("container"),
                    sampleRate: stream?["samplingRate"]?.double,
                    bitDepth: stream?.number("bitDepth"), channels: stream?.number("channels") ?? version.number("audioChannels"),
                    bitrateKbps: stream?.number("bitrate") ?? version.number("bitrate"))
                return MediaPart(id: try identifier(part.text("id")), path: try identifier(part.text("key")),
                                 size: part.number("size").flatMap { $0 >= 0 ? Int64($0) : nil }, quality: quality)
            }
        }
        let rating = item["userRating"]?.double.flatMap { raw -> Rating? in
            guard raw.rounded() == raw, raw >= 1, raw <= 10 else { return nil }
            return Rating(halfStars: Int(raw))
        }
        return Track(id: id, title: item.text("title") ?? "Untitled track",
                     artist: item.text("originalTitle") ?? item.text("grandparentTitle") ?? "Unknown artist",
                     album: item.text("parentTitle") ?? "Unknown album", albumID: relatedID("parentRatingKey"),
                     artistID: relatedID("grandparentRatingKey"),
                     duration: item["duration"]?.double.flatMap { $0 >= 0 && $0.isFinite ? $0 / 1_000 : nil },
                     discNumber: item.number("parentIndex"), trackNumber: item.number("index"), year: item.number("year"),
                     genres: item.objects("Genre").compactMap { $0.text("tag") },
                     artworkPath: item.text("thumb") ?? item.text("parentThumb") ?? item.text("grandparentThumb"),
                     parts: parts, rating: rating)
    }

    static func pagination(container: WireObject, headers: [String: String], requestedStart: Int, count: Int) throws -> (total: Int?, next: Int?) {
        let offset = container.number("offset") ?? headers["x-plex-container-start"].flatMap(Int.init)
        let total = container.number("totalSize") ?? headers["x-plex-container-total-size"].flatMap(Int.init)
        guard requestedStart >= 0, count >= 0, offset.map({ $0 == requestedStart }) ?? (requestedStart == 0),
              total.map({ $0 >= requestedStart + count }) ?? true else { throw PlexError.paginationChanged }
        if let declaredCount = container.number("size"), declaredCount != count { throw MusicError.invalidResponse }
        if let total {
            guard count > 0 || requestedStart >= total else { throw PlexError.paginationChanged }
            return (total, requestedStart + count < total ? requestedStart + count : nil)
        }
        // No pagination marker means the server returned an unpaginated collection.
        return (nil, offset != nil && count > 0 ? requestedStart + count : nil)
    }
}
