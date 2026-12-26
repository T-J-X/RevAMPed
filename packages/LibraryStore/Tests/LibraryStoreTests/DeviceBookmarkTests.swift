import Foundation
import os
import RevAMPedDomain
import Testing
@testable import LibraryStore

private struct DeviceBookmarkFixture {
    struct WriterState { var fail = false; var writes = 0; var cancelAfterWrite = false }
    let root: URL
    let store: LibraryStore
    let library: DeviceLibraryID
    let records: [LocalMusicRecord]
    let source: URL
    let writer: OSAllocatedUnfairLock<WriterState>
    var storeRoot: URL { root.appendingPathComponent("Store", isDirectory: true) }
    var manifestURL: URL { storeRoot.appendingPathComponent("library-v1.json") }

    static func make(keepBoth: Bool = true) async throws -> Self {
        let root = try LocalMusicFixtures.directory()
        let writer = OSAllocatedUnfairLock(initialState: WriterState())
        let store = try LibraryStore(root: root.appendingPathComponent("Store"), manifestWriter: { data, url in
            let state = writer.withLock { value in value.writes += 1; return value }
            if state.fail { throw LibraryStoreError.invalidManifest }
            try data.write(to: url, options: .atomic)
            if state.cancelAfterWrite { withUnsafeCurrentTask { $0?.cancel() } }
        })
        // Fictional inspection metadata; real bounded byte copies, hashes and Store commits.
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector())
        let library = try await store.deviceLibrary()
        let source = try LocalMusicFixtures.bytes(root, name: "A.audio", marker: 1)
        let other = try LocalMusicFixtures.bytes(root, name: "B.audio", marker: 2)
        let batch = try await store.importLocalMusic(keepBoth ? [source, other, source] : [source, other], into: library, batchID: UUID(),
            policy: .init(minimumFreeBytes: 0, duplicates: .keepBoth))
        var records: [LocalMusicRecord] = []
        for outcome in batch.outcomes {
            let id = try #require(outcome.recordingID)
            records.append(try #require(await store.localMusicRecord(for: id.mediaID, in: library)))
        }
        return .init(root: root, store: store, library: library, records: records, source: source, writer: writer)
    }

    func create(title: String = "Passage", position: Double = 0.25, index: Int = 0) async throws -> DeviceListeningBookmark {
        try await store.createDeviceBookmark(recording: records[index].id, originalSHA256: records[index].originalSHA256,
                                             title: title, position: position, in: library)
    }
    func bytes() throws -> Data { try Data(contentsOf: manifestURL) }
    func decoded() throws -> StoreManifest { try JSONDecoder().decode(StoreManifest.self, from: bytes()) }
    func originalBytes() throws -> [String: Data] {
        let files = try FileManager.default.contentsOfDirectory(at: storeRoot.appendingPathComponent("Media"), includingPropertiesForKeys: nil)
        return try Dictionary(uniqueKeysWithValues: files.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }
    func originalURL(index: Int = 0) async throws -> URL {
        let lease = try #require(try await store.acquireLocalMusicPlaybackLease(for: records[index].id, in: library))
        try await store.releasePlaybackLease(lease.id)
        return lease.url
    }
}

struct DeviceBookmarkStoreTests {
    @Test func actualStorePassagesEditInPlaceReopenAndPreserveMusicAuthorities() async throws {
        let f = try await DeviceBookmarkFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let record = f.records[0]
        let entries = [QueueEntry(track: record.track), QueueEntry(track: record.track), QueueEntry(track: f.records[1].track)]
        let queue = QueueSnapshot(entries: entries, currentID: entries[1].id, position: 0.4)
        try await f.store.saveLocalMusicQueue(queue, in: f.library)
        let playlist = try await f.store.createDevicePlaylist(title: "Actual device repeats", recordings: [record.id, record.id], in: f.library)
        // Synthetic remote metadata only; device calls never use this account/part fixture.
        let account = "fixture-plex-person"
        let remote = ListeningBookmark(trackID: .init(account: account, server: "fixture-server", library: "music", key: "remote"),
                                       sourcePartID: "fixture-remote-part", title: "Remote passage", position: 3)
        try await f.store.saveBookmark(remote, account: account)
        let protected = try f.originalBytes()
        let journal = try await f.store.devicePlaylistJournal(in: f.library)
        let lease = try #require(try await f.store.acquireLocalMusicPlaybackLease(for: record.id, in: f.library))
        let leaseCounts = await f.store.leases

        let first = try await f.create(title: "  First passage  ")
        let repeated = try await f.create()
        let keepBoth = try await f.create(index: 2)
        #expect(first.title == "First passage" && first.id != repeated.id)
        #expect(keepBoth.recordingID != first.recordingID && keepBoth.originalSHA256 == first.originalSHA256)
        let edited = try await f.store.editDeviceBookmark(first.id, in: f.library, title: "  Renamed 🎶  ", position: 0.5)
        #expect(edited.id == first.id && edited.recordingID == first.recordingID && edited.originalSHA256 == first.originalSHA256)
        #expect(edited.createdAt == first.createdAt && edited.title == "Renamed 🎶" && edited.position == 0.5)
        let list = try await f.store.deviceBookmarks(in: f.library)
        #expect(list.map(\.id) == [first.id, repeated.id, keepBoth.id])
        #expect(list.map(\.bookmark) == [edited, repeated, keepBoth] && list.allSatisfy(\.canAttemptResume))
        #expect(try await f.store.deviceBookmark(first.id, in: f.library) == list[0])
        #expect(try await f.store.removeDeviceBookmark(repeated.id, in: f.library))
        #expect(await f.store.localMusicQueue(in: f.library) == queue)
        #expect(try await f.store.devicePlaylist(playlist.id, in: f.library)?.playlist == playlist)
        #expect(try await f.store.devicePlaylistJournal(in: f.library) == journal)
        #expect(await f.store.bookmarks(account: account) == [remote])
        #expect(await f.store.leases == leaseCounts)
        #expect(try f.originalBytes() == protected)
        try await f.store.releasePlaybackLease(lease.id)

        let reopened = try LibraryStore(root: f.storeRoot)
        #expect(try await reopened.deviceBookmarks(in: f.library).map(\.bookmark) == [edited, keepBoth])
        #expect(await reopened.localMusicQueue(in: f.library) == queue)
        #expect(await reopened.bookmarks(account: account) == [remote])
    }

    @Test(arguments: ["create", "edit", "remove"])
    func writerFailurePreservesExactBytesStateAndOriginalsThenRetryCommits(_ action: String) async throws {
        let f = try await DeviceBookmarkFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let bookmark = try await f.create()
        let before = try f.bytes(), originals = try f.originalBytes()
        let rows = try await f.store.deviceBookmarks(in: f.library)
        let queue = await f.store.localMusicQueue(in: f.library)
        f.writer.withLock { $0.fail = true }
        await #expect(throws: DeviceBookmarkError.storageFailure) {
            switch action {
            case "create": _ = try await f.create(title: "New passage")
            case "edit": _ = try await f.store.editDeviceBookmark(bookmark.id, in: f.library, title: "Changed", position: 0.5)
            default: _ = try await f.store.removeDeviceBookmark(bookmark.id, in: f.library)
            }
        }
        #expect(try f.bytes() == before && (try f.originalBytes()) == originals)
        #expect(try await f.store.deviceBookmarks(in: f.library) == rows)
        #expect(await f.store.localMusicQueue(in: f.library) == queue)
        let untouched = try LibraryStore(root: f.storeRoot)
        #expect(try await untouched.deviceBookmarks(in: f.library) == rows)
        f.writer.withLock { $0.fail = false }
        switch action {
        case "create": _ = try await f.create(title: "New passage")
        case "edit": _ = try await f.store.editDeviceBookmark(bookmark.id, in: f.library, title: "Changed", position: 0.5)
        default: #expect(try await f.store.removeDeviceBookmark(bookmark.id, in: f.library))
        }
        let current = try await f.store.deviceBookmarks(in: f.library)
        let reopened = try LibraryStore(root: f.storeRoot)
        #expect(try await reopened.deviceBookmarks(in: f.library) == current)
        #expect(current.count == (action == "create" ? 2 : action == "edit" ? 1 : 0))
        #expect(try f.originalBytes() == originals)
    }

    @Test func noOpEditAndAbsentRemovalNeverCallFailingWriterOrChangeTime() async throws {
        let f = try await DeviceBookmarkFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let bookmark = try await f.create()
        let before = try f.bytes(), writes = f.writer.withLock { $0.writes }
        f.writer.withLock { $0.fail = true }
        #expect(try await f.store.editDeviceBookmark(bookmark.id, in: f.library, title: "  Passage  ", position: bookmark.position) == bookmark)
        let absent = DeviceBookmarkID(libraryID: f.library, rawValue: UUID())
        #expect(try await f.store.removeDeviceBookmark(absent, in: f.library) == false)
        #expect(try await f.store.deviceBookmark(absent, in: f.library) == nil)
        #expect(try f.bytes() == before && f.writer.withLock { $0.writes } == writes)
    }

    @Test func scopeIdentityAndInvalidInputFailBeforeAnyMutationOrRegistryCreation() async throws {
        let f = try await DeviceBookmarkFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let bookmark = try await f.create()
        let foreign = DeviceLibraryID(rawValue: UUID())
        let foreignBookmark = DeviceBookmarkID(libraryID: foreign, rawValue: bookmark.id.rawValue)
        let before = try f.bytes()
        await #expect(throws: DeviceBookmarkError.invalidLibrary) { try await f.store.deviceBookmarks(in: foreign) }
        await #expect(throws: DeviceBookmarkError.invalidLibrary) { try await f.store.deviceBookmark(foreignBookmark, in: f.library) }
        await #expect(throws: DeviceBookmarkError.invalidLibrary) { try await f.store.editDeviceBookmark(foreignBookmark, in: f.library, title: "Foreign", position: 0) }
        await #expect(throws: DeviceBookmarkError.invalidLibrary) { try await f.store.removeDeviceBookmark(foreignBookmark, in: f.library) }
        await #expect(throws: DeviceBookmarkError.invalidLibrary) {
            try await f.store.createDeviceBookmark(recording: .init(libraryID: foreign, rawValue: UUID()),
                originalSHA256: f.records[0].originalSHA256, title: "Foreign", position: 0, in: f.library)
        }
        await #expect(throws: DeviceBookmarkError.missingRecording) {
            try await f.store.createDeviceBookmark(recording: .init(libraryID: f.library, rawValue: UUID()),
                originalSHA256: f.records[0].originalSHA256, title: "Unknown", position: 0, in: f.library)
        }
        await #expect(throws: DeviceBookmarkError.changedOriginal) {
            try await f.store.createDeviceBookmark(recording: f.records[0].id, originalSHA256: String(repeating: "b", count: 64), title: "Changed", position: 0, in: f.library)
        }
        for position in [Double(-1), .nan, .infinity] {
            await #expect(throws: DeviceBookmarkError.invalidBookmark) { try await f.create(position: position) }
            await #expect(throws: DeviceBookmarkError.invalidBookmark) { try await f.store.editDeviceBookmark(bookmark.id, in: f.library, title: "Invalid", position: position) }
        }
        await #expect(throws: DeviceBookmarkError.invalidTitle) { try await f.create(title: "Bad\nname") }
        await #expect(throws: DeviceBookmarkError.missingBookmark) {
            try await f.store.editDeviceBookmark(.init(libraryID: f.library, rawValue: UUID()), in: f.library, title: "Gone", position: 0)
        }
        #expect(try f.bytes() == before)
        let emptyRoot = f.root.appendingPathComponent("Unselected")
        let empty = try LibraryStore(root: emptyRoot)
        let emptyBytes = try Data(contentsOf: emptyRoot.appendingPathComponent("library-v1.json"))
        await #expect(throws: DeviceBookmarkError.invalidLibrary) { try await empty.deviceBookmarks(in: f.library) }
        await #expect(throws: DeviceBookmarkError.invalidLibrary) {
            try await empty.createDeviceBookmark(recording: f.records[0].id, originalSHA256: f.records[0].originalSHA256, title: "No choice", position: 0, in: f.library)
        }
        #expect(await empty.savedDeviceLibraryID() == nil)
        #expect(try Data(contentsOf: emptyRoot.appendingPathComponent("library-v1.json")) == emptyBytes)
    }

    @Test func cancelledAdmissionCannotReadOrMutateWhileAcceptedCommitSurvivesLaterCancellation() async throws {
        let f = try await DeviceBookmarkFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let bookmark = try await f.create()
        let before = try f.bytes(), writes = f.writer.withLock { $0.writes }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await #expect(throws: CancellationError.self) { try await f.store.deviceBookmarks(in: f.library) }
            await #expect(throws: CancellationError.self) { try await f.store.deviceBookmark(bookmark.id, in: f.library) }
            await #expect(throws: CancellationError.self) { try await f.create() }
            await #expect(throws: CancellationError.self) { try await f.store.editDeviceBookmark(bookmark.id, in: f.library, title: "Cancelled", position: 0.5) }
            await #expect(throws: CancellationError.self) { try await f.store.removeDeviceBookmark(bookmark.id, in: f.library) }
        }
        await cancelled.value
        #expect(try f.bytes() == before && f.writer.withLock { $0.writes } == writes)
        f.writer.withLock { $0.cancelAfterWrite = true }
        let admitted = Task {
            let result = try await f.create(title: "Accepted before cancellation")
            return (result, Task.isCancelled)
        }
        let (committed, wasCancelled) = try await admitted.value
        f.writer.withLock { $0.cancelAfterWrite = false }
        #expect(wasCancelled)
        #expect(try await f.store.deviceBookmark(committed.id, in: f.library)?.bookmark == committed)
        let reopened = try LibraryStore(root: f.storeRoot)
        #expect(try await reopened.deviceBookmarks(in: f.library).map(\.bookmark) == [bookmark, committed])
    }

    @Test func missingRemovedAndOutsideDurationRowsStayEditableWithoutRelinking() async throws {
        let f = try await DeviceBookmarkFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let bookmark = try await f.create()
        let file = try await f.originalURL()
        try FileManager.default.removeItem(at: file)
        let missing = try #require(try await f.store.deviceBookmark(bookmark.id, in: f.library))
        #expect(missing.unavailableReason == .missingOriginal && !missing.canAttemptResume && missing.record?.id == bookmark.recordingID)
        let another = try await f.create(title: "Manual missing passage")
        let edited = try await f.store.editDeviceBookmark(bookmark.id, in: f.library, title: "Retained passage", position: 2)
        #expect(edited.recordingID == bookmark.recordingID && edited.originalSHA256 == bookmark.originalSHA256)
        let outside = try await f.create(title: "Past known duration", position: 2, index: 1)
        #expect(try await f.store.deviceBookmark(outside.id, in: f.library)?.unavailableReason == .outsideDuration)
        try await f.store.removeLocalMusic(bookmark.recordingID, in: f.library)
        let removed = try #require(try await f.store.deviceBookmark(bookmark.id, in: f.library))
        #expect(removed.unavailableReason == .removedRecording && removed.record?.availability == .removed && !removed.canAttemptResume)
        _ = try await f.store.editDeviceBookmark(bookmark.id, in: f.library, title: "Removed but named", position: 0.25)
        await #expect(throws: DeviceBookmarkError.missingRecording) { try await f.create() }
        #expect(try await f.store.removeDeviceBookmark(another.id, in: f.library))
        let reopened = try LibraryStore(root: f.storeRoot)
        #expect(try await reopened.deviceBookmark(bookmark.id, in: f.library)?.unavailableReason == .removedRecording)
    }

    @Test func exactByteRepairRestoresIdentityWhileKeepBothAndDifferentOriginalNeverInheritPassages() async throws {
        let f = try await DeviceBookmarkFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let bookmark = try await f.create()
        let keepBothBookmark = try await f.create(index: 2)
        let file = try await f.originalURL()
        // Same-size corruption must be checked by original acquisition, even if listing permits an attempt.
        let originalSize = try Data(contentsOf: file).count
        try Data(repeating: 9, count: originalSize).write(to: file)
        await #expect(throws: LocalMusicImportError.corruptOriginal) {
            try await f.store.acquireLocalMusicPlaybackLease(for: bookmark.recordingID, in: f.library)
        }
        let repaired = try await f.store.importLocalMusic([f.source], into: f.library, batchID: UUID(), policy: .init(minimumFreeBytes: 0))
        #expect(repaired.outcomes[0].recordingID == bookmark.recordingID)
        #expect(try await f.store.deviceBookmark(bookmark.id, in: f.library)?.canAttemptResume == true)
        #expect(try await f.store.deviceBookmark(keepBothBookmark.id, in: f.library)?.bookmark == keepBothBookmark)
        let both = try await f.store.importLocalMusic([f.source], into: f.library, batchID: UUID(), policy: .init(minimumFreeBytes: 0, duplicates: .keepBoth))
        #expect(both.outcomes[0].recordingID != bookmark.recordingID)
        try await f.store.removeLocalMusic(bookmark.recordingID, in: f.library)
        let other = try LocalMusicFixtures.bytes(f.root, name: "Another edition.audio", marker: 7)
        let edition = try await f.store.importLocalMusic([other], into: f.library, batchID: UUID(), policy: .init(minimumFreeBytes: 0))
        #expect(edition.outcomes[0].recordingID != bookmark.recordingID)
        #expect(try await f.store.deviceBookmark(bookmark.id, in: f.library)?.unavailableReason == .removedRecording)
        let restored = try await f.store.importLocalMusic([f.source], into: f.library, batchID: UUID(), policy: .init(minimumFreeBytes: 0))
        #expect(restored.outcomes[0].recordingID == bookmark.recordingID || restored.outcomes[0].disposition == .alreadyPresent)
        // Another retained Keep Both original may satisfy reuse; it cannot redirect the saved ID.
        let row = try #require(try await f.store.deviceBookmark(bookmark.id, in: f.library))
        #expect(row.bookmark == bookmark && row.record?.id == bookmark.recordingID)
        let reopened = try LibraryStore(root: f.storeRoot)
        #expect(try await reopened.deviceBookmark(bookmark.id, in: f.library)?.bookmark == bookmark)
    }

    @Test func missingAndRemovedExactOriginalReimportRestoresTheSameBookmarkedRecording() async throws {
        let f = try await DeviceBookmarkFixture.make(keepBoth: false); defer { try? FileManager.default.removeItem(at: f.root) }
        let bookmark = try await f.create()
        let sourceBytes = try Data(contentsOf: f.source)
        let file = try await f.originalURL()
        try FileManager.default.removeItem(at: file)
        #expect(try await f.store.deviceBookmark(bookmark.id, in: f.library)?.unavailableReason == .missingOriginal)
        let repaired = try await f.store.importLocalMusic([f.source], into: f.library, batchID: UUID(), policy: .init(minimumFreeBytes: 0))
        #expect(repaired.outcomes[0].recordingID == bookmark.recordingID)
        #expect(try await f.store.deviceBookmark(bookmark.id, in: f.library)?.canAttemptResume == true)
        try await f.store.removeLocalMusic(bookmark.recordingID, in: f.library)
        #expect(try await f.store.deviceBookmark(bookmark.id, in: f.library)?.unavailableReason == .removedRecording)
        let restored = try await f.store.importLocalMusic([f.source], into: f.library, batchID: UUID(), policy: .init(minimumFreeBytes: 0))
        #expect(restored.outcomes[0].recordingID == bookmark.recordingID)
        let lease = try #require(try await f.store.acquireLocalMusicPlaybackLease(for: bookmark.recordingID, in: f.library))
        #expect(try Data(contentsOf: lease.url) == sourceBytes)
        try await f.store.releasePlaybackLease(lease.id)
        let reopened = try LibraryStore(root: f.storeRoot)
        let row = try #require(try await reopened.deviceBookmark(bookmark.id, in: f.library))
        #expect(row.bookmark == bookmark && row.canAttemptResume && row.record?.id == bookmark.recordingID)
    }

    @Test func validMissingRecordingAndChangedEditionReferencesReopenAsUnavailableAndRemainEditable() async throws {
        let f = try await DeviceBookmarkFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let original = try await f.create()
        let changed = DeviceListeningBookmark(id: original.id, recordingID: original.recordingID,
            originalSHA256: String(repeating: "b", count: 64), title: original.title, position: original.position,
            createdAt: original.createdAt, updatedAt: original.updatedAt)
        let missing = DeviceListeningBookmark(id: .init(libraryID: f.library, rawValue: UUID()),
            recordingID: .init(libraryID: f.library, rawValue: UUID()), originalSHA256: original.originalSHA256,
            title: "Unavailable reference", position: 0.25, createdAt: .now, updatedAt: .now)
        var manifest = try f.decoded(); manifest.deviceMusic?.bookmarks = [changed, missing]
        try JSONEncoder().encode(manifest).write(to: f.manifestURL, options: .atomic)
        let reopened = try LibraryStore(root: f.storeRoot)
        #expect(await reopened.recoveryMessages.isEmpty)
        let rows = try await reopened.deviceBookmarks(in: f.library)
        #expect(rows.map(\.unavailableReason) == [.changedOriginal, .missingRecording])
        #expect(rows[0].record?.originalSHA256 == original.originalSHA256 && rows[1].record == nil)
        #expect(rows.allSatisfy { !$0.canAttemptResume })
        let edit = try await reopened.editDeviceBookmark(changed.id, in: f.library, title: "Still this edition", position: 0.5)
        #expect(edit.originalSHA256 == changed.originalSHA256 && edit.recordingID == changed.recordingID)
        #expect(try await reopened.removeDeviceBookmark(missing.id, in: f.library))
    }

    @Test func oldDeviceSnapshotWithoutNewFieldKeepsExistingCurationAndOpensEmptyBookmarks() async throws {
        let f = try await DeviceBookmarkFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let playlist = try await f.store.createDevicePlaylist(title: "Legacy curation", recordings: [f.records[0].id], in: f.library)
        let originals = try f.originalBytes()
        var object = try #require(JSONSerialization.jsonObject(with: f.bytes()) as? [String: Any])
        var state = try #require(object["deviceMusic"] as? [String: Any]); state.removeValue(forKey: "bookmarks")
        object["deviceMusic"] = state
        try JSONSerialization.data(withJSONObject: object).write(to: f.manifestURL, options: .atomic)
        let reopened = try LibraryStore(root: f.storeRoot)
        #expect(await reopened.recoveryMessages.isEmpty)
        #expect(try await reopened.deviceBookmarks(in: f.library).isEmpty)
        #expect(try await reopened.devicePlaylist(playlist.id, in: f.library)?.playlist == playlist)
        #expect(try f.originalBytes() == originals)
    }

    @Test(arguments: ["null", "wrongType", "duplicate", "foreign", "foreignRecording", "badSHA", "negative", "positionString", "badTitle", "missingField"])
    func malformedPresentBookmarkFieldPreservesRecoveryBytesAndProtectedOriginals(_ corruption: String) async throws {
        let f = try await DeviceBookmarkFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        _ = try await f.create()
        let originals = try f.originalBytes()
        var object = try #require(JSONSerialization.jsonObject(with: f.bytes()) as? [String: Any])
        var state = try #require(object["deviceMusic"] as? [String: Any])
        var bookmarks = try #require(state["bookmarks"] as? [[String: Any]])
        switch corruption {
        case "null": state["bookmarks"] = NSNull()
        case "wrongType": state["bookmarks"] = "not-an-array"
        case "duplicate": bookmarks.append(bookmarks[0]); state["bookmarks"] = bookmarks
        case "foreign":
            var id = try #require(bookmarks[0]["id"] as? [String: Any])
            id["libraryID"] = ["rawValue": UUID().uuidString]; bookmarks[0]["id"] = id; state["bookmarks"] = bookmarks
        case "foreignRecording":
            var id = try #require(bookmarks[0]["recordingID"] as? [String: Any])
            id["libraryID"] = ["rawValue": UUID().uuidString]; bookmarks[0]["recordingID"] = id; state["bookmarks"] = bookmarks
        case "badSHA": bookmarks[0]["originalSHA256"] = "not-a-hash"; state["bookmarks"] = bookmarks
        case "negative": bookmarks[0]["position"] = -1; state["bookmarks"] = bookmarks
        case "positionString": bookmarks[0]["position"] = "NaN"; state["bookmarks"] = bookmarks
        case "badTitle": bookmarks[0]["title"] = "bad\nname"; state["bookmarks"] = bookmarks
        default: bookmarks[0].removeValue(forKey: "recordingID"); state["bookmarks"] = bookmarks
        }
        object["deviceMusic"] = state
        let damaged = try JSONSerialization.data(withJSONObject: object)
        try damaged.write(to: f.manifestURL, options: .atomic)
        let reopened = try LibraryStore(root: f.storeRoot)
        #expect(await reopened.recoveryMessages.count == 1)
        #expect(await reopened.savedDeviceLibraryID() == nil)
        let recovery = try #require(FileManager.default.contentsOfDirectory(at: f.storeRoot, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix("recovery-") })
        #expect(try Data(contentsOf: recovery) == damaged && (try f.originalBytes()) == originals)
    }

    @Test func bookmarkCountBoundaryIsValidatedOnReopenAndCreateAdmission() async throws {
        let f = try await DeviceBookmarkFixture.make(); defer { try? FileManager.default.removeItem(at: f.root) }
        let original = try await f.create()
        var manifest = try f.decoded()
        manifest.deviceMusic?.bookmarks = (0..<DeviceListeningBookmark.maximumCount).map { _ in
            .init(id: .init(libraryID: f.library, rawValue: UUID()), recordingID: original.recordingID,
                  originalSHA256: original.originalSHA256, title: original.title, position: original.position,
                  createdAt: original.createdAt, updatedAt: original.updatedAt)
        }
        try JSONEncoder().encode(manifest).write(to: f.manifestURL, options: .atomic)
        let full = try LibraryStore(root: f.storeRoot)
        let before = try f.bytes()
        #expect(try await full.deviceBookmarks(in: f.library).count == DeviceListeningBookmark.maximumCount)
        await #expect(throws: DeviceBookmarkError.limitReached) {
            try await full.createDeviceBookmark(recording: original.recordingID, originalSHA256: original.originalSHA256, title: "Overflow", position: 0, in: f.library)
        }
        #expect(try f.bytes() == before)
        let extra = DeviceListeningBookmark(id: .init(libraryID: f.library, rawValue: UUID()),
            recordingID: original.recordingID, originalSHA256: original.originalSHA256,
            title: original.title, position: original.position, createdAt: original.createdAt, updatedAt: original.updatedAt)
        manifest.deviceMusic?.bookmarks.append(extra)
        let damaged = try JSONEncoder().encode(manifest)
        try damaged.write(to: f.manifestURL, options: .atomic)
        let rejected = try LibraryStore(root: f.storeRoot)
        #expect(await rejected.recoveryMessages.count == 1)
        let recovery = try #require(FileManager.default.contentsOfDirectory(at: f.storeRoot, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix("recovery-") })
        #expect(try Data(contentsOf: recovery) == damaged)
    }
}
