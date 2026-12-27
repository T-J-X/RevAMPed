import Foundation

/// One immutable, in-memory projection of a device registry. It cannot
/// authorize a file read. The Store still controls every lease and open.
public struct DeviceMusicProjection: Equatable, Sendable {
    public let libraryID: DeviceLibraryID
    public let generation: UUID
    public let records: [LocalMusicRecord]
    public let tracks: [Track]
    public let playableCount: Int
    private let offsets: [MediaID: Int]
    private let discovery = DeviceDiscoveryIndex()

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.generation == rhs.generation
    }

    /// Both the lookup and the visible rows come from this exact record set.
    /// No filename, rating, hidden track or value from an earlier snapshot
    /// can be supplied independently. Keep missing rows visible for recovery.
    @concurrent public static func prepare(library: DeviceLibraryID,
                                            records: [LocalMusicRecord]) async throws -> Self {
        try Task.checkCancellation()
        var tracks = [Track]()
        tracks.reserveCapacity(records.count)
        var offsets = [MediaID: Int](minimumCapacity: records.count)
        var playable = 0
        for (offset, record) in records.enumerated() {
            if offset.isMultiple(of: 128) { try Task.checkCancellation() }
            guard record.id.libraryID == library, record.availability != .removed, record.isValid else {
                throw LocalMusicImportError.invalidLibrary
            }
            let track = record.track
            guard offsets.updateValue(offset, forKey: track.id) == nil else {
                throw LocalMusicImportError.invalidLibrary
            }
            tracks.append(track)
            if record.isPlayable { playable += 1 }
        }
        try Task.checkCancellation()
        return Self(libraryID: library, generation: UUID(), records: records, tracks: tracks,
                    playableCount: playable, offsets: offsets)
    }

    public func record(for id: MediaID) -> LocalMusicRecord? {
        offsets[id].map { records[$0] }
    }

    public func playableTrack(for id: MediaID) -> Track? {
        guard let offset = offsets[id], records[offset].isPlayable else { return nil }
        return tracks[offset]
    }

    @concurrent public func favouriteIDs(_ items: Set<ListeningRecordingID>) async -> Set<MediaID> {
        var result = Set<MediaID>()
        for item in items {
            guard !Task.isCancelled else { return [] }
            guard case .device(let id) = item, id.libraryID == libraryID else { continue }
            let key = id.mediaID
            if playableTrack(for: key) != nil { result.insert(key) }
        }
        return result
    }

    /// Only normalized, scoped metadata is reused. Dynamic signals (including
    /// queued IDs, favourites and history) are supplied afresh to each rank.
    public func discoveryCatalog() async -> PersonalDiscovery.Catalog? {
        guard playableCount > 0, tracks.count <= 250_000, !Task.isCancelled else { return nil }
        return await discovery.prepare(tracks: tracks, records: records, playableCount: playableCount)
    }
}

private actor DeviceDiscoveryIndex {
    private var prepared: PersonalDiscovery.Catalog?

    func prepare(tracks: [Track], records: [LocalMusicRecord], playableCount: Int) -> PersonalDiscovery.Catalog? {
        guard !Task.isCancelled else { return nil }
        if let prepared { return prepared }
        let available: [Track]
        if playableCount == tracks.count { available = tracks }
        else {
            var selected = [Track]()
            selected.reserveCapacity(playableCount)
            for (index, record) in records.enumerated() {
                if index.isMultiple(of: 256), Task.isCancelled { return nil }
                if record.isPlayable { selected.append(tracks[index]) }
            }
            available = selected
        }
        guard let value = PersonalDiscovery.prepare(available), !Task.isCancelled else { return nil }
        prepared = value
        return value
    }
}
