import Foundation
import LibraryStore
import RevAMPedDomain

/// Stable catalogue identifiers, shared with the original App Intents projection.
enum MacMusicIdentity {
    static func mediaID(_ id: MediaID) -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        // MediaID contains only strings; encoding failure produces no eligible identifier.
        guard let data = try? encoder.encode(id) else { return "" }
        return data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

struct MacAlbum: Identifiable, Hashable {
    let id: MediaID
    let title: String
    let artist: String
    let year: Int?
    let tracks: [Track]

    /// Device and Plex albums use the same authored order in the library and
    /// Command Search. Encode the stable ID only for a genuine metadata tie.
    static func precedes(_ first: Track, _ second: Track) -> Bool {
        let firstDisc = first.discNumber ?? .max, secondDisc = second.discNumber ?? .max
        if firstDisc != secondDisc { return firstDisc < secondDisc }
        let firstTrack = first.trackNumber ?? .max, secondTrack = second.trackNumber ?? .max
        if firstTrack != secondTrack { return firstTrack < secondTrack }
        let comparison = first.title.localizedStandardCompare(second.title)
        if comparison != .orderedSame { return comparison == .orderedAscending }
        return MacMusicIdentity.mediaID(first.id) < MacMusicIdentity.mediaID(second.id)
    }

    static func grouped(_ tracks: [Track]) -> [MacAlbum] {
        Dictionary(grouping: tracks, by: { $0.albumID ?? $0.id }).map { id, members in
            let ordered = members.sorted(by: precedes)
            let first = ordered[0]
            return MacAlbum(id: id, title: first.album.isEmpty ? "Unknown album" : first.album,
                            artist: first.artist, year: first.year, tracks: ordered)
        }.sorted {
            let comparison = $0.title.localizedStandardCompare($1.title)
            if comparison != .orderedSame { return comparison == .orderedAscending }
            return MacMusicIdentity.mediaID($0.id) < MacMusicIdentity.mediaID($1.id)
        }
    }
}

/// Native menus can remain open while another window changes the queue, person or timer.
struct MacSleepTimerAdmission: Equatable, Sendable {
    let presentation: UUID
    let command: UUID
    let occurrence: UUID?
    let revision: UUID

    static func remainingLabel(_ seconds: Double) -> String? {
        guard seconds.isFinite, (0...86_400).contains(seconds) else { return nil }
        let whole = Int(seconds.rounded(.up))
        if whole >= 3_600 {
            return String(format: "%d:%02d:%02d", whole / 3_600, whole / 60 % 60, whole % 60)
        }
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

/// A menu may outlive its window's copy of a device playlist. Keep the
/// displayed order and occurrence IDs until the player's final queue check.
struct MacDevicePlaylistAdmission: Equatable, Sendable {
    let playlist: DevicePlaylist
    let session: UUID
    let occurrenceIDs: [UUID]
    let tracks: [Track]

    init?(_ snapshot: DevicePlaylistSnapshot, session: UUID, selecting ids: Set<UUID>?) {
        let playlist = snapshot.playlist
        do { try playlist.validate() } catch { return nil }
        guard !playlist.entries.isEmpty, playlist.entries.count == snapshot.entries.count else { return nil }
        var ordered: [UUID] = []
        var chosen: [Track] = []
        for (entry, resolved) in zip(playlist.entries, snapshot.entries) {
            guard entry.id == resolved.id, entry.recordingID == resolved.record.id else { return nil }
            if let ids, !ids.contains(entry.id) { continue }
            guard resolved.record.isPlayable, entry.recordingID.mediaID == resolved.record.track.id else { return nil }
            ordered.append(entry.id)
            chosen.append(resolved.record.track)
        }
        guard !ordered.isEmpty, ids == nil || ids?.count == ordered.count else { return nil }
        self.playlist = playlist
        self.session = session
        occurrenceIDs = ordered
        tracks = chosen
    }

    enum State { case ready, updating, changed }

    @MainActor static func state(of playlist: DevicePlaylist, session: UUID,
                                 in collection: MacDeviceCollectionModel) -> State {
        guard collection.librarySessionID == session, collection.playlist(playlist.id) == playlist else {
            return .changed
        }
        if collection.isLoading || collection.editingPlaylistID == playlist.id { return .updating }
        return .ready
    }

    @MainActor func state(in collection: MacDeviceCollectionModel) -> State {
        Self.state(of: playlist, session: session, in: collection)
    }

    func selection(presentation: UUID) -> MacQueueSelection {
        MacQueueSelection(tracks: tracks, policy: .automatic, presentation: presentation, devicePlaylist: self)
    }
}

/// Download intent travels with each occurrence, including a keyboard or context-menu action.
/// The playback resolver still has to acquire the exact retained file at playback time.
struct MacQueueSelection: Equatable, Sendable {
    let tracks: [Track]
    let policy: QueueEntryPlaybackPolicy
    let presentation: UUID
    var search: MacMusicSearchAdmission? = nil
    var playlist: MacLocalPlaylistAdmission? = nil
    var devicePlaylist: MacDevicePlaylistAdmission? = nil

    /// The same boundary applies to VoiceOver, menu, primary and keyboard
    /// actions. A captured downloaded-only policy never gets upgraded to a
    /// network-capable one if the retained inventory changes.
    @MainActor func accepts(scope: MacMusicSearchScope, ready: Set<MediaID>,
                            originals: [MediaID: Track], currentPlaylist: LocalPlaylist? = nil,
                            projection: DeviceMusicProjection? = nil,
                            deviceCollection: MacDeviceCollectionModel? = nil) -> Bool {
        guard presentation == scope.presentation, !tracks.isEmpty,
              search?.accepts(scope, policy: policy) != false else { return false }
        if let devicePlaylist {
            guard case let .device(library, session) = scope.access, devicePlaylist.session == session,
                  devicePlaylist.playlist.id.libraryID == library, devicePlaylist.tracks == tracks,
                  search == nil, playlist == nil, let deviceCollection,
                  devicePlaylist.state(in: deviceCollection) == .ready else { return false }
        }
        if let playlist {
            guard playlist.accepts(currentPlaylist), playlist.tracks == tracks else { return false }
        }
        switch scope.access {
        case .locked, .sample: return false
        case .device(let library, _):
            guard policy == .automatic, playlist == nil, let projection else { return false }
            return tracks.allSatisfy { projection.canPlay($0, in: library) }
        case .server(let person, _, _, let session):
            guard projection == nil, !person.isEmpty, tracks.allSatisfy({ $0.id.account == person }),
                  playlist == nil || playlist?.snapshot.account == person else { return false }
            if policy == .automatic { return !scope.requiresSavedOriginals }
            guard session != nil else { return false }
            return tracks.allSatisfy { track in
                guard ready.contains(track.id), let retained = originals[track.id] else { return false }
                return track.matchesRetainedOriginal(retained)
            }
        }
    }

    func entries(currentPresentation: UUID, retained: Set<MediaID>) -> [QueueEntry]? {
        guard presentation == currentPresentation, !tracks.isEmpty,
              policy == .automatic || tracks.allSatisfy({ retained.contains($0.id) }) else { return nil }
        return tracks.map { QueueEntry(track: $0, playbackPolicy: policy) }
    }
}

/// An accepted playback action can dismiss its own search window before the
/// player task runs. Validate the menu and filter at the user action, then
/// validate the same catalogue, playlist and files again at the player.
struct MacQueueDispatch: Sendable {
    let entries: [QueueEntry]
    let playlist: LocalPlaylist?
    private let scope: MacMusicSearchScope
    private let choice: MacQueueSelection
    var devicePlaylist: MacDevicePlaylistAdmission? { choice.devicePlaylist }
    private let generation: UUID?

    @MainActor init?(_ selection: MacQueueSelection, scope: MacMusicSearchScope,
                     ready: Set<MediaID>, originals: [MediaID: Track], currentPlaylist: LocalPlaylist?,
                     projection: DeviceMusicProjection? = nil, deviceCollection: MacDeviceCollectionModel? = nil) {
        guard selection.accepts(scope: scope, ready: ready, originals: originals, currentPlaylist: currentPlaylist,
                                projection: projection, deviceCollection: deviceCollection),
              let entries = selection.entries(currentPresentation: scope.presentation, retained: ready) else { return nil }
        self.entries = entries
        self.playlist = selection.playlist?.snapshot
        self.scope = scope
        generation = projection?.generation
        self.choice = MacQueueSelection(tracks: selection.tracks, policy: selection.policy,
                                        presentation: selection.presentation, devicePlaylist: selection.devicePlaylist)
    }

    @MainActor func accepts(scope: MacMusicSearchScope, ready: Set<MediaID>, originals: [MediaID: Track],
                            currentPlaylist: LocalPlaylist?, projection: DeviceMusicProjection? = nil,
                            deviceCollection: MacDeviceCollectionModel? = nil) -> Bool {
        self.scope == scope && playlist == currentPlaylist && generation == projection?.generation &&
            choice.accepts(scope: scope, ready: ready, originals: originals, projection: projection,
                           deviceCollection: deviceCollection)
    }
}

/// Stable, exact lookups for the selected registry. An ambiguous record cannot
/// authorize a playback command, even when duplicate rows look identical.
func macUniqueMediaIndex<Value>(_ values: [Value], id: (Value) -> MediaID) -> [MediaID: Value] {
    var index: [MediaID: Value] = [:]
    var ambiguous = Set<MediaID>()
    for value in values {
        let key = id(value)
        guard !ambiguous.contains(key) else { continue }
        if index.updateValue(value, forKey: key) != nil {
            ambiguous.insert(key)
            index.removeValue(forKey: key)
        }
    }
    return index
}

extension DeviceMusicProjection {
    /// A recording key alone cannot admit an older title, original or
    /// inspected format when the registered track has already changed.
    func canPlay(_ track: Track, in library: DeviceLibraryID) -> Bool {
        libraryID == library && playableTrack(for: track.id) == track
    }
}

/// Replies to an explicit album action. Filtering walks the original occurrence
/// sequence once. The index is a membership check, never a playback order.
struct MacAlbumPlayback: Equatable, Sendable {
    enum Source {
        case projected(DeviceMusicProjection)
        case device(DeviceLibraryID, records: [MediaID: LocalMusicRecord])
        case library(MacListeningSource, originals: [MediaID: Track])
        case saved(personID: String, originals: [MediaID: Track])
        case unavailable(QueueEntryPlaybackPolicy)
    }

    let selection: MacQueueSelection
    let totalCount: Int
    let isAuthorized: Bool
    var availableCount: Int { selection.tracks.count }
    var missingCount: Int { totalCount - availableCount }
    var canPlay: Bool { isAuthorized && availableCount > 0 }
    var isPartial: Bool { canPlay && missingCount > 0 }

    init(_ tracks: [Track], source: Source, presentation: UUID, search: MacMusicSearchAdmission? = nil) {
        totalCount = tracks.count
        let policy: QueueEntryPlaybackPolicy
        let available: [Track]
        switch source {
        case .unavailable(let blockedPolicy):
            policy = blockedPolicy
            isAuthorized = false
            available = []
        case .projected(let projection):
            policy = .automatic
            isAuthorized = tracks.allSatisfy { projection.record(for: $0.id)?.track == $0 }
            available = isAuthorized ? tracks.filter { projection.canPlay($0, in: projection.libraryID) } : []
        case let .device(library, records):
            policy = .automatic
            isAuthorized = tracks.allSatisfy { track in
                guard let record = records[track.id] else { return false }
                return record.id.libraryID == library && record.isValid && record.availability != .removed &&
                    record.track == track
            }
            available = isAuthorized ? tracks.filter { records[$0.id]?.isPlayable == true } : []
        case let .library(source, originals):
            policy = .automatic
            isAuthorized = tracks.allSatisfy { source.plexRecording(for: $0.id) != nil }
            available = isAuthorized ? tracks.filter { track in
                if !track.parts.isEmpty { return true }
                guard let retained = originals[track.id] else { return false }
                return track.matchesRetainedOriginal(retained)
            } : []
        case let .saved(person, originals):
            policy = .downloadedOnly
            isAuthorized = !person.isEmpty && tracks.allSatisfy { $0.id.account == person }
            available = isAuthorized ? tracks.filter { track in
                guard let retained = originals[track.id] else { return false }
                return track.matchesRetainedOriginal(retained)
            } : []
        }
        selection = .init(tracks: available, policy: policy, presentation: presentation, search: search)
    }
}

enum MacTime {
    static func string(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "—" }
        let value = Int(seconds)
        return "\(value / 60):\(String(format: "%02d", value % 60))"
    }
}

/// A selection can restart the same occurrence. Compare each callback's
/// captured context with the live queue before touching a replacement drag.
struct MacPlaybackScrub: Sendable {
    struct Context: Hashable, Sendable {
        let occurrence: UUID
        let revision: UUID
    }
    private var editing: Context?
    private var position: Double?

    mutating func begin(from sender: Context?, current: Context?, position: Double) {
        guard let sender, sender == current else { return }
        editing = sender
        self.position = position.isFinite ? max(0, position) : 0
    }

    // Discard the remaining pointer updates until this drag ends.
    mutating func cancelDrag() { position = nil }

    func display(current: Context?, live: Double, duration: Double) -> Double {
        let shown = editing == current ? position ?? live : live
        guard shown.isFinite, duration.isFinite, duration > 0 else { return 0 }
        return min(max(shown, 0), duration)
    }

    /// A keyboard or accessibility adjustment has no pointer-edit lifetime.
    mutating func update(_ value: Double, from sender: Context?, current: Context?, duration: Double) -> Double? {
        guard let sender, sender == current, value.isFinite, duration.isFinite, duration > 0 else { return nil }
        let clamped = min(max(0, value), duration)
        if editing != sender { return clamped }
        if position != nil { position = clamped }
        return nil
    }

    mutating func end(from sender: Context?, current: Context?, duration: Double) -> Double? {
        guard let sender, sender == current, editing == sender else { return nil }
        defer { self = .init() }
        guard let position, duration.isFinite, duration > 0 else { return nil }
        return min(position, duration)
    }
}

struct MacQueuePositions: Sendable {
    struct Position: Equatable, Sendable {
        let number: Int
        let total: Int
    }

    private let total: Int
    private let numbers: [UUID: Int]

    init(_ entries: [QueueEntry]) {
        total = entries.count
        var map: [UUID: Int] = [:]
        for (offset, entry) in entries.enumerated() {
            // Never give two rows with a corrupted occurrence ID one spoken position.
            map[entry.id] = map[entry.id] == nil ? offset + 1 : 0
        }
        numbers = map
    }

    subscript(id: UUID) -> Position? {
        guard let number = numbers[id], number > 0 else { return nil }
        return .init(number: number, total: total)
    }
}

/// Native Layout supplies measured text and control sizes. The pure placement
/// rules can also be exercised using large synthetic sizes in a cloud test.
struct MacPlayerLayoutPlan: Equatable, Sendable {
    let size: CGSize
    let frames: [CGRect]

    static func actions(width: CGFloat?, controls: [CGSize]) -> Self {
        let gap: CGFloat = 12, rowGap: CGFloat = 8
        let natural = controls.reduce(0) { $0 + $1.width } + CGFloat(max(controls.count - 1, 0)) * gap
        let usable = max(1, width.flatMap { $0.isFinite ? $0 : nil } ?? natural)
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for control in controls {
            let w = min(usable, control.width)
            if x > 0, x + w > usable {
                y += rowHeight + rowGap
                rowHeight = 0
                x = 0
            }
            frames.append(.init(x: x, y: y, width: w, height: control.height))
            x += w + gap
            rowHeight = max(rowHeight, control.height)
        }
        return .init(size: .init(width: usable, height: y + rowHeight), frames: frames)
    }

    static func timeline(width: CGFloat?, controls: [CGSize]) -> Self {
        guard controls.count == 3 else { return .init(size: .zero, frames: []) }
        let elapsed = controls[0], slider = controls[1], total = controls[2]
        let column = max(elapsed.width, total.width)
        let line = max(elapsed.height, total.height)
        let gap: CGFloat = 7, minimumTrack: CGFloat = 104
        let natural = column * 2 + gap * 2 + max(minimumTrack, slider.width)
        let usable = max(column, width.flatMap { $0.isFinite ? $0 : nil } ?? natural)
        let trackWidth = usable - column * 2 - gap * 2
        if trackWidth >= minimumTrack {
            let height = max(line, slider.height)
            return .init(size: .init(width: usable, height: height), frames: [
                .init(x: column - elapsed.width, y: (height - elapsed.height) / 2, width: elapsed.width, height: elapsed.height),
                .init(x: column + gap, y: (height - slider.height) / 2, width: trackWidth, height: slider.height),
                .init(x: usable - column, y: (height - total.height) / 2, width: total.width, height: total.height)
            ])
        }
        let secondLine = usable < column * 2 + gap
        let totalY = secondLine ? line + 3 : 0
        let sliderY = totalY + line + 3
        return .init(size: .init(width: usable, height: sliderY + slider.height), frames: [
            .init(origin: .zero, size: elapsed),
            .init(x: 0, y: sliderY, width: usable, height: slider.height),
            .init(x: usable - total.width, y: totalY, width: total.width, height: total.height)
        ])
    }
}

/// The native List can clear its selection after an asynchronous delete. Restore
/// the closest visible neighbour only if this exact edit completed unchanged.
struct MacQueueRemovalFocus: Sendable {
    private let removed: Set<UUID>
    private let survivors: [UUID]
    private let replacement: UUID

    init?(visible: [UUID], removing: Set<UUID>) {
        guard !removing.isEmpty, removing.isSubset(of: Set(visible)),
              let first = visible.firstIndex(where: removing.contains) else { return nil }
        let remaining = visible.filter { !removing.contains($0) }
        guard !remaining.isEmpty else { return nil }
        removed = removing
        survivors = remaining
        replacement = remaining[min(first, remaining.count - 1)]
    }

    func restoredID(visible: [UUID], selection: Set<UUID>) -> UUID? {
        guard visible == survivors, selection.isSubset(of: removed) else { return nil }
        return replacement
    }
}

/// One explicit disclosure owns a single measurement. A second expansion of
/// the same prepared head must never adopt the first request's late result.
struct MacOpeningInspection: Sendable {
    struct Key: Hashable, Sendable {
        let presentation: UUID
        let occurrence: UUID
        let receipt: UUID
    }
    struct Request: Equatable, Sendable {
        let id = UUID()
        let key: Key
    }
    struct Reading: Equatable, Sendable {
        let receipt: UUID
        let seconds: Double
        let samplePeakDBFS: Double?
        let rmsDBFS: Double?
        var isValid: Bool {
            seconds.isFinite && seconds > 0 && samplePeakDBFS?.isFinite != false && rmsDBFS?.isFinite != false
        }

        static func level(_ value: Double?) -> String {
            guard let value else { return "Silence" }
            guard value.isFinite else { return "Unavailable" }
            return "\(value.formatted(.number.precision(.fractionLength(1)))) dBFS"
        }
    }
    private(set) var request: Request?
    private(set) var reading: Reading?
    private(set) var isLoading = false

    mutating func setExpanded(_ value: Bool, for key: Key) {
        guard value else { self = .init(); return }
        guard request?.key != key else { return }
        request = Request(key: key)
        isLoading = true
        reading = nil
    }

    mutating func finish(_ result: Reading?, for owner: Request, current: Key?) {
        guard request == owner, isLoading else { return }
        guard current == owner.key else { self = .init(); return }
        isLoading = false
        guard let result, result.receipt == owner.key.receipt, result.isValid else { return }
        reading = result
    }
}

/// Inline file facts share the same positive metadata rules as the player.
/// A stored measurement belongs only to its exact retained part.
struct MacSongLabels: Equatable, Sendable {
    enum Origin: String, Sendable { case device = "File", saved = "Saved file", library = "Source" }
    let facts: MusicLabels
    let origin: Origin

    /// Only an admitted personal occurrence supplies its inspected source
    /// here. Imported tracks have no Plex part from which to infer quality.
    init(source: AudioQuality?, origin: Origin, track: Track, preferences: MusicLabelPreferences, locale: Locale) {
        self.origin = origin
        facts = preferences.labels(advisory: track.advisory, source: source, locale: locale)
    }

    init(track: Track, preferences: MusicLabelPreferences, locale: Locale, device: LocalMusicRecord? = nil,
         saved: OfflineTrack? = nil) {
        let quality: AudioQuality?
        if let device {
            origin = .device
            quality = device.isValid && device.track == track ? device.sourceFormat : nil
        } else if let saved, track.matchesRetainedOriginal(saved.track, bytes: saved.bytes) {
            origin = .saved
            quality = saved.storedAudioQuality
        } else {
            origin = .library
            quality = track.parts.first?.quality
        }
        facts = preferences.labels(advisory: track.advisory, source: quality, locale: locale)
    }

    var line: String {
        [facts.explicit ? "Explicit" : nil, facts.sourceText.map { "\(origin.rawValue) · \($0)" }]
            .compactMap { $0 }.joined(separator: "  ·  ")
    }
}
