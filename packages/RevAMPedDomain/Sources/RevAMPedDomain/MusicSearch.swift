import Foundation

/// Local metadata search. Unknown fields remain unknown. The parser has no
/// regular expressions, source locators, network requests or telemetry.
public struct MusicSearchQuery: Sendable, Equatable {
    private enum Field: String, Sendable { case title, artist, album, genre, year, codec, format }
    private struct Clause: Sendable, Equatable {
        let field: Field?
        let text: String
        let years: ClosedRange<Int>?

        init(_ input: String) {
            let pair = input.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2, !pair[1].isEmpty, let parsed = Field(rawValue: String(pair[0])) {
                field = parsed
                text = String(pair[1])
            } else {
                field = nil
                text = input
            }
            if field == .year {
                let range = text.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
                if range.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
                   let start = range.first.flatMap({ Int($0) }), let end = range.last.flatMap({ Int($0) }),
                   (1...9_999).contains(start), (start...9_999).contains(end) {
                    years = start...end
                } else {
                    years = nil
                }
            } else {
                years = nil
            }
        }
    }

    private let terms: [Clause]
    public let isTooLong: Bool
    public var isEmpty: Bool { !isTooLong && terms.isEmpty }

    /// Plain words can match different fields on one track. Enclose a phrase
    /// in quotes to require adjacent words. Prefixes compose with either form.
    public init(_ query: String) {
        guard query.utf8.prefix(513).count <= 512 else {
            terms = []
            isTooLong = true
            return
        }
        var token = ""
        var parsed = [Clause]()
        var quoted = false
        func finish() {
            if !token.isEmpty { parsed.append(Clause(token)); token = "" }
        }
        for ch in Self.fold(query) {
            if ch == "\"" || ch == "“" || ch == "”" { quoted.toggle() }
            else if ch.isWhitespace && !quoted { finish() }
            else { token.append(ch) }
        }
        finish()
        isTooLong = parsed.count > 32
        terms = isTooLong ? [] : parsed
    }

    public func matches(_ track: Track, quality: AudioQuality? = nil, excludingDisplayTitle: Bool = false) -> Bool {
        guard !isTooLong else { return false }
        if terms.isEmpty { return true }
        return matches(Document(Fields(track, quality: quality, excludingDisplayTitle: excludingDisplayTitle)))
    }

    public func matches(playlistTitle: String) -> Bool {
        guard !isTooLong else { return false }
        let value = Self.fold(playlistTitle)
        return terms.allSatisfy { ($0.field == nil || $0.field == .title) && value.contains($0.text) }
    }

    fileprivate func matches(_ document: Document) -> Bool {
        if isTooLong { return false }
        return terms.allSatisfy { term in
            switch term.field {
            case .title: return document.title.containsTag(term.text)
            case .artist: return document.artist.containsTag(term.text)
            case .album: return document.album.containsTag(term.text)
            case .genre: return document.genres.containsTag(term.text)
            case .year:
                guard let year = document.year, let range = term.years else { return false }
                return range.contains(year)
            case .codec: return document.codec == term.text
            case .format: return document.container == term.text || document.codec == term.text
            case nil:
                return document.title.containsTag(term.text) || document.artist.containsTag(term.text)
                    || document.album.containsTag(term.text) || document.genres.containsTag(term.text)
                    || document.codec.containsTag(term.text) || document.container.containsTag(term.text)
                    || document.year.map { String($0).containsTag(term.text) } == true
            }
        }
    }

    private static let locale = Locale(identifier: "en_US_POSIX")

    fileprivate static func fold(_ text: String) -> String {
        if text.isEmpty { return "" }
        var previousWasSpace = true
        var simple = true
        for byte in text.utf8 {
            if byte < 32 || byte > 126 || (byte == 32 && previousWasSpace) {
                simple = false
                break
            }
            previousWasSpace = byte == 32
        }
        if simple && !previousWasSpace { return text.lowercased() }
        return text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale).precomposedStringWithCanonicalMapping
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Album, artist and format tags repeat often. A small batch-local cache
    /// avoids folding them thousands of times. Never retain it across searches.
    fileprivate struct Batch {
        private var tags = [String: String]()
        mutating func normalized(_ value: String) -> String {
            if value.isEmpty { return "" }
            guard value.utf8.count <= 256 else { return fold(value) }
            if let known = tags[value] { return known }
            let normalized = fold(value)
            if tags.count >= 1_024 { tags.removeAll(keepingCapacity: true) }
            tags[value] = normalized
            return normalized
        }
    }

    /// Keep only searchable tags, excluding identifiers, filenames, URLs, paths
    /// and user activity. A match is always returned from the current input.
    fileprivate struct Fields: Equatable, Sendable {
        let title: String, artist: String, album: String
        let genres: [String]
        let year: Int?
        let codec: String, container: String
        init(_ track: Track, quality: AudioQuality?, excludingDisplayTitle: Bool) {
            // Some legacy Track projections have display fallbacks. Those
            // labels are not artist or album facts when identity is missing.
            title = excludingDisplayTitle ? "" : track.title
            artist = track.artistID == nil && ["Unknown artist", "Unknown Artist"].contains(track.artist) ? "" : track.artist
            album = track.albumID == nil && ["Unknown album", "Unknown Album"].contains(track.album) ? "" : track.album
            genres = track.genres
            year = track.year.flatMap { (1...9_999).contains($0) ? $0 : nil }
            let source = quality ?? track.parts.first?.quality
            codec = source?.codec ?? ""
            container = source?.container ?? ""
        }
        var tagBytes: Int {
            title.utf8.count + artist.utf8.count + album.utf8.count + codec.utf8.count + container.utf8.count
                + genres.reduce(0) { $0 + $1.utf8.count }
        }
    }

    fileprivate struct Document: Sendable {
        let title: String, artist: String, album: String, genres: String
        let year: Int?
        let codec: String, container: String
        init(_ values: Fields) {
            title = fold(values.title); artist = fold(values.artist); album = fold(values.album)
            genres = values.genres.map(fold).joined(separator: "\u{1f}")
            year = values.year
            codec = fold(values.codec); container = fold(values.container)
        }
        init(_ values: Fields, batch: inout Batch) {
            title = fold(values.title)
            artist = batch.normalized(values.artist)
            album = batch.normalized(values.album)
            genres = values.genres.map { batch.normalized($0) }.joined(separator: "\u{1f}")
            year = values.year
            codec = batch.normalized(values.codec)
            container = batch.normalized(values.container)
        }
        var tagBytes: Int {
            title.utf8.count + artist.utf8.count + album.utf8.count + genres.utf8.count
                + codec.utf8.count + container.utf8.count
        }
    }
}

/// One private, disposable index per native search presentation. Never a source
/// of authorization, catalogue order or saved playlist identity. The actor runs
/// folding and scanning away from the main actor. Its cache is bounded by rows
/// and tag bytes; larger catalogues continue through the uncached path.
public actor MusicSearchIndex {
    private struct Entry: Sendable {
        let fields: MusicSearchQuery.Fields
        let document: MusicSearchQuery.Document
    }
    private var entries = [Entry]()
    private var scope: UUID?
    private let rowLimit: Int
    private let byteLimit: Int
    public init(rowLimit: Int = 50_000, tagByteLimit: Int = 16 * 1_024 * 1_024) {
        self.rowLimit = min(max(rowLimit, 0), 50_000)
        self.byteLimit = min(max(tagByteLimit, 0), 16 * 1_024 * 1_024)
    }

    var indexedRows: Int { entries.count }

    public func reset() {
        entries = []
        scope = nil
    }

    public func matching(_ tracks: [Track], query: MusicSearchQuery, scope: UUID,
                         inspected: [MediaID: AudioQuality] = [:],
                         excludingDisplayTitles: Set<MediaID> = []) throws -> [Track] {
        try Task.checkCancellation()
        if scope != self.scope { reset(); self.scope = scope }
        guard !query.isTooLong, !query.isEmpty, !tracks.isEmpty else {
            if tracks.isEmpty { reset() }
            return query.isTooLong ? [] : tracks
        }
        var result = [Track]()
        var batch = MusicSearchQuery.Batch()
        var consumed = 0
        var prefix = 0
        for (i, track) in tracks.enumerated() {
            if i.isMultiple(of: 128) { try Task.checkCancellation() }
            let fields = MusicSearchQuery.Fields(track, quality: inspected[track.id],
                                                 excludingDisplayTitle: excludingDisplayTitles.contains(track.id))
            let existing = i < entries.count && entries[i].fields == fields
            let document = existing ? entries[i].document : MusicSearchQuery.Document(fields, batch: &batch)
            if i == prefix, i < rowLimit {
                let bytes = fields.tagBytes + document.tagBytes
                if bytes <= byteLimit - consumed {
                    if !existing {
                        let entry = Entry(fields: fields, document: document)
                        if i < entries.count { entries[i] = entry }
                        else { entries.append(entry) }
                    }
                    consumed += bytes
                    prefix += 1
                }
            }
            if query.matches(document) { result.append(track) }
        }
        if prefix < entries.count { entries.removeLast(entries.count - prefix) }
        try Task.checkCancellation()
        return result
    }
}
private extension String {
    /// Tags and query words have already been folded. Read the contiguous
    /// bytes once without repeating Foundation's locale-aware comparison for
    /// every field of every row. Fall back for noncontiguous representations.
    func containsTag(_ term: String) -> Bool {
        guard !term.isEmpty, !isEmpty else { return term.isEmpty }
        // The unit separator is an internal boundary between genre tags.
        // Keep pathological long repeated prefixes on Foundation’s matcher.
        if term.utf8.contains(31) { return false }
        if term.utf8.count > 64 { return contains(term) }
        let found = utf8.withContiguousStorageIfAvailable { source in
            term.utf8.withContiguousStorageIfAvailable { pattern in
                guard source.count >= pattern.count else { return false }
                let last = source.count - pattern.count
                for offset in 0...last where source[offset] == pattern[0] {
                    var j = 1
                    while j < pattern.count && source[offset + j] == pattern[j] { j += 1 }
                    if j == pattern.count { return true }
                }
                return false
            }
        }
        return (found ?? nil) ?? contains(term)
    }
}
