import Foundation
import RevAMPedDomain

/// Repetition applies to occurrences, including repeated copies of a song.
public enum RepeatMode: String, Codable, Sendable, CaseIterable { case off, one, all }

/// Whole-frame positions fit this common clock for the 44.1 and 48 kHz
/// families through 705.6 and 768 kHz, including the common lower rates.
/// Keep the original seconds in saved queues. Validate before publication.
enum PlaybackPositionClock {
    static let scale: Int32 = 112_896_000
    static func ticks(_ seconds: Double) -> Int64? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        return Int64(exactly: (seconds * Double(scale)).rounded())
    }
    static func secondsOrZero(_ value: Double?) -> Double {
        guard let value, ticks(value) != nil else { return 0 }
        return value
    }
}

/// Queue operations preserve occurrence identity and can be saved without source URLs.
public struct PlaybackQueue: Sendable {
    public private(set) var snapshot: QueueSnapshot
    /// Process-local accepted-edit clock. It is never saved in QueueSnapshot or restored by Undo.
    public private(set) var revision: UInt64 = 0
    /// Opaque identity for this exact accepted revision, including equal-value intent.
    public private(set) var revisionID = UUID()
    /// Exhaustion refuses edits/captures without wrapping or reviving an earlier revision.
    public var isRevisionExhausted: Bool { revision == .max }
    private struct UndoState: Sendable {
        let snapshot: QueueSnapshot
        let unshuffled: [QueueEntry]?
        let selection: UUID
        let selectedOriginals: [UUID: UUID]
    }
    /// Session-only bindings for explicit saved-file choices. QueueSnapshot,
    /// history, routes and restoration never carry managed artifact identities.
    private var selectedOriginals: [UUID: UUID] = [:]

    public func selectedOriginalID(for entry: QueueEntry) -> UUID? {
        guard entry.playbackPolicy == .downloadedOnly, entry.listeningReference == nil,
              let original = selectedOriginals[entry.id], snapshot.entries.contains(entry) else { return nil }
        return original
    }

    private static func acceptsOriginals(_ originals: [UUID: UUID], for entries: [QueueEntry]) -> Bool {
        originals.isEmpty || (originals.count == entries.count && entries.allSatisfy {
            $0.playbackPolicy == .downloadedOnly && $0.listeningReference == nil && originals[$0.id] != nil
        })
    }
    /// Queue edits may intentionally remove or replace the current item.
    /// Independent playback navigation must never be undone by an old edit.
    private var selection = UUID()
    /// A managed registration survives removal of its last occurrence
    /// until an explicit replacement or privacy clear retires the session.
    public private(set) var isPersonalQueue = false
    private var undoSnapshots: [UndoState] = []
    private var unshuffled: [QueueEntry]?
    public var canUndo: Bool { !undoSnapshots.isEmpty }
    /// Shuffle remains recoverable while its canonical occurrence order is retained.
    public var isShuffled: Bool { unshuffled != nil }
    public var current: QueueEntry? { snapshot.entries.first { $0.id == snapshot.currentID } }
    public init(snapshot: QueueSnapshot = .init()) {
        guard Self.validListeningReferences(snapshot.entries) else {
            self.snapshot = .init()
            return
        }
        self.snapshot = snapshot
        isPersonalQueue = snapshot.entries.first?.listeningReference != nil
        if !snapshot.entries.contains(where: { $0.id == snapshot.currentID }) { self.snapshot.currentID = nil }
        self.snapshot.position = PlaybackPositionClock.secondsOrZero(snapshot.position)
    }
    /// Finite clock-boundary fixture; ordinary callers always start with the public initializer.
    init(snapshot: QueueSnapshot = .init(), initialRevision: UInt64) {
        self.init(snapshot: snapshot)
        revision = initialRevision
    }
    /// Restoring replaces history/shuffle exactly as a fresh queue did, while retaining the live clock.
    @discardableResult
    public mutating func restore(_ restored: QueueSnapshot) -> Bool {
        guard Self.validListeningReferences(restored.entries), advanceRevision() else { return false }
        snapshot = Self(snapshot: restored).snapshot
        isPersonalQueue = snapshot.entries.first?.listeningReference != nil
        undoSnapshots.removeAll(); unshuffled = nil; selectedOriginals.removeAll()
        return true
    }
    /// Privacy clearing always erases metadata, even at exhaustion. The exhausted clock stays invalid.
    public mutating func clear() {
        if !advanceRevision() { revisionID = UUID() }
        snapshot = .init(); undoSnapshots.removeAll(); unshuffled = nil; selectedOriginals.removeAll()
        isPersonalQueue = false
    }
    public mutating func replace(tracks: [Track], startingAt: MediaID?) {
        let entries = tracks.map { QueueEntry(track: $0) }
        replace(entries: entries, startingAt: entries.first(where: { $0.track.id == startingAt })?.id)
    }
    /// Preserve caller occurrence IDs/policies. Duplicate IDs or an unknown explicit start reject
    /// the complete replacement without modifying order, position or undo history.
    @discardableResult
    public mutating func replace(entries: [QueueEntry], startingAt: UUID? = nil,
                                 selectedOriginals originals: [UUID: UUID] = [:]) -> Bool {
        guard Self.acceptsReplacement(entries, startingAt: startingAt, selectedOriginals: originals),
              advanceRevision() else { return false }
        // A new personal session has a different resolver lifetime. Undo
        // cannot resurrect a retired person, source or session registration.
        if entries.first?.listeningReference != nil || isPersonalQueue {
            undoSnapshots.removeAll()
        } else { remember() }
        isPersonalQueue = entries.first?.listeningReference != nil
        selectedOriginals = originals
        snapshot = .init(entries: entries, currentID: startingAt ?? entries.first?.id)
        unshuffled = nil
        return true
    }
    static func acceptsReplacement(_ entries: [QueueEntry], startingAt: UUID?,
                                   selectedOriginals: [UUID: UUID] = [:]) -> Bool {
        let ids = Set(entries.map(\.id))
        return ids.count == entries.count && (startingAt == nil || startingAt.map(ids.contains) == true)
            && validListeningReferences(entries) && acceptsOriginals(selectedOriginals, for: entries)
    }
    private static func validListeningReferences(_ entries: [QueueEntry]) -> Bool {
        guard let first = entries.first?.listeningReference else { return entries.allSatisfy { $0.listeningReference == nil } }
        guard entries.count <= ListeningOccurrence.maximumCount else { return false }
        let owner: ListeningCollectionOwner
        switch first.recordingID {
        case .device(let local): owner = .device(local.libraryID)
        case .plex(let remote): owner = .plex(remote.principal)
        }
        let rows = entries.compactMap(\.listeningOccurrence)
        guard rows.count == entries.count else { return false }
        do { try ListeningOccurrence.validate(rows, owner: owner); return true }
        catch { return false }
    }

    /// Resolve presentation in the Store first. Restore the exact occurrence
    /// permutation without creating an edit or restoring an autoplay state.
    @discardableResult
    public mutating func restore(listening session: ListeningSession, tracks: [Track]) -> Bool {
        guard let restored = try? session.snapshot(matching: tracks) else { return false }
        var order: [QueueEntry]?
        if let original = session.originalOrder {
            let rows = Dictionary(uniqueKeysWithValues: restored.entries.map { ($0.id, $0) })
            order = original.compactMap { rows[$0] }
            guard order?.count == restored.entries.count else { return false }
        }
        guard restore(restored) else { return false }
        unshuffled = order
        return true
    }

    /// Snapshot only path-free typed references. Ordinary queues continue
    /// through their existing account or device persistence.
    public func listeningSession(owner: ListeningCollectionOwner, position: Double, repeatMode: RepeatMode) throws -> ListeningSession {
        let rows = snapshot.entries.compactMap(\.listeningOccurrence)
        guard isPersonalQueue, !rows.isEmpty, rows.count == snapshot.entries.count,
              let mode = ListeningRepeat(rawValue: repeatMode.rawValue) else { throw ListeningCollectionError.invalid }
        return try ListeningSession(owner: owner, entries: rows, currentID: snapshot.currentID,
                                    position: snapshot.currentID == nil ? 0 : position,
                                    repeatMode: mode, originalOrder: unshuffled?.map(\.id))
    }

    public mutating func select(_ id: UUID) {
        guard snapshot.entries.contains(where: { $0.id == id }), advanceRevision() else { return }
        snapshot.currentID = id
        snapshot.position = 0
        selection = UUID()
        expireIncompatibleUndo()
    }
    public mutating func setPosition(_ position: Double) {
        snapshot.position = PlaybackPositionClock.secondsOrZero(position)
    }
    public mutating func append(_ tracks: [Track], next: Bool = false) {
        append(entries: tracks.map { QueueEntry(track: $0) }, next: next)
    }
    /// Append exact occurrences with their policies; collisions reject the whole edit.
    @discardableResult
    public mutating func append(entries additions: [QueueEntry], next: Bool = false,
                                selectedOriginals originals: [UUID: UUID] = [:]) -> Bool {
        guard acceptsAddition(additions, selectedOriginals: originals), advanceRevision() else { return false }
        remember()
        if !originals.isEmpty { selectedOriginals.merge(originals) { _, new in new } }
        let index = next ? (snapshot.entries.firstIndex { $0.id == snapshot.currentID }).map { $0 + 1 } ?? snapshot.entries.count : snapshot.entries.count
        snapshot.entries.insert(contentsOf: additions, at: index)
        if unshuffled != nil { unshuffled?.append(contentsOf: additions) }
        return true
    }
    func acceptsAddition(_ additions: [QueueEntry], selectedOriginals: [UUID: UUID] = [:]) -> Bool {
        guard Self.acceptsOriginals(selectedOriginals, for: additions) else { return false }
        let ids = Set(additions.map(\.id))
        guard !additions.isEmpty, ids.count == additions.count,
              ids.isDisjoint(with: Set(snapshot.entries.map(\.id))) else { return false }
        if !isPersonalQueue { return additions.allSatisfy { $0.listeningReference == nil } }
        guard !snapshot.entries.isEmpty, additions.allSatisfy({ $0.listeningReference != nil }) else { return false }
        return Self.validListeningReferences(snapshot.entries + additions)
    }
    public mutating func remove(_ id: UUID) {
        remove(Set([id]))
    }
    /// Removes selected occurrences as one undoable edit. Unknown IDs are ignored.
    /// Removing the current occurrence selects its first surviving follower, or no occurrence.
    /// Returns false without creating undo history when no queued occurrence was selected.
    @discardableResult
    public mutating func remove(_ entryIDs: Set<UUID>) -> Bool {
        guard snapshot.entries.contains(where: { entryIDs.contains($0.id) }), advanceRevision() else { return false }
        let currentIndex = snapshot.entries.firstIndex { $0.id == snapshot.currentID }
        let removesCurrent = snapshot.currentID.map(entryIDs.contains) ?? false
        let followingID = currentIndex.flatMap { index in
            snapshot.entries.dropFirst(index + 1).first { !entryIDs.contains($0.id) }?.id
        }
        remember()
        if !selectedOriginals.isEmpty {
            for id in entryIDs { selectedOriginals.removeValue(forKey: id) }
        }
        snapshot.entries.removeAll { entryIDs.contains($0.id) }
        unshuffled?.removeAll { entryIDs.contains($0.id) }
        if removesCurrent {
            snapshot.currentID = followingID
            snapshot.position = 0
        }
        return true
    }
    public mutating func move(_ id: UUID, before destination: UUID?) {
        guard id != destination, let index = snapshot.entries.firstIndex(where: { $0.id == id }), destination == nil || snapshot.entries.contains(where: { $0.id == destination }), advanceRevision() else { return }
        remember()
        let entry = snapshot.entries.remove(at: index)
        let target = snapshot.entries.firstIndex { $0.id == destination } ?? snapshot.entries.count
        snapshot.entries.insert(entry, at: target)
        unshuffled = nil
    }
    public mutating func setShuffled(_ enabled: Bool) {
        if enabled {
            guard unshuffled == nil, advanceRevision() else { return }
            remember(); unshuffled = snapshot.entries
            let selected = current
            snapshot.entries.removeAll { $0.id == selected?.id }
            snapshot.entries.shuffle()
            if let selected { snapshot.entries.insert(selected, at: 0) }
        } else if let order = unshuffled {
            guard advanceRevision() else { return }
            remember(); snapshot.entries = order; unshuffled = nil
        }
    }
    public func following(repeatMode: RepeatMode, automatic: Bool = false) -> UUID? {
        guard let index = snapshot.entries.firstIndex(where: { $0.id == snapshot.currentID }) else { return snapshot.entries.first?.id }
        if automatic && repeatMode == .one { return snapshot.currentID }
        if snapshot.entries.indices.contains(index + 1) { return snapshot.entries[index + 1].id }
        return repeatMode == .all ? snapshot.entries.first?.id : nil
    }
    public func preceding() -> UUID? {
        guard let index = snapshot.entries.firstIndex(where: { $0.id == snapshot.currentID }), index > 0 else { return snapshot.currentID }
        return snapshot.entries[index - 1].id
    }
    public mutating func undo() {
        guard !undoSnapshots.isEmpty, advanceRevision(), let previous = undoSnapshots.popLast() else { return }
        let active = current
        let activeOriginal = active.flatMap { selectedOriginalID(for: $0) }
        let position = snapshot.position
        snapshot = previous.snapshot
        unshuffled = previous.unshuffled
        selectedOriginals = previous.selectedOriginals
        // A pure order edit never seeks. After Next, completion or explicit
        // selection, restore the order around the same live occurrence.
        if let active, (previous.selection != selection || active.id == snapshot.currentID),
           snapshot.entries.contains(active), activeOriginal == selectedOriginalID(for: active) {
            snapshot.currentID = active.id
            snapshot.position = position
        }
        expireIncompatibleUndo()
    }
    private mutating func expireIncompatibleUndo() {
        guard let previous = undoSnapshots.last, previous.selection != selection else { return }
        // Advancing into a newly inserted occurrence makes this and older
        // snapshots incompatible. Never match by title, rating key or ID alone.
        guard let active = current, previous.snapshot.entries.contains(active),
              previous.selectedOriginals[active.id] == selectedOriginalID(for: active) else {
            undoSnapshots.removeAll()
            return
        }
    }
    /// The existing controller must unload a source when undo changes the selected occurrence's
    /// complete value, even when its UUID is unchanged. An unrelated order edit keeps that source.
    mutating func undoRequiringSourceRetirement() -> Bool {
        let previous = current
        let original = previous.flatMap { selectedOriginalID(for: $0) }
        undo()
        return previous != current || original != current.flatMap { selectedOriginalID(for: $0) }
    }
    private mutating func remember() {
        undoSnapshots.append(UndoState(snapshot: snapshot, unshuffled: unshuffled, selection: selection,
                                       selectedOriginals: selectedOriginals))
        if undoSnapshots.count > 30 { undoSnapshots.removeFirst() }
    }
    private mutating func advanceRevision() -> Bool {
        guard !isRevisionExhausted else { return false }
        revision += 1; revisionID = UUID()
        return true
    }
}

/// A policy decision only; it does not establish a sample-exact renderer.
public enum TransitionDecision: Equatable, Sendable {
    case preserveBoundary(reason: String)
    case overlap(seconds: Double)
}

/// Album continuity uses stable album identity, never guesses based on title text.
public enum TransitionPolicy {
    public static func preservesAlbumOrder(from: Track, to: Track) -> Bool {
        guard let album = from.albumID, album == to.albumID, !album.key.isEmpty,
              [from.id, to.id].allSatisfy({
                  $0.account == album.account && $0.server == album.server && $0.library == album.library
              }) else { return false }
        guard let first = from.trackNumber, let next = to.trackNumber,
              first > 0, next > 0, first < Int.max, next < Int.max else { return true }
        switch (from.discNumber, to.discNumber) {
        case (nil, nil):
            // Missing disc tags cannot rule out the start of a second disc.
            return next == first + 1 || next == 1 || next == first
        case let (a?, b?):
            guard a > 0, b > 0, a < Int.max, b < Int.max else { return true }
            if a == b { return next == first + 1 || next == first }
            return b == a + 1 && next == 1
        default:
            return true
        }
    }

    public static func decision(from: Track, to: Track, requestedOverlap: Double, respectAlbum: Bool = true, preparedSeconds: Double = 0, rendererSupportsOverlap: Bool = false) -> TransitionDecision {
        guard rendererSupportsOverlap else { return .preserveBoundary(reason: "Fade rendering is not yet qualified") }
        guard requestedOverlap.isFinite, preparedSeconds.isFinite, requestedOverlap > 0, preparedSeconds > 0 else { return .preserveBoundary(reason: "Next track is not prepared") }
        guard let outgoing = from.duration, let incoming = to.duration,
              outgoing.isFinite, outgoing > 0, incoming.isFinite, incoming > 0 else {
            return .preserveBoundary(reason: "Track duration is unknown")
        }
        guard from.id.account == to.id.account else { return .preserveBoundary(reason: "Listening profile changed") }
        if from.id == to.id { return .preserveBoundary(reason: "Recording repeated") }
        if respectAlbum && preservesAlbumOrder(from: from, to: to) {
            return .preserveBoundary(reason: "Album order preserved")
        }
        let duration = min(requestedOverlap, 12, preparedSeconds, outgoing / 2, incoming / 2)
        return duration > 0 ? .overlap(seconds: duration) : .preserveBoundary(reason: "Track duration is unknown")
    }
}
