import Foundation
import RevAMPedDomain

/// One sleep policy for the current player, shared by completion and prefetch.
/// A pass contains immutable, scoped recording occurrences in the order at arm.
/// A later insert, rewind, shuffle or Repeat All wrap cannot extend that pass.
public struct PlaybackSleepTimer: Sendable {
    public enum Mode: String, Sendable { case off, duration, endOfTrack, endOfAlbum }
    public private(set) var mode: Mode = .off
    public private(set) var revision = UUID()
    public private(set) var targetOccurrenceID: UUID?
    private(set) var deadline: ContinuousClock.Instant?
    public var isActive: Bool { mode != .off }

    private struct Occurrence: Sendable {
        let position: Int
        let recording: MediaID
        let policy: QueueEntryPlaybackPolicy
        func matches(_ entry: QueueEntry) -> Bool {
            entry.track.id == recording && entry.playbackPolicy == policy
        }
    }

    private var pass: [UUID: Occurrence] = [:]
    private var album: MediaID?
    private var lower = 0
    private var upper = 0
    public init() {}

    public func remainingSeconds(at now: ContinuousClock.Instant = .now) -> Double? {
        guard let deadline else { return nil }
        let interval = now.duration(to: deadline).components
        return max(0, Double(interval.seconds) + Double(interval.attoseconds) / 1e18)
    }

    /// Invalid input and stale controls have no effect, including on an older timer.
    @discardableResult
    mutating func configure(queue: PlaybackQueue, seconds: Double? = nil, endOfTrack: Bool = false,
                            endOfAlbum: Bool = false, expectedRevision: UUID? = nil,
                            now: ContinuousClock.Instant = .now) -> Bool {
        guard expectedRevision == nil || revision == expectedRevision else { return false }
        var next = Self()
        if let seconds {
            guard seconds.isFinite, seconds > 0, !endOfTrack, !endOfAlbum else { return false }
            next.mode = .duration
            next.deadline = now.advanced(by: .seconds(min(seconds, 86_400)))
        } else if endOfTrack || endOfAlbum {
            guard endOfTrack != endOfAlbum, let current = queue.current,
                  let index = queue.snapshot.entries.firstIndex(where: { $0.id == current.id }) else { return false }
            next.mode = endOfTrack ? .endOfTrack : .endOfAlbum
            next.album = current.track.albumID
            for (position, entry) in queue.snapshot.entries[index...].enumerated() {
                guard position == 0 || (endOfAlbum && next.containsSameAlbum(entry, as: current)) else { break }
                guard next.pass[entry.id] == nil else { return false }
                next.pass[entry.id] = Occurrence(position: position, recording: entry.track.id, policy: entry.playbackPolicy)
                next.targetOccurrenceID = entry.id
                next.upper = position
            }
        }
        self = next
        return true
    }

    private func containsSameAlbum(_ candidate: QueueEntry, as current: QueueEntry) -> Bool {
        guard let album, candidate.track.albumID == album, current.track.albumID == album else { return false }
        return [candidate.track.id, current.track.id].allSatisfy {
            $0.account == album.account && $0.server == album.server && $0.library == album.library
        }
    }

    /// Changes can shorten the pass. An explicit replacement or a manual selection
    /// outside the pass cancels a boundary stop. Elapsed-duration stops survive edits.
    mutating func reconcile(_ queue: PlaybackQueue, replacing: Bool = false) {
        guard mode == .endOfAlbum || mode == .endOfTrack else { return }
        guard !replacing, let current = queue.current, let origin = pass[current.id],
              origin.matches(current), (lower...upper).contains(origin.position),
              let index = queue.snapshot.entries.firstIndex(where: { $0.id == current.id }) else {
            self = Self()
            return
        }
        var target = current.id
        var last = origin.position
        for entry in queue.snapshot.entries.dropFirst(index + 1) {
            guard mode == .endOfAlbum, containsSameAlbum(entry, as: current),
                  let next = pass[entry.id], next.matches(entry),
                  next.position > last, next.position <= upper else { break }
            target = entry.id
            last = next.position
        }
        if lower != origin.position || upper != last || targetOccurrenceID != target {
            revision = UUID()
            lower = origin.position
            upper = last
            targetOccurrenceID = target
        }
    }

    enum Action: Equatable, Sendable { case sleep, finish, advance(UUID) }

    /// Repeat One yields to one contiguous album pass. Repeat All never wraps
    /// through its start. The listener's actual repeat preference is preserved.
    func action(in queue: PlaybackQueue, repeatMode: RepeatMode,
                now: ContinuousClock.Instant = .now) -> Action {
        if let deadline, now >= deadline { return .sleep }
        if mode == .endOfTrack { return .sleep }
        if mode == .endOfAlbum {
            guard let current = queue.current, current.id != targetOccurrenceID,
                  let origin = pass[current.id], origin.matches(current), origin.position >= lower,
                  let nextID = queue.following(repeatMode: .off),
                  let incoming = queue.snapshot.entries.first(where: { $0.id == nextID }),
                  containsSameAlbum(incoming, as: current),
                  let next = pass[nextID], next.matches(incoming),
                  next.position > origin.position, next.position <= upper else { return .sleep }
            return .advance(nextID)
        }
        if let next = queue.following(repeatMode: repeatMode, automatic: true) { return .advance(next) }
        return .finish
    }
}
