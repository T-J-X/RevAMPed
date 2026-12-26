import Foundation
import os
import RevAMPedDomain
import Testing
@testable import LibraryStore

private struct DeviceCurationFixture {
    let root: URL
    let store: LibraryStore
    let library: DeviceLibraryID
    let recordings: [LocalMusicID]
    let fail: OSAllocatedUnfairLock<Bool>
    var manifestURL: URL { root.appendingPathComponent("library-v1.json") }
    static func make() async throws -> Self {
        let root = try LocalMusicFixtures.directory()
        let fail = OSAllocatedUnfairLock(initialState: false)
        let store = try LibraryStore(root: root, manifestWriter: { data, url in
            if fail.withLock({ $0 }) { throw LibraryStoreError.invalidManifest }
            try data.write(to: url, options: .atomic)
        })
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector())
        let library = try await store.deviceLibrary()
        let a = try LocalMusicFixtures.bytes(root, name: "A.audio", marker: 1)
        let b = try LocalMusicFixtures.bytes(root, name: "B.audio", marker: 2)
        let batch = try await store.importLocalMusic([a, b, a], into: library, batchID: UUID(),
                                                    policy: .init(minimumFreeBytes: 0, duplicates: .keepBoth))
        let recordings = try batch.outcomes.map { try #require($0.recordingID) }
        return .init(root: root, store: store, library: library, recordings: recordings, fail: fail)
    }
    func bytes() throws -> Data { try Data(contentsOf: manifestURL) }
    func originalBytes() throws -> [String: Data] {
        let files = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Media"), includingPropertiesForKeys: nil)
        return try Dictionary(uniqueKeysWithValues: files.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }
}

struct DeviceMusicCurationStoreTests {
    @Test func actualRegistryCreateAppendRemoveAndCanonicalMovePreserveRepeatedRecordings() async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let a = f.recordings[0], b = f.recordings[1], keepBoth = f.recordings[2]
        let playlist = try await f.store.createDevicePlaylist(title: "  Repeats 🎶  ", recordings: [a, a, b, keepBoth], in: f.library)
        #expect(playlist.title == "Repeats 🎶" && Set(playlist.entries.map(\.id)).count == 4)
        let snapshot = try #require(try await f.store.devicePlaylist(playlist.id, in: f.library))
        #expect(snapshot.entries.map { $0.record.id } == [a, a, b, keepBoth])
        #expect(snapshot.entries[0].record.originalSHA256 == snapshot.entries[3].record.originalSHA256)
        #expect(snapshot.entries[0].record.id != snapshot.entries[3].record.id)
        let additions = [DevicePlaylistEntry(recordingID: b), DevicePlaylistEntry(recordingID: b)]
        let appended = try #require(try await f.store.editDevicePlaylist(playlist.id, in: f.library, intent: .append(additions)))
        let ids = appended.entries.map(\.id)
        let moved = try #require(try await f.store.editDevicePlaylist(playlist.id, in: f.library, intent: .move([ids[5], ids[0]], after: ids[2])))
        #expect(moved.entries.map(\.id) == [ids[1], ids[2], ids[0], ids[5], ids[3], ids[4]])
        let removed = try #require(try await f.store.editDevicePlaylist(playlist.id, in: f.library, intent: .remove([ids[1]])))
        #expect(removed.entries.map(\.id) == [ids[2], ids[0], ids[5], ids[3], ids[4]])
        let front = try #require(try await f.store.editDevicePlaylist(playlist.id, in: f.library, intent: .move([ids[4], ids[3]], after: nil)))
        #expect(front.entries.map(\.id) == [ids[3], ids[4], ids[2], ids[0], ids[5]])
        let reopened = try LibraryStore(root: f.root)
        #expect(try await reopened.devicePlaylist(playlist.id, in: f.library)?.playlist == front)
    }

    @Test func noOpEditsDoNotWriteChangeTimeOrPushUndoEvenWhenWriterFails() async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let playlist = try await f.store.createDevicePlaylist(title: "No-op", recordings: f.recordings, in: f.library)
        let before = try f.bytes(); let journal = try await f.store.devicePlaylistJournal(in: f.library)
        f.fail.withLock { $0 = true }
        for intent: DevicePlaylistIntent in [.append([]), .remove([]), .move([], after: nil), .rename("  No-op  "), .move([playlist.entries[1].id], after: playlist.entries[0].id)] {
            #expect(try await f.store.editDevicePlaylist(playlist.id, in: f.library, intent: intent) == playlist)
        }
        #expect(try f.bytes() == before)
        #expect(try await f.store.devicePlaylistJournal(in: f.library) == journal)
    }

    @Test func fullOccurrenceSetAndTitleValidationFailBeforeAnyMutation() async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let p = try await f.store.createDevicePlaylist(title: "Valid", recordings: f.recordings, in: f.library)
        let before = try f.bytes()
        await #expect(throws: DevicePlaylistError.missingOccurrence) { try await f.store.editDevicePlaylist(p.id, in: f.library, intent: .remove([p.entries[0].id, UUID()])) }
        await #expect(throws: DevicePlaylistError.invalidAnchor) { try await f.store.editDevicePlaylist(p.id, in: f.library, intent: .move([p.entries[0].id], after: p.entries[0].id)) }
        await #expect(throws: DevicePlaylistError.invalidPlaylist) { try await f.store.editDevicePlaylist(p.id, in: f.library, intent: .append([p.entries[0]])) }
        await #expect(throws: DevicePlaylistError.invalidPlaylist) { try await f.store.editDevicePlaylist(p.id, in: f.library, intent: .create) }
        await #expect(throws: DevicePlaylistError.invalidTitle) { try await f.store.editDevicePlaylist(p.id, in: f.library, intent: .rename("Bad\nname")) }
        await #expect(throws: DevicePlaylistError.invalidPlaylist) { try await f.store.createDevicePlaylist(title: "Too many", recordings: Array(repeating: f.recordings[0], count: 10_001), in: f.library) }
        #expect(try f.bytes() == before)
        let bounded = try await f.store.createDevicePlaylist(title: "10,000", recordings: Array(repeating: f.recordings[0], count: 10_000), in: f.library)
        #expect(bounded.entries.count == 10_000 && Set(bounded.entries.map(\.id)).count == 10_000)
        await #expect(throws: DevicePlaylistError.invalidPlaylist) { try await f.store.editDevicePlaylist(bounded.id, in: f.library, intent: .append([.init(recordingID: f.recordings[0])])) }
    }

    @Test func eachEditAndDeleteUndoRestoresExactBasesAcrossColdReopen() async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let p = try await f.store.createDevicePlaylist(title: "Original", recordings: [f.recordings[0], f.recordings[0], f.recordings[1]], in: f.library)
        var bases = [p]; var current = p
        for intent: DevicePlaylistIntent in [.rename("Changed"), .append([.init(recordingID: f.recordings[2])]), .remove([p.entries[0].id]), .move([p.entries[2].id], after: nil)] {
            current = try #require(try await f.store.editDevicePlaylist(p.id, in: f.library, intent: intent)); bases.append(current)
        }
        #expect(try await f.store.editDevicePlaylist(p.id, in: f.library, intent: .delete) == nil)
        var reopened = try LibraryStore(root: f.root)
        #expect(try await reopened.devicePlaylist(p.id, in: f.library) == nil)
        #expect(try await reopened.devicePlaylistJournal(in: f.library).last?.intent == .delete)
        for base in bases.reversed() {
            #expect(try await reopened.undoDevicePlaylistEdit(p.id, in: f.library) == base)
            reopened = try LibraryStore(root: f.root)
            #expect(try await reopened.devicePlaylist(p.id, in: f.library)?.playlist == base)
        }
        #expect(try await reopened.undoDevicePlaylistEdit(p.id, in: f.library) == nil)
        #expect(try await reopened.devicePlaylists(in: f.library).isEmpty)
        #expect(try await reopened.devicePlaylistJournal(in: f.library).isEmpty)
    }

    @Test func deletionUndoKeepsOtherAcceptedEditsAndFormerPositionWherePossible() async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let a = try await f.store.createDevicePlaylist(title: "A", in: f.library)
        let b = try await f.store.createDevicePlaylist(title: "B", in: f.library)
        _ = try await f.store.editDevicePlaylist(a.id, in: f.library, intent: .delete)
        let editedB = try await f.store.editDevicePlaylist(b.id, in: f.library, intent: .rename("B accepted"))
        let c = try await f.store.createDevicePlaylist(title: "C", in: f.library)
        #expect(try await f.store.undoDevicePlaylistEdit(a.id, in: f.library) == a)
        #expect(try await f.store.devicePlaylists(in: f.library) == [a, editedB!, c])
        let reopened = try LibraryStore(root: f.root)
        #expect(try await reopened.undoDevicePlaylistEdit(b.id, in: f.library) == b)
        #expect(try await reopened.devicePlaylists(in: f.library) == [a, b, c])
    }

    @Test(arguments: ["create", "edit", "delete", "undo"])
    func failedAtomicWritesKeepActualBytesMemoryAndJournalThenRecover(action: String) async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let p = try await f.store.createDevicePlaylist(title: "Protected", recordings: f.recordings, in: f.library)
        let prior = try f.bytes(); let playlists = try await f.store.devicePlaylists(in: f.library)
        let journal = try await f.store.devicePlaylistJournal(in: f.library)
        f.fail.withLock { $0 = true }
        await #expect(throws: DevicePlaylistError.storageFailure) {
            switch action {
            case "create": _ = try await f.store.createDevicePlaylist(title: "Failed", in: f.library)
            case "edit": _ = try await f.store.editDevicePlaylist(p.id, in: f.library, intent: .append([.init(recordingID: f.recordings[0])]))
            case "delete": _ = try await f.store.editDevicePlaylist(p.id, in: f.library, intent: .delete)
            default: _ = try await f.store.undoDevicePlaylistEdit(p.id, in: f.library)
            }
        }
        #expect(try f.bytes() == prior)
        #expect(try await f.store.devicePlaylists(in: f.library) == playlists)
        #expect(try await f.store.devicePlaylistJournal(in: f.library) == journal)
        f.fail.withLock { $0 = false }
        _ = try await f.store.editDevicePlaylist(p.id, in: f.library, intent: .rename("Recovered"))
        #expect(try await f.store.devicePlaylist(p.id, in: f.library)?.playlist.title == "Recovered")
        let reopened = try LibraryStore(root: f.root)
        #expect(try await reopened.devicePlaylist(p.id, in: f.library)?.playlist.title == "Recovered")
    }

    @Test func metadataDeletionAndUndoPreserveProtectedOriginalSharedLeaseAndQueue() async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let record = try #require(await f.store.localMusicRecord(for: f.recordings[0].mediaID, in: f.library))
        let lease = try #require(try await f.store.acquireLocalMusicPlaybackLease(for: f.recordings[0], in: f.library))
        let bytes = try Data(contentsOf: lease.url)
        let q = QueueSnapshot(entries: [.init(track: record.track), .init(track: record.track)], position: 0.5)
        try await f.store.saveLocalMusicQueue(q, in: f.library)
        let p = try await f.store.createDevicePlaylist(title: "Metadata", recordings: [record.id, record.id], in: f.library)
        _ = try await f.store.editDevicePlaylist(p.id, in: f.library, intent: .remove([p.entries[0].id]))
        _ = try await f.store.editDevicePlaylist(p.id, in: f.library, intent: .delete)
        _ = try await f.store.undoDevicePlaylistEdit(p.id, in: f.library)
        _ = try await f.store.undoDevicePlaylistEdit(p.id, in: f.library)
        #expect(try Data(contentsOf: lease.url) == bytes)
        #expect(await f.store.localMusicQueue(in: f.library) == q)
        try await f.store.removeLocalMusic(record.id, in: f.library)
        let tombstones = try #require(try await f.store.devicePlaylist(p.id, in: f.library))
        #expect(tombstones.entries.map(\.id) == p.entries.map(\.id))
        #expect(tombstones.entries.allSatisfy { $0.record.availability == .removed })
        #expect(FileManager.default.fileExists(atPath: lease.url.path))
        await #expect(throws: DevicePlaylistError.missingRecording) { try await f.store.editDevicePlaylist(p.id, in: f.library, intent: .append([.init(recordingID: record.id)])) }
        try await f.store.releasePlaybackLease(lease.id)
        #expect(!FileManager.default.fileExists(atPath: lease.url.path))
        #expect(await f.store.localMusicQueue(in: f.library) == q)
    }

    @Test func missingOriginalRowsResolveTruthfullyWithoutDroppingOccurrences() async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let p = try await f.store.createDevicePlaylist(title: "Unavailable", recordings: [f.recordings[0], f.recordings[0]], in: f.library)
        let backup = try await f.store.exportDevicePlaylist(p.id, in: f.library)
        let lease = try #require(try await f.store.acquireLocalMusicPlaybackLease(for: f.recordings[0], in: f.library))
        try FileManager.default.removeItem(at: lease.url)
        let snapshot = try #require(try await f.store.devicePlaylist(p.id, in: f.library))
        #expect(snapshot.entries.map(\.id) == p.entries.map(\.id) && snapshot.entries.allSatisfy { $0.record.availability == .missing })
        let preview = try await f.store.previewDevicePlaylistImport(backup, in: f.library)
        #expect(preview.rows.allSatisfy { $0.unresolvedReason == .missingOriginal })
        await #expect(throws: DevicePlaylistError.unresolvedImport(2)) { try await f.store.importDevicePlaylist(backup, in: f.library) }
        try await f.store.releasePlaybackLease(lease.id)
    }

    @Test func typedLibraryAdmissionRejectsForeignAndForgedIDsWithoutPlexFallback() async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let foreign = DeviceLibraryID(rawValue: UUID())
        let p = try await f.store.createDevicePlaylist(title: "Device", recordings: f.recordings, in: f.library)
        let before = try f.bytes()
        await #expect(throws: DevicePlaylistError.invalidLibrary) { try await f.store.devicePlaylists(in: foreign) }
        await #expect(throws: DevicePlaylistError.invalidLibrary) { try await f.store.devicePlaylist(.init(libraryID: foreign, rawValue: p.id.rawValue), in: f.library) }
        await #expect(throws: DevicePlaylistError.invalidLibrary) { try await f.store.createDevicePlaylist(title: "Foreign", recordings: [.init(libraryID: foreign, rawValue: f.recordings[0].rawValue)], in: f.library) }
        await #expect(throws: DevicePlaylistError.missingRecording) { try await f.store.createDevicePlaylist(title: "Unknown", recordings: [.init(libraryID: f.library, rawValue: UUID())], in: f.library) }
        #expect(try f.bytes() == before)
        #expect(await f.store.localPlaylists(account: f.recordings[0].mediaID.account).isEmpty)
        let emptyRoot = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: emptyRoot) }
        let empty = try LibraryStore(root: emptyRoot)
        await #expect(throws: DevicePlaylistError.invalidLibrary) { try await empty.createDevicePlaylist(title: "No implicit registry", in: f.library) }
        #expect(await empty.savedDeviceLibraryID() == nil)
    }

    @Test func exactScopeBackupRestoresOrderRepeatsAndFreshOccurrenceIDsWithoutCatalogOrURLs() async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let p = try await f.store.createDevicePlaylist(title: "Backup", recordings: [f.recordings[0], f.recordings[2], f.recordings[0]], in: f.library)
        let data = try await f.store.exportDevicePlaylist(p.id, in: f.library); let original = data
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(!text.contains("Media/") && !text.contains("file:") && !text.contains("parts") && !text.contains("artworkPath") && !text.contains("X-Plex-Token"))
        let preview = try await f.store.previewDevicePlaylistImport(data, in: f.library)
        #expect(preview.rows.map(\.id) == p.entries.map(\.id) && preview.matchedCount == 3 && preview.unresolvedCount == 0)
        let restored = try await f.store.importDevicePlaylist(data, title: "  Restored  ", in: f.library)
        #expect(restored.title == "Restored" && restored.id != p.id)
        #expect(restored.entries.map(\.recordingID) == p.entries.map(\.recordingID))
        #expect(Set(restored.entries.map(\.id)).isDisjoint(with: Set(p.entries.map(\.id))))
        #expect(data == original)
        #expect(try await f.store.devicePlaylists(in: f.library).count == 2)
    }

    @Test func previewKeepsInterleavedUnresolvedRowsAndImportRechecksAfterRemoval() async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let p = try await f.store.createDevicePlaylist(title: "Mixed", recordings: [f.recordings[0], f.recordings[1], f.recordings[0], f.recordings[2]], in: f.library)
        let backup = try await f.store.exportDevicePlaylist(p.id, in: f.library)
        var object = try #require(JSONSerialization.jsonObject(with: backup) as? [String: Any])
        var entries = try #require(object["entries"] as? [[String: Any]])
        entries[1]["originalSHA256"] = String(repeating: "0", count: 64)
        var unknown = try #require(entries[3]["recordingID"] as? [String: Any]); unknown["rawValue"] = UUID().uuidString
        entries[3]["recordingID"] = unknown; object["entries"] = entries
        let modified = try JSONSerialization.data(withJSONObject: object)
        let preview = try await f.store.previewDevicePlaylistImport(modified, in: f.library)
        #expect(preview.rows.map(\.id) == p.entries.map(\.id))
        #expect(preview.rows.map(\.unresolvedReason) == [nil, .changedOriginal, nil, .missingRecording])
        let prior = try f.bytes()
        await #expect(throws: DevicePlaylistError.unresolvedImport(2)) { try await f.store.importDevicePlaylist(modified, in: f.library) }
        #expect(try f.bytes() == prior)
        #expect(try await f.store.previewDevicePlaylistImport(backup, in: f.library).unresolvedCount == 0)
        try await f.store.removeLocalMusic(f.recordings[1], in: f.library)
        let afterRemoval = try f.bytes()
        await #expect(throws: DevicePlaylistError.unresolvedImport(1)) { try await f.store.importDevicePlaylist(backup, in: f.library) }
        #expect(try f.bytes() == afterRemoval)
    }

    @Test func foreignLibraryBackupDoesNotChooseIdenticalTargetOriginalByHash() async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let p = try await f.store.createDevicePlaylist(title: "Foreign", recordings: f.recordings, in: f.library)
        let backup = try await f.store.exportDevicePlaylist(p.id, in: f.library)
        let other = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: other.root) }
        let before = try other.bytes()
        let originals = try other.originalBytes()
        await #expect(throws: DevicePlaylistError.invalidLibrary) { try await other.store.previewDevicePlaylistImport(backup, in: other.library) }
        await #expect(throws: DevicePlaylistError.invalidLibrary) { try await other.store.importDevicePlaylist(backup, in: other.library) }
        #expect(try await other.store.devicePlaylists(in: other.library).isEmpty)
        #expect(try await other.store.devicePlaylistJournal(in: other.library).isEmpty)
        #expect(try other.bytes() == before)
        #expect(try other.originalBytes() == originals)
        let reopened = try LibraryStore(root: other.root)
        #expect(try await reopened.devicePlaylists(in: other.library).isEmpty)
        #expect(try await reopened.devicePlaylistJournal(in: other.library).isEmpty)
        #expect(try other.originalBytes() == originals)
    }

    @Test func emptyForeignBackupRejectsWholeEnvelopeWithoutChangingEitherLibrary() async throws {
        let source = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: source.root) }
        let empty = try await source.store.createDevicePlaylist(title: "Empty source", in: source.library)
        let backup = try await source.store.exportDevicePlaylist(empty.id, in: source.library)
        let target = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: target.root) }
        #expect(source.library != target.library)
        let preserved = try await target.store.createDevicePlaylist(title: "Protected target", recordings: [target.recordings[0], target.recordings[2], target.recordings[0]], in: target.library)
        _ = try await target.store.editDevicePlaylist(preserved.id, in: target.library, intent: .rename("Preserve accepted title and undo"))
        let record = try #require(await target.store.localMusicRecord(for: target.recordings[0].mediaID, in: target.library))
        let entries = [QueueEntry(track: record.track), QueueEntry(track: record.track)]
        let queue = QueueSnapshot(entries: entries, currentID: entries[1].id, position: 17)
        try await target.store.saveLocalMusicQueue(queue, in: target.library)
        let lease = try #require(try await target.store.acquireLocalMusicPlaybackLease(for: target.recordings[0], in: target.library))
        let heldBytes = try Data(contentsOf: lease.url)
        let sourceBytes = try source.bytes(), targetBytes = try target.bytes()
        let sourceOriginals = try source.originalBytes(), targetOriginals = try target.originalBytes()
        try #require(sourceOriginals.count == 3)
        try #require(targetOriginals.count == 3)
        let playlists = try await target.store.devicePlaylists(in: target.library)
        let journal = try await target.store.devicePlaylistJournal(in: target.library)
        let records = await target.store.localMusic(in: target.library)

        await #expect(throws: DevicePlaylistError.invalidLibrary) { try await target.store.previewDevicePlaylistImport(backup, in: target.library) }
        await #expect(throws: DevicePlaylistError.invalidLibrary) { try await target.store.importDevicePlaylist(backup, title: "Cannot authorize by renaming", in: target.library) }
        #expect(try source.bytes() == sourceBytes)
        #expect(try target.bytes() == targetBytes)
        #expect(try await target.store.devicePlaylists(in: target.library) == playlists)
        #expect(try await target.store.devicePlaylistJournal(in: target.library) == journal)
        #expect(await target.store.localMusic(in: target.library) == records)
        #expect(await target.store.localMusicQueue(in: target.library) == queue)
        #expect(try source.originalBytes() == sourceOriginals)
        #expect(try target.originalBytes() == targetOriginals)
        #expect(try Data(contentsOf: lease.url) == heldBytes)

        let reopened = try LibraryStore(root: target.root)
        #expect(await reopened.savedDeviceLibraryID() == target.library)
        #expect(try await reopened.devicePlaylists(in: target.library) == playlists)
        #expect(try await reopened.devicePlaylistJournal(in: target.library) == journal)
        #expect(await reopened.localMusicQueue(in: target.library) == queue)
        #expect(try target.originalBytes() == targetOriginals)
        #expect(try source.originalBytes() == sourceOriginals)
        try await target.store.releasePlaybackLease(lease.id)
        #expect(try target.originalBytes() == targetOriginals)
    }

    @Test func emptySameLibraryBackupRestoresWithFreshIdentityAndDurableUndo() async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let original = try await f.store.createDevicePlaylist(title: "Empty same library", in: f.library)
        let backup = try await f.store.exportDevicePlaylist(original.id, in: f.library)
        let record = try #require(await f.store.localMusicRecord(for: f.recordings[0].mediaID, in: f.library))
        let entry = QueueEntry(track: record.track)
        let queue = QueueSnapshot(entries: [entry], currentID: entry.id, position: 23)
        try await f.store.saveLocalMusicQueue(queue, in: f.library)
        let before = try f.bytes(), originals = try f.originalBytes()
        let journal = try await f.store.devicePlaylistJournal(in: f.library)
        let preview = try await f.store.previewDevicePlaylistImport(backup, in: f.library)
        #expect(preview.title == original.title)
        #expect(preview.rows.isEmpty)
        #expect(preview.matchedCount == 0 && preview.unresolvedCount == 0)
        #expect(try f.bytes() == before)
        #expect(try await f.store.devicePlaylistJournal(in: f.library) == journal)

        let restored = try await f.store.importDevicePlaylist(backup, title: "  Restored empty  ", in: f.library)
        #expect(restored.id.libraryID == f.library && restored.id != original.id)
        #expect(restored.title == "Restored empty" && restored.entries.isEmpty)
        #expect(try await f.store.devicePlaylists(in: f.library) == [original, restored])
        let committedJournal = try await f.store.devicePlaylistJournal(in: f.library)
        #expect(committedJournal.dropLast() == journal[...])
        #expect(committedJournal.last?.intent == .create)
        #expect(committedJournal.last?.createdPlaylist == restored)
        #expect(await f.store.localMusicQueue(in: f.library) == queue)
        #expect(try f.originalBytes() == originals)

        let reopened = try LibraryStore(root: f.root)
        #expect(try await reopened.devicePlaylists(in: f.library) == [original, restored])
        #expect(try await reopened.devicePlaylistJournal(in: f.library) == committedJournal)
        #expect(try await reopened.exportDevicePlaylist(original.id, in: f.library) == backup)
        #expect(await reopened.localMusicQueue(in: f.library) == queue)
        #expect(try await reopened.undoDevicePlaylistEdit(restored.id, in: f.library) == nil)
        #expect(try await reopened.devicePlaylists(in: f.library) == [original])
        #expect(try await reopened.devicePlaylistJournal(in: f.library) == journal)
        #expect(try f.originalBytes() == originals)
        #expect(await reopened.localMusicQueue(in: f.library) == queue)
    }

    @Test func backupBoundsVersionsMalformedReferencesAndLegacyEnvelopeAreRejected() async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let p = try await f.store.createDevicePlaylist(title: "Safe", recordings: [f.recordings[0]], in: f.library)
        let backup = try await f.store.exportDevicePlaylist(p.id, in: f.library)
        let prior = try f.bytes()
        await #expect(throws: DevicePlaylistError.invalidBackup) { try await f.store.previewDevicePlaylistImport(Data(repeating: 32, count: 5_242_881), in: f.library) }
        await #expect(throws: DevicePlaylistError.invalidBackup) { try await f.store.previewDevicePlaylistImport(Data("{\"version\":1,\"playlist\":{}}".utf8), in: f.library) }
        var object = try #require(JSONSerialization.jsonObject(with: backup) as? [String: Any]); object["version"] = 2
        let future = try JSONSerialization.data(withJSONObject: object)
        await #expect(throws: DevicePlaylistError.unsupportedBackupVersion) { try await f.store.previewDevicePlaylistImport(future, in: f.library) }
        object["version"] = 1
        let entries = try #require(object["entries"] as? [[String: Any]]); object["entries"] = entries + entries
        let duplicate = try JSONSerialization.data(withJSONObject: object)
        await #expect(throws: DevicePlaylistError.invalidBackup) { try await f.store.previewDevicePlaylistImport(duplicate, in: f.library) }
        var badSHA = entries; badSHA[0]["originalSHA256"] = "not-a-hash"; object["entries"] = badSHA
        let malformed = try JSONSerialization.data(withJSONObject: object)
        await #expect(throws: DevicePlaylistError.invalidBackup) { try await f.store.importDevicePlaylist(malformed, in: f.library) }
        #expect(try f.bytes() == prior)
    }

    @Test func oldDeviceManifestWithoutCurationFieldsDecodesWithSameRegistryAndOriginals() async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        var object = try #require(JSONSerialization.jsonObject(with: f.bytes()) as? [String: Any])
        var device = try #require(object["deviceMusic"] as? [String: Any])
        device.removeValue(forKey: "playlists"); device.removeValue(forKey: "playlistJournal"); object["deviceMusic"] = device
        try JSONSerialization.data(withJSONObject: object).write(to: f.manifestURL, options: .atomic)
        let reopened = try LibraryStore(root: f.root)
        #expect(await reopened.savedDeviceLibraryID() == f.library)
        #expect(try await reopened.devicePlaylists(in: f.library).isEmpty)
        #expect(try await reopened.devicePlaylistJournal(in: f.library).isEmpty)
        let lease = try #require(try await reopened.acquireLocalMusicPlaybackLease(for: f.recordings[0], in: f.library))
        #expect(try Data(contentsOf: lease.url) == Data(repeating: 1, count: 32))
        try await reopened.releasePlaybackLease(lease.id)
    }

    @Test(arguments: ["foreign", "duplicate", "forgedBase", "missingJournal", "duplicateOperation", "missingCreationProof", "forgedCreationProof"])
    func malformedCurationPreservesRecoveryBytesAndProtectedOriginals(kind: String) async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let p = try await f.store.createDevicePlaylist(title: "Original", recordings: f.recordings, in: f.library)
        _ = try await f.store.editDevicePlaylist(p.id, in: f.library, intent: .rename("Renamed"))
        let lease = try #require(try await f.store.acquireLocalMusicPlaybackLease(for: f.recordings[0], in: f.library))
        let original = try Data(contentsOf: lease.url)
        var object = try #require(JSONSerialization.jsonObject(with: f.bytes()) as? [String: Any])
        var state = try #require(object["deviceMusic"] as? [String: Any])
        var playlists = try #require(state["playlists"] as? [[String: Any]])
        var journal = try #require(state["playlistJournal"] as? [[String: Any]])
        switch kind {
        case "foreign":
            var id = try #require(playlists[0]["id"] as? [String: Any]); id["libraryID"] = ["rawValue": UUID().uuidString]; playlists[0]["id"] = id
        case "duplicate":
            let entries = try #require(playlists[0]["entries"] as? [[String: Any]]); playlists[0]["entries"] = entries + entries
        case "forgedBase":
            var base = try #require(journal[1]["base"] as? [String: Any]); base["title"] = "Forged undo target"; journal[1]["base"] = base
        case "missingJournal": journal = []
        case "missingCreationProof": journal[0].removeValue(forKey: "createdPlaylist")
        case "forgedCreationProof":
            var created = try #require(journal[0]["createdPlaylist"] as? [String: Any]); created["title"] = "Forged initial result"; journal[0]["createdPlaylist"] = created
        default: journal.append(journal[1])
        }
        state["playlists"] = playlists; state["playlistJournal"] = journal; object["deviceMusic"] = state
        let corrupt = try JSONSerialization.data(withJSONObject: object); try corrupt.write(to: f.manifestURL, options: .atomic)
        let reopened = try LibraryStore(root: f.root)
        #expect(await reopened.savedDeviceLibraryID() == nil)
        #expect(await !reopened.recoveryMessages.isEmpty)
        let copies = try FileManager.default.contentsOfDirectory(at: f.root, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("recovery-") }
        try #require(copies.count == 1)
        #expect(try Data(contentsOf: copies[0]) == corrupt)
        #expect(try Data(contentsOf: lease.url) == original)
    }

    @Test func cancelledAdmissionCannotCreateOrChangeDurableCuration() async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let before = try f.bytes()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await f.store.createDevicePlaylist(title: "Cancelled", recordings: f.recordings, in: f.library)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try f.bytes() == before)
        #expect(try await f.store.devicePlaylists(in: f.library).isEmpty)
    }

    @Test(arguments: ["emptyPlaylists", "emptyJournal", "emptyBoth", "populatedPlaylists", "populatedJournal", "populatedBoth"])
    func presentNullCurationArraysAlwaysPreserveRecoveryBytesAndEveryOriginal(kind: String) async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        if kind.hasPrefix("populated") {
            let p = try await f.store.createDevicePlaylist(title: "Keep these occurrences", recordings: [f.recordings[0], f.recordings[0], f.recordings[1]], in: f.library)
            _ = try await f.store.editDevicePlaylist(p.id, in: f.library, intent: .rename("Keep this undo history"))
        }
        let media = f.root.appendingPathComponent("Media")
        let originals = try FileManager.default.contentsOfDirectory(at: media, includingPropertiesForKeys: nil)
        let originalBytes = try Dictionary(uniqueKeysWithValues: originals.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
        try #require(originalBytes.count == 3)
        var object = try #require(JSONSerialization.jsonObject(with: f.bytes()) as? [String: Any])
        var device = try #require(object["deviceMusic"] as? [String: Any])
        if kind.hasSuffix("Playlists") || kind.hasSuffix("Both") { device["playlists"] = NSNull() }
        if kind.hasSuffix("Journal") || kind.hasSuffix("Both") { device["playlistJournal"] = NSNull() }
        object["deviceMusic"] = device
        let damaged = try JSONSerialization.data(withJSONObject: object)
        try damaged.write(to: f.manifestURL, options: .atomic)
        let reopened = try LibraryStore(root: f.root)
        #expect(await reopened.savedDeviceLibraryID() == nil)
        #expect(await !reopened.recoveryMessages.isEmpty)
        let copies = try FileManager.default.contentsOfDirectory(at: f.root, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("recovery-") }
        try #require(copies.count == 1)
        #expect(try Data(contentsOf: copies[0]) == damaged)
        let remaining = try FileManager.default.contentsOfDirectory(at: media, includingPropertiesForKeys: nil)
        #expect(try Dictionary(uniqueKeysWithValues: remaining.map { ($0.lastPathComponent, try Data(contentsOf: $0)) }) == originalBytes)
    }

    @Test func genuineNativePCMOriginalRemainsProtectedThroughPlaylistDeletionAndReopen() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.wave(root); let sourceBytes = try Data(contentsOf: source)
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        let imported = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        let recording = try #require(imported.outcomes.first?.recordingID)
        let p = try await store.createDevicePlaylist(title: "Native original", recordings: [recording, recording], in: library)
        _ = try await store.editDevicePlaylist(p.id, in: library, intent: .delete)
        let reopened = try LibraryStore(root: root)
        #expect(try await reopened.undoDevicePlaylistEdit(p.id, in: library) == p)
        let snapshot = try #require(try await reopened.devicePlaylist(p.id, in: library))
        #expect(snapshot.entries.count == 2 && snapshot.entries.allSatisfy { $0.record.decoder.decodedFrames > 0 && $0.record.sourceFormat.codec == "lpcm" })
        let lease = try #require(try await reopened.acquireLocalMusicPlaybackLease(for: recording, in: library))
        #expect(try Data(contentsOf: lease.url) == sourceBytes && Data(contentsOf: source) == sourceBytes)
        try await reopened.releasePlaybackLease(lease.id)
    }

    @Test func deviceEditsLeavePlexLocalCurationQueueAndProtectedDownloadUnchanged() async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let part = MediaPart(id: "fixture-part", path: "/library/parts/fixture/original.wav")
        let track = Track(id: .init(account: "fixture-person", server: "fixture-server", library: "fixture-library", key: "1"), title: "Plex fixture", artist: "Artist", album: "Album", parts: [part])
        let source = try LocalMusicFixtures.wave(f.root)
        let offline = try await f.store.importOriginalFile(source, track: track, part: part, retentionID: "fixture-retention")
        let lease = try #require(await f.store.acquirePlaybackLease(for: track.id))
        let bytes = try Data(contentsOf: lease.url)
        let queue = QueueSnapshot(entries: [.init(track: track), .init(track: track)], position: 0.25)
        try await f.store.saveQueue(queue, account: track.id.account)
        let local = try await f.store.createLocalPlaylist(title: "Plex-only local", account: track.id.account, tracks: [track, track])
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let journal = try encoder.encode(await f.store.playlistJournal(account: track.id.account))
        let device = try await f.store.createDevicePlaylist(title: "Device", recordings: f.recordings, in: f.library)
        _ = try await f.store.editDevicePlaylist(device.id, in: f.library, intent: .delete)
        _ = try await f.store.undoDevicePlaylistEdit(device.id, in: f.library)
        _ = try await f.store.undoDevicePlaylistEdit(device.id, in: f.library)
        #expect(await f.store.localPlaylists(account: track.id.account) == [local])
        #expect(try encoder.encode(await f.store.playlistJournal(account: track.id.account)) == journal)
        #expect(await f.store.queue(account: track.id.account) == queue)
        #expect(await f.store.downloads(account: track.id.account) == [offline])
        #expect(try Data(contentsOf: lease.url) == bytes)
        try await f.store.releasePlaybackLease(lease.id)
    }

    @Test func mixedSequenceMatchesIndependentIndexReferenceAcrossReopens() async throws {
        let f = try await DeviceCurationFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let p = try await f.store.createDevicePlaylist(title: "Sequence", recordings: [f.recordings[0], f.recordings[1], f.recordings[0]], in: f.library)
        var authority = f.store
        var reference = p.entries
        var bases: [[DevicePlaylistEntry]] = []
        for step in 0..<30 {
            let before = reference
            switch step % 3 {
            case 0:
                let entry = DevicePlaylistEntry(recordingID: f.recordings[step % f.recordings.count])
                reference.append(entry)
                _ = try await authority.editDevicePlaylist(p.id, in: f.library, intent: .append([entry]))
            case 1:
                let indexes = [reference.count - 1, 0]
                let selected = indexes.map { reference[$0].id }
                let ordered = indexes.sorted().map { reference[$0] }
                for index in indexes.sorted(by: >) { reference.remove(at: index) }
                reference.insert(contentsOf: ordered, at: 1)
                _ = try await authority.editDevicePlaylist(p.id, in: f.library, intent: .move(selected, after: reference[0].id))
            default:
                let removed = reference.remove(at: 1)
                _ = try await authority.editDevicePlaylist(p.id, in: f.library, intent: .remove([removed.id]))
            }
            if before != reference { bases.append(before) }
            if step % 7 == 6 { authority = try LibraryStore(root: f.root) }
            #expect(try await authority.devicePlaylist(p.id, in: f.library)?.playlist.entries == reference)
        }
        for base in bases.reversed() {
            #expect(try await authority.undoDevicePlaylistEdit(p.id, in: f.library)?.entries == base)
        }
        #expect(try await authority.devicePlaylist(p.id, in: f.library)?.playlist == p)
    }
}
