import Foundation

private extension MediaID {
    func belongsToSearchAccount(_ selected: String) -> Bool {
        !selected.isEmpty && account.utf8.elementsEqual(selected.utf8) &&
            !server.isEmpty && !library.isEmpty && !key.isEmpty
    }
}

/// Values from one selected library. The actor consumes them for one search,
/// retaining only the original and normalized search tags between requests. Each app still
/// revalidates its session and acquires a new lease before local playback.
public enum MusicSearchLibrary: Sendable, Equatable {
    case server(account: String, tracks: [Track], retained: [Track], downloadedOnly: Bool)
    case device(library: DeviceLibraryID, tracks: [Track], records: [LocalMusicRecord], availableOnly: Bool)

    public var playbackPolicy: QueueEntryPlaybackPolicy {
        if case .server(_, _, _, true) = self { return .downloadedOnly }
        return .automatic
    }

    /// A replaced edition may share a library key. A badge is only valid for
    /// the corresponding recording. Conflicting inventory rows fail closed.
    public static func downloadedIDs(in tracks: [Track], retained: [Track], account: String) -> Set<MediaID> {
        guard !retained.isEmpty, !account.isEmpty else { return [] }
        var originals = [MediaID: Track]()
        var ambiguous = Set<MediaID>()
        for original in retained where original.id.belongsToSearchAccount(account) {
            if originals.updateValue(original, forKey: original.id) != nil { ambiguous.insert(original.id) }
        }
        var saved = Set<MediaID>()
        for track in tracks {
            guard !ambiguous.contains(track.id), let original = originals[track.id] else { continue }
            if track.matchesRetainedOriginal(original) {
                saved.insert(track.id)
            } else if track.id.belongsToSearchAccount(account) {
                // A Set cannot show a badge on just one of two rows whose
                // identifiers compare equal as text but name different sources.
                ambiguous.insert(track.id)
                saved.remove(track.id)
            }
        }
        return saved
    }
}

public struct MusicSearchResults: Sendable {
    public let searchedCount: Int
    public let matches: [Track]
    public let playableMatches: [Track]
    public let downloadedIDs: Set<MediaID>
    public let playbackPolicy: QueueEntryPlaybackPolicy
}

extension MusicSearchIndex {
    public func search(_ library: MusicSearchLibrary, query: MusicSearchQuery, scope: UUID) throws -> MusicSearchResults {
        try Task.checkCancellation()
        var candidates = [Track]()
        var inspected = [MediaID: AudioQuality]()
        var displayTitles = Set<MediaID>()
        var playable = Set<MediaID>()
        var retained = [Track]()
        var selectedAccount: String?
        switch library {
        case let .server(account, tracks, originals, downloadedOnly):
            selectedAccount = account
            retained = originals
            let saved = downloadedOnly ? MusicSearchLibrary.downloadedIDs(in: originals, retained: originals, account: account) : []
            for (index, track) in (downloadedOnly ? originals : tracks).enumerated() {
                if index.isMultiple(of: 128) { try Task.checkCancellation() }
                guard track.id.belongsToSearchAccount(account),
                      !downloadedOnly || saved.contains(track.id) else { continue }
                candidates.append(track)
            }
        case let .device(id, tracks, records, availableOnly):
            for (index, record) in records.enumerated() {
                if index.isMultiple(of: 128) { try Task.checkCancellation() }
                guard record.id.libraryID == id else { continue }
                inspected[record.id.mediaID] = record.sourceFormat
                if record.metadata.title == nil { displayTitles.insert(record.id.mediaID) }
                if record.isPlayable { playable.insert(record.id.mediaID) }
            }
            for (index, track) in tracks.enumerated() {
                if index.isMultiple(of: 128) { try Task.checkCancellation() }
                guard inspected[track.id] != nil, !availableOnly || playable.contains(track.id) else { continue }
                candidates.append(track)
            }
        }
        let matches = try matching(candidates, query: query, scope: scope, inspected: inspected,
                                   excludingDisplayTitles: displayTitles)
        let downloadedIDs = selectedAccount.map {
            MusicSearchLibrary.downloadedIDs(in: matches, retained: retained, account: $0)
        } ?? []
        let available = selectedAccount == nil ? matches.filter { playable.contains($0.id) } : matches
        try Task.checkCancellation()
        return MusicSearchResults(searchedCount: candidates.count, matches: matches, playableMatches: available,
                                  downloadedIDs: downloadedIDs, playbackPolicy: library.playbackPolicy)
    }
}
