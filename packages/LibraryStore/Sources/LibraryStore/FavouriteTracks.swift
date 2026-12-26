import Foundation
import RevAMPedDomain

/// Explicit device-library or Plex Home person scope. This value grants no authentication.
public enum FavouriteTrackScope: Hashable, Sendable {
    case device(DeviceLibraryID)
    case plex(PlexListeningPrincipal)
}

/// Complete logical membership for one scope at the Store's global durable revision.
public struct FavouriteTrackSnapshot: Sendable {
    public let scope: FavouriteTrackScope
    public let revision: UInt64
    public let recordingIDs: Set<ListeningRecordingID>
}

extension LibraryStore {
    /// Reads saved membership, including unavailable recordings, without resolving media.
    /// Plex callers must independently hold a verified, authorized active-person context.
    public func favouriteTracks(in scope: FavouriteTrackScope) throws -> FavouriteTrackSnapshot {
        try Self.checkFavouriteCancellation()
        try validateFavouriteScope(scope)
        return favouriteSnapshot(in: scope)
    }

    /// Sets an explicit value atomically. A no-op neither writes nor advances the revision.
    /// Device additions require a genuine nonremoved registry record; removal preserves no
    /// requirement that its original or registry row still exists. No media retention changes.
    @discardableResult
    public func setTrackFavourite(_ isFavourite: Bool, recordingID: ListeningRecordingID,
                                  in scope: FavouriteTrackScope) throws -> FavouriteTrackSnapshot {
        try Self.checkFavouriteCancellation()
        try validateFavouriteScope(scope)
        guard scope.contains(recordingID) else { throw LibraryStoreError.invalidScope }
        if isFavourite, case .device(let id) = recordingID {
            guard manifest.deviceMusic?.records.contains(where: { $0.id == id && $0.availability != .removed }) == true else {
                throw LibraryStoreError.invalidScope
            }
        }
        let index = manifest.favourites.recordingIDs.firstIndex(of: recordingID)
        guard isFavourite != (index != nil) else { return favouriteSnapshot(in: scope) }
        guard manifest.favourites.revision < UInt64.max else {
            throw MusicError.storage("The saved Favourites revision has reached its limit.")
        }
        var next = manifest
        if isFavourite {
            guard next.favourites.recordingIDs.count < FavouriteTracksState.maximumCount else {
                throw MusicError.storage("The saved Favourites collection has reached its limit.")
            }
            next.favourites.recordingIDs.append(recordingID)
        } else if let index { next.favourites.recordingIDs.remove(at: index) }
        next.favourites.revision += 1
        try Self.checkFavouriteCancellation()
        try commit(next)
        return favouriteSnapshot(in: scope)
    }

    private func validateFavouriteScope(_ scope: FavouriteTrackScope) throws {
        if case .device(let id) = scope, !validateDeviceLibrary(id) { throw LibraryStoreError.invalidScope }
    }

    private func favouriteSnapshot(in scope: FavouriteTrackScope) -> FavouriteTrackSnapshot {
        .init(scope: scope, revision: manifest.favourites.revision,
              recordingIDs: Set(manifest.favourites.recordingIDs.filter(scope.contains)))
    }

    private static func checkFavouriteCancellation() throws {
        if Task.isCancelled { throw MusicError.cancelled }
    }
}

private extension FavouriteTrackScope {
    func contains(_ recording: ListeningRecordingID) -> Bool {
        switch (self, recording) {
        case (.device(let library), .device(let id)): id.libraryID == library
        case (.plex(let principal), .plex(let id)): id.principal == principal
        default: false
        }
    }
}

/// Array persistence retains duplicate evidence until validation; decoding into a Set would lose it.
struct FavouriteTracksState: Codable, Sendable {
    static let maximumCount = 100_000
    var recordingIDs: [ListeningRecordingID] = []
    var revision: UInt64 = 0

    init(recordingIDs: [ListeningRecordingID] = [], revision: UInt64 = 0) {
        self.recordingIDs = recordingIDs; self.revision = revision
    }

    func validate() throws {
        guard recordingIDs.count <= Self.maximumCount,
              Set(recordingIDs).count == recordingIDs.count,
              revision != 0 || recordingIDs.isEmpty else { throw LibraryStoreError.invalidManifest }
    }

    func validate(deviceLibraryID: DeviceLibraryID?) throws {
        try validate()
        for recording in recordingIDs {
            if case .device(let id) = recording, id.libraryID != deviceLibraryID {
                throw LibraryStoreError.invalidManifest
            }
        }
    }

    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ value: String) { stringValue = value }
        init?(stringValue: String) { self.init(stringValue) }
        init?(intValue: Int) { return nil }
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        guard Set(values.allKeys.map(\.stringValue)) == ["recordingIDs", "revision"] else {
            throw LibraryStoreError.invalidManifest
        }
        revision = try values.decode(UInt64.self, forKey: .init("revision"))
        var ids = try values.nestedUnkeyedContainer(forKey: .init("recordingIDs"))
        guard ids.count.map({ $0 <= Self.maximumCount }) != false else { throw LibraryStoreError.invalidManifest }
        while !ids.isAtEnd {
            guard recordingIDs.count < Self.maximumCount else { throw LibraryStoreError.invalidManifest }
            recordingIDs.append(try ids.decode(ListeningRecordingID.self))
        }
        try validate()
    }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        try values.encode(recordingIDs, forKey: .init("recordingIDs"))
        try values.encode(revision, forKey: .init("revision"))
    }
}
