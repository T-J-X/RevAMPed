#if os(macOS) || os(Linux)
#if canImport(CoreAudio)
import CoreAudio
#endif
import Foundation

/// Synchronous read-only seam used adjacent to the player's route assignment.
public protocol MacOutputInventoryReading: Sendable {
    func readInventory() -> OutputInventorySnapshot
}

/// Injectable HAL facts; nil list/default means a failed property read, zero default means absent.
public protocol MacOutputHALReading: Sendable {
    func deviceIDs() -> [UInt32]?
    func defaultOutputID() -> UInt32?
    func descriptor(for object: UInt32) -> OutputDeviceDescriptor
}

/// Bounds attempts and data volume, without claiming an atomic HAL snapshot or getter timeout.
public struct MacOutputInventoryReader: MacOutputInventoryReading {
    private let hal: any MacOutputHALReading
    #if canImport(CoreAudio)
    public init(hal: any MacOutputHALReading = NativeCoreAudioFacts()) { self.hal = hal }
    #else
    public init(hal: any MacOutputHALReading) { self.hal = hal }
    #endif
    public func readInventory() -> OutputInventorySnapshot {
        for _ in 0..<2 {
            guard let before = hal.deviceIDs(), before.count <= OutputDeviceCatalog.maximumDevices,
                  !before.contains(0), Set(before).count == before.count,
                  let defaultBefore = hal.defaultOutputID() else { break }
            let devices = before.map { hal.descriptor(for: $0) }
            guard let after = hal.deviceIDs(), let defaultAfter = hal.defaultOutputID() else { break }
            guard before == after, defaultBefore == defaultAfter else { continue }
            let uid = devices.first { $0.id == defaultBefore }?.uid
            return .init(revision: UUID(), isComplete: true, devices: devices, systemDefaultUID: uid)
        }
        return .init(revision: UUID(), isComplete: false, devices: [], systemDefaultUID: nil)
    }
}

#if canImport(CoreAudio)
/// Native metadata getters only; no HAL setters, IO, capture, process inspection or permissions.
public struct NativeCoreAudioFacts: MacOutputHALReading {
    public init() {}
    public func deviceIDs() -> [UInt32]? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = Self.address(kAudioHardwarePropertyDevices)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &bytes) == noErr,
              bytes % UInt32(MemoryLayout<AudioObjectID>.stride) == 0,
              bytes <= UInt32(OutputDeviceCatalog.maximumDevices * MemoryLayout<AudioObjectID>.stride) else { return nil }
        let capacity = bytes
        var ids = Array(repeating: AudioObjectID(0), count: Int(bytes) / MemoryLayout<AudioObjectID>.stride)
        guard !ids.isEmpty else { return [] }
        let status = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system, &address, 0, nil, &bytes, $0.baseAddress!)
        }
        guard status == noErr, bytes <= capacity,
              bytes % UInt32(MemoryLayout<AudioObjectID>.stride) == 0 else { return nil }
        return Array(ids.prefix(Int(bytes) / MemoryLayout<AudioObjectID>.stride))
    }
    public func defaultOutputID() -> UInt32? {
        scalar(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, initial: UInt32(0))
    }
    public func descriptor(for object: UInt32) -> OutputDeviceDescriptor {
        let alive: UInt32? = scalar(object, kAudioDevicePropertyDeviceIsAlive, initial: UInt32(0))
        let hidden: UInt32? = scalar(object, kAudioDevicePropertyIsHidden, initial: UInt32(0))
        let transport: UInt32? = scalar(object, kAudioDevicePropertyTransportType, initial: UInt32(0))
        let nominal: Double? = scalar(object, kAudioDevicePropertyNominalSampleRate, initial: Double(0))
        let measured: Double? = scalar(object, kAudioDevicePropertyActualSampleRate, initial: Double(0))
        return .init(id: object,
            uid: retainedString(object, kAudioDevicePropertyDeviceUID, maximumUTF16: 4_096).flatMap(OutputDeviceUID.init),
            displayName: retainedString(object, kAudioObjectPropertyName, maximumUTF16: 1_024) ?? "",
            transport: Self.transport(transport),
            isAlive: alive.flatMap { $0 == 0 ? false : ($0 == 1 ? true : nil) },
            outputChannels: outputChannels(object), isHidden: hidden.map { $0 != 0 },
            nominalPCMRate: nominal, measuredDevicePCMRate: measured)
    }
    /// A scoped metadata lookup preserves legacy profile categories beyond the frozen transport enum.
    /// Revalidate object/UID; never derive a category from a name or accessory model.
    public func currentEqualizerCategory(for device: OutputDeviceDescriptor) -> MacNativeOutputCategory? {
        guard let expected = device.uid,
              retainedString(device.id, kAudioDevicePropertyDeviceUID, maximumUTF16: 4_096)
                .flatMap(OutputDeviceUID.init) == expected else { return nil }
        let raw: UInt32? = scalar(device.id, kAudioDevicePropertyTransportType, initial: UInt32(0))
        return Self.equalizerCategory(for: raw)
    }
    /// Mirrors all current Mac observer category keys, including Continuity and remote-screen routes.
    public static func equalizerCategory(for transport: UInt32?) -> MacNativeOutputCategory {
        switch transport {
        case kAudioDeviceTransportTypeContinuityCaptureWired:
            .init(key: "coreaudio.continuity-wired", name: "Wired Continuity output")
        case kAudioDeviceTransportTypeContinuityCaptureWireless:
            .init(key: "coreaudio.continuity-wireless", name: "Wireless Continuity output")
        case kAudioDeviceTransportTypeRemoteScreen:
            .init(key: "coreaudio.remote-screen", name: "Remote screen output")
        case kAudioDeviceTransportTypeRemoteStreaming:
            .init(key: "coreaudio.remote-streaming", name: "Remote streaming output")
        default:
            .init(Self.transport(transport).macEqualizerCategory)
        }
    }
    private func scalar<Value>(_ object: UInt32, _ selector: UInt32, initial: Value) -> Value? {
        var address = Self.address(selector)
        guard AudioObjectHasProperty(object, &address) else { return nil }
        var value = initial
        var bytes = UInt32(MemoryLayout<Value>.size)
        let status = withUnsafeMutableBytes(of: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &bytes, $0.baseAddress!)
        }
        guard status == noErr, bytes == MemoryLayout<Value>.size else { return nil }
        return value
    }
    private func retainedString(_ object: UInt32, _ selector: UInt32, maximumUTF16: Int) -> String? {
        var address = Self.address(selector)
        var retained: Unmanaged<CFString>?
        var bytes = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &bytes, &retained) == noErr,
              let retained else { return nil }
        // HAL transfers ownership; consume once even when validating returned size/length fails.
        let value = retained.takeRetainedValue()
        guard bytes == MemoryLayout<Unmanaged<CFString>?>.size,
              CFStringGetLength(value) <= maximumUTF16 else { return nil }
        return value as String
    }
    private func outputChannels(_ object: UInt32) -> Int? {
        var address = Self.address(kAudioDevicePropertyStreamConfiguration, scope: kAudioObjectPropertyScopeOutput)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &bytes) == noErr,
              bytes >= MemoryLayout<UInt32>.size, bytes <= 1_048_576 else { return nil }
        let capacity = Int(bytes)
        let storage = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { storage.deallocate() }
        storage.initializeMemory(as: UInt8.self, repeating: 0, count: capacity)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &bytes, storage) == noErr,
              Int(bytes) <= capacity else { return nil }
        let header = MemoryLayout<AudioBufferList>.size - MemoryLayout<AudioBuffer>.size
        guard Int(bytes) >= header else { return nil }
        let list = storage.assumingMemoryBound(to: AudioBufferList.self)
        guard Int(list.pointee.mNumberBuffers) <= (Int(bytes) - header) / MemoryLayout<AudioBuffer>.stride else { return nil }
        var channels = 0
        for buffer in UnsafeMutableAudioBufferListPointer(list) {
            let sum = channels.addingReportingOverflow(Int(buffer.mNumberChannels))
            guard !sum.overflow else { return nil }
            channels = sum.partialValue
        }
        return channels
    }
    public static func address(_ selector: UInt32, scope: UInt32 = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private static func transport(_ value: UInt32?) -> OutputDeviceTransport {
        switch value {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeUSB: .usb
        case kAudioDeviceTransportTypeBluetooth: .bluetooth
        case kAudioDeviceTransportTypeBluetoothLE: .bluetoothLE
        case kAudioDeviceTransportTypeHDMI: .hdmi
        case kAudioDeviceTransportTypeDisplayPort: .displayPort
        case kAudioDeviceTransportTypeAirPlay: .airPlay
        case kAudioDeviceTransportTypeThunderbolt: .thunderbolt
        case kAudioDeviceTransportTypeFireWire: .fireWire
        case kAudioDeviceTransportTypePCI: .pci
        case kAudioDeviceTransportTypeAggregate: .aggregate
        case kAudioDeviceTransportTypeVirtual: .virtual
        case kAudioDeviceTransportTypeAVB: .network
        default: .unknown
        }
    }
}

#endif

/// Private local profile metadata; the UID remains in the descriptor's redacted opaque wrapper.
public struct MacNativeOutputCategory: Equatable, Sendable {
    public let key: String
    public let name: String
    public init(key: String, name: String) { self.key = key; self.name = name }
    init(_ value: (key: String, name: String)) { self.init(key: value.key, name: value.name) }
}

/// Frozen asynchronous provider interface; isolated read work does not run in an audio callback.
public struct MacNativeOutputProvider: OutputInventoryProvider {
    private let inventory: any MacOutputInventoryReading
    public init(inventory: any MacOutputInventoryReading) { self.inventory = inventory }
    @concurrent public func snapshot() async throws -> OutputInventorySnapshot {
        try Task.checkCancellation()
        let value = inventory.readInventory()
        try Task.checkCancellation()
        return value
    }
}
#endif
