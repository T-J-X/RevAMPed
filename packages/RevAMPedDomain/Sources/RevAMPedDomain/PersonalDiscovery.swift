import Foundation
import PrismCore

/// Facts from qualifying plays on this device. Missing history stays unknown.
public struct DiscoveryListening: Hashable, Sendable {
    public let qualifyingPlays: Int
    public let lastPlayed: Date?

    public init(qualifyingPlays: Int, lastPlayed: Date? = nil) {
        self.qualifyingPlays = max(0, qualifyingPlays)
        self.lastPlayed = lastPlayed
    }
}

/// A suggestion with the exact supporting recording. It grants no playback access.
public struct DiscoveryPick: Hashable, Identifiable, Sendable {
    public enum Reason: Hashable, Sendable {
        case artist, album, genre(String), favourite, highlyRated, rediscover
    }

    public let track: Track
    public let anchor: Track
    public let reason: Reason
    public var id: MediaID { track.id }

    /// Describe a real connection without inferring listening history or sonic analysis.
    public var explanation: String {
        switch reason {
        case .artist: "More by \(track.artist)"
        case .album: "Also on \(track.album)"
        case .genre(let name): "\(name), like \(anchor.title)"
        case .favourite: "In your Favourites"
        case .highlyRated: "You rated this highly"
        case .rediscover: "Played more than once, last heard at least 30 days ago"
        }
    }
}

public extension Track {
    /// A checked download can fill a missing length on the selected or
    /// catalogue row. The same ID, or two incomplete parts, cannot prove
    /// that two *different* rows represent the listener's selection.
    func matchesDiscoverySeed(_ selected: Track, retained: Track?) -> Bool {
        // Swift considers canonically equivalent strings equal. Resource
        // identity is byte-exact even when two names look identical.
        if let artistID, let current = selected.artistID, !artistID.hasSameSource(as: current) { return false }
        if let albumID, let current = selected.albumID, !albumID.hasSameSource(as: current) { return false }
        if !parts.isEmpty || !selected.parts.isEmpty {
            guard matchesRetainedOriginal(selected) else { return false }
        }
        if matchesDisplayedTrack(selected) { return true }
        guard let retained, let bytes = retained.parts.first?.size,
              matchesRetainedOriginal(retained, bytes: bytes),
              selected.matchesRetainedOriginal(retained, bytes: bytes),
              let row = retainedEdition(bytes: bytes),
              let seed = selected.retainedEdition(bytes: bytes) else { return false }
        return row.matchesDisplayedTrack(seed)
    }
}

/// Bounded on-device selection over an already authorized, playable catalogue.
/// Run off the main actor. Suggestions never mutate history, queues or playlists.
public enum PersonalDiscovery {
    private static func belongs(_ id: MediaID, to scope: MediaID) -> Bool {
        !id.key.isEmpty && id.hasSameScope(as: scope)
    }

    // Set membership uses Swift text equality. Check the actual stored
    // spelling without scanning the entire set for every catalogue row.
    private static func containsSource(_ id: MediaID, in ids: Set<MediaID>) -> Bool {
        guard let index = ids.firstIndex(of: id) else { return false }
        return ids[index].hasSameSource(as: id)
    }

    /// UTC makes a day's rotation reproducible across devices and clock changes.
    public static func dayNumber(_ date: Date) -> Int {
        let seconds = date.timeIntervalSince1970
        guard seconds.isFinite else { return 0 }
        return Int(exactly: floor(seconds / 86_400)) ?? 0
    }

    /// Age is frozen at the day's UTC boundary. A play from this same
    /// day is age zero. Validate its timestamp against the actual request.
    private static func elapsedDays(_ last: Date, on day: Date) -> Int32 {
        let midnight = Double(dayNumber(day)) * 86_400
        let seconds = max(0, midnight - last.timeIntervalSince1970)
        return Int32(min(floor(seconds / 86_400), Double(Int32.max)))
    }

    /// A recent play without any usable relationship cannot personalize a
    /// shelf. A sufficiently old repeat listen can still stand on its own.
    public static func acceptsHistorySignal(for track: Track, fact: DiscoveryListening,
                                            favourite: Bool, day: Date) -> Bool {
        guard fact.qualifyingPlays > 0, day.timeIntervalSince1970.isFinite,
              favourite || (track.rating?.halfStars ?? 10) > 2 else { return false }
        if let last = fact.lastPlayed {
            guard last.timeIntervalSince1970.isFinite, last <= day else { return false }
            if fact.qualifyingPlays >= 2, elapsedDays(last, on: day) >= 30 { return true }
        }
        func scoped(_ related: MediaID?) -> Bool {
            guard let related else { return false }
            return belongs(related, to: track.id)
        }
        return (scoped(track.artistID) && meaningful(track.artist, missing: "Unknown Artist")) ||
            (scoped(track.albumID) && meaningful(track.album, missing: "Unknown Album")) || genreName(track) != nil
    }

    /// Build a mix around a deliberate selection. The selected edition must
    /// still belong to this catalogue. The listener's other favourites and
    /// recent plays cannot independently seed unrelated results in this mode.
    public static func songMix(
        around anchor: Track, tracks: [Track], favourites: Set<MediaID> = [],
        excluding: Set<MediaID> = [], offlineReady: Set<MediaID> = [], offlineOnly: Bool = false,
        history: [MediaID: DiscoveryListening] = [:], day: Date = .now, limit: Int = 12
    ) -> [DiscoveryPick] {
        guard limit > 0, let catalog = prepare(tracks) else { return [] }
        return songMix(around: anchor, in: catalog, favourites: favourites, excluding: excluding,
                       offlineReady: offlineReady, offlineOnly: offlineOnly, history: history, day: day, limit: limit)
    }

    public static func songMix(
        around anchor: Track, in catalog: Catalog, retainedAnchor: Track? = nil,
        favourites: Set<MediaID> = [],
        excluding: Set<MediaID> = [], offlineReady: Set<MediaID> = [], offlineOnly: Bool = false,
        history: [MediaID: DiscoveryListening] = [:], day: Date = .now, limit: Int = 12
    ) -> [DiscoveryPick] {
        let witness = containsSource(anchor.id, in: offlineReady) ? retainedAnchor : nil
        guard let actual = catalog.track(for: anchor.id),
              actual.matchesDiscoverySeed(anchor, retained: witness) else { return [] }
        // Explicitly asking for a mix allows even a previously down-rated song
        // to serve as the anchor, without recording a favourite or suggesting it.
        var allowed = favourites
        allowed.update(with: actual.id)
        let picks = recommendations(in: catalog, favourites: allowed, seeds: [actual.id],
            excluding: excluding, offlineReady: offlineReady, offlineOnly: offlineOnly,
            playlistOnly: true, history: history, day: day, limit: limit)
        // Dispatch rechecks the exact selection. Never change the ranked
        // songs or label a different seed as the listener's choice.
        guard actual != anchor else { return picks }
        guard picks.allSatisfy({ $0.anchor == actual }) else { return [] }
        return picks.map { DiscoveryPick(track: $0.track, anchor: anchor, reason: $0.reason) }
    }

    /// Ambiguous copies of the same identity, invalid IDs and mixed scopes fail closed.
    /// A repeated playlist entry is one signal here, still many occurrences at playback.
    public static func recommendations(
        tracks: [Track], favourites: Set<MediaID> = [], seeds: Set<MediaID> = [],
        excluding: Set<MediaID> = [], offlineReady: Set<MediaID> = [],
        offlineOnly: Bool = false, playlistOnly: Bool = false,
        history: [MediaID: DiscoveryListening] = [:], day: Date = .now, limit: Int = 12
    ) -> [DiscoveryPick] {
        guard limit > 0, let catalog = prepare(tracks) else { return [] }
        return recommendations(in: catalog, favourites: favourites, seeds: seeds, excluding: excluding,
            offlineReady: offlineReady, offlineOnly: offlineOnly, playlistOnly: playlistOnly,
            history: history, day: day, limit: limit)
    }

    /// Scoped, immutable metadata only. No favourite, queue, play, permission
    /// or download evidence survives a request. Replace with the registry.
    public struct Catalog: Sendable {
        public let tracks: [Track]
        fileprivate let order: [Int]
        fileprivate let rows: [Int32]

        public func track(for id: MediaID) -> Track? {
            position(of: id).map { tracks[order[$0]] }
        }

        fileprivate func position(of id: MediaID) -> Int? {
            var low = 0, high = order.count
            while low < high {
                let mid = low + (high - low) / 2
                if tracks[order[mid]].id.key < id.key { low = mid + 1 } else { high = mid }
            }
            guard low < order.count, tracks[order[low]].id.hasSameSource(as: id) else { return nil }
            return low
        }
    }

    /// Run once off the UI thread for each immutable authorized catalogue.
    public static func prepare(_ tracks: [Track]) -> Catalog? {
        guard !Task.isCancelled, let scope = tracks.first?.id, tracks.count <= 250_000,
              !scope.account.isEmpty, !scope.server.isEmpty, !scope.library.isEmpty else { return nil }
        // Sort integer offsets, never a second copy of a large Track catalogue.
        // Release the temporary lookup before allocating the packed C rows.
        let catalogue: [Int]
        do {
            var unique = [MediaID: Int](minimumCapacity: tracks.count)
            for (index, track) in tracks.enumerated() {
                if index.isMultiple(of: 256), Task.isCancelled { return nil }
                guard belongs(track.id, to: scope) else { return nil }
                if let previous = unique.updateValue(index, forKey: track.id),
                   !tracks[previous].matchesDiscoverySeed(track, retained: nil) { return nil }
            }
            catalogue = unique.values.sorted { tracks[$0].id.key < tracks[$1].id.key }
        }
        // Within one verified scope only the opaque key distinguishes
        // artists and albums. Keep text matching for credits and genres.
        var artists = Ordinals<ArtistCredit>(), albums = Ordinals<Data>(), genres = Ordinals<String>()
        var rows = [Int32]()
        rows.reserveCapacity(catalogue.count * 8)
        for (index, offset) in catalogue.enumerated() {
            if index.isMultiple(of: 256), Task.isCancelled { return nil }
            let track = tracks[offset]
            let rating = track.rating?.halfStars
            let genre = genreName(track)?.folding(options: [.caseInsensitive, .diacriticInsensitive],
                                                  locale: Locale(identifier: "en_US_POSIX"))
            let artist = track.artistID.flatMap {
                belongs($0, to: scope) && meaningful(track.artist, missing: "Unknown Artist")
                    ? ArtistCredit(id: Data($0.key.utf8), credit: track.artist) : nil
            }
            let album = track.albumID.flatMap {
                belongs($0, to: scope) && meaningful(track.album, missing: "Unknown Album") ? Data($0.key.utf8) : nil
            }
            let year = track.year.flatMap { (1...9999).contains($0) ? Int32($0) : nil } ?? 0
            rows.append(Int32(index + 1))
            rows.append(artists.code(for: artist))
            rows.append(albums.code(for: album))
            rows.append(genres.code(for: genre))
            rows.append(year)
            rows.append((rating ?? 0) >= 8 ? 1 : ((rating ?? 10) <= 2 ? 32 : 0))
            rows.append(0)
            rows.append(-1)
        }
        guard !Task.isCancelled else { return nil }
        return Catalog(tracks: tracks, order: catalogue, rows: rows)
    }

    public static func recommendations(
        in catalog: Catalog, favourites: Set<MediaID> = [], seeds: Set<MediaID> = [],
        excluding: Set<MediaID> = [], offlineReady: Set<MediaID> = [],
        offlineOnly: Bool = false, playlistOnly: Bool = false,
        history: [MediaID: DiscoveryListening] = [:], day: Date = .now, limit: Int = 12
    ) -> [DiscoveryPick] {
        guard !Task.isCancelled, limit > 0 else { return [] }
        let limit = min(limit, 50)
        let today = dayNumber(day)
        let options = ((today & 65_535) << 2) | (offlineOnly ? 1 : 0) | (playlistOnly ? 2 : 0)
        let tracks = catalog.tracks, catalogue = catalog.order
        var rows = catalog.rows
        // Sparse edits cost one binary search per changed identity. A very
        // large saved playlist instead gets one pass through sorted rows.
        func apply(_ identities: Set<MediaID>, bit: Int32) -> Bool {
            guard !identities.isEmpty else { return !Task.isCancelled }
            func update(_ index: Int) {
                if bit == 1 { rows[index * 8 + 5] = (rows[index * 8 + 5] & ~32) | 1 }
                else { rows[index * 8 + 5] |= bit }
            }
            if identities.count < catalogue.count / 8 {
                for id in identities {
                    if Task.isCancelled { return false }
                    if let index = catalog.position(of: id) { update(index) }
                }
            } else {
                for (index, offset) in catalogue.enumerated() {
                    if index.isMultiple(of: 256), Task.isCancelled { return false }
                    if containsSource(tracks[offset].id, in: identities) { update(index) }
                }
            }
            return true
        }
        guard apply(favourites, bit: 1), apply(seeds, bit: 2), apply(excluding, bit: 4),
              apply(offlineReady, bit: 8) else { return [] }
        for (id, fact) in history {
            if Task.isCancelled { return [] }
            guard fact.qualifyingPlays > 0, let index = catalog.position(of: id) else { continue }
            if let last = fact.lastPlayed {
                guard last.timeIntervalSince1970.isFinite, last <= day else { continue }
                rows[index * 8 + 7] = elapsedDays(last, on: day)
            }
            rows[index * 8 + 6] = Int32(clamping: fact.qualifyingPlays)
        }

        var output = [Int32](repeating: 0, count: limit * 4)
        let count = prism_recommend_v1(rows, Int32(catalogue.count), Int32(options), &output, Int32(limit))
        guard !Task.isCancelled, count > 0, count <= limit else { return [] }
        return (0..<Int(count)).compactMap { index in
            let start = index * 4
            let selected = Int(output[start]), source = Int(output[start + 2])
            guard catalogue.indices.contains(selected), catalogue.indices.contains(source) else { return nil }
            let track = tracks[catalogue[selected]]
            let reason: DiscoveryPick.Reason
            switch output[start + 1] {
            case 1: reason = .artist
            case 2: reason = .album
            case 3:
                guard let name = genreName(track) else { return nil }
                reason = .genre(name)
            case 4: reason = containsSource(track.id, in: favourites) ? .favourite : .highlyRated
            case 5: reason = .rediscover
            default: return nil
            }
            return .init(track: track, anchor: tracks[catalogue[source]], reason: reason)
        }
    }

    // A compilation's album artist can have one server ID and several
    // different track credits. Both must agree to say “More by …”.
    private struct ArtistCredit: Hashable {
        let id: Data
        let credit: String
    }

    private static func meaningful(_ value: String, missing: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 65_536 else { return false }
        // Fast path for normal nonempty tags in large libraries.
        if let first = value.utf8.first, first > 32, first < 127,
           first != UInt8(ascii: "U"), first != UInt8(ascii: "u") { return true }
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && name.caseInsensitiveCompare(missing) != .orderedSame
    }

    private static func genreName(_ track: Track) -> String? {
        track.genres.lazy.filter { $0.utf8.count <= 256 }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && $0.caseInsensitiveCompare("unknown") != .orderedSame &&
                $0.caseInsensitiveCompare("unknown genre") != .orderedSame }
    }

    private struct Ordinals<Value: Hashable> {
        var codes: [Value: Int32] = [:]

        mutating func code(for value: Value?) -> Int32 {
            guard let value else { return 0 }
            if let code = codes[value] { return code }
            let next = Int32(codes.count + 1)
            codes[value] = next
            return next
        }
    }
}
