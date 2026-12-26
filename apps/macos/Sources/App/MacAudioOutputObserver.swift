import CoreAudio
import Foundation
import PlaybackKit

/// Observes the system's default media output without changing routing or hardware settings.
@MainActor
final class MacAudioOutputObserver {
    private static let systemObject = AudioObjectID(kAudioObjectSystemObject)
    private let onChange: @MainActor (EqualizerOutputIdentity) -> Void
    private var listener: AudioObjectPropertyListenerBlock?
    private var registrations: [Registration] = []
    private var selectedDevice: AudioObjectID?
    private var generation = UUID()
    private var isStarted = false
    private var lastIdentity: EqualizerOutputIdentity?

    init(onChange: @escaping @MainActor (EqualizerOutputIdentity) -> Void) {
        self.onChange = onChange
    }

    isolated deinit { stop() }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        generation = UUID()
        let expected = generation
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted, self.generation == expected else { return }
                self.refresh()
            }
        }
        listener = block
        guard register(Self.systemObject, selector: kAudioHardwarePropertyDefaultOutputDevice) else {
            stop()
            onChange(.systemDefault)
            return
        }
        _ = register(Self.systemObject, selector: kAudioHardwarePropertyDevices)
        refresh()
    }

    func stop() {
        isStarted = false
        generation = UUID()
        if let listener {
            for registration in registrations { remove(registration, listener: listener) }
        }
        registrations = []
        listener = nil
        selectedDevice = nil
        lastIdentity = nil
    }

    private func refresh() {
        guard isStarted else { return }
        // Recheck the default after reading properties; a hot-plug can race these HAL reads.
        for _ in 0..<2 {
            let device = defaultDevice()
            observe(device)
            let identity = device.map(identity(for:)) ?? .systemDefault
            guard defaultDevice() == device else { continue }
            publish(identity)
            return
        }
        publish(.systemDefault)
    }

    private func publish(_ identity: EqualizerOutputIdentity) {
        guard identity != lastIdentity else { return }
        lastIdentity = identity
        onChange(identity)
    }

    private func observe(_ device: AudioObjectID?) {
        if selectedDevice != device {
            if let listener {
                for registration in registrations where registration.object != Self.systemObject {
                    remove(registration, listener: listener)
                }
            }
            registrations.removeAll { $0.object != Self.systemObject }
            selectedDevice = device
        }
        guard let device else { return }
        for selector in [kAudioDevicePropertyDeviceUID, kAudioObjectPropertyName,
                         kAudioDevicePropertyTransportType, kAudioDevicePropertyDeviceIsAlive] {
            _ = register(device, selector: selector)
        }
    }

    private func identity(for device: AudioObjectID) -> EqualizerOutputIdentity {
        guard let alive = uint32(device, selector: kAudioDevicePropertyDeviceIsAlive), alive != 0 else { return .systemDefault }
        let category = Self.category(for: uint32(device, selector: kAudioDevicePropertyTransportType))
        guard let uid = string(device, selector: kAudioDevicePropertyDeviceUID),
              !uid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return category.map { .category($0.key, name: $0.name) } ?? .systemDefault
        }
        let name = string(device, selector: kAudioObjectPropertyName)
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let fallback = category ?? (key: "coreaudio.unknown", name: "Unspecified output type")
        return .systemIdentifier(uid, name: name ?? category?.name ?? "System output",
                                 category: fallback.key, categoryName: fallback.name)
    }

    private func defaultDevice() -> AudioObjectID? {
        guard let device = uint32(Self.systemObject, selector: kAudioHardwarePropertyDefaultOutputDevice),
              device != kAudioObjectUnknown else { return nil }
        return device
    }

    @discardableResult
    private func register(_ object: AudioObjectID, selector: AudioObjectPropertySelector) -> Bool {
        let registration = Registration(object: object, selector: selector)
        guard !registrations.contains(registration) else { return true }
        guard let listener else { return false }
        var address = registration.address
        guard AudioObjectHasProperty(object, &address),
              AudioObjectAddPropertyListenerBlock(object, &address, .main, listener) == noErr else { return false }
        registrations.append(registration)
        return true
    }

    private func remove(_ registration: Registration, listener: @escaping AudioObjectPropertyListenerBlock) {
        var address = registration.address
        _ = AudioObjectRemovePropertyListenerBlock(registration.object, &address, .main, listener)
    }

    private func uint32(_ object: AudioObjectID, selector: AudioObjectPropertySelector) -> UInt32? {
        var address = Registration(object: object, selector: selector).address
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr,
              size == MemoryLayout<UInt32>.size else { return nil }
        return value
    }

    private func string(_ object: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var address = Registration(object: object, selector: selector).address
        var retained: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &retained) == noErr,
              let retained else { return nil }
        // AudioHardwareBase.h explicitly transfers ownership for both UID and object name.
        let value = retained.takeRetainedValue()
        guard size == MemoryLayout<Unmanaged<CFString>?>.size else { return nil }
        return value as String
    }

    private struct Registration: Equatable {
        let object: AudioObjectID
        let selector: AudioObjectPropertySelector
        var address: AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                       mElement: kAudioObjectPropertyElementMain)
        }
    }

    private static func category(for transport: UInt32?) -> (key: String, name: String)? {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: ("coreaudio.built-in", "Built-in output")
        case kAudioDeviceTransportTypeUSB: ("coreaudio.usb", "USB output")
        case kAudioDeviceTransportTypeBluetooth: ("coreaudio.bluetooth", "Bluetooth output")
        case kAudioDeviceTransportTypeBluetoothLE: ("coreaudio.bluetooth-le", "Bluetooth LE output")
        case kAudioDeviceTransportTypeAirPlay: ("coreaudio.airplay", "AirPlay output")
        case kAudioDeviceTransportTypeHDMI: ("coreaudio.hdmi", "HDMI output")
        case kAudioDeviceTransportTypeDisplayPort: ("coreaudio.displayport", "DisplayPort output")
        case kAudioDeviceTransportTypeThunderbolt: ("coreaudio.thunderbolt", "Thunderbolt output")
        case kAudioDeviceTransportTypeFireWire: ("coreaudio.firewire", "FireWire output")
        case kAudioDeviceTransportTypePCI: ("coreaudio.pci", "PCI output")
        case kAudioDeviceTransportTypeAVB: ("coreaudio.avb", "AVB network output")
        case kAudioDeviceTransportTypeAggregate: ("coreaudio.aggregate", "Aggregate output")
        case kAudioDeviceTransportTypeVirtual: ("coreaudio.virtual", "Virtual output")
        case kAudioDeviceTransportTypeContinuityCaptureWired: ("coreaudio.continuity-wired", "Wired Continuity output")
        case kAudioDeviceTransportTypeContinuityCaptureWireless: ("coreaudio.continuity-wireless", "Wireless Continuity output")
        case kAudioDeviceTransportTypeRemoteScreen: ("coreaudio.remote-screen", "Remote screen output")
        case kAudioDeviceTransportTypeRemoteStreaming: ("coreaudio.remote-streaming", "Remote streaming output")
        default: nil
        }
    }
}
