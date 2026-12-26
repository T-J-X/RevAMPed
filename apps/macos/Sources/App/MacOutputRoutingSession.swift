import Foundation
import Observation
import PlaybackKit

/// Process-owned native presentation/lifecycle over the existing player and routing policy.
@MainActor @Observable
public final class MacOutputRoutingSession {
    public private(set) var snapshot: OutputPanelSnapshot
    private(set) var isSelectingOutput = false
    private(set) var isRefreshingOutputs = false
    private(set) var nativeRouteOperationBlocked = false
    private(set) var pickerMountGeneration = UUID()
    private(set) var hasNativePresentationFence = false
    @ObservationIgnored private let coordinator: OutputRoutingCoordinator
    @ObservationIgnored private weak var controller: (any MacOutputSessionPlayback)?
    @ObservationIgnored private var observer: MacOutputInventoryObserver?
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var routeOperationID = UUID()
    @ObservationIgnored private var deferredInventory: (OutputRoutingContext, OutputInventorySnapshot)?
    @ObservationIgnored private var readOwnerRegistered = false

    private var binding: (any SystemAirPlayPickerBinding)? { controller as? any SystemAirPlayPickerBinding }
    var nativePresentationIsOpen: Bool {
        binding.map { $0.systemAirPlayPickerPresentationState != .idle } ?? false
    }
    var allowsNativePickerAttachment: Bool {
        isStarted && hasNativePresentationFence && !isSelectingOutput && !isRefreshingOutputs
            && coordinator.desired == .systemDefault && !nativePresentationIsOpen
    }

    public convenience init(controller: PlaybackController, context: OutputRoutingContext,
                desired: OutputDevicePreference = .systemDefault,
                inventory: any MacOutputInventoryReading = MacOutputInventoryReader(),
                listeners: any MacOutputListenerRegistering = NativeCoreAudioListeners()) {
        self.init(playback: controller, context: context, desired: desired, inventory: inventory, listeners: listeners)
    }
    init(playback: any MacOutputSessionPlayback, context: OutputRoutingContext,
         desired: OutputDevicePreference = .systemDefault, inventory: any MacOutputInventoryReading,
         listeners: any MacOutputListenerRegistering, provider: (any OutputInventoryProvider)? = nil) {
        self.controller = playback
        let provider = PresentationInventoryProvider(underlying: provider ?? MacNativeOutputProvider(inventory: inventory))
        let transport = ExistingPlaybackOutputTransport(controller: playback, inventory: inventory)
        coordinator = .init(context: context, desired: desired, provider: provider, transport: transport)
        snapshot = .init(capturing: coordinator)
        provider.began = { [weak self] in self?.publish() }
        observer = MacOutputInventoryObserver(inventory: inventory, listeners: listeners) { [weak self] inventory, context in
            self?.receivedInventory(inventory, in: context)
        }
    }
    isolated deinit { stop() }

    /// Synchronous retirement over the genuine existing routing authority.
    /// A matching generation result does not prove that a provider query existed.
    private func retireNativePresentationRead(
        _ reason: MacAirPlayReadRetirementReason, in expectedContext: OutputRoutingContext
    ) -> Bool {
        guard isStarted, coordinator.context == expectedContext else { return false }
        switch reason {
        case .nativePresentationBegan, .routeOrSourceAdmissionRetired:
            return coordinator.retirePendingInventoryResolution(in: expectedContext)
        case .confirmedLocalDeviceLoss(let uid, let hardwareID,
                                      let inventory, let issue, let evidenceContext):
            guard evidenceContext == expectedContext else { return false }
            return coordinator.retireCachedConfigurationForConfirmedLocalDeviceLoss(
                expectedUID: uid, expectedHardwareID: hardwareID,
                observedInventory: inventory, issue: issue, in: expectedContext)
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        controller?.installMacOutputContext(coordinator.context)
        if let binding {
            readOwnerRegistered = MacAirPlayNativeLifetimes.process.registerReadOwner(self, for: binding)
        }
        hasNativePresentationFence = readOwnerRegistered
        observer?.start(in: coordinator.context)
        publish()
    }

    public func stop() {
        guard isStarted else { return }
        retireSystemAirPlayMounts()
        isStarted = false
        observer?.stop()
        if let binding { MacAirPlayNativeLifetimes.process.removeReadOwner(self, for: binding) }
        readOwnerRegistered = false
        hasNativePresentationFence = false
        deferredInventory = nil
        // Existing process stop behavior retained; chooser/view teardown never calls it.
        coordinator.replaceContext(coordinator.context, desired: coordinator.desired)
        controller?.pauseMacOutputForSafety(issue: .inventoryUnavailable, in: coordinator.context)
        publish()
    }

    /// Legacy behavior remains; the actual app facade adopts the admitted overload below.
    public func select(_ preference: OutputDevicePreference, in context: OutputRoutingContext) async {
        guard !Task.isCancelled, isStarted, context == coordinator.context, !nativePresentationIsOpen else { return }
        retireSystemAirPlayMounts()
        let ticket = UUID()
        routeOperationID = ticket
        isSelectingOutput = true
        await coordinator.select(preference, in: context)
        guard routeOperationID == ticket, coordinator.context == context else { return }
        isSelectingOutput = false
        publish()
    }

    func select(_ preference: OutputDevicePreference, in context: OutputRoutingContext,
                admission: @escaping @MainActor () -> Bool,
                persist: @escaping @MainActor (OutputDevicePreference) -> Void) async -> OutputRouteSelectionResult {
        guard !Task.isCancelled else { return .rejected(.cancelled) }
        guard isStarted, context == coordinator.context else { return .rejected(.contextChanged) }
        let entryTicket = routeOperationID
        guard !nativePresentationIsOpen, admission() else {
            nativeRouteOperationBlocked = nativePresentationIsOpen
            return .rejected(.admissionDenied)
        }
        guard !Task.isCancelled else { return .rejected(.cancelled) }
        guard isStarted, context == coordinator.context else { return .rejected(.contextChanged) }
        guard routeOperationID == entryTicket, !nativePresentationIsOpen else { return .rejected(.superseded) }
        retireSystemAirPlayMounts()
        let ticket = UUID()
        routeOperationID = ticket
        isSelectingOutput = true
        nativeRouteOperationBlocked = false
        let result = await coordinator.select(preference, in: context, admission: { [weak self] in
            guard let self, self.isStarted, self.routeOperationID == ticket,
                  self.coordinator.context == context, !self.nativePresentationIsOpen else { return false }
            return admission()
        }, persist: persist)
        guard routeOperationID == ticket, coordinator.context == context else { return result }
        isSelectingOutput = false
        switch result {
        case .committed(let receipt) where receipt.isCurrent:
            publish()
        case .rejected, .committed:
            // Same-current command: expose final accepted intent/neutral snapshot,
            // without claiming a fresh configuration or saving/rolling back again.
            publish(updateReportedFacts: false)
        }
        return result // Committed interruption is never rolled back/saved a second time.
    }

    /// Recovery remains recovery, never repurposed as .userSelection to bypass a barrier.
    public func refresh(in context: OutputRoutingContext) async {
        guard !Task.isCancelled, isStarted, context == coordinator.context else { return }
        guard !nativePresentationIsOpen, binding?.systemAirPlayAudioDestinationUnverified != true else {
            nativeRouteOperationBlocked = true
            return
        }
        retireSystemAirPlayMounts()
        let ticket = UUID()
        routeOperationID = ticket
        isRefreshingOutputs = true
        nativeRouteOperationBlocked = false
        await coordinator.refresh(reason: .retry, in: context)
        guard routeOperationID == ticket, coordinator.context == context, !nativePresentationIsOpen else { return }
        isRefreshingOutputs = false
        publish()
    }

    /// Retire only this authority's UI associations; no transport/source operation.
    func retireSystemAirPlayMounts() {
        routeOperationID = UUID()
        pickerMountGeneration = UUID()
        isSelectingOutput = false
        isRefreshingOutputs = false
        if isStarted {
            _ = retireNativePresentationRead(.routeOrSourceAdmissionRetired, in: coordinator.context)
        }
        if let binding { MacAirPlayNativeLifetimes.process.retireMounts(for: binding) }
    }

    public func replaceContext(_ context: OutputRoutingContext, desired: OutputDevicePreference = .systemDefault) {
        retireSystemAirPlayMounts()
        observer?.stop()
        deferredInventory = nil
        nativeRouteOperationBlocked = false
        controller?.installMacOutputContext(context)
        coordinator.replaceContext(context, desired: desired)
        publish()
        if isStarted { observer?.start(in: context) }
    }

    private func receivedInventory(_ inventory: OutputInventorySnapshot, in context: OutputRoutingContext) {
        guard isStarted, context == coordinator.context else { return }
        if nativePresentationIsOpen || binding?.systemAirPlayAudioDestinationUnverified == true {
            routeOperationID = UUID()
            isSelectingOutput = false
            isRefreshingOutputs = false
            // One bounded latest metadata value; never flush/configure from native didEnd.
            if inventory.devices.count <= OutputDeviceCatalog.maximumDevices {
                deferredInventory = (context, inventory)
            } else { deferredInventory = nil }
            let ticket = routeOperationID
            let desired = coordinator.desired
            if isStarted, coordinator.context == context, snapshot.context == context,
               snapshot.desired == desired, inventory.isComplete,
               inventory.devices.count <= OutputDeviceCatalog.maximumDevices,
               let configured = snapshot.configuredDevice, let uid = configured.uid,
               let issue = reportedLoss(of: configured, in: inventory),
               issue == .deviceMissing || issue == .deviceNotAlive {
                let evidence = MacAirPlayReadRetirementReason.confirmedLocalDeviceLoss(
                    expectedUID: uid, expectedHardwareID: configured.id.hardwareID,
                    observedInventory: inventory, issue: issue, context: context)
                // The shared authority checks exact CURRENT cached facts and
                // known row evidence before clearing its cache and retiring reads.
                guard retireNativePresentationRead(evidence, in: context), isStarted,
                      coordinator.context == context, routeOperationID == ticket,
                      coordinator.desired == desired,
                      binding?.systemAirPlayAudioDestinationUnverified != true || desired != .systemDefault else { return }
                controller?.pauseMacOutputForSafety(issue: issue, in: context)
                publish()
            }
            return
        }
        routeOperationID = UUID() // A stale held choice cannot overwrite the new inventory event.
        isSelectingOutput = false
        isRefreshingOutputs = false
        deferredInventory = nil
        let prior = snapshot.configuredDevice
        if case .success(let target) = OutputDeviceCatalog.resolve(coordinator.desired, in: inventory) {
            if prior?.id.hardwareID != target.id || prior?.uid != target.uid { retireSystemAirPlayMounts() }
        } else { retireSystemAirPlayMounts() }
        coordinator.inventoryChanged(inventory, in: context)
        publish()
    }

    private func reportedLoss(of accepted: OutputPanelDevice?, in inventory: OutputInventorySnapshot) -> OutputRouteIssue? {
        guard inventory.isComplete, inventory.devices.count <= OutputDeviceCatalog.maximumDevices,
              let accepted, let uid = accepted.uid else { return nil }
        // Unknown AirPlay audio invalidates inference about the last default HAL device.
        guard binding?.systemAirPlayAudioDestinationUnverified != true || coordinator.desired != .systemDefault else { return nil }
        switch OutputDeviceCatalog.resolve(.device(uid), in: inventory) {
        case .failure(let failure): return failure.issue
        case .success(let device): return device.id == accepted.id.hardwareID ? nil : .deviceMissing
        }
    }

    private func publish(updateReportedFacts: Bool = true) {
        if updateReportedFacts && binding?.systemAirPlayAudioDestinationUnverified != true && !nativePresentationIsOpen {
            switch coordinator.status {
            case .configurationAccepted(let device), .deviceConfirmed(let device):
                controller?.updateMacOutputPresentation(device, in: coordinator.context)
            default: break
            }
        }
        snapshot = .init(capturing: coordinator)
    }
}

extension MacOutputRoutingSession: MacAirPlayPresentationReadOwner {
    func observedNativePresentationWillBegin() {
        routeOperationID = UUID()
        isSelectingOutput = false
        isRefreshingOutputs = false
        nativeRouteOperationBlocked = true
        // Retire in-flight legacy success/error without resetting context/cache,
        // changing desired intent, saving, configuring or introducing a safety pause.
        _ = retireNativePresentationRead(.nativePresentationBegan, in: coordinator.context)
        // No publish/refresh/setter/pause. Core begin publishes the actual observation.
    }
}

@MainActor private final class PresentationInventoryProvider: OutputInventoryProvider {
    let underlying: any OutputInventoryProvider
    var began: (@MainActor () -> Void)?
    init(underlying: any OutputInventoryProvider) { self.underlying = underlying }
    func snapshot() async throws -> OutputInventorySnapshot {
        began?()
        return try await underlying.snapshot()
    }
}

@MainActor private final class ExistingPlaybackOutputTransport: OutputRouteTransport {
    weak var controller: (any MacOutputSessionPlayback)?
    let inventory: any MacOutputInventoryReading
    init(controller: any MacOutputSessionPlayback, inventory: any MacOutputInventoryReading) {
        self.controller = controller; self.inventory = inventory
    }
    func configureOutput(_ command: OutputRouteCommand) -> OutputRouteApplyResult {
        controller?.configureMacOutputRoute(command, inventory: inventory) ?? .failed
    }
    func pauseForOutputSafety(issue: OutputRouteIssue, context: OutputRoutingContext) {
        controller?.pauseMacOutputForSafety(issue: issue, in: context)
    }
}

@MainActor protocol MacOutputSessionPlayback: AnyObject {
    func installMacOutputContext(_ context: OutputRoutingContext)
    func configureMacOutputRoute(_ command: OutputRouteCommand, inventory: any MacOutputInventoryReading) -> OutputRouteApplyResult
    func updateMacOutputPresentation(_ device: OutputDeviceDescriptor, in context: OutputRoutingContext)
    func pauseMacOutputForSafety(issue: OutputRouteIssue, in context: OutputRoutingContext)
}
extension PlaybackController: MacOutputSessionPlayback {}
