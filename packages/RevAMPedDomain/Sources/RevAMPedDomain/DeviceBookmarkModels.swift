import Foundation

/// A named passage in one explicitly selected device library, independent of Plex authorization.
public struct DeviceBookmarkID: Codable, Hashable, Sendable {
    public let libraryID: DeviceLibraryID
    public let rawValue: UUID
    public init(libraryID: DeviceLibraryID, rawValue: UUID) {
        self.libraryID = libraryID; self.rawValue = rawValue
    }
}

/// A deliberate timestamp tied to one recording and its original bytes, never title matching.
public struct DeviceListeningBookmark: Codable, Hashable, Sendable, Identifiable {
    public let id: DeviceBookmarkID
    public let recordingID: LocalMusicID
    public let originalSHA256: String
    public var title: String
    public var position: Double
    public let createdAt: Date
    public var updatedAt: Date

    public init(id: DeviceBookmarkID, recordingID: LocalMusicID, originalSHA256: String,
                title: String, position: Double, createdAt: Date, updatedAt: Date) {
        self.id = id; self.recordingID = recordingID; self.originalSHA256 = originalSHA256
        self.title = title; self.position = position; self.createdAt = createdAt; self.updatedAt = updatedAt
    }

    /// Bounds metadata without limiting the number of passages per recording.
    public static let maximumCount = 10_000

    /// Names retain internal spaces, reject control characters and have bounded UTF-8 size.
    public static func normalizedTitle(_ title: String) throws -> String {
        guard !title.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw DeviceBookmarkError.invalidTitle
        }
        let normalized = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, normalized.count <= 200, normalized.utf8.count <= 800 else {
            throw DeviceBookmarkError.invalidTitle
        }
        return normalized
    }

    /// Structural checks only. The store admits registry membership and resolves availability.
    public func validate() throws {
        guard id.libraryID == recordingID.libraryID, LocalMusicRecord.isSHA256(originalSHA256),
              position.isFinite, position >= 0,
              createdAt.timeIntervalSinceReferenceDate.isFinite,
              updatedAt.timeIntervalSinceReferenceDate.isFinite else {
            throw DeviceBookmarkError.invalidBookmark
        }
        guard try Self.normalizedTitle(title) == title else { throw DeviceBookmarkError.invalidTitle }
    }
}

/// Current reasons a saved passage cannot be resumed; none authorize relinking to another recording.
public enum DeviceBookmarkUnavailableReason: String, Codable, Hashable, Sendable {
    case missingRecording, removedRecording, changedOriginal, missingOriginal, outsideDuration
}

/// A saved passage and genuine current registry facts, without a persisted duplicate catalog.
public struct DeviceBookmarkSnapshot: Hashable, Sendable, Identifiable {
    public let bookmark: DeviceListeningBookmark
    public let record: LocalMusicRecord?
    public let unavailableReason: DeviceBookmarkUnavailableReason?
    public var id: DeviceBookmarkID { bookmark.id }

    /// Listing permits an attempt only; actual original-byte and native-seek verification happen later.
    public var canAttemptResume: Bool {
        guard unavailableReason == nil, (try? bookmark.validate()) != nil, let record,
              record.id == bookmark.recordingID, record.originalSHA256 == bookmark.originalSHA256,
              record.isValid, record.isPlayable else { return false }
        if let duration = record.duration, duration.isFinite, duration > 0 {
            return bookmark.position < duration
        }
        return true
    }

    public init(bookmark: DeviceListeningBookmark, record: LocalMusicRecord?,
                unavailableReason: DeviceBookmarkUnavailableReason?) {
        self.bookmark = bookmark; self.record = record; self.unavailableReason = unavailableReason
    }
}

/// Safe failures omit file paths, URLs, credentials and underlying provider messages.
public enum DeviceBookmarkError: Error, Hashable, Sendable, LocalizedError {
    case invalidLibrary, invalidBookmark, invalidTitle, missingBookmark
    case missingRecording, changedOriginal, limitReached, storageFailure

    public var errorDescription: String? {
        switch self {
        case .invalidLibrary: "Choose the device library before using its bookmarks."
        case .invalidBookmark: "This bookmark's recording identity or timestamp is invalid."
        case .invalidTitle: "Use a bookmark name of 1–200 characters without control characters."
        case .missingBookmark: "This bookmark is no longer available."
        case .missingRecording: "The selected recording is no longer in this device library."
        case .changedOriginal: "This bookmark refers to a different original recording."
        case .limitReached: "This device library has reached its saved bookmark limit."
        case .storageFailure: "The bookmark change could not be saved. Previously saved music remains available."
        }
    }
}
