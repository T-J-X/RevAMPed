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
    // An in-memory admission only. The cache stores songs, never the grant.
    let admission: PlexServerGrants.Observation?

    init(items: [Track], total: Int?, nextOffset: Int?, admission: PlexServerGrants.Observation? = nil) {
        self.items = items
        self.total = total
        self.nextOffset = nextOffset
        self.admission = admission
    }
}

/// Safe operational messages; no server URLs or raw transport errors escape the adapter.
public enum PlexError: Error, LocalizedError, Equatable, Sendable {
    case pinExpired, credentialStorage, rateLimited, incompatibleResponse, paginationChanged, serverAccessRejected
    case homeProfileSelectionRequired, homePINRequired, homeUnlockRejected, homeUnlockUnsupported, homeDiscoveryUnavailable
    case homeProfileVerificationFailed, homeProfileIdentityMismatch
    case downloadEligibilityUnverified
    public var errorDescription: String? {
        switch self {
        case .downloadEligibilityUnverified: "Plex download eligibility could not be verified. Use Add Music in your device library to keep files you own offline."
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
        else if let value = try? container.decode(Int64.self) {
            // JSONDecoder may round a fractional number into an integer.
            // Keep identifiers and declared byte counts exact.
            let field = decoder.codingPath.last?.stringValue
            if field == "id" || field == "size",
               let exact = try? container.decode(Decimal.self), exact != Decimal(value) {
                self = .decimal(NSDecimalNumber(decimal: exact).doubleValue)
            } else { self = .integer(value) }
        }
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
    /// Legacy responses can omit these markers. A present marker must identify
    /// the same source, even on an empty page or a nested media part.
    static func checkCatalogSource(_ node: WireObject, server: String, section: String? = nil) throws {
        if node["machineIdentifier"] != nil,
           node.text("machineIdentifier")?.utf8.elementsEqual(server.utf8) != true {
            throw PlexError.incompatibleResponse
        }
        if let section, node["librarySectionID"] != nil,
           node.text("librarySectionID")?.utf8.elementsEqual(section.utf8) != true {
            throw PlexError.incompatibleResponse
        }
    }

    /// Omission is supported for old servers. A malformed declaration is
    /// not permission for an arbitrary first range to define the original.
    static func originalByteCount(_ node: WireObject) throws -> Int64? {
        guard let raw = node["size"] else { return nil }
        guard let text = raw.string, let count = Int64(text), count > 0, String(count) == text else {
            throw PlexError.incompatibleResponse
        }
        return count
    }

    /// A missing Media.id is supported on legacy rows. A supplied ID
    /// names a particular version and must survive refresh unchanged.
    static func mediaVersionID(_ version: WireObject) throws -> String? {
        guard let value = version["id"] else { return nil }
        guard let id = value.string, (1...19).contains(id.utf8.count),
              id.utf8.first != 48, id.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw PlexError.incompatibleResponse
        }
        return id
    }

    /// Apply LibraryStore's metadata rules while we can still reject just one
    /// edition. Preserve the exact spelling for the later authorization check.
    private static func catalogPartPath(_ value: String?) throws -> String {
        let path = try identifier(value)
        guard path.hasPrefix("/"), !path.hasPrefix("//"),
              !path.contains("?"), !path.contains("#"), !path.contains("\\"),
              !path.lowercased().contains("%3f"), !path.contains("%23"),
              !(path.removingPercentEncoding ?? path).split(separator: "/").contains("..") else {
            throw MusicError.unsafeURL
        }
        return path
    }

    static func track(_ item: WireObject, account: String, server: String, library: String) throws -> Track {
        guard item.text("type").map({ $0 == "track" }) ?? true else { throw PlexError.incompatibleResponse }
        let key = try identifier(item.text("ratingKey"))
        let section = item.text("librarySectionID") ?? library
        try checkCatalogSource(item, server: server, section: section)
        let id = MediaID(account: account, server: server, library: section, key: key)
        func relatedID(_ key: String) -> MediaID? {
            item.text(key).map { MediaID(account: account, server: server, library: section, key: $0) }
        }
        // An unselectable primary stays metadata-only. Compacting a sparse
        // array first would turn a different edition into the queue default.
        let versions = item["Media"]?.array ?? []
        let primary = versions.first?.object?["Part"]?.array
        let media = primary?.count == 1 && primary?.first?.object != nil ? versions : []
        let parts: [MediaPart] = try media.enumerated().flatMap { index, row -> [MediaPart] in
            guard let version = row.object else { return [] }
            do {
                try checkCatalogSource(version, server: server, section: section)
                let versionID = try mediaVersionID(version)
                // Keep each edition intact. Dropping a malformed part would
                // make a fragment of that edition look like a complete choice.
                return try version.requiredObjects("Part").map { part in
                    try checkCatalogSource(part, server: server, section: section)
                    let size = try originalByteCount(part)
                    let stream = part.objects("Stream").first { $0.number("streamType") == 2 }
                    let quality = AudioQuality(codec: stream?.text("codec") ?? version.text("audioCodec"),
                        container: part.text("container") ?? version.text("container"),
                        sampleRate: stream?["samplingRate"]?.double.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
                        bitDepth: stream?.number("bitDepth"), channels: stream?.number("channels") ?? version.number("audioChannels"),
                        bitrateKbps: stream?.number("bitrate") ?? version.number("bitrate"))
                    return MediaPart(id: try identifier(part.text("id")), path: try catalogPartPath(part.text("key")),
                                     size: size, quality: quality, mediaVersionID: versionID)
                }
            } catch {
                // A malformed alternative must neither replace the first
                // selection nor prevent a valid album from being listed.
                guard index > 0 else { throw error }
                return []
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
                     parts: parts, rating: rating, advisory: ContentAdvisory(declaredText: item.text("contentRating")))
    }

    static func pagination(container: WireObject, headers: [String: String], requestedStart: Int, count: Int,
                           requestedCount: Int? = nil, trackListing: Bool = false) throws -> (total: Int?, next: Int?) {
        func marker(_ field: String, header: String) throws -> Int? {
            let raw = container[field]
            let reported = raw?.int
            let text = headers[header]
            let fromHeader = text.flatMap(Int.init)
            guard raw == nil || reported != nil, text == nil || fromHeader != nil,
                  reported == nil || fromHeader == nil || reported == fromHeader else {
                throw PlexError.paginationChanged
            }
            return reported ?? fromHeader
        }
        let offset = try marker("offset", header: "x-plex-container-start")
        let total = try marker("totalSize", header: "x-plex-container-total-size")
        let end = requestedStart.addingReportingOverflow(count)
        guard requestedStart >= 0, count >= 0, !end.overflow,
              requestedCount.map({ $0 > 0 && count <= $0 }) ?? true,
              offset.map({ $0 == requestedStart }) ?? (requestedStart == 0 || (trackListing && count == 0 && total == nil)),
              total.map({ $0 >= end.partialValue }) ?? true else { throw PlexError.paginationChanged }
        if container["size"] != nil, container.number("size") != count { throw MusicError.invalidResponse }
        if let total {
            guard count > 0 || requestedStart >= total else { throw PlexError.paginationChanged }
            return (total, end.partialValue < total ? end.partialValue : nil)
        }
        // A server may cap track responses below the requested size. Without
        // a total, require a follow-up even after a short first page. Only
        // an empty terminal reply may omit the offset on that follow-up.
        let mayContinue = trackListing || offset != nil || requestedCount == count
        return (nil, mayContinue && count > 0 ? end.partialValue : nil)
    }
}
