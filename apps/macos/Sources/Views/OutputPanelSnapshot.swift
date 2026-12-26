import PlaybackKit
import Foundation

/// A coherent, ephemeral capture of the existing route coordinator. The native facade publishes
/// this value after route events; neither this value nor its views owns settings, routing or playback.
public struct OutputPanelSnapshot: Sendable {
    public let context: OutputRoutingContext
    public let desired: OutputDevicePreference
    public let status: OutputRoutingStatus
    public let rows: [OutputPanelDevice]
    public let defaultDevice: OutputPanelDevice?
    public let configuredDevice: OutputPanelDevice?
    public let requestedDevice: OutputPanelDevice?
    public let isComplete: Bool

    @MainActor
    public init(capturing coordinator: OutputRoutingCoordinator) {
        context = coordinator.context
        desired = coordinator.desired
        status = coordinator.status
        let inventory = coordinator.inventory
        isComplete = inventory.map { $0.isComplete && $0.devices.count <= OutputDeviceCatalog.maximumDevices } ?? false
        // The inventory's ambiguity checks inspect the whole bounded input before view projection.
        // No friendly name, row ordinal or ephemeral object ID becomes a choice identity.
        rows = inventory.map {
            OutputDeviceCatalog.rows(in: $0)
                .prefix(OutputDeviceCatalog.maximumDevices)
                .filter { $0.device.outputChannels != 0 && $0.device.isHidden != true }
                .map { OutputPanelDevice(row: $0, desired: coordinator.desired) }
        } ?? []
        defaultDevice = inventory.flatMap { snapshot in
            guard case .success(let device) = OutputDeviceCatalog.resolve(.systemDefault, in: snapshot),
                  let row = OutputDeviceCatalog.rows(in: snapshot).first(where: { $0.device.id == device.id })
            else { return nil }
            return OutputPanelDevice(row: row, desired: coordinator.desired)
        }
        switch status {
        case .configurationAccepted(let device), .deviceConfirmed(let device):
            configuredDevice = OutputPanelDevice(configured: device, desired: coordinator.desired)
        default: configuredDevice = nil
        }
        if case .device(let uid) = desired {
            let matches = rows.filter { $0.uid == uid }
            // Eligibility comes from the complete catalog, before hidden/input-only row filtering.
            // A duplicate outside the visible rows must not give an arbitrary device a route name.
            requestedDevice = matches.count == 1 && matches[0].isSelectable ? matches[0] : nil
        } else { requestedDevice = defaultDevice }
    }

    public var followsSystemDefault: Bool { desired == .systemDefault }
    public var isResolving: Bool { if case .resolving = status { true } else { false } }
}

/// Bounded display fields, with the real private UID retained only for explicit routing callbacks.
public struct OutputPanelDevice: Sendable, Identifiable {
    public let id: OutputCatalogRowID
    public let uid: OutputDeviceUID?
    public let displayName: String
    public let transport: OutputDeviceTransport
    public let channels: Int?
    public let nominalPCMRate: Double?
    public let measuredDevicePCMRate: Double?
    public let issue: OutputRouteIssue?
    public let isRequested: Bool

    public var preference: OutputDevicePreference? { uid.map(OutputDevicePreference.device) }
    public var isSelectable: Bool { issue == nil && uid != nil }

    fileprivate init(row: OutputCatalogRow, desired: OutputDevicePreference) {
        id = row.id
        uid = row.device.uid
        displayName = Self.boundedName(row.device.displayName)
        transport = row.device.transport
        channels = row.device.outputChannels
        nominalPCMRate = row.device.nominalPCMRate
        measuredDevicePCMRate = row.device.measuredDevicePCMRate
        issue = row.issue
        isRequested = row.issue == nil && (row.device.uid.map { desired == .device($0) } ?? false)
    }

    private init(id: OutputCatalogRowID, descriptor: OutputDeviceDescriptor,
                 desired: OutputDevicePreference) {
        self.id = id
        uid = descriptor.uid
        displayName = Self.boundedName(descriptor.displayName)
        transport = descriptor.transport
        channels = descriptor.outputChannels
        nominalPCMRate = descriptor.nominalPCMRate
        measuredDevicePCMRate = descriptor.measuredDevicePCMRate
        issue = nil
        isRequested = descriptor.uid.map { desired == .device($0) } ?? false
    }

    fileprivate init(configured descriptor: OutputDeviceDescriptor, desired: OutputDevicePreference) {
        // Build identity through the catalog instead of exposing raw HAL IDs in display text.
        let single = OutputInventorySnapshot(revision: UUID(), isComplete: true,
                                             devices: [descriptor], systemDefaultUID: descriptor.uid)
        let row = OutputDeviceCatalog.rows(in: single)[0]
        self.init(id: row.id, descriptor: descriptor, desired: desired)
    }

    private static func boundedName(_ name: String) -> String {
        // Bound admission before whitespace normalization, including arbitrarily long combining runs.
        let scalars = name.unicodeScalars.prefix(512).map { scalar -> UnicodeScalar in
            CharacterSet.controlCharacters.contains(scalar) ? " " : scalar
        }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
