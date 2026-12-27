#if os(macOS) || os(Linux)
import Foundation

/// A snapshot from the sole transport owner. Source and route epochs fence retained playback intent.
public struct MacOutputPlaybackState: Equatable, Sendable {
    public let context: OutputRoutingContext?
    public let sourceGeneration: UUID
    public let routeGeneration: UUID
    public let hasPlaybackIntent: Bool
    public let isAlreadyPlaying: Bool
    public init(context: OutputRoutingContext?, sourceGeneration: UUID, routeGeneration: UUID,
                hasPlaybackIntent: Bool, isAlreadyPlaying: Bool) {
        self.context = context; self.sourceGeneration = sourceGeneration; self.routeGeneration = routeGeneration
        self.hasPlaybackIntent = hasPlaybackIntent; self.isAlreadyPlaying = isAlreadyPlaying
    }
}

/// Implement only within the existing PlaybackController; tests inject a non-audio authority.
@MainActor
public protocol MacOutputPlaybackAuthority: AnyObject {
    var macOutputPlaybackState: MacOutputPlaybackState { get }
    var macOutputConfiguredPreference: OutputDevicePreference? { get }
    func macOutputSuspendForChange()
    func macOutputAssignPreference(_ preference: OutputDevicePreference)
    func macOutputAcceptConfiguration(_ device: OutputDeviceDescriptor) -> Bool
    func macOutputRestoreExistingPlayback()
    func macOutputBlockPlayback(issue: OutputRouteIssue, in context: OutputRoutingContext)
}

/// Stateless transaction over the existing authority; it creates no player, queue, DSP or store.
public enum MacOutputRouteTransaction {
    @MainActor
    public static func configure(_ command: OutputRouteCommand, authority: any MacOutputPlaybackAuthority,
                                 inventory: any MacOutputInventoryReading) -> OutputRouteApplyResult {
        let previous = authority.macOutputPlaybackState
        guard previous.context == command.context else { return .failed }
        guard let first = resolve(command, inventory: inventory) else {
            authority.macOutputBlockPlayback(issue: .deviceMissing, in: command.context); return .failed
        }
        authority.macOutputSuspendForChange()
        let suspended = authority.macOutputPlaybackState
        guard suspended.context == command.context, suspended.sourceGeneration == previous.sourceGeneration,
              let current = resolve(command, inventory: inventory), current.id == first.id else {
            authority.macOutputBlockPlayback(issue: .deviceMissing, in: command.context); return .failed
        }
        // The last native inventory read is immediately adjacent to this per-player assignment.
        // The operating system/driver may still change asynchronously; no physical-sound claim is made.
        authority.macOutputAssignPreference(command.preference)
        guard unchanged(authority, comparedTo: suspended),
              authority.macOutputConfiguredPreference == command.preference,
              let after = resolve(command, inventory: inventory), after.id == current.id else {
            authority.macOutputBlockPlayback(issue: .configurationReadbackMismatch, in: command.context)
            return .failed
        }
        guard authority.macOutputAcceptConfiguration(after) else {
            authority.macOutputBlockPlayback(issue: .deviceMissing, in: command.context); return .failed
        }
        guard unchanged(authority, comparedTo: suspended) else { return .failed }
        if command.reason.mayRestorePriorPlayingIntent && previous.hasPlaybackIntent && previous.isAlreadyPlaying {
            authority.macOutputRestoreExistingPlayback()
        }
        // UID readback establishes configuration, never observed endpoint/link fidelity.
        return .configured(readback: command.preference)
    }

    private static func resolve(_ command: OutputRouteCommand,
                                inventory: any MacOutputInventoryReading) -> OutputDeviceDescriptor? {
        guard case .success(let device) = OutputDeviceCatalog.resolve(command.preference, in: inventory.readInventory()),
              device.uid == command.expectedDeviceUID else { return nil }
        return device
    }

    @MainActor private static func unchanged(_ authority: any MacOutputPlaybackAuthority,
                                             comparedTo expected: MacOutputPlaybackState) -> Bool {
        let now = authority.macOutputPlaybackState
        return now.context == expected.context && now.sourceGeneration == expected.sourceGeneration
            && now.routeGeneration == expected.routeGeneration
    }
}

/// Preserve the existing output-profile category keys; raw enum casing is not a saved identity.
extension OutputDeviceTransport {
    public var macEqualizerCategory: (key: String, name: String) {
        switch self {
        case .builtIn: ("coreaudio.built-in", "Built-in output")
        case .usb: ("coreaudio.usb", "USB output")
        case .bluetooth: ("coreaudio.bluetooth", "Bluetooth output")
        case .bluetoothLE: ("coreaudio.bluetooth-le", "Bluetooth LE output")
        case .hdmi: ("coreaudio.hdmi", "HDMI output")
        case .displayPort: ("coreaudio.displayport", "DisplayPort output")
        case .airPlay: ("coreaudio.airplay", "AirPlay output")
        case .thunderbolt: ("coreaudio.thunderbolt", "Thunderbolt output")
        case .fireWire: ("coreaudio.firewire", "FireWire output")
        case .pci: ("coreaudio.pci", "PCI output")
        case .aggregate: ("coreaudio.aggregate", "Aggregate output")
        case .virtual: ("coreaudio.virtual", "Virtual output")
        case .network: ("coreaudio.avb", "AVB network output")
        case .unknown: ("coreaudio.unknown", "Unspecified output type")
        }
    }
}
#endif
