#if os(macOS) || os(Linux)
import Foundation
import Testing
@testable import PlaybackKit

/// Executes the production coordinator with no player, HAL, native picker or settings singleton.
@Suite(.serialized)
@MainActor
struct OutputRoutingSelectionAdmissionTests {
    @Test func deniedEntryHasNoEffectsOrInventoryRead() async {
        let rig = SelectionRig()
        rig.gate.isIdle = false
        let result = await rig.select(.device(rig.secondUID))
        expectRejected(result, .admissionDenied)
        #expect(await rig.provider.requestCount == 0)
        rig.expectUntouched()
    }

    @Test func pickerOpenedDuringSuccessfulReadRejectsWithoutEffects() async {
        let rig = SelectionRig()
        let task = rig.start(.device(rig.secondUID))
        await rig.provider.waitForRequests(1)
        rig.gate.isIdle = false
        await rig.provider.succeed(0, with: rig.snapshot)
        expectRejected(await task.value, .admissionDenied)
        rig.expectUntouched()
    }

    @Test func pickerOpenedDuringFailedReadDoesNotSafetyPause() async {
        let rig = SelectionRig()
        let task = rig.start(.device(rig.secondUID))
        await rig.provider.waitForRequests(1)
        rig.gate.isIdle = false
        await rig.provider.fail(0)
        expectRejected(await task.value, .admissionDenied)
        rig.expectUntouched()
    }

    @Test(arguments: PickerReadScenario.allCases)
    fileprivate func genuinePickerLedgerBeginningDuringReadRejectsSuccessAndError(scenario: PickerReadScenario) async throws {
        let fails = scenario.fails, retired = scenario.retired
        let rig = SelectionRig()
        let picker = try SelectionPickerFixture(context: rig.context)
        let task = Task {
            await rig.coordinator.select(.device(rig.secondUID), in: rig.context,
                admission: { picker.state.permitsExplicitOutputChange },
                persist: { rig.persistence.save($0) })
        }
        await rig.provider.waitForRequests(1)
        let presentation = picker.begin()
        #expect(presentation.admission == .admitted && picker.state.presentationState == .presenting)
        if retired { picker.state.retireSource() }
        #expect(picker.state.presentationState == (retired ? .retiredAwaitingEnd : .presenting))
        if fails { await rig.provider.fail(0) }
        else { await rig.provider.succeed(0, with: rig.snapshot) }
        expectRejected(await task.value, .admissionDenied)
        rig.expectUntouched()
        #expect(picker.end(presentation) == !retired)
        #expect(picker.state.presentationState == .idle)
        #expect(picker.carrier.assignments == (retired ? [true, false] : [true]))
    }

    @Test func pickerLifetimeABARejectsEvenWhenIdleAgain() async {
        let rig = SelectionRig()
        let task = rig.start(.device(rig.secondUID))
        await rig.provider.waitForRequests(1)
        rig.gate.replaceLifetime()
        #expect(rig.gate.isIdle)
        await rig.provider.succeed(0, with: rig.snapshot)
        expectRejected(await task.value, .admissionDenied)
        rig.expectUntouched()
    }

    @Test func rejectedReadRetainsPreviouslyConfiguredPreferenceAndFacts() async throws {
        let rig = SelectionRig()
        let first = rig.start(.device(rig.firstUID))
        await rig.provider.waitForRequests(1)
        let acceptedInventory = rig.snapshot
        await rig.provider.succeed(0, with: acceptedInventory)
        _ = try committed(await first.value)
        let rejected = rig.start(.device(rig.secondUID))
        await rig.provider.waitForRequests(2)
        rig.gate.isIdle = false
        await rig.provider.fail(1)
        expectRejected(await rejected.value, .admissionDenied)
        #expect(rig.coordinator.desired == .device(rig.firstUID))
        #expect(statusKind(rig.coordinator.status) == .accepted(1))
        #expect(rig.coordinator.inventory?.revision == acceptedInventory.revision)
        #expect(rig.persistence.values == [.device(rig.firstUID)])
        #expect(rig.transport.commands.count == 1 && rig.transport.pauses.isEmpty)
        rig.expectMusicPreserved()
    }

    @Test func cancellationBeforeEntryDoesNotReadOrCommit() async {
        let rig = SelectionRig()
        let task = rig.start(.device(rig.secondUID))
        task.cancel() // The MainActor task cannot enter before this synchronous cancellation.
        expectRejected(await task.value, .cancelled)
        #expect(await rig.provider.requestCount == 0)
        rig.expectUntouched()
    }

    @Test func cancellationDuringReadRejectsBothSuccessAndError() async {
        for fails in [false, true] {
            let rig = SelectionRig()
            let task = rig.start(.device(rig.secondUID))
            await rig.provider.waitForRequests(1)
            task.cancel()
            if fails { await rig.provider.fail(0) }
            else { await rig.provider.succeed(0, with: rig.snapshot) }
            expectRejected(await task.value, .cancelled)
            rig.expectUntouched()
        }
    }

    @Test func newerAcceptedChoiceWinsOutOfOrderReads() async throws {
        let rig = SelectionRig()
        let old = rig.start(.device(rig.firstUID))
        await rig.provider.waitForRequests(1)
        let new = rig.start(.device(rig.secondUID))
        await rig.provider.waitForRequests(2)
        await rig.provider.succeed(1, with: rig.snapshot)
        let receipt = try committed(await new.value)
        #expect(receipt.isCurrent)
        await rig.provider.succeed(0, with: rig.snapshot)
        expectRejected(await old.value, .superseded)
        #expect(rig.coordinator.desired == .device(rig.secondUID))
        #expect(rig.persistence.values == [.device(rig.secondUID)])
        #expect(rig.transport.commands.count == 1)
        #expect(rig.transport.commands.first?.preference == .device(rig.secondUID))
        rig.expectMusicPreserved()
    }

    @Test func sameValueNewChoiceStillSupersedesOldRead() async throws {
        let rig = SelectionRig()
        let old = rig.start(.device(rig.secondUID))
        await rig.provider.waitForRequests(1)
        let new = rig.start(.device(rig.secondUID))
        await rig.provider.waitForRequests(2)
        await rig.provider.succeed(1, with: rig.snapshot)
        _ = try committed(await new.value)
        await rig.provider.fail(0)
        expectRejected(await old.value, .superseded)
        #expect(rig.persistence.values == [.device(rig.secondUID)])
        #expect(rig.transport.commands.count == 1)
        #expect(rig.transport.pauses.isEmpty)
        rig.expectMusicPreserved()
    }

    @Test func acceptedChoiceABAIsNotOverwrittenByOriginalARead() async throws {
        let rig = SelectionRig()
        let oldA = rig.start(.device(rig.firstUID))
        await rig.provider.waitForRequests(1)
        for (index, uid) in [(1, rig.secondUID), (2, rig.firstUID)] {
            let current = rig.start(.device(uid))
            await rig.provider.waitForRequests(index + 1)
            await rig.provider.succeed(index, with: rig.snapshot)
            _ = try committed(await current.value)
        }
        let currentRevision = rig.coordinator.inventory?.revision
        await rig.provider.fail(0)
        expectRejected(await oldA.value, .superseded)
        #expect(rig.coordinator.desired == .device(rig.firstUID))
        #expect(rig.coordinator.inventory?.revision == currentRevision)
        #expect(rig.persistence.values == [.device(rig.secondUID), .device(rig.firstUID)])
        #expect(rig.transport.commands.count == 2 && rig.transport.pauses.isEmpty)
        rig.expectMusicPreserved()
    }

    @Test func sourceContextReplacementAndABARetireOutstandingReads() async {
        for returnsToOriginal in [false, true] {
            let rig = SelectionRig()
            let task = rig.start(.device(rig.secondUID))
            await rig.provider.waitForRequests(1)
            let replacement = OutputRoutingContext(epoch: UUID())
            rig.coordinator.replaceContext(replacement, desired: .device(rig.firstUID))
            if returnsToOriginal {
                rig.coordinator.replaceContext(rig.context, desired: .device(rig.firstUID))
            }
            await rig.provider.succeed(0, with: rig.snapshot)
            expectRejected(await task.value, returnsToOriginal ? .superseded : .contextChanged)
            #expect(rig.coordinator.desired == .device(rig.firstUID))
            #expect(statusKind(rig.coordinator.status) == .idle)
            #expect(rig.persistence.values.isEmpty)
            #expect(rig.transport.commands.isEmpty)
            #expect(rig.transport.pauses.isEmpty)
            rig.expectMusicPreserved()
        }
    }

    @Test func observerInventorySupersedesSelectionWithoutStalePublication() async {
        let rig = SelectionRig()
        let task = rig.start(.device(rig.secondUID))
        await rig.provider.waitForRequests(1)
        let observed = rig.snapshot
        rig.coordinator.inventoryChanged(observed, in: rig.context)
        #expect(rig.transport.commands.count == 1)
        #expect(rig.transport.commands.first?.reason == .inventoryChange)
        await rig.provider.succeed(0, with: rig.snapshot)
        expectRejected(await task.value, .superseded)
        #expect(rig.coordinator.inventory?.revision == observed.revision)
        #expect(rig.coordinator.desired == .systemDefault)
        #expect(rig.persistence.values.isEmpty)
        #expect(rig.transport.commands.count == 1)
        #expect(rig.transport.pauses.isEmpty)
        rig.expectMusicPreserved()
    }

    @Test func currentSelectionCommitsOnceAndPreservesPlayingOrPausedIntent() async throws {
        for playing in [false, true] {
            let rig = SelectionRig(playing: playing)
            let task = rig.start(.device(rig.secondUID))
            await rig.provider.waitForRequests(1)
            rig.expectUntouched(playing: playing)
            await rig.provider.succeed(0, with: rig.snapshot)
            let receipt = try committed(await task.value)
            #expect(receipt.isCurrent && !receipt.usedCachedConfiguration)
            #expect(receipt.context == rig.context && receipt.preference == .device(rig.secondUID))
            #expect(statusKind(receipt.status) == .accepted(2))
            #expect(isConfigured(receipt.configurationResult, as: .device(rig.secondUID)))
            #expect(rig.persistence.values == [.device(rig.secondUID)])
            #expect(rig.transport.commands.first?.id == receipt.id)
            #expect(rig.transport.commands.first?.reason == .userSelection)
            #expect(rig.transport.pauses.isEmpty)
            rig.expectMusicPreserved(playing: playing)
        }
    }

    @Test func admittedMissingOrAmbiguousDeviceCommitsHonestUnavailableIntent() async throws {
        for ambiguous in [false, true] {
            let rig = SelectionRig()
            let task = rig.start(.device(rig.secondUID))
            await rig.provider.waitForRequests(1)
            let rows = ambiguous ? [rig.secondDevice, rig.secondDevice] : [rig.firstDevice]
            let snapshot = OutputInventorySnapshot(revision: UUID(), isComplete: true,
                                                   devices: rows, systemDefaultUID: rig.firstUID)
            await rig.provider.succeed(0, with: snapshot)
            let receipt = try committed(await task.value)
            let issue: OutputRouteIssue = ambiguous ? .ambiguousDeviceUID : .deviceMissing
            #expect(receipt.isCurrent)
            #expect(statusKind(receipt.status) == .unavailable(issue))
            #expect(rig.coordinator.desired == .device(rig.secondUID))
            #expect(rig.persistence.values == [.device(rig.secondUID)])
            #expect(rig.transport.commands.isEmpty)
            #expect(rig.transport.pauses.map(\.issue) == [issue])
            rig.expectMusicPreserved(playing: false)
        }
    }

    @Test func admittedInventoryFailureCommitsButNeverFallsBack() async throws {
        let rig = SelectionRig()
        let task = rig.start(.device(rig.secondUID))
        await rig.provider.waitForRequests(1)
        await rig.provider.fail(0)
        let receipt = try committed(await task.value)
        #expect(receipt.isCurrent)
        #expect(statusKind(receipt.status) == .unavailable(.inventoryUnavailable))
        #expect(rig.coordinator.desired == .device(rig.secondUID))
        #expect(rig.persistence.values == [.device(rig.secondUID)])
        #expect(rig.transport.commands.isEmpty)
        #expect(rig.transport.pauses.map(\.issue) == [.inventoryUnavailable])
        rig.expectMusicPreserved(playing: false)
    }

    @Test func nativeFailureAndMismatchedReadbacksStayHonestAndPaused() async throws {
        let cases: [(OutputRouteApplyResult, OutputRouteIssue)] = [
            (.failed, .commandRejected),
            (.configured(readback: .systemDefault), .configurationReadbackMismatch)
        ]
        for (result, issue) in cases {
            let rig = SelectionRig()
            rig.transport.result = result
            let task = rig.start(.device(rig.secondUID))
            await rig.provider.waitForRequests(1)
            await rig.provider.succeed(0, with: rig.snapshot)
            let receipt = try committed(await task.value)
            #expect(receipt.isCurrent)
            #expect(statusKind(receipt.status) == .failed(issue))
            #expect(rig.persistence.values == [.device(rig.secondUID)])
            #expect(rig.transport.commands.count == 1)
            #expect(rig.transport.pauses.map(\.issue) == [issue])
            rig.expectMusicPreserved(playing: false)
        }
        let rig = SelectionRig()
        rig.transport.result = .deviceConfirmed(readback: .device(rig.secondUID), observedUID: rig.firstUID)
        let task = rig.start(.device(rig.secondUID))
        await rig.provider.waitForRequests(1)
        await rig.provider.succeed(0, with: rig.snapshot)
        let receipt = try committed(await task.value)
        #expect(statusKind(receipt.status) == .failed(.actualDeviceMismatch))
        #expect(rig.transport.pauses.map(\.issue) == [.actualDeviceMismatch])
        rig.expectMusicPreserved(playing: false)
    }

    @Test func cachedConfigurationIsNotANewNativeSetterOrObservation() async throws {
        let rig = SelectionRig()
        for index in 0..<2 {
            let task = rig.start(.device(rig.secondUID))
            await rig.provider.waitForRequests(index + 1)
            await rig.provider.succeed(index, with: rig.snapshot)
            let receipt = try committed(await task.value)
            #expect(receipt.isCurrent)
            #expect(receipt.usedCachedConfiguration == (index == 1))
            #expect(statusKind(receipt.status) == .accepted(2))
            if index == 1 { #expect(receipt.configurationResult == nil) }
        }
        #expect(rig.persistence.values == [.device(rig.secondUID), .device(rig.secondUID)])
        #expect(rig.transport.commands.count == 1)
        rig.expectMusicPreserved()
    }

    @Test func matchingObservedDeviceReadbackIsDistinctFromAssignmentAndCache() async throws {
        let rig = SelectionRig()
        rig.transport.result = .deviceConfirmed(readback: .device(rig.secondUID), observedUID: rig.secondUID)
        for index in 0..<2 {
            let task = rig.start(.device(rig.secondUID))
            await rig.provider.waitForRequests(index + 1)
            await rig.provider.succeed(index, with: rig.snapshot)
            let receipt = try committed(await task.value)
            #expect(statusKind(receipt.status) == .confirmed(2))
            #expect(receipt.usedCachedConfiguration == (index == 1))
            if index == 0 {
                guard case .deviceConfirmed(let readback, let uid)? = receipt.configurationResult else {
                    Issue.record("Distinct observed-device return lost"); return
                }
                #expect(readback == .device(rig.secondUID) && uid == rig.secondUID)
            } else { #expect(receipt.configurationResult == nil) }
        }
        #expect(rig.transport.commands.count == 1 && rig.transport.pauses.isEmpty)
        rig.expectMusicPreserved()
    }

    @Test func persistenceReentryRetiresCommittedIntentBeforeOldConfiguration() async throws {
        let rig = SelectionRig()
        let replacement = OutputRoutingContext(epoch: UUID())
        rig.persistence.onPersist = {
            rig.coordinator.replaceContext(replacement, desired: .device(rig.firstUID))
        }
        let task = rig.start(.device(rig.secondUID))
        await rig.provider.waitForRequests(1)
        await rig.provider.succeed(0, with: rig.snapshot)
        let receipt = try committed(await task.value)
        #expect(receipt.interruption == .contextChanged && !receipt.isCurrent)
        #expect(receipt.status == nil && receipt.configurationResult == nil)
        #expect(rig.persistence.values == [.device(rig.secondUID)])
        #expect(rig.coordinator.context == replacement)
        #expect(rig.coordinator.desired == .device(rig.firstUID))
        #expect(statusKind(rig.coordinator.status) == .idle)
        #expect(rig.transport.commands.isEmpty && rig.transport.pauses.isEmpty)
        rig.expectMusicPreserved()
    }

    @Test func persistenceCallbackOpeningGenuinePickerRetiresFurtherEffects() async throws {
        let rig = SelectionRig()
        let picker = try SelectionPickerFixture(context: rig.context)
        var presentation: SystemAirPlayPickerPresentationReceipt?
        rig.persistence.onPersist = { presentation = picker.begin() }
        let task = Task {
            await rig.coordinator.select(.device(rig.secondUID), in: rig.context,
                admission: { picker.state.permitsExplicitOutputChange },
                persist: { rig.persistence.save($0) })
        }
        await rig.provider.waitForRequests(1)
        await rig.provider.succeed(0, with: rig.snapshot)
        let receipt = try committed(await task.value)
        #expect(receipt.interruption == .admissionDenied && receipt.status == nil)
        #expect(rig.coordinator.context == rig.context && rig.coordinator.desired == .device(rig.secondUID))
        #expect(rig.persistence.values == [.device(rig.secondUID)])
        #expect(rig.transport.commands.isEmpty && rig.transport.pauses.isEmpty)
        #expect(picker.state.presentationState == .presenting)
        #expect(picker.end(try #require(presentation)))
        rig.expectMusicPreserved()
    }

    @Test func configurationReentryKeepsReturnButDoesNotPublishOrSafetyPause() async throws {
        let rig = SelectionRig()
        rig.transport.result = .failed
        rig.transport.onConfigure = { rig.gate.isIdle = false }
        let task = rig.start(.device(rig.secondUID))
        await rig.provider.waitForRequests(1)
        await rig.provider.succeed(0, with: rig.snapshot)
        let receipt = try committed(await task.value)
        #expect(receipt.interruption == .admissionDenied && !receipt.isCurrent)
        #expect(receipt.status == nil)
        if case .failed? = receipt.configurationResult {} else { Issue.record("Transport return lost") }
        #expect(rig.coordinator.desired == .device(rig.secondUID))
        #expect(rig.persistence.values == [.device(rig.secondUID)])
        #expect(rig.transport.commands.count == 1 && rig.transport.pauses.isEmpty)
        rig.expectMusicPreserved()
    }

    @Test func configurationReentryDoesNotPublishIntoReplacementSource() async throws {
        let rig = SelectionRig()
        let replacement = OutputRoutingContext(epoch: UUID())
        rig.transport.onConfigure = { rig.coordinator.replaceContext(replacement) }
        let task = rig.start(.device(rig.secondUID))
        await rig.provider.waitForRequests(1)
        await rig.provider.succeed(0, with: rig.snapshot)
        let receipt = try committed(await task.value)
        #expect(receipt.interruption == .contextChanged && receipt.status == nil)
        #expect(isConfigured(receipt.configurationResult, as: .device(rig.secondUID)))
        #expect(rig.coordinator.context == replacement && rig.coordinator.desired == .systemDefault)
        #expect(statusKind(rig.coordinator.status) == .idle && rig.coordinator.inventory == nil)
        #expect(rig.transport.commands.count == 1 && rig.transport.pauses.isEmpty)
        rig.expectMusicPreserved()
    }

    @Test func safetyPauseReentryDoesNotOverwriteReplacementContext() async throws {
        let rig = SelectionRig()
        let replacement = OutputRoutingContext(epoch: UUID())
        rig.transport.onPause = { rig.coordinator.replaceContext(replacement) }
        let task = rig.start(.device(rig.secondUID))
        await rig.provider.waitForRequests(1)
        await rig.provider.fail(0)
        let receipt = try committed(await task.value)
        #expect(receipt.interruption == .contextChanged && receipt.status == nil)
        #expect(rig.coordinator.context == replacement && rig.coordinator.desired == .systemDefault)
        #expect(statusKind(rig.coordinator.status) == .idle)
        #expect(rig.persistence.values == [.device(rig.secondUID)])
        #expect(rig.transport.pauses.count == 1)
        rig.expectMusicPreserved(playing: false)
    }

    @Test func admissionCallbackReentryCannotOverwriteNewContext() async {
        for onFinalAdmission in [false, true] {
            let rig = SelectionRig()
            let replacement = OutputRoutingContext(epoch: UUID())
            var checks = 0
            rig.gate.onCheck = {
                checks += 1
                if checks == (onFinalAdmission ? 2 : 1) {
                    rig.coordinator.replaceContext(replacement, desired: .device(rig.firstUID))
                }
            }
            let task = rig.start(.device(rig.secondUID))
            if onFinalAdmission {
                await rig.provider.waitForRequests(1)
                await rig.provider.succeed(0, with: rig.snapshot)
            }
            expectRejected(await task.value, .contextChanged)
            #expect(rig.coordinator.desired == .device(rig.firstUID))
            #expect(rig.persistence.values.isEmpty)
            #expect(rig.transport.commands.isEmpty && rig.transport.pauses.isEmpty)
            rig.expectMusicPreserved()
        }
    }

    @Test func cancellationAfterIntentCommitDoesNotRollbackOrConfigure() async throws {
        let rig = SelectionRig()
        var task: Task<OutputRouteSelectionResult, Never>?
        rig.persistence.onPersist = { task?.cancel() }
        task = rig.start(.device(rig.secondUID))
        await rig.provider.waitForRequests(1)
        await rig.provider.succeed(0, with: rig.snapshot)
        let receipt = try committed(await #require(task).value)
        #expect(receipt.interruption == .cancelled)
        #expect(rig.coordinator.desired == .device(rig.secondUID))
        #expect(rig.persistence.values == [.device(rig.secondUID)])
        #expect(rig.transport.commands.isEmpty && rig.transport.pauses.isEmpty)
        rig.expectMusicPreserved()
    }

    @Test func canonicalTrackChangeDoesNotRetireSameSourceOutputIntent() async throws {
        let rig = SelectionRig()
        let task = rig.start(.device(rig.secondUID))
        await rig.provider.waitForRequests(1)
        let successor = UUID()
        rig.transport.queue = [successor]
        rig.transport.position = 0
        await rig.provider.succeed(0, with: rig.snapshot)
        let receipt = try committed(await task.value)
        #expect(receipt.isCurrent)
        #expect(rig.transport.queue == [successor] && rig.transport.position == 0)
        #expect(rig.transport.isPlaying)
        #expect(rig.transport.commands.count == 1)
    }

    @Test func legacySelectionStillPublishesBeforeAwait() async {
        let rig = SelectionRig()
        let task = Task { await rig.coordinator.select(.device(rig.secondUID), in: rig.context) }
        await rig.provider.waitForRequests(1)
        #expect(rig.coordinator.desired == .device(rig.secondUID))
        #expect(statusKind(rig.coordinator.status) == .resolving)
        #expect(rig.persistence.values.isEmpty)
        await rig.provider.succeed(0, with: rig.snapshot)
        await task.value
        #expect(statusKind(rig.coordinator.status) == .accepted(2))
        #expect(rig.transport.commands.count == 1)
        rig.expectMusicPreserved()
    }
}

private enum InventoryFixtureError: Error { case unavailable, rejected }

private enum PickerReadScenario: CaseIterable {
    case successfulPresenting, failedPresenting, successfulRetired, failedRetired
    var fails: Bool { self == .failedPresenting || self == .failedRetired }
    var retired: Bool { self == .successfulRetired || self == .failedRetired }
}

@MainActor private final class SelectionPickerCarrier {
    var assignments: [Bool] = []
}

/// The frozen production receipt ledger owns admission; the injected carrier is not AVKit.
@MainActor private final class SelectionPickerFixture {
    let carrier = SelectionPickerCarrier()
    let state: SystemAirPlayPickerLedger
    let attachment: SystemAirPlayPickerReceipt
    init(context: OutputRoutingContext) throws {
        state = SystemAirPlayPickerLedger { object, attached in
            guard let carrier = object as? SelectionPickerCarrier else { return }
            carrier.assignments.append(attached)
        }
        state.updateLifetime(context: context, routeGeneration: UUID(), available: true, preference: .systemDefault)
        let result = state.attach(carrier, expectedContext: context, mountID: UUID(),
                                  sourceGeneration: UUID(), occurrenceID: nil, recordingID: nil)
        guard case .attached(let receipt) = result else { throw InventoryFixtureError.rejected }
        attachment = receipt
    }
    func begin() -> SystemAirPlayPickerPresentationReceipt { state.begin(carrier, receipt: attachment) }
    func end(_ presentation: SystemAirPlayPickerPresentationReceipt) -> Bool {
        state.end(carrier, receipt: attachment, presentation: presentation)
    }
}

private actor HeldSelectionInventory: OutputInventoryProvider {
    private(set) var requestCount = 0
    private var pending: [Int: CheckedContinuation<OutputInventorySnapshot, any Error>] = [:]
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func snapshot() async throws -> OutputInventorySnapshot {
        let index = requestCount
        requestCount += 1
        return try await withCheckedThrowingContinuation { continuation in
            pending[index] = continuation
            let ready = waiters.filter { $0.0 <= requestCount }
            waiters.removeAll { $0.0 <= requestCount }
            for (_, waiter) in ready { waiter.resume() }
        }
    }

    func waitForRequests(_ count: Int) async {
        if requestCount >= count { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }

    func succeed(_ index: Int, with snapshot: OutputInventorySnapshot) {
        guard let continuation = pending.removeValue(forKey: index) else {
            Issue.record("No held inventory read to complete"); return
        }
        continuation.resume(returning: snapshot)
    }

    func fail(_ index: Int) {
        guard let continuation = pending.removeValue(forKey: index) else {
            Issue.record("No held inventory read to fail"); return
        }
        continuation.resume(throwing: InventoryFixtureError.unavailable)
    }
}

@MainActor private final class SelectionGate {
    var isIdle = true
    var lifetime = UUID()
    var onCheck: (() -> Void)?
    func admits(_ expectedLifetime: UUID) -> Bool {
        onCheck?()
        return isIdle && lifetime == expectedLifetime
    }
    func replaceLifetime() { lifetime = UUID() }
}

@MainActor private final class SelectionPersistence {
    var values: [OutputDevicePreference] = []
    var onPersist: (() -> Void)?
    func save(_ preference: OutputDevicePreference) { values.append(preference); onPersist?() }
}

@MainActor private final class InertSelectionTransport: OutputRouteTransport {
    var commands: [OutputRouteCommand] = []
    var pauses: [(issue: OutputRouteIssue, context: OutputRoutingContext)] = []
    var result: OutputRouteApplyResult?
    var onConfigure: (() -> Void)?
    var onPause: (() -> Void)?
    var isPlaying: Bool
    var queue: [UUID]
    var position = 17.0
    init(playing: Bool, queue: [UUID]) { isPlaying = playing; self.queue = queue }
    func configureOutput(_ command: OutputRouteCommand) -> OutputRouteApplyResult {
        commands.append(command)
        onConfigure?()
        return result ?? .configured(readback: command.preference)
    }
    func pauseForOutputSafety(issue: OutputRouteIssue, context: OutputRoutingContext) {
        pauses.append((issue, context)); isPlaying = false; onPause?()
    }
}

@MainActor private final class SelectionRig {
    let context = OutputRoutingContext(epoch: UUID())
    let firstUID = OutputDeviceUID("selection-fixture-first")!
    let secondUID = OutputDeviceUID("selection-fixture-second")!
    let originalQueue = [UUID(), UUID(), UUID()]
    let provider = HeldSelectionInventory()
    let gate = SelectionGate()
    let persistence = SelectionPersistence()
    let transport: InertSelectionTransport
    let coordinator: OutputRoutingCoordinator
    var firstDevice: OutputDeviceDescriptor { device(id: 1, uid: firstUID) }
    var secondDevice: OutputDeviceDescriptor { device(id: 2, uid: secondUID) }
    var snapshot: OutputInventorySnapshot {
        .init(revision: UUID(), isComplete: true, devices: [firstDevice, secondDevice], systemDefaultUID: firstUID)
    }
    init(playing: Bool = true) {
        transport = InertSelectionTransport(playing: playing, queue: originalQueue)
        coordinator = OutputRoutingCoordinator(context: context, provider: provider, transport: transport)
    }
    func start(_ preference: OutputDevicePreference) -> Task<OutputRouteSelectionResult, Never> {
        let lifetime = gate.lifetime
        return Task { await select(preference, lifetime: lifetime) }
    }
    func select(_ preference: OutputDevicePreference, lifetime: UUID? = nil) async -> OutputRouteSelectionResult {
        let expectedLifetime = lifetime ?? gate.lifetime
        return await coordinator.select(preference, in: context,
                                        admission: { self.gate.admits(expectedLifetime) },
                                        persist: { self.persistence.save($0) })
    }
    func expectUntouched(playing: Bool = true) {
        #expect(coordinator.desired == .systemDefault)
        #expect(statusKind(coordinator.status) == .idle)
        #expect(coordinator.inventory == nil)
        #expect(persistence.values.isEmpty)
        #expect(transport.commands.isEmpty && transport.pauses.isEmpty)
        expectMusicPreserved(playing: playing)
    }
    func expectMusicPreserved(playing: Bool = true) {
        #expect(transport.queue == originalQueue)
        #expect(transport.position == 17)
        #expect(transport.isPlaying == playing)
    }
    private func device(id: UInt32, uid: OutputDeviceUID) -> OutputDeviceDescriptor {
        .init(id: id, uid: uid, displayName: "Fixture", transport: .builtIn,
              isAlive: true, outputChannels: 2, isHidden: false)
    }
}

private enum SelectionStatusKind: Equatable {
    case idle, resolving, unavailable(OutputRouteIssue), accepted(UInt32), confirmed(UInt32), failed(OutputRouteIssue)
}
private func statusKind(_ status: OutputRoutingStatus?) -> SelectionStatusKind? {
    switch status {
    case .idle: .idle
    case .resolving: .resolving
    case .unavailable(let issue): .unavailable(issue)
    case .configurationAccepted(let device): .accepted(device.id)
    case .deviceConfirmed(let device): .confirmed(device.id)
    case .failed(let issue): .failed(issue)
    case nil: nil
    }
}
private func isConfigured(_ result: OutputRouteApplyResult?, as preference: OutputDevicePreference) -> Bool {
    if case .configured(let readback)? = result { return readback == preference }
    return false
}
private func expectRejected(_ result: OutputRouteSelectionResult, _ reason: OutputRouteSelectionRejection) {
    if case .rejected(let actual) = result { #expect(actual == reason) }
    else { Issue.record("Expected zero-effect rejection") }
}
private func committed(_ result: OutputRouteSelectionResult) throws -> OutputRouteSelectionReceipt {
    if case .committed(let receipt) = result { return receipt }
    Issue.record("Expected accepted intent receipt")
    throw InventoryFixtureError.rejected
}
#endif
