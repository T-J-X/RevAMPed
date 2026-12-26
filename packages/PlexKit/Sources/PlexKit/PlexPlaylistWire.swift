import Foundation
import RevAMPedDomain

/// Playlist-only normalization. Generic library decoding and origin policy remain unchanged.
enum PlexPlaylistWire {
    struct Command: Sendable {
        let method: String
        let path: String
        let query: [URLQueryItem]
    }

    enum Dispatch: Sendable {
        case notSent(PlaylistMutationIssue), response(HTTPResult), possiblyApplied
    }

    struct Metadata: Equatable, Sendable {
        let key: String
        let title: String
        let smart: Bool
        let readOnly: Bool?
        let specialType: String?
        let count: Int
        let updatedAt: Int?

        // Eligibility is not a guarantee of remote permission; declared prohibitions are respected.
        var canEdit: Bool { !smart && readOnly != true && specialType == nil }
    }

    struct Page: Sendable {
        let entries: [PlaylistEntry]
        let total: Int
        let next: Int?
    }
    private struct Markers {
        let offset: Int?
        let total: Int?
        let size: Int?
    }

    static func command(_ request: PlaylistMutationRequest) throws -> Command {
        try request.scope.validate()
        switch request.command {
        case .create(let title):
            guard case .draft = request.scope.target, PlaylistMutationScope.safeID(title) else {
                throw PlaylistMutationError.invalidIntent
            }
            return .init(method: "POST", path: "/playlists", query: [
                .init(name: "type", value: "audio"), .init(name: "smart", value: "0"),
                .init(name: "title", value: title)
            ])
        default: break
        }
        guard case .playlist(let rawKey) = request.scope.target else { throw PlaylistMutationError.invalidScope }
        let key = try PlexWire.pathID(rawKey)
        let path = "/playlists/\(key)"
        switch request.command {
        case .append(_, let track):
            guard track.id.account == request.scope.account, track.id.server == request.scope.server,
                  PlaylistMutationScope.safeID(track.id.library),
                  !request.scope.server.isEmpty,
                  request.scope.server.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                      || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else {
                throw PlaylistMutationError.invalidScope
            }
            let recording = try PlexWire.pathID(PlexWire.identifier(track.id.key))
            let uri = "server://\(request.scope.server)/com.plexapp.plugins.library/library/metadata/\(recording)"
            return .init(method: "PUT", path: path + "/items", query: [.init(name: "uri", value: uri)])
        case .remove(let occurrence):
            return .init(method: "DELETE", path: path + "/items/" + (try PlexWire.pathID(PlexWire.identifier(occurrence))), query: [])
        case .move(let occurrence, let after):
            let occurrence = try PlexWire.pathID(PlexWire.identifier(occurrence))
            let anchor = try after.map { try PlexWire.pathID(PlexWire.identifier($0)) }
            guard anchor != occurrence else { throw PlaylistMutationError.invalidIntent }
            return .init(method: "PUT", path: path + "/items/" + occurrence + "/move",
                         query: anchor.map { [.init(name: "after", value: $0)] } ?? [])
        case .rename(let title):
            guard PlaylistMutationScope.safeID(title) else { throw PlaylistMutationError.invalidIntent }
            return .init(method: "PUT", path: path, query: [
                .init(name: "title.value", value: title), .init(name: "title.locked", value: "1")
            ])
        case .delete: return .init(method: "DELETE", path: path, query: [])
        case .create: throw PlaylistMutationError.invalidIntent
        }
    }

    static func metadata(_ data: Data, expectedKey: String? = nil) throws -> Metadata {
        let container = try PlexWire.container(PlexWire.decode(data))
        let rows = try container.requiredObjects("Metadata")
        guard rows.count == 1, let row = rows.first,
              row.text("playlistType") == "audio",
              row.text("type").map({ $0 == "playlist" }) ?? true,
              let title = row.text("title"), PlaylistMutationScope.safeID(title),
              let smartValue = row["smart"], let countValue = row["leafCount"] else {
            throw MusicError.invalidResponse
        }
        let key = try PlexWire.pathID(PlexWire.identifier(row.text("ratingKey")))
        guard expectedKey.map({ $0 == key }) ?? true else { throw MusicError.invalidResponse }
        let count = try nonnegativeInteger(countValue)
        guard count <= 10_000 else { throw PlexError.incompatibleResponse }
        let specialType: String?
        if let special = row["specialPlaylistType"], special != .null {
            guard case .string(let value) = special else { throw MusicError.invalidResponse }
            specialType = value.isEmpty ? nil : try PlexWire.identifier(value)
        } else { specialType = nil }
        return Metadata(key: key, title: title, smart: try boolean(smartValue),
                        readOnly: try row["readOnly"].flatMap { $0 == .null ? nil : try boolean($0) },
                        specialType: specialType, count: count,
                        updatedAt: try row["updatedAt"].flatMap { $0 == .null ? nil : try nonnegativeInteger($0) })
    }

    static func page(_ result: HTTPResult, scope: PlaylistMutationScope, start: Int,
                     expectedCount: Int) throws -> Page {
        let container = try PlexWire.container(PlexWire.decode(result.data))
        let markers = try validatedMarkers(container: container, headers: result.headers)
        let rows = try container.requiredObjects("Metadata")
        guard start >= 0, start <= 10_000,
              markers.offset.map({ $0 == start }) ?? (start == 0),
              markers.size.map({ $0 == rows.count }) ?? true else { throw PlexError.paginationChanged }
        // An unpaginated full body is accepted only at the beginning and with matching metadata.
        let total: Int
        let next: Int?
        if let declared = markers.total {
            guard declared <= 10_000, declared >= start + rows.count,
                  !rows.isEmpty || start >= declared else { throw PlexError.paginationChanged }
            total = declared
            next = start + rows.count < declared ? start + rows.count : nil
        }
        else {
            guard start == 0, (markers.offset == nil || rows.isEmpty), rows.count == expectedCount else {
                throw PlexError.paginationChanged
            }
            total = rows.count; next = nil
        }
        guard total == expectedCount, total <= 10_000 else { throw PlexError.paginationChanged }
        let entries = try rows.map { row -> PlaylistEntry in
            guard row.text("type") == "track" else { throw PlexError.incompatibleResponse }
            let section = try PlexWire.identifier(row.text("librarySectionID"))
            let occurrence = try PlexWire.pathID(PlexWire.identifier(row.text("playlistItemID")))
            let track = try PlexWire.track(row, account: scope.account, server: scope.server, library: section)
            return PlaylistEntry(id: occurrence, track: track)
        }
        return Page(entries: entries, total: total, next: next)
    }

    // Only truly absent markers can enter the unpaginated compatibility path.
    // The generic library parser deliberately remains untouched.
    private static func validatedMarkers(container: WireObject, headers: [String: String]) throws -> Markers {
        var body: [String: Int] = [:]
        for field in ["offset", "totalSize", "size"] {
            if let value = container[field] { body[field] = try nonnegativeInteger(value) }
        }
        let fields: Set<String> = ["x-plex-container-start", "x-plex-container-total-size", "x-plex-container-size"]
        var canonical: [String: Int] = [:]
        for (name, value) in headers where fields.contains(name.lowercased()) {
            let name = name.lowercased()
            let parsed = try nonnegativeInteger(.string(value))
            guard parsed <= 10_000 else { throw PlexError.incompatibleResponse }
            guard canonical[name].map({ $0 == parsed }) ?? true else { throw PlexError.paginationChanged }
            canonical[name] = parsed
        }
        if let offset = body["offset"], let header = canonical["x-plex-container-start"], offset != header {
            throw PlexError.paginationChanged
        }
        if let total = body["totalSize"], let header = canonical["x-plex-container-total-size"], total != header {
            throw PlexError.paginationChanged
        }
        return Markers(offset: body["offset"] ?? canonical["x-plex-container-start"],
                       total: body["totalSize"] ?? canonical["x-plex-container-total-size"], size: body["size"])
    }

    private static func boolean(_ value: JSONValue) throws -> Bool {
        switch value {
        case .bool(let flag): return flag
        case .integer(0), .string("0"), .string("false"): return false
        case .integer(1), .string("1"), .string("true"): return true
        default: throw MusicError.invalidResponse
        }
    }

    private static func nonnegativeInteger(_ value: JSONValue) throws -> Int {
        switch value {
        case .integer(let raw):
            guard let result = Int(exactly: raw), result >= 0 else { throw MusicError.invalidResponse }
            return result
        case .string(let raw):
            guard !raw.isEmpty, raw.utf8.allSatisfy({ (48...57).contains($0) }), let result = Int(raw) else {
                throw MusicError.invalidResponse
            }
            return result
        default: throw MusicError.invalidResponse
        }
    }
}
