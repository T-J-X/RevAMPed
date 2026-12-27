#if os(Linux)
import Foundation
import LibraryStore
import RevAMPedDomain
import Testing
@testable import PlaybackKit

@main enum MacPersonalRunner {
    static func main() async { let _: Never = await Testing.__swiftPMEntryPoint() }
}

/// Temporary files, a private store, generated PCM silence and no service.
private final class PersonalTestDirectory {
    let root: URL
    init() throws {
        let temporary = FileManager.default.temporaryDirectory
        let destination = temporary.appendingPathComponent("RevAMPed-MacPersonal-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        root = destination
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    func writeSilence() throws -> URL {
        var bytes = Data()
        func little<T: FixedWidthInteger>(_ input: T) {
            var word = input.littleEndian
            withUnsafeBytes(of: &word) { bytes.append(contentsOf: $0) }
        }
        let n: UInt32 = 8_820
        bytes.append(contentsOf: "RIFF".utf8)
        little(n + 36)
        bytes.append(contentsOf: "WAVEfmt ".utf8)
        little(UInt32(16))
        little(UInt16(1))
        little(UInt16(1))
        little(UInt32(44_100))
        little(UInt32(88_200))
        little(UInt16(2))
        little(UInt16(16))
        bytes.append(contentsOf: "data".utf8)
        little(n)
        bytes.append(Data(repeating: 0, count: Int(n)))
        let url = root.appendingPathComponent("LocalFilenameOnly.wav")
        try bytes.write(to: url, options: .withoutOverwriting)
        return url
    }
}

@Suite(.serialized) @MainActor
final class MacPersonalJourney {
    let host = MacPersonalListening()
    private let folder: PersonalTestDirectory
    let store: LibraryStore
    let principal: PlexListeningPrincipal
    let local: ListeningCandidate
    let saved: ListeningCandidate
    let retained: OfflineTrack
    let context: PersonalPlaylistContext
    let window = UUID()
    var queue = PlaybackQueue()
    let intent = UUID()
    var stamp: MacPersonalQueueStamp { .init(command: intent, revision: queue.revisionID) }
    var lists: PersonalPlaylists { host.lists }
    var ordered: [ListeningRecordingReference] { [local.reference, saved.reference, local.reference] }

    init() async throws {
        let dir = try PersonalTestDirectory()
        folder = dir
        let file = try dir.writeSilence()
        let store = try LibraryStore(root: dir.root)
        self.store = store
        let device = try await store.deviceLibrary()
        _ = try await store.importLocalMusic([file], into: device, batchID: UUID(), policy: .init(minimumFreeBytes: 0))
        let person = try PlexListeningPrincipal(bootstrapAccountID: "parent", personID: "person")
        principal = person
        let part = MediaPart(id: "song", path: "/library/parts/song/fixture.wav", size: 8_864)
        let track = Track(id: .init(account: "person", server: "fixture", library: "music", key: "1"),
                          title: "Night Garden", artist: "Synthetic Artist", album: "Silence", parts: [part])
        retained = try await store.importOriginalFile(file, track: track, part: part, retentionID: "manual")
        let other = Track(id: .init(account: "other", server: "fixture", library: "music", key: "1"),
                          title: "Other Person", artist: "Private", album: "Silence", parts: [part])
        _ = try await store.importOriginalFile(file, track: other, part: part, retentionID: "manual")
        let client = host
        let scope = try #require(client.context(verified: person, authorization: "parent", person: "person",
            profile: "person", server: "fixture", library: "music", presentation: UUID(), allowed: true))
        context = scope
        await client.open(scope, in: store, window: window)
        let command = try #require(client.lists.command())
        await client.lists.loadPicker(command)
        let choices = client.lists.candidates
        local = try #require(choices.first { MacPersonalOrigin.imported.includes($0.id) })
        saved = try #require(choices.first { MacPersonalOrigin.retained.includes($0.id) })
    }

    func next(_ library: String = "music") throws -> PersonalPlaylistContext {
        try #require(host.context(verified: principal, authorization: "parent", person: "person",
            profile: "person", server: "fixture", library: library, presentation: UUID(), allowed: true))
    }

    func create() async throws -> ListeningCollectionSnapshot {
        let command = try #require(lists.command())
        let ticket = MacPersonalEditorTicket(command: command, mode: .create, requiresUpgrade: lists.needsUpgrade)
        let action = try #require(ticket.action(title: "  First mix  ", references: ordered, confirmed: true))
        let ok = await lists.submit(action, using: command)
        try #require(ok)
        return try #require(lists.selected)
    }

    func prepare(_ page: ListeningCollectionSnapshot, at index: Int = 1) async throws -> MacPersonalPlan {
        let command = try #require(lists.command(for: page.rows[index].id))
        let pending = try #require(host.request(command, window: window, current: context, stamp: stamp))
        let prepared = await host.prepare(pending, current: context, stamp: stamp, store: store)
        return try #require(prepared)
    }

    func activate(_ page: ListeningCollectionSnapshot, at index: Int = 1) async throws -> MacPersonalPlan {
        let plan = try await prepare(page, at: index)
        let bound = host.admit(plan, current: context, stamp: stamp, store: store)
        try #require(bound)
        let ok = queue.restore(listening: plan.session, tracks: plan.tracks)
        try #require(ok)
        return plan
    }

    @discardableResult
    func save(position: Double = 0.02) -> Bool {
        host.ownsSave(entries: queue.snapshot.entries, isPersonalQueue: queue.isPersonalQueue, current: context) {
            try queue.listeningSession(owner: $0, position: position, repeatMode: .all)
        }
    }

    @Test func principalAndWindowCannotBeInferredOrReused() async throws {
        for (person, account, profile, allowed) in [(nil as PlexListeningPrincipal?, "parent", "person", true),
                                                     (principal, "other", "person", true),
                                                     (principal, "parent", "other", true),
                                                     (principal, "parent", "person", false)] {
            let result = host.context(verified: person, authorization: account, person: "person",
                profile: profile, server: "fixture", library: "music", presentation: context.presentationID, allowed: allowed)
            #expect(result == nil)
        }
        let scope = host.context(verified: principal, authorization: "parent", person: "person",
            profile: "person", server: "", library: "music", presentation: context.presentationID, allowed: true)
        #expect(scope == nil)
        let stale = try #require(lists.command())
        let another = UUID()
        await host.open(context, in: store, window: another)
        host.leave(window)
        #expect(host.window == another)
        #expect(!host.accepts(stale, window: window, current: context))
        #expect(!host.accepts(stale, window: another, current: context))
        host.retire()
        await host.open(context, in: store, window: another)
        #expect(host.window == nil)
        #expect(lists.context == nil && lists.candidates.isEmpty && lists.summaries.isEmpty)
        let reentry = try next()
        #expect(reentry.profileID != context.profileID)
        await host.open(reentry, in: store, window: window)
        #expect(!host.accepts(stale, window: window, current: reentry))
    }

    @Test func explicitUpgradeAndSourceAwareSearchKeepDuplicateOrigins() async throws {
        #expect(lists.needsUpgrade)
        #expect(lists.candidates.count == 2)
        #expect(local.id != saved.id && local.reference.declaresSameOriginalBytes(as: saved.reference))
        let all = lists.candidates
        #expect(await MacPersonalOrigin.all.matches(all, query: "LocalFilenameOnly") == [])
        #expect(await MacPersonalOrigin.all.matches(all, query: "Private") == [])
        #expect(await MacPersonalOrigin.imported.matches(all, query: "artist:Synthetic") == [])
        #expect(await MacPersonalOrigin.retained.matches(all, query: "artist:Synthetic") == [saved])
        #expect(await MacPersonalOrigin.imported.matches(all, query: "") == [local])
        #expect(await MacPersonalOrigin.all.matches(all, query: "", limit: 1, offset: 1) == [all[1]])
        #expect(await MacPersonalOrigin.all.matches(all, query: "", limit: 1, offset: -1) == [])
        let command = try #require(lists.command())
        let ticket = MacPersonalEditorTicket(command: command, mode: .create, requiresUpgrade: true)
        #expect(ticket.action(title: "Normal", references: ordered, confirmed: false) == nil)
        #expect(ticket.action(title: "  ", references: ordered, confirmed: true) == nil)
        let denied = await lists.submit(.create(title: "Test", references: ordered, allowUpgrade: false), using: command)
        #expect(!denied && lists.needsUpgrade && lists.summaries.isEmpty)
        let page = try await create()
        #expect(!lists.needsUpgrade && page.summary.title == "First mix")
        #expect(page.canPlayAll)
        #expect(page.rows.compactMap(\.reference) == ordered)
        #expect(Set(page.rows.map(\.id)).count == ordered.count)
        #expect(!lists.accepts(command))
        let filtered = await MacPersonalRow.filtered(page, candidates: all, query: "artist:Synthetic")
        #expect(filtered.map(\.number) == [2])
        let fallback = await MacPersonalRow.filtered(page, candidates: all, query: "LocalFilenameOnly")
        #expect(fallback.isEmpty)
        let visible = await MacPersonalRow.filtered(page, candidates: all, query: "")
        #expect(visible.map(\.id) == page.rows.map(\.id))
    }

    @Test func editUndoAndDeleteUseTheCapturedOccurrenceAndRevision() async throws {
        let page = try await create()
        let ids = page.rows.map(\.id)
        #expect(MacPersonalRow.move(ids[0], offset: -1, in: page) == nil)
        #expect(MacPersonalRow.move(ids[2], offset: 1, in: page) == nil)
        #expect(MacPersonalRow.move(ids[0], offset: 2, in: page) == nil)
        let row = try #require(lists.command(for: ids[1]))
        let edit = try #require(MacPersonalRow.move(ids[1], offset: 1, in: page))
        #expect(await lists.submit(.change(edit), using: row))
        #expect(lists.selected?.rows.map(\.id) == [ids[0], ids[2], ids[1]])
        #expect(!lists.accepts(row))
        let undo = try #require(lists.command())
        #expect(await lists.submit(.change(.undo), using: undo))
        #expect(lists.selected?.rows == page.rows)
        #expect(!lists.accepts(row))
        let toRemove = try #require(lists.command(for: ids[2]))
        #expect(await lists.submit(.change(.remove(ids[2])), using: toRemove))
        #expect(lists.selected?.rows.map(\.id) == Array(ids.prefix(2)))
        let append = try #require(lists.command())
        let add = MacPersonalEditorTicket(command: append, mode: .append, requiresUpgrade: false)
        #expect(add.action(title: "", references: [], confirmed: false) == nil)
        let action = try #require(add.action(title: "", references: [local.reference], confirmed: false))
        #expect(await lists.submit(action, using: append))
        #expect(lists.selected?.rows.compactMap(\.reference) == ordered)
        #expect(lists.selected?.rows.last?.id != ids.last)
        let rename = try #require(lists.command())
        let naming = MacPersonalEditorTicket(command: rename, mode: .rename, requiresUpgrade: false)
        let renamed = try #require(naming.action(title: "After", references: [], confirmed: false))
        #expect(await lists.submit(renamed, using: rename))
        #expect(lists.selected?.summary.title == "After")
        #expect(!lists.accepts(rename))
        let remove = try #require(lists.command())
        #expect(await lists.submit(.delete, using: remove))
        #expect(lists.selected == nil && lists.summaries.isEmpty)
    }

    @Test func preflightRejectsStaleCommandsWindowsStoresAndReorderUndo() async throws {
        let page = try await create()
        queue.replace(tracks: [saved.track, local.track], startingAt: nil)
        let initial = queue.snapshot.entries
        let first = try await prepare(page)
        queue.move(initial[1].id, before: initial[0].id)
        queue.undo()
        #expect(queue.snapshot.entries == initial)
        #expect(stamp != first.request.stamp)
        #expect(!host.admit(first, current: context, stamp: stamp, store: store))
        #expect(!host.admit(first, current: context, stamp: first.request.stamp, store: store))
        #expect(host.active == nil)
        let pending = try await prepare(page)
        let stamped = MacPersonalQueueStamp(command: UUID(), revision: queue.revisionID)
        #expect(!host.admit(pending, current: context, stamp: stamped, store: store))
        let root = try PersonalTestDirectory()
        let wrong = try LibraryStore(root: root.root)
        let rejected = try await prepare(page)
        #expect(!host.admit(rejected, current: context, stamp: stamp, store: wrong))
        let command = try #require(lists.command(for: page.rows[0].id))
        let a = try #require(host.request(command, window: window, current: context, stamp: stamp))
        let b = try #require(host.request(command, window: window, current: context, stamp: stamp))
        let late = await host.prepare(a, current: context, stamp: stamp, store: store)
        let mismatch = await host.prepare(b, current: context, stamp: stamp, store: wrong)
        #expect(late == nil && mismatch == nil)
        let other = try await prepare(page)
        host.leave(window)
        #expect(!host.admit(other, current: context, stamp: stamp, store: store))
        #expect(queue.snapshot.entries == initial && !queue.isPersonalQueue)
        #expect(!save())
        #expect(lists.candidates.isEmpty && lists.selected == nil)
    }

    @Test func preflightChecksEveryFileAndNeverReplacesAnUnavailableSong() async throws {
        let page = try await create()
        queue.replace(tracks: [local.track], startingAt: nil)
        let before = queue.snapshot
        let command = try #require(lists.command(for: page.rows[0].id))
        let pending = try #require(host.request(command, window: window, current: context, stamp: stamp))
        try await store.removeRetention("manual", account: retained.id.account, matching: retained)
        let missing = await host.prepare(pending, current: context, stamp: stamp, store: store)
        #expect(missing == nil && host.active == nil)
        #expect(queue.snapshot == before)
        #expect(lists.message != nil)
        await lists.show(page.summary, in: context)
        let latest = try #require(lists.selected)
        #expect(!latest.canPlayAll && latest.rows.count == 3 && latest.rows[1].track == nil)
        let localOnly = try #require(lists.command(for: latest.rows[0].id))
        #expect(host.request(localOnly, window: window, current: context, stamp: stamp) == nil)
        #expect(queue.snapshot == before)
    }

    @Test func guardedManagedPlaybackAndQueueCopyPreserveOriginAndOccurrence() async throws {
        let page = try await create()
        let plan = try await activate(page)
        #expect(!plan.request.restoresPaused)
        #expect(queue.snapshot.entries.compactMap(\.listeningReference) == ordered)
        #expect(queue.current?.listeningReference == saved.reference)
        #expect(!host.admit(plan, current: context, stamp: plan.request.stamp, store: store))
        let playback = plan.playback
        let access = playback.access
        let library = store
        for entry in queue.snapshot.entries {
            #expect(entry.playbackPolicy == .downloadedOnly)
            #expect(host.admits(entry, binding: playback, current: context, store: store))
            #expect(!host.admits(entry, binding: playback, current: nil, store: store))
            let proof = try #require(entry.listeningReference)
            let ticket = PlaybackSourceResolutionTicket(generation: UUID(), entry: entry)
            let acquired = try await PlaybackSourceResolutionPolicy.acquire(ticket: ticket, using: .acquisition { row in
                let lease = try await library.acquireListeningLease(for: proof, matching: row.track, in: access)
                return await PlaybackSourceAcquisition(source: .local(lease.url), listeningReference: proof) {
                    try await library.releasePlaybackLease(lease.id)
                }
            }, currentTicket: { ticket })
            guard case .local(let url) = acquired.source else {
                Issue.record("Expected an isolated local lease")
                return
            }
            #expect(url.isFileURL)
            try await acquired.close()
            #expect(acquired.state == .released)
        }
        let mixed = queue.append(entries: [QueueEntry(track: saved.track)])
        #expect(!mixed)
        let entries = queue.snapshot.entries
        let stale = try #require(host.copy(entries: entries, current: context, stamp: stamp))
        queue.move(entries[1].id, before: entries[0].id)
        queue.undo()
        do {
            try await host.saveCopy(stale, title: "Late", entries: queue.snapshot.entries, current: context, stamp: stamp)
            Issue.record("A reordered and undone queue must invalidate a prior confirmation")
        } catch { #expect(error as? ListeningCollectionError == .stale) }
        host.leave(window)
        #expect(host.admits(entries[0], binding: playback, current: context, store: store))
        queue.move(entries[1].id, before: entries[0].id)
        let copy = try #require(host.copy(entries: queue.snapshot.entries, current: context, stamp: stamp))
        try await host.saveCopy(copy, title: "Queue order", entries: queue.snapshot.entries, current: context, stamp: stamp)
        #expect(lists.summaries.count == 2 && lists.selected?.summary.title == "Queue order")
        #expect(lists.selected?.rows.compactMap(\.reference) == [saved.reference, local.reference, local.reference])
        host.retire()
        #expect(!host.admits(entries[0], binding: playback, current: context, store: store))
        #expect(!host.canCopy(current: context))
        #expect(lists.selected == nil && lists.candidates.isEmpty && lists.summaries.isEmpty)
        #expect(save())
    }

    @Test func pendingWriterSurvivesRetirementAndRestoresPausedWithoutBlankingLegacy() async throws {
        let page = try await create()
        _ = try await activate(page)
        queue.setShuffled(true)
        let expected = try queue.listeningSession(owner: context.owner, position: 0.04, repeatMode: .all)
        #expect(save(position: 0.01))
        #expect(save(position: 0.04))
        host.retire()
        queue.clear()
        #expect(save())
        let selected = try next()
        await host.open(selected, in: store, window: window)
        #expect(!lists.queueSaveFailed && lists.hasSavedSelection)
        let resume = try #require(lists.resumeCommand())
        let request = try #require(host.request(resume, window: window, current: selected, stamp: stamp))
        #expect(request.restoresPaused)
        let prepared = await host.prepare(request, current: selected, stamp: stamp, store: store)
        let plan = try #require(prepared)
        #expect(plan.session == expected)
        #expect(host.admit(plan, current: selected, stamp: stamp, store: store))
        let applied = queue.restore(listening: plan.session, tracks: plan.tracks)
        #expect(applied && queue.isShuffled)
        #expect(queue.current?.id == expected.currentID)
        #expect(queue.snapshot.position == expected.position)
        queue.replace(tracks: [saved.track], startingAt: nil)
        #expect(!save())
        #expect(host.active == nil)
        #expect(!queue.isPersonalQueue && !queue.canUndo)
    }

    @Test func aNewerSavedSessionNeedsConfirmedSuccessfulInstallationBeforeAutosave() async throws {
        let page = try await create()
        _ = try await activate(page)
        try #require(save())
        await lists.pendingSave?.value
        let access = try #require(lists.access(for: context))
        let captured = try #require(lists.resumeRevision)
        let live = try queue.listeningSession(owner: context.owner, position: 0.02, repeatMode: .all)
        let incoming = try ListeningSession(owner: context.owner, entries: Array(live.entries.reversed()),
                                             currentID: live.entries.first?.id, position: 0.046, repeatMode: .one)
        let newest = try await store.saveListeningSession(incoming, replacing: captured, in: access)
        host.leave(window)
        await host.open(context, in: store, window: window)
        try #require(lists.queueConflict == .reviewed && lists.resumeRevision == newest)
        try #require(save(position: 0.03))
        await lists.pendingSave?.value
        let shown = try #require(lists.resumeCommand())
        let current = stamp
        var first = try #require(host.request(shown, window: window, current: context, stamp: current))
        var reserves = 0
        let rejected = host.confirm(first, current: context, stamp: current) { reserves += 1; return UUID() }
        #expect(rejected == nil && reserves == 0)
        first.resolvingConflict = true
        let pending = try #require(host.confirm(first, current: context, stamp: current) { UUID() })
        let checked = await host.prepare(pending, current: context, stamp: pending.stamp, store: store)
        let plan = try #require(checked)
        #expect(plan.session == incoming)
        let refused = host.install(plan, current: context, stamp: pending.stamp, store: store) { false }
        #expect(!refused && lists.queueConflict == .reviewed)
        try #require(save(position: 0.05))
        await lists.pendingSave?.value
        let durable = try await store.listeningSession(owner: context.owner, in: access)
        #expect(durable?.revision == newest && durable?.position == incoming.position)
        var retry = try #require(host.request(shown, window: window, current: context, stamp: current))
        retry.resolvingConflict = true
        let admitted = try #require(host.confirm(retry, current: context, stamp: current) { UUID() })
        let value = await host.prepare(admitted, current: context, stamp: admitted.stamp, store: store)
        let ready = try #require(value)
        let applied = host.install(ready, current: context, stamp: admitted.stamp, store: store) {
            queue.restore(listening: ready.session, tracks: ready.tracks)
        }
        #expect(applied && lists.queueConflict == nil && !lists.queueSaveFailed)
        try #require(save(position: 0.059))
        await lists.pendingSave?.value
        let final = try await store.listeningSession(owner: context.owner, in: access)
        #expect(final?.position == 0.059 && final?.rows.map(\.id) == incoming.entries.map(\.id))
    }

    @Test func selectionlessQueueAndRemoveAllKeepTheirOwnUndoAndPauseState() async throws {
        let page = try await create()
        _ = try await activate(page, at: 2)
        let id = try #require(queue.current?.id)
        queue.remove(id)
        #expect(queue.current == nil && queue.isPersonalQueue)
        #expect(save(position: 0))
        await lists.pendingSave?.value
        #expect(!lists.hasSavedSelection)
        let resume = try #require(lists.resumeCommand())
        let pending = try #require(host.request(resume, window: window, current: context, stamp: stamp))
        let selectionless = await host.prepare(pending, current: context, stamp: stamp, store: store)
        let paused = try #require(selectionless)
        #expect(paused.request.restoresPaused && paused.session.currentID == nil)
        #expect(paused.session.entries.count == 2)
        var restored = PlaybackQueue()
        let accepted = restored.restore(listening: paused.session, tracks: paused.tracks)
        #expect(accepted && restored.current == nil && restored.snapshot.entries.count == 2)
        let removed = queue.remove(Set(queue.snapshot.entries.map(\.id)))
        #expect(removed && queue.isPersonalQueue && queue.snapshot.entries.isEmpty)
        #expect(save())
        await lists.pendingSave?.value
        #expect(lists.resumeCommand() == nil && host.active != nil)
        queue.undo()
        #expect(queue.isPersonalQueue && queue.snapshot.entries.count == 2)
        #expect(save(position: 0))
        await lists.pendingSave?.value
        #expect(lists.resumeCommand() != nil && !lists.hasSavedSelection)
        #expect(!host.admit(paused, current: context, stamp: stamp, store: store))
    }

    @Test func anotherLibraryRedactsRowsAndAnotherPersonCannotReadTheShelf() async throws {
        let page = try await create()
        let captured = try #require(lists.command(for: page.rows[1].id))
        host.retire()
        let different = try next("other-library")
        await host.open(different, in: store, window: window)
        #expect(!host.accepts(captured, window: window, current: different))
        await lists.show(page.summary, in: different)
        let locked = try #require(lists.selected)
        #expect(locked.rows[1].availability == .locked)
        #expect(locked.rows[1].reference == nil && locked.rows[1].track == nil && !locked.canPlayAll)
        let visible = await MacPersonalRow.filtered(locked, candidates: [saved], query: "artist:Synthetic")
        #expect(visible.isEmpty)
        host.retire()
        let another = try PlexListeningPrincipal(bootstrapAccountID: "parent", personID: "other")
        let otherContext = try #require(host.context(verified: another, authorization: "parent",
            person: "other", profile: "other", server: "fixture", library: "music",
            presentation: UUID(), allowed: true))
        await host.open(otherContext, in: store, window: window)
        #expect(lists.summaries.isEmpty && lists.resumeRevision == nil)
        #expect(!lists.accepts(captured))
    }

    @Test func accountAndDeviceRestoreEndBlankSaveSuppressionEvenWithOnlyOneRow() async throws {
        let page = try await create()
        _ = try await activate(page)
        #expect(save())
        host.retire()
        await lists.pendingSave?.value
        queue.clear()
        #expect(save())
        let other = Track(id: .init(account: "other", server: "fixture", library: "music", key: "1"),
                          title: "Control", artist: "Synthetic", album: "Silence", parts: saved.track.parts)
        let entry = QueueEntry(track: other, playbackPolicy: .downloadedOnly)
        try await store.saveQueue(.init(entries: [entry], currentID: nil), account: "other")
        let snapshot = await store.queue(account: "other")
        let before = queue.revisionID
        let restored = queue.restore(snapshot)
        try #require(restored)
        #expect(!host.ordinaryRestored(snapshot, entries: [], isPersonalQueue: false, before: before, after: queue.revisionID))
        #expect(!host.ordinaryRestored(snapshot, entries: queue.snapshot.entries, isPersonalQueue: false,
                                      before: before, after: before))
        #expect(host.ordinaryRestored(snapshot, entries: queue.snapshot.entries, isPersonalQueue: queue.isPersonalQueue,
                                     before: before, after: queue.revisionID))
        queue.remove(entry.id)
        #expect(queue.snapshot.entries.isEmpty)
        if !save() { try await store.saveQueue(queue.snapshot, account: "other") }

        host.suppressRetirementSave()
        queue.clear()
        #expect(save())
        let library = try await store.deviceLibrary()
        let device = QueueEntry(track: local.track)
        try await store.saveLocalMusicQueue(.init(entries: [device], currentID: device.id), in: library)
        let ordinary = await store.localMusicQueue(in: library)
        let previous = queue.revisionID
        let installed = queue.restore(ordinary)
        try #require(installed)
        #expect(host.ordinaryRestored(ordinary, entries: queue.snapshot.entries, isPersonalQueue: queue.isPersonalQueue,
                                     before: previous, after: queue.revisionID))
        queue.remove(device.id)
        if !save() { try await store.saveLocalMusicQueue(queue.snapshot, in: library) }
        let reopened = try LibraryStore(root: folder.root)
        #expect(await reopened.queue(account: "other").entries.isEmpty)
        #expect(await reopened.localMusicQueue(in: library).entries.isEmpty)
    }

    @Test func inactiveWindowBackAndAutomaticOpenLeaveAnActiveEditorUntouched() async throws {
        let page = try await create()
        let second = UUID()
        await host.open(context, in: store, window: second, takeOwnership: false)
        #expect(host.window == window && lists.selected?.summary == page.summary)
        await host.open(context, in: store, window: second, takeOwnership: true)
        await lists.show(page.summary, in: context)
        let command = try #require(lists.command())
        #expect(host.beginEditor(command, window: second, current: context))
        #expect(!host.closeDetail(window: window, epoch: host.epoch))
        host.leave(window)
        await host.open(context, in: store, window: window, takeOwnership: true)
        #expect(host.window == second && host.editorWindow == second && lists.browserID == second)
        #expect(host.accepts(command, window: second, current: context))
        #expect(lists.selected?.summary == page.summary)
        host.finishEditor(window: window)
        #expect(host.editorWindow == second)
        host.finishEditor(window: second)
        #expect(host.closeDetail(window: second, epoch: host.epoch))
        #expect(!lists.accepts(command) && lists.selected == nil)
    }

    @Test func lockedSavedRowExplainsWhyTheQueueCannotResume() async throws {
        let page = try await create()
        _ = try await activate(page)
        #expect(save())
        host.retire()
        let crossSection = try next("different")
        await host.open(crossSection, in: store, window: window)
        #expect(lists.savedQueueUnavailable)
        #expect(lists.resumeCommand() == nil && lists.isReady)
        #expect(queue.snapshot.entries.count == 3)
        host.retire()
        let back = try next()
        await host.open(back, in: store, window: window)
        #expect(!lists.savedQueueUnavailable && lists.resumeCommand() != nil)
    }

    @Test func pickerSearchRetriesAfterReadinessReturnsAndKeepsRepeatedDraftIdentity() async throws {
        let page = try await create()
        let command = try #require(lists.command())
        let waiting = MacPersonalFilter(visit: lists.visit, revision: page.summary.revision,
                                        query: "artist:Synthetic", ready: false)
        let ready = MacPersonalFilter(visit: lists.visit, revision: page.summary.revision,
                                      query: waiting.query, ready: lists.isReady)
        #expect(waiting != ready)
        let loaded = await lists.loadPicker(command)
        #expect(loaded && !lists.pickerFailed)
        let rows = await MacPersonalRow.filtered(page, candidates: lists.candidates, query: ready.query)
        #expect(rows.map(\.number) == [2])
        var draft = MacPersonalDraft()
        draft.append(local)
        draft.append(local)
        draft.append(saved)
        let ids = draft.items.map(\.id)
        #expect(Set(ids).count == 3)
        let successor = draft.remove(ids[0])
        #expect(successor == ids[1] && draft.items.first?.id == ids[1])
        let stale = draft.remove(ids[0])
        #expect(stale == nil && draft.references == [local.reference, saved.reference])
        let previous = draft.remove(ids[2])
        #expect(previous == ids[1])
        draft.undoLastAdd()
        #expect(draft.isEmpty)
    }

    @Test func confirmationReservesOneCommandBeforeItsTaskAndRejectsRevisionABA() async throws {
        let page = try await create()
        let command = try #require(lists.command(for: page.rows[2].id))
        let request = try #require(host.request(command, window: window, current: context, stamp: stamp))
        var count = 0
        let reserve = { count += 1; return UUID() }
        let pending = try #require(host.confirm(request, current: context, stamp: stamp, reserve: reserve))
        let repeatTap = host.confirm(request, current: context, stamp: stamp, reserve: reserve)
        #expect(count == 1 && repeatTap == nil && pending.stamp.command != stamp.command)
        let delayed = await host.prepare(request, current: context, stamp: stamp, store: store)
        #expect(delayed == nil)
        let approved = await host.prepare(pending, current: context, stamp: pending.stamp, store: store)
        let plan = try #require(approved)
        let failed = host.install(plan, current: context, stamp: pending.stamp, store: store) { false }
        #expect(!failed && host.active == nil)
        queue.replace(tracks: [local.track, saved.track], startingAt: nil)
        let before = MacQueueCommand(presentation: context.presentationID, stamp: stamp,
                                     binding: nil, occurrence: queue.snapshot.currentID)
        let initial = queue.snapshot.entries
        queue.select(initial[1].id)
        queue.select(initial[0].id)
        let after = MacQueueCommand(presentation: context.presentationID, stamp: stamp,
                                    binding: nil, occurrence: queue.snapshot.currentID)
        #expect(queue.snapshot.entries == initial && before.occurrence == after.occurrence && before != after)
    }

    @Test func savedQueueResumeUsesLivePositionAndRejectsAChangedSelection() async throws {
        let page = try await create()
        _ = try await activate(page, at: 1)
        #expect(save(position: 0.020))
        await lists.pendingSave?.value
        let command = try #require(lists.resumeCommand())
        let request = try #require(host.request(command, window: window, current: context, stamp: stamp))
        let result = await host.prepare(request, current: context, stamp: stamp, store: store)
        let plan = try #require(result)
        #expect(plan.session.position == 0.020 && request.restoresPaused)
        let updated = plan.sessionToInstall(personal: true) {
            try queue.listeningSession(owner: $0, position: 0.035, repeatMode: .all)
        }
        let live = try #require(updated)
        #expect(live.position == 0.035 && lists.accepts(command))
        let installed = host.install(plan, current: context, stamp: stamp, store: store) {
            queue.restore(listening: live, tracks: plan.tracks)
        }
        #expect(installed && queue.snapshot.position == 0.035)
        queue.select(queue.snapshot.entries[0].id)
        let rejected = plan.sessionToInstall(personal: true) {
            try queue.listeningSession(owner: $0, position: 0.035, repeatMode: .all)
        }
        #expect(rejected == nil)
    }

    @Test func finalPositionPersistsWhenOrdinaryQueueTakesOver() async throws {
        let page = try await create()
        let plan = try await activate(page)
        #expect(save(position: 0.020))
        await lists.pendingSave?.value
        #expect(save(position: 0.035))
        queue.replace(tracks: [saved.track], startingAt: nil)
        #expect(!save())
        #expect(host.active == nil)
        host.retire()
        await lists.pendingSave?.value
        let reopened = try LibraryStore(root: folder.root)
        let stored = try await reopened.listeningSession(owner: context.owner, in: plan.playback.access)
        let session = try #require(stored)
        let selected = try await reopened.prepareListeningSession(owner: context.owner, revision: session.revision,
                                                                 in: plan.playback.access)
        #expect(selected.session.position == 0.035 && selected.session.currentID == plan.session.currentID)
    }

    @Test func importedNowPlayingSelectionCreatesOnePersonalOccurrenceOnly() async throws {
        let page = try await create()
        _ = try await activate(page, at: 2)
        let entries = queue.snapshot.entries
        let single = try #require(host.copy(entries: entries, current: context, stamp: stamp, occurrence: entries[2].id))
        #expect(host.copy(entries: entries, current: context, stamp: stamp, occurrence: UUID()) == nil)
        try await host.saveCopy(single, title: "One import", entries: entries, current: context, stamp: stamp)
        #expect(lists.selected?.rows.count == 1)
        #expect(lists.selected?.rows.first?.reference == local.reference)
        #expect(lists.selected?.rows.first?.track == local.track)
        #expect(queue.snapshot.entries == entries)
    }
}
#endif
