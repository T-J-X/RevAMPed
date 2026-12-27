import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import RevAMPedDomain
import Testing
@testable import LibraryStore

struct LocalMusicFaultTests {
    @Test(arguments: [false, true]) func sameStoreTransientItemOrTerminalCommitFailureRecoversOnNewExplicitImport(terminal: Bool) async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let writes = StoreStateLock(initialState: (count: 0, failAt: Int.max, unavailable: false))
        let store = try LibraryStore(root: root, manifestWriter: { data, url in
            let fail = writes.withLock { state in state.count += 1; return state.unavailable || state.count == state.failAt }
            if fail { throw LocalMusicImportError.storageFailure }; try data.write(to: url, options: .atomic)
        })
        let library = try await store.deviceLibrary()
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector())
        let first = try LocalMusicFixtures.bytes(root, name: "first.audio", marker: 1)
        let second = try LocalMusicFixtures.bytes(root, name: "second.audio", marker: 2)
        let oldBatchID = UUID()
        writes.withLock { $0.failAt = $0.count + (terminal ? 4 : 3) }
        await #expect(throws: LocalMusicImportError.storageFailure) {
            try await store.importLocalMusic([first, second], into: library, batchID: oldBatchID, policy: LocalMusicFixtures.policy)
        }
        let saved = await store.localMusic(in: library)
        #expect(saved.count == (terminal ? 2 : 1))
        let queue = QueueSnapshot(entries: saved.flatMap { [.init(track: $0.track), .init(track: $0.track)] })
        try await store.saveLocalMusicQueue(queue, in: library)
        let beforeRetry = try Data(contentsOf: root.appendingPathComponent("library-v1.json"))
        writes.withLock { $0.unavailable = true }
        await #expect(throws: LocalMusicImportError.storageFailure) {
            try await store.importLocalMusic([second], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        }
        #expect(try Data(contentsOf: root.appendingPathComponent("library-v1.json")) == beforeRetry)
        #expect(await store.localMusicImportBatches(in: library).count == 1)
        #expect(await store.localMusicImportBatches(in: library)[0].state == .running)
        writes.withLock { $0.unavailable = false; $0.failAt = Int.max }
        let newBatch = try await store.importLocalMusic([second], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        #expect(newBatch.state == .completed)
        #expect(newBatch.outcomes[0].disposition == (terminal ? .alreadyPresent : .imported))
        let old = try #require(await store.localMusicImportBatches(in: library).first { $0.id == oldBatchID })
        #expect(old.state == .interrupted)
        #expect(old.outcomes.map(\.disposition) == (terminal ? [.imported, .imported] : [.imported, .cancelled]))
        #expect(await store.localMusic(in: library).count == 2)
        #expect(await store.localMusicQueue(in: library) == queue)
        for record in saved {
            let lease = try #require(await store.acquireLocalMusicPlaybackLease(for: record.id, in: library))
            #expect(try Data(contentsOf: lease.url).count == 32)
            try await store.releasePlaybackLease(lease.id)
        }
        #expect(try Data(contentsOf: first) == Data(repeating: 1, count: 32))
        #expect(try Data(contentsOf: second) == Data(repeating: 2, count: 32))
    }
    @Test func preservedModificationTimeCorruptionIsFullyVerifiedAndReimportRepairsSameRecording() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.bytes(root); let original = try Data(contentsOf: source)
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector())
        _ = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        let record = try #require(await store.localMusic(in: library).first)
        let queue = QueueSnapshot(entries: [.init(track: record.track), .init(track: record.track)])
        try await store.saveLocalMusicQueue(queue, in: library)
        let lease = try #require(await store.acquireLocalMusicPlaybackLease(for: record.id, in: library))
        try await store.releasePlaybackLease(lease.id)
        var before = stat(); #expect(lstat(lease.url.path, &before) == 0)
        let descriptor = try FileHandle(forWritingTo: lease.url)
        try descriptor.write(contentsOf: Data(repeating: 9, count: original.count))
        // Preserve exact nanoseconds rather than FileManager/Date rounding away the
        // adversarial unchanged-timestamp condition this fixture must exercise.
        #if canImport(Darwin)
        let timestamps = [before.st_atimespec, before.st_mtimespec]
        #else
        let timestamps = [before.st_atim, before.st_mtim]
        #endif
        #expect(timestamps.withUnsafeBufferPointer { futimens(descriptor.fileDescriptor, $0.baseAddress) } == 0)
        try descriptor.close()
        // Same inode/size/restored timestamp can pass the deliberately cheap listing stat.
        #expect(await store.localMusic(in: library)[0].availability == .ready)
        await #expect(throws: LocalMusicImportError.corruptOriginal) { try await store.acquireLocalMusicPlaybackLease(for: record.id, in: library) }
        let repaired = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        #expect(repaired.outcomes[0].disposition == .imported && repaired.outcomes[0].recordingID == record.id)
        let restored = try #require(await store.localMusic(in: library).first)
        #expect(restored.id == record.id && restored.artifactID != record.artifactID)
        #expect(await store.localMusicQueue(in: library) == queue)
        let verified = try #require(await store.acquireLocalMusicPlaybackLease(for: record.id, in: library))
        #expect(try Data(contentsOf: verified.url) == original)
        try await store.releasePlaybackLease(verified.id)
        let repeatBatch = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        #expect(repeatBatch.outcomes[0].disposition == .alreadyPresent && repeatBatch.outcomes[0].recordingID == record.id)
        #expect(await store.localMusic(in: library).count == 1)
        #expect(try Data(contentsOf: source) == original)
    }
    @Test func coldReopenCollectsRemovedOriginalAfterProcessLeaseEndsAndKeepsQueueTombstone() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.bytes(root)
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector())
        _ = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        let record = try #require(await store.localMusic(in: library).first)
        let queue = QueueSnapshot(entries: [.init(track: record.track)])
        try await store.saveLocalMusicQueue(queue, in: library)
        let lease = try #require(await store.acquireLocalMusicPlaybackLease(for: record.id, in: library))
        try await store.removeLocalMusic(record.id, in: library)
        #expect(FileManager.default.fileExists(atPath: lease.url.path))
        // Opening the single authority again represents process death: old decoder leases
        // cannot survive. No old actor is subsequently used to rewrite this root.
        let reopened = try LibraryStore(root: root)
        #expect(!FileManager.default.fileExists(atPath: lease.url.path))
        #expect(await reopened.localMusicQueue(in: library) == queue)
        #expect(await reopened.localMusicRecord(for: record.id.mediaID, in: library)?.availability == .removed)
    }
    @Test func actualChunkCancellationDeletesCandidateAndLeavesOriginalByteIdentical() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.bytes(root, count: 2_100_000); let original = try Data(contentsOf: source)
        let media = root.appendingPathComponent("Media"); try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        let control = ManagedOriginalControl(); let copied = StoreStateLock(initialState: Int64(0))
        await #expect(throws: LocalMusicImportError.cancelled) {
            try await ManagedOriginal.copy(source: source, directory: media, maximumBytes: 3_000_000, minimumFreeBytes: 0,
                control: control, environment: .init(availableBytes: { _ in Int64.max }, didCopy: { bytes in copied.withLock { $0 = bytes }; control.cancel() }))
        }
        #expect(copied.withLock { $0 } == 1_048_576)
        #expect(try Data(contentsOf: source) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: media.path).isEmpty)
    }
    @Test func inspectionCannotPublishAnOwnedOriginalChangedWhileAwaitingItsProbe() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.bytes(root)
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        let gate = LocalMusicFixtureGate(); let inspector = LocalMusicFixtureInspector(gate: gate)
        await store.configureLocalMusicFixture(inspector: inspector)
        let task = Task { try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy) }
        await gate.wait()
        let staged = try #require(await inspector.lastURL)
        try Data(repeating: 9, count: 32).write(to: staged)
        await gate.release()
        #expect(try await task.value.outcomes[0].error == .corruptOriginal)
        #expect(await store.localMusic(in: library).isEmpty)
        #expect(try Data(contentsOf: source) == Data(repeating: 1, count: 32))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Media").path).isEmpty)
    }
    @Test func mediaDirectoryReplacedBySymlinkCannotReceiveProtectedCopy() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.bytes(root)
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        let media = root.appendingPathComponent("Media"); try FileManager.default.removeItem(at: media)
        let outside = root.appendingPathComponent("Outside"); try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: media, withDestinationURL: outside)
        await #expect(throws: LocalMusicImportError.storageFailure) { try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
        #expect(try Data(contentsOf: source) == Data(repeating: 1, count: 32))
    }
    @Test func deviceRemovalAndPlexRetentionUseOneCollectorWithoutCrossOriginDeletion() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.wave(root)
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        let part = MediaPart(id: "part", path: "/library/parts/fixture/original.wav")
        let remote = Track(id: .init(account: "home-person", server: "server", library: "music", key: "1"), title: "Remote", artist: "Artist", album: "Album", parts: [part])
        _ = try await store.importOriginalFile(source, track: remote, part: part, retentionID: "keep")
        _ = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        let local = try #require(await store.localMusic(in: library).first)
        let remoteLease = try #require(await store.acquirePlaybackLease(for: remote.id))
        let localLease = try #require(await store.acquireLocalMusicPlaybackLease(for: local.id, in: library))
        try await store.removeRetention("keep", account: remote.id.account)
        #expect(await store.localMusic(in: library).count == 1)
        try await store.removeLocalMusic(local.id, in: library)
        #expect(FileManager.default.fileExists(atPath: remoteLease.url.path) && FileManager.default.fileExists(atPath: localLease.url.path))
        try await store.releasePlaybackLease(remoteLease.id)
        #expect(!FileManager.default.fileExists(atPath: remoteLease.url.path) && FileManager.default.fileExists(atPath: localLease.url.path))
        try await store.releasePlaybackLease(localLease.id)
        #expect(!FileManager.default.fileExists(atPath: localLease.url.path))
    }
    @Test func olderManifestDoesNotImplicitlyCreateDeviceLibraryAndTerminalQueuedRegistryRecovers() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("library-v1.json")
        try Data("{\"version\":1}".utf8).write(to: url)
        let store = try LibraryStore(root: root)
        #expect(await store.savedDeviceLibraryID() == nil)
        let library = try await store.deviceLibrary(); let source = try LocalMusicFixtures.bytes(root)
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector())
        _ = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var device = try #require(object["deviceMusic"] as? [String: Any]); var batches = try #require(device["batches"] as? [[String: Any]])
        var outcomes = try #require(batches[0]["outcomes"] as? [[String: Any]])
        outcomes[0]["disposition"] = "queued"; outcomes[0].removeValue(forKey: "recordingID")
        batches[0]["outcomes"] = outcomes; device["batches"] = batches; object["deviceMusic"] = device
        let invalid = try JSONSerialization.data(withJSONObject: object); try invalid.write(to: url)
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.savedDeviceLibraryID() == nil)
        #expect(await reopened.recoveryMessages.count == 1)
    }
    @Test func missingLibraryAndInvalidLimitsCannotCreateOrStartAnImport() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.bytes(root)
        let store = try LibraryStore(root: root)
        await #expect(throws: LocalMusicImportError.invalidLibrary) { try await store.importLocalMusic([source], into: .init(rawValue: UUID()), batchID: UUID()) }
        #expect(await store.savedDeviceLibraryID() == nil)
        let id = try await store.deviceLibrary()
        await #expect(throws: LocalMusicImportError.invalidPolicy) { try await store.importLocalMusic([source], into: id, batchID: UUID(), policy: .init(maximumFileBytes: 0)) }
        await #expect(throws: LocalMusicImportError.invalidBatch) { try await store.importLocalMusic([], into: id, batchID: UUID()) }
        #expect(await store.localMusicImportBatches(in: id).isEmpty)
    }
    @Test func fileCountLimitExplainsOversizedSelectionsWithoutStagingAnyInput() async throws {
        let root = try LocalMusicFixtures.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.bytes(root)
        let store = try LibraryStore(root: root)
        let id = try await store.deviceLibrary()
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector())
        let limit = LocalMusicImportPolicy.fileLimit
        let selected = Array(repeating: source, count: limit)
        let sameAttemptID = UUID()
        #expect(limit == 256)
        await #expect(throws: LocalMusicImportError.tooManyFiles) {
            try await store.importLocalMusic(selected + [source], into: id, batchID: sameAttemptID)
        }
        await #expect(throws: LocalMusicImportError.tooManyFiles) {
            try await store.importLocalMusic([source, source], into: id, batchID: sameAttemptID,
                                             policy: .init(maximumFiles: 1))
        }
        #expect(await store.localMusicImportBatches(in: id).isEmpty)
        #expect(await store.localMusic(in: id).isEmpty)
        let imported = try await store.importLocalMusic(selected, into: id, batchID: sameAttemptID,
                                                        policy: .init(minimumFreeBytes: 0))
        #expect(imported.state == .completed && imported.outcomes.count == limit)
        #expect(imported.outcomes.first?.disposition == .imported)
        #expect(imported.outcomes.dropFirst().allSatisfy { $0.disposition == .alreadyPresent })
        let cold = try LibraryStore(root: root)
        #expect(await cold.localMusic(in: id).count == 1)
        #expect(await cold.localMusicImportBatches(in: id).first?.outcomes.count == limit)
    }

    @Test func initialCommitFailureStartsNoCopyAndItemCommitFailureKeepsEarlierItems() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let writes = StoreStateLock(initialState: (count: 0, fail: Int.max))
        let store = try LibraryStore(root: root, manifestWriter: { data, url in
            let fail = writes.withLock { $0.count += 1; return $0.count == $0.fail }
            if fail { throw LocalMusicImportError.storageFailure }; try data.write(to: url, options: .atomic)
        })
        let library = try await store.deviceLibrary()
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector())
        let a = try LocalMusicFixtures.bytes(root, name: "first.audio", marker: 1)
        let b = try LocalMusicFixtures.bytes(root, name: "second.audio", marker: 2)
        writes.withLock { $0.fail = $0.count + 1 }
        await #expect(throws: LocalMusicImportError.storageFailure) { try await store.importLocalMusic([a], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy) }
        #expect(await store.localMusicImportBatches(in: library).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Media").path).isEmpty)
        let batchID = UUID()
        writes.withLock { $0.fail = $0.count + 3 } // initial batch, first item, failed second item
        await #expect(throws: LocalMusicImportError.storageFailure) { try await store.importLocalMusic([a, b], into: library, batchID: batchID, policy: LocalMusicFixtures.policy) }
        #expect(await store.localMusic(in: library).count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Media").path).count == 1)
        let reopened = try LibraryStore(root: root)
        let recovered = try #require(await reopened.localMusicImportBatches(in: library).first)
        #expect(recovered.state == .interrupted && recovered.outcomes.map(\.disposition) == [.imported, .cancelled])
        #expect(await reopened.localMusic(in: library).count == 1)
    }
    @Test func cancellationDuringSecondInspectionPreservesFirstAndNeverPublishesLateResult() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let a = try LocalMusicFixtures.bytes(root, name: "first.audio", marker: 1)
        let b = try LocalMusicFixtures.bytes(root, name: "second.audio", marker: 2)
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        let gate = LocalMusicFixtureGate()
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector(gate: gate, holdCall: 2))
        let id = UUID()
        let task = Task { try await store.importLocalMusic([a, b], into: library, batchID: id, policy: LocalMusicFixtures.policy) }
        await gate.wait()
        try await store.cancelLocalMusicImport(id)
        #expect(await store.localMusicImportBatches(in: library)[0].outcomes.map(\.disposition) == [.imported, .cancelled])
        task.cancel(); await gate.release()
        let finished = try await task.value
        #expect(finished.state == .cancelled && finished.outcomes.map(\.disposition) == [.imported, .cancelled])
        #expect(await store.localMusic(in: library).count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Media").path).count == 1)
        #expect(try Data(contentsOf: a) == Data(repeating: 1, count: 32))
        #expect(try Data(contentsOf: b) == Data(repeating: 2, count: 32))
    }
    @Test func callerCancellationAloneFencesHeldResultAndConcurrentBatch() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.bytes(root)
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        let gate = LocalMusicFixtureGate(); await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector(gate: gate))
        let task = Task { try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy) }
        await gate.wait()
        await #expect(throws: LocalMusicImportError.invalidBatch) { try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy) }
        task.cancel(); await gate.release()
        #expect(try await task.value.state == .cancelled)
        #expect(await store.localMusic(in: library).isEmpty)
    }
    @Test func cancellationCommitFailureStillStopsWorkerAndPreservesDurableRecovery() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let fail = StoreStateLock(initialState: false)
        let store = try LibraryStore(root: root, manifestWriter: { data, url in
            if fail.withLock({ $0 }) { throw LocalMusicImportError.storageFailure }; try data.write(to: url, options: .atomic)
        })
        let library = try await store.deviceLibrary(); let source = try LocalMusicFixtures.bytes(root)
        let gate = LocalMusicFixtureGate(); await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector(gate: gate))
        let id = UUID(); let task = Task { try await store.importLocalMusic([source], into: library, batchID: id, policy: LocalMusicFixtures.policy) }
        await gate.wait(); fail.withLock { $0 = true }
        await #expect(throws: LocalMusicImportError.storageFailure) { try await store.cancelLocalMusicImport(id) }
        await gate.release()
        await #expect(throws: LocalMusicImportError.storageFailure) { try await task.value }
        #expect(await store.localMusic(in: library).isEmpty)
        fail.withLock { $0 = false }
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.localMusicImportBatches(in: library)[0].state == .interrupted)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Media").path).isEmpty)
    }
    @Test func lowSpaceAndFileBatchBoundsDiscardOnlyOwnedCandidates() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.bytes(root, count: 2_100_000)
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        let checks = StoreStateLock(initialState: 0)
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector(), environment: .init(availableBytes: { _ in
            checks.withLock { $0 += 1; return $0 < 3 ? Int64.max : 0 }
        }))
        let batch = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        #expect(batch.outcomes[0].error == .insufficientSpace)
        #expect(try Data(contentsOf: source).count == 2_100_000)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Media").path).isEmpty)
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector(), environment: .init(availableBytes: { _ in Int64.max }))
        let limit = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: .init(maximumFileBytes: 100, minimumFreeBytes: 0))
        #expect(limit.outcomes[0].error == .tooLarge)
        let a = try LocalMusicFixtures.bytes(root, name: "small.audio", count: 32)
        let bounded = try await store.importLocalMusic([a, a], into: library, batchID: UUID(), policy: .init(maximumBatchBytes: 48, minimumFreeBytes: 0))
        #expect(bounded.outcomes.map(\.disposition) == [.imported, .failed])
        #expect(bounded.outcomes[1].error == .tooLarge)
    }
    @Test func changedInputAndSymlinkAreRejectedWithoutChangingSourceByImporter() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.bytes(root, count: 2_100_000)
        let mutation = StoreStateLock(initialState: false)
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector(), environment: .init(availableBytes: { _ in Int64.max }, didCopy: { _ in
            if mutation.withLock({ already in if already { return false }; already = true; return true }) {
                let handle = try FileHandle(forWritingTo: source); try handle.seek(toOffset: 0); try handle.write(contentsOf: Data([9])); try handle.close()
            }
        }))
        let batch = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        #expect(batch.outcomes[0].error == .changedInput)
        #expect(try Data(contentsOf: source).first == 9) // Only the fixture's provider mutation wrote the original.
        let link = root.appendingPathComponent("link.audio"); try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        let linked = try await store.importLocalMusic([link], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        #expect(linked.outcomes[0].error == .accessUnavailable)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Media").path).isEmpty)
    }
    @Test func damagedOwnedOriginalStaysVisibleAsMissingAndNeverGetsPlaybackURL() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.bytes(root)
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector())
        _ = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        let record = try #require(await store.localMusic(in: library).first)
        let lease = try #require(await store.acquireLocalMusicPlaybackLease(for: record.id, in: library)); try await store.releasePlaybackLease(lease.id)
        try Data(repeating: 2, count: 32).write(to: lease.url)
        #expect(await store.localMusic(in: library)[0].availability == .missing)
        await #expect(throws: LocalMusicImportError.corruptOriginal) { try await store.acquireLocalMusicPlaybackLease(for: record.id, in: library) }
        let repaired = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        #expect(repaired.outcomes[0].recordingID == record.id)
        #expect(await store.localMusic(in: library)[0].availability == .ready)
    }
    @Test func embeddedReadRemovalAndTaskCancellationRejectLateMaterialAndReleaseLease() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.bytes(root); let result = LocalMusicFixtures.result(artwork: Data([1]), lyrics: "Line")
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector(result: result))
        _ = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        let record = try #require(await store.localMusic(in: library).first)
        let gate = LocalMusicFixtureGate(); await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector(result: result, gate: gate))
        let task = Task { try await store.localMusicArtworkData(for: record.id, in: library) }
        await gate.wait(); try await store.removeLocalMusic(record.id, in: library)
        task.cancel(); await gate.release()
        await #expect(throws: LocalMusicImportError.cancelled) { try await task.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Media").path).isEmpty)
    }
    @Test func corruptRegistryUsesRecoveryCopyAndLeavesProtectedOriginalsUntouched() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.bytes(root)
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector())
        _ = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        let record = try #require(await store.localMusic(in: library).first)
        let lease = try #require(await store.acquireLocalMusicPlaybackLease(for: record.id, in: library))
        let manifestURL = root.appendingPathComponent("library-v1.json")
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        var device = try #require(object["deviceMusic"] as? [String: Any]); var records = try #require(device["records"] as? [[String: Any]])
        records[0]["originalSHA256"] = "not-a-hash"; device["records"] = records; object["deviceMusic"] = device
        let damaged = try JSONSerialization.data(withJSONObject: object); try damaged.write(to: manifestURL)
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.savedDeviceLibraryID() == nil)
        #expect(await reopened.recoveryMessages.count == 1)
        #expect(FileManager.default.fileExists(atPath: lease.url.path))
        let recovery = try #require(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix("recovery-") })
        #expect(try Data(contentsOf: recovery) == damaged)
        try await store.releasePlaybackLease(lease.id)
    }
    @Test func restartCollectsOnlyOwnedUnreferencedCopyAndNeverRestartsImport() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        let media = root.appendingPathComponent("Media")
        let orphan = media.appendingPathComponent("\(UUID()).audio"); try Data([1]).write(to: orphan)
        let unrelated = media.appendingPathComponent("keep.txt"); try Data([2]).write(to: unrelated)
        let outside = root.appendingPathComponent("outside"); try Data([3]).write(to: outside)
        let link = media.appendingPathComponent("\(UUID()).audio"); try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let reopened = try LibraryStore(root: root)
        #expect(await reopened.savedDeviceLibraryID() == library)
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        #expect(FileManager.default.fileExists(atPath: unrelated.path) && FileManager.default.fileExists(atPath: outside.path))
        #expect(try link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
        #expect(await reopened.localMusicImportBatches(in: library).isEmpty)
    }
    @Test func protectedContentFailureRemainsDistinctAndNeverPublishes() async throws {
        let root = try LocalMusicFixtures.directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try LocalMusicFixtures.bytes(root)
        let store = try LibraryStore(root: root); let library = try await store.deviceLibrary()
        await store.configureLocalMusicFixture(inspector: LocalMusicFixtureInspector(failure: .protectedContent))
        let batch = try await store.importLocalMusic([source], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        #expect(batch.outcomes[0].error == .protectedContent)
        #expect(await store.localMusic(in: library).isEmpty)
    }
}
