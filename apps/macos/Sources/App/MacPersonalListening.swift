import Foundation
import LibraryStore
import Observation
import RevAMPedDomain

/// The existing command fence covers user intent. The controller revision
/// additionally catches automatic advancement and reorder-then-undo.
struct MacPersonalQueueStamp: Equatable, Sendable {
    let command: UUID
    let revision: UUID
}

/// Capture the actual invocation before scheduling an asynchronous control.
/// Ordering, automatic advancement, restore and undo all rotate the revision.
struct MacQueueCommand: Equatable, Sendable {
    let presentation: UUID
    let stamp: MacPersonalQueueStamp
    let binding: UUID?
    let occurrence: UUID?
}

struct MacPersonalRequest: Identifiable, Sendable {
    let id = UUID()
    let window: UUID
    let command: PersonalPlaylistCommand
    var stamp: MacPersonalQueueStamp
    var resolvingConflict = false
    var restoresPaused: Bool { command.restoreRevision != nil }
}

/// A draft occurrence has its own lifetime even when two adjacent titles,
/// references and original files are identical.
struct MacPersonalDraft: Sendable {
    struct Item: Identifiable, Sendable {
        let id = UUID()
        let song: ListeningCandidate
    }

    private(set) var items: [Item] = []
    var count: Int { items.count }
    var isEmpty: Bool { items.isEmpty }
    var references: [ListeningRecordingReference] { items.map { $0.song.reference } }

    mutating func append(_ song: ListeningCandidate) { items.append(Item(song: song)) }
    mutating func undoLastAdd() { _ = items.popLast() }

    /// Prefer the next row and otherwise keep focus at the last survivor.
    mutating func remove(_ id: UUID) -> UUID? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        items.remove(at: index)
        return items.indices.contains(index) ? items[index].id : items.last?.id
    }
}

struct MacPersonalFilter: Equatable, Sendable {
    let visit: UUID
    let revision: UUID?
    let query: String
    let ready: Bool
}

struct MacPersonalEditorTicket: Identifiable, Sendable {
    enum Mode: Equatable, Sendable { case create, append, rename }
    let id = UUID()
    let command: PersonalPlaylistCommand
    let mode: Mode
    let requiresUpgrade: Bool

    var capacity: Int {
        max(0, ListeningOccurrence.maximumCount - (mode == .append ? command.list?.count ?? 0 : 0))
    }

    func action(title: String, references: [ListeningRecordingReference], confirmed: Bool) -> PersonalPlaylists.Action? {
        guard command.occurrence == nil, command.restoreRevision == nil, references.count <= capacity else { return nil }
        switch mode {
        case .create:
            guard command.list == nil, confirmed == requiresUpgrade,
                  let name = try? ListeningCollectionSummary.normalizedTitle(title) else { return nil }
            return .create(title: name, references: references, allowUpgrade: requiresUpgrade && confirmed)
        case .append:
            guard command.list != nil, !references.isEmpty, !requiresUpgrade, !confirmed else { return nil }
            return .change(.append(references))
        case .rename:
            guard let list = command.list, references.isEmpty, !requiresUpgrade, !confirmed,
                  let name = try? ListeningCollectionSummary.normalizedTitle(title), name != list.title else { return nil }
            return .change(.rename(name))
        }
    }
}

struct MacPersonalCopy: Identifiable, Sendable {
    let id = UUID()
    let command: PersonalPlaylistCommand
    let stamp: MacPersonalQueueStamp
    let binding: MacPersonalPlayback
    let entries: [QueueEntry]
    let occurrence: UUID?
}

struct MacPersonalPlayback: Equatable, Sendable {
    let id = UUID()
    let context: PersonalPlaylistContext
    let access: ListeningAccess
    let storage: ObjectIdentifier

    func includes(_ entry: QueueEntry) -> Bool {
        guard let reference = entry.listeningReference, entry.playbackPolicy == .downloadedOnly,
              access.includes(context.owner), access.includes(reference.recordingID) else { return false }
        return reference.representsRetainedEdition(of: entry.track)
    }
}

struct MacPersonalPlan: Sendable {
    let request: MacPersonalRequest
    let playback: MacPersonalPlayback
    let session: ListeningSession
    let tracks: [Track]
    let recordings: [ListeningRecordingID: ListeningCandidate]

    /// The live playhead may have progressed since the last durable save.
    /// Keep that newer position only when every captured occurrence and
    /// ordering choice still belongs to this exact saved session.
    func sessionToInstall(personal: Bool,
                          capture: (ListeningCollectionOwner) throws -> ListeningSession) -> ListeningSession? {
        guard personal && request.restoresPaused else { return session }
        guard let live = try? capture(session.owner), live.owner == session.owner,
              live.entries == session.entries, live.currentID == session.currentID,
              live.originalOrder == session.originalOrder, live.repeatMode == session.repeatMode else { return nil }
        return live
    }

    @concurrent static func checked(_ selection: ListeningSelection, request: MacPersonalRequest,
                                    playback: MacPersonalPlayback) async throws -> Self {
        try Task.checkCancellation()
        let session = selection.session
        guard session.owner == request.command.context.owner,
              playback.context == request.command.context,
              selection.recordings.count == session.entries.count,
              !selection.recordings.isEmpty else { throw ListeningCollectionError.incomplete }
        var byID: [ListeningRecordingID: ListeningCandidate] = [:]
        for (index, pair) in zip(session.entries, selection.recordings).enumerated() {
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            guard pair.0.reference == pair.1.reference, playback.access.includes(pair.1.id),
                  pair.1.reference.representsRetainedEdition(of: pair.1.track) else {
                throw ListeningCollectionError.incomplete
            }
            if let known = byID[pair.1.id], known != pair.1 { throw ListeningCollectionError.stale }
            byID[pair.1.id] = pair.1
        }
        let tracks = selection.recordings.map(\.track)
        _ = try session.snapshot(matching: tracks)
        return Self(request: request, playback: playback, session: session, tracks: tracks, recordings: byID)
    }
}

enum MacPersonalOrigin: String, CaseIterable, Sendable {
    case all = "All songs"
    case imported = "Imported"
    case retained = "Saved originals"

    func includes(_ id: ListeningRecordingID) -> Bool {
        switch (self, id) {
        case (.all, _), (.imported, .device), (.retained, .plex): true
        default: false
        }
    }
    @concurrent func matches(_ candidates: [ListeningCandidate], query: String, limit: Int = 100, offset: Int = 0) async -> [ListeningCandidate] {
        if self == .all { return await PersonalPlaylists.matches(candidates, query: query, limit: limit, offset: offset) }
        var scoped: [ListeningCandidate] = []
        for (index, value) in candidates.enumerated() {
            if index.isMultiple(of: 128), Task.isCancelled { return [] }
            if includes(value.id) { scoped.append(value) }
        }
        return await PersonalPlaylists.matches(scoped, query: query, limit: limit, offset: offset)
    }

    static func name(_ id: ListeningRecordingID) -> String {
        switch id {
        case .device: "Imported"
        case .plex: "Saved original"
        }
    }
}

/// Search only the source tags that the current access can see. A missing
/// title's filename remains a display fallback. Never deduplicate rows.
struct MacPersonalRow: Identifiable, Sendable {
    let number: Int
    let row: ListeningRow
    let quality: AudioQuality?
    var id: UUID { row.id }

    var unavailable: String {
        switch row.availability {
        case .locked: "Outside the selected library"
        case .missing: "Original missing"
        case .removed: "Removed from this device"
        case .unknownVersion: "Recording changed"
        case .unsupported: "Unsupported format"
        case .needsOriginal: "Original required"
        case .ready: "Song unavailable"
        }
    }

    @concurrent static func filtered(_ snapshot: ListeningCollectionSnapshot,
                                     candidates: [ListeningCandidate], query: String) async -> [Self] {
        let parsed = MusicSearchQuery(query)
        guard !parsed.isTooLong else { return [] }
        var inspected: [ListeningRecordingReference: ListeningCandidate] = [:]
        for (offset, value) in candidates.enumerated() {
            if offset.isMultiple(of: 128), Task.isCancelled { return [] }
            inspected[value.reference] = value
        }
        var result: [Self] = []
        for (offset, row) in snapshot.rows.enumerated() {
            if offset.isMultiple(of: 128), Task.isCancelled { return [] }
            let match = row.reference.flatMap { inspected[$0] }.flatMap { $0.track == row.track ? $0 : nil }
            if !parsed.isEmpty {
                guard let value = match,
                      parsed.matches(value.track, quality: value.quality, excludingDisplayTitle: !value.hasTaggedTitle)
                else { continue }
            }
            result.append(Self(number: offset + 1, row: row, quality: match?.quality))
        }
        return result
    }

    static func move(_ row: UUID, offset: Int, in snapshot: ListeningCollectionSnapshot) -> ListeningEdit? {
        guard offset == -1 || offset == 1, let index = snapshot.rows.firstIndex(where: { $0.id == row }),
              snapshot.rows.indices.contains(index + offset) else { return nil }
        let anchor = offset < 0 ? index - 1 : index + 2
        return .move(row, before: snapshot.rows.indices.contains(anchor) ? snapshot.rows[anchor].id : nil)
    }
}

/// Owned once by the application model. Navigating away retires commands
/// and picker contents. A playing queue keeps its access and private writer
/// until its actual library, listener or store retires.
@MainActor @Observable
final class MacPersonalListening {
    let lists = PersonalPlaylists()
    private(set) var epoch = UUID()
    private(set) var window: UUID?
    private(set) var editorWindow: UUID?
    private(set) var active: MacPersonalPlayback?
    private(set) var saveError = false
    private var recordings: [ListeningRecordingID: ListeningCandidate] = [:]
    @ObservationIgnored private var preserveOrdinaryQueue = false
    @ObservationIgnored private var capturedRequest: UUID?
    @ObservationIgnored private var reservedStamp: MacPersonalQueueStamp?
    @ObservationIgnored private var lastPreparation: UUID?
    @ObservationIgnored private var lastOpen: UUID?
    @ObservationIgnored private var storage: ObjectIdentifier?

    /// A selected account string is insufficient. Only the existing
    /// authenticated profile flow supplies the verified principal.
    func context(verified principal: PlexListeningPrincipal?, authorization: String?, person: String?,
                 profile: String?, server: String?, library: String?, presentation: UUID,
                 allowed: Bool) -> PersonalPlaylistContext? {
        guard allowed, let principal, let authorization, let person, let profile,
              principal.bootstrapAccountID.utf8.elementsEqual(authorization.utf8),
              principal.personID.utf8.elementsEqual(person.utf8),
              principal.personID.utf8.elementsEqual(profile.utf8), let server, let library else { return nil }
        let selected = PlexLibraryScope(account: person, server: server, library: library)
        guard (try? ListeningAccess(verified: principal, selected: selected)) != nil else { return nil }
        return .init(presentationID: presentation, profileID: epoch, principal: principal, library: selected)
    }

    func open(_ current: PersonalPlaylistContext, in store: LibraryStore, window id: UUID,
              refresh: Bool = false, takeOwnership: Bool = true) async {
        guard current.profileID == epoch, !Task.isCancelled,
              storage == nil || storage == ObjectIdentifier(store) else { return }
        if let active {
            guard active.context == current, active.storage == ObjectIdentifier(store) else { return }
        }
        if let previous = window, previous != id {
            // A restored scene appearing in the background has no right to
            // close an active editor. Even explicit takeover waits for a draft.
            guard takeOwnership, editorWindow == nil, !lists.isWorking else { return }
            lists.releaseBrowser(previous)
        }
        if window != id { window = id }
        capturedRequest = nil
        lastPreparation = nil
        let ticket = UUID()
        lastOpen = ticket
        storage = ObjectIdentifier(store)
        await lists.open(current, store: store, refresh: refresh)
        guard lastOpen == ticket, window == id, current.profileID == epoch else { return }
        if Task.isCancelled || !lists.claimBrowser(id) { leave(id) }
    }

    func beginEditor(_ command: PersonalPlaylistCommand, window id: UUID,
                     current: PersonalPlaylistContext?) -> Bool {
        guard editorWindow == nil, lists.isReady,
              accepts(command, window: id, current: current) else { return false }
        editorWindow = id
        return true
    }

    func finishEditor(window id: UUID) {
        if editorWindow == id { editorWindow = nil }
    }

    /// A Back command in an inactive library window can only pop that window.
    @discardableResult
    func closeDetail(window id: UUID, epoch expected: UUID) -> Bool {
        guard id == window, epoch == expected, lists.context?.profileID == expected,
              lists.selected != nil else { return false }
        guard editorWindow == nil else { return true }
        capturedRequest = nil
        lastPreparation = nil
        lists.closeDetail()
        return true
    }

    func leave(_ id: UUID) {
        guard window == id else { return }
        finishEditor(window: id)
        window = nil
        lastOpen = nil
        capturedRequest = nil
        lastPreparation = nil
        lists.releaseBrowser(id)
    }

    func retire() {
        capturedRequest = nil
        lastPreparation = nil
        lastOpen = nil
        window = nil
        editorWindow = nil
        storage = nil
        active = nil
        recordings = [:]
        saveError = false
        lists.retire()
        epoch = UUID()
    }

    func accepts(_ command: PersonalPlaylistCommand, window id: UUID, current: PersonalPlaylistContext?) -> Bool {
        window == id && lists.browserID == id && current == command.context && command.context.profileID == epoch && lists.accepts(command)
    }

    func request(_ command: PersonalPlaylistCommand, window: UUID,
                 current: PersonalPlaylistContext?, stamp: MacPersonalQueueStamp) -> MacPersonalRequest? {
        guard lists.isReady, accepts(command, window: window, current: current) else { return nil }
        if command.restoreRevision == nil {
            guard let list = lists.selected, list.canPlayAll, let row = command.occurrence,
                  list.rows.contains(where: { $0.id == row }) else { return nil }
        }
        let request = MacPersonalRequest(window: window, command: command, stamp: stamp)
        capturedRequest = request.id
        reservedStamp = nil
        lastPreparation = nil
        return request
    }

    /// Do not acquire command ownership for a cancelled confirmation.
    /// Once confirmed, reserve it synchronously before the first task hop.
    func confirm(_ request: MacPersonalRequest, current: PersonalPlaylistContext?,
                 stamp: MacPersonalQueueStamp, reserve: () -> UUID) -> MacPersonalRequest? {
        guard request.id == capturedRequest, reservedStamp == nil, request.stamp == stamp, lists.isReady,
              lists.canInstall(request.command, resolvingConflict: request.resolvingConflict),
              accepts(request.command, window: request.window, current: current) else { return nil }
        var admitted = request
        admitted.stamp = .init(command: reserve(), revision: stamp.revision)
        reservedStamp = admitted.stamp
        return admitted
    }

    func prepare(_ request: MacPersonalRequest, current: PersonalPlaylistContext?,
                 stamp: MacPersonalQueueStamp, store: LibraryStore) async -> MacPersonalPlan? {
        guard request.id == capturedRequest, reservedStamp == nil || reservedStamp == request.stamp else { return nil }
        capturedRequest = nil
        reservedStamp = nil
        guard let current, stamp == request.stamp, !Task.isCancelled, lists.isReady,
              storage == ObjectIdentifier(store),
              accepts(request.command, window: request.window, current: current),
              let access = lists.access(for: current) else { return nil }
        lastPreparation = request.id
        let binding = MacPersonalPlayback(context: current, access: access, storage: ObjectIdentifier(store))
        guard let selected = await lists.prepare(request.command, queueRevision: request.stamp.revision,
                                                 resolvingConflict: request.resolvingConflict),
              accepts(request.command, window: request.window, current: current),
              lastPreparation == request.id, !Task.isCancelled else { return nil }
        do {
            let plan = try await MacPersonalPlan.checked(selected, request: request, playback: binding)
            guard lastPreparation == request.id, !Task.isCancelled,
                  accepts(request.command, window: request.window, current: current) else { return nil }
            return plan
        } catch {
            if !Task.isCancelled, lastPreparation == request.id, window == request.window {
                lists.message = "These songs changed. Your queue is unchanged."
            }
            return nil
        }
    }

    /// Synchronous final fence immediately before the host changes the one
    /// playback controller. A command is single use, including after an ABA.
    func admit(_ plan: MacPersonalPlan, current: PersonalPlaylistContext?, stamp: MacPersonalQueueStamp,
               store: LibraryStore) -> Bool {
        let request = plan.request
        guard lastPreparation == request.id else { return false }
        lastPreparation = nil
        guard !Task.isCancelled, stamp == request.stamp,
              lists.isReady, accepts(request.command, window: request.window, current: current),
              lists.canInstall(request.command, resolvingConflict: request.resolvingConflict),
              plan.playback.storage == ObjectIdentifier(store),
              lists.access(for: request.command.context) == plan.playback.access else { return false }
        preserveOrdinaryQueue = true
        active = plan.playback
        recordings = plan.recordings
        return true
    }

    /// Source installation is synchronous. A refused controller restore
    /// must not leave the previous queue bound to the new admission.
    func install(_ plan: MacPersonalPlan, current: PersonalPlaylistContext?, stamp: MacPersonalQueueStamp,
                 store: LibraryStore, restore: () -> Bool) -> Bool {
        let previous = active, candidates = recordings, preserving = preserveOrdinaryQueue
        guard admit(plan, current: current, stamp: stamp, store: store) else { return false }
        if restore() {
            lists.installed(plan.request.command, resolvingConflict: plan.request.resolvingConflict)
            return true
        }
        if active == plan.playback, epoch == plan.playback.context.profileID {
            active = previous
            recordings = candidates
            preserveOrdinaryQueue = preserving
        }
        return false
    }

    func recording(_ entry: QueueEntry, current: PersonalPlaylistContext?) -> ListeningCandidate? {
        guard let active, active.context == current, active.includes(entry),
              let reference = entry.listeningReference, let record = recordings[reference.recordingID],
              record.reference == reference, record.track == entry.track else { return nil }
        return record
    }

    func admits(_ entry: QueueEntry, binding: MacPersonalPlayback, current: PersonalPlaylistContext?,
                store: LibraryStore) -> Bool {
        binding == active && binding.storage == ObjectIdentifier(store) &&
            recording(entry, current: current) != nil
    }

    func canCopy(current: PersonalPlaylistContext?) -> Bool {
        guard editorWindow == nil, let active, active.context == current, lists.context == current,
              lists.isReady, !lists.needsUpgrade else { return false }
        return true
    }

    func copy(entries: [QueueEntry], current: PersonalPlaylistContext?,
              stamp: MacPersonalQueueStamp, occurrence: UUID? = nil) -> MacPersonalCopy? {
        guard canCopy(current: current), let active, let command = lists.command(),
              !entries.isEmpty, entries.count <= ListeningOccurrence.maximumCount,
              entries.allSatisfy({ recording($0, current: current) != nil }) else { return nil }
        if let occurrence, !entries.contains(where: { $0.id == occurrence }) { return nil }
        return .init(command: command, stamp: stamp, binding: active, entries: entries, occurrence: occurrence)
    }

    func saveCopy(_ ticket: MacPersonalCopy, title: String, entries: [QueueEntry],
                  current: PersonalPlaylistContext?, stamp: MacPersonalQueueStamp) async throws {
        guard !Task.isCancelled, ticket.stamp == stamp, active == ticket.binding,
              entries == ticket.entries, canCopy(current: current), lists.accepts(ticket.command),
              entries.allSatisfy({ recording($0, current: current) != nil })
        else { throw ListeningCollectionError.stale }
        let selected = ticket.entries.filter { ticket.occurrence == nil || ticket.occurrence == $0.id }
        let references = selected.compactMap(\.listeningReference)
        guard !references.isEmpty, references.count == selected.count,
              await lists.submit(.copyQueue(title: title, references: references), using: ticket.command)
        else { throw ListeningCollectionError.incomplete }
    }

    /// Prevent a source-reset callback from overwriting the prior ordinary
    /// queue. An explicit replacement, even a verified empty restore, ends
    /// this protection. A failed restore never grants persistence authority.
    func suppressRetirementSave() { preserveOrdinaryQueue = true }

    @discardableResult
    func ordinaryRestored(_ saved: QueueSnapshot, entries: [QueueEntry], isPersonalQueue: Bool,
                          before: UUID, after: UUID) -> Bool {
        guard !isPersonalQueue, before != after, entries == saved.entries,
              entries.allSatisfy({ $0.listeningReference == nil }) else { return false }
        preserveOrdinaryQueue = false
        active = nil
        recordings = [:]
        saveError = false
        return true
    }

    /// The typed path can never reach legacy persistence. Preserve the
    /// ordinary paused queue while a personal queue is cleared on retirement.
    @discardableResult
    func ownsSave(entries: [QueueEntry], isPersonalQueue: Bool, current: PersonalPlaylistContext?,
                  capture: (ListeningCollectionOwner) throws -> ListeningSession) -> Bool {
        if isPersonalQueue {
            guard let active, active.context == current else { return true }
            if entries.isEmpty {
                lists.save(nil, in: active.context)
                return true
            }
            do {
                let snapshot = try capture(active.context.owner)
                guard snapshot.owner == active.context.owner, snapshot.entries.count == entries.count,
                      zip(snapshot.entries, entries).allSatisfy({ $0 == $1.listeningOccurrence }) else {
                    throw ListeningCollectionError.invalid
                }
                saveError = false
                lists.save(snapshot, in: active.context)
            } catch { saveError = true }
            return true
        }
        if entries.isEmpty {
            // The controller also clears its queue during profile changes.
            // Neither a nil personal save nor a blank legacy write belongs here.
            if active != nil {
                active = nil
                recordings = [:]
            }
            return preserveOrdinaryQueue
        }
        if entries.contains(where: { $0.listeningReference != nil }) { return true }
        guard active != nil || preserveOrdinaryQueue else { return false }
        preserveOrdinaryQueue = false
        active = nil
        recordings = [:]
        saveError = false
        return false
    }
}
