import Foundation
import RevAMPedDomain
import Testing
@testable import LibraryStore

/// Synthetic PCM files enter via the actual foreground import and storage paths.
struct AssetRig {
    let root: URL
    let source: URL
    let original: Data
    let store: LibraryStore
    let library: DeviceLibraryID
    let scope = PlexLibraryScope(account: "person-a", server: "studio", library: "songs")
    var selection: MusicLibraryContext { .plex(scope) }
    var manifestURL: URL { root.appendingPathComponent("library-v1.json") }
    var copies: [URL] {
        get throws {
            try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Media"),
                                                        includingPropertiesForKeys: nil)
        }
    }

    init(writer: @escaping @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) async throws {
        let directory = try LocalMusicFixtures.directory()
        root = directory
        source = try LocalMusicFixtures.wave(directory)
        original = try Data(contentsOf: source)
        store = try LibraryStore(root: directory, manifestWriter: writer)
        library = try await store.deviceLibrary()
    }

    @discardableResult
    func local(_ count: Int = 1, from url: URL? = nil) async throws -> [LocalMusicRecord] {
        var policy = LocalMusicFixtures.policy
        policy.duplicates = .keepBoth
        _ = try await store.importLocalMusic(Array(repeating: url ?? source, count: count),
                                              into: library, batchID: UUID(), policy: policy)
        return await store.localMusic(in: library)
    }

    @discardableResult
    func saved(_ key: String, account: String = "person-a", library: String = "songs",
               from url: URL? = nil, suffix: String = "wav") async throws -> OfflineTrack {
        let part = MediaPart(id: "part-\(key)", path: "/library/parts/\(key)/audio.\(suffix)",
                             size: Int64(original.count))
        let remote = Track(id: .init(account: account, server: "studio", library: library, key: key),
                           title: "One title", artist: "One artist", album: "One album", parts: [part])
        return try await store.importOriginalFile(url ?? source, track: remote, part: part, retentionID: key)
    }

    func close() { try? FileManager.default.removeItem(at: root) }
}

struct AssetReuseTests {
    @Test func keepBothPreservesFavouritesQueueOrderAndIndependentPins() async throws {
        let f = try await AssetRig()
        defer { f.close() }
        let records = try await f.local(3)
        let first = try #require(records.first)
        let second = try #require(records.last)
        let ids = Set(records.map(\.id))
        #expect(ids.count == 3)
        let entries = [first, second, first].map { QueueEntry(track: $0.track, playbackPolicy: .downloadedOnly) }
        let queue = QueueSnapshot(entries: entries, currentID: entries[1].id, position: 0.02)
        try await f.store.saveLocalMusicQueue(queue, in: f.library)
        try await f.store.setTrackFavourite(true, recordingID: .device(second.id), in: .device(f.library))
        let plan = try await f.store.originalStorageSummary(for: .device(f.library))
        #expect(plan.songs == 3 && plan.files == 3 && plan.possibleDuplicateFiles == 2)
        #expect(try f.copies.count == 3)
        let result = try await f.store.optimizeOriginalStorage(for: .device(f.library))
        #expect(result.before == plan)
        #expect(result.verifiedFiles == 3 && result.removedFiles == 2)
        #expect(result.after.songs == 3 && result.after.files == 1)
        #expect(result.after.logicalBytes == Int64(f.original.count * 3))
        #expect(result.after.fileBytes == Int64(f.original.count))
        #expect(result.removedFileBytes == Int64(f.original.count * 2))
        #expect(try f.copies.count == 1)
        let saved = try Data(contentsOf: f.manifestURL)
        let noop = try await f.store.optimizeOriginalStorage(for: .device(f.library))
        #expect(noop.verifiedFiles == 0 && noop.before == result.after)
        #expect(try Data(contentsOf: f.manifestURL) == saved)
        let opened = try LibraryStore(root: f.root)
        #expect(await opened.recoveryMessages.isEmpty)
        #expect(Set(await opened.localMusic(in: f.library).map(\.id)) == ids)
        #expect(await opened.localMusicQueue(in: f.library) == queue)
        #expect(try await opened.favouriteTracks(in: .device(f.library)).recordingIDs == [.device(second.id)])
        let a = try #require(await opened.acquireLocalMusicPlaybackLease(for: first.id, in: f.library))
        let b = try #require(await opened.acquireLocalMusicPlaybackLease(for: second.id, in: f.library))
        #expect(a.url == b.url && a.id == first.artifactID && b.id == second.artifactID && a.id != b.id)
        for id in ids { try await opened.removeLocalMusic(id, in: f.library) }
        #expect(await opened.localMusic(in: f.library).isEmpty)
        try await opened.releasePlaybackLease(b.id)
        #expect(try Data(contentsOf: a.url) == f.original)
        try await opened.releasePlaybackLease(a.id)
        #expect(try f.copies.isEmpty)
        #expect(try Data(contentsOf: f.source) == f.original)
    }

    @Test(arguments: [false, true])
    func explicitJointSelectionPreservesIndependentOwnersAndSamePersonAttribution(removeDeviceFirst: Bool) async throws {
        let f = try await AssetRig()
        defer { f.close() }
        let local = try #require(try await f.local().first)
        let a = try await f.saved("one")
        let b = try await f.saved("two")
        try await f.store.retain(original: a, retentionID: "other")
        let privateCopy = try await f.saved("three", account: "person-b")
        let otherLibrary = try await f.saved("four", library: "archive")
        let narrow = try await f.store.originalStorageSummary(for: f.selection)
        #expect(narrow.songs == 2 && narrow.possibleDuplicateFiles == 1)
        let result = try await f.store.optimizeOriginalStorage(for: f.selection, includingDevice: f.library)
        #expect(result.before.songs == 3 && result.after.files == 1)
        #expect(try f.copies.count == 3)
        let open = try LibraryStore(root: f.root)
        let snapshot = try await open.downloadsSnapshot(account: f.scope.account)
        #expect(Set(snapshot.offlineTracks.map(\.artifactID)) == [a.artifactID, b.artifactID, otherLibrary.artifactID])
        #expect(snapshot.protectedBytes == Int64(f.original.count * 2))
        #expect(await open.retainedBytes(account: f.scope.account) == snapshot.protectedBytes)
        #expect(await open.downloads(account: "person-b") == [privateCopy])
        let remote = try #require(try await open.acquirePlaybackLease(matching: a.track))
        let device = try #require(await open.acquireLocalMusicPlaybackLease(for: local.id, in: f.library))
        let foreign = try #require(try await open.acquirePlaybackLease(matching: privateCopy.track))
        #expect(remote.id == a.artifactID && device.id == local.artifactID && remote.url == device.url)
        #expect(foreign.url != remote.url)
        try await open.releasePlaybackLease(remote.id)
        try await open.releasePlaybackLease(device.id)
        try await open.releasePlaybackLease(foreign.id)
        if removeDeviceFirst { try await open.removeLocalMusic(local.id, in: f.library) }
        for key in ["one", "two"] { try await open.removeRetention(key, account: f.scope.account) }
        let last = try #require(try await open.acquirePlaybackLease(matching: a.track))
        try await open.releasePlaybackLease(last.id)
        try await open.removeRetention("other", account: f.scope.account)
        #expect(try await open.acquirePlaybackLease(matching: a.track) == nil)
        if !removeDeviceFirst {
            let saved = try #require(await open.acquireLocalMusicPlaybackLease(for: local.id, in: f.library))
            #expect(try Data(contentsOf: saved.url) == f.original)
            try await open.releasePlaybackLease(saved.id)
            try await open.removeLocalMusic(local.id, in: f.library)
        }
        #expect(try f.copies.count == 2)
        #expect(await open.downloads(account: "person-b") == [privateCopy])
        #expect(await open.downloads(account: f.scope.account) == [otherLibrary])
    }

    @Test func confirmationIsBoundToStoreAndRevision() async throws {
        let f = try await AssetRig()
        let other = try await AssetRig()
        defer { f.close(); other.close() }
        let first = try #require(try await f.local(2).first)
        let review = try await f.store.reviewOriginalStorage(for: .device(f.library))
        #expect(!review.includesDevice)
        await #expect(throws: OriginalStorageError.changed) { try await other.store.optimizeOriginalStorage(review) }
        try await f.store.setTrackFavourite(true, recordingID: .device(first.id), in: .device(f.library))
        await #expect(throws: OriginalStorageError.changed) { try await f.store.optimizeOriginalStorage(review) }
        let updated = try await f.store.reviewOriginalStorage(for: .device(f.library))
        #expect(try await f.store.optimizeOriginalStorage(updated).removedFiles == 1)
        await #expect(throws: OriginalStorageError.changed) { try await f.store.optimizeOriginalStorage(updated) }
    }

    @Test func futureStagingReusesOnlyWithinOneLibraryAndPreservesAPlayingLease() async throws {
        let f = try await AssetRig()
        defer { f.close() }
        let first = try #require(try await f.local(2).first)
        _ = try await f.store.optimizeOriginalStorage(for: .device(f.library))
        let pin = try #require(await f.store.acquireLocalMusicPlaybackLease(for: first.id, in: f.library))
        let records = try await f.local()
        #expect(records.count == 3)
        #expect(try f.copies.count == 1)
        let a = try await f.saved("a")
        #expect(try f.copies.count == 2)
        let b = try await f.saved("b")
        #expect(a.artifactID != b.artifactID)
        #expect(try f.copies.count == 2)
        let remote = try #require(try await f.store.acquirePlaybackLease(matching: a.track))
        #expect(remote.url != pin.url)
        let old = try #require(try await f.store.acquirePlaybackLease(matching: b.track))
        #expect(old.url == remote.url)
        let replacement = try await f.saved("b")
        #expect(replacement.artifactID != old.id)
        let active = try #require(try await f.store.acquirePlaybackLease(matching: replacement.track))
        #expect(active.url == old.url && active.id == replacement.artifactID)
        _ = try await f.saved("a", account: "person-b")
        _ = try await f.saved("a", library: "archive")
        #expect(try f.copies.count == 4)
        #expect(try Data(contentsOf: pin.url) == f.original)
        for id in [old.id, active.id, remote.id, pin.id] { try await f.store.releasePlaybackLease(id) }
        let joined = try await f.store.reviewOriginalStorage(for: f.selection, includingDevice: f.library)
        #expect(joined.includesDevice && joined.summary.songs == 5 && joined.summary.files == 2)
        #expect(try await f.store.optimizeOriginalStorage(joined).removedFiles == 1)
        #expect(try f.copies.count == 3)
    }

    @Test func damagedPoolDoesNotPoisonAFreshIndependentImport() async throws {
        let f = try await AssetRig()
        defer { f.close() }
        _ = try await f.local(2)
        _ = try await f.store.optimizeOriginalStorage(for: .device(f.library))
        let file = try #require(try f.copies.first)
        try Data(repeating: 3, count: f.original.count).write(to: file)
        let repaired = try #require(try await f.local().first(where: { $0.isPlayable }))
        let lease = try #require(await f.store.acquireLocalMusicPlaybackLease(for: repaired.id, in: f.library))
        #expect(lease.url != file)
        #expect(try Data(contentsOf: lease.url) == f.original)
        try await f.store.releasePlaybackLease(lease.id)
        #expect(try f.copies.count == 2)
    }

    @Test func matchingTitleAndLengthWithDifferentBytesNeverMerge() async throws {
        let f = try await AssetRig()
        defer { f.close() }
        _ = try await f.saved("one")
        let other = f.root.appendingPathComponent("changed.wav")
        var changed = f.original
        changed[changed.count - 1] ^= 1
        try changed.write(to: other)
        _ = try await f.saved("two", from: other)
        let before = try Data(contentsOf: f.manifestURL)
        let result = try await f.store.optimizeOriginalStorage(for: f.selection)
        #expect(result.verifiedFiles == 0 && result.before.possibleDuplicateBytes == 0)
        #expect(try f.copies.count == 2)
        #expect(try Data(contentsOf: f.manifestURL) == before)
        #expect(await f.store.manifest.version == 1)
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await f.store.optimizeOriginalStorage(for: f.selection, includingDevice: .init(rawValue: UUID()))
        }
    }

    @Test func corruptSameSizeCandidateKeepsEveryOtherCopyAndDoesNotUpgrade() async throws {
        let f = try await AssetRig()
        defer { f.close() }
        _ = try await f.local(2)
        let before = try Data(contentsOf: f.manifestURL)
        let file = try #require(try f.copies.first)
        let date = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        try Data(repeating: 7, count: f.original.count).write(to: file)
        if let date { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path) }
        await #expect(throws: OriginalStorageError.unavailable) {
            try await f.store.optimizeOriginalStorage(for: .device(f.library))
        }
        #expect(try Data(contentsOf: f.manifestURL) == before)
        #expect(try f.copies.count == 2)
        #expect(try f.copies.map { try Data(contentsOf: $0) }.filter { $0 == f.original }.count == 1)
    }

    @Test(arguments: ["lease", "change", "cancel", "replace"])
    func rechecksStateAndBothFilesAfterSuspension(reason: String) async throws {
        let f = try await AssetRig()
        defer { f.close() }
        let device = try #require(try await f.local(2).first)
        let gate = LocalMusicFixtureGate()
        let work = Task {
            try await f.store.optimizeOriginalStorage(for: .device(f.library), includingDevice: nil) {
                await gate.hold()
            }
        }
        await gate.wait()
        await #expect(throws: OriginalStorageError.busy) {
            try await f.store.optimizeOriginalStorage(for: .device(f.library))
        }
        var pin: UUID?
        if reason == "lease" {
            pin = try #require(await f.store.acquireLocalMusicPlaybackLease(for: device.id, in: f.library)).id
        } else if reason == "change" {
            // An ABA mutation restores the old membership with a new revision.
            for desired in [true, false] {
                try await f.store.setTrackFavourite(desired, recordingID: .device(device.id), in: .device(f.library))
            }
        } else if reason == "cancel" {
            work.cancel()
        } else {
            let candidate = try #require(try f.copies.last)
            try f.original.write(to: candidate, options: .atomic)
        }
        let before = try Data(contentsOf: f.manifestURL)
        await gate.release()
        if reason == "cancel" {
            await #expect(throws: CancellationError.self) { try await work.value }
        } else {
            let expected: OriginalStorageError = reason == "lease" ? .busy : .changed
            await #expect(throws: expected) { try await work.value }
        }
        #expect(try Data(contentsOf: f.manifestURL) == before)
        #expect(try f.copies.count == 2)
        if let pin { try await f.store.releasePlaybackLease(pin) }
        let result = try await f.store.optimizeOriginalStorage(for: .device(f.library))
        #expect(result.removedFiles == 1)
    }

    @Test(arguments: [false, true])
    func writerFailureBeforeOrAfterAtomicReplacementLeavesBothFilesUntilReopen(after: Bool) async throws {
        let armed = StoreStateLock(initialState: false)
        let f = try await AssetRig { data, url in
            let fail = armed.withLock { $0 }
            if fail && !after { throw LocalMusicImportError.storageFailure }
            try data.write(to: url, options: .atomic)
            if fail { throw LocalMusicImportError.storageFailure }
        }
        defer { f.close() }
        _ = try await f.local(2)
        armed.withLock { $0 = true }
        await #expect(throws: MusicError.self) {
            try await f.store.optimizeOriginalStorage(for: .device(f.library))
        }
        #expect(try f.copies.count == 2)
        #expect(await f.store.manifestRequiresReopen == after)
        let opened = try LibraryStore(root: f.root)
        #expect(await opened.localMusic(in: f.library).count == 2)
        #expect(try f.copies.count == (after ? 1 : 2))
        for file in try f.copies { #expect(try Data(contentsOf: file) == f.original) }
    }

    @Test func unknownAssetVersionAndConflictingBindingPreserveRecoveryMaterial() async throws {
        let f = try await AssetRig()
        defer { f.close() }
        _ = try await f.local(2)
        _ = try await f.store.optimizeOriginalStorage(for: .device(f.library))
        var body = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: f.manifestURL)) as? [String: Any])
        body["retainedAssetsVersion"] = 2
        let future = try JSONSerialization.data(withJSONObject: body)
        try future.write(to: f.manifestURL)
        #expect(throws: LibraryStoreError.unsupportedVersion) { try LibraryStore(root: f.root) }
        #expect(try Data(contentsOf: f.manifestURL) == future)
        body["retainedAssetsVersion"] = 1
        var registry = try #require(body["deviceMusic"] as? [String: Any])
        var originals = try #require(registry["originals"] as? [[String: Any]])
        originals[0]["filename"] = UUID().uuidString + ".wav"
        registry["originals"] = originals
        body["deviceMusic"] = registry
        try JSONSerialization.data(withJSONObject: body).write(to: f.manifestURL)
        let recovered = try LibraryStore(root: f.root)
        #expect(await recovered.recoveryMessages.count == 1)
        _ = try await recovered.deviceLibrary()
        _ = try LibraryStore(root: f.root)
        #expect(try f.copies.count == 1)
        #expect(try f.copies.map { try Data(contentsOf: $0) } == [f.original])
    }
}

extension AssetReuseTests {
    @Test func removingOneReviewedCopyCannotDeleteAnotherOwnerOrReplacement() async throws {
        let rig = try await AssetRig()
        defer { rig.close() }
        let first = try await rig.saved("first")
        let account = first.id.account
        let second = try await rig.saved("second")
        try await rig.store.retain(original: second, retentionID: "first")
        let set = DownloadCollection(id: "set", account: account, title: "Keep",
                                     kind: .playlist, tracks: [first.track, first.track])
        try await rig.store.saveDownloadCollection(set)
        let before = try await rig.store.downloadsSnapshot(account: account)
        #expect(before.retains(first.artifactID, for: "first") && before.retains(first.artifactID, for: "set"))
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await rig.store.removeRetention("set", account: account, matching: first)
        }
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await rig.store.removeRetention("first", account: "other", matching: first)
        }
        try await rig.store.removeRetention("first", account: account, matching: first)
        let group = try await rig.store.downloadsSnapshot(account: account)
        #expect(group.offlineTracks.count == 2 && group.collections.count == 1)
        #expect(!group.retains(first.artifactID, for: "first") && group.retains(first.artifactID, for: "set"))
        #expect(group.retains(second.artifactID, for: "first"))
        #expect(before.retains(first.artifactID, for: "first"))
        try await rig.store.removeRetention("set", account: account)
        let replacement = try await rig.saved("first")
        #expect(first.artifactID != replacement.artifactID)
        await #expect(throws: LibraryStoreError.corruptFile) {
            try await rig.store.removeRetention("first", account: account, matching: first)
        }
        let remaining = try await rig.store.downloadsSnapshot(account: account)
        #expect(remaining.offlineTracks.count == 2 && remaining.retains(replacement.artifactID, for: "first"))
        #expect(remaining.retains(second.artifactID, for: "first"))
        let lease = try #require(try await rig.store.acquirePlaybackLease(matching: replacement.track))
        try await rig.store.removeRetention("first", account: account, matching: replacement)
        #expect(try Data(contentsOf: lease.url) == rig.original)
        try await rig.store.releasePlaybackLease(lease.id)
    }

    @Test func retainedLengthStaysBoundToTheExactDeclaredPartThroughARestart() async throws {
        let rig = try await AssetRig()
        defer { rig.close() }
        let id = MediaID(account: "person-a", server: "studio", library: "songs", key: "new")
        let part = MediaPart(id: "one", path: "/library/parts/one/original.wav")
        let track = Track(id: id, title: "Quiet", artist: "Study", album: "Reference", parts: [part])
        let original = try await rig.store.importOriginalFile(rig.source, track: track, part: part, retentionID: "single")
        let reopened = try LibraryStore(root: rig.root)
        let current = try await reopened.downloadsSnapshot(account: id.account)
        let raw = try #require(current.offlineTracks.first)
        let match = try #require(raw.retainedEdition)
        #expect(raw.track.parts.first?.size == nil && match.parts.first?.size == original.bytes)
        var changed = track
        changed.parts = [.init(id: part.id, path: part.path, size: original.bytes + 2)]
        #expect(!changed.matchesRetainedOriginal(match))
        #expect(try await reopened.acquirePlaybackLease(matching: changed) == nil)
        var corrected = match
        corrected.title = "Quiet (corrected)"
        let lease = try #require(try await reopened.acquirePlaybackLease(matching: corrected))
        #expect(lease.id == original.artifactID)
        try await reopened.releasePlaybackLease(lease.id)
    }
}
