#if os(macOS) || os(Linux)
import Foundation

/// Opaque, machine-local Core Audio identity. Never display, log or export its underlying value.
/// This proposal deliberately has no Codable conformance: persistence belongs to the existing settings owner.
public struct OutputDeviceUID: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let value: String

    /// Accepts a HAL-issued UID, not a friendly name, connection address or guessed accessory identifier.
    public init?(_ value: String) {
        guard value.utf8.prefix(4_097).count <= 4_096,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        self.value = value
    }

    /// Access only inside the sole player's native route adapter or private local settings boundary.
    public var privateCoreAudioValue: String { value }
    public var description: String { "[private output UID]" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
}

/// A deliberate per-app choice. System Default maps to a nil AVPlayer output-device UID.
public enum OutputDevicePreference: Hashable, Sendable {
    case systemDefault
    case device(OutputDeviceUID)
}

/// Reported connection transport is distinct from any downstream headphone codec or fidelity.
public enum OutputDeviceTransport: String, Sendable {
    case builtIn, usb, bluetooth, bluetoothLE, hdmi, displayPort, airPlay
    case thunderbolt, fireWire, pci, aggregate, virtual, network, unknown
}

/// Read-only HAL facts. Friendly names may be user-authored; never infer make/model/codec from them.
public struct OutputDeviceDescriptor: Equatable, Sendable, Identifiable {
    /// Ephemeral HAL object ID, not a persistence identity.
    public let id: UInt32
    public let uid: OutputDeviceUID?
    public let displayName: String
    public let transport: OutputDeviceTransport
    public let isAlive: Bool?
    public let outputChannels: Int?
    public let isHidden: Bool?
    /// Current nominal PCM sample rate reported by HAL, not source or wireless codec fidelity.
    public let nominalPCMRate: Double?
    /// Device-clock sample rate measured by HAL timestamps, still not a downstream wireless codec.
    public let measuredDevicePCMRate: Double?

    public init(id: UInt32, uid: OutputDeviceUID?, displayName: String, transport: OutputDeviceTransport,
                isAlive: Bool?, outputChannels: Int?, isHidden: Bool? = nil,
                nominalPCMRate: Double? = nil, measuredDevicePCMRate: Double? = nil) {
        self.id = id
        self.uid = uid
        self.displayName = displayName
        self.transport = transport
        self.isAlive = isAlive
        self.outputChannels = outputChannels
        self.isHidden = isHidden
        self.nominalPCMRate = Self.usableRate(nominalPCMRate)
        self.measuredDevicePCMRate = Self.usableRate(measuredDevicePCMRate)
    }

    private static func usableRate(_ value: Double?) -> Double? {
        value.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }
}

/// An immutable inventory from the native observer. Read failures are not empty, complete catalogs.
public struct OutputInventorySnapshot: Sendable {
    public let revision: UUID
    public let isComplete: Bool
    public let devices: [OutputDeviceDescriptor]
    /// The actual current default media-output UID, distinct from the alert/system-sound default.
    public let systemDefaultUID: OutputDeviceUID?

    public init(revision: UUID, isComplete: Bool, devices: [OutputDeviceDescriptor], systemDefaultUID: OutputDeviceUID?) {
        self.revision = revision
        self.isComplete = isComplete
        self.devices = devices
        self.systemDefaultUID = systemDefaultUID
    }
}

/// Explicit eligibility/failure facts, suitable for localized native copy outside this module.
public enum OutputRouteIssue: String, Sendable {
    case inventoryUnavailable, deviceMissing, ambiguousDeviceUID, ambiguousHardwareID
    case deviceNotAlive, livenessUnknown, outputChannelsUnknown, noOutputChannels
    case deviceHidden, visibilityUnknown, deviceUIDMissing, systemDefaultUnavailable
    case commandRejected, configurationReadbackMismatch, actualDeviceMismatch
}

/// One actual HAL row. Invalid/ambiguous devices remain inspectable without a fake selection control.
public struct OutputCatalogRow: Sendable, Identifiable {
    public let id: OutputCatalogRowID
    public let device: OutputDeviceDescriptor
    public let issue: OutputRouteIssue?
    public var isSelectable: Bool { issue == nil }
}

/// Unique within a catalog, including invalid duplicate object IDs. The duplicate ordinal is only
/// an error-row identity; it must never become a persisted route choice or resolve ambiguity.
public struct OutputCatalogRowID: Hashable, Sendable {
    public let hardwareID: UInt32
    public let duplicateOrdinal: Int
}

/// Catalog classification and target resolution use the same checks; names never identify devices.
public enum OutputDeviceCatalog {
    /// At most this many HAL objects are accepted in a single snapshot.
    public static let maximumDevices = 1_024

    /// Retains input order and reports duplicate UIDs/object IDs as ambiguous rather than merging.
    public static func rows(in snapshot: OutputInventorySnapshot) -> [OutputCatalogRow] {
        var uidCounts: [OutputDeviceUID: Int] = [:]
        var objectCounts: [UInt32: Int] = [:]
        let boundedDevices = snapshot.devices.prefix(maximumDevices)
        for device in boundedDevices {
            if let uid = device.uid { uidCounts[uid, default: 0] += 1 }
            objectCounts[device.id, default: 0] += 1
        }
        var rowCounts: [UInt32: Int] = [:]
        return boundedDevices.map { device in
            let rowID = OutputCatalogRowID(hardwareID: device.id, duplicateOrdinal: rowCounts[device.id, default: 0])
            rowCounts[device.id, default: 0] += 1
            let issue: OutputRouteIssue?
            if !snapshot.isComplete || snapshot.devices.count > maximumDevices { issue = .inventoryUnavailable }
            else if objectCounts[device.id, default: 0] != 1 { issue = .ambiguousHardwareID }
            else if let uid = device.uid, uidCounts[uid, default: 0] != 1 { issue = .ambiguousDeviceUID }
            else { issue = basicIssue(for: device) }
            return .init(id: rowID, device: device, issue: issue)
        }
    }

    /// Returns exactly one eligible physical/virtual HAL descriptor, never a guessed fallback.
    public static func resolve(_ preference: OutputDevicePreference, in snapshot: OutputInventorySnapshot) -> Result<OutputDeviceDescriptor, OutputRouteResolutionError> {
        guard snapshot.isComplete, snapshot.devices.count <= maximumDevices else { return .failure(.init(issue: .inventoryUnavailable)) }
        let uid: OutputDeviceUID
        switch preference {
        case .systemDefault:
            guard let defaultUID = snapshot.systemDefaultUID else { return .failure(.init(issue: .systemDefaultUnavailable)) }
            uid = defaultUID
        case .device(let chosenUID): uid = chosenUID
        }
        let matches = rows(in: snapshot).filter { $0.device.uid == uid }
        guard !matches.isEmpty else { return .failure(.init(issue: .deviceMissing)) }
        guard matches.count == 1 else { return .failure(.init(issue: .ambiguousDeviceUID)) }
        if let issue = matches[0].issue { return .failure(.init(issue: issue)) }
        return .success(matches[0].device)
    }

    private static func basicIssue(for device: OutputDeviceDescriptor) -> OutputRouteIssue? {
        guard device.id != 0 else { return .ambiguousHardwareID }
        guard device.uid != nil else { return .deviceUIDMissing }
        guard let alive = device.isAlive else { return .livenessUnknown }
        guard alive else { return .deviceNotAlive }
        guard let hidden = device.isHidden else { return .visibilityUnknown }
        guard !hidden else { return .deviceHidden }
        guard let channels = device.outputChannels else { return .outputChannelsUnknown }
        guard channels > 0 else { return .noOutputChannels }
        return nil
    }
}

/// A typed resolution failure never contains raw UID, accessory name or native error text.
public struct OutputRouteResolutionError: Error, Sendable {
    public let issue: OutputRouteIssue
}

/// Ephemeral account/profile/player-authority epoch. Old contexts cannot configure a newer context.
public struct OutputRoutingContext: Hashable, Sendable {
    public let epoch: UUID
    public init(epoch: UUID) { self.epoch = epoch }
}

/// Resume permission distinguishes deliberate switching from launch, reconnect and retry.
public enum OutputRouteCommandReason: String, Sendable {
    case userSelection, launch, reconnect, retry, inventoryChange
    public var mayRestorePriorPlayingIntent: Bool { self == .userSelection }
}

/// Lifecycle/recovery refreshes cannot impersonate an explicit user selection.
public enum OutputRouteRefreshReason: String, Sendable {
    case launch, reconnect, retry
    fileprivate var commandReason: OutputRouteCommandReason {
        switch self {
        case .launch: .launch
        case .reconnect: .reconnect
        case .retry: .retry
        }
    }
}

/// One command for the sole playback authority; there is no API for changing global HAL defaults/rates.
public struct OutputRouteCommand: Sendable {
    public let id: UUID
    public let context: OutputRoutingContext
    public let inventoryRevision: UUID
    public let preference: OutputDevicePreference
    public let expectedDeviceUID: OutputDeviceUID
    public let reason: OutputRouteCommandReason
}

/// A live unique output plus current assignment/readback confirms native configuration only.
/// It may preserve prior playing intent for a user switch; it never proves physical endpoint fidelity.
/// Optional observed-device facts must come from the existing authority, not just the property getter.
public enum OutputRouteApplyResult: Sendable {
    case configured(readback: OutputDevicePreference)
    case deviceConfirmed(readback: OutputDevicePreference, observedUID: OutputDeviceUID)
    case failed
}

/// Native inventory seam: reads/observes HAL only; no route changes, capture, playback or permissions prompts.
public protocol OutputInventoryProvider: Sendable {
    func snapshot() async throws -> OutputInventorySnapshot
}

/// Implement only on the already existing single playback authority or its thin injected adapter.
@MainActor
public protocol OutputRouteTransport: AnyObject {
    /// Synchronous to prevent async stale setters. Capture prior playing intent before quiescing;
    /// validate command context/live unique output immediately before assignment and its readback.
    /// Failed/mismatched transitions remain paused. A current userSelection command may restore
    /// prior playing intent after accepted valid native configuration; paused users and all other
    /// reasons must never autoplay. This configuration fact is not physical/link quality evidence.
    /// Preserve queue/playhead; no dummy sound/IO is used to confirm the selection.
    func configureOutput(_ command: OutputRouteCommand) -> OutputRouteApplyResult
    /// Pause for reported unavailability/ambiguity; never clear desired preference or enqueue a fallback.
    func pauseForOutputSafety(issue: OutputRouteIssue, context: OutputRoutingContext)
}

/// Presentation is explicit about requested configuration versus observed actual device facts.
public enum OutputRoutingStatus: Sendable {
    case idle, resolving
    case unavailable(OutputRouteIssue)
    case configurationAccepted(OutputDeviceDescriptor)
    case deviceConfirmed(OutputDeviceDescriptor)
    case failed(OutputRouteIssue)
}

/// Rejection before intent commit, or retirement observed after an already accepted commit.
public enum OutputRouteSelectionRejection: Sendable, Equatable {
    case admissionDenied, cancelled, superseded, contextChanged
}

/// A synchronous intent commit is distinct from native configuration and physical output.
public struct OutputRouteSelectionReceipt: Sendable {
    public let id: UUID
    public let context: OutputRoutingContext
    public let preference: OutputDevicePreference
    /// Nil when synchronous callback reentry retired this command before status publication.
    public let status: OutputRoutingStatus?
    /// The actual transport return, including a return whose publication was subsequently retired.
    public let configurationResult: OutputRouteApplyResult?
    /// A cached result never implies a fresh native setter or a verified audio destination.
    public let usedCachedConfiguration: Bool
    public let interruption: OutputRouteSelectionRejection?
    public var isCurrent: Bool { interruption == nil }
}

/// Rejected reads have no intent, persistence, transport or safety-pause effects.
/// Committed intent is not rolled back when a later synchronous callback retires the command.
public enum OutputRouteSelectionResult: Sendable {
    case rejected(OutputRouteSelectionRejection)
    case committed(OutputRouteSelectionReceipt)
}

/// Ephemeral selection presentation/command policy, not a second player, queue, DSP or persisted settings authority.
/// Host ownership remains MainActor; large/native HAL reads belong in the injected provider.
@MainActor
public final class OutputRoutingCoordinator {
    public private(set) var desired: OutputDevicePreference
    public private(set) var status: OutputRoutingStatus = .idle {
        didSet {
            // Overlapping retries can supersede each other while both display .resolving.
            if case .resolving = status { return }
            settledStatus = status
        }
    }
    private var settledStatus: OutputRoutingStatus = .idle
    public private(set) var inventory: OutputInventorySnapshot?
    public private(set) var context: OutputRoutingContext
    private let provider: any OutputInventoryProvider
    private let transport: any OutputRouteTransport
    private var generation = UUID()
    private var confirmedUID: OutputDeviceUID?
    private var configuredUID: OutputDeviceUID?
    private var configuredHardwareID: UInt32?
    private var configuredPreference: OutputDevicePreference?

    public init(context: OutputRoutingContext, desired: OutputDevicePreference = .systemDefault,
                provider: any OutputInventoryProvider, transport: any OutputRouteTransport) {
        self.context = context
        self.desired = desired
        self.provider = provider
        self.transport = transport
    }

    /// An explicit person action may preserve already-playing intent after current, valid native configuration.
    public func select(_ preference: OutputDevicePreference, in expectedContext: OutputRoutingContext) async {
        guard context == expectedContext, !Task.isCancelled else { return }
        commitPreference(preference)
        await resolve(reason: .userSelection, in: expectedContext)
    }

    private func commitPreference(_ preference: OutputDevicePreference) {
        // A committed choice can be interrupted before configuration. Keep the actual
        // device cache, but never present the old status as acceptance of a new choice.
        if desired != preference { status = .idle }
        desired = preference
    }

    /// Resolve first, then synchronously admit and commit an explicit choice through the existing
    /// settings owner. Admission must inspect the real current picker/source lifetime. Persistence
    /// invocation is not a disk durability proof. No await splits admission and intent commit.
    /// Existing consumers retain the original select overload and its original behavior.
    public func select(_ preference: OutputDevicePreference, in expectedContext: OutputRoutingContext,
                       admission: @MainActor () -> Bool,
                       persist: @MainActor (OutputDevicePreference) -> Void) async -> OutputRouteSelectionResult {
        let entryGeneration = generation
        if let refusal = selectionRejection(token: entryGeneration, expectedContext: expectedContext, admission: admission) {
            return .rejected(refusal)
        }
        let token = UUID()
        generation = token
        let snapshot: OutputInventorySnapshot?
        do { snapshot = try await provider.snapshot() }
        catch { snapshot = nil }
        if let refusal = selectionRejection(token: token, expectedContext: expectedContext, admission: admission) {
            return .rejected(refusal)
        }

        // This is the accepted-intent boundary. Callback reentry may retire subsequent effects,
        // but must not turn an already committed choice into a claimed zero-effect rejection.
        commitPreference(preference)
        persist(preference)
        var nativeResult: OutputRouteApplyResult?
        var cached = false
        func receipt(_ interruption: OutputRouteSelectionRejection? = nil) -> OutputRouteSelectionResult {
            .committed(.init(id: token, context: expectedContext, preference: preference,
                             status: interruption == nil ? status : nil,
                             configurationResult: nativeResult, usedCachedConfiguration: cached,
                             interruption: interruption))
        }
        func refusal() -> OutputRouteSelectionRejection? {
            selectionRejection(token: token, expectedContext: expectedContext, admission: admission)
        }
        if let rejected = refusal() { return receipt(rejected) }
        guard let snapshot else {
            clearSelectionConfiguration()
            status = .unavailable(.inventoryUnavailable)
            transport.pauseForOutputSafety(issue: .inventoryUnavailable, context: expectedContext)
            return receipt(refusal())
        }
        inventory = snapshot
        let device: OutputDeviceDescriptor
        switch OutputDeviceCatalog.resolve(preference, in: snapshot) {
        case .failure(let error):
            clearSelectionConfiguration()
            status = .unavailable(error.issue)
            transport.pauseForOutputSafety(issue: error.issue, context: expectedContext)
            return receipt(refusal())
        case .success(let resolved): device = resolved
        }
        guard let uid = device.uid else { return receipt() }
        if configuredPreference == preference, configuredUID == uid, configuredHardwareID == device.id {
            cached = true
            status = confirmedUID == uid ? .deviceConfirmed(device) : .configurationAccepted(device)
            return receipt()
        }
        clearSelectionConfiguration()
        let command = OutputRouteCommand(id: token, context: expectedContext, inventoryRevision: snapshot.revision,
                                         preference: preference, expectedDeviceUID: uid, reason: .userSelection)
        nativeResult = transport.configureOutput(command)
        if let rejected = refusal() { return receipt(rejected) }
        let issue: OutputRouteIssue?
        switch nativeResult {
        case .failed: issue = .commandRejected
        case .configured(let readback):
            if readback != preference { issue = .configurationReadbackMismatch }
            else {
                configuredPreference = readback
                configuredUID = uid
                configuredHardwareID = device.id
                status = .configurationAccepted(device)
                issue = nil
            }
        case .deviceConfirmed(let readback, let observedUID):
            if readback != preference { issue = .configurationReadbackMismatch }
            else if observedUID != uid { issue = .actualDeviceMismatch }
            else {
                configuredPreference = readback
                configuredUID = uid
                configuredHardwareID = device.id
                confirmedUID = uid
                status = .deviceConfirmed(device)
                issue = nil
            }
        case nil: issue = .commandRejected
        }
        if let issue {
            status = .failed(issue)
            transport.pauseForOutputSafety(issue: issue, context: expectedContext)
            return receipt(refusal())
        }
        return receipt()
    }

    private func selectionRejection(token: UUID, expectedContext: OutputRoutingContext,
                                    admission: @MainActor () -> Bool) -> OutputRouteSelectionRejection? {
        func stale() -> OutputRouteSelectionRejection? {
            if Task.isCancelled { return .cancelled }
            if context != expectedContext { return .contextChanged }
            if generation != token { return .superseded }
            return nil
        }
        if let rejection = stale() { return rejection }
        let admitted = admission()
        if let rejection = stale() { return rejection }
        return admitted ? nil : .admissionDenied
    }

    private func clearSelectionConfiguration() {
        confirmedUID = nil
        configuredUID = nil
        configuredHardwareID = nil
        configuredPreference = nil
    }

    /// Synchronously retires older inventory-resolution requests under the current authority context.
    /// True means context matched and the request generation advanced, not that a read existed.
    /// Preserves desired/status/inventory/configuration/confirmation; invokes no persistence/transport.
    /// Existing provider work may finish, but its older success/error cannot publish control effects.
    /// A retained .resolving is historical published state until a subsequent admitted operation.
    @discardableResult
    public func retirePendingInventoryResolution(in expectedContext: OutputRoutingContext) -> Bool {
        guard context == expectedContext else { return false }
        generation = UUID()
        return true
    }

    /// Invalidates an exact cached HAL instance only when the provided complete inventory proves
    /// that instance missing/dead. This is not evidence about an unknown AirPlay receiver.
    /// Caller owns actual snapshot provenance and current-source/unknown-audio admission.
    /// True clears cached configuration/confirmation and retires reads, preserving desired/context
    /// and published inventory; caller may then invoke its existing safety pause synchronously.
    /// This method never sets a route, persists a choice, pauses or restores playback intent.
    @discardableResult
    public func retireCachedConfigurationForConfirmedLocalDeviceLoss(
        expectedUID: OutputDeviceUID, expectedHardwareID: UInt32,
        observedInventory: OutputInventorySnapshot, issue: OutputRouteIssue,
        in expectedContext: OutputRoutingContext
    ) -> Bool {
        guard context == expectedContext, configuredUID == expectedUID,
              configuredHardwareID == expectedHardwareID, configuredPreference != nil,
              observedInventory.isComplete,
              observedInventory.devices.count <= OutputDeviceCatalog.maximumDevices else { return false }
        let cachedRows = OutputDeviceCatalog.rows(in: observedInventory).filter {
            $0.device.id == expectedHardwareID
        }
        guard cachedRows.count <= 1 else { return false }
        if let cachedRow = cachedRows.first {
            // Complete enumeration does not imply a successful UID/eligibility read for this row.
            guard cachedRow.device.uid != nil,
                  cachedRow.issue == nil || cachedRow.issue == .deviceNotAlive else { return false }
            // A different known identity is proof of reuse only if its current row is eligible.
            if cachedRow.device.uid != expectedUID, cachedRow.issue != nil { return false }
        }
        let observedIssue: OutputRouteIssue
        switch OutputDeviceCatalog.resolve(.device(expectedUID), in: observedInventory) {
        case .failure(let failure):
            guard failure.issue == .deviceMissing || failure.issue == .deviceNotAlive else { return false }
            if failure.issue == .deviceNotAlive {
                guard let cachedRow = cachedRows.first, cachedRow.device.uid == expectedUID,
                      cachedRow.issue == .deviceNotAlive else { return false }
            }
            observedIssue = failure.issue
        case .success(let device):
            guard device.id != expectedHardwareID else { return false }
            observedIssue = .deviceMissing // Stable UID reused for a new HAL object is not the cached instance.
        }
        guard issue == observedIssue else { return false }
        generation = UUID()
        clearSelectionConfiguration()
        status = .unavailable(observedIssue)
        return true
    }

    /// Recovery/lifecycle calls cannot restore playback intent. Use select for an explicit user choice.
    public func refresh(reason: OutputRouteRefreshReason = .retry, in expectedContext: OutputRoutingContext) async {
        await resolve(reason: reason.commandReason, in: expectedContext)
    }

    private func resolve(reason: OutputRouteCommandReason, in expectedContext: OutputRoutingContext) async {
        guard context == expectedContext, !Task.isCancelled else { return }
        let token = UUID()
        generation = token
        status = .resolving
        let snapshot = try? await provider.snapshot()
        guard generation == token, context == expectedContext else { return }
        // A cancelled read can return a snapshot or throw. Neither proves device loss.
        guard !Task.isCancelled else {
            status = settledStatus
            return
        }
        guard let snapshot else {
            clearSelectionConfiguration()
            status = .unavailable(.inventoryUnavailable)
            transport.pauseForOutputSafety(issue: .inventoryUnavailable, context: context)
            return
        }
        inventory = snapshot
        apply(snapshot, reason: reason, token: token)
    }

    /// An observer delivers a fresh snapshot under the current authority context. Never auto-resume on hot-plug.
    public func inventoryChanged(_ snapshot: OutputInventorySnapshot, in expectedContext: OutputRoutingContext) {
        guard context == expectedContext else { return }
        let token = UUID()
        generation = token
        inventory = snapshot
        apply(snapshot, reason: .inventoryChange, token: token)
    }

    /// Account/profile/player-authority replacement invalidates outstanding reads and all confirmed facts.
    /// Desired hardware selection comes from the existing settings owner, not from an old person's state.
    public func replaceContext(_ newContext: OutputRoutingContext, desired newDesired: OutputDevicePreference = .systemDefault) {
        generation = UUID()
        context = newContext
        desired = newDesired
        status = .idle
        inventory = nil
        confirmedUID = nil
        configuredUID = nil
        configuredHardwareID = nil
        configuredPreference = nil
    }

    private func apply(_ snapshot: OutputInventorySnapshot, reason: OutputRouteCommandReason, token: UUID) {
        let device: OutputDeviceDescriptor
        switch OutputDeviceCatalog.resolve(desired, in: snapshot) {
        case .failure(let error):
            confirmedUID = nil
            configuredUID = nil
            configuredHardwareID = nil
            status = .unavailable(error.issue)
            transport.pauseForOutputSafety(issue: error.issue, context: context)
            return
        case .success(let resolved): device = resolved
        }
        guard let uid = device.uid else { return }
        if configuredPreference == desired, configuredUID == uid, configuredHardwareID == device.id {
            status = confirmedUID == uid ? .deviceConfirmed(device) : .configurationAccepted(device)
            return
        }
        confirmedUID = nil
        configuredUID = nil
        configuredHardwareID = nil
        let command = OutputRouteCommand(id: token, context: context, inventoryRevision: snapshot.revision,
                                         preference: desired, expectedDeviceUID: uid, reason: reason)
        let result = transport.configureOutput(command)
        guard generation == token, context == command.context, desired == command.preference else { return }
        switch result {
        case .failed:
            status = .failed(.commandRejected)
            transport.pauseForOutputSafety(issue: .commandRejected, context: context)
        case .configured(let readback):
            guard readback == command.preference else { reject(.configurationReadbackMismatch); return }
            configuredPreference = readback
            configuredUID = uid
            configuredHardwareID = device.id
            status = .configurationAccepted(device)
        case .deviceConfirmed(let readback, let observedUID):
            guard readback == command.preference else { reject(.configurationReadbackMismatch); return }
            guard observedUID == uid else { reject(.actualDeviceMismatch); return }
            configuredPreference = readback
            configuredUID = uid
            configuredHardwareID = device.id
            confirmedUID = uid
            status = .deviceConfirmed(device)
        }
    }

    private func reject(_ issue: OutputRouteIssue) {
        status = .failed(issue)
        transport.pauseForOutputSafety(issue: issue, context: context)
    }
}
#endif
