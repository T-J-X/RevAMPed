#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
#if canImport(os)
import os
#endif
import RevAMPedDomain
import Testing
@testable import PlaybackKit
#if canImport(LibraryStore)
@testable import LibraryStore
#endif

/// Actual same-FD reads and the existing acquisition lifetime. No asset, player,
/// decoder, loading request, receiver, HTTP transport or output is constructed.
@MainActor @Suite(.serialized)
struct PlaybackOriginalByteReaderTests {
    @Test func completeExpectedOriginalSupportsBoundedRangesAndExactEOF() async throws {
        let f = try await OriginalReaderFixture.make(bytes: Data((0..<600_013).map { UInt8($0 % 251) }))
        defer { f.clean() }
        let releases = OriginalReaderCounter(), loader = ManagedLocalMediaLoader()
        let a = PlaybackSourceAcquisition(source: .local(f.url)) { await releases.increment() }
        let expected = try f.content()
        let reader = try await a.openOriginalReader(expectedContent: expected, loader: loader)
        #expect(reader.id == a.id && reader.content == expected && reader.state == .consumed)
        for (offset, count) in [(Int64(0), Int64(256 * 1024)), (Int64(256_101), Int64(987)), (Int64(599_900), Int64(1_024))] {
            let bytes = try await reader.readRange(offset: offset, count: count)
            let end = min(f.bytes.count, Int(offset + count))
            #expect(bytes == f.bytes.subdata(in: Int(offset)..<end))
        }
        let eof = try await reader.readRange(offset: Int64(f.bytes.count), count: 1)
        #expect(eof.isEmpty)
        try await reader.close()
        #expect(a.state == .released && loader.isFileClosed && !loader.hasActiveByteOperations)
        #expect(await releases.value == 1)
    }

    @Test(arguments: ["hash", "short", "long"])
    func declaredContentMismatchClosesTheActualOpenedFileAndReleasesOnce(_ fault: String) async throws {
        let f = try await OriginalReaderFixture.make(); defer { f.clean() }
        let releases = OriginalReaderCounter(), loader = ManagedLocalMediaLoader()
        let a = PlaybackSourceAcquisition(source: .local(f.url)) { await releases.increment() }
        let genuine = try f.content()
        let expected = try VerifiedOriginalContentID(sha256: fault == "hash" ? String(repeating: "0", count: 64) : genuine.sha256,
            bytes: genuine.bytes + (fault == "short" ? -1 : fault == "long" ? 1 : 0))
        await #expect(throws: PlaybackOriginalByteReaderError.contentMismatch) {
            _ = try await a.openOriginalReader(expectedContent: expected, loader: loader)
        }
        #expect(loader.isFileClosed && !loader.hasActiveByteOperations && a.state == .released)
        #expect(await releases.value == 1)
        await #expect(throws: PlaybackSourceAcquisitionError.alreadyConsumed) {
            _ = try await a.openOriginalReader(expectedContent: genuine)
        }
        #expect(await releases.value == 1)
    }

    @Test(arguments: ["intact", "changed", "override"])
    func admittedOriginalCannotBeSubstitutedAtReaderOpen(_ scenario: String) async throws {
        let f = try await OriginalReaderFixture.make()
        defer { f.clean() }
        let expected = try f.content()
        let releases = OriginalReaderCounter(), loader = ManagedLocalMediaLoader()
        let a = PlaybackSourceAcquisition(localFile: f.url, expectedOriginal: expected) {
            await releases.increment()
        }
        #expect(a.listeningReference == nil && a.expectedOriginal == expected)
        if scenario == "intact" {
            let reader = try await a.openOriginalReader(expectedContent: expected, loader: loader)
            let bytes = try await reader.readRange(offset: 0, count: expected.bytes)
            #expect(bytes == f.bytes)
            try await reader.close()
        } else {
            var replacement = f.bytes
            replacement[replacement.startIndex] ^= 1
            try replacement.write(to: f.url, options: .atomic)
            if scenario == "override" {
                // Even a caller with an exact digest of the replacement cannot
                // rebind the source. Refuse it before registering any borrower.
                let changed = try OriginalReaderFixture(root: f.root, url: f.url, bytes: replacement).content()
                #expect(changed.bytes == expected.bytes && changed.sha256 != expected.sha256)
                await #expect(throws: PlaybackOriginalByteReaderError.requiresManagedLocalAcquisition) {
                    _ = try await a.openOriginalReader(expectedContent: changed, loader: loader)
                }
                #expect(!loader.isFileClosed)
            } else {
                await #expect(throws: PlaybackOriginalByteReaderError.contentMismatch) {
                    _ = try await a.openOriginalReader(expectedContent: expected, loader: loader)
                }
            }
        }
        if scenario != "override" { #expect(loader.isFileClosed) }
        #expect(a.state == .released && a.isByteDrainComplete && !loader.hasActiveByteOperations)
        await #expect(throws: PlaybackSourceAcquisitionError.alreadyConsumed) {
            _ = try await a.openOriginalReader(expectedContent: expected)
        }
        #expect(await releases.value == 1)
    }

    @Test func equalLengthWrongBytesCannotSatisfyAnEarlierExpectedOriginal() async throws {
        let f = try await OriginalReaderFixture.make(); defer { f.clean() }
        let expected = try f.content(), releases = OriginalReaderCounter()
        try Data(repeating: 199, count: f.bytes.count).write(to: f.url, options: .atomic)
        let a = PlaybackSourceAcquisition(source: .local(f.url)) { await releases.increment() }
        await #expect(throws: PlaybackOriginalByteReaderError.contentMismatch) {
            _ = try await a.openOriginalReader(expectedContent: expected)
        }
        #expect(a.state == .released)
        #expect(await releases.value == 1)
    }

    @Test func replacingThePathParentAfterOpenStillHashesAndReadsTheOriginalFD() async throws {
        let f = try await OriginalReaderFixture.make(); defer { f.clean() }
        let once = OriginalReaderOnce(), oldParent = f.root.appendingPathComponent("opened-input")
        let replacement = Data(repeating: 203, count: f.bytes.count)
        let loader = ManagedLocalMediaLoader(beforeReadHook: {
            guard once.claim() else { return }
            // Rename the parent, leaving the opened file inode untouched. A
            // pathname reopen would now return equal-length different bytes.
            try FileManager.default.moveItem(at: f.url.deletingLastPathComponent(), to: oldParent)
            try FileManager.default.createDirectory(at: f.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try replacement.write(to: f.url)
        })
        let a = PlaybackSourceAcquisition(source: .local(f.url)) {}
        let reader = try await a.openOriginalReader(expectedContent: f.content(), loader: loader)
        let bytes = try await reader.readRange(offset: 0, count: Int64(f.bytes.count))
        let pathnameBytes = try Data(contentsOf: f.url)
        #expect(bytes == f.bytes && pathnameBytes == replacement && bytes != pathnameBytes)
        try await reader.close()
        #expect(loader.isFileClosed)
    }

    @Test(arguments: ["missing", "symlink", "directory", "fifo"])
    func invalidLocalSourcesNeverPublishAReaderAndReleaseTheExactUnusedReference(_ fault: String) async throws {
        let f = try await OriginalReaderFixture.make(); defer { f.clean() }
        let expected = try f.content(), releases = OriginalReaderCounter(), loader = ManagedLocalMediaLoader()
        if fault == "missing" { try FileManager.default.removeItem(at: f.url) }
        if fault == "symlink" {
            let copy = f.root.appendingPathComponent("owned-target.fixture")
            try f.bytes.write(to: copy); try FileManager.default.removeItem(at: f.url)
            try FileManager.default.createSymbolicLink(at: f.url, withDestinationURL: copy)
        }
        if fault == "directory" {
            try FileManager.default.removeItem(at: f.url)
            try FileManager.default.createDirectory(at: f.url, withIntermediateDirectories: false)
        }
        if fault == "fifo" {
            try FileManager.default.removeItem(at: f.url)
            let result = f.url.withUnsafeFileSystemRepresentation { mkfifo($0!, 0o600) }
            try #require(result == 0)
        }
        let a = PlaybackSourceAcquisition(source: .local(f.url)) { await releases.increment() }
        await #expect(throws: PlaybackSourceAcquisitionError.invalidLocalFile) {
            _ = try await a.openOriginalReader(expectedContent: expected, loader: loader)
        }
        #expect(a.state == .released && !loader.hasActiveByteOperations)
        #expect(await releases.value == 1)
    }

    @Test(arguments: ["sameLength", "shorter", "longer"])
    func mutationAfterPreparationRefusesRangePublication(_ fault: String) async throws {
        let f = try await OriginalReaderFixture.make(); defer { f.clean() }
        let a = PlaybackSourceAcquisition(source: .local(f.url)) {}
        let reader = try await a.openOriginalReader(expectedContent: f.content())
        let count = f.bytes.count + (fault == "shorter" ? -1 : fault == "longer" ? 1 : 0)
        try Data(repeating: 11, count: count).write(to: f.url)
        await #expect(throws: PlaybackSourceAcquisitionError.changedLocalFile) {
            _ = try await reader.readRange(offset: 0, count: 64)
        }
        try await reader.close()
        #expect(reader.state == .released)
    }

    @Test(arguments: ["negativeOffset", "pastEOF", "zeroCount", "tooLarge", "overflow"])
    func invalidRangesDoNotAlterTheReaderOrItsAcquisition(_ fault: String) async throws {
        let f = try await OriginalReaderFixture.make(); defer { f.clean() }
        let releases = OriginalReaderCounter()
        let a = PlaybackSourceAcquisition(source: .local(f.url)) { await releases.increment() }
        let reader = try await a.openOriginalReader(expectedContent: f.content())
        let offset: Int64 = fault == "negativeOffset" ? -1 : fault == "pastEOF" ? Int64(f.bytes.count + 1) : fault == "overflow" ? Int64.max : 0
        let count: Int64 = fault == "zeroCount" ? 0 : fault == "tooLarge" ? 256 * 1024 + 1 : 64
        await #expect(throws: PlaybackSourceAcquisitionError.invalidRange) { _ = try await reader.readRange(offset: offset, count: count) }
        #expect(reader.state == .consumed)
        #expect(await releases.value == 0)
        let valid = try await reader.readRange(offset: 1, count: 32)
        #expect(valid == f.bytes.subdata(in: 1..<33))
        try await reader.close()
    }

    @Test func cancellationBeforePreparationClosesUnusedAcquisitionWithoutOpeningBytes() async throws {
        let f = try await OriginalReaderFixture.make(); defer { f.clean() }
        let visits = OriginalReaderOnce(), releases = OriginalReaderCounter()
        let loader = ManagedLocalMediaLoader(beforeReadHook: { _ = visits.claim() })
        let a = PlaybackSourceAcquisition(source: .local(f.url)) { await releases.increment() }
        let expected = try f.content()
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await a.openOriginalReader(expectedContent: expected, loader: loader)
        }
        do { _ = try await task.value; Issue.record("Precancelled validation returned a reader") }
        catch { #expect(error is CancellationError) }
        #expect(!visits.wasClaimed && a.state == .released && !loader.hasActiveByteOperations)
        #expect(await releases.value == 1)
    }

    @Test func cancellationDuringActualHashReadWaitsForThatReadBeforeRelease() async throws {
        let f = try await OriginalReaderFixture.make(); defer { f.clean() }
        let gate = OriginalReaderIOGate(); gate.arm(); defer { gate.open() }
        let releases = OriginalReaderCounter()
        let loader = ManagedLocalMediaLoader(readCompletionHook: gate.hold)
        let a = PlaybackSourceAcquisition(source: .local(f.url)) { await releases.increment() }
        let expected = try f.content()
        let task = Task { @MainActor in try await a.openOriginalReader(expectedContent: expected, loader: loader) }
        try await gate.waitUntilEntered()
        task.cancel()
        #expect(loader.hasActiveByteOperations && loader.pendingReadCount == 1 && !loader.isFileClosed)
        #expect(await releases.value == 0)
        gate.open()
        do { _ = try await task.value; Issue.record("Cancelled actual hash returned a reader") }
        catch { #expect(error is CancellationError) }
        #expect(loader.isFileClosed && !loader.hasActiveByteOperations && a.state == .released)
        #expect(await releases.value == 1)
    }

    @Test func cancellationOfRangeRefusesDeliveryButKeepsReferenceUntilExplicitClose() async throws {
        let f = try await OriginalReaderFixture.make(); defer { f.clean() }
        let gate = OriginalReaderIOGate(); defer { gate.open() }
        let releases = OriginalReaderCounter(), loader = ManagedLocalMediaLoader(readCompletionHook: gate.hold)
        let a = PlaybackSourceAcquisition(source: .local(f.url)) { await releases.increment() }
        let reader = try await a.openOriginalReader(expectedContent: f.content(), loader: loader)
        gate.arm()
        let task = Task { @MainActor in try await reader.readRange(offset: 0, count: 64) }
        try await gate.waitUntilEntered(); task.cancel()
        #expect(loader.pendingReadCount == 1)
        #expect(await releases.value == 0)
        gate.open()
        do { _ = try await task.value; Issue.record("Cancelled copied read published bytes") }
        catch { #expect(error is CancellationError) }
        #expect(a.state == .consumed)
        try await reader.close()
        #expect(await releases.value == 1)
    }

    @Test func retireClosesNewAdmissionBeforeTheRealHeldReadDrains() async throws {
        let f = try await OriginalReaderFixture.make(); defer { f.clean() }
        let gate = OriginalReaderIOGate(); defer { gate.open() }
        let releases = OriginalReaderCounter(), loader = ManagedLocalMediaLoader(readCompletionHook: gate.hold)
        let a = PlaybackSourceAcquisition(source: .local(f.url)) { await releases.increment() }
        let reader = try await a.openOriginalReader(expectedContent: f.content(), loader: loader)
        gate.arm()
        let task = Task { @MainActor in try await reader.readRange(offset: 0, count: 64) }
        try await gate.waitUntilEntered(); reader.retire()
        await #expect(throws: PlaybackSourceAcquisitionError.retired) { _ = try await reader.readRange(offset: 0, count: 64) }
        let close = Task { @MainActor in try await reader.close() }
        #expect(loader.pendingReadCount == 1 && !loader.isFileClosed && a.state == .retiring)
        #expect(await releases.value == 0)
        gate.open()
        do { _ = try await task.value; Issue.record("Retired read published old bytes") }
        catch { #expect(error is CancellationError) }
        try await close.value
        #expect(loader.isFileClosed && a.state == .released)
        #expect(await releases.value == 1)
    }

    @Test func copiedReaderCloseCoalescesWithoutTouchingAnIndependentAcquisition() async throws {
        let f = try await OriginalReaderFixture.make(); defer { f.clean() }
        let firstReleases = OriginalReaderCounter(), secondReleases = OriginalReaderCounter()
        let a = PlaybackSourceAcquisition(source: .local(f.url)) { await firstReleases.increment() }
        let b = PlaybackSourceAcquisition(source: .local(f.url)) { await secondReleases.increment() }
        let first = try await a.openOriginalReader(expectedContent: f.content())
        let second = try await b.openOriginalReader(expectedContent: f.content())
        let copy = first
        let x = Task { @MainActor in try await first.close() }, y = Task { @MainActor in try await copy.close() }
        try await x.value; try await y.value; try await copy.close()
        #expect(await firstReleases.value == 1)
        #expect(await secondReleases.value == 0)
        let bytes = try await second.readRange(offset: 0, count: 32)
        #expect(bytes == f.bytes.prefix(32) && second.state == .consumed && first.id != second.id)
        await #expect(throws: PlaybackSourceAcquisitionError.alreadyConsumed) { try await a.close() }
        try await second.close()
        #expect(await secondReleases.value == 1)
    }

    @Test func failedStorageReleaseIsObservableTerminalAndNeverReplayedByReaderCopy() async throws {
        let f = try await OriginalReaderFixture.make(); defer { f.clean() }
        let releases = OriginalReaderCounter(), loader = ManagedLocalMediaLoader()
        let a = PlaybackSourceAcquisition(source: .local(f.url)) {
            await releases.increment(); throw OriginalReaderFixtureError.writerFailure
        }
        let reader = try await a.openOriginalReader(expectedContent: f.content(), loader: loader), copy = reader
        await #expect(throws: OriginalReaderFixtureError.writerFailure) { try await reader.close() }
        await #expect(throws: OriginalReaderFixtureError.writerFailure) { try await copy.close() }
        #expect(loader.isFileClosed && !loader.hasActiveByteOperations && reader.state == .releaseFailed)
        #expect(a.releaseFailure as? OriginalReaderFixtureError == .writerFailure)
        #expect(await releases.value == 1)
    }

    @Test func nonlocalAndUnmanagedSourcesCannotBeUsedAsOriginalReaderAuthority() async throws {
        let f = try await OriginalReaderFixture.make(); defer { f.clean() }
        let releases = OriginalReaderCounter(), expected = try f.content()
        let remote = PlaybackSourceAcquisition(source: .remote(AuthorizedRequest(url: URL(string: "https://reader-fixture.invalid/original")!, headers: [:]))) { await releases.increment() }
        let unmanaged = PlaybackSourceAcquisition.unmanaged(.local(f.url))
        await #expect(throws: PlaybackOriginalByteReaderError.requiresManagedLocalAcquisition) { _ = try await remote.openOriginalReader(expectedContent: expected) }
        await #expect(throws: PlaybackOriginalByteReaderError.requiresManagedLocalAcquisition) { _ = try await unmanaged.openOriginalReader(expectedContent: expected) }
        #expect(remote.state == .released && unmanaged.state == .released)
        #expect(await releases.value == 1)
    }

    @Test func diagnosticsDoNotExposeOperationalPathOrContentHash() async throws {
        let f = try await OriginalReaderFixture.make(); defer { f.clean() }
        let a = PlaybackSourceAcquisition(source: .local(f.url)) {}
        let reader = try await a.openOriginalReader(expectedContent: f.content())
        let text = String(describing: reader) + String(reflecting: reader)
        #expect(!text.contains(f.url.path) && !text.contains(reader.content.sha256))
        #expect(Mirror(reflecting: reader).children.isEmpty)
        try await reader.close()
    }

    #if canImport(LibraryStore)
    @Test func genuineStoreHashCancellationKeepsPinAndCollateralUntilActualClose() async throws {
        let f = try OriginalReaderStoreFixture(); defer { f.clean() }
        let original = try await f.seed("hash-cancel"), protected = try await f.seed("protected-collateral")
        let account = original.track.id.account
        let first = QueueEntry(track: original.track), repeatEntry = QueueEntry(track: original.track)
        let queue = QueueSnapshot(entries: [first, repeatEntry, .init(track: protected.track)],
                                  currentID: repeatEntry.id, position: 0.25)
        try await f.store.saveQueue(queue, account: account)
        let playlist = try await f.store.createLocalPlaylist(title: "Retained duplicate occurrences", account: account,
                                                            tracks: [original.track, original.track, protected.track])
        let journalIDs = await f.store.playlistJournal(account: account).map(\.id)
        let receipt = try #require(try await f.store.acquireReceiverDeliveryLease(for: f.selection(original)))
        let url = try await f.store.receiverDeliveryURL(for: receipt)
        try await f.store.removeRetention("hash-cancel", account: original.track.id.account)
        let gate = OriginalReaderIOGate(); gate.arm(); defer { gate.open() }
        let loader = ManagedLocalMediaLoader(readCompletionHook: gate.hold), releases = OriginalReaderCounter()
        let a = PlaybackSourceAcquisition(source: .local(url)) {
            await MainActor.run { #expect(loader.isFileClosed && !loader.hasActiveByteOperations) }
            #expect(await f.store.leases[original.artifactID] == 1)
            await releases.increment()
            let released = try await f.store.releaseReceiverDeliveryLease(receipt)
            #expect(released)
        }
        let opening = Task { @MainActor in try await a.openOriginalReader(expectedContent: receipt.expectedContent, loader: loader) }
        try await gate.waitUntilEntered(); opening.cancel()
        #expect(loader.hasActiveByteOperations && loader.pendingReadCount == 1 && !loader.isFileClosed)
        #expect(await f.store.leases[original.artifactID] == 1)
        #expect(await releases.value == 0)
        #expect(FileManager.default.fileExists(atPath: url.path))
        gate.open()
        do { _ = try await opening.value; Issue.record("Cancelled Store-backed hash published a reader") }
        catch { #expect(error is CancellationError) }
        #expect(loader.isFileClosed && !loader.hasActiveByteOperations && a.state == .released)
        #expect(await releases.value == 1)
        #expect(await f.store.leases[original.artifactID] == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(await f.store.queue(account: account) == queue)
        #expect(await f.store.localPlaylists(account: account) == [playlist])
        #expect(await f.store.playlistJournal(account: account).map(\.id) == journalIDs)
        #expect(await f.store.downloads(account: account).map(\.id) == [protected.id])
        // All reader references have actually drained. Reopening reads the genuine
        // durable snapshot and must preserve occurrence IDs/order/current/time.
        let reopened = try LibraryStore(root: f.root.appendingPathComponent("Store"))
        #expect(await reopened.queue(account: account) == queue)
        #expect(await reopened.localPlaylists(account: account) == [playlist])
        #expect(await reopened.playlistJournal(account: account).map(\.id) == journalIDs)
        #expect(await reopened.downloads(account: account).map(\.id) == [protected.id])
    }

    @Test func genuineStorePinSurvivesHeldRangeUntilConfirmedCloseAtActualDecrement() async throws {
        let f = try OriginalReaderStoreFixture(); defer { f.clean() }
        let original = try await f.seed("held")
        let receipt = try #require(try await f.store.acquireReceiverDeliveryLease(for: f.selection(original)))
        let url = try await f.store.receiverDeliveryURL(for: receipt)
        let gate = OriginalReaderIOGate(); defer { gate.open() }
        let loader = ManagedLocalMediaLoader(readCompletionHook: gate.hold), releases = OriginalReaderCounter()
        let a = PlaybackSourceAcquisition(source: .local(url)) {
            await MainActor.run { #expect(loader.isFileClosed && !loader.hasActiveByteOperations) }
            let pins = await f.store.leases[original.artifactID]
            #expect(pins == 1)
            await releases.increment()
            let released = try await f.store.releaseReceiverDeliveryLease(receipt)
            #expect(released)
        }
        let reader = try await a.openOriginalReader(expectedContent: receipt.expectedContent, loader: loader)
        try await f.store.removeRetention("held", account: original.track.id.account)
        gate.arm()
        let reading = Task { @MainActor in try await reader.readRange(offset: 0, count: 64) }
        try await gate.waitUntilEntered()
        let closing = Task { @MainActor in try await reader.close() }
        try await waitOriginalReader { a.state == .retiring }
        #expect(loader.pendingReadCount == 1 && !loader.isFileClosed)
        #expect(await f.store.leases[original.artifactID] == 1)
        #expect(await releases.value == 0)
        #expect(FileManager.default.fileExists(atPath: url.path))
        gate.open()
        do { _ = try await reading.value; Issue.record("Retiring real Store reader returned old bytes") }
        catch { #expect(error is CancellationError) }
        try await closing.value
        #expect(await releases.value == 1)
        #expect(await f.store.leases[original.artifactID] == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func genuineStoreIndependentReadersAndForeignReceiptPreserveProtectedOriginal() async throws {
        let f = try OriginalReaderStoreFixture(), foreign = try OriginalReaderStoreFixture()
        defer { f.clean(); foreign.clean() }
        let original = try await f.seed("shared")
        let first = try #require(try await f.store.acquireReceiverDeliveryLease(for: f.selection(original)))
        let second = try #require(try await f.store.acquireReceiverDeliveryLease(for: f.selection(original)))
        await #expect(throws: ReceiverDeliveryLeaseError.foreignLease) { _ = try await foreign.store.receiverDeliveryURL(for: first) }
        let url = try await f.store.receiverDeliveryURL(for: first)
        let a = PlaybackSourceAcquisition(source: .local(url)) { _ = try await f.store.releaseReceiverDeliveryLease(first) }
        let b = PlaybackSourceAcquisition(source: .local(url)) { _ = try await f.store.releaseReceiverDeliveryLease(second) }
        let x = try await a.openOriginalReader(expectedContent: first.expectedContent)
        let y = try await b.openOriginalReader(expectedContent: second.expectedContent)
        try await f.store.removeRetention("shared", account: original.track.id.account)
        try await x.close(); try await x.close()
        let duplicate = try await f.store.releaseReceiverDeliveryLease(first)
        #expect(!duplicate)
        #expect(await f.store.leases[original.artifactID] == 1)
        let bytes = try await y.readRange(offset: 0, count: 64)
        #expect(bytes == f.bytes.prefix(64))
        try await y.close()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func genuineStoreCollectorFailureAfterFDDrainCannotStealAnotherReaderPin() async throws {
        let f = try OriginalReaderStoreFixture(); defer { f.clean() }
        let original = try await f.seed("shared"), unrelated = try await f.seed("unrelated")
        let first = try #require(try await f.store.acquireReceiverDeliveryLease(for: f.selection(original)))
        let second = try #require(try await f.store.acquireReceiverDeliveryLease(for: f.selection(original)))
        let legacy = try #require(try await f.store.acquirePlaybackLease(for: unrelated.track.id))
        try await f.store.removeRetention("unrelated", account: unrelated.track.id.account)
        f.writer.reject(true)
        await #expect(throws: MusicError.storage("The local library could not be saved. Your previous saved state remains available.")) {
            try await f.store.releasePlaybackLease(legacy.id)
        }
        let url = try await f.store.receiverDeliveryURL(for: first), releases = OriginalReaderCounter()
        let loader = ManagedLocalMediaLoader()
        let a = PlaybackSourceAcquisition(source: .local(url)) {
            await MainActor.run { #expect(loader.isFileClosed && !loader.hasActiveByteOperations) }
            await releases.increment(); _ = try await f.store.releaseReceiverDeliveryLease(first)
        }
        let b = PlaybackSourceAcquisition(source: .local(url)) { _ = try await f.store.releaseReceiverDeliveryLease(second) }
        let x = try await a.openOriginalReader(expectedContent: first.expectedContent, loader: loader)
        let y = try await b.openOriginalReader(expectedContent: second.expectedContent)
        await #expect(throws: ReceiverDeliveryLeaseError.collectionFailed) { try await x.close() }
        await #expect(throws: ReceiverDeliveryLeaseError.collectionFailed) { try await x.close() }
        #expect(await releases.value == 1)
        #expect(await f.store.leases[original.artifactID] == 1)
        let bytes = try await y.readRange(offset: 0, count: 64)
        #expect(bytes == f.bytes.prefix(64) && loader.isFileClosed && a.state == .releaseFailed)
        f.writer.reject(false)
        try await y.close()
    }
    #endif
}

private enum OriginalReaderFixtureError: Error, Equatable { case timedOut, writerFailure }
private actor OriginalReaderCounter { var value = 0; func increment() { value += 1 } }
private final class OriginalReaderOnce: Sendable {
    private let value = OSAllocatedUnfairLock(initialState: false)
    func claim() -> Bool { value.withLock { if $0 { return false }; $0 = true; return true } }
    var wasClaimed: Bool { value.withLock { $0 } }
}

private struct OriginalReaderFixture: Sendable {
    let root: URL
    let url: URL
    let bytes: Data
    @concurrent static func make(bytes: Data = Data((0..<8_193).map { UInt8($0 % 251) })) async throws -> Self {
        let root = originalReaderRoot()
        let url = root.appendingPathComponent("input/original.fixture")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
        return .init(root: root, url: url, bytes: bytes)
    }
    func content() throws -> VerifiedOriginalContentID {
        try .init(sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), bytes: Int64(bytes.count))
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
}

private func originalReaderRoot() -> URL {
    let parent = ProcessInfo.processInfo.environment["REVAMPED_READER4_FIXTURE_ROOT"].map { URL(filePath: $0, directoryHint: .isDirectory) }
        ?? FileManager.default.temporaryDirectory
    return parent.appendingPathComponent("RevAMPed-OriginalReader4-\(UUID())", isDirectory: true)
}

/// This condition holds only an actual serial file-IO callback, never an async
/// executor. All waits are finite and always released by each owning test defer.
private final class OriginalReaderIOGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var armed = false
    private var entered = false
    private var released = false
    func arm() { condition.withLock { armed = true; entered = false; released = false } }
    func hold(_ bytes: Data) throws {
        guard !bytes.isEmpty else { return }
        condition.lock(); defer { condition.unlock() }
        guard armed else { return }
        armed = false; entered = true; condition.broadcast()
        let deadline = Date(timeIntervalSinceNow: 5)
        while !released {
            guard condition.wait(until: deadline) else { throw OriginalReaderFixtureError.timedOut }
        }
    }
    func open() { condition.withLock { released = true; condition.broadcast() } }
    @MainActor func waitUntilEntered() async throws {
        try await waitOriginalReader { self.condition.withLock { self.entered } }
    }
}

@MainActor private func waitOriginalReader(_ ready: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !ready() {
        guard ContinuousClock.now < deadline else { throw OriginalReaderFixtureError.timedOut }
        try await Task.sleep(for: .milliseconds(5))
    }
}

#if canImport(LibraryStore)
private final class OriginalReaderStoreWriter: Sendable {
    private let fail = OSAllocatedUnfairLock(initialState: false)
    func reject(_ value: Bool) { fail.withLock { $0 = value } }
    func write(_ data: Data, to url: URL) throws {
        guard !fail.withLock({ $0 }) else { throw OriginalReaderFixtureError.writerFailure }
        try data.write(to: url, options: .atomic)
    }
}
private struct OriginalReaderStoreFixture: Sendable {
    let root: URL
    let store: LibraryStore
    let writer: OriginalReaderStoreWriter
    let bytes = Data((0..<8_193).map { UInt8($0 % 251) })
    init() throws {
        root = originalReaderRoot()
        writer = OriginalReaderStoreWriter()
        store = try LibraryStore(root: root.appendingPathComponent("Store"), manifestWriter: writer.write)
    }
    func seed(_ key: String) async throws -> OfflineTrack {
        let source = root.appendingPathComponent("\(key).fixture")
        try bytes.write(to: source)
        let part = MediaPart(id: key, path: "/library/parts/reader-fixture/\(key).fixture", size: Int64(bytes.count))
        let track = Track(id: .init(account: "reader4-disposable", server: "fixture", library: "music", key: key),
                          title: key, artist: "Fixture", album: "Fixture", duration: 1, parts: [part])
        // Explicit fictional inspection only; real copy/hash/atomic Store authority.
        return try await store.importOriginalFile(source, track: track, part: part, retentionID: key,
            metadataInspector: { _ in .init(codec: "fixture", container: "fixture") })
    }
    func selection(_ original: OfflineTrack) throws -> ReceiverOriginalSelection {
        let part = try #require(original.track.parts.first)
        return .plex(recording: original.track.id, part: part,
            expectedContent: try .init(sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), bytes: Int64(bytes.count)))
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
}
#endif
