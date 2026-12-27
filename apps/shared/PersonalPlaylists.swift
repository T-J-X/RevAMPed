import Foundation
import LibraryStore
import Observation
import RevAMPedDomain

/// The app creates this only for a verified, currently selected Plex person.
/// A new visit to the same server or person has a different lifetime.
struct PersonalPlaylistContext: Equatable, Sendable {
    let presentationID: UUID
    let profileID: UUID
    let principal: PlexListeningPrincipal
    let library: PlexLibraryScope
    var owner: ListeningCollectionOwner { .plex(principal) }
}

/// A command belongs to the exact list, occurrence and visible presentation.
/// A return to an earlier view cannot replay its old row or confirmation.
struct PersonalPlaylistCommand: Identifiable, Equatable, Sendable {
    let id = UUID()
    let context: PersonalPlaylistContext
    let visit: UUID
    let list: ListeningCollectionSummary?
    let occurrence: UUID?
    let restoreRevision: UUID?
}

/// Serializes saves for one private session. Each write waits for the previous
/// revision. A late write can never overwrite a replacement from another owner.
@MainActor
private final class PersonalQueueWriter {
    let access: ListeningAccess
    let store: LibraryStore
    var revision: UUID?
    private var last: ListeningSession?
    private(set) var hasCapturedQueue = false
    private var lastID = UUID()
    private var retiringID: UUID?
    private(set) var pending: Task<Void, Never>?

    init(access: ListeningAccess, store: LibraryStore, revision: UUID?) {
        self.access = access
        self.store = store
        self.revision = revision
    }

    /// A departing host cannot see the result of a pending write. Give
    /// that final revision one retry, using the original store and scope.
    func retire() {
        if pending != nil { retiringID = lastID }
    }

    private func persist(_ session: ListeningSession?) async throws {
        if let session {
            revision = try await store.saveListeningSession(session, replacing: revision, in: access)
        } else if let revision {
            try await store.clearListeningSession(owner: .plex(try person()), revision: revision, in: access)
            self.revision = nil
        }
    }

    enum Outcome {
        case saved(revision: UUID?, missing: Bool?)
        case failed
        case conflict
    }

    func enqueue(_ session: ListeningSession?, changed: @escaping @MainActor (Outcome) -> Void) -> Task<Void, Never>? {
        if session == last && (pending != nil || session != nil || revision == nil) { return pending }
        hasCapturedQueue = true
        let prior = pending
        // A position write reuses availability. Reproject only when the
        // entries change, so saving a tick cannot revive a missing original.
        let checkOriginals = session?.entries != last?.entries
        let id = UUID()
        last = session
        lastID = id
        let task = Task { @MainActor [self] in
            await prior?.value
            do {
                do { try await persist(session) }
                catch {
                    guard retiringID == id, lastID == id else { throw error }
                    try await persist(session)
                }
                var missing: Bool?
                if let session, checkOriginals {
                    let snapshot = try? await store.listeningSession(owner: session.owner, in: access)
                    missing = snapshot?.revision != revision || snapshot?.rows.contains { $0.availability != .ready } == true
                }
                changed(.saved(revision: revision, missing: missing))
            } catch {
                if id == lastID { last = nil }
                changed((error as? ListeningCollectionError) == .stale ? .conflict : .failed)
            }
            if id == lastID { pending = nil }
        }
        pending = task
        return task
    }

    private func person() throws -> PlexListeningPrincipal {
        guard let person = access.principal else { throw ListeningCollectionError.unavailable }
        return person
    }
}

/// Shared Apple presentation state. The two native hosts supply their own
/// layouts, artwork, command fences and single existing playback controller.
@MainActor @Observable
final class PersonalPlaylists {
    struct Verification: Identifiable, Equatable, Sendable {
        let id: UUID
        let completed: Int
        let total: Int
        let queueRevision: UUID?
    }

    private(set) var verification: Verification?
    private(set) var context: PersonalPlaylistContext?
    private(set) var visit = UUID()
    private(set) var browserID: UUID?
    private(set) var summaries: [ListeningCollectionSummary] = []
    private(set) var selected: ListeningCollectionSnapshot?
    private(set) var candidates: [ListeningCandidate] = []
    private(set) var needsUpgrade = false
    private(set) var resumeRevision: UUID?
    private(set) var hasSavedSelection = false
    private(set) var savedQueueUnavailable = false
    private(set) var pickerFailed = false
    private(set) var isWorking = false
    enum QueueConflict: Equatable { case needsRefresh, reviewed }
    private(set) var queueConflict: QueueConflict?
    private(set) var queueSaveFailed = false
    var message: String?
    @ObservationIgnored private var writer: PersonalQueueWriter?
    @ObservationIgnored private var openingStore: ObjectIdentifier?
    @ObservationIgnored private var workID = UUID()
    @ObservationIgnored private var refreshOnReturn = false
    @ObservationIgnored private var verificationTask: Task<ListeningSelection, any Error>?
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var pickerID = UUID()
    @ObservationIgnored private var priorSave: Task<Void, Never>?

    var isReady: Bool { context != nil && writer != nil && !isWorking }
    var pendingSave: Task<Void, Never>? { writer?.pending ?? priorSave }

    /// Called on every person, library and source retirement, including ABA.
    /// A save already captured for its departing scope can finish privately.
    func retire() {
        retireVerification()
        refreshOnReturn = false
        operation?.cancel()
        operation = nil
        writer?.retire()
        priorSave = pendingSave
        writer = nil
        openingStore = nil
        browserID = nil
        context = nil
        summaries = []
        selected = nil
        candidates = []
        resumeRevision = nil
        hasSavedSelection = false
        savedQueueUnavailable = false
        pickerFailed = false
        needsUpgrade = false
        isWorking = false
        queueSaveFailed = false
        queueConflict = nil
        message = nil
        workID = UUID()
        visit = UUID()
        pickerID = UUID()
    }

    /// A second scene may appear while the first scene has a draft. An
    /// ordinary appearance must not reset a ready list or its command visit.
    func open(_ current: PersonalPlaylistContext, store: LibraryStore, refresh: Bool = false) async {
        guard !Task.isCancelled else { return }
        let identity = ObjectIdentifier(store)
        if current != context || openingStore != identity { retire() }
        if isWorking || (!refresh && !refreshOnReturn && writer != nil) { return }
        context = current
        openingStore = identity
        let id = UUID()
        workID = id
        isWorking = true
        defer { if workID == id { isWorking = false } }
        do {
            await pendingSave?.value
            try check(id, current)
            let device = await store.savedDeviceLibraryID()
            try check(id, current)
            let access = try ListeningAccess(verified: current.principal, selected: current.library, including: device)
            let upgrade = try await store.listeningListsNeedUpgrade(in: access)
            try check(id, current)
            let lists = try await store.listeningCollections(owner: current.owner, in: access)
            try check(id, current)
            let saved = try await store.listeningSession(owner: current.owner, in: access)
            try check(id, current)
            // Do not replace the revision while a newer write is being made.
            if writer?.pending != nil { throw ListeningCollectionError.stale }
            // Reopening can expose a different durable session. Never let
            // position ticks from the old player borrow its newer revision.
            if queueConflict != nil || (writer?.hasCapturedQueue == true && writer?.revision != saved?.revision) {
                queueConflict = .reviewed
                queueSaveFailed = true
            }
            if writer?.access != access || writer?.revision != saved?.revision || queueConflict != nil {
                writer = PersonalQueueWriter(access: access, store: store, revision: saved?.revision)
            }
            refreshOnReturn = false
            summaries = lists
            needsUpgrade = upgrade
            resumeRevision = saved?.revision
            hasSavedSelection = saved?.currentID != nil
            savedQueueUnavailable = saved?.rows.contains { $0.availability != .ready } == true
            message = nil
            selected = nil
            clearPicker()
            visit = UUID()
        } catch {
            if id == workID, !Task.isCancelled { message = "Couldn’t open the playlists on this device." }
        }
    }

    private func check(_ id: UUID, _ expected: PersonalPlaylistContext) throws {
        try Task.checkCancellation()
        guard workID == id, context == expected else { throw CancellationError() }
    }

    func command(for row: UUID? = nil) -> PersonalPlaylistCommand? {
        guard isReady, let context else { return nil }
        if let row, selected?.rows.contains(where: { $0.id == row }) != true { return nil }
        return .init(context: context, visit: visit, list: selected?.summary, occurrence: row, restoreRevision: nil)
    }

    func resumeCommand() -> PersonalPlaylistCommand? {
        guard isReady, !savedQueueUnavailable, queueConflict != .needsRefresh,
              let context, let resumeRevision else { return nil }
        return .init(context: context, visit: visit, list: nil, occurrence: nil, restoreRevision: resumeRevision)
    }

    func accepts(_ command: PersonalPlaylistCommand) -> Bool {
        guard context == command.context, command.visit == visit, writer != nil else { return false }
        if let rev = command.restoreRevision {
            return !savedQueueUnavailable && rev == resumeRevision && command.list == nil && command.occurrence == nil
        }
        guard command.list == selected?.summary else { return false }
        if let row = command.occurrence { return selected?.rows.contains { $0.id == row } == true }
        return true
    }

    func access(for current: PersonalPlaylistContext) -> ListeningAccess? {
        current == context ? writer?.access : nil
    }

    /// The editor belongs to one window. The queue and its writer live at
    /// app scope and remain available while that window is not on screen.
    @discardableResult
    func claimBrowser(_ id: UUID) -> Bool {
        guard context != nil, browserID == nil || browserID == id else { return false }
        browserID = id
        return true
    }

    func releaseBrowser(_ id: UUID) {
        guard browserID == id else { return }
        closeDetail()
        browserID = nil
        // The user can remove or restore a retained original in another
        // destination while the writer remains alive.
        refreshOnReturn = true
    }

    /// A list/detail navigation change invalidates every previous button and sheet.
    func closeDetail() {
        retireVerification()
        visit = UUID()
        operation?.cancel()
        operation = nil
        workID = UUID()
        isWorking = false
        selected = nil
        message = nil
        clearPicker()
    }

    func show(_ list: ListeningCollectionSummary, in current: PersonalPlaylistContext) async {
        guard !isWorking, context == current, summaries.contains(list), let writer else { return }
        closeDetail()
        let id = UUID()
        workID = id
        isWorking = true
        defer { if workID == id { isWorking = false } }
        do {
            let page = try await writer.store.listeningCollection(list.id, in: writer.access)
            try check(id, current)
            guard page.summary == list else { throw ListeningCollectionError.stale }
            selected = page
        } catch {
            if workID == id, !Task.isCancelled { message = "This playlist changed. Refresh and try again." }
        }
    }

    func clearPicker() {
        pickerID = UUID()
        candidates = []
        pickerFailed = false
    }

    /// A failed read has no results. The host can retry without treating
    /// stale candidates or a genuinely empty library as the same state.
    @discardableResult
    func loadPicker(_ command: PersonalPlaylistCommand) async -> Bool {
        guard accepts(command), !isWorking, !Task.isCancelled, let writer else { return false }
        clearPicker()
        let id = pickerID
        do {
            let input = try await writer.store.listeningCandidates(in: writer.access)
            guard !Task.isCancelled, id == pickerID, accepts(command) else { return false }
            candidates = input
            return true
        } catch {
            if !Task.isCancelled, id == pickerID, accepts(command) { pickerFailed = true }
            return false
        }
    }

    /// Return a bounded page, preserving the source reference even when the
    /// same title and original bytes exist in both libraries.
    @concurrent static func matches(_ values: [ListeningCandidate], query: String, limit: Int = 100,
                                   offset: Int = 0) async -> [ListeningCandidate] {
        let parsed = MusicSearchQuery(query)
        guard !parsed.isTooLong, limit > 0, offset >= 0 else { return [] }
        var skip = offset
        var results = [ListeningCandidate]()
        for candidate in values {
            guard !Task.isCancelled else { return [] }
            if parsed.isEmpty || parsed.matches(candidate.track, quality: candidate.quality,
                                                excludingDisplayTitle: !candidate.hasTaggedTitle) {
                if skip > 0 { skip -= 1; continue }
                results.append(candidate)
                if results.count == min(limit, 500) { break }
            }
        }
        return results
    }
}

extension PersonalPlaylists {
    enum Action: Sendable {
        case create(title: String, references: [ListeningRecordingReference], allowUpgrade: Bool)
        case copyQueue(title: String, references: [ListeningRecordingReference])
        case change(ListeningEdit)
        case delete
    }

    @discardableResult
    func submit(_ action: Action, using command: PersonalPlaylistCommand) async -> Bool {
        guard accepts(command), !isWorking, command.restoreRevision == nil, let writer else { return false }
        let id = UUID()
        workID = id
        isWorking = true
        message = nil
        let context = command.context
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if id == self.workID {
                    self.operation = nil
                    self.isWorking = false
                }
            }
            var committed = false
            do {
                try self.check(id, context)
                let resulting: ListeningCollectionSummary?
                switch action {
                case .create(let title, let references, let allow):
                    guard command.list == nil else { throw ListeningCollectionError.stale }
                    resulting = try await writer.store.createListeningCollection(title: title, owner: context.owner,
                        references: references, in: writer.access, allowUpgrade: allow)
                case .copyQueue(let title, let refs):
                    guard command.occurrence == nil, !refs.isEmpty else { throw ListeningCollectionError.stale }
                    resulting = try await writer.store.createListeningCollection(title: title, owner: context.owner,
                        references: refs, in: writer.access, allowUpgrade: false)
                case .change(let change):
                    guard let list = command.list else { throw ListeningCollectionError.stale }
                    switch change {
                    case .remove(let row), .move(let row, _):
                        guard row == command.occurrence else { throw ListeningCollectionError.stale }
                    case .append, .undo, .rename:
                        guard command.occurrence == nil else { throw ListeningCollectionError.stale }
                    }
                    resulting = try await writer.store.editListeningCollection(list, change: change, in: writer.access)
                case .delete:
                    guard let list = command.list, command.occurrence == nil else { throw ListeningCollectionError.stale }
                    try await writer.store.deleteListeningCollection(list, in: writer.access)
                    resulting = nil
                }
                committed = true
                try self.check(id, context)
                self.visit = UUID()
                self.clearPicker()
                self.needsUpgrade = false
                let lists = try await writer.store.listeningCollections(owner: context.owner, in: writer.access)
                try self.check(id, context)
                let snapshot: ListeningCollectionSnapshot?
                if let resulting {
                    snapshot = try await writer.store.listeningCollection(resulting.id, in: writer.access)
                    try self.check(id, context)
                    guard snapshot?.summary == resulting else { throw ListeningCollectionError.stale }
                } else { snapshot = nil }
                self.summaries = lists
                self.selected = snapshot
            } catch {
                guard id == self.workID, !Task.isCancelled else { return }
                if committed {
                    self.selected = nil
                    self.summaries = []
                    self.message = "Saved. Refresh to see the updated playlists."
                } else {
                    self.message = (error as? ListeningCollectionError)?.errorDescription
                        ?? "Couldn’t save the change. Check your library and try again."
                }
            }
        }
        operation = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        return id == workID && !task.isCancelled && message == nil && context == self.context
    }

    private func retireVerification() {
        verificationTask?.cancel()
        verificationTask = nil
        verification = nil
    }

    /// A delayed Cancel from a former sheet must not stop a later request.
    func cancelVerification(_ id: UUID) {
        guard verification?.id == id, id == workID else { return }
        retireVerification()
        workID = UUID()
        isWorking = false
        message = "Verification cancelled. Your queue is unchanged."
    }

    func cancelVerificationIfQueueChanged(_ revision: UUID) {
        guard let check = verification, let before = check.queueRevision, before != revision else { return }
        cancelVerification(check.id)
        message = "Playback changed. Choose a song again."
    }

    func canInstall(_ command: PersonalPlaylistCommand, resolvingConflict: Bool) -> Bool {
        guard accepts(command) else { return false }
        switch queueConflict {
        case nil: return !resolvingConflict
        case .needsRefresh: return false
        case .reviewed: return resolvingConflict && writer?.revision == resumeRevision
        }
    }

    /// Only a verified, explicitly confirmed installation authorizes the
    /// next save against a different revision. Refresh by itself never does.
    func installed(_ command: PersonalPlaylistCommand, resolvingConflict: Bool) {
        guard resolvingConflict, canInstall(command, resolvingConflict: true) else { return }
        queueConflict = nil
        queueSaveFailed = false
    }

    /// Prepare everything before the host dispatches one playback command.
    /// Nothing here can start, mutate or replace the current player.
    func prepare(_ command: PersonalPlaylistCommand, queueRevision: UUID? = nil,
                 resolvingConflict: Bool = false) async -> ListeningSelection? {
        guard !Task.isCancelled, canInstall(command, resolvingConflict: resolvingConflict),
              !isWorking, let writer else { return nil }
        let id = UUID()
        workID = id
        isWorking = true
        message = nil
        verification = Verification(id: id, completed: 0, total: 0, queueRevision: queueRevision)
        let progress: LibraryStore.ListeningProgress = { @MainActor [weak self] completed, total in
            guard let self, self.workID == id, !Task.isCancelled else { return }
            self.verification = Verification(id: id, completed: completed, total: total, queueRevision: queueRevision)
        }
        let task = Task { @MainActor [weak self] () throws -> ListeningSelection in
            guard let self else { throw CancellationError() }
            try self.check(id, command.context)
            if let revision = command.restoreRevision {
                await writer.pending?.value
                try self.check(id, command.context)
                guard self.accepts(command) else { throw ListeningCollectionError.stale }
                return try await writer.store.prepareListeningSession(owner: command.context.owner, revision: revision,
                                                                       in: writer.access, progress: progress)
            }
            guard let list = command.list, let row = command.occurrence else { throw ListeningCollectionError.invalid }
            return try await writer.store.prepareListeningCollection(list, startingAt: row, in: writer.access,
                                                                      progress: progress)
        }
        verificationTask = task
        defer {
            if workID == id {
                verificationTask = nil
                verification = nil
                isWorking = false
            }
        }
        do {
            let selection = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            try check(id, command.context)
            if resolvingConflict, command.restoreRevision == nil {
                let saved = try await writer.store.listeningSession(owner: command.context.owner, in: writer.access)
                try check(id, command.context)
                guard saved?.revision == writer.revision else {
                    queueConflict = .needsRefresh
                    message = "The saved queue changed again. Refresh before replacing it."
                    return nil
                }
            }
            guard canInstall(command, resolvingConflict: resolvingConflict) else { throw ListeningCollectionError.stale }
            return selection
        } catch {
            guard workID == id, !Task.isCancelled, !(error is CancellationError) else { return nil }
            if let revision = command.restoreRevision {
                if (error as? ListeningCollectionError) == .stale {
                    if resolvingConflict { queueConflict = .needsRefresh }
                    message = "The saved queue changed. Check again before opening it."
                    return nil
                }
                if revision == resumeRevision, (error as? ListeningCollectionError) == .incomplete {
                    savedQueueUnavailable = true
                }
            }
            message = (error as? ListeningCollectionError)?.errorDescription
                ?? "Couldn’t verify those files. Your queue is unchanged."
            return nil
        }
    }

    func recordCaptureFailure(in current: PersonalPlaylistContext) {
        guard context == current else { return }
        queueSaveFailed = true
    }

    /// Scope for all writes is fixed to the selected person and registry.
    /// The host also checks its live session and the controller's queue epoch.
    @discardableResult
    func save(_ session: ListeningSession?, in current: PersonalPlaylistContext) -> Task<Void, Never>? {
        guard context == current, queueConflict == nil, let writer,
              session == nil || session?.owner == current.owner else { return nil }
        return writer.enqueue(session) { [weak self, weak writer] outcome in
            guard let self, let writer, self.writer === writer, self.context == current else { return }
            switch outcome {
            case .saved(let revision, let missing):
                self.resumeRevision = revision
                self.hasSavedSelection = session?.currentID != nil
                if session == nil { self.savedQueueUnavailable = false }
                else if let missing { self.savedQueueUnavailable = missing }
                self.queueSaveFailed = false
            case .failed:
                self.queueSaveFailed = true
            case .conflict:
                self.queueConflict = .needsRefresh
                self.queueSaveFailed = true
            }
        }
    }
}
