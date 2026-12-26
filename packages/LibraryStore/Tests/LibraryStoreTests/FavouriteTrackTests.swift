import Foundation
import os
import RevAMPedDomain
import Testing
@testable import LibraryStore

private final class FavouriteWriter: Sendable {
    struct State: Sendable { var writes = 0; var reject = false }
    let state = OSAllocatedUnfairLock(initialState: State())
    func write(_ data: Data, _ url: URL) throws {
        let reject = state.withLock { value in value.writes += 1; return value.reject }
        if reject { throw LibraryStoreError.invalidManifest }
        try data.write(to: url, options: .atomic)
    }
    var writes: Int { state.withLock { $0.writes } }
    func fail(_ value: Bool) { state.withLock { $0.reject = value } }
}

private struct FavouriteFixture: Sendable {
    let root: URL
    let writer: FavouriteWriter
    let store: LibraryStore
    var manifestURL: URL { root.appendingPathComponent("library-v1.json") }
    init() throws {
        root = try LocalMusicFixtures.directory(); writer = FavouriteWriter()
        let writer = writer
        store = try LibraryStore(root: root, manifestWriter: { try writer.write($0, $1) })
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
    static func principal(_ account: String = "bootstrap-A", _ person: String = "person-A") throws -> PlexListeningPrincipal {
        try .init(bootstrapAccountID: account, personID: person)
    }
    static func recording(_ key: String = "song", principal: PlexListeningPrincipal? = nil,
                          server: String = "server", library: String = "music") throws -> ListeningRecordingID {
        .plex(try .init(principal: principal ?? self.principal(), serverMachineID: server,
                       libraryID: library, recordingKey: key))
    }
    func deviceRecords(keepBoth: Bool = false) async throws -> (DeviceLibraryID, [LocalMusicRecord]) {
        let library = try await store.deviceLibrary()
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector())
        let first = try LocalMusicFixtures.bytes(root, name: "same.wav", marker: 7)
        let second = try LocalMusicFixtures.bytes(root, name: "same.flac", marker: keepBoth ? 7 : 8)
        let result = try await store.importLocalMusic([first, second], into: library, batchID: UUID(),
            policy: .init(minimumFreeBytes: 0, duplicates: keepBoth ? .keepBoth : .reuseExactOriginal))
        #expect(result.outcomes.allSatisfy { $0.disposition == .imported })
        return (library, await store.localMusic(in: library))
    }
    func protectedOriginal() async throws -> (URL, Data) {
        let source = try LocalMusicFixtures.bytes(root, name: "protected.bin", count: 257, marker: 35)
        let part = MediaPart(id: "original", path: "/library/parts/protected/original.bin", size: 257)
        let track = Track(id: .init(account: "person-A", server: "server", library: "music", key: "protected"),
                          title: "Protected", artist: "Fixture", album: "Fixture", parts: [part])
        let item = try await store.importOriginalFile(source, track: track,
            part: part,
            retentionID: "protected-membership", metadataInspector: { _ in AudioQuality() })
        let lease = try #require(try await store.acquirePlaybackLease(for: track.id))
        #expect(lease.id == item.artifactID)
        let url = lease.url
        try await store.releasePlaybackLease(lease.id)
        return (url, try Data(contentsOf: source))
    }
}

struct FavouriteTrackTests {
    @Test func explicitBooleanNoOpsWriteOnlyChangesAndColdRevisionRemainsPositiveWhenEmpty() async throws {
        let f = try FavouriteFixture(); defer { f.remove() }
        let scope = FavouriteTrackScope.plex(try FavouriteFixture.principal())
        let id = try FavouriteFixture.recording()
        let before = f.writer.writes
        #expect(try await f.store.favouriteTracks(in: scope).revision == 0)
        #expect(try await f.store.setTrackFavourite(false, recordingID: id, in: scope).revision == 0)
        #expect(f.writer.writes == before)
        let added = try await f.store.setTrackFavourite(true, recordingID: id, in: scope)
        #expect(added.scope == scope && added.revision == 1 && added.recordingIDs == [id])
        #expect(try await f.store.setTrackFavourite(true, recordingID: id, in: scope).revision == 1)
        #expect(f.writer.writes == before + 1)
        #expect(try await f.store.setTrackFavourite(false, recordingID: id, in: scope).revision == 2)
        #expect(try await f.store.setTrackFavourite(false, recordingID: id, in: scope).revision == 2)
        #expect(f.writer.writes == before + 2)
        let reopened = try LibraryStore(root: f.root)
        let empty = try await reopened.favouriteTracks(in: scope)
        #expect(empty.revision == 2 && empty.recordingIDs.isEmpty)
        #expect(await reopened.recoveryMessages.isEmpty)
    }

    @Test func CompoundPlexIdentityIsExactAndRevisionIsGlobalAcrossScopes() async throws {
        let f = try FavouriteFixture(); defer { f.remove() }
        let a = try FavouriteFixture.principal(), otherPerson = try FavouriteFixture.principal("bootstrap-A", "person-B")
        let otherAccount = try FavouriteFixture.principal("bootstrap-B", "person-A")
        let samePerson = try [FavouriteFixture.recording(principal: a),
            FavouriteFixture.recording(principal: a, server: "other-server"),
            FavouriteFixture.recording(principal: a, library: "other-library")]
        let ids = try samePerson + [FavouriteFixture.recording(principal: otherPerson), FavouriteFixture.recording(principal: otherAccount)]
        for id in ids {
            guard case .plex(let recording) = id else { Issue.record("Expected Plex fixture"); return }
            try await f.store.setTrackFavourite(true, recordingID: id, in: .plex(recording.principal))
        }
        #expect(try await f.store.favouriteTracks(in: .plex(a)).recordingIDs == Set(samePerson))
        #expect(try await f.store.favouriteTracks(in: .plex(otherPerson)).recordingIDs == [ids[3]])
        #expect(try await f.store.favouriteTracks(in: .plex(otherAccount)).recordingIDs == [ids[4]])
        #expect(try await f.store.favouriteTracks(in: .plex(a)).revision == 5)
        #expect(try await f.store.favouriteTracks(in: .plex(otherPerson)).revision == 5)
        let before = try Data(contentsOf: f.manifestURL)
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await f.store.setTrackFavourite(false, recordingID: ids[3], in: .plex(a))
        }
        #expect(try Data(contentsOf: f.manifestURL) == before)
    }

    @Test(arguments: [false, true]) func genuineLocalRecordingsWithSameNamesOrSameBytesKeepSeparateMembership(keepBoth: Bool) async throws {
        let f = try FavouriteFixture(); defer { f.remove() }
        let (library, records) = try await f.deviceRecords(keepBoth: keepBoth)
        #expect(records.count == 2 && records[0].id != records[1].id)
        #expect(records[0].metadata == records[1].metadata)
        let scope = FavouriteTrackScope.device(library)
        let first = ListeningRecordingID.device(records[0].id), second = ListeningRecordingID.device(records[1].id)
        try await f.store.setTrackFavourite(true, recordingID: first, in: scope)
        #expect(try await f.store.favouriteTracks(in: scope).recordingIDs == [first])
        let remote = try FavouriteFixture.recording()
        try await f.store.setTrackFavourite(true, recordingID: remote, in: .plex(FavouriteFixture.principal()))
        try await f.store.setTrackFavourite(true, recordingID: second, in: scope)
        #expect(try await f.store.favouriteTracks(in: scope).recordingIDs == [first, second])
        try await f.store.setTrackFavourite(false, recordingID: first, in: scope)
        #expect(try await f.store.favouriteTracks(in: scope).recordingIDs == [second])
        #expect(try await f.store.favouriteTracks(in: .plex(FavouriteFixture.principal())).recordingIDs == [remote])
        #expect(await f.store.localMusic(in: library).count == 2)
    }

    @Test(arguments: [false, true]) func foreignOrUnregisteredScopeRejectsEvenAbsentRemoval(registered: Bool) async throws {
        let f = try FavouriteFixture(); defer { f.remove() }
        if registered { _ = try await f.store.deviceLibrary() }
        let foreign = DeviceLibraryID(rawValue: UUID())
        let id = ListeningRecordingID.device(.init(libraryID: foreign, rawValue: UUID()))
        let before = try Data(contentsOf: f.manifestURL), writes = f.writer.writes
        await #expect(throws: LibraryStoreError.invalidScope) { try await f.store.favouriteTracks(in: .device(foreign)) }
        for value in [false, true] {
            await #expect(throws: LibraryStoreError.invalidScope) {
                try await f.store.setTrackFavourite(value, recordingID: id, in: .device(foreign))
            }
        }
        #expect(f.writer.writes == writes)
        #expect(try Data(contentsOf: f.manifestURL) == before)
    }

    @Test func selectedDeviceScopeRejectsUnknownAddsAndForeignOriginsButAllowsAbsentRemoval() async throws {
        let f = try FavouriteFixture(); defer { f.remove() }
        let library = try await f.store.deviceLibrary()
        let unknown = ListeningRecordingID.device(.init(libraryID: library, rawValue: UUID()))
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await f.store.setTrackFavourite(true, recordingID: unknown, in: .device(library))
        }
        #expect(try await f.store.setTrackFavourite(false, recordingID: unknown, in: .device(library)).revision == 0)
        let foreign = ListeningRecordingID.device(.init(libraryID: .init(rawValue: UUID()), rawValue: UUID()))
        let remote = try FavouriteFixture.recording()
        for id in [foreign, remote] {
            await #expect(throws: LibraryStoreError.invalidScope) {
                try await f.store.setTrackFavourite(false, recordingID: id, in: .device(library))
            }
        }
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await f.store.setTrackFavourite(false, recordingID: unknown, in: .plex(FavouriteFixture.principal()))
        }
    }

    @Test func missingOriginalAndRemovedRegistryRecordRemainSavedAndExplicitlyRemovable() async throws {
        let f = try FavouriteFixture(); defer { f.remove() }
        let (library, records) = try await f.deviceRecords()
        let record = records[0], id = ListeningRecordingID.device(record.id)
        try await f.store.setTrackFavourite(true, recordingID: id, in: .device(library))
        let lease = try #require(try await f.store.acquireLocalMusicPlaybackLease(for: record.id, in: library))
        try FileManager.default.removeItem(at: lease.url)
        try await f.store.releasePlaybackLease(lease.id)
        #expect(await f.store.localMusicRecord(for: record.id.mediaID, in: library)?.availability == .missing)
        #expect(try await f.store.setTrackFavourite(true, recordingID: id, in: .device(library)).revision == 1)
        let reopened = try LibraryStore(root: f.root)
        #expect(try await reopened.favouriteTracks(in: .device(library)).recordingIDs == [id])
        try await reopened.removeLocalMusic(record.id, in: library)
        #expect(try await reopened.favouriteTracks(in: .device(library)).recordingIDs == [id])
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await reopened.setTrackFavourite(true, recordingID: id, in: .device(library))
        }
        #expect(try await reopened.setTrackFavourite(false, recordingID: id, in: .device(library)).recordingIDs.isEmpty)
        let absent = ListeningRecordingID.device(.init(libraryID: library, rawValue: UUID()))
        var next = await reopened.manifest
        next.favourites = .init(recordingIDs: [absent], revision: 3)
        try await reopened.commit(next)
        let restored = try LibraryStore(root: f.root)
        #expect(try await restored.favouriteTracks(in: .device(library)).recordingIDs == [absent])
        #expect(try await restored.setTrackFavourite(false, recordingID: absent, in: .device(library)).revision == 4)
    }

    @Test func failedWriterPreservesMembershipRevisionAndRetryUsesSameStore() async throws {
        let f = try FavouriteFixture(); defer { f.remove() }
        let scope = FavouriteTrackScope.plex(try FavouriteFixture.principal())
        let a = try FavouriteFixture.recording("a"), b = try FavouriteFixture.recording("b")
        try await f.store.setTrackFavourite(true, recordingID: a, in: scope)
        let before = try Data(contentsOf: f.manifestURL)
        f.writer.fail(true)
        for (value, id) in [(true, b), (false, a)] {
            do { try await f.store.setTrackFavourite(value, recordingID: id, in: scope); Issue.record("Expected failed save") }
            catch { #expect(error is MusicError) }
            let snapshot = try await f.store.favouriteTracks(in: scope)
            #expect(snapshot.revision == 1 && snapshot.recordingIDs == [a])
            #expect(try Data(contentsOf: f.manifestURL) == before)
        }
        f.writer.fail(false)
        #expect(try await f.store.setTrackFavourite(true, recordingID: b, in: scope).revision == 2)
        let reopened = try LibraryStore(root: f.root)
        #expect(try await reopened.favouriteTracks(in: scope).recordingIDs == [a, b])
    }

    @Test(arguments: [false, true]) func cancellationAtActualEntryPreservesBytesAndDoesNotWrite(value: Bool) async throws {
        let f = try FavouriteFixture(); defer { f.remove() }
        let scope = FavouriteTrackScope.plex(try FavouriteFixture.principal()), id = try FavouriteFixture.recording()
        let gate = LocalMusicFixtureGate()
        let before = try Data(contentsOf: f.manifestURL), writes = f.writer.writes
        let task = Task { await gate.hold(); return try await f.store.setTrackFavourite(value, recordingID: id, in: scope) }
        await gate.wait(); task.cancel(); await gate.release()
        await #expect(throws: MusicError.cancelled) { try await task.value }
        #expect(f.writer.writes == writes)
        #expect(try Data(contentsOf: f.manifestURL) == before)
        #expect(try await f.store.favouriteTracks(in: scope).revision == 0)
    }

    @Test func concurrentWholeMembershipMutationsDoNotLoseOtherRecordingChanges() async throws {
        let f = try FavouriteFixture(); defer { f.remove() }
        let scope = FavouriteTrackScope.plex(try FavouriteFixture.principal())
        let ids = try (0..<20).map { try FavouriteFixture.recording("key-\($0)") }
        let revisions = try await withThrowingTaskGroup(of: UInt64.self) { group in
            for id in ids { group.addTask { try await f.store.setTrackFavourite(true, recordingID: id, in: scope).revision } }
            var values: [UInt64] = []; for try await revision in group { values.append(revision) }; return values.sorted()
        }
        #expect(revisions == (1...20).map(UInt64.init))
        #expect(try await f.store.favouriteTracks(in: scope).recordingIDs == Set(ids))
        let reopened = try LibraryStore(root: f.root)
        #expect(try await reopened.favouriteTracks(in: scope).revision == 20)
        #expect(try await reopened.favouriteTracks(in: scope).recordingIDs == Set(ids))
    }

    @Test func favouritesCommitPreservesLatestQueueBookmarksOutboxAndProtectedOriginal() async throws {
        let f = try FavouriteFixture(); defer { f.remove() }
        let (url, bytes) = try await f.protectedOriginal()
        let track = OutboxFixture.track()
        let entry = QueueEntry(track: track)
        try await f.store.saveQueue(.init(entries: [entry], currentID: entry.id, position: 12), account: "alice")
        try await f.store.saveBookmark(.init(trackID: track.id, sourcePartID: "original", title: "Saved", position: 7), account: "alice")
        try await f.store.installPlaylistMutationSnapshot(OutboxFixture.snapshot())
        let operation = try await f.store.enqueuePlaylistMutation(OutboxFixture.scope, intent: .rename("Pending"))
        let before = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: f.manifestURL)) as? [String: Any])
        let scope = FavouriteTrackScope.plex(try FavouriteFixture.principal())
        try await f.store.setTrackFavourite(true, recordingID: FavouriteFixture.recording(), in: scope)
        var after = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: f.manifestURL)) as? [String: Any])
        after["favourites"] = before["favourites"]
        #expect(NSDictionary(dictionary: before).isEqual(to: after))
        #expect(await f.store.mutationRecord(operation.id)?.status == .pending)
        #expect(try Data(contentsOf: url) == bytes)
        let reopened = try LibraryStore(root: f.root)
        #expect(await reopened.queue(account: "alice").position == 12)
        #expect(await reopened.mutationRecord(operation.id)?.status == .pending)
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test func absentOldFieldDefaultsEmptyWithoutDroppingOtherStateOrBytes() async throws {
        let f = try FavouriteFixture(); defer { f.remove() }
        let (url, bytes) = try await f.protectedOriginal()
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: f.manifestURL)) as? [String: Any])
        object.removeValue(forKey: "favourites")
        try JSONSerialization.data(withJSONObject: object).write(to: f.manifestURL, options: .atomic)
        let reopened = try LibraryStore(root: f.root)
        let snapshot = try await reopened.favouriteTracks(in: .plex(FavouriteFixture.principal()))
        #expect(snapshot.revision == 0 && snapshot.recordingIDs.isEmpty)
        #expect(await reopened.recoveryMessages.isEmpty)
        #expect(await reopened.downloads(account: "person-A").count == 1)
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test(arguments: FavouriteCorruption.allCases) func malformedPresentFieldRecoversExactBytesWithoutDeletingOriginals(corruption: FavouriteCorruption) async throws {
        let f = try FavouriteFixture(); defer { f.remove() }
        let (url, bytes) = try await f.protectedOriginal()
        if corruption == .foreignDevice { _ = try await f.store.deviceLibrary() }
        var manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: f.manifestURL)) as? [String: Any])
        manifest["favourites"] = try corruption.payload()
        let damaged = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
        try damaged.write(to: f.manifestURL, options: .atomic)
        let reopened = try LibraryStore(root: f.root)
        #expect(await reopened.recoveryMessages.count == 1)
        let recovery = try FileManager.default.contentsOfDirectory(at: f.root, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("recovery-") }
        #expect(recovery.count == 1)
        #expect(try Data(contentsOf: #require(recovery.first)) == damaged)
        #expect(try Data(contentsOf: url) == bytes)
        #expect(try await reopened.favouriteTracks(in: .plex(FavouriteFixture.principal())).recordingIDs.isEmpty)
    }

    @Test func sharedCommitValidatorRejectsDuplicatesAndZeroNonemptyBeforeWriter() async throws {
        let f = try FavouriteFixture(); defer { f.remove() }
        let id = try FavouriteFixture.recording()
        let before = try Data(contentsOf: f.manifestURL), writes = f.writer.writes
        for state in [FavouriteTracksState(recordingIDs: [id, id], revision: 1), .init(recordingIDs: [id], revision: 0)] {
            var next = await f.store.manifest; next.favourites = state
            await #expect(throws: LibraryStoreError.invalidManifest) { try await f.store.commit(next) }
        }
        #expect(f.writer.writes == writes)
        #expect(try Data(contentsOf: f.manifestURL) == before)
    }

    @Test func sharedCommitValidatorRejectsAbsentOrForeignDeviceRegistryBeforeWriter() async throws {
        let f = try FavouriteFixture(); defer { f.remove() }
        let foreign = ListeningRecordingID.device(.init(libraryID: .init(rawValue: UUID()), rawValue: UUID()))
        for registered in [false, true] {
            if registered { _ = try await f.store.deviceLibrary() }
            let before = try Data(contentsOf: f.manifestURL), writes = f.writer.writes
            var next = await f.store.manifest; next.favourites = .init(recordingIDs: [foreign], revision: 1)
            await #expect(throws: LibraryStoreError.invalidManifest) { try await f.store.commit(next) }
            #expect(f.writer.writes == writes)
        #expect(try Data(contentsOf: f.manifestURL) == before)
        }
    }

    @Test(arguments: [1, 2], [false, true]) func unsupportedSchemaIsAdmittedBeforeMalformedNewFields(version: Int, malformedJob: Bool) async throws {
        let f = try FavouriteFixture(); defer { f.remove() }
        let (url, bytes) = try await f.protectedOriginal()
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: f.manifestURL)) as? [String: Any])
        object["version"] = version
        if malformedJob {
            let job = DownloadJob(id: UUID(), track: OutboxFixture.track(), retentionID: "fixture", state: .ready,
                bytesReceived: 257, expectedBytes: 257, createdAt: .now,
                completedArtifactID: UUID(), completionKind: .downloaded)
            var partial = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String: Any])
            partial.removeValue(forKey: "completionKind")
            object["jobs"] = [partial]
        } else { object["favourites"] = NSNull() }
        let damaged = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try damaged.write(to: f.manifestURL, options: .atomic)
        let writes = f.writer.writes
        if version == 2 {
            #expect(throws: LibraryStoreError.unsupportedVersion) {
                try LibraryStore(root: f.root, manifestWriter: { try f.writer.write($0, $1) })
            }
            #expect(f.writer.writes == writes)
            #expect(try Data(contentsOf: f.manifestURL) == damaged)
            #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path).allSatisfy { !$0.hasPrefix("recovery-") })
        } else {
            let reopened = try LibraryStore(root: f.root, manifestWriter: { try f.writer.write($0, $1) })
            #expect(await reopened.recoveryMessages.count == 1 && f.writer.writes == writes + 1)
            let recovery = try FileManager.default.contentsOfDirectory(at: f.root, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("recovery-") }
            #expect(try Data(contentsOf: #require(recovery.first)) == damaged)
        }
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test func revisionOverflowRefusesChangesButAllowsTruthfulNoOp() async throws {
        let f = try FavouriteFixture(); defer { f.remove() }
        let id = try FavouriteFixture.recording(), scope = FavouriteTrackScope.plex(try FavouriteFixture.principal())
        var next = await f.store.manifest; next.favourites = .init(recordingIDs: [id], revision: UInt64.max)
        try await f.store.commit(next)
        let before = try Data(contentsOf: f.manifestURL), writes = f.writer.writes
        #expect(try await f.store.setTrackFavourite(true, recordingID: id, in: scope).revision == UInt64.max)
        do { try await f.store.setTrackFavourite(false, recordingID: id, in: scope); Issue.record("Expected exhausted revision") }
        catch { #expect(error is MusicError) }
        #expect(f.writer.writes == writes)
        #expect(try Data(contentsOf: f.manifestURL) == before)
        let reopened = try LibraryStore(root: f.root)
        #expect(try await reopened.favouriteTracks(in: scope).revision == UInt64.max)
    }

    @Test func maximumMembershipRefusesEvictionAndOversizedDecodeOrCommit() async throws {
        let f = try FavouriteFixture(); defer { f.remove() }
        let scope = FavouriteTrackScope.plex(try FavouriteFixture.principal())
        let ids = try (0..<FavouriteTracksState.maximumCount).map { try FavouriteFixture.recording("bounded-\($0)") }
        var next = await f.store.manifest; next.favourites = .init(recordingIDs: ids, revision: 1)
        try await f.store.commit(next)
        let before = try Data(contentsOf: f.manifestURL), writes = f.writer.writes
        let extra = try FavouriteFixture.recording("one-too-many")
        do { try await f.store.setTrackFavourite(true, recordingID: extra, in: scope); Issue.record("Expected membership limit") }
        catch { #expect(error is MusicError) }
        #expect(f.writer.writes == writes)
        #expect(try Data(contentsOf: f.manifestURL) == before)
        next.favourites.recordingIDs.append(extra)
        let oversized = try JSONEncoder().encode(next.favourites)
        #expect(throws: LibraryStoreError.invalidManifest) { try JSONDecoder().decode(FavouriteTracksState.self, from: oversized) }
        await #expect(throws: LibraryStoreError.invalidManifest) { try await f.store.commit(next) }
        #expect(f.writer.writes == writes)
        let removed = try await f.store.setTrackFavourite(false, recordingID: ids[0], in: scope)
        #expect(removed.recordingIDs.count == FavouriteTracksState.maximumCount - 1 && removed.revision == 2)
        #expect(removed.recordingIDs.contains(ids.last!) && !removed.recordingIDs.contains(ids[0]))
    }
}

enum FavouriteCorruption: String, CaseIterable, Sendable {
    case null, missingRevision, missingIDs, nullIDs, nullRevision, duplicate, extraField, futureVersion
    case zeroNonempty, negativeRevision, stringRevision, unknownKind, futureIdentitySchema
    case missingPrincipal, invalidIdentifier, unknownIdentityField, malformedDeviceUUID
    case unregisteredDevice, foreignDevice
    func payload() throws -> Any {
        var id = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(FavouriteFixture.recording())) as? [String: Any])
        var value: [String: Any] = ["recordingIDs": [id], "revision": 1]
        switch self {
        case .null: return NSNull()
        case .missingRevision: value.removeValue(forKey: "revision")
        case .missingIDs: value.removeValue(forKey: "recordingIDs")
        case .nullIDs: value["recordingIDs"] = NSNull()
        case .nullRevision: value["revision"] = NSNull()
        case .duplicate: value["recordingIDs"] = [id, id]
        case .extraField: value["unexpected"] = "must-not-ignore"
        case .futureVersion: value["schema"] = 2
        case .zeroNonempty: value["revision"] = 0
        case .negativeRevision: value["revision"] = -1
        case .stringRevision: value["revision"] = "18446744073709551616"
        case .unknownKind: id["kind"] = "future"; value["recordingIDs"] = [id]
        case .futureIdentitySchema: id["schema"] = 2; value["recordingIDs"] = [id]
        case .missingPrincipal, .invalidIdentifier:
            var recording = try #require(id["recording"] as? [String: Any])
            if self == .missingPrincipal { recording.removeValue(forKey: "principal") }
            else { recording["serverMachineID"] = "https://invalid.test/credential" }
            id["recording"] = recording; value["recordingIDs"] = [id]
        case .unknownIdentityField: id["url"] = "not-a-resource"; value["recordingIDs"] = [id]
        case .malformedDeviceUUID:
            id = ["schema": 1, "kind": "device", "recording": ["schema": 1, "libraryID": "invalid", "recordingID": UUID().uuidString]]
            value["recordingIDs"] = [id]
        case .unregisteredDevice, .foreignDevice:
            value["recordingIDs"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode([
                ListeningRecordingID.device(.init(libraryID: .init(rawValue: UUID()), rawValue: UUID()))
            ]))
        }
        return value
    }
}
