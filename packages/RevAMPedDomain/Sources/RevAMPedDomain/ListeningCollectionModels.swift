import Foundation

/// Durable personal lists contain only typed source references and occurrence IDs.
/// A scope describes the caller's *current* verified session. It never confers access.
public enum ListeningCollectionOwner: Hashable, Codable, Sendable {
    case device(DeviceLibraryID)
    case plex(PlexListeningPrincipal)

    public init(from decoder: any Decoder) throws {
        let c = try ListeningIdentityWire.fields(decoder, required: ["kind"], optional: ["library", "principal"])
        guard c.allKeys.count == 3 else { throw ListeningCollectionError.invalid }
        switch try c.decode(String.self, forKey: .init("kind")) {
        case "device": self = .device(.init(rawValue: try c.decode(UUID.self, forKey: .init("library"))))
        case "plex": self = .plex(try c.decode(PlexListeningPrincipal.self, forKey: .init("principal")))
        default: throw ListeningCollectionError.invalid
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = try ListeningIdentityWire.container(encoder)
        switch self {
        case .device(let id):
            try c.encode("device", forKey: .init("kind"))
            try c.encode(id.rawValue, forKey: .init("library"))
        case .plex(let person):
            try c.encode("plex", forKey: .init("kind"))
            try c.encode(person, forKey: .init("principal"))
        }
    }
}

public struct ListeningCollectionID: Hashable, Codable, Sendable {
    public let owner: ListeningCollectionOwner
    public let rawValue: UUID

    public init(owner: ListeningCollectionOwner, rawValue: UUID = UUID()) {
        self.owner = owner
        self.rawValue = rawValue
    }

    public init(from decoder: any Decoder) throws {
        let c = try ListeningIdentityWire.fields(decoder, keys: ["owner", "id"])
        self.init(owner: try c.decode(ListeningCollectionOwner.self, forKey: .init("owner")),
                  rawValue: try c.decode(UUID.self, forKey: .init("id")))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = try ListeningIdentityWire.container(encoder)
        try c.encode(owner, forKey: .init("owner"))
        try c.encode(rawValue, forKey: .init("id"))
    }
}

public struct ListeningAccess: Hashable, Sendable {
    public let device: DeviceLibraryID?
    public let principal: PlexListeningPrincipal?
    public let selected: PlexLibraryScope?

    public init(device: DeviceLibraryID) {
        self.device = device
        principal = nil
        selected = nil
    }

    public init(verified person: PlexListeningPrincipal, selected: PlexLibraryScope,
                including device: DeviceLibraryID? = nil) throws {
        guard person.personID.utf8.elementsEqual(selected.account.utf8) else {
            throw ListeningCollectionError.unavailable
        }
        try ListeningIdentityWire.identifier(selected.server)
        try ListeningIdentityWire.identifier(selected.library)
        self.device = device
        principal = person
        self.selected = selected
    }

    public func includes(_ owner: ListeningCollectionOwner) -> Bool {
        switch owner {
        case .device(let id): device == id
        case .plex(let person): principal == person
        }
    }

    public func includes(_ id: ListeningRecordingID) -> Bool {
        switch id {
        case .device(let local): device == local.libraryID
        case .plex(let item):
            principal == item.principal && selected?.server == item.serverMachineID &&
                selected?.library == item.libraryID
        }
    }
}

public enum ListeningCollectionError: Error, Equatable, LocalizedError, Sendable {
    case invalid, unavailable, stale, incomplete, upgradeRequired

    public var errorDescription: String? {
        switch self {
        case .invalid: "This playlist change could not be applied."
        case .unavailable: "This library is unavailable. Check the selected library and profile."
        case .stale: "The playlist changed. Review it again before making this change."
        case .incomplete: "Some recordings are unavailable. Your queue is unchanged."
        case .upgradeRequired: "Saving this playlist requires a library update that older builds cannot open."
        }
    }
}

public struct ListeningOccurrence: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let reference: ListeningRecordingReference

    public init(id: UUID = UUID(), reference: ListeningRecordingReference) {
        self.id = id
        self.reference = reference
    }

    public init(from decoder: any Decoder) throws {
        let c = try ListeningIdentityWire.fields(decoder, keys: ["id", "reference"])
        self.init(id: try c.decode(UUID.self, forKey: .init("id")),
                  reference: try c.decode(ListeningRecordingReference.self, forKey: .init("reference")))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = try ListeningIdentityWire.container(encoder)
        try c.encode(id, forKey: .init("id"))
        try c.encode(reference, forKey: .init("reference"))
    }

    /// A list may mix one authorized Plex library and one device registry.
    /// Never derive either identity from a synthetic compatibility MediaID.
    public static func validate(_ rows: [Self], owner: ListeningCollectionOwner) throws {
        guard rows.count <= maximumCount else { throw ListeningCollectionError.invalid }
        var ids = Set<UUID>()
        var registry: DeviceLibraryID?
        var principal: PlexListeningPrincipal?
        var scope: PlexLibraryScope?
        switch owner {
        case .device(let id): registry = id
        case .plex(let person): principal = person
        }
        for row in rows {
            guard ids.insert(row.id).inserted else { throw ListeningCollectionError.invalid }
            switch row.reference.recordingID {
            case .device(let id):
                if let registry, registry != id.libraryID { throw ListeningCollectionError.invalid }
                registry = id.libraryID
            case .plex(let id):
                let selected = PlexLibraryScope(account: id.principal.personID, server: id.serverMachineID,
                                                library: id.libraryID)
                if let principal, principal != id.principal { throw ListeningCollectionError.invalid }
                if let scope, scope != selected { throw ListeningCollectionError.invalid }
                principal = id.principal
                scope = selected
            }
        }
    }

    public static let maximumCount = 10_000
}

public enum ListeningAvailability: String, Sendable, Hashable {
    case ready, missing, removed, unknownVersion, locked, unsupported, needsOriginal
}

/// Never persist track presentation in the local list. A locked row is just
/// an occurrence token and reason, without a private title, ID or artwork.
public struct ListeningRow: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let availability: ListeningAvailability
    public let reference: ListeningRecordingReference?
    public let track: Track?

    public init(_ row: ListeningOccurrence, availability: ListeningAvailability, track: Track? = nil) {
        id = row.id
        self.availability = availability == .ready && track == nil ? .missing : availability
        reference = self.availability == .locked ? nil : row.reference
        self.track = self.availability == .ready ? track : nil
    }
}

public struct ListeningCollectionSummary: Identifiable, Equatable, Sendable {
    public let id: ListeningCollectionID
    public let revision: UUID
    public let title: String
    public let count: Int
    public let canUndo: Bool

    public init(id: ListeningCollectionID, revision: UUID, title: String, count: Int, canUndo: Bool) {
        self.id = id
        self.revision = revision
        self.title = title
        self.count = count
        self.canUndo = canUndo
    }

    public static func normalizedTitle(_ value: String) throws -> String {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 512,
              name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw ListeningCollectionError.invalid
        }
        return name
    }
}

public struct ListeningCollectionSnapshot: Equatable, Sendable {
    public let summary: ListeningCollectionSummary
    public let rows: [ListeningRow]

    public init(summary: ListeningCollectionSummary, rows: [ListeningRow]) {
        self.summary = summary
        self.rows = rows
    }

    public var canPlayAll: Bool { !rows.isEmpty && rows.allSatisfy { $0.availability == .ready } }
}

public enum ListeningEdit: Sendable {
    case rename(String)
    case append([ListeningRecordingReference])
    case move(UUID, before: UUID?)
    case remove(UUID)
    case undo
}

public enum ListeningRepeat: String, Codable, Hashable, Sendable { case off, one, all }

/// A paused restoration record. It deliberately has no autoplay or URL field.
public struct ListeningSession: Codable, Equatable, Sendable {
    public let owner: ListeningCollectionOwner
    public let entries: [ListeningOccurrence]
    public let currentID: UUID?
    public let position: Double
    public let repeatMode: ListeningRepeat
    /// Canonical order when shuffled. Every occurrence must appear exactly once.
    public let originalOrder: [UUID]?

    public init(owner: ListeningCollectionOwner, entries: [ListeningOccurrence], currentID: UUID?,
                position: Double = 0, repeatMode: ListeningRepeat = .off, originalOrder: [UUID]? = nil) throws {
        try ListeningOccurrence.validate(entries, owner: owner)
        guard !entries.isEmpty, position.isFinite, position >= 0, position <= 31_536_000 else {
            throw ListeningCollectionError.invalid
        }
        if let currentID {
            guard entries.contains(where: { $0.id == currentID }) else { throw ListeningCollectionError.invalid }
        } else if position != 0 { throw ListeningCollectionError.invalid }
        if let originalOrder {
            guard originalOrder.count == entries.count, Set(originalOrder) == Set(entries.map(\.id)) else {
                throw ListeningCollectionError.invalid
            }
        }
        self.owner = owner
        self.entries = entries
        self.currentID = currentID
        self.position = position
        self.repeatMode = repeatMode
        self.originalOrder = originalOrder
    }

    public init(from decoder: any Decoder) throws {
        let c = try ListeningIdentityWire.fields(decoder, required: ["owner", "entries", "position", "repeat"],
                                                 optional: ["original", "current", "stopped"])
        let current: UUID?
        if c.contains(.init("current")) {
            guard !c.contains(.init("stopped")) else { throw ListeningCollectionError.invalid }
            current = try c.decode(UUID.self, forKey: .init("current"))
        } else {
            guard try c.decode(Bool.self, forKey: .init("stopped")) else { throw ListeningCollectionError.invalid }
            current = nil
        }
        var data = try c.nestedUnkeyedContainer(forKey: .init("entries"))
        var entries = [ListeningOccurrence]()
        while !data.isAtEnd {
            guard entries.count < ListeningOccurrence.maximumCount else { throw ListeningCollectionError.invalid }
            entries.append(try data.decode(ListeningOccurrence.self))
        }
        var original: [UUID]?
        if c.contains(.init("original")) {
            var order = try c.nestedUnkeyedContainer(forKey: .init("original"))
            var ids = [UUID]()
            while !order.isAtEnd {
                guard ids.count < entries.count else { throw ListeningCollectionError.invalid }
                ids.append(try order.decode(UUID.self))
            }
            original = ids
        }
        try self.init(owner: c.decode(ListeningCollectionOwner.self, forKey: .init("owner")),
                      entries: entries, currentID: current,
                      position: c.decode(Double.self, forKey: .init("position")),
                      repeatMode: c.decode(ListeningRepeat.self, forKey: .init("repeat")),
                      originalOrder: original)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = try ListeningIdentityWire.container(encoder)
        try c.encode(owner, forKey: .init("owner"))
        try c.encode(entries, forKey: .init("entries"))
        if let currentID { try c.encode(currentID, forKey: .init("current")) }
        else { try c.encode(true, forKey: .init("stopped")) }
        try c.encode(position, forKey: .init("position"))
        try c.encode(repeatMode, forKey: .init("repeat"))
        if let originalOrder { try c.encode(originalOrder, forKey: .init("original")) }
    }
}

public extension ListeningRecordingReference {
    /// Checks the shape of a presentation only. Actual content, selected scope,
    /// authorization and a live playback lease remain independent requirements.
    func representsRetainedEdition(of track: Track) -> Bool {
        guard case .originalContent(let original) = representation.evidence else { return false }
        switch recordingID {
        case .device(let id):
            return representation.kind == .deviceOriginal && id.mediaID == track.id && track.parts.isEmpty
        case .plex(let id):
            guard representation.kind == .plexOriginal, let part = track.parts.first, track.parts.count == 1,
                  let selected = representation.partID else { return false }
            return id.principal.personID.utf8.elementsEqual(track.id.account.utf8)
                && id.serverMachineID.utf8.elementsEqual(track.id.server.utf8)
                && id.libraryID.utf8.elementsEqual(track.id.library.utf8)
                && id.recordingKey.utf8.elementsEqual(track.id.key.utf8)
                && part.id.utf8.elementsEqual(selected.utf8) && part.size == original.bytes && !part.path.isEmpty
        }
    }
}

public extension ListeningSession {
    /// Only for tracks resolved in the order of this exact session.
    /// A partial or reordered selection cannot replace a valid queue.
    func snapshot(matching tracks: [Track]) throws -> QueueSnapshot {
        guard tracks.count == entries.count else { throw ListeningCollectionError.incomplete }
        let items = try zip(entries, tracks).map { try QueueEntry(occurrence: $0.0, track: $0.1) }
        return .init(entries: items, currentID: currentID, position: position)
    }
}
