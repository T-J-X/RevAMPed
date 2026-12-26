import Foundation

/// A playlist in one explicitly selected device library; never Plex authorization.
public struct DevicePlaylistID: Codable, Hashable, Sendable {
    public let libraryID: DeviceLibraryID
    public let rawValue: UUID
    public init(libraryID: DeviceLibraryID, rawValue: UUID) { self.libraryID = libraryID; self.rawValue = rawValue }
}

/// One ordered occurrence. Repeated recording identities remain separate entries.
public struct DevicePlaylistEntry: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let recordingID: LocalMusicID
    public init(id: UUID = UUID(), recordingID: LocalMusicID) { self.id = id; self.recordingID = recordingID }
}

/// Device curation stores recording references, not a second metadata catalog.
public struct DevicePlaylist: Codable, Hashable, Sendable, Identifiable {
    public let id: DevicePlaylistID
    public var title: String
    public var entries: [DevicePlaylistEntry]
    public var updatedAt: Date
    public init(id: DevicePlaylistID, title: String, entries: [DevicePlaylistEntry] = [], updatedAt: Date = .now) {
        self.id = id; self.title = title; self.entries = entries; self.updatedAt = updatedAt
    }
    public static let maximumEntries = 10_000

    /// Human-readable titles have bounded characters/UTF-8 and no control characters.
    public static func normalizedTitle(_ title: String) throws -> String {
        guard !title.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw DevicePlaylistError.invalidTitle }
        let normalized = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, normalized.count <= 200, normalized.utf8.count <= 800 else { throw DevicePlaylistError.invalidTitle }
        return normalized
    }

    /// Structural validation only; the owning store also verifies registry membership.
    public func validate() throws {
        guard try Self.normalizedTitle(title) == title else { throw DevicePlaylistError.invalidTitle }
        guard updatedAt.timeIntervalSinceReferenceDate.isFinite, entries.count <= Self.maximumEntries,
              Set(entries.map(\.id)).count == entries.count,
              entries.allSatisfy({ $0.recordingID.libraryID == id.libraryID }) else { throw DevicePlaylistError.invalidPlaylist }
    }

    /// Applies canonical occurrence order. A nil anchor means the front; no-ops retain time.
    /// This pure projection does not authorize a recording or perform any storage mutation.
    public func applying(_ intent: DevicePlaylistIntent, at date: Date) throws -> DevicePlaylist? {
        try validate()
        var result = self
        switch intent {
        case .create: throw DevicePlaylistError.invalidPlaylist
        case .rename(let value): result.title = try Self.normalizedTitle(value)
        case .append(let additions): result.entries.append(contentsOf: additions)
        case .remove(let ids):
            let selected = Set(ids)
            guard selected.count == ids.count else { throw DevicePlaylistError.invalidPlaylist }
            guard selected.isSubset(of: Set(entries.map(\.id))) else { throw DevicePlaylistError.missingOccurrence }
            result.entries.removeAll { selected.contains($0.id) }
        case .move(let ids, let anchor):
            let selected = Set(ids)
            guard selected.count == ids.count else { throw DevicePlaylistError.invalidPlaylist }
            guard selected.isSubset(of: Set(entries.map(\.id))) else { throw DevicePlaylistError.missingOccurrence }
            if selected.isEmpty { return self }
            guard anchor == nil || (!selected.contains(anchor!) && entries.contains(where: { $0.id == anchor })) else { throw DevicePlaylistError.invalidAnchor }
            let moved = entries.filter { selected.contains($0.id) }
            result.entries.removeAll { selected.contains($0.id) }
            let target = anchor.flatMap { value in result.entries.firstIndex(where: { $0.id == value }).map { $0 + 1 } } ?? 0
            result.entries.insert(contentsOf: moved, at: target)
        case .delete: return nil
        }
        if result.title == title && result.entries == entries { return self }
        result.updatedAt = date
        try result.validate()
        return result
    }
}

/// Local metadata edits have no remote delivery or synchronization state.
public enum DevicePlaylistIntent: Codable, Hashable, Sendable {
    case create, rename(String), append([DevicePlaylistEntry]), remove([UUID]), move([UUID], after: UUID?), delete
}

/// An atomic committed edit and its exact recoverable base, including deletion position.
public struct DevicePlaylistOperation: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let playlistID: DevicePlaylistID
    public let base: DevicePlaylist?
    public let baseIndex: Int?
    public let intent: DevicePlaylistIntent
    public let createdAt: Date
    /// Only create carries its proven initial result; later bases cannot redefine that result.
    public let createdPlaylist: DevicePlaylist?
    public init(id: UUID = UUID(), playlistID: DevicePlaylistID, base: DevicePlaylist?, baseIndex: Int?, intent: DevicePlaylistIntent, createdAt: Date = .now, createdPlaylist: DevicePlaylist? = nil) {
        self.id = id; self.playlistID = playlistID; self.base = base; self.baseIndex = baseIndex
        self.intent = intent; self.createdAt = createdAt
        self.createdPlaylist = createdPlaylist
    }
}

/// One canonical occurrence resolved from the genuine recording registry, including tombstones.
public struct DevicePlaylistResolvedEntry: Hashable, Sendable, Identifiable {
    public let id: UUID
    public let record: LocalMusicRecord
    public init(id: UUID, record: LocalMusicRecord) { self.id = id; self.record = record }
}
/// Read-only playlist presentation, with no persisted copy of registry metadata.
public struct DevicePlaylistSnapshot: Hashable, Sendable {
    public let playlist: DevicePlaylist
    public let entries: [DevicePlaylistResolvedEntry]
    public let canUndo: Bool
    public init(playlist: DevicePlaylist, entries: [DevicePlaylistResolvedEntry], canUndo: Bool) {
        self.playlist = playlist; self.entries = entries; self.canUndo = canUndo
    }
}

/// Strict restore does not guess a title match or choose among identical Keep Both recordings.
public enum DevicePlaylistImportUnresolvedReason: String, Codable, Hashable, Sendable {
    case foreignLibrary, missingRecording, removedRecording, missingOriginal, changedOriginal
}
/// Ordered backup provenance and its explicit resolution in the selected registry.
public struct DevicePlaylistImportRow: Hashable, Sendable, Identifiable {
    public let id: UUID
    public let sourceRecordingID: LocalMusicID
    public let originalSHA256: String
    public let matchedRecordingID: LocalMusicID?
    public let unresolvedReason: DevicePlaylistImportUnresolvedReason?
    public init(id: UUID, sourceRecordingID: LocalMusicID, originalSHA256: String, matchedRecordingID: LocalMusicID?, unresolvedReason: DevicePlaylistImportUnresolvedReason?) {
        self.id = id; self.sourceRecordingID = sourceRecordingID; self.originalSHA256 = originalSHA256
        self.matchedRecordingID = matchedRecordingID; self.unresolvedReason = unresolvedReason
    }
}
/// A display preview only; import reparses original bytes and resolves current registry state.
public struct DevicePlaylistImportPreview: Hashable, Sendable {
    public let title: String
    public let rows: [DevicePlaylistImportRow]
    public var matchedCount: Int { rows.count(where: { $0.matchedRecordingID != nil }) }
    public var unresolvedCount: Int { rows.count - matchedCount }
    public var totalCount: Int { rows.count }
    public init(title: String, rows: [DevicePlaylistImportRow]) { self.title = title; self.rows = rows }
}

/// Safe errors contain no underlying URLs, paths, credentials or provider messages.
public enum DevicePlaylistError: Error, Hashable, Sendable, LocalizedError {
    case invalidLibrary, invalidTitle, invalidPlaylist, missingPlaylist, missingRecording, missingOccurrence
    case invalidAnchor, invalidBackup, unsupportedBackupVersion, unresolvedImport(Int), storageFailure
    public var errorDescription: String? {
        switch self {
        case .invalidLibrary: "Choose the device library before editing its playlists."
        case .invalidTitle: "Use a playlist name of 1–200 characters without control characters."
        case .invalidPlaylist: "This playlist's occurrences are invalid."
        case .missingPlaylist: "This device playlist is no longer available."
        case .missingRecording: "The selected recording is no longer in this device library."
        case .missingOccurrence: "The selected playlist occurrence is no longer present."
        case .invalidAnchor: "The destination occurrence is unavailable or part of the moved selection."
        case .invalidBackup: "This file is not a valid bounded device playlist backup."
        case .unsupportedBackupVersion: "This device playlist backup uses an unsupported version."
        case .unresolvedImport(let count): "Restore needs \(count) unresolved recording matches."
        case .storageFailure: "The playlist change could not be saved. Previously saved music remains available."
        }
    }
}
