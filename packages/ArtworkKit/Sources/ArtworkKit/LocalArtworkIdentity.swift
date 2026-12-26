import CryptoKit
import Foundation

/// Device-local artwork identity, independent of Plex authorization and resource paths.
public struct LocalArtworkIdentity: Hashable, Sendable {
    /// The explicitly selected device library that owns this recording.
    public let libraryID: UUID
    /// A stable recording identity; repeated queue occurrences share its artwork.
    public let recordingID: UUID
    /// SHA-256 of the original embedded or user-supplied image bytes, in lowercase hex.
    public let artworkRevision: String

    /// Rejects revisions other than exactly 64 ASCII hexadecimal characters.
    public init?(libraryID: UUID, recordingID: UUID, artworkRevision: String) {
        guard artworkRevision.utf8.count == 64,
              artworkRevision.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { return nil }
        self.libraryID = libraryID
        self.recordingID = recordingID
        self.artworkRevision = artworkRevision.lowercased()
    }

    var libraryDirectory: String { Self.libraryDirectory(for: libraryID) }
    var retentionDirectory: String {
        ArtworkIdentity.digest(["device-artwork-recording-v1", libraryID.uuidString, recordingID.uuidString])
    }

    static func libraryDirectory(for libraryID: UUID) -> String {
        ArtworkIdentity.digest(["device-artwork-library-v1", libraryID.uuidString])
    }

    /// Hashing runs independently of the calling actor and precedes image decoding.
    @concurrent func matches(_ data: Data) async -> Bool {
        await Self.matches(data, expectedRevision: artworkRevision)
    }

    @concurrent static func matches(_ data: Data, expectedRevision: String) async -> Bool {
        guard !Task.isCancelled, !data.isEmpty, data.count <= ArtworkDecoder.maximumInputBytes else { return false }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return !Task.isCancelled && hash == expectedRevision
    }
}
