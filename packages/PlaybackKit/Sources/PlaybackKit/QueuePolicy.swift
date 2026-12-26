import Foundation
import RevAMPedDomain

/// Repetition applies to occurrences, including repeated copies of a song.
public enum RepeatMode: String, Codable, Sendable, CaseIterable { case off, one, all }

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
    }
    private var undoSnapshots: [UndoState] = []
    private var unshuffled: [QueueEntry]?
    public var canUndo: Bool { !undoSnapshots.isEmpty }
    /// Shuffle remains recoverable while its canonical occurrence order is retained.
    public var isShuffled: Bool { unshuffled != nil }
    public var current: QueueEntry? { snapshot.entries.first { $0.id == snapshot.currentID } }
    public init(snapshot: QueueSnapshot = .init()) {
        self.snapshot = snapshot
        if !snapshot.entries.contains(where: { $0.id == snapshot.currentID }) { self.snapshot.currentID = nil }
        self.snapshot.position = snapshot.position.isFinite ? max(0, snapshot.position) : 0
    }
    /// Finite clock-boundary fixture; ordinary callers always start with the public initializer.
    init(snapshot: QueueSnapshot = .init(), initialRevision: UInt64) {
        self.init(snapshot: snapshot)
        revision = initialRevision
    }
    /// Restoring replaces history/shuffle exactly as a fresh queue did, while retaining the live clock.
    @discardableResult
    public mutating func restore(_ restored: QueueSnapshot) -> Bool {
        guard advanceRevision() else { return false }
        snapshot = Self(snapshot: restored).snapshot
        undoSnapshots.removeAll(); unshuffled = nil
        return true
    }
    /// Privacy clearing always erases metadata, even at exhaustion. The exhausted clock stays invalid.
    public mutating func clear() {
        if !advanceRevision() { revisionID = UUID() }
        snapshot = .init(); undoSnapshots.removeAll(); unshuffled = nil
    }
    public mutating func replace(tracks: [Track], startingAt: MediaID?) {
        let entries = tracks.map { QueueEntry(track: $0) }
        replace(entries: entries, startingAt: entries.first(where: { $0.track.id == startingAt })?.id)
    }
    /// Preserve caller occurrence IDs/policies. Duplicate IDs or an unknown explicit start reject
    /// the complete replacement without modifying order, position or undo history.
    @discardableResult
    public mutating func replace(entries: [QueueEntry], startingAt: UUID? = nil) -> Bool {
        guard Self.acceptsReplacement(entries, startingAt: startingAt), advanceRevision() else { return false }
        remember()
        snapshot = .init(entries: entries, currentID: startingAt ?? entries.first?.id)
        unshuffled = nil
        return true
    }
    static func acceptsReplacement(_ entries: [QueueEntry], startingAt: UUID?) -> Bool {
        let ids = Set(entries.map(\.id))
        return ids.count == entries.count && (startingAt == nil || startingAt.map(ids.contains) == true)
    }
    public mutating func select(_ id: UUID) {
        guard snapshot.entries.contains(where: { $0.id == id }), advanceRevision() else { return }
        snapshot.currentID = id; snapshot.position = 0
    }
    public mutating func setPosition(_ position: Double) { snapshot.position = position.isFinite ? max(0, position) : 0 }
    public mutating func append(_ tracks: [Track], next: Bool = false) {
        append(entries: tracks.map { QueueEntry(track: $0) }, next: next)
    }
    /// Append exact occurrences with their policies; collisions reject the whole edit.
    @discardableResult
    public mutating func append(entries additions: [QueueEntry], next: Bool = false) -> Bool {
        guard acceptsAddition(additions), advanceRevision() else { return false }
        remember()
        let index = next ? (snapshot.entries.firstIndex { $0.id == snapshot.currentID }).map { $0 + 1 } ?? snapshot.entries.count : snapshot.entries.count
        snapshot.entries.insert(contentsOf: additions, at: index)
        if unshuffled != nil { unshuffled?.append(contentsOf: additions) }
        return true
    }
    func acceptsAddition(_ additions: [QueueEntry]) -> Bool {
        let ids = Set(additions.map(\.id))
        return !additions.isEmpty && ids.count == additions.count
            && ids.isDisjoint(with: Set(snapshot.entries.map(\.id)))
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
        snapshot = previous.snapshot; unshuffled = previous.unshuffled
    }
    /// The existing controller must unload a source when undo changes the selected occurrence's
    /// complete value, even when its UUID is unchanged. An unrelated order edit keeps that source.
    mutating func undoRequiringSourceRetirement() -> Bool {
        let previous = current
        undo()
        return previous != current
    }
    private mutating func remember() {
        undoSnapshots.append(UndoState(snapshot: snapshot, unshuffled: unshuffled))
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
    public static func decision(from: Track, to: Track, requestedOverlap: Double, respectAlbum: Bool = true, preparedSeconds: Double = 0, rendererSupportsOverlap: Bool = false) -> TransitionDecision {
        guard rendererSupportsOverlap else { return .preserveBoundary(reason: "Fade rendering is not yet qualified") }
        if respectAlbum, let album = from.albumID, album == to.albumID {
            let sameDisc = from.discNumber == to.discNumber
            let consecutive = from.trackNumber.flatMap { n in to.trackNumber.map { $0 == n + 1 } } ?? true
            let nextDisc = from.discNumber.flatMap { d in to.discNumber.map { $0 == d + 1 && to.trackNumber == 1 } } ?? false
            if (sameDisc && consecutive) || nextDisc || from.trackNumber == nil || to.trackNumber == nil {
                return .preserveBoundary(reason: "Album order preserved")
            }
        }
        guard requestedOverlap.isFinite, preparedSeconds.isFinite, requestedOverlap > 0, preparedSeconds > 0 else { return .preserveBoundary(reason: "Next track is not prepared") }
        let duration = min(requestedOverlap, 12, preparedSeconds, (from.duration ?? 0) / 2, (to.duration ?? 0) / 2)
        return duration > 0 ? .overlap(seconds: duration) : .preserveBoundary(reason: "Track duration is unknown")
    }
}
