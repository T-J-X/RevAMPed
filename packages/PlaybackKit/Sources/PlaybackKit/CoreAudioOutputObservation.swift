#if os(macOS)
import CoreAudio
import Foundation

/// Exact native registration identity, including the property scope.
public struct MacOutputListenerKey: Hashable, Sendable {
    public let object: UInt32
    public let selector: UInt32
    public let scope: UInt32
    public init(object: UInt32, selector: UInt32, scope: UInt32 = kAudioObjectPropertyScopeGlobal) {
        self.object = object; self.selector = selector; self.scope = scope
    }
}

/// Injectable lifecycle seam. Failed removal retains its exact registration for later cleanup.
@MainActor public protocol MacOutputListenerRegistering: AnyObject {
    func add(_ key: MacOutputListenerKey, changed: @escaping @Sendable () -> Void) -> Bool
    func remove(_ key: MacOutputListenerKey) -> Bool
}

/// Native metadata notifications on the main queue; never an audio IO callback or route setter.
@MainActor public final class NativeCoreAudioListeners: MacOutputListenerRegistering {
    private var registrations: [MacOutputListenerKey: AudioObjectPropertyListenerBlock] = [:]
    public init() {}
    isolated deinit { for key in Array(registrations.keys) { _ = remove(key) } }
    public func add(_ key: MacOutputListenerKey, changed: @escaping @Sendable () -> Void) -> Bool {
        guard registrations[key] == nil else { return true }
        var address = NativeCoreAudioFacts.address(key.selector, scope: key.scope)
        let block: AudioObjectPropertyListenerBlock = { _, _ in changed() }
        guard AudioObjectHasProperty(key.object, &address),
              AudioObjectAddPropertyListenerBlock(key.object, &address, .main, block) == noErr else { return false }
        registrations[key] = block
        return true
    }
    public func remove(_ key: MacOutputListenerKey) -> Bool {
        guard let block = registrations[key] else { return true }
        var address = NativeCoreAudioFacts.address(key.selector, scope: key.scope)
        guard AudioObjectRemovePropertyListenerBlock(key.object, &address, .main, block) == noErr else { return false }
        registrations.removeValue(forKey: key)
        return true
    }
}

/// One read-only inventory observer. Queued callbacks retain an epoch, never a stale context or owner.
@MainActor public final class MacOutputInventoryObserver {
    private let inventory: any MacOutputInventoryReading
    private let listeners: any MacOutputListenerRegistering
    private let changed: @MainActor (OutputInventorySnapshot, OutputRoutingContext) -> Void
    private var registrations: Set<MacOutputListenerKey> = []
    private var registrationGenerations: [MacOutputListenerKey: UUID] = [:]
    private var generation = UUID()
    private var context: OutputRoutingContext?
    private var isStarted = false
    private var refreshScheduled = false
    public init(inventory: any MacOutputInventoryReading, listeners: any MacOutputListenerRegistering,
                changed: @escaping @MainActor (OutputInventorySnapshot, OutputRoutingContext) -> Void) {
        self.inventory = inventory; self.listeners = listeners; self.changed = changed
    }
    isolated deinit { stop() }
    public func start(in context: OutputRoutingContext) {
        if isStarted, self.context == context { return }
        stop()
        self.context = context; isStarted = true; generation = UUID()
        refresh()
    }
    public func stop() {
        isStarted = false; generation = UUID(); context = nil; refreshScheduled = false
        for key in Array(registrations) {
            if listeners.remove(key) { registrations.remove(key); registrationGenerations.removeValue(forKey: key) }
        }
    }
    public func refresh() {
        guard isStarted, let context else { return }
        for _ in 0..<2 {
            let snapshot = inventory.readInventory()
            let essential = Self.requiredKeys(snapshot)
            let wanted = essential.union(Self.optionalKeys(snapshot))
            // Retry failed removals; obsolete callbacks are still fenced even if a driver rejects removal.
            for key in Array(registrations) where !wanted.contains(key) || registrationGenerations[key] != generation {
                if listeners.remove(key) { registrations.remove(key); registrationGenerations.removeValue(forKey: key) }
            }
            let expected = generation
            var registrationsComplete = registrations.allSatisfy { registrationGenerations[$0] == generation }
            for key in wanted.subtracting(registrations) {
                let accepted = listeners.add(key) { [weak self] in
                    Task { @MainActor [weak self] in self?.scheduleRefresh(expected: expected) }
                }
                if accepted { registrations.insert(key); registrationGenerations[key] = generation }
                else if essential.contains(key) { registrationsComplete = false }
            }
            let verified = inventory.readInventory()
            if !Self.sameEssentialFacts(snapshot, verified) { continue }
            if !registrationsComplete {
                changed(.init(revision: UUID(), isComplete: false, devices: snapshot.devices,
                              systemDefaultUID: snapshot.systemDefaultUID), context)
            } else { changed(verified, context) }
            return
        }
        changed(.init(revision: UUID(), isComplete: false, devices: [], systemDefaultUID: nil), context)
    }
    private func scheduleRefresh(expected: UUID) {
        guard isStarted, expected == generation, !refreshScheduled else { return }
        refreshScheduled = true
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, self.isStarted, self.generation == expected else { return }
            self.refreshScheduled = false
            self.refresh()
        }
    }
    private static func sameEssentialFacts(_ first: OutputInventorySnapshot, _ second: OutputInventorySnapshot) -> Bool {
        guard first.isComplete == second.isComplete, first.systemDefaultUID == second.systemDefaultUID,
              first.devices.count == second.devices.count else { return false }
        return zip(first.devices, second.devices).allSatisfy { a, b in
            a.id == b.id && a.uid == b.uid && a.isAlive == b.isAlive && a.isHidden == b.isHidden
                && a.outputChannels == b.outputChannels
        }
    }
    private static func requiredKeys(_ snapshot: OutputInventorySnapshot) -> Set<MacOutputListenerKey> {
        let system = UInt32(kAudioObjectSystemObject)
        var keys: Set<MacOutputListenerKey> = [
            .init(object: system, selector: kAudioHardwarePropertyDevices),
            .init(object: system, selector: kAudioHardwarePropertyDefaultOutputDevice)
        ]
        for device in snapshot.devices.prefix(OutputDeviceCatalog.maximumDevices) {
            guard device.id != 0 else { continue }
            // Only known facts need watches; unknown essential fields already make a row unselectable.
            if device.uid != nil { keys.insert(.init(object: device.id, selector: kAudioDevicePropertyDeviceUID)) }
            if device.isAlive != nil { keys.insert(.init(object: device.id, selector: kAudioDevicePropertyDeviceIsAlive)) }
            if device.isHidden != nil { keys.insert(.init(object: device.id, selector: kAudioDevicePropertyIsHidden)) }
            if device.outputChannels != nil {
                keys.insert(.init(object: device.id, selector: kAudioDevicePropertyStreamConfiguration,
                                  scope: kAudioObjectPropertyScopeOutput))
            }
        }
        return keys
    }
    private static func optionalKeys(_ snapshot: OutputInventorySnapshot) -> Set<MacOutputListenerKey> {
        var keys: Set<MacOutputListenerKey> = []
        for device in snapshot.devices.prefix(OutputDeviceCatalog.maximumDevices) where device.id != 0 {
            keys.insert(.init(object: device.id, selector: kAudioDevicePropertyDeviceHasChanged))
            if !device.displayName.isEmpty { keys.insert(.init(object: device.id, selector: kAudioObjectPropertyName)) }
            if device.transport != .unknown { keys.insert(.init(object: device.id, selector: kAudioDevicePropertyTransportType)) }
            if device.nominalPCMRate != nil { keys.insert(.init(object: device.id, selector: kAudioDevicePropertyNominalSampleRate)) }
            if device.measuredDevicePCMRate != nil { keys.insert(.init(object: device.id, selector: kAudioDevicePropertyActualSampleRate)) }
        }
        return keys
    }
}
#endif
