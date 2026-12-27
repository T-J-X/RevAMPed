import Foundation
import RevAMPedDomain
import Testing
@testable import LibraryStore

private actor ListeningCheckLog {
    var reports: [[Int]] = []
    func record(_ completed: Int, _ total: Int) { reports.append([completed, total]) }
}

struct ListeningSessionStoreTests {
    @Test func progressCountsFilesNotOccurrencesAndNeverCommitsACancelledQueue() async throws {
        let rig = try await ListeningRig(), f = rig.f
        defer { f.close() }
        let store = f.store, access = rig.access
        let list = try await store.createListeningCollection(title: "Repeats", owner: rig.owner,
            references: Array(repeating: rig.imported.reference, count: 5), in: access, allowUpgrade: true)
        let view = try await store.listeningCollection(list.id, in: access)
        let log = ListeningCheckLog()
        let run = try await store.prepareListeningCollection(list, startingAt: view.rows[1].id, in: access) { n, total in
            await log.record(n, total)
        }
        #expect(run.recordings.count == 5)
        #expect(await log.reports == [[0, 1], [1, 1]])
        let revision = try await store.saveListeningSession(run.session, replacing: nil, in: access)
        let snapshot = try await store.listeningSession(owner: list.id.owner, in: access)
        for target in [0, 1] {
            let cancelled = ListeningCheckLog()
            let operation = Task {
                try await store.prepareListeningSession(owner: list.id.owner, revision: revision, in: access) { n, total in
                    await cancelled.record(n, total)
                    if n == target { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }
            await #expect(throws: CancellationError.self) { try await operation.value }
            #expect(await cancelled.reports == (target == 0 ? [[0, 1]] : [[0, 1], [1, 1]]))
            #expect(try await store.listeningSession(owner: list.id.owner, in: access) == snapshot)
            #expect(await store.leases.isEmpty)
        }
        let restored = try await store.prepareListeningSession(owner: list.id.owner, revision: revision, in: access)
        #expect(restored.session == run.session)
    }

    @Test func aCompletedCountCannotAdmitAnEditedListOrClearedSession() async throws {
        let rig = try await ListeningRig(), f = rig.f
        defer { f.close() }
        let store = f.store, access = rig.access
        let list = try await rig.list(personal: true)
        let view = try await store.listeningCollection(list.id, in: access)
        let run = try await store.prepareListeningCollection(list, startingAt: view.rows[0].id, in: access)
        let revision = try await store.saveListeningSession(run.session, replacing: nil, in: access)
        await #expect(throws: ListeningCollectionError.stale) {
            try await store.prepareListeningCollection(list, startingAt: view.rows[0].id, in: access) { n, total in
                if n == total { _ = try? await store.editListeningCollection(list, change: .rename("Changed"), in: access) }
            }
        }
        await #expect(throws: ListeningCollectionError.stale) {
            try await store.prepareListeningSession(owner: list.id.owner, revision: revision, in: access) { n, total in
                if n == total { try? await store.clearListeningSession(owner: list.id.owner, revision: revision, in: access) }
            }
        }
        #expect(try await store.listeningSession(owner: list.id.owner, in: access) == nil)
        #expect(await store.leases.isEmpty)
    }

    @Test func aFreshPerformanceHasItsOwnQueueIDsAndByteCheckedLeases() async throws {
        let rig = try await ListeningRig(), f = rig.f
        defer { f.close() }
        let list = try await rig.list(personal: true)
        let view = try await f.store.listeningCollection(list.id, in: rig.access)
        let expected = view.rows[1].id
        let run = try await f.store.prepareListeningCollection(list, startingAt: expected, in: rig.access)
        let another = try await f.store.prepareListeningCollection(list, startingAt: expected, in: rig.access)
        #expect(run.recordings.map(\.reference) == rig.ordered)
        #expect(run.session.currentID == run.session.entries[1].id)
        #expect(run.session.position == 0)
        #expect(Set(run.session.entries.map(\.id)).isDisjoint(with: view.rows.map(\.id)))
        #expect(Set(run.session.entries.map(\.id)).isDisjoint(with: another.session.entries.map(\.id)))
        for candidate in run.recordings {
            let handle = try await f.store.acquireListeningLease(for: candidate.reference, matching: candidate.track, in: rig.access)
            #expect(try Data(contentsOf: handle.url) == f.original)
            try await f.store.releasePlaybackLease(handle.id)
        }
        await #expect(throws: ListeningCollectionError.incomplete) {
            try await f.store.acquireListeningLease(for: rig.saved.reference, matching: rig.imported.track, in: rig.access)
        }
        #expect(await f.store.leases.isEmpty)
        let updated = try await f.store.editListeningCollection(list, change: .rename("Other"), in: rig.access)
        await #expect(throws: ListeningCollectionError.stale) {
            try await f.store.prepareListeningCollection(list, startingAt: expected, in: rig.access)
        }
        await #expect(throws: ListeningCollectionError.stale) {
            try await f.store.prepareListeningCollection(updated, startingAt: run.session.entries[0].id, in: rig.access)
        }
        #expect(try await f.store.listeningSession(owner: list.id.owner, in: rig.access) == nil)
    }

    @Test func restoreRetainsShuffleAndRepeatWhileStaleWritesCannotReplaceIt() async throws {
        let rig = try await ListeningRig(), f = rig.f
        defer { f.close() }
        let list = try await rig.list()
        let view = try await f.store.listeningCollection(list.id, in: rig.access)
        let play = try await f.store.prepareListeningCollection(list, startingAt: view.rows[2].id, in: rig.access)
        let first = try await f.store.saveListeningSession(play.session, replacing: nil, in: rig.access)
        let entries = play.session.entries
        let value = try ListeningSession(owner: rig.owner, entries: [entries[1], entries[2], entries[0]],
                                         currentID: entries[2].id, position: 0.02, repeatMode: .all, originalOrder: entries.map(\.id))
        let revision = try await f.store.saveListeningSession(value, replacing: first, in: rig.access)
        #expect(first != revision)
        #expect(try await f.store.saveListeningSession(value, replacing: revision, in: rig.access) == revision)
        for stale in [nil, first] {
            await #expect(throws: ListeningCollectionError.stale) {
                try await f.store.saveListeningSession(play.session, replacing: stale, in: rig.access)
            }
        }
        let alternate = ListeningOccurrence(id: entries[0].id, reference: rig.saved.reference)
        let invalid = try ListeningSession(owner: rig.owner, entries: [alternate], currentID: alternate.id)
        await #expect(throws: ListeningCollectionError.stale) {
            try await f.store.saveListeningSession(invalid, replacing: revision, in: rig.access)
        }
        let open = try LibraryStore(root: f.root)
        let paused = try #require(try await open.listeningSession(owner: rig.owner, in: rig.access))
        #expect(paused.originalOrder == entries.map(\.id))
        #expect(paused.position == 0.02)
        #expect(paused.repeatMode == .all)
        #expect(paused.currentID == entries[2].id)
        #expect(try await open.prepareListeningSession(owner: rig.owner, revision: revision, in: rig.access).session == value)
        let locked = try #require(try await open.listeningSession(owner: rig.owner, in: .init(device: f.library)))
        #expect(locked.rows[0].availability == .locked)
        #expect(locked.rows[0].reference == nil)
        await #expect(throws: ListeningCollectionError.incomplete) {
            try await open.prepareListeningSession(owner: rig.owner, revision: revision, in: .init(device: f.library))
        }
        await #expect(throws: ListeningCollectionError.stale) {
            try await open.clearListeningSession(owner: rig.owner, revision: first, in: rig.access)
        }
        try await open.clearListeningSession(owner: rig.owner, revision: revision, in: rig.access)
        #expect(try await open.listeningSession(owner: rig.owner, in: rig.access) == nil)
        #expect(try await open.listeningCollection(list.id, in: rig.access) == view)
    }

    @Test func sameSizeChangedFileKeepsPriorPlaybackUntouched() async throws {
        let rig = try await ListeningRig(), f = rig.f
        defer { f.close() }
        let list = try await rig.list()
        let start = try await f.store.listeningCollection(list.id, in: rig.access).rows[1].id
        let run = try await f.store.prepareListeningCollection(list, startingAt: start, in: rig.access)
        let rev = try await f.store.saveListeningSession(run.session, replacing: nil, in: rig.access)
        let handle = try await f.store.acquireListeningLease(for: rig.saved.reference, matching: rig.saved.track, in: rig.access)
        try await f.store.releasePlaybackLease(handle.id)
        let manifest = try Data(contentsOf: f.manifestURL)
        let timestamp = try #require(try handle.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        var bytes = f.original
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: handle.url)
        try FileManager.default.setAttributes([.modificationDate: timestamp], ofItemAtPath: handle.url.path)
        await #expect(throws: ListeningCollectionError.incomplete) {
            try await f.store.prepareListeningCollection(list, startingAt: start, in: rig.access)
        }
        await #expect(throws: ListeningCollectionError.incomplete) {
            try await f.store.prepareListeningSession(owner: rig.owner, revision: rev, in: rig.access)
        }
        #expect(try Data(contentsOf: f.manifestURL) == manifest)
        #expect(await f.store.leases.isEmpty)
    }

    @Test(arguments: [true, false])
    func listAndAssetFormatsCoexistWhetherOptimizedFirstOrLast(_ optimizeFirst: Bool) async throws {
        let rig = try await ListeningRig(), f = rig.f
        defer { f.close() }
        if optimizeFirst {
            _ = try await f.store.optimizeOriginalStorage(for: f.selection, includingDevice: f.library)
        }
        let list = try await rig.list()
        if !optimizeFirst {
            _ = try await f.store.optimizeOriginalStorage(for: f.selection, includingDevice: f.library)
        }
        let data = try JSONDecoder().decode(StoreManifest.self, from: Data(contentsOf: f.manifestURL))
        #expect(data.version == 3)
        #expect(data.retainedAssetsVersion == 1)
        #expect(try f.copies.count == 1)
        let open = try LibraryStore(root: f.root)
        let view = try await open.listeningCollection(list.id, in: rig.access)
        #expect(view.canPlayAll)
        let handle = try await open.acquireListeningLease(for: rig.saved.reference, matching: rig.saved.track, in: rig.access)
        try await open.deleteListeningCollection(list, in: rig.access)
        try await open.removeRetention("B", account: f.scope.account)
        try await open.removeLocalMusic(rig.record.id, in: f.library)
        #expect(try Data(contentsOf: handle.url) == f.original)
        try await open.releasePlaybackLease(handle.id)
        #expect(try f.copies.isEmpty)
    }
}
