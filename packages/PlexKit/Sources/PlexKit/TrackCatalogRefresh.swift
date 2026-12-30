import RevAMPedDomain

/// Accumulates one library scan in server order. A partial scan can display
/// older rows after its confirmed prefix. They never advance the server offset.
public struct TrackCatalogRefresh: Sendable {
    public private(set) var tracks: [Track]
    public private(set) var nextOffset: Int? = 0

    private let scope: MediaID
    private let maximumTracks: Int?
    private var total: Int?
    private var admission: PlexServerGrants.Observation?
    private var received: Set<MediaID> = []

    public init(account: String, server: String, library: String, cached: [Track] = [],
                maximumTracks: Int? = nil) {
        let scope = MediaID(account: account, server: server, library: library, key: "")
        self.scope = scope
        self.maximumTracks = maximumTracks
        var kept = Set<MediaID>()
        tracks = cached.filter {
            Self.accepts($0.id, in: scope) && kept.insert($0.id).inserted
        }
    }

    private static func accepts(_ id: MediaID, in scope: MediaID) -> Bool {
        !id.account.isEmpty && !id.server.isEmpty && !id.library.isEmpty &&
            !id.key.isEmpty && id.hasSameScope(as: scope)
    }

    /// Check the entire response before changing the visible list or the retry point.
    /// A server can start without a total, then supply one on a later page.
    public mutating func append(_ page: TrackPage, at offset: Int) throws {
        guard offset == nextOffset, offset == received.count,
              page.admission?.isCurrent != false, offset == 0 || admission == page.admission else {
            throw PlexError.paginationChanged
        }
        let (end, overflow) = offset.addingReportingOverflow(page.items.count)
        guard !overflow, total == nil || total == page.total else { throw PlexError.paginationChanged }
        if let next = page.nextOffset {
            guard next == end, next > offset else { throw PlexError.paginationChanged }
        }
        if let size = page.total {
            guard end <= size, (page.nextOffset != nil) == (end < size) else { throw PlexError.paginationChanged }
        }
        if let maximumTracks, end > maximumTracks { throw PlexError.incompatibleResponse }

        var incoming = Set<MediaID>(minimumCapacity: page.items.count)
        for track in page.items {
            let id = track.id
            guard Self.accepts(id, in: scope) else {
                throw PlexError.incompatibleResponse
            }
            guard !received.contains(id), incoming.insert(id).inserted else { throw PlexError.paginationChanged }
        }

        if offset == tracks.count {
            tracks.append(contentsOf: page.items)
        } else {
            // Rows from the cache can move. Only the new page decides their
            // position and metadata. A final page retires all unconfirmed rows.
            let tail = page.nextOffset == nil ? [] : tracks[offset...].filter { !incoming.contains($0.id) }
            tracks.replaceSubrange(offset..., with: page.items)
            tracks.append(contentsOf: tail)
        }
        received.formUnion(incoming)
        total = page.total
        admission = page.admission
        nextOffset = page.nextOffset
    }
}
