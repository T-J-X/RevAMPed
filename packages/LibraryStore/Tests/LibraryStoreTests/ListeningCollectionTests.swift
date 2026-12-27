import Foundation
import RevAMPedDomain
import Testing
@testable import LibraryStore

struct ListeningRig {
    let f: AssetRig
    let access: ListeningAccess
    let person: PlexListeningPrincipal
    let imported: ListeningCandidate
    let saved: ListeningCandidate
    let record: LocalMusicRecord
    let retained: OfflineTrack

    var owner: ListeningCollectionOwner { .device(f.library) }
    var ordered: [ListeningRecordingReference] { [imported.reference, saved.reference, imported.reference] }

    init() async throws {
        let fixture = try await AssetRig()
        let local = try await fixture.local()
        record = try #require(local.first)
        retained = try await fixture.saved("B")
        f = fixture
        let principal = try PlexListeningPrincipal(bootstrapAccountID: "parent", personID: fixture.scope.account)
        let current = try ListeningAccess(verified: principal, selected: fixture.scope, including: fixture.library)
        let candidates = try await fixture.store.listeningCandidates(in: current)
        imported = try #require(candidates.first(where: { $0.track.id == local[0].track.id }))
        saved = try #require(candidates.first(where: { $0.track.id.key == "B" }))
        person = principal
        access = current
    }

    func list(personal: Bool = false) async throws -> ListeningCollectionSummary {
        try await f.store.createListeningCollection(title: "Late set", owner: personal ? .plex(person) : owner,
                                                     references: ordered, in: access, allowUpgrade: true)
    }
}

struct ListeningCollectionStoreTests {
    @Test func readOnlyVisitAndUnconfirmedCreationLeaveV1Alone() async throws {
        let rig = try await ListeningRig(), f = rig.f
        defer { f.close() }
        let bytes = try Data(contentsOf: f.manifestURL)
        #expect(try await f.store.listeningListsNeedUpgrade(in: rig.access))
        #expect(try await f.store.listeningCollections(owner: rig.owner, in: rig.access).isEmpty)
        await #expect(throws: ListeningCollectionError.upgradeRequired) {
            try await f.store.createListeningCollection(title: "New", owner: rig.owner,
                                                         references: rig.ordered, in: rig.access)
        }
        #expect(try Data(contentsOf: f.manifestURL) == bytes)
        #expect(try JSONDecoder().decode(StoreManifest.self, from: bytes).version == 1)
        let list = try await rig.list()
        let manifest = try JSONDecoder().decode(StoreManifest.self, from: Data(contentsOf: f.manifestURL))
        #expect(manifest.version == 3)
        #expect(manifest.retainedAssetsVersion == nil)
        let shelf = try #require(manifest.listeningShelf)
        let json = try String(decoding: JSONEncoder().encode(shelf), as: UTF8.self)
        for privateValue in [rig.saved.track.title, rig.saved.track.artist, f.source.path, "/library/parts", "artworkPath"] {
            #expect(!json.contains(privateValue))
        }
        #expect(list.count == 3)
        #expect(try f.copies.count == 2)
    }

    @Test func mixedAppendMoveRemoveUndoAndReopenKeepOccurrencesAndPriorQueue() async throws {
        let rig = try await ListeningRig(), f = rig.f
        defer { f.close() }
        let accountEntry = QueueEntry(track: rig.saved.track, playbackPolicy: .downloadedOnly)
        let prior = QueueSnapshot(entries: [accountEntry], currentID: accountEntry.id, position: 0.01)
        try await f.store.saveQueue(prior, account: f.scope.account)
        let start = try await rig.list()
        let first = try await f.store.listeningCollection(start.id, in: rig.access)
        #expect(first.canPlayAll)
        #expect(first.rows.compactMap(\.reference) == rig.ordered)
        let keys = first.rows.map(\.id)
        #expect(Set(keys).count == 3)
        let appended = try await f.store.editListeningCollection(start, change: .append([rig.saved.reference]), in: rig.access)
        let moved = try await f.store.editListeningCollection(appended, change: .move(keys[2], before: keys[0]), in: rig.access)
        let before = try await f.store.listeningCollection(start.id, in: rig.access)
        #expect(Array(before.rows.map(\.id).prefix(3)) == [keys[2], keys[0], keys[1]])
        let removed = try await f.store.editListeningCollection(moved, change: .remove(keys[0]), in: rig.access)
        await #expect(throws: ListeningCollectionError.stale) {
            try await f.store.editListeningCollection(moved, change: .remove(keys[1]), in: rig.access)
        }
        let open = try LibraryStore(root: f.root)
        let restored = try await open.editListeningCollection(removed, change: .undo, in: rig.access)
        #expect(restored.revision != moved.revision)
        #expect(!restored.canUndo)
        let after = try await open.listeningCollection(start.id, in: rig.access)
        #expect(after.rows == before.rows)
        #expect(await open.queue(account: f.scope.account) == prior)
        await #expect(throws: ListeningCollectionError.stale) { try await open.deleteListeningCollection(moved, in: rig.access) }
        try await open.deleteListeningCollection(restored, in: rig.access)
        #expect(try await open.listeningCollections(owner: rig.owner, in: rig.access).isEmpty)
        #expect(try f.copies.count == 2)
    }

    @Test func lockedRowsAndOtherPeopleNeverReceivePrivateMetadata() async throws {
        let rig = try await ListeningRig(), f = rig.f
        defer { f.close() }
        let deviceList = try await rig.list()
        let privateList = try await rig.list(personal: true)
        let device = ListeningAccess(device: f.library)
        let samePersonOtherParent = try PlexListeningPrincipal(bootstrapAccountID: "another", personID: rig.person.personID)
        let other = try ListeningAccess(verified: samePersonOtherParent, selected: f.scope, including: f.library)
        let differentLibrary = PlexLibraryScope(account: f.scope.account, server: f.scope.server, library: "elsewhere")
        let wrongScope = try ListeningAccess(verified: rig.person, selected: differentLibrary, including: f.library)
        for access in [device, other, wrongScope] {
            let value = try await f.store.listeningCollection(deviceList.id, in: access)
            #expect(value.rows.map(\.availability) == [.ready, .locked, .ready])
            #expect(value.rows[1].reference == nil)
            #expect(value.rows[1].track == nil)
            #expect(!value.canPlayAll)
            await #expect(throws: ListeningCollectionError.incomplete) {
                try await f.store.prepareListeningCollection(deviceList, startingAt: value.rows[0].id, in: access)
            }
            await #expect(throws: ListeningCollectionError.unavailable) {
                try await f.store.acquireListeningLease(for: rig.saved.reference, matching: rig.saved.track, in: access)
            }
        }
        for access in [device, other] {
            await #expect(throws: ListeningCollectionError.unavailable) {
                try await f.store.listeningCollection(privateList.id, in: access)
            }
        }
        let local = try await f.store.createListeningCollection(title: "On my phone", owner: rig.owner,
                                                               references: [rig.imported.reference], in: device)
        #expect(try await f.store.listeningCollection(local.id, in: device).canPlayAll)
        await #expect(throws: ListeningCollectionError.incomplete) {
            try await f.store.editListeningCollection(local, change: .append([rig.saved.reference]), in: device)
        }
    }

    @Test func missingRemovedAndUnknownEditionNeverSelectKeepBoth() async throws {
        let rig = try await ListeningRig(), f = rig.f
        defer { f.close() }
        let list = try await rig.list()
        let local = try await f.local()
        #expect(local.count == 2)
        try await f.store.removeLocalMusic(rig.record.id, in: f.library)
        let removed = try await f.store.listeningCollection(list.id, in: rig.access)
        #expect(removed.rows.map(\.availability) == [.removed, .ready, .removed])
        #expect(removed.rows.map(\.reference) == rig.ordered.map(Optional.some))
        let unrelated = try await f.store.listeningCandidates(in: rig.access)
        #expect(unrelated.contains { $0.reference != rig.imported.reference &&
                                     $0.reference.declaresSameOriginalBytes(as: rig.imported.reference) })
        let other = try #require(unrelated.first { $0.id != rig.saved.id })
        let lease = try await f.store.acquireListeningLease(for: other.reference, matching: other.track, in: rig.access)
        try await f.store.releasePlaybackLease(lease.id)
        try FileManager.default.removeItem(at: lease.url)
        let extended = try await f.store.editListeningCollection(list, change: .rename("New name"), in: rig.access)
        #expect(extended.count == 3)
        await #expect(throws: ListeningCollectionError.incomplete) {
            try await f.store.editListeningCollection(extended, change: .append([other.reference]), in: rig.access)
        }
        try await f.store.removeRetention("B", account: f.scope.account)
        let missing = try await f.store.listeningCollection(list.id, in: rig.access)
        #expect(missing.rows.map(\.availability) == [.removed, .needsOriginal, .removed])
        var data = f.original
        data[data.count - 2] ^= 1
        try data.write(to: f.source)
        _ = try await f.saved("B")
        #expect(try await f.store.listeningCollection(list.id, in: rig.access).rows[1].availability == .unknownVersion)
        await #expect(throws: ListeningCollectionError.incomplete) {
            try await f.store.prepareListeningCollection(extended, startingAt: missing.rows[0].id, in: rig.access)
        }
    }
}
