import Foundation
import RevAMPedDomain

struct MacPlaylistSuggestion: Identifiable, Sendable {
    let track: Track
    let reason: String
    var id: MediaID { track.id }
}

/// Local metadata matches only: no listening-history inference or remote playlist edits.
enum MacPlaylistSuggestions {
    static func suggestions(
        from catalog: [Track], relatedTo seeds: [Track],
        excluding excludedIDs: Set<MediaID> = [], limit: Int = 12
    ) -> [MacPlaylistSuggestion] {
        let count = min(50, max(0, limit))
        guard count > 0, !seeds.isEmpty else { return [] }
        let excluded = excludedIDs.union(seeds.map(\.id))
        var scopes: [Scope: SeedIndex] = [:]
        for seed in seeds {
            guard let scope = Scope(seed.id) else { continue }
            scopes[scope, default: SeedIndex()].insert(seed, scope: scope)
        }
        var candidates: [MediaID: Candidate] = [:]
        for track in catalog {
            guard !excluded.contains(track.id), let scope = Scope(track.id),
                  let index = scopes[scope] else { continue }
            let artistReason = index.artistReason(for: track, scope: scope)
            let genres = Set(track.genres.compactMap { usableName($0, genre: true) }).intersection(index.genres.keys)
            guard artistReason != nil || !genres.isEmpty else { continue }
            let genreReason = genres.sorted().first.flatMap { index.genres[$0] }.map { "Shares genre \($0)" }
            guard let reason = artistReason ?? genreReason else { continue }
            let candidate = Candidate(suggestion: .init(track: track, reason: reason),
                                      relevance: (artistReason == nil ? 0 : 2) + (genres.isEmpty ? 0 : 1))
            if let previous = candidates[track.id], !precedes(candidate, previous) { continue }
            candidates[track.id] = candidate
        }
        return candidates.values.sorted(by: precedes).prefix(count).map(\.suggestion)
    }

    private struct Scope: Hashable {
        let account: String
        let server: String
        let library: String

        init?(_ id: MediaID) {
            guard !id.account.isEmpty, !id.server.isEmpty, !id.library.isEmpty, !id.key.isEmpty else { return nil }
            account = id.account; server = id.server; library = id.library
        }
    }

    private struct SeedIndex {
        var artistIDs: Set<MediaID> = []
        var artistLabels: [MediaID: String] = [:]
        var artistNames: Set<String> = []
        var namesWithoutID: Set<String> = []
        var genres: [String: String] = [:]

        mutating func insert(_ seed: Track, scope: Scope) {
            let name = usableName(seed.artist)
            if let id = seed.artistID {
                if Scope(id) == scope {
                    artistIDs.insert(id)
                    if let name {
                        artistNames.insert(name)
                        let label = displayName(seed.artist)
                        artistLabels[id] = min(artistLabels[id] ?? label, label)
                    }
                }
            } else if let name {
                artistNames.insert(name)
                namesWithoutID.insert(name)
            }
            for genre in seed.genres {
                guard let key = usableName(genre, genre: true) else { continue }
                let label = displayName(genre)
                genres[key] = min(genres[key] ?? label, label)
            }
        }

        func artistReason(for track: Track, scope: Scope) -> String? {
            let name = usableName(track.artist)
            if let id = track.artistID {
                guard Scope(id) == scope else { return nil }
                if artistIDs.contains(id) {
                    let label = name == nil ? artistLabels[id] : displayName(track.artist)
                    return label.map { "More by \($0)" } ?? "Same artist"
                }
                guard let name, namesWithoutID.contains(name) else { return nil }
            } else {
                guard let name, artistNames.contains(name) else { return nil }
            }
            return "Artist name matches \(displayName(track.artist))"
        }
    }

    private struct Candidate {
        let suggestion: MacPlaylistSuggestion
        let relevance: Int
    }

    private static func precedes(_ left: Candidate, _ right: Candidate) -> Bool {
        if left.relevance != right.relevance { return left.relevance > right.relevance }
        let leftTrack = left.suggestion.track
        let rightTrack = right.suggestion.track
        let leftRating = leftTrack.rating?.halfStars ?? 0
        let rightRating = rightTrack.rating?.halfStars ?? 0
        if leftRating != rightRating { return leftRating > rightRating }
        let leftID = [leftTrack.id.account, leftTrack.id.server, leftTrack.id.library, leftTrack.id.key]
        let rightID = [rightTrack.id.account, rightTrack.id.server, rightTrack.id.library, rightTrack.id.key]
        if leftID != rightID { return leftID.lexicographicallyPrecedes(rightID) }
        // Conflicting duplicate records have no freshness authority here; choose reproducibly.
        return stableMetadata(leftTrack).lexicographicallyPrecedes(stableMetadata(rightTrack))
    }

    private static func stableMetadata(_ track: Track) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "+Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        return (try? encoder.encode(track)) ?? Data()
    }

    private static func displayName(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func usableName(_ value: String, genre: Bool = false) -> String? {
        let normalized = displayName(value).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                                  locale: Locale(identifier: "en_US_POSIX"))
        let placeholders: Set<String> = ["unknown", "unknown artist", "unknown genre", "various", "various artists",
                                         "n/a", "none", "null", "not available", "unavailable", "(unknown)", "[unknown]", "<unknown>"]
        guard !normalized.isEmpty, !placeholders.contains(normalized),
              normalized.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains),
              !normalized.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !genre || (normalized != "other" && normalized != "uncategorized") else { return nil }
        return normalized
    }
}
