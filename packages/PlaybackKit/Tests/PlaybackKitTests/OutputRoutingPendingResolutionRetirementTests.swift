#if os(macOS) || os(Linux)
import Foundation
import Testing
@testable import PlaybackKit

private enum PendingRetirementFailure: Error { case timedOut, providerFailed, closed, refused }

private actor PendingRetirementInventory: OutputInventoryProvider {
    private var reads: [Int: CheckedContinuation<OutputInventorySnapshot, any Error>] = [:]
    private var closed = false
    private(set) var requestCount = 0

    func snapshot() async throws -> OutputInventorySnapshot {
        guard !closed else { throw PendingRetirementFailure.closed }
        let index = requestCount
        requestCount += 1
        return try await withCheckedThrowingContinuation { reads[index] = $0 }
    }

    func waitForRequests(_ count: Int) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while requestCount < count {
            guard ContinuousClock.now < deadline else { throw PendingRetirementFailure.timedOut }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func complete(_ index: Int, with snapshot: OutputInventorySnapshot, fails: Bool = false) -> Bool {
        guard let read = reads.removeValue(forKey: index) else { return false }
        if fails { read.resume(throwing: PendingRetirementFailure.providerFailed) }
        else { read.resume(returning: snapshot) }
        return true
    }

    func close() {
        closed = true
        let pending = Array(reads.values)
        reads.removeAll()
        for read in pending { read.resume(throwing: PendingRetirementFailure.closed) }
    }
}

private actor PendingRetirementCompletion<Value: Sendable> {
    private var result: Result<Value, any Error>?
    func publish(_ result: Result<Value, any Error>) { self.result = result }
    func current() -> Result<Value, any Error>? { result }
}

@MainActor
private struct PendingRetirementTask<Value: Sendable> {
    let task: Task<Value, any Error>
    private let completion: PendingRetirementCompletion<Value>

    init(operation: @escaping @MainActor @Sendable () async throws -> Value) {
        let completion = PendingRetirementCompletion<Value>()
        self.completion = completion
        task = Task {
            do {
                let value = try await operation()
                await completion.publish(.success(value))
                return value
            } catch {
                await completion.publish(.failure(error))
                throw error
            }
        }
    }

    func terminalResult() async throws -> Result<Value, any Error> {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while true {
            if let result = await completion.current() { return result }
            guard ContinuousClock.now < deadline else { throw PendingRetirementFailure.timedOut }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
    func finished() async throws -> Value { try await terminalResult().get() }
}

@MainActor
private final class PendingRetirementPicker {
    var writes: [Bool] = []
}

@MainActor
private final class PendingRetirementTransport: OutputRouteTransport {
    let ledger: SystemAirPlayPickerLedger
    var confirmsDevice = false
    var commands: [OutputRouteCommand] = []
    var nativeWrites = 0
    var pauses: [(OutputRouteIssue, OutputRoutingContext)] = []
    var onConfigure: (@MainActor (OutputRouteCommand) -> Void)?

    init(ledger: SystemAirPlayPickerLedger) { self.ledger = ledger }

    func configureOutput(_ command: OutputRouteCommand) -> OutputRouteApplyResult {
        commands.append(command)
        // Executes the production ledger's actual gate with an inert assignment boundary only.
        return ledger.configureIfIdle(reason: command.reason) {
            nativeWrites += 1
            onConfigure?(command)
            return confirmsDevice ? .deviceConfirmed(readback: command.preference, observedUID: command.expectedDeviceUID)
                : .configured(readback: command.preference)
        }
    }

    func pauseForOutputSafety(issue: OutputRouteIssue, context: OutputRoutingContext) {
        pauses.append((issue, context))
    }
}

private enum PendingRetirementStatus: Equatable {
    case idle, resolving, unavailable(OutputRouteIssue), failed(OutputRouteIssue)
    case accepted(OutputDeviceDescriptor), confirmed(OutputDeviceDescriptor)
    init(_ value: OutputRoutingStatus) {
        switch value {
        case .idle: self = .idle
        case .resolving: self = .resolving
        case .unavailable(let issue): self = .unavailable(issue)
        case .failed(let issue): self = .failed(issue)
        case .configurationAccepted(let device): self = .accepted(device)
        case .deviceConfirmed(let device): self = .confirmed(device)
        }
    }
}

private enum PendingRetirementOutcome: Sendable {
    case selection(OutputRouteSelectionResult)
    case completed
}

@MainActor
private final class PendingRetirementRig {
    let context = OutputRoutingContext(epoch: UUID())
    let firstUID = OutputDeviceUID("synthetic-first-output")!
    let secondUID = OutputDeviceUID("synthetic-second-output")!
    let provider = PendingRetirementInventory()
    let ledger: SystemAirPlayPickerLedger
    let picker = PendingRetirementPicker()
    let attachment: SystemAirPlayPickerReceipt
    let transport: PendingRetirementTransport
    let coordinator: OutputRoutingCoordinator
    var saves: [OutputDevicePreference] = []
    private var cancels: [@MainActor () -> Void] = []
    private var drains: [@MainActor () async -> Void] = []

    init() throws {
        let ledger = SystemAirPlayPickerLedger { object, value in
            guard let picker = object as? PendingRetirementPicker else {
                Issue.record("Unexpected inert picker property target")
                return
            }
            picker.writes.append(value)
        }
        self.ledger = ledger
        transport = PendingRetirementTransport(ledger: ledger)
        coordinator = OutputRoutingCoordinator(context: context, provider: provider, transport: transport)
        ledger.updateLifetime(context: context, routeGeneration: UUID(), available: true, preference: .systemDefault)
        let result = ledger.attach(picker, expectedContext: context, mountID: UUID(),
                                  sourceGeneration: UUID(), occurrenceID: nil, recordingID: nil)
        guard case .attached(let receipt) = result else { throw PendingRetirementFailure.refused }
        attachment = receipt
    }

    func snapshot() -> OutputInventorySnapshot {
        .init(revision: UUID(), isComplete: true, devices: [
            .init(id: 1, uid: firstUID, displayName: "Synthetic First", transport: .builtIn,
                  isAlive: true, outputChannels: 2, isHidden: false, nominalPCMRate: 48_000),
            .init(id: 2, uid: secondUID, displayName: "Synthetic Second", transport: .usb,
                  isAlive: true, outputChannels: 2, isHidden: false, nominalPCMRate: 44_100)
        ], systemDefaultUID: firstUID)
    }

    func lossSnapshot(_ kind: String) -> OutputInventorySnapshot {
        let original = snapshot()
        let first = original.devices[0], second = original.devices[1]
        switch kind {
        case "missing":
            return .init(revision: UUID(), isComplete: true, devices: [second], systemDefaultUID: secondUID)
        case "dead", "unknown", "recreated":
            let changed = OutputDeviceDescriptor(id: kind == "recreated" ? 77 : first.id, uid: firstUID,
                displayName: "Synthetic changed instance", transport: .builtIn,
                isAlive: kind == "unknown" ? nil : kind != "dead", outputChannels: 2, isHidden: false)
            return .init(revision: UUID(), isComplete: true, devices: [changed, second], systemDefaultUID: secondUID)
        case "incomplete":
            return .init(revision: UUID(), isComplete: false, devices: [], systemDefaultUID: nil)
        case "ambiguous":
            let duplicate = OutputDeviceDescriptor(id: 99, uid: firstUID, displayName: "Synthetic duplicate UID",
                transport: .virtual, isAlive: true, outputChannels: 2, isHidden: false)
            return .init(revision: UUID(), isComplete: true, devices: [first, second, duplicate], systemDefaultUID: secondUID)
        case "missing-uid", "moved-uid-cached-unknown", "unknown-channels", "unknown-visibility":
            let changed = OutputDeviceDescriptor(id: first.id,
                uid: kind == "missing-uid" || kind == "moved-uid-cached-unknown" ? nil : firstUID,
                displayName: "Synthetic unknown cached-instance facts", transport: .builtIn,
                isAlive: true, outputChannels: kind == "unknown-channels" ? nil : 2,
                isHidden: kind == "unknown-visibility" ? nil : false)
            var devices = [changed, second]
            if kind == "moved-uid-cached-unknown" {
                devices.append(.init(id: 77, uid: firstUID, displayName: "Synthetic other known instance",
                                     transport: .usb, isAlive: true, outputChannels: 2, isHidden: false))
            }
            return .init(revision: UUID(), isComplete: true, devices: devices, systemDefaultUID: secondUID)
        case "duplicate-hardware":
            let conflict = OutputDeviceDescriptor(id: first.id, uid: OutputDeviceUID("synthetic-third-output")!,
                displayName: "Synthetic duplicate hardware", transport: .virtual,
                isAlive: true, outputChannels: 2, isHidden: false)
            return .init(revision: UUID(), isComplete: true, devices: [first, second, conflict], systemDefaultUID: secondUID)
        case "known-reused-hardware", "reused-hardware-unknown", "different-dead-instance":
            let replacement = OutputDeviceDescriptor(id: first.id, uid: OutputDeviceUID("synthetic-third-output")!,
                displayName: "Synthetic reused hardware identity", transport: .virtual, isAlive: true,
                outputChannels: kind == "reused-hardware-unknown" ? nil : 2, isHidden: false)
            var devices = [replacement, second]
            if kind == "different-dead-instance" {
                devices.append(.init(id: 77, uid: firstUID, displayName: "Synthetic other dead instance",
                                     transport: .usb, isAlive: false, outputChannels: 2, isHidden: false))
            }
            return .init(revision: UUID(), isComplete: true, devices: devices, systemDefaultUID: secondUID)
        default:
            // Changing the default alone never proves loss of the cached live first instance.
            return .init(revision: UUID(), isComplete: true, devices: original.devices, systemDefaultUID: secondUID)
        }
    }

    func start(_ mode: String, preference: OutputDevicePreference? = nil,
               cancelOnPersist: Bool = false) -> PendingRetirementTask<PendingRetirementOutcome> {
        let chosen = preference ?? .device(secondUID)
        let operation = PendingRetirementTask<PendingRetirementOutcome> {
            switch mode {
            case "guarded":
                return .selection(await self.coordinator.select(chosen, in: self.context,
                    admission: { self.ledger.permitsExplicitOutputChange }, persist: {
                        self.saves.append($0)
                        if cancelOnPersist { withUnsafeCurrentTask { $0?.cancel() } }
                    }))
            case "refresh":
                await self.coordinator.refresh(reason: .retry, in: self.context)
            default:
                await self.coordinator.select(chosen, in: self.context)
            }
            return .completed
        }
        cancels.append { operation.task.cancel() }
        drains.append {
            do { _ = try await operation.terminalResult() }
            catch { Issue.record("Owned inventory request did not reach bounded completion: \(error)") }
        }
        return operation
    }

    func beginRetireAndEnd() {
        let event = ledger.begin(picker, receipt: attachment)
        #expect(event.admission == .admitted)
        #expect(coordinator.retirePendingInventoryResolution(in: context))
        #expect(ledger.end(picker, receipt: attachment, presentation: event))
        #expect(ledger.presentationState == .idle && ledger.audioDestinationUnverified)
    }

    func closeAndDrain() async {
        for cancel in cancels { cancel() }
        await provider.close()
        for drain in drains { await drain() }
        cancels.removeAll(); drains.removeAll()
        transport.onConfigure = nil
    }
}

@MainActor
private func withPendingRetirementRig(_ body: @MainActor (PendingRetirementRig) async throws -> Void) async throws {
    let rig = try PendingRetirementRig()
    do {
        try await body(rig)
        await rig.closeAndDrain()
    } catch {
        await rig.closeAndDrain()
        throw error
    }
}

@MainActor
private func retirementCommitted(_ outcome: PendingRetirementOutcome) throws -> OutputRouteSelectionReceipt {
    guard case .selection(.committed(let receipt)) = outcome else { throw PendingRetirementFailure.refused }
    return receipt
}

/// Actual coordinator + production AirPlay ledger, held provider/inert properties; no native constructors.
@Suite("Actual output request retirement; inert production AirPlay boundary", .serialized)
@MainActor
struct OutputRoutingPendingResolutionRetirementTests {
    @Test(arguments: [false, true], [false, true])
    func cancelledRetryPreservesAcceptedOutputAndCache(confirmsDevice: Bool, fails: Bool) async throws {
        try await withPendingRetirementRig { rig in
            rig.transport.confirmsDevice = confirmsDevice
            let original = rig.snapshot()
            rig.coordinator.inventoryChanged(original, in: rig.context)
            let established = PendingRetirementStatus(rig.coordinator.status)
            #expect(established == (confirmsDevice ? .confirmed(original.devices[0]) : .accepted(original.devices[0])))

            let held = rig.start("refresh")
            try await rig.provider.waitForRequests(1)
            #expect(PendingRetirementStatus(rig.coordinator.status) == .resolving)
            held.task.cancel()
            #expect(await rig.provider.complete(0, with: rig.lossSnapshot("missing"), fails: fails))
            _ = try await held.finished()
            #expect(PendingRetirementStatus(rig.coordinator.status) == established)
            #expect(rig.coordinator.inventory?.revision == original.revision && rig.coordinator.desired == .systemDefault)
            #expect(rig.transport.commands.count == 1 && rig.transport.nativeWrites == 1)
            #expect(rig.saves.isEmpty && rig.transport.pauses.isEmpty)

            let sameOutput = rig.start("guarded", preference: .systemDefault)
            try await rig.provider.waitForRequests(2)
            #expect(await rig.provider.complete(1, with: rig.snapshot()))
            let receipt = try retirementCommitted(try await sameOutput.finished())
            #expect(receipt.isCurrent && receipt.usedCachedConfiguration && receipt.configurationResult == nil)
            #expect(PendingRetirementStatus(rig.coordinator.status) == established)
            #expect(rig.transport.nativeWrites == 1 && rig.transport.pauses.isEmpty)
        }
    }

    @Test func overlappingCancelledRetriesOnlyRestoreTheCurrentRead() async throws {
        try await withPendingRetirementRig { rig in
            let original = rig.snapshot()
            rig.coordinator.inventoryChanged(original, in: rig.context)
            let first = rig.start("refresh")
            try await rig.provider.waitForRequests(1)
            let second = rig.start("refresh")
            try await rig.provider.waitForRequests(2)
            first.task.cancel()
            #expect(await rig.provider.complete(0, with: rig.snapshot(), fails: true))
            _ = try await first.finished()
            #expect(PendingRetirementStatus(rig.coordinator.status) == .resolving)
            second.task.cancel()
            #expect(await rig.provider.complete(1, with: rig.lossSnapshot("missing")))
            _ = try await second.finished()
            #expect(PendingRetirementStatus(rig.coordinator.status) == .accepted(original.devices[0]))
            #expect(rig.coordinator.inventory?.revision == original.revision)
            #expect(rig.transport.nativeWrites == 1 && rig.transport.pauses.isEmpty)
        }
    }

    @Test func preCancelledRetryDoesNotRetireALiveRead() async throws {
        try await withPendingRetirementRig { rig in
            let live = rig.start("refresh")
            try await rig.provider.waitForRequests(1)
            let cancelled = rig.start("refresh")
            cancelled.task.cancel()
            _ = try await cancelled.finished()
            #expect(await rig.provider.requestCount == 1)
            #expect(PendingRetirementStatus(rig.coordinator.status) == .resolving)
            let current = rig.snapshot()
            #expect(await rig.provider.complete(0, with: current))
            _ = try await live.finished()
            #expect(PendingRetirementStatus(rig.coordinator.status) == .accepted(current.devices[0]))
            #expect(rig.transport.nativeWrites == 1 && rig.transport.pauses.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func actualRetryFailurePausesAndRequiresFreshConfiguration(providerFails: Bool) async throws {
        try await withPendingRetirementRig { rig in
            let pinned = OutputDevicePreference.device(rig.firstUID)
            let initial = rig.start("guarded", preference: pinned)
            try await rig.provider.waitForRequests(1)
            #expect(await rig.provider.complete(0, with: rig.snapshot()))
            _ = try retirementCommitted(try await initial.finished())

            let retry = rig.start("refresh")
            try await rig.provider.waitForRequests(2)
            #expect(await rig.provider.complete(1, with: rig.lossSnapshot("missing"), fails: providerFails))
            _ = try await retry.finished()
            let issue: OutputRouteIssue = providerFails ? .inventoryUnavailable : .deviceMissing
            #expect(PendingRetirementStatus(rig.coordinator.status) == .unavailable(issue))
            #expect(rig.transport.pauses.count == 1 && rig.transport.pauses.first?.0 == issue)
            #expect(rig.transport.pauses.first?.1 == rig.context && rig.transport.nativeWrites == 1)
            #expect(rig.coordinator.desired == pinned && rig.saves == [pinned])

            let recovery = rig.start("refresh")
            try await rig.provider.waitForRequests(3)
            let current = rig.snapshot()
            #expect(await rig.provider.complete(2, with: current))
            _ = try await recovery.finished()
            #expect(PendingRetirementStatus(rig.coordinator.status) == .accepted(current.devices[0]))
            #expect(rig.transport.nativeWrites == 2 && rig.transport.commands.last?.reason == .retry)
            #expect(rig.transport.pauses.count == 1 && rig.saves == [pinned])
        }
    }

    @Test(arguments: [false, true])
    func cancellationInPersistCommitsOnlyIntentAndKeepsPriorDeviceCache(changesOutput: Bool) async throws {
        try await withPendingRetirementRig { rig in
            let original = rig.snapshot()
            rig.coordinator.inventoryChanged(original, in: rig.context)
            let choice: OutputDevicePreference = changesOutput ? .device(rig.secondUID) : .systemDefault
            let interrupted = rig.start("guarded", preference: choice, cancelOnPersist: true)
            try await rig.provider.waitForRequests(1)
            #expect(await rig.provider.complete(0, with: rig.snapshot()))
            let receipt = try retirementCommitted(try await interrupted.finished())
            #expect(receipt.interruption == .cancelled && receipt.status == nil && !receipt.usedCachedConfiguration)
            #expect(receipt.preference == choice && receipt.configurationResult == nil)
            #expect(rig.coordinator.desired == choice && rig.saves == [choice])
            #expect(rig.coordinator.inventory?.revision == original.revision)
            #expect(PendingRetirementStatus(rig.coordinator.status) == (changesOutput ? .idle : .accepted(original.devices[0])))
            #expect(rig.transport.nativeWrites == 1 && rig.transport.pauses.isEmpty)

            let originalChoice = rig.start("guarded", preference: .systemDefault)
            try await rig.provider.waitForRequests(2)
            #expect(await rig.provider.complete(1, with: rig.snapshot()))
            let restored = try retirementCommitted(try await originalChoice.finished())
            #expect(restored.isCurrent && restored.usedCachedConfiguration)
            #expect(PendingRetirementStatus(rig.coordinator.status) == .accepted(original.devices[0]))
            #expect(rig.transport.nativeWrites == 1 && rig.transport.pauses.isEmpty)
        }
    }

    @Test(arguments: ["guarded-success", "guarded-error", "refresh-success", "refresh-error", "legacy-success", "legacy-error"])
    func genuineBeginEndABARetiresHeldSuccessAndErrorWithoutControlEffects(scenario: String) async throws {
        try await withPendingRetirementRig { rig in
            let mode = String(scenario.split(separator: "-")[0]), fails = scenario.hasSuffix("error")
            let held = rig.start(mode)
            try await rig.provider.waitForRequests(1)
            let priorDesired = rig.coordinator.desired, priorStatus = PendingRetirementStatus(rig.coordinator.status)
            let priorInventory = rig.coordinator.inventory?.revision
            #expect(priorStatus == (mode == "guarded" ? .idle : .resolving))
            #expect(priorDesired == (mode == "legacy" ? .device(rig.secondUID) : .systemDefault))
            rig.beginRetireAndEnd()
            #expect(rig.coordinator.desired == priorDesired && PendingRetirementStatus(rig.coordinator.status) == priorStatus)
            #expect(rig.coordinator.context == rig.context && rig.coordinator.inventory?.revision == priorInventory)
            #expect(rig.saves.isEmpty && rig.transport.commands.isEmpty && rig.transport.pauses.isEmpty)
            let delivered = await rig.provider.complete(0, with: rig.snapshot(), fails: fails)
            #expect(delivered)
            let outcome = try await held.finished()
            if mode == "guarded" {
                if case .selection(.rejected(let refusal)) = outcome { #expect(refusal == .superseded) }
                else { Issue.record("Retired guarded request committed after genuine native ABA") }
            } else if case .completed = outcome { } else { Issue.record("Legacy refresh return was rewritten") }
            #expect(rig.coordinator.desired == priorDesired && PendingRetirementStatus(rig.coordinator.status) == priorStatus)
            #expect(rig.coordinator.inventory?.revision == priorInventory && rig.saves.isEmpty)
            #expect(rig.transport.commands.isEmpty && rig.transport.nativeWrites == 0 && rig.transport.pauses.isEmpty)
            #expect(await rig.provider.requestCount == 1)

            let fresh = rig.start("guarded")
            try await rig.provider.waitForRequests(2)
            #expect(await rig.provider.complete(1, with: rig.snapshot()))
            let receipt = try retirementCommitted(try await fresh.finished())
            #expect(receipt.isCurrent && !receipt.usedCachedConfiguration)
            #expect(rig.coordinator.desired == .device(rig.secondUID) && rig.saves == [.device(rig.secondUID)])
            #expect(rig.transport.nativeWrites == 1 && rig.transport.commands.count == 1 && rig.transport.pauses.isEmpty)
            #expect(!rig.ledger.audioDestinationUnverified)
            // A genuine fresh inert configuration clears uncertainty; no audible/physical route claim.
        }
    }

    @Test(arguments: [false, true], [false, true])
    func retirementRetainsAcceptedAndConfirmedCachesThenFreshActionsWork(confirmsDevice: Bool, fails: Bool) async throws {
        try await withPendingRetirementRig { rig in
            rig.transport.confirmsDevice = confirmsDevice
            let initial = rig.start("guarded", preference: .systemDefault)
            try await rig.provider.waitForRequests(1)
            let firstSnapshot = rig.snapshot()
            #expect(await rig.provider.complete(0, with: firstSnapshot))
            _ = try retirementCommitted(try await initial.finished())
            let established = PendingRetirementStatus(rig.coordinator.status)
            #expect(established == (confirmsDevice ? .confirmed(firstSnapshot.devices[0]) : .accepted(firstSnapshot.devices[0])))

            let held = rig.start("refresh")
            try await rig.provider.waitForRequests(2)
            #expect(PendingRetirementStatus(rig.coordinator.status) == .resolving)
            rig.beginRetireAndEnd()
            #expect(PendingRetirementStatus(rig.coordinator.status) == .resolving)
            #expect(await rig.provider.complete(1, with: rig.snapshot(), fails: fails))
            _ = try await held.finished()
            #expect(PendingRetirementStatus(rig.coordinator.status) == .resolving)
            #expect(rig.coordinator.inventory?.revision == firstSnapshot.revision && rig.coordinator.desired == .systemDefault)
            #expect(rig.saves == [.systemDefault] && rig.transport.nativeWrites == 1 && rig.transport.pauses.isEmpty)

            let cached = rig.start("guarded", preference: .systemDefault)
            try await rig.provider.waitForRequests(3)
            let cachedSnapshot = rig.snapshot()
            #expect(await rig.provider.complete(2, with: cachedSnapshot))
            let cachedReceipt = try retirementCommitted(try await cached.finished())
            #expect(cachedReceipt.isCurrent && cachedReceipt.usedCachedConfiguration && cachedReceipt.configurationResult == nil)
            #expect(PendingRetirementStatus(rig.coordinator.status) == established)
            #expect(rig.transport.nativeWrites == 1 && rig.saves == [.systemDefault, .systemDefault])
            #expect(rig.ledger.audioDestinationUnverified) // Cached configuration is not a new acknowledged route transaction.

            let retry = rig.start("refresh")
            try await rig.provider.waitForRequests(4)
            #expect(await rig.provider.complete(3, with: rig.snapshot()))
            _ = try await retry.finished()
            #expect(PendingRetirementStatus(rig.coordinator.status) == established && rig.ledger.audioDestinationUnverified)
            #expect(rig.transport.nativeWrites == 1 && rig.transport.pauses.isEmpty)

            let explicit = rig.start("guarded")
            try await rig.provider.waitForRequests(5)
            #expect(await rig.provider.complete(4, with: rig.snapshot()))
            let receipt = try retirementCommitted(try await explicit.finished())
            #expect(receipt.isCurrent && !receipt.usedCachedConfiguration && rig.transport.nativeWrites == 2)
            #expect(!rig.ledger.audioDestinationUnverified && rig.transport.pauses.isEmpty)
        }
    }

    @Test(arguments: ["guarded", "refresh", "legacy"])
    func staleContextRetirementDoesNotInvalidateTheCurrentHeldRequest(mode: String) async throws {
        try await withPendingRetirementRig { rig in
            let held = rig.start(mode)
            try await rig.provider.waitForRequests(1)
            let priorDesired = rig.coordinator.desired, priorStatus = PendingRetirementStatus(rig.coordinator.status)
            #expect(!rig.coordinator.retirePendingInventoryResolution(in: .init(epoch: UUID())))
            #expect(rig.coordinator.desired == priorDesired && PendingRetirementStatus(rig.coordinator.status) == priorStatus)
            #expect(rig.transport.commands.isEmpty && rig.transport.pauses.isEmpty && rig.saves.isEmpty)
            #expect(await rig.provider.complete(0, with: rig.snapshot()))
            let outcome = try await held.finished()
            if mode == "guarded" { #expect(try retirementCommitted(outcome).isCurrent) }
            #expect(rig.transport.nativeWrites == 1 && rig.transport.commands.count == 1 && rig.transport.pauses.isEmpty)
            #expect(rig.saves == (mode == "guarded" ? [.device(rig.secondUID)] : []))
            #expect(rig.transport.commands[0].reason == (mode == "refresh" ? .retry : .userSelection))
        }
    }

    @Test func trueWithoutPendingReadPreservesPublishedStatusAndConfigurationFacts() async throws {
        try await withPendingRetirementRig { rig in
            rig.transport.confirmsDevice = true
            let acceptedSnapshot = rig.snapshot()
            rig.coordinator.inventoryChanged(acceptedSnapshot, in: rig.context)
            let established = PendingRetirementStatus(rig.coordinator.status)
            #expect(established == .confirmed(acceptedSnapshot.devices[0]))
            #expect(coordinatorRetirementIsContextOnly(rig))
            #expect(await rig.provider.requestCount == 0)
            #expect(rig.coordinator.inventory?.revision == acceptedSnapshot.revision && PendingRetirementStatus(rig.coordinator.status) == established)
            #expect(rig.coordinator.context == rig.context && rig.coordinator.desired == .systemDefault)
            rig.coordinator.inventoryChanged(rig.snapshot(), in: rig.context)
            #expect(PendingRetirementStatus(rig.coordinator.status) == established)
            #expect(rig.transport.nativeWrites == 1 && rig.transport.commands.count == 1 && rig.transport.pauses.isEmpty && rig.saves.isEmpty)
        }
    }

    @Test(arguments: ["guarded", "refresh"])
    func synchronousBeginEndRetirementPreservesNativeReturnButNotOlderPublication(mode: String) async throws {
        try await withPendingRetirementRig { rig in
            rig.transport.onConfigure = { _ in rig.beginRetireAndEnd() }
            let request = rig.start(mode)
            try await rig.provider.waitForRequests(1)
            let priorStatus = PendingRetirementStatus(rig.coordinator.status)
            #expect(await rig.provider.complete(0, with: rig.snapshot()))
            let outcome = try await request.finished()
            if mode == "guarded" {
                let receipt = try retirementCommitted(outcome)
                #expect(receipt.interruption == .superseded && receipt.status == nil && !receipt.usedCachedConfiguration)
                if case .configured(let readback)? = receipt.configurationResult { #expect(readback == .device(rig.secondUID)) }
                else { Issue.record("Actual configured callback return was discarded") }
                #expect(rig.saves == [.device(rig.secondUID)])
            } else { #expect(rig.saves.isEmpty) }
            #expect(PendingRetirementStatus(rig.coordinator.status) == priorStatus)
            #expect(rig.ledger.presentationState == .idle && rig.ledger.audioDestinationUnverified)
            #expect(rig.transport.nativeWrites == 1 && rig.transport.pauses.isEmpty)
            // The transaction entered before reentry; retirement cannot claim or undo zero effects.
        }
    }

    @Test(arguments: ["missing", "dead", "recreated", "known-reused-hardware"], [false, true])
    func confirmedLocalLossRetiresHeldSuccessAndErrorAndRequiresFreshConfiguration(loss: String, fails: Bool) async throws {
        for confirmsDevice in [false, true] {
            try await withPendingRetirementRig { rig in
                rig.transport.confirmsDevice = confirmsDevice
                let pinned = OutputDevicePreference.device(rig.firstUID)
                let initial = rig.start("guarded", preference: pinned)
                try await rig.provider.waitForRequests(1)
                let establishedInventory = rig.snapshot()
                #expect(await rig.provider.complete(0, with: establishedInventory))
                _ = try retirementCommitted(try await initial.finished())
                let held = rig.start("refresh")
                try await rig.provider.waitForRequests(2)
                let issue: OutputRouteIssue = loss == "dead" ? .deviceNotAlive : .deviceMissing
                let retired = rig.coordinator.retireCachedConfigurationForConfirmedLocalDeviceLoss(
                    expectedUID: rig.firstUID, expectedHardwareID: 1,
                    observedInventory: rig.lossSnapshot(loss), issue: issue, in: rig.context)
                #expect(retired && PendingRetirementStatus(rig.coordinator.status) == .unavailable(issue))
                #expect(rig.coordinator.desired == pinned && rig.coordinator.context == rig.context)
                #expect(rig.coordinator.inventory?.revision == establishedInventory.revision)
                #expect(rig.transport.commands.count == 1 && rig.transport.nativeWrites == 1 && rig.transport.pauses.isEmpty)
                #expect(rig.saves == [pinned])
                #expect(await rig.provider.complete(1, with: rig.snapshot(), fails: fails))
                _ = try await held.finished()
                #expect(PendingRetirementStatus(rig.coordinator.status) == .unavailable(issue))
                #expect(rig.coordinator.inventory?.revision == establishedInventory.revision && rig.coordinator.desired == pinned)
                #expect(rig.transport.commands.count == 1 && rig.transport.pauses.isEmpty && rig.saves == [pinned])

                let explicit = rig.start("guarded", preference: pinned)
                try await rig.provider.waitForRequests(3)
                #expect(await rig.provider.complete(2, with: rig.snapshot()))
                let accepted = try retirementCommitted(try await explicit.finished())
                #expect(accepted.isCurrent && !accepted.usedCachedConfiguration)
                #expect(rig.transport.nativeWrites == 2 && rig.transport.commands.count == 2 && rig.transport.pauses.isEmpty)
                #expect(rig.coordinator.desired == pinned && rig.saves == [pinned, pinned])
                let descriptor = try #require(rig.coordinator.inventory?.devices.first)
                #expect(PendingRetirementStatus(rig.coordinator.status) == (confirmsDevice ? .confirmed(descriptor) : .accepted(descriptor)))
                // No route fallback/autoplay/safety callback occurs inside the cache-loss seam.
            }
        }
    }

    @Test(arguments: ["stale-context", "wrong-uid", "wrong-hardware", "wrong-issue", "unknown", "incomplete", "ambiguous", "default-only",
                     "missing-uid", "moved-uid-cached-unknown", "unknown-channels", "unknown-visibility", "duplicate-hardware",
                     "reused-hardware-unknown", "different-dead-instance"])
    func unprovenOrMismatchedLossLeavesCurrentReadAndCachedFactsIntact(reason: String) async throws {
        try await withPendingRetirementRig { rig in
            rig.transport.confirmsDevice = true
            let pinned = OutputDevicePreference.device(rig.firstUID)
            let initial = rig.start("guarded", preference: pinned)
            try await rig.provider.waitForRequests(1)
            let establishedInventory = rig.snapshot()
            #expect(await rig.provider.complete(0, with: establishedInventory))
            _ = try retirementCommitted(try await initial.finished())
            let establishedStatus = PendingRetirementStatus(rig.coordinator.status)
            let held = rig.start("refresh")
            try await rig.provider.waitForRequests(2)
            let proofKind = ["unknown", "incomplete", "ambiguous", "default-only", "missing-uid", "moved-uid-cached-unknown",
                             "unknown-channels", "unknown-visibility", "duplicate-hardware", "reused-hardware-unknown",
                             "different-dead-instance"].contains(reason) ? reason : "missing"
            let retired = rig.coordinator.retireCachedConfigurationForConfirmedLocalDeviceLoss(
                expectedUID: reason == "wrong-uid" ? rig.secondUID : rig.firstUID,
                expectedHardwareID: reason == "wrong-hardware" ? 99 : 1,
                observedInventory: rig.lossSnapshot(proofKind),
                issue: reason == "wrong-issue" || reason == "different-dead-instance" ? .deviceNotAlive : .deviceMissing,
                in: reason == "stale-context" ? .init(epoch: UUID()) : rig.context)
            #expect(!retired && PendingRetirementStatus(rig.coordinator.status) == .resolving)
            #expect(rig.coordinator.desired == pinned && rig.coordinator.inventory?.revision == establishedInventory.revision)
            #expect(rig.transport.commands.count == 1 && rig.transport.pauses.isEmpty && rig.saves == [pinned])
            // A refused loss claim must not silently advance generation: this current read still publishes.
            #expect(await rig.provider.complete(1, with: rig.snapshot()))
            _ = try await held.finished()
            #expect(PendingRetirementStatus(rig.coordinator.status) == establishedStatus)
            let cached = rig.start("guarded", preference: pinned)
            try await rig.provider.waitForRequests(3)
            #expect(await rig.provider.complete(2, with: rig.snapshot()))
            let receipt = try retirementCommitted(try await cached.finished())
            #expect(receipt.isCurrent && receipt.usedCachedConfiguration)
            #expect(rig.transport.nativeWrites == 1 && rig.transport.commands.count == 1 && rig.transport.pauses.isEmpty)
            #expect(rig.saves == [pinned, pinned])
        }
    }

    private func coordinatorRetirementIsContextOnly(_ rig: PendingRetirementRig) -> Bool {
        rig.coordinator.retirePendingInventoryResolution(in: rig.context)
    }
}
#endif
