#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
import RevAMPedDomain
import Testing
@testable import PlaybackKit
#if canImport(LibraryStore)
@testable import LibraryStore
#endif

/// Actual production lifetime/policy/range/FD studies. No asset, AV loading request,
/// controller, player, output, default transport or decoder is constructed here.
@MainActor @Suite(.serialized)
struct PlaybackSourceAcquisitionTests {
    @Test func unusedReferencesHaveIndependentIdentityAndCloseExactlyOnce() async throws {
        let releases = AcquisitionCounter()
        let first = acquisition { await releases.increment() }
        let second = acquisition { await releases.increment() }
        #expect(first.id != second.id)
        let a = Task { try await first.close() }, b = Task { try await first.close() }
        try await a.value; try await b.value
        #expect(first.state == .released && second.state == .available)
        #expect(await releases.value == 1)
        try await second.close(); try await second.close()
        #expect(await releases.value == 2)
    }

    @Test func sourceOnlyPolicyRejectsManagedResolverWithoutInvokingIt() async throws {
        let calls = AcquisitionCounter(), releases = AcquisitionCounter()
        let managed = acquisition { await releases.increment() }
        do {
            _ = try await PlaybackSourceResolutionPolicy.resolve(entry(), using: .acquisition { _ in
                await calls.increment(); return managed
            })
            Issue.record("Source-only dispatch discarded managed lifetime")
        } catch { #expect(error as? PlaybackSourceResolutionError == .acquisitionRequiresLifetimeOwner) }
        #expect(await calls.value == 0)
        #expect(await releases.value == 0 && managed.state == .available)
        try await managed.close()
    }

    @Test func preCancelledPreparationDoesNotInvokeResolverOrResourceFactory() async throws {
        let calls = AcquisitionCounter(), lifetime = PlaybackSourceLifecycle(), current = AcquisitionCurrent(entry())
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await lifetime.prepare(ticket: current.ticket, using: .acquisition { _ in
                await calls.increment(); return await acquisition {}
            }, currentTicket: { current.ticket }) { _ in Issue.record("Cancelled factory invoked") }
        }
        do { _ = try await task.value; Issue.record("Cancelled preparation was admitted") }
        catch { #expect(error is CancellationError) }
        #expect(await calls.value == 0)
        #expect(lifetime.active == nil && lifetime.retired == nil)
    }

    @Test func reuseCannotCloseTheFirstConsumersReferenceOrInvokeAnotherFactory() async throws {
        let lifetime = PlaybackSourceLifecycle(), releases = AcquisitionCounter(), current = AcquisitionCurrent(entry())
        let managed = acquisition { await releases.increment() }
        let (claim, _) = try await lifetime.prepare(ticket: current.ticket, using: .acquisition { _ in managed },
                                                   currentTicket: { current.ticket }) { _ in 1 }
        do { try await managed.close(); Issue.record("Producer closed an owned reference") }
        catch { #expect(error as? PlaybackSourceAcquisitionError == .alreadyConsumed) }
        let another = PlaybackSourceLifecycle()
        var factories = 0
        do {
            _ = try await another.prepare(ticket: current.ticket, using: .acquisition { _ in managed },
                                          currentTicket: { current.ticket }) { _ in factories += 1 }
            Issue.record("Consumed reference was reused")
        } catch { #expect(error as? PlaybackSourceAcquisitionError == .alreadyConsumed) }
        #expect(factories == 0 && managed.state == .consumed && lifetime.active?.receipt == claim.receipt)
        #expect(await releases.value == 0)
        lifetime.retireCurrent()
        try await lifetime.waitUntilAvailable(context: lifetime.contextID)
        #expect(await releases.value == 1)
    }

    @Test(arguments: [false, true])
    func downloadedOnlyRejectsNonOriginalAndClosesOnlyReturnedReference(nonFile: Bool) async throws {
        let current = AcquisitionCurrent(entry(downloadedOnly: true)), lifetime = PlaybackSourceLifecycle(), releases = AcquisitionCounter()
        let source: PlaybackSource = nonFile ? .local(URL(string: "https://fixture.invalid/original")!) : remoteSource()
        let managed = PlaybackSourceAcquisition(source: source) { await releases.increment() }
        var factories = 0
        do {
            _ = try await lifetime.prepare(ticket: current.ticket, using: .acquisition { _ in managed },
                                          currentTicket: { current.ticket }) { _ in factories += 1 }
            Issue.record("Downloaded-only occurrence accepted a network representation")
        } catch { #expect(error as? PlaybackSourceResolutionError == .downloadedOnlyRequiresLocalFile) }
        #expect(factories == 0 && managed.state == .released && lifetime.active == nil)
        #expect(await releases.value == 1)
    }

    @Test(arguments: AcquisitionStaleResult.allCases)
    fileprivate func heldResolverObsoleteSuccessAndErrorCannotReachTheFactory(_ outcome: AcquisitionStaleResult) async throws {
        let current = AcquisitionCurrent(entry()), lifetime = PlaybackSourceLifecycle(), gate = AcquisitionAsyncGate()
        let releases = AcquisitionCounter(), returned = acquisition { await releases.increment() }
        var factories = 0
        let task = Task { @MainActor in
            try await lifetime.prepare(ticket: current.ticket, using: .acquisition { _ in
                try await gate.hold()
                if outcome == .staleError { throw AcquisitionFixtureFailure.provider }
                return returned
            }, currentTicket: { current.ticket }) { _ in factories += 1 }
        }
        try await waitUntil { gate.entered }
        if outcome == .cancelled { task.cancel() }
        else {
            let original = current.ticket.entry
            current.ticket = .init(generation: UUID(), entry: entry("other"))
            current.ticket = .init(generation: UUID(), entry: original)
            lifetime.retireCurrent()
        }
        gate.release()
        do { _ = try await task.value; Issue.record("Obsolete resolver reached preparation") }
        catch { #expect(error is CancellationError) }
        #expect(factories == 0 && lifetime.active == nil)
        #expect(await releases.value == (outcome == .staleError ? 0 : 1))
        if outcome == .staleError { try await returned.close() }
    }

    @Test func fullOccurrencePolicyChangeRejectsEvenWithUnchangedGenerationAndUUID() async throws {
        let original = entry(), current = AcquisitionCurrent(original), gate = AcquisitionAsyncGate(), releases = AcquisitionCounter()
        let ticket = current.ticket, managed = acquisition { await releases.increment() }
        let task = Task { @MainActor in
            try await PlaybackSourceResolutionPolicy.acquire(ticket: ticket, using: .acquisition { _ in
                try await gate.hold(); return managed
            }) { current.ticket }
        }
        try await waitUntil { gate.entered }
        current.ticket = .init(generation: ticket.generation,
                               entry: .init(id: original.id, track: original.track, playbackPolicy: .downloadedOnly))
        gate.release()
        do { _ = try await task.value; Issue.record("Same UUID changed source policy was admitted") }
        catch { #expect(error is CancellationError) }
        #expect(await releases.value == 1 && managed.state == .released)
    }

    @Test func currentProviderErrorAndUnmanagedCompatibilityKeepTheirMeaning() async throws {
        let current = AcquisitionCurrent(entry()), lifetime = PlaybackSourceLifecycle()
        do {
            _ = try await lifetime.prepare(ticket: current.ticket, using: .acquisition { _ in throw AcquisitionFixtureFailure.provider },
                                          currentTicket: { current.ticket }) { _ in Issue.record("Failed provider reached factory") }
            Issue.record("Current provider failure disappeared")
        } catch { #expect(error as? AcquisitionFixtureFailure == .provider) }
        let (claim, _) = try await lifetime.prepare(ticket: current.ticket, using: .queueEntry { _ in remoteSource() },
                                                   currentTicket: { current.ticket }) { claim in
            #expect(!claim.acquisition.isManaged)
        }
        lifetime.retireCurrent(); try await lifetime.waitUntilAvailable(context: lifetime.contextID)
        #expect(claim.acquisition.state == .released)
    }

    @Test func preparationFailureRetiresRegisteredBorrowerBeforeRelease() async throws {
        let current = AcquisitionCurrent(entry()), lifetime = PlaybackSourceLifecycle(), gate = AcquisitionAsyncGate()
        let borrower = AcquisitionHeldBorrower(gate), releases = AcquisitionCounter(), managed = acquisition { await releases.increment() }
        do {
            _ = try await lifetime.prepare(ticket: current.ticket, using: .acquisition { _ in managed },
                                          currentTicket: { current.ticket }) { claim in
                try claim.acquisition.register(borrower, receipt: claim.receipt)
                throw AcquisitionFixtureFailure.preparation
            }
        } catch { #expect(error as? AcquisitionFixtureFailure == .preparation) }
        try await waitUntil { gate.entered }
        #expect(borrower.retired && lifetime.retired != nil && managed.state == .retiring)
        #expect(await releases.value == 0)
        gate.release(); try await lifetime.waitUntilAvailable(context: lifetime.contextID)
        #expect(await releases.value == 1 && managed.state == .released)
    }

    @Test func backpressureAndCancelledWaiterDoNotCancelOwnedRetirement() async throws {
        let current = AcquisitionCurrent(entry()), lifetime = PlaybackSourceLifecycle(), gate = AcquisitionAsyncGate()
        let releases = AcquisitionCounter(), calls = AcquisitionCounter(), managed = acquisition { await releases.increment() }
        _ = try await lifetime.prepare(ticket: current.ticket, using: .acquisition { _ in managed },
                                       currentTicket: { current.ticket }) { claim in
            try claim.acquisition.register(AcquisitionHeldBorrower(gate), receipt: claim.receipt)
        }
        lifetime.retireCurrent()
        try await waitUntil { gate.entered }
        let waiting = Task { @MainActor in
            try await lifetime.prepare(ticket: current.ticket, using: .acquisition { _ in
                await calls.increment(); return await acquisition { await releases.increment() }
            }, currentTicket: { current.ticket }) { _ in }
        }
        await Task.yield(); waiting.cancel()
        #expect(lifetime.retired?.acquisition.id == managed.id && lifetime.active == nil)
        #expect(await calls.value == 0)
        #expect(await releases.value == 0)
        lifetime.retireCurrent(); lifetime.retireCurrent()
        gate.release()
        do { _ = try await waiting.value; Issue.record("Cancelled preparation proceeded") }
        catch { #expect(error is CancellationError) }
        try await lifetime.waitUntilAvailable(context: lifetime.contextID)
        #expect(await releases.value == 1)
        #expect(await calls.value == 0)
        #expect(lifetime.active == nil && lifetime.retired == nil)
    }

    @Test func retirementFollowsOneReceiptAcrossRedundantStopAndReplacement() async throws {
        let current = AcquisitionCurrent(entry()), lifetime = PlaybackSourceLifecycle()
        let gate = AcquisitionAsyncGate(), releases = AcquisitionCounter()
        let original = acquisition { await releases.increment() }
        let (claim, _) = try await lifetime.prepare(ticket: current.ticket, using: .acquisition { _ in original },
                                                    currentTicket: { current.ticket }) { claim in
            try claim.acquisition.register(AcquisitionHeldBorrower(gate), receipt: claim.receipt)
        }
        do {
            try await lifetime.waitForRetirement(of: claim)
            Issue.record("An active source was reported closed")
        } catch { #expect(error is CancellationError) }
        #expect(original.state == .consumed)
        lifetime.retire(claim)
        try await waitUntil { gate.entered }
        let oldContext = lifetime.contextID
        let join = Task { @MainActor in try await lifetime.waitForRetirement(of: claim) }
        let cancelled = Task { @MainActor in try await lifetime.waitForRetirement(of: claim) }
        await Task.yield()
        cancelled.cancel()
        lifetime.retireCurrent()
        #expect(lifetime.contextID != oldContext)
        #expect(await releases.value == 0)
        gate.release()
        try await join.value
        do {
            try await cancelled.value
            Issue.record("A cancelled waiter reported success")
        } catch { #expect(error is CancellationError) }
        do {
            try await lifetime.waitUntilAvailable(context: oldContext)
            Issue.record("An old resolver context was accepted after a stop")
        } catch { #expect(error is CancellationError) }
        #expect(original.state == .released && original.isByteDrainComplete)
        let next = acquisition { await releases.increment() }
        let (replacement, _) = try await lifetime.prepare(ticket: current.ticket, using: .acquisition { _ in next },
                                                         currentTicket: { current.ticket }) { _ in }
        try await lifetime.waitForRetirement(of: claim)
        do {
            try await lifetime.waitForRetirement(of: .init(acquisition: original, receipt: replacement.receipt))
            Issue.record("A different receipt inherited a completed drain")
        } catch { #expect(error is CancellationError) }
        #expect(next.state == .consumed && lifetime.active?.receipt == replacement.receipt)
        #expect(await releases.value == 1)
        lifetime.retire(replacement)
        try await lifetime.waitForRetirement(of: replacement)
        #expect(await releases.value == 2)
    }

    @Test func drainedReleaseErrorRemainsObservableWithoutBlockingTheRetiredSlot() async throws {
        let current = AcquisitionCurrent(entry()), lifetime = PlaybackSourceLifecycle(), attempts = AcquisitionCounter()
        let managed = acquisition { await attempts.increment(); throw AcquisitionFixtureFailure.release }
        let (claim, _) = try await lifetime.prepare(ticket: current.ticket, using: .acquisition { _ in managed },
                                                    currentTicket: { current.ticket }) { _ in }
        lifetime.retire(claim)
        lifetime.retireCurrent()
        try await lifetime.waitForRetirement(of: claim)
        try await lifetime.waitForRetirement(of: claim)
        #expect(managed.isByteDrainComplete && lifetime.retired == nil)
        #expect(managed.releaseFailure as? AcquisitionFixtureFailure == .release)
        #expect(lifetime.lastReleaseFailure as? AcquisitionFixtureFailure == .release)
        #expect(await attempts.value == 1)
    }

    @Test func failedByteDrainRetainsOneSlotAndNeverReleasesStorageOrStartsAnotherFactory() async throws {
        let current = AcquisitionCurrent(entry()), lifetime = PlaybackSourceLifecycle(), releases = AcquisitionCounter()
        let managed = acquisition { await releases.increment() }
        _ = try await lifetime.prepare(ticket: current.ticket, using: .acquisition { _ in managed },
                                       currentTicket: { current.ticket }) { claim in
            try claim.acquisition.register(AcquisitionFailedDrain(), receipt: claim.receipt)
        }
        lifetime.retireCurrent()
        try await waitUntil { managed.state == .releaseFailed }
        let blocked = try #require(lifetime.retired)
        do {
            try await lifetime.waitForRetirement(of: blocked)
            Issue.record("A failed byte drain freed a transferred claim")
        } catch { #expect(error as? AcquisitionFixtureFailure == .drain) }
        var factories = 0
        do {
            _ = try await lifetime.prepare(ticket: current.ticket, using: .acquisition { _ in managed },
                                          currentTicket: { current.ticket }) { _ in factories += 1 }
            Issue.record("Unknown drain admitted another source")
        } catch { #expect(error is CancellationError) }
        #expect(factories == 0 && lifetime.retired?.acquisition.id == managed.id)
        #expect(await releases.value == 0 && !managed.isByteDrainComplete)
        #expect(managed.releaseFailure as? AcquisitionFixtureFailure == .drain)
    }

    @Test func terminalReleaseFailureIsObservableAndDoesNotRepeatCallback() async throws {
        let attempts = AcquisitionCounter()
        let managed = acquisition { await attempts.increment(); throw AcquisitionFixtureFailure.release }
        for _ in 0..<2 {
            do { try await managed.close(); Issue.record("Release failure was hidden") }
            catch { #expect(error as? AcquisitionFixtureFailure == .release) }
        }
        #expect(managed.state == .releaseFailed && managed.isByteDrainComplete)
        #expect(managed.releaseFailure as? AcquisitionFixtureFailure == .release)
        #expect(await attempts.value == 1)
    }

    @Test func trueRemoteReadCompletionIsRequiredEvenWhenTransportIgnoresCancellation() async throws {
        let gate = AcquisitionAsyncGate(), loader = try AuthorizedMediaLoader(authorization: remoteRequest(), transport: { _, _ in
            try await gate.hold()
            return .init(statusCode: 206, contentRange: "bytes 0-3/4", entityTag: "\"A\"", mimeType: nil, data: Data([1, 2, 3, 4]))
        })
        var deliveries = 0, drainFinished = false
        let read = Task { @MainActor in try await loader.readRange(offset: 0, count: 4) { _ in deliveries += 1 } }
        try await waitUntil { gate.entered }
        let first = Task { @MainActor in await loader.retireAndDrain(); drainFinished = true }
        let second = Task { @MainActor in await loader.retireAndDrain() }
        await Task.yield(); first.cancel()
        #expect(loader.hasActiveByteOperations && !drainFinished && deliveries == 0)
        gate.release()
        do { try await read.value; Issue.record("Retired reply delivered bytes") }
        catch { #expect(error is CancellationError) }
        await first.value; await second.value
        #expect(drainFinished && !loader.hasActiveByteOperations && deliveries == 0)
        #expect(loader.rangeConsistency == .notStarted)
    }

    @Test func actualLocalChunksSeekAllToEndAndEOFUseCopiedBoundedBytes() async throws {
        let fixture = try AcquisitionFileFixture(size: 600_013); defer { fixture.remove() }
        let loader = ManagedLocalMediaLoader(); try await loader.prepare(fileURL: fixture.file)
        var chunks: [Data] = [], lengths: [Int64] = []
        try await loader.read(offset: 3, length: 1, allToEnd: true) { chunks.append($0); lengths.append($1) }
        #expect(chunks.count == 3 && chunks.allSatisfy { $0.count <= 256 * 1024 })
        #expect(chunks.reduce(into: Data()) { $0.append($1) } == fixture.bytes.dropFirst(3))
        #expect(lengths.allSatisfy { $0 == Int64(fixture.bytes.count) })
        var seek = Data(), eof = Data([99])
        try await loader.readRange(offset: 55, count: 7) { seek = $0; _ = $1 }
        try await loader.readRange(offset: Int64(fixture.bytes.count), count: 4) { eof = $0; _ = $1 }
        #expect(seek == fixture.bytes.subdata(in: 55..<62) && eof.isEmpty)
        var allEnd = Data()
        // The installed SDK says all-to-end disregards requestedLength, including
        // NSIntegerMax. This is the same loop consumed by native fill.
        try await loader.read(offset: 599_999, length: Int64.max, allToEnd: true) { allEnd.append($0); _ = $1 }
        #expect(allEnd == fixture.bytes.subdata(in: 599_999..<fixture.bytes.count))
        // The retained chunks remain independent even after a genuine original mutation.
        let snapshot = chunks
        try Data(repeating: 9, count: fixture.bytes.count).write(to: fixture.file)
        #expect(chunks == snapshot && seek == fixture.bytes.subdata(in: 55..<62))
        do { try await loader.readRange(offset: 0, count: 4) { _, _ in Issue.record("Changed file delivered") } }
        catch { #expect(error as? PlaybackSourceAcquisitionError == .changedLocalFile) }
        try await loader.retireAndDrain(); #expect(loader.isFileClosed)
    }

    @Test(arguments: AcquisitionInvalidRange.allCases)
    fileprivate func invalidLocalRangesDoNotReachDelivery(_ fault: AcquisitionInvalidRange) async throws {
        let fixture = try AcquisitionFileFixture(); defer { fixture.remove() }
        let loader = ManagedLocalMediaLoader(); try await loader.prepare(fileURL: fixture.file)
        var deliveries = 0
        do {
            if fault == .overflow {
                try await loader.read(offset: 1, length: Int64.max, allToEnd: false) { _, _ in deliveries += 1 }
            } else { try await loader.readRange(offset: fault.offset, count: fault.count) { _, _ in deliveries += 1 } }
            Issue.record("Invalid range accepted")
        } catch { #expect(error as? PlaybackSourceAcquisitionError == .invalidRange) }
        #expect(deliveries == 0)
        try await loader.retireAndDrain()
    }

    @Test(arguments: AcquisitionInvalidFile.allCases)
    fileprivate func nonRegularSymlinkAndNonFileSourcesAreRejectedBeforeByteDelivery(_ fault: AcquisitionInvalidFile) async throws {
        let fixture = try AcquisitionFileFixture(); defer { fixture.remove() }
        let path = fixture.root.appendingPathComponent("rejected")
        let url: URL
        switch fault {
        case .directory: url = fixture.root
        case .symlink: try FileManager.default.createSymbolicLink(at: path, withDestinationURL: fixture.file); url = path
        case .fifo: #expect(mkfifo(path.path, mode_t(0o600)) == 0); url = path
        case .network: url = URL(string: "https://fixture.invalid/original")!
        case .missing: url = path
        }
        let loader = ManagedLocalMediaLoader()
        do { try await loader.prepare(fileURL: url); Issue.record("Invalid original opened") }
        catch { #expect(error as? PlaybackSourceAcquisitionError == .invalidLocalFile) }
        try await loader.retireAndDrain()
    }

    @Test func genuineTruncationBetweenValidationAndPreadProducesShortReadFailure() async throws {
        let fixture = try AcquisitionFileFixture(); defer { fixture.remove() }
        let file = fixture.file
        let loader = ManagedLocalMediaLoader(beforeReadHook: {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.truncate(atOffset: 0)
        })
        try await loader.prepare(fileURL: fixture.file)
        var deliveries = 0
        do { try await loader.readRange(offset: 0, count: 4) { _, _ in deliveries += 1 }; Issue.record("Short read delivered") }
        catch { #expect(error as? PlaybackSourceAcquisitionError == .readFailed) }
        #expect(deliveries == 0)
        try await loader.retireAndDrain(); #expect(loader.isFileClosed)
    }

    @Test func scrubCancelledBeforeAdmissionNeverReachesTheFile() async throws {
        let fixture = try AcquisitionFileFixture(); defer { fixture.remove() }
        let hold = AcquisitionIOHold(), loader = ManagedLocalMediaLoader(readCompletionHook: hold.hold)
        try await loader.prepare(fileURL: fixture.file)
        hold.release()
        let cancelled = Task { @MainActor in
            try await loader.readRange(offset: 4, count: 4) { _, _ in Issue.record("Cancelled scrub delivered") }
        }
        // The new task cannot enter the MainActor until this test suspends.
        cancelled.cancel()
        do { try await cancelled.value; Issue.record("Cancelled scrub succeeded") }
        catch { #expect(error is CancellationError) }
        #expect(hold.entries == 0 && loader.pendingReadCount == 0 && !loader.hasActiveByteOperations)
        try await loader.retireAndDrain()
        #expect(loader.isFileClosed)
    }

    @Test func cancellingQueuedScrubsAdmitsNewestReadBeforeHeldReadFinishes() async throws {
        let fixture = try AcquisitionFileFixture(); defer { fixture.remove() }
        let hold = AcquisitionIOHold(), loader = ManagedLocalMediaLoader(readCompletionHook: hold.hold)
        try await loader.prepare(fileURL: fixture.file)
        defer { hold.release(); loader.retire() }
        var deliveries: [Data] = []
        func scrub(_ offset: Int64) -> Task<Void, any Error> {
            Task { @MainActor in
                try await loader.readRange(offset: offset, count: 4) { bytes, _ in deliveries.append(bytes) }
            }
        }
        let first = scrub(0)
        try await waitUntil { hold.entered }
        let obsolete = [scrub(4), scrub(8), scrub(12)]
        try await waitUntil { loader.pendingReadCount == 4 }
        obsolete.forEach { $0.cancel() }
        #expect(loader.pendingReadCount == 1)
        var finished = false
        let latest = Task { @MainActor in
            defer { finished = true }
            try await loader.readRange(offset: 20, count: 4) { bytes, _ in deliveries.append(bytes) }
        }
        try await waitUntil { finished || loader.pendingReadCount == 2 }
        #expect(!finished && !loader.isFileClosed && deliveries.isEmpty)
        hold.release()
        try await first.value
        try await latest.value
        for task in obsolete {
            do { try await task.value; Issue.record("An obsolete scrub succeeded") }
            catch { #expect(error is CancellationError) }
        }
        #expect(deliveries.count == 2 && deliveries.contains(fixture.bytes[0..<4]) && deliveries.contains(fixture.bytes[20..<24]))
        #expect(hold.entries == 2 && loader.pendingReadCount == 0)
        try await loader.retireAndDrain()
        #expect(loader.isFileClosed && !loader.hasActiveByteOperations)
    }

    @Test func activeScrubRetainsItsSlotAcrossRepeatedQueuedCancellations() async throws {
        let fixture = try AcquisitionFileFixture(); defer { fixture.remove() }
        let hold = AcquisitionIOHold(), loader = ManagedLocalMediaLoader(readCompletionHook: hold.hold)
        try await loader.prepare(fileURL: fixture.file)
        defer { hold.release(); loader.retire() }
        var deliveries: [Data] = []
        func scrub(_ offset: Int64) -> Task<Void, any Error> {
            Task { @MainActor in
                try await loader.readRange(offset: offset, count: 4) { bytes, _ in deliveries.append(bytes) }
            }
        }
        let active = scrub(0)
        try await waitUntil { hold.entered }
        active.cancel()
        let kept = [scrub(4), scrub(8)]
        try await waitUntil { loader.pendingReadCount == 3 }
        for offset in 12..<28 {
            let obsolete = scrub(Int64(offset))
            try await waitUntil { loader.pendingReadCount == 4 }
            obsolete.cancel()
            do { try await obsolete.value; Issue.record("Cancelled read succeeded") }
            catch { #expect(error is CancellationError) }
            #expect(loader.pendingReadCount == 3 && hold.entries == 1)
        }
        let last = scrub(28)
        try await waitUntil { loader.pendingReadCount == 4 }
        do { try await scrub(32).value; Issue.record("An active read lost its slot") }
        catch { #expect(error as? PlaybackSourceAcquisitionError == .tooManyRequests) }
        #expect(deliveries.isEmpty && !loader.isFileClosed)
        hold.release()
        do { try await active.value; Issue.record("Cancelled active read delivered") }
        catch { #expect(error is CancellationError) }
        for task in kept + [last] { try await task.value }
        #expect(hold.entries == 4 && hold.bytes == fixture.bytes[28..<32])
        #expect(deliveries.count == 3)
        for offset in [4, 8, 28] { #expect(deliveries.contains(fixture.bytes[offset..<(offset + 4)])) }
        try await loader.retireAndDrain()
        #expect(loader.isFileClosed && loader.pendingReadCount == 0)
    }

    @Test func heldGenuineReadRetainsFDAndReferenceWhileQueuedJobsCancel() async throws {
        let fixture = try AcquisitionFileFixture(); defer { fixture.remove() }
        let hold = AcquisitionIOHold(), loader = ManagedLocalMediaLoader(readCompletionHook: hold.hold)
        let current = AcquisitionCurrent(entry()), lifetime = PlaybackSourceLifecycle(), releases = AcquisitionCounter()
        let managed = PlaybackSourceAcquisition(source: .local(fixture.file)) { await releases.increment() }
        _ = try await lifetime.prepare(ticket: current.ticket, using: .acquisition { _ in managed },
                                       currentTicket: { current.ticket }) { claim in
            try claim.acquisition.register(loader, receipt: claim.receipt)
            try await loader.prepare(fileURL: fixture.file)
        }
        var deliveries = 0
        let first = Task { @MainActor in try await loader.readRange(offset: 0, count: 4) { _, _ in deliveries += 1 } }
        try await waitUntil { hold.entered }
        let queued = (0..<3).map { index in Task { @MainActor in
            try await loader.readRange(offset: Int64(4 + index * 4), count: 4) { _, _ in deliveries += 1 }
        } }
        try await waitUntil { loader.pendingReadCount == 4 }
        do { try await loader.readRange(offset: 20, count: 4) { _, _ in deliveries += 1 }; Issue.record("Fifth read admitted") }
        catch { #expect(error as? PlaybackSourceAcquisitionError == .tooManyRequests) }
        lifetime.retireCurrent(); lifetime.retireCurrent()
        await Task.yield()
        #expect(!loader.isFileClosed && managed.state == .retiring && loader.hasActiveByteOperations)
        #expect(await releases.value == 0 && hold.bytes == fixture.bytes.prefix(4))
        hold.release()
        for task in [first] + queued {
            do { try await task.value; Issue.record("Retired genuine/queued read delivered") }
            catch { #expect(error is CancellationError) }
        }
        try await lifetime.waitUntilAvailable(context: lifetime.contextID)
        #expect(loader.isFileClosed && !loader.hasActiveByteOperations && loader.pendingReadCount == 0)
        #expect(deliveries == 0 && hold.entries == 1 && managed.state == .released)
        #expect(await releases.value == 1)
    }

    #if canImport(LibraryStore)
    @Test func realStoreIndependentReferencesAndReopenPreserveQueueAndOtherOriginal() async throws {
        let fixture = try AcquisitionStoreFixture(); defer { fixture.remove() }
        let firstItem = try await fixture.seed("first"), otherItem = try await fixture.seed("other")
        let track = firstItem.track, one = try #require(try await fixture.store.acquirePlaybackLease(for: track.id))
        let two = try #require(try await fixture.store.acquirePlaybackLease(for: track.id))
        #expect(one.id == two.id && one.url == two.url)
        let releases = AcquisitionCounter()
        let first = PlaybackSourceAcquisition(source: .local(one.url)) {
            await releases.increment(); try await fixture.store.releasePlaybackLease(one.id)
        }
        let second = PlaybackSourceAcquisition(source: .local(two.url)) {
            await releases.increment(); try await fixture.store.releasePlaybackLease(two.id)
        }
        #expect(first.id != second.id)
        #expect(await fixture.store.leases[one.id] == 2)
        let occurrences = [QueueEntry(track: track), QueueEntry(track: track)]
        let saved = QueueSnapshot(entries: occurrences, currentID: occurrences[1].id, position: 11)
        try await fixture.store.saveQueue(saved, account: track.id.account)
        let otherURL = try #require(try await fixture.store.localURL(for: otherItem.track.id))
        let otherBytes = try Data(contentsOf: otherURL)
        try await fixture.store.removeRetention("first", account: track.id.account)
        #expect(FileManager.default.fileExists(atPath: one.url.path))
        try await first.close(); try await first.close()
        #expect(await fixture.store.leases[one.id] == 1)
        #expect(FileManager.default.fileExists(atPath: one.url.path))
        try await second.close()
        #expect(await fixture.store.leases[one.id] == nil)
        #expect(!FileManager.default.fileExists(atPath: one.url.path))
        #expect(await releases.value == 2)
        #expect(await fixture.store.queue(account: track.id.account) == saved)
        #expect(try Data(contentsOf: otherURL) == otherBytes)
        let reopened = try LibraryStore(root: fixture.root)
        #expect(await reopened.queue(account: track.id.account) == saved)
        #expect(await reopened.downloads(account: track.id.account).map(\.artifactID) == [otherItem.artifactID])
        #expect(try Data(contentsOf: otherURL) == otherBytes)
    }

    @Test func realStoreCollectionFailureDecrementsOnceAndDoesNotStealRemainingPin() async throws {
        let fixture = try AcquisitionStoreFixture(); defer { fixture.remove() }
        let expectedStorageFailure = MusicError.storage("The local library could not be saved. Your previous saved state remains available.")
        let item = try await fixture.seed("protected"), first = try #require(try await fixture.store.acquirePlaybackLease(for: item.track.id))
        let second = try #require(try await fixture.store.acquirePlaybackLease(for: item.track.id))
        let other = try await fixture.seed("collectible"), otherLease = try #require(try await fixture.store.acquirePlaybackLease(for: other.track.id))
        let collateral = try await fixture.seed("retained")
        let collateralURL = try #require(try await fixture.store.localURL(for: collateral.track.id))
        try await fixture.store.removeRetention("protected", account: item.track.id.account)
        try await fixture.store.removeRetention("collectible", account: other.track.id.account)
        let count = AcquisitionCounter()
        let managed = PlaybackSourceAcquisition(source: .local(first.url)) {
            await count.increment(); try await fixture.store.releasePlaybackLease(first.id)
        }
        fixture.writer.reject = true
        // A separate genuine unretained artifact makes collection fail after the
        // decrement, while another reference to the primary original stays held.
        do { try await fixture.store.releasePlaybackLease(otherLease.id); Issue.record("Writer fault was not exercised") }
        catch { #expect(error as? MusicError == expectedStorageFailure) }
        for _ in 0..<2 {
            do { try await managed.close(); Issue.record("Collection writer failure disappeared") }
            catch { #expect(error as? MusicError == expectedStorageFailure) }
        }
        #expect(managed.state == .releaseFailed && managed.releaseFailure as? MusicError == expectedStorageFailure)
        #expect(await count.value == 1)
        #expect(await fixture.store.leases[first.id] == 1)
        // File collection follows durable metadata publication, so failed commit
        // leaves genuine bytes and the manifest intact for a later explicit repair.
        #expect(FileManager.default.fileExists(atPath: first.url.path))
        #expect(try Data(contentsOf: collateralURL) == fixture.bytes)
        fixture.writer.reject = false
        do { try await managed.close(); Issue.record("A completed decrement was replayed") }
        catch { #expect(error as? MusicError == expectedStorageFailure) }
        #expect(await fixture.store.leases[first.id] == 1)
        try await fixture.store.releasePlaybackLease(second.id)
        let reopened = try LibraryStore(root: fixture.root)
        #expect(await reopened.downloads(account: item.track.id.account).map(\.artifactID) == [collateral.artifactID])
        #expect(try Data(contentsOf: collateralURL) == fixture.bytes)
    }

    @Test func genuineStorePinSurvivesHeldFDCompletionAndReleasesAfterConfirmedClose() async throws {
        let fixture = try AcquisitionStoreFixture(); defer { fixture.remove() }
        let item = try await fixture.seed("held"), lease = try #require(try await fixture.store.acquirePlaybackLease(for: item.track.id))
        let hold = AcquisitionIOHold(), loader = ManagedLocalMediaLoader(readCompletionHook: hold.hold)
        let lifetime = PlaybackSourceLifecycle(), current = AcquisitionCurrent(.init(track: item.track, playbackPolicy: .downloadedOnly))
        let managed = PlaybackSourceAcquisition(source: .local(lease.url)) {
            await MainActor.run {
                #expect(loader.isFileClosed && !loader.hasActiveByteOperations)
            }
            #expect(await fixture.store.leases[lease.id] == 1)
            try await fixture.store.releasePlaybackLease(lease.id)
        }
        _ = try await lifetime.prepare(ticket: current.ticket, using: .acquisition { _ in managed },
                                       currentTicket: { current.ticket }) { claim in
            try claim.acquisition.register(loader, receipt: claim.receipt)
            try await loader.prepare(fileURL: lease.url)
        }
        var deliveries = 0
        let read = Task { @MainActor in try await loader.readRange(offset: 0, count: 4) { _, _ in deliveries += 1 } }
        try await waitUntil { hold.entered }
        try await fixture.store.removeRetention("held", account: item.track.id.account)
        lifetime.retireCurrent(); await Task.yield()
        #expect(await fixture.store.leases[lease.id] == 1)
        #expect(!loader.isFileClosed && FileManager.default.fileExists(atPath: lease.url.path))
        hold.release()
        do { try await read.value; Issue.record("Retired original delivered bytes") }
        catch { #expect(error is CancellationError) }
        try await lifetime.waitUntilAvailable(context: lifetime.contextID)
        #expect(loader.isFileClosed && managed.state == .released && deliveries == 0)
        #expect(await fixture.store.leases[lease.id] == nil)
        #expect(!FileManager.default.fileExists(atPath: lease.url.path))
    }

    @Test func rejectedDownloadedReferenceReleasesOnlyItsGenuineStoreAcquire() async throws {
        let fixture = try AcquisitionStoreFixture(); defer { fixture.remove() }
        let item = try await fixture.seed("same"), one = try #require(try await fixture.store.acquirePlaybackLease(for: item.track.id))
        let two = try #require(try await fixture.store.acquirePlaybackLease(for: item.track.id))
        let incoming = PlaybackSourceAcquisition(source: remoteSource()) { try await fixture.store.releasePlaybackLease(two.id) }
        let current = AcquisitionCurrent(.init(track: item.track, playbackPolicy: .downloadedOnly)), lifetime = PlaybackSourceLifecycle()
        do {
            _ = try await lifetime.prepare(ticket: current.ticket, using: .acquisition { _ in incoming },
                                          currentTicket: { current.ticket }) { _ in Issue.record("Rejected source reached factory") }
            Issue.record("Rejected remote reference admitted")
        } catch { #expect(error as? PlaybackSourceResolutionError == .downloadedOnlyRequiresLocalFile) }
        #expect(await fixture.store.leases[one.id] == 1 && incoming.state == .released)
        #expect(try Data(contentsOf: one.url) == fixture.bytes)
        try await fixture.store.releasePlaybackLease(one.id)
    }
    #endif
}

private enum AcquisitionFixtureFailure: Error, Equatable { case provider, preparation, drain, release, timeout, writer }
private enum AcquisitionStaleResult: CaseIterable { case staleSuccess, staleError, cancelled }
private enum AcquisitionInvalidFile: CaseIterable { case directory, symlink, fifo, network, missing }
private enum AcquisitionInvalidRange: CaseIterable {
    case negative, zero, tooLarge, pastEOF, overflow
    var offset: Int64 { self == .negative ? -1 : (self == .pastEOF ? 257 : 0) }
    var count: Int64 { self == .zero ? 0 : (self == .tooLarge ? 262_145 : 4) }
}
private actor AcquisitionCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}
@MainActor private final class AcquisitionCurrent {
    var ticket: PlaybackSourceResolutionTicket
    init(_ entry: QueueEntry) { ticket = .init(generation: UUID(), entry: entry) }
}
@MainActor private final class AcquisitionAsyncGate {
    private(set) var entered = false
    private var released = false
    private var continuation: CheckedContinuation<Void, any Error>?
    private var deadline: Task<Void, Never>?
    func hold() async throws {
        entered = true
        if released { return }
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            deadline = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                self?.expire()
            }
        }
    }
    func release() {
        released = true; deadline?.cancel(); deadline = nil
        let completion = continuation; continuation = nil; completion?.resume()
    }
    private func expire() {
        let completion = continuation; continuation = nil; deadline = nil
        completion?.resume(throwing: AcquisitionFixtureFailure.timeout)
    }
}
@MainActor private final class AcquisitionHeldBorrower: PlaybackSourceByteBorrower {
    let gate: AcquisitionAsyncGate
    private(set) var retired = false
    init(_ gate: AcquisitionAsyncGate) { self.gate = gate }
    func retire() { retired = true }
    func retireAndDrain() async throws { retire(); try await gate.hold() }
}
@MainActor private final class AcquisitionFailedDrain: PlaybackSourceByteBorrower {
    func retire() {}
    func retireAndDrain() async throws { throw AcquisitionFixtureFailure.drain }
}
/// Bounded blocking exists only on the genuine serial IO queue, never MainActor.
private final class AcquisitionIOHold: @unchecked Sendable {
    private let condition = NSCondition()
    private var didEnter = false
    private var released = false
    private var payload = Data()
    private var count = 0
    var entered: Bool { condition.withLock { didEnter } }
    var bytes: Data { condition.withLock { payload } }
    var entries: Int { condition.withLock { count } }
    func hold(_ bytes: Data) throws {
        condition.lock(); defer { condition.unlock() }
        didEnter = true; payload = bytes; count += 1
        let deadline = Date().addingTimeInterval(3)
        while !released {
            guard condition.wait(until: deadline) else { throw AcquisitionFixtureFailure.timeout }
        }
    }
    func release() { condition.withLock { released = true; condition.broadcast() } }
}
private struct AcquisitionFileFixture: Sendable {
    let root: URL
    let file: URL
    let bytes: Data
    init(size: Int = 256) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-acquisition-CPU-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        file = root.appendingPathComponent("unencoded-fixture.bin")
        bytes = Data((0..<size).map { UInt8($0 % 251) })
        try bytes.write(to: file)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}
@MainActor private func waitUntil(_ predicate: @MainActor () -> Bool) async throws {
    for _ in 0..<300 {
        if predicate() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw AcquisitionFixtureFailure.timeout
}
@MainActor private func acquisition(release: @escaping @Sendable () async throws -> Void) -> PlaybackSourceAcquisition {
    .init(source: .local(URL(fileURLWithPath: "/tmp/unused-acquisition-fixture.bin")), release: release)
}
private func entry(_ key: String = "recording", downloadedOnly: Bool = false) -> QueueEntry {
    .init(track: .init(id: .init(account: "acquisition-fixture", server: "fixture", library: "music", key: key),
                      title: key, artist: "Fixture", album: "Fixture", duration: 30),
          playbackPolicy: downloadedOnly ? .downloadedOnly : .automatic)
}
private func remoteRequest() -> AuthorizedRequest { .init(url: URL(string: "https://fixture.invalid/original")!, headers: [:]) }
private func remoteSource() -> PlaybackSource { .remote(remoteRequest()) }

#if canImport(LibraryStore)
private final class AcquisitionStoreWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var rejection = false
    var reject: Bool {
        get { lock.withLock { rejection } }
        set { lock.withLock { rejection = newValue } }
    }
    func write(_ data: Data, _ url: URL) throws {
        if reject { throw AcquisitionFixtureFailure.writer }
        try data.write(to: url, options: .atomic)
    }
}
private struct AcquisitionStoreFixture: Sendable {
    let root: URL
    let store: LibraryStore
    let writer: AcquisitionStoreWriter
    let bytes = Data((0..<256).map { UInt8($0 % 251) })
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-acquisition-TempStore-\(UUID())", isDirectory: true)
        writer = AcquisitionStoreWriter()
        let writer = self.writer
        store = try LibraryStore(root: root, manifestWriter: writer.write)
    }
    func seed(_ key: String) async throws -> OfflineTrack {
        let source = root.appendingPathComponent("unencoded-\(key).bin")
        try bytes.write(to: source)
        let part = MediaPart(id: key, path: "/library/parts/fixture/\(key).bin", size: Int64(bytes.count))
        let track = Track(id: .init(account: "store-acquisition-fixture", server: "fixture", library: "music", key: key),
                          title: key, artist: "Fixture", album: "Fixture", duration: 30, parts: [part])
        // Clearly labelled inspection substitution: real Store copy/hash/lease and
        // durability only, never a codec/native decode or playable-media assertion.
        return try await store.importOriginalFile(source, track: track, part: part, retentionID: key,
            metadataInspector: { _ in .init(codec: "fixture", container: "bin") })
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}
#endif
