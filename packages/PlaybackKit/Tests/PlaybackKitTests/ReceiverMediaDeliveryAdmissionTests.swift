#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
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

/// Genuine producer/canonical queue, existing acquisitions and same-FD readers. Source owners
/// are explicitly fictional fixture callbacks. No Controller/player/asset/HTTP/receiver is built.
@MainActor @Suite(.serialized)
struct ReceiverMediaDeliveryAdmissionTests {
    @Test func publicMetadataReusesPerOccurrenceStructuralIdentityValidation() throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        let first = try f.project(f.entries[0])
        #expect(first.entry == f.entries[0] && first.context != f.values[1].context)
        #expect(first.recording == f.values[2].recording && first.entry.id != f.entries[2].id)
        #expect(throws: ReceiverMediaDeliveryAdmissionError.invalidMetadata) {
            _ = try ReceiverDeliveryMetadata(entry: f.entries[0], recording: first.recording,
                context: f.values[1].context, principal: f.values[1].principal, ownerLifetimeID: f.ownerLifetime)
        }
        #expect(Mirror(reflecting: first).children.isEmpty)
    }

    @Test func completeMixedDuplicateQueueOnlyAcquiresCurrentAndExplicitAdjacentNext() async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        let original = f.queue.snapshot
        let command = try await f.prepare(next: f.entries[1].id)
        #expect(f.acquisitionVisits == Array(f.entries.prefix(2)).map(\.id))
        #expect(!f.permissionVisits.contains(f.entries[2].id))
        #expect(f.adapter.residentBindingCount == 2 && !f.adapter.isAdmissionInFlight)
        for reader in f.readers.values {
            let bytes = try await reader.readRange(offset: 0, count: 64)
            #expect(bytes == f.bytes.prefix(64))
        }
        try f.producer.dispatch(command) { _ in f.enqueues += 1 }
        #expect(f.enqueues == 1 && f.queue.snapshot == original)
        #expect(f.queue.snapshot.entries[2].playbackPolicy == .downloadedOnly)
        try await f.adapter.retireAndDrain()
        #expect(f.releasedIDs.count == 2 && f.adapter.residentBindingCount == 0)
    }

    @Test func unavailableFuturePermissionDoesNotEraseMetadataOrSpeculativelyAcquire() async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        f.permitted = [f.entries[0].id]
        let command = try await f.prepare()
        try f.producer.dispatch(command) { _ in f.enqueues += 1 }
        #expect(f.acquisitionVisits == [f.entries[0].id])
        #expect(!f.permissionVisits.contains(f.entries[1].id) && !f.permissionVisits.contains(f.entries[2].id))
        #expect(f.queue.snapshot.entries == f.entries && f.enqueues == 1)
        try await f.adapter.retireAndDrain()
    }

    @Test func unknownPermissionRefusesBeforeAcquireAndCanRecoverWithCurrentOwner() async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        f.permitted.remove(f.entries[0].id)
        await #expect(throws: ReceiverMediaDeliveryAdmissionError.unavailable) { _ = try await f.prepare() }
        #expect(f.acquisitionVisits.isEmpty && f.adapter.residentBindingCount == 0 && f.enqueues == 0)
        f.permitted.insert(f.entries[0].id)
        _ = try await f.prepare()
        #expect(f.acquisitionVisits == [f.entries[0].id])
        try await f.adapter.retireAndDrain()
    }

    @Test func nonAdjacentNextNeverInvokesOwnerPermissionOrAcquire() async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        await #expect(throws: NetworkReceiverProducerIssue.invalidOfferWindow) { _ = try await f.prepare(next: f.entries[2].id) }
        #expect(f.permissionVisits.isEmpty && f.acquisitionVisits.isEmpty && f.queue.snapshot.entries == f.entries)
        try await f.adapter.retireAndDrain()
    }

    @Test func wholeOversizedCanonicalQueueRefusesWithoutPrefixProjectionOrMutation() async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        let entries = (0..<1_025).map { _ in QueueEntry(track: f.entries[0].track) }
        let accepted = f.queue.replace(entries: entries, startingAt: entries[0].id)
        #expect(accepted)
        let before = f.queue.snapshot
        await #expect(throws: NetworkReceiverAdmissionIssue.queueCapacity) { _ = try await f.prepare() }
        #expect(f.queue.snapshot == before && f.queue.snapshot.entries.count == 1_025)
        #expect(f.metadataVisits.isEmpty && f.acquisitionVisits.isEmpty)
        try await f.adapter.retireAndDrain()
    }

    @Test(arguments: ["wrongPart", "unknownContent"])
    func invalidOriginalSelectionRefusesBeforeAnyAcquire(_ fault: String) async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        let base = f.values[1]
        let representation = try ListeningRepresentationReference.plexOriginal(partID: fault == "wrongPart" ? "absent-part" : "plex-part",
            evidence: fault == "unknownContent" ? .unknown : .originalContent(f.content))
        f.values[1] = try .init(entry: base.entry,
            recording: .init(recordingID: base.recording.recordingID, representation: representation),
            context: base.context, principal: base.principal, ownerLifetimeID: base.ownerLifetimeID)
        f.queue.select(f.entries[1].id)
        #expect(f.queue.snapshot.currentID == f.entries[1].id)
        await #expect(throws: ReceiverMediaDeliveryAdmissionError.requiresFreshOriginal) { _ = try await f.prepare() }
        #expect(f.acquisitionVisits.isEmpty)
        try await f.adapter.retireAndDrain()
    }

    @Test func wrongReturnedContentClosesOnlyItsFreshReferenceWithoutOpeningReader() async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        f.returnedContent = try .init(sha256: String(repeating: "0", count: 64), bytes: f.content.bytes)
        await #expect(throws: ReceiverMediaDeliveryAdmissionError.requiresFreshOriginal) { _ = try await f.prepare() }
        #expect(f.acquisitions.count == 1 && f.releasedIDs.count == 1 && f.readers.isEmpty)
        #expect(f.adapter.residentBindingCount == 0)
        try await f.adapter.retireAndDrain()
    }

    @Test func repeatedRecordingAcquisitionsAreIndependentAndDuplicateHandleIsNotReleasedTwice() async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        let entries = [f.entries[0], f.entries[2]]
        let accepted = f.queue.replace(entries: entries, startingAt: entries[0].id)
        #expect(accepted)
        _ = try await f.prepare(next: entries[1].id)
        #expect(f.acquisitions.count == 2 && Set(f.acquisitions.map(\.id)).count == 2)
        try await f.adapter.retireAndDrain()
        #expect(Set(f.releasedIDs).count == 2)
        f.producer.retireSource()
        f.duplicateHandle = true
        await #expect(throws: ReceiverMediaDeliveryAdmissionError.requiresFreshOriginal) { _ = try await f.prepare(next: entries[1].id) }
        try await f.adapter.retireAndDrain()
        #expect(f.releasedIDs.count == 3 && Set(f.releasedIDs).count == 3)
    }

    @Test func stalePermissionCallbackStopsBeforeSourceAcquisition() async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        f.permissionHook = {
            let restored = f.queue.restore(f.queue.snapshot)
            #expect(restored)
        }
        await #expect(throws: NetworkReceiverProducerIssue.staleCapture) { _ = try await f.prepare() }
        #expect(f.acquisitionVisits.isEmpty && f.enqueues == 0)
        try await f.adapter.retireAndDrain()
    }

    @Test(arguments: [false, true])
    func heldAcquireStaleSuccessAndErrorNeverPublishOrConsultNewOwner(_ failing: Bool) async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        let gate = DeliveryAsyncGate(); defer { gate.open() }
        f.acquireHook = { await gate.hold(); if failing { throw DeliveryFixtureError.ownerFailure } }
        let task = Task { @MainActor in try await f.prepare() }
        try await gate.waitUntilHeld()
        let restore = f.queue.restore(f.queue.snapshot)
        #expect(restore)
        gate.open()
        await #expect(throws: NetworkReceiverProducerIssue.staleCapture) { _ = try await task.value }
        #expect(f.readers.isEmpty && f.permissionVisits.count == 1 && f.enqueues == 0)
        #expect(f.acquisitions.count == (failing ? 0 : 1) && f.releasedIDs.count == (failing ? 0 : 1))
        try await f.adapter.retireAndDrain()
    }

    @Test func heldStatusABAProducesZeroMetadataPermissionAndAcquireCallbacks() async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        let gate = DeliveryAsyncGate(); defer { gate.open() }
        let original = f.evidence
        let task = Task { @MainActor in
            try await f.producer.prepare(.load) { _ in await gate.hold(); return original }
        }
        try await gate.waitUntilHeld()
        let restore = f.queue.restore(f.queue.snapshot)
        #expect(restore)
        gate.open()
        await #expect(throws: NetworkReceiverProducerIssue.staleCapture) { _ = try await task.value }
        #expect(f.metadataVisits.isEmpty && f.permissionVisits.isEmpty && f.acquisitionVisits.isEmpty)
        try await f.adapter.retireAndDrain()
    }

    @Test func positionTicksRemainNeutralDuringAnOriginalAdmission() async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        f.permissionHook = { f.queue.setPosition(67) }
        let revision = f.queue.revisionID
        let command = try await f.prepare()
        try f.producer.dispatch(command) { _ in f.enqueues += 1 }
        #expect(f.queue.revisionID == revision && f.queue.snapshot.position == 67 && f.enqueues == 1)
        try await f.adapter.retireAndDrain()
    }

    @Test func ownerLifetimeChangeDuringAcquireRefusesAndClosesReturnedFreshReference() async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        f.acquireHook = { f.ownerLifetime = UUID() }
        await #expect(throws: ReceiverMediaDeliveryAdmissionError.unavailable) { _ = try await f.prepare() }
        #expect(f.acquisitions.count == 1 && f.releasedIDs.count == 1 && f.readers.isEmpty)
        try await f.adapter.retireAndDrain()
    }

    @Test func retirementDuringHeldActualHashKeepsPhysicalWorkAndReferenceUntilDrain() async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        let gate = DeliveryIOGate(); gate.arm(); defer { gate.open() }
        f.ioHook = gate.hold
        let task = Task { @MainActor in try await f.prepare() }
        try await gate.waitUntilEntered()
        f.producer.retireSource()
        let loader = try #require(f.loaders.values.first)
        #expect(loader.hasActiveByteOperations && loader.pendingReadCount == 1 && !loader.isFileClosed)
        #expect(f.adapter.residentBindingCount == 1 && f.adapter.isAdmissionInFlight && f.releasedIDs.isEmpty)
        gate.open()
        await #expect(throws: NetworkReceiverProducerIssue.staleCapture) { _ = try await task.value }
        try await f.adapter.retireAndDrain()
        #expect(loader.isFileClosed && !loader.hasActiveByteOperations && f.releasedIDs.count == 1)
    }

    @Test func replacementWhileHeldActualRangeKeepsOldRegistrationBackpressure() async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        let gate = DeliveryIOGate(); defer { gate.open() }
        f.ioHook = gate.hold
        _ = try await f.prepare()
        let reader = try #require(f.readers.values.first), loader = try #require(f.loaders.values.first)
        gate.arm()
        let reading = Task { @MainActor in try await reader.readRange(offset: 0, count: 64) }
        try await gate.waitUntilEntered()
        let newOwner = f.newAdapter()
        f.registrationID = UUID()
        let installed = f.producer.registerSourceOwner(newOwner.makeRegistration(), id: f.registrationID)
        #expect(!installed && f.releasedIDs.isEmpty && !loader.isFileClosed)
        await #expect(throws: NetworkReceiverProducerIssue.sourceOwnerUnavailable) { _ = try await f.prepare() }
        #expect(f.acquisitionVisits.count == 1)
        gate.open()
        do { _ = try await reading.value; Issue.record("Retired reader published bytes") } catch { #expect(error is CancellationError) }
        try await f.adapter.retireAndDrain()
        f.registrationID = UUID()
        let retry = f.producer.registerSourceOwner(newOwner.makeRegistration(), id: f.registrationID)
        #expect(retry && loader.isFileClosed && f.releasedIDs.count == 1)
        _ = try await f.prepare()
        try await newOwner.retireAndDrain()
        #expect(f.releasedIDs.count == 2)
    }

    @Test func explicitlyInjectedUnconfirmedBorrowerDrainBlocksFreshAdapterReplacement() async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        f.openOverride = { original in
            let claim = try original.acquisition.claim()
            try original.acquisition.register(DeliveryFailedBorrower(), receipt: claim.receipt)
            try await original.acquisition.close(receipt: claim.receipt).get()
            throw DeliveryFixtureError.drainFailure
        }
        await #expect(throws: ReceiverMediaDeliveryAdmissionError.preparationFailed) { _ = try await f.prepare() }
        #expect(f.adapter.residentBindingCount == 1 && f.releasedIDs.isEmpty)
        let newOwner = f.newAdapter()
        f.registrationID = UUID()
        let installed = f.producer.registerSourceOwner(newOwner.makeRegistration(), id: f.registrationID)
        #expect(!installed && f.adapter.residentBindingCount == 1)
        await #expect(throws: NetworkReceiverProducerIssue.sourceOwnerUnavailable) { _ = try await f.prepare() }
        #expect(f.acquisitionVisits.count == 1 && f.releasedIDs.isEmpty)
        await #expect(throws: ReceiverMediaDeliveryAdmissionError.retirementFailed) { try await f.adapter.retireAndDrain() }
    }

    @Test func terminalReleaseFailureFreesConfirmedDrainWithoutReplayingTheCallback() async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        f.failRelease = true
        _ = try await f.prepare()
        await #expect(throws: ReceiverMediaDeliveryAdmissionError.retirementFailed) { try await f.adapter.retireAndDrain() }
        #expect(f.adapter.residentBindingCount == 0 && f.releasedIDs.count == 1)
        await #expect(throws: ReceiverMediaDeliveryAdmissionError.retirementFailed) { try await f.adapter.retireAndDrain() }
        #expect(f.releasedIDs.count == 1 && f.loaders.values.allSatisfy { $0.isFileClosed })
        let newOwner = f.newAdapter()
        f.registrationID = UUID()
        let installed = f.producer.registerSourceOwner(newOwner.makeRegistration(), id: f.registrationID)
        #expect(installed)
        f.failRelease = false
        _ = try await f.prepare()
        try await newOwner.retireAndDrain()
        #expect(f.releasedIDs.count == 2)
    }

    @Test func entirelyIdleOwnerReplacementSucceedsImmediatelyWithoutRetry() async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        let next = f.newAdapter()
        f.registrationID = UUID()
        let installed = f.producer.registerSourceOwner(next.makeRegistration(), id: f.registrationID)
        #expect(installed && f.adapter.residentBindingCount == 0 && !f.adapter.isAdmissionInFlight)
        _ = try await f.prepare()
        try await next.retireAndDrain()
        #expect(f.releasedIDs.count == 1)
    }

    @Test func alreadyDrainedOwnerReplacementSucceedsImmediatelyWithoutRetry() async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        _ = try await f.prepare()
        try await f.adapter.retireAndDrain()
        let next = f.newAdapter()
        f.registrationID = UUID()
        let installed = f.producer.registerSourceOwner(next.makeRegistration(), id: f.registrationID)
        #expect(installed && f.releasedIDs.count == 1)
        _ = try await f.prepare()
        try await next.retireAndDrain()
        #expect(f.releasedIDs.count == 2)
    }

    @Test(arguments: [false, true])
    func rawMetadataFailureIsSafeAndRetirementDuringErrorIsStale(_ retire: Bool) async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        f.metadataHook = {
            if retire { f.adapter.retire() }
            throw NSError(domain: "private-file-path", code: 1, userInfo: [NSFilePathErrorKey: f.url.path])
        }
        let expected: ReceiverMediaDeliveryAdmissionError = retire ? .staleOwner : .unavailable
        await #expect(throws: expected) { _ = try await f.prepare() }
        #expect(f.acquisitionVisits.isEmpty && f.permissionVisits.isEmpty)
        f.metadataHook = nil
        try await f.adapter.retireAndDrain()
    }

    @Test func reentrantRetirementCannotOverwriteNewlyRegisteredOwner() async throws {
        let f = try DeliveryFixture(); defer { f.clean() }
        let replacement = f.newAdapter(), first = f.newAdapter()
        var once = false
        f.registrationID = UUID()
        let wrapped = NetworkReceiverSourceRegistration(metadata: { _ in nil }, admit: { _ in nil }, isCurrent: { _, _ in false },
            retire: {
                guard !once else { return }; once = true
                f.registrationID = UUID()
                let inner = f.producer.registerSourceOwner(replacement.makeRegistration(), id: f.registrationID)
                #expect(inner)
            })
        let initial = f.producer.registerSourceOwner(wrapped, id: f.registrationID)
        #expect(initial)
        f.registrationID = UUID()
        let outer = f.producer.registerSourceOwner(first.makeRegistration(), id: f.registrationID)
        #expect(!outer)
        _ = try await f.prepare()
        #expect(f.acquisitionVisits.count == 1)
        try await replacement.retireAndDrain()
    }

    #if canImport(LibraryStore)
    @Test func genuineStoreHeldHashRetirementKeepsPinUntilActualCloseAtDecrement() async throws {
        let s = try DeliveryStoreFixture(); defer { s.clean() }
        let original = try await s.seed("held-hash")
        let f = try DeliveryFixture(); defer { f.clean() }
        let gate = DeliveryIOGate(); gate.arm(); defer { gate.open() }
        f.ioHook = gate.hold
        try f.useStored(original, fixture: s)
        let opening = Task { @MainActor in try await f.prepare() }
        try await gate.waitUntilEntered()
        try await s.store.removeRetention("held-hash", account: original.track.id.account)
        f.producer.retireSource()
        #expect(await s.store.leases[original.artifactID] == 1)
        #expect(f.releasedIDs.isEmpty && f.adapter.residentBindingCount == 1)
        gate.open()
        await #expect(throws: NetworkReceiverProducerIssue.staleCapture) { _ = try await opening.value }
        try await f.adapter.retireAndDrain()
        #expect(await s.store.leases[original.artifactID] == nil)
        #expect(f.releasedIDs.count == 1 && f.loaders.values.allSatisfy { $0.isFileClosed })

        // The adapter above waits for its outstanding factory before closing. Separately
        // exercise the SAME acquisition's drain boundary while genuine hashing is held.
        // This observer schedules the test only; actual FD state at Store decrement is proof.
        let direct = try await s.seed("held-hash-original-claim")
        let receipt = try #require(try await s.store.acquireReceiverDeliveryLease(for: s.selection(direct)))
        let fileURL: URL
        do { fileURL = try await s.store.receiverDeliveryURL(for: receipt) }
        catch {
            _ = try await s.store.releaseReceiverDeliveryLease(receipt)
            throw error
        }
        let directGate = DeliveryIOGate(); directGate.arm(); defer { directGate.open() }
        let boundary = DeliveryHashDrainBoundary()
        let loader = ManagedLocalMediaLoader(readCompletionHook: directGate.hold)
        let source = PlaybackSourceAcquisition(source: .local(fileURL)) {
            await MainActor.run {
                boundary.recordReleaseCallback()
                #expect(loader.isFileClosed && !loader.hasActiveByteOperations && loader.pendingReadCount == 0)
            }
            #expect(await s.store.leases[direct.artifactID] == 1)
            let released = try await s.store.releaseReceiverDeliveryLease(receipt)
            #expect(released)
        }
        let observer = DeliveryHashDrainEntryObserver(loader: loader, boundary: boundary)
        var claim: PlaybackSourceClaim?
        var hashing: Task<Void, any Error>?
        var closing: Task<Result<Void, any Error>, Never>?
        do {
            let ownedClaim = try source.claim()
            claim = ownedClaim
            try source.register(observer, receipt: ownedClaim.receipt)
            let expectedContent = try s.content
            let hash = Task<Void, any Error> { @MainActor in
                try await loader.prepare(fileURL: fileURL, expectedContent: expectedContent)
            }
            hashing = hash
            try await directGate.waitUntilEntered()
            #expect(loader.hasActiveByteOperations && loader.pendingReadCount == 1 && !loader.isFileClosed)
            #expect(await s.store.leases[direct.artifactID] == 1)
            try await s.store.removeRetention("held-hash-original-claim", account: direct.track.id.account)
            let close = Task<Result<Void, any Error>, Never> { @MainActor in
                defer { boundary.signal(.closeCompleted) }
                return await source.close(receipt: ownedClaim.receipt)
            }
            closing = close
            // No timing/yield assumption: normal close enters the real borrower's drain;
            // the omitted-drain control instead reaches the actual release callback first.
            let reached = await boundary.waitUntilReached()
            #expect(reached != .closeCompleted)
            directGate.open()
            do { try await hash.value; Issue.record("Retired original-claim hash completed") }
            catch { #expect(error is CancellationError) }
            try await close.value.get()
            // Also closes the real descriptor after the intentional omitted-drain control.
            // This is fixture cleanup, never a repeated storage release or drain witness.
            try await loader.retireAndDrain()
            #expect(loader.isFileClosed && !loader.hasActiveByteOperations && loader.pendingReadCount == 0)
            #expect(boundary.releaseCallbacks == 1 && source.state == .released)
            #expect(await s.store.leases[direct.artifactID] == nil)
        } catch {
            directGate.open()
            if let hashing { _ = await hashing.result }
            if let closing { _ = await closing.value }
            else if let claim { _ = await source.close(receipt: claim.receipt) }
            else { try await source.close() }
            do { try await loader.retireAndDrain() }
            catch { Issue.record(error, "Actual hash fixture descriptor drain failed") }
            throw error
        }
    }

    @Test func genuineStoreHeldRangeDrainsBeforeExactReceiptReleaseAndPreservesOtherPin() async throws {
        let s = try DeliveryStoreFixture(); defer { s.clean() }
        let original = try await s.seed("held-range")
        let f = try DeliveryFixture(); defer { f.clean() }
        let gate = DeliveryIOGate(); defer { gate.open() }
        f.ioHook = gate.hold
        try f.useStored(original, fixture: s)
        let second = try #require(try await s.store.acquireReceiverDeliveryLease(for: s.selection(original)))
        _ = try await f.prepare()
        let reader = try #require(f.readers.values.first)
        try await s.store.removeRetention("held-range", account: original.track.id.account)
        gate.arm()
        let reading = Task { @MainActor in try await reader.readRange(offset: 0, count: 64) }
        try await gate.waitUntilEntered()
        f.producer.retireSource()
        #expect(await s.store.leases[original.artifactID] == 2)
        #expect(f.releasedIDs.isEmpty)
        gate.open()
        do { _ = try await reading.value; Issue.record("Retired Store reader published") } catch { #expect(error is CancellationError) }
        try await f.adapter.retireAndDrain()
        #expect(await s.store.leases[original.artifactID] == 1)
        #expect(f.releasedIDs.count == 1)
        let released = try await s.store.releaseReceiverDeliveryLease(second)
        #expect(released)
        #expect(await s.store.leases[original.artifactID] == nil)
    }

    @Test func genuineStoreCollectionFailureConsumesOnceAndCannotStealIndependentPin() async throws {
        let s = try DeliveryStoreFixture(); defer { s.clean() }
        let original = try await s.seed("shared"), unrelated = try await s.seed("unrelated")
        let unrelatedLegacy = try #require(try await s.store.acquirePlaybackLease(for: unrelated.track.id))
        let second = try #require(try await s.store.acquireReceiverDeliveryLease(for: s.selection(original)))
        let f = try DeliveryFixture(); defer { f.clean() }
        try f.useStored(original, fixture: s)
        _ = try await f.prepare()
        try await s.store.removeRetention("unrelated", account: unrelated.track.id.account)
        s.writer.reject(true)
        do { try await s.store.releasePlaybackLease(unrelatedLegacy.id); Issue.record("Injected writer did not fail") }
        catch { #expect(error as? MusicError == .storage("The local library could not be saved. Your previous saved state remains available.")) }
        await #expect(throws: ReceiverMediaDeliveryAdmissionError.retirementFailed) { try await f.adapter.retireAndDrain() }
        #expect(await s.store.leases[original.artifactID] == 1)
        #expect(f.adapter.residentBindingCount == 0 && f.releasedIDs.count == 1)
        await #expect(throws: ReceiverMediaDeliveryAdmissionError.retirementFailed) { try await f.adapter.retireAndDrain() }
        #expect(await s.store.leases[original.artifactID] == 1)
        #expect(f.releasedIDs.count == 1)
        s.writer.reject(false)
        let released = try await s.store.releaseReceiverDeliveryLease(second)
        #expect(released)
    }

    @Test func genuineStoredPartMetadataMismatchFailsBeforeCreatingPin() async throws {
        let s = try DeliveryStoreFixture(); defer { s.clean() }
        let original = try await s.seed("wrong-stored-part")
        let f = try DeliveryFixture(); defer { f.clean() }
        try f.useStored(original, fixture: s)
        f.acquireOverride = { value in
            let content = try s.content
            let wrong = MediaPart(id: "wrong", path: "/wrong.fixture", size: content.bytes)
            let selection = ReceiverOriginalSelection.plex(recording: value.entry.track.id, part: wrong, expectedContent: content)
            _ = try await s.store.acquireReceiverDeliveryLease(for: selection)
            return nil
        }
        await #expect(throws: ReceiverMediaDeliveryAdmissionError.unavailable) { _ = try await f.prepare() }
        #expect(await s.store.leases[original.artifactID] == nil)
        #expect(f.acquisitions.isEmpty && f.adapter.residentBindingCount == 0)
        try await f.adapter.retireAndDrain()
    }
    #endif
}

private enum DeliveryFixtureError: Error, Equatable { case ownerFailure, timedOut, drainFailure, writerFailure }

/// TEST ONLY: a latched causal event. It never certifies FD close, drain or permission.
@MainActor private final class DeliveryHashDrainBoundary {
    enum Point: Equatable { case drainEntry, releaseCallback, closeCompleted }
    private(set) var releaseCallbacks = 0
    private var point: Point?
    private var waiter: CheckedContinuation<Point, Never>?
    func recordReleaseCallback() {
        releaseCallbacks += 1
        signal(.releaseCallback)
    }
    func signal(_ value: Point) {
        guard point == nil else { return }
        point = value
        let continuation = waiter; waiter = nil
        continuation?.resume(returning: value)
    }
    func waitUntilReached() async -> Point {
        if let point { return point }
        return await withCheckedContinuation { waiter = $0 }
    }
}

/// TEST ONLY, non-owning delegation: the existing loader remains the sole FD/drain
/// implementation. The entry marker observes scheduling and grants no storage release.
@MainActor private final class DeliveryHashDrainEntryObserver: PlaybackSourceByteBorrower {
    private let loader: ManagedLocalMediaLoader
    private let boundary: DeliveryHashDrainBoundary
    init(loader: ManagedLocalMediaLoader, boundary: DeliveryHashDrainBoundary) {
        self.loader = loader; self.boundary = boundary
    }
    func retire() { loader.retire() }
    func retireAndDrain() async throws {
        boundary.signal(.drainEntry)
        try await loader.retireAndDrain()
    }
}

@MainActor private final class DeliveryFixture {
    let root: URL
    let url: URL
    let bytes = Data((0..<8_193).map { UInt8($0 % 251) })
    let content: VerifiedOriginalContentID
    let authority = UUID()
    var entries: [QueueEntry]
    var values: [ReceiverDeliveryMetadata]
    var ownerLifetime: UUID
    var queue: PlaybackQueue
    var generation = UUID(), registrationID = UUID()
    var evidence: NetworkReceiverProducerEvidence
    var sequence: UInt64 = 0
    var permitted: Set<UUID>
    var metadataVisits: [UUID] = [], permissionVisits: [UUID] = [], acquisitionVisits: [UUID] = []
    var releasedIDs: [UUID] = [], acquisitions: [PlaybackSourceAcquisition] = []
    var loaders: [UUID: ManagedLocalMediaLoader] = [:]
    var readers: [UUID: PlaybackOriginalByteReader] = [:]
    var enqueues = 0, failRelease = false, duplicateHandle = false
    var returnedContent: VerifiedOriginalContentID?
    var metadataHook: (@MainActor () throws -> Void)?
    var permissionHook: (@MainActor () -> Void)?
    var acquireHook: (@MainActor () async throws -> Void)?
    var ioHook: (@Sendable (Data) throws -> Void)?
    var acquireOverride: ReceiverMediaDeliveryAdmission.AcquireOriginal?
    var openOverride: (@MainActor @Sendable (ReceiverDeliveryOriginal) async throws -> PlaybackOriginalByteReader)?
    lazy var adapter = newAdapter()
    lazy var producer = NetworkReceiverProducer(authorityID: authority,
        canonical: { [unowned self] in .init(queue: queue.snapshot, revision: queue.revision, revisionID: queue.revisionID,
            sourceGeneration: generation, sourceRegistrationID: registrationID, isRevisionExhausted: queue.isRevisionExhausted) },
        issueCommand: { [unowned self] in sequence += 1; return .init(sequence: sequence, operationID: UUID()) })

    init() throws {
        root = deliveryRoot(); url = root.appendingPathComponent("original.fixture")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try bytes.write(to: url)
        content = try .init(sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), bytes: Int64(bytes.count))
        let library = DeviceLibraryID(rawValue: UUID()), local = LocalMusicID(libraryID: library, rawValue: UUID())
        let principal = try PlexListeningPrincipal(bootstrapAccountID: "fixture-bootstrap", personID: "fixture-person")
        let plex = try PlexListeningRecording(principal: principal, serverMachineID: "fixture-server", libraryID: "fixture-library", recordingKey: "fixture-plex")
        let a = Track(id: local.mediaID, title: "A", artist: "Fictional owner", album: "Fixture", duration: 120)
        let part = MediaPart(id: "plex-part", path: "/fixture/plex-original", size: Int64(bytes.count))
        let b = Track(id: .init(account: principal.personID, server: plex.serverMachineID, library: plex.libraryID, key: plex.recordingKey),
            title: "B", artist: "Fictional owner", album: "Fixture", duration: 120, parts: [part])
        entries = [QueueEntry(track: a), QueueEntry(track: b), QueueEntry(track: a, playbackPolicy: .downloadedOnly)]
        ownerLifetime = UUID()
        let localReference = try ListeningRecordingReference(recordingID: .device(local), representation: .deviceOriginal(evidence: .originalContent(content)))
        let plexReference = try ListeningRecordingReference(recordingID: .plex(plex), representation: .plexOriginal(partID: part.id, evidence: .originalContent(content)))
        values = try [ReceiverDeliveryMetadata(entry: entries[0], recording: localReference, context: .device(library), ownerLifetimeID: ownerLifetime),
            ReceiverDeliveryMetadata(entry: entries[1], recording: plexReference,
                context: .plex(.init(account: principal.personID, server: plex.serverMachineID, library: plex.libraryID)), principal: principal, ownerLifetimeID: ownerLifetime),
            ReceiverDeliveryMetadata(entry: entries[2], recording: localReference, context: .device(library), ownerLifetimeID: ownerLifetime)]
        queue = .init(snapshot: .init(entries: entries, currentID: entries[0].id, position: 11))
        permitted = Set(entries.map(\.id))
        let lifetime = try NetworkReceiverLifetime(authorityID: authority, receiverID: UUID(), routeID: UUID(), sessionID: UUID(), epoch: 1, provider: .castApplication)
        evidence = .init(lifetime: lifetime, isOwned: true, statusKnown: true, statusRevision: 1, capabilityRevision: UUID(),
            capabilities: .init(actions: [.load, .resume, .next, .previous, .seek, .pause, .stop], queue: .supported), bindings: [])
        try producer.activate(evidence)
        let installed = producer.registerSourceOwner(adapter.makeRegistration(), id: registrationID)
        guard installed else { throw DeliveryFixtureError.ownerFailure }
    }
    func project(_ entry: QueueEntry) throws -> ReceiverDeliveryMetadata {
        metadataVisits.append(entry.id)
        try metadataHook?()
        guard let value = values.first(where: { $0.entry.id == entry.id }) else { throw DeliveryFixtureError.ownerFailure }
        return try .init(entry: value.entry, recording: value.recording, context: value.context,
                         principal: value.principal, ownerLifetimeID: ownerLifetime)
    }
    func newAdapter() -> ReceiverMediaDeliveryAdmission {
        .init(metadata: { [unowned self] entry in try project(entry) }, acquireOriginal: { [unowned self] value in
            acquisitionVisits.append(value.entry.id)
            try await acquireHook?()
            if let acquireOverride { return try await acquireOverride(value) }
            if duplicateHandle, let prior = acquisitions.last(where: { $0.state == .consumed }) {
                return .init(acquisition: prior, content: content)
            }
            let loader = ManagedLocalMediaLoader(readCompletionHook: ioHook)
            let referenceID = UUID()
            let a = PlaybackSourceAcquisition(source: .local(url)) { [self] in
                await MainActor.run {
                    #expect(!loader.hasActiveByteOperations && loader.pendingReadCount == 0)
                    releasedIDs.append(referenceID)
                }
                let shouldFail = await MainActor.run { self.failRelease }
                if shouldFail { throw DeliveryFixtureError.writerFailure }
            }
            acquisitions.append(a); loaders[a.id] = loader
            return .init(acquisition: a, content: returnedContent ?? content)
        }, isCurrent: { [unowned self] value in
            permissionVisits.append(value.entry.id); permissionHook?()
            return permitted.contains(value.entry.id) && value.ownerLifetimeID == ownerLifetime
        }, openReader: { [unowned self] original in
            if let openOverride { return try await openOverride(original) }
            guard let loader = loaders[original.acquisition.id] else { throw DeliveryFixtureError.ownerFailure }
            let reader = try await original.acquisition.openOriginalReader(expectedContent: original.content, loader: loader)
            readers[reader.id] = reader
            return reader
        })
    }
    func prepare(next: UUID? = nil) async throws -> NetworkReceiverPreparedCommand {
        let original = evidence
        return try await producer.prepare(.load, offerNext: next) { _ in original }
    }
    func clean() { try? FileManager.default.removeItem(at: root) }

    #if canImport(LibraryStore)
    func useStored(_ original: OfflineTrack, fixture: DeliveryStoreFixture) throws {
        let part = try #require(original.track.parts.first)
        let principal = try PlexListeningPrincipal(bootstrapAccountID: "fixture-bootstrap", personID: original.track.id.account)
        let recording = try PlexListeningRecording(principal: principal, serverMachineID: original.track.id.server,
            libraryID: original.track.id.library, recordingKey: original.track.id.key)
        entries = [QueueEntry(track: original.track)]
        values = [try .init(entry: entries[0], recording: .init(recordingID: .plex(recording),
            representation: .plexOriginal(partID: part.id, evidence: .originalContent(fixture.content))),
            context: .plex(.init(account: original.track.id.account, server: original.track.id.server, library: original.track.id.library)),
            principal: principal, ownerLifetimeID: ownerLifetime)]
        let restored = queue.restore(.init(entries: entries, currentID: entries[0].id, position: 11))
        guard restored else { throw DeliveryFixtureError.ownerFailure }
        permitted = [entries[0].id]
        acquireOverride = { [unowned self] _ in
            let receipt = try #require(try await fixture.store.acquireReceiverDeliveryLease(for: fixture.selection(original)))
            let url = try await fixture.store.receiverDeliveryURL(for: receipt)
            let loader = ManagedLocalMediaLoader(readCompletionHook: ioHook)
            let a = PlaybackSourceAcquisition(source: .local(url)) { [self] in
                await MainActor.run {
                    #expect(loader.isFileClosed && !loader.hasActiveByteOperations && loader.pendingReadCount == 0)
                    releasedIDs.append(receipt.id)
                }
                #expect(await fixture.store.leases[original.artifactID] != nil)
                let released = try await fixture.store.releaseReceiverDeliveryLease(receipt)
                #expect(released)
            }
            acquisitions.append(a); loaders[a.id] = loader
            return .init(acquisition: a, content: receipt.expectedContent)
        }
    }
    #endif
}

private func deliveryRoot() -> URL {
    let parent = ProcessInfo.processInfo.environment["REVAMPED_ADMISSION4_FIXTURE_ROOT"].map { URL(filePath: $0, directoryHint: .isDirectory) }
        ?? FileManager.default.temporaryDirectory
    return parent.appendingPathComponent("RevAMPed-Admission4-\(UUID())", isDirectory: true)
}

/// Only an actual off-Main serial copied-IO callback is held, always with a finite deadline.
private final class DeliveryIOGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var armed = false, entered = false, released = false
    func arm() { condition.withLock { armed = true; entered = false; released = false } }
    func hold(_ bytes: Data) throws {
        guard !bytes.isEmpty else { return }
        condition.lock(); defer { condition.unlock() }
        guard armed else { return }; armed = false; entered = true
        let deadline = Date(timeIntervalSinceNow: 5)
        while !released { guard condition.wait(until: deadline) else { throw DeliveryFixtureError.timedOut } }
    }
    func open() { condition.withLock { released = true; condition.broadcast() } }
    @MainActor func waitUntilEntered() async throws { try await waitDelivery { self.condition.withLock { self.entered } } }
}
@MainActor private final class DeliveryAsyncGate {
    private var continuation: CheckedContinuation<Void, Never>?
    var held: Bool { continuation != nil }
    func hold() async { await withCheckedContinuation { continuation = $0 } }
    func open() { let old = continuation; continuation = nil; old?.resume() }
    func waitUntilHeld() async throws { try await waitDelivery { self.held } }
}
@MainActor private func waitDelivery(_ ready: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !ready() { guard ContinuousClock.now < deadline else { throw DeliveryFixtureError.timedOut }; try await Task.sleep(for: .milliseconds(5)) }
}
@MainActor private final class DeliveryFailedBorrower: PlaybackSourceByteBorrower {
    func retire() {}
    func retireAndDrain() async throws { throw DeliveryFixtureError.drainFailure }
}

#if canImport(LibraryStore)
private final class DeliveryStoreWriter: Sendable {
    private let rejected = OSAllocatedUnfairLock(initialState: false)
    func reject(_ value: Bool) { rejected.withLock { $0 = value } }
    func write(_ data: Data, to url: URL) throws {
        guard !rejected.withLock({ $0 }) else { throw DeliveryFixtureError.writerFailure }
        try data.write(to: url, options: .atomic)
    }
}
private struct DeliveryStoreFixture: Sendable {
    let root: URL, store: LibraryStore, writer: DeliveryStoreWriter
    let bytes = Data((0..<8_193).map { UInt8($0 % 251) })
    var content: VerifiedOriginalContentID {
        get throws { try .init(sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), bytes: Int64(bytes.count)) }
    }
    init() throws {
        root = deliveryRoot(); writer = DeliveryStoreWriter()
        store = try LibraryStore(root: root.appendingPathComponent("Store"), manifestWriter: writer.write)
    }
    func seed(_ key: String) async throws -> OfflineTrack {
        let source = root.appendingPathComponent("\(key).fixture")
        try bytes.write(to: source)
        let part = MediaPart(id: key, path: "/fixture/\(key).fixture", size: Int64(bytes.count))
        let track = Track(id: .init(account: "fixture-person", server: "fixture-server", library: "fixture-library", key: key),
            title: key, artist: "Fictional", album: "Fixture", duration: 120, parts: [part])
        return try await store.importOriginalFile(source, track: track, part: part, retentionID: key,
            metadataInspector: { _ in .init(codec: "labelled-fictional", container: "fixture") })
    }
    func selection(_ original: OfflineTrack) throws -> ReceiverOriginalSelection {
        .plex(recording: original.track.id, part: try #require(original.track.parts.first), expectedContent: try content)
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
}
#endif
