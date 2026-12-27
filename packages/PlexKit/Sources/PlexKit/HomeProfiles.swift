import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import RevAMPedDomain

/// Safe Home-directory metadata. Restricted is a wire fact, not an inferred account type.
public struct PlexHomeMember: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let isProtected: Bool
    public let isRestricted: Bool?
    public let isAdministrator: Bool?
}

/// The verified effective profile is distinct from the account authorizing this device.
/// This value contains no token, PIN, email or persistent credential.
public struct PlexProfileSession: Sendable, Equatable {
    public let authorizationAccountID: String
    public let profileID: String
    public let displayName: String
    public let isProtected: Bool
}

struct HomeAuthorization: Sendable {
    let session: PlexProfileSession
    let token: String
    var serverTokens: [String: String] = [:]
}

/// Legacy Home endpoints are evidenced by the pinned open-source client, not a JWT-era
/// public schema. Accept only bounded, explicit rows and never infer PIN protection.
enum HomeWire {
    static func members(_ data: Data) throws -> [PlexHomeMember] {
        let rows = try objects(data, selection: false)
        guard rows.count <= 100 else { throw MusicError.invalidResponse }
        let members = try rows.map { row in
            let id = try PlexWire.pathID(try PlexWire.identifier(row.text("id")))
            guard let protected = boolean(row["protected"]) else { throw MusicError.invalidResponse }
            let title = row.text("title") ?? row.text("friendlyName") ?? row.text("username") ?? NSLocalizedString("Plex Home member", comment: "Member without a display name")
            guard !title.isEmpty, title.count <= 512 else { throw MusicError.invalidResponse }
            return PlexHomeMember(id: id, title: title, isProtected: protected,
                                  isRestricted: boolean(row["restricted"]), isAdministrator: boolean(row["admin"]))
        }
        guard Set(members.map(\.id)).count == members.count else { throw MusicError.invalidResponse }
        return members
    }

    static func selectedToken(_ data: Data, expectedID: String) throws -> String {
        let rows = try objects(data, selection: true)
        guard rows.count == 1, let row = rows.first,
              let token = row.text("authenticationToken"), !token.isEmpty, token.count <= 32_768,
              token.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            throw MusicError.invalidResponse
        }
        if let id = row.text("id"), id != expectedID { throw MusicError.invalidResponse }
        return token
    }

    private static func boolean(_ value: JSONValue?) -> Bool? {
        switch value {
        case .bool(let bool): bool
        case .integer(0), .string("0"), .string("false"): false
        case .integer(1), .string("1"), .string("true"): true
        default: nil
        }
    }

    private static func objects(_ data: Data, selection: Bool) throws -> [WireObject] {
        guard data.count <= 1_048_576, let text = String(data: data, encoding: .utf8) else { throw MusicError.invalidResponse }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") {
            guard text.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil,
                  text.range(of: "<!ENTITY", options: .caseInsensitive) == nil else { throw MusicError.invalidResponse }
            let reader = HomeXMLReader(selection: selection)
            let parser = XMLParser(data: data)
            parser.shouldResolveExternalEntities = false
            parser.delegate = reader
            guard parser.parse(), !reader.invalid, reader.hasRoot,
                  reader.declaredSize.map({ $0 == reader.rows.count }) ?? true else { throw MusicError.invalidResponse }
            return reader.rows
        }
        let value = try PlexWire.decode(data)
        guard let object = value.object else { throw MusicError.invalidResponse }
        if selection {
            if let user = object["user"]?.object ?? object["User"]?.object { return [user] }
            return [object]
        }
        let container = object["MediaContainer"]?.object ?? object
        if let array = container["users"]?.array ?? container["User"]?.array {
            return try array.map { guard let row = $0.object else { throw MusicError.invalidResponse }; return row }
        }
        guard container.number("size") == 0 else { throw MusicError.invalidResponse }
        return []
    }
}

private final class HomeXMLReader: NSObject, XMLParserDelegate {
    let selection: Bool
    private(set) var rows: [WireObject] = []
    private(set) var invalid = false
    private(set) var hasRoot = false
    private(set) var declaredSize: Int?
    private var depth = 0

    init(selection: Bool) { self.selection = selection }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        depth += 1
        guard depth <= 16 else { invalid = true; parser.abortParsing(); return }
        if depth == 1 {
            let expectedRoot = selection ? name == "user" || name == "User" : name == "MediaContainer"
            guard expectedRoot else { invalid = true; parser.abortParsing(); return }
            hasRoot = true
            if !selection, let size = attributes["size"] {
                guard let parsed = Int(size), (0...100).contains(parsed) else { invalid = true; parser.abortParsing(); return }
                declaredSize = parsed
            }
        }
        if (selection && depth == 1) || (!selection && depth == 2 && name == "User") {
            guard rows.count < 100 else { invalid = true; parser.abortParsing(); return }
            rows.append(attributes.mapValues(JSONValue.string))
        } else if !selection && depth == 2 {
            invalid = true; parser.abortParsing()
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) { depth -= 1 }
}
