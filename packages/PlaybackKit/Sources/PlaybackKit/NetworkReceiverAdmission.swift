import Foundation
import RevAMPedDomain

/// Passive identity/correlation checks. None of these values authorises source access,
/// performs a receiver effect, or proves that either local or remote audio is quiet.
enum NetworkReceiverAdmissionIssue: Error, Equatable, Sendable {
    case invalidLifetime, invalidSequence, sequenceExhausted, staleLifetime, receiverRetired
    case invalidSource, invalidQueue, queueCapacity, invalidMapping, missingOccurrence
    case unknownCapability, unsupportedCommand, invalidParameter, staleEvidence
    case staleSource, staleOccurrence, pendingCommand, uncertainCommand
    case invalidReceipt, dispatchAlreadyConsumed, receiptAlreadyConsumed, unmatchedObservation
}

enum NetworkReceiverProvider: Equatable, Sendable, CustomReflectable {
    /// An actually selected/owned route and receiver application, before a media LOAD result.
    case castApplication
    case cast(mediaSessionID: UInt64)
    case upnp(transport: NetworkReceiverUPnPInstance?, rendering: NetworkReceiverUPnPRenderingControl?)
    var customMirror: Mirror { Mirror(self, children: ["kind": kind]) }
    var kind: String { switch self { case .castApplication, .cast: "cast"; case .upnp: "upnp" } }
}

enum NetworkReceiverUPnPServiceKind: Equatable, Sendable { case avTransport, renderingControl }
enum NetworkReceiverUPnPZeroEvidence: Equatable, Sendable {
    case connectionManagerAssigned, protocolDefaultWithoutPreparation
}

/// Actual service/connection facts supplied by the protocol owner, not discovery permission.
struct NetworkReceiverUPnPInstance: Equatable, Sendable, CustomReflectable {
    let serviceID: UUID
    let kind: NetworkReceiverUPnPServiceKind
    let instanceID: UInt32
    let zeroEvidence: NetworkReceiverUPnPZeroEvidence?
    init(serviceID: UUID, kind: NetworkReceiverUPnPServiceKind, instanceID: UInt32,
         zeroEvidence: NetworkReceiverUPnPZeroEvidence? = nil) throws {
        guard instanceID != 0 || zeroEvidence != nil else { throw NetworkReceiverAdmissionIssue.invalidParameter }
        self.serviceID = serviceID; self.kind = kind; self.instanceID = instanceID; self.zeroEvidence = zeroEvidence
    }
    var customMirror: Mirror { Mirror(self, children: ["kind": "UPnP service instance evidence"]) }
}

struct NetworkReceiverUPnPRenderingControl: Equatable, Sendable, CustomReflectable {
    let instance: NetworkReceiverUPnPInstance
    let channel: String
    let advertisedChannels: Set<String>
    init(instance: NetworkReceiverUPnPInstance, channel: String, advertisedChannels: Set<String>) throws {
        guard instance.kind == .renderingControl else { throw NetworkReceiverAdmissionIssue.invalidMapping }
        guard !advertisedChannels.isEmpty, advertisedChannels.count <= 128,
              advertisedChannels.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }),
              advertisedChannels.contains(channel) else { throw NetworkReceiverAdmissionIssue.invalidParameter }
        self.instance = instance; self.channel = channel; self.advertisedChannels = advertisedChannels
    }
    var customMirror: Mirror { Mirror(self, children: ["kind": "UPnP RenderingControl channel evidence"]) }
}

/// Every identifier/epoch originates at the sole canonical producer, never this helper.
struct NetworkReceiverLifetime: Equatable, Sendable, CustomReflectable {
    let authorityID: UUID
    let receiverID: UUID
    let routeID: UUID
    let sessionID: UUID
    let epoch: UInt64
    let provider: NetworkReceiverProvider

    init(authorityID: UUID, receiverID: UUID, routeID: UUID, sessionID: UUID,
         epoch: UInt64, provider: NetworkReceiverProvider) throws {
        guard epoch > 0 else { throw NetworkReceiverAdmissionIssue.invalidLifetime }
        if case .cast(let mediaSessionID) = provider, mediaSessionID == 0 {
            throw NetworkReceiverAdmissionIssue.invalidLifetime
        }
        if case .upnp(let transport, let rendering) = provider {
            guard transport != nil || rendering != nil else { throw NetworkReceiverAdmissionIssue.invalidLifetime }
            if let transport, transport.kind != .avTransport { throw NetworkReceiverAdmissionIssue.invalidMapping }
            if let transport, let rendering, transport.serviceID == rendering.instance.serviceID {
                throw NetworkReceiverAdmissionIssue.invalidMapping
            }
        }
        self.authorityID = authorityID; self.receiverID = receiverID; self.routeID = routeID
        self.sessionID = sessionID; self.epoch = epoch; self.provider = provider
    }
    var customMirror: Mirror { Mirror(self, children: ["scope": "producer-supplied receiver lifetime"]) }
}

enum NetworkReceiverAction: String, Hashable, Sendable {
    case load, resume, seek, next, previous, pause, stop, volume
}

enum NetworkReceiverCapability: Equatable, Sendable { case unknown, unsupported, supported }

struct NetworkReceiverVolumeRange: Equatable, Sendable {
    let minimum: Double
    let maximum: Double
    init(minimum: Double, maximum: Double) throws {
        guard minimum.isFinite, maximum.isFinite, minimum <= maximum else {
            throw NetworkReceiverAdmissionIssue.invalidParameter
        }
        self.minimum = minimum; self.maximum = maximum
    }
    func contains(_ value: Double) -> Bool { value.isFinite && minimum <= value && value <= maximum }
}

/// Supplied actual provider evidence; discovery or an UPnP InstanceID is not capability proof.
struct NetworkReceiverCapabilities: Equatable, Sendable {
    let actions: Set<NetworkReceiverAction>?
    let queue: NetworkReceiverCapability
    let volume: NetworkReceiverVolumeRange?
    init(actions: Set<NetworkReceiverAction>?, queue: NetworkReceiverCapability,
         volume: NetworkReceiverVolumeRange? = nil) {
        self.actions = actions; self.queue = queue; self.volume = volume
    }
}

/// Metadata scope and process-local owner lifetime. This is never a read capability.
struct NetworkReceiverSourceOwner: Equatable, Sendable, CustomReflectable {
    let context: MusicLibraryContext
    let principal: PlexListeningPrincipal?
    let lifetimeID: UUID
    init(context: MusicLibraryContext, principal: PlexListeningPrincipal?, lifetimeID: UUID) {
        self.context = context; self.principal = principal; self.lifetimeID = lifetimeID
    }
    fileprivate func check(_ recording: ListeningRecordingReference, entry: QueueEntry) throws {
        switch (context, recording.recordingID) {
        case (.device(let library), .device(let id)):
            guard principal == nil, id.libraryID == library, entry.track.id == id.mediaID else {
                throw NetworkReceiverAdmissionIssue.invalidSource
            }
        case (.plex(let scope), .plex(let id)):
            guard let principal, id.principal == principal, scope.account == principal.personID,
                  scope.server == id.serverMachineID, scope.library == id.libraryID,
                  entry.track.id == MediaID(account: scope.account, server: scope.server, library: scope.library, key: id.recordingKey) else {
                throw NetworkReceiverAdmissionIssue.invalidSource
            }
        default: throw NetworkReceiverAdmissionIssue.invalidSource
        }
    }
    var customMirror: Mirror { Mirror(self, children: ["kind": "source-owner scope, not permission"]) }
}

struct NetworkReceiverOccurrence: Equatable, Sendable, CustomReflectable {
    let entry: QueueEntry
    let recording: ListeningRecordingReference
    let owner: NetworkReceiverSourceOwner
    var id: UUID { entry.id }
    var duration: Double? { entry.track.duration }
    init(entry: QueueEntry, recording: ListeningRecordingReference, owner: NetworkReceiverSourceOwner) throws {
        if let duration = entry.track.duration, !duration.isFinite || duration < 0 {
            throw NetworkReceiverAdmissionIssue.invalidParameter
        }
        try owner.check(recording, entry: entry)
        self.entry = entry; self.recording = recording; self.owner = owner
    }
    var customMirror: Mirror { Mirror(self, children: ["kind": "canonical occurrence identity"]) }
}

struct NetworkReceiverItemBinding: Equatable, Sendable, CustomReflectable {
    let occurrenceID: UUID
    let itemID: UInt64?
    init(occurrenceID: UUID, itemID: UInt64? = nil) throws {
        if let itemID, itemID == 0 { throw NetworkReceiverAdmissionIssue.invalidMapping }
        self.occurrenceID = occurrenceID; self.itemID = itemID
    }
    var customMirror: Mirror { Mirror(self, children: ["kind": "receiver item mapping"]) }
}

/// Ephemeral producer input, not a queue owned or persisted by the ledger.
struct NetworkReceiverSourceSnapshot: Equatable, Sendable, CustomReflectable {
    static let maximumOccurrences = 1_024
    /// Current occurrence convenience only; it does not describe every mixed queue entry.
    let context: MusicLibraryContext
    let principal: PlexListeningPrincipal?
    let lifetimeID: UUID
    let queueRevision: UUID
    let currentOccurrenceID: UUID
    let occurrences: [NetworkReceiverOccurrence]

    init(context: MusicLibraryContext, principal: PlexListeningPrincipal?, lifetimeID: UUID,
         queueRevision: UUID, currentOccurrenceID: UUID,
         occurrences: [NetworkReceiverOccurrence]) throws {
        guard occurrences.allSatisfy({ $0.owner.context == context && $0.owner.principal == principal }) else {
            throw NetworkReceiverAdmissionIssue.invalidSource
        }
        try self.init(lifetimeID: lifetimeID, queueRevision: queueRevision,
                      currentOccurrenceID: currentOccurrenceID, occurrences: occurrences)
    }

    init(lifetimeID: UUID, queueRevision: UUID, currentOccurrenceID: UUID,
         occurrences: [NetworkReceiverOccurrence]) throws {
        guard !occurrences.isEmpty else { throw NetworkReceiverAdmissionIssue.invalidQueue }
        guard occurrences.count <= Self.maximumOccurrences else { throw NetworkReceiverAdmissionIssue.queueCapacity }
        guard Set(occurrences.map(\.id)).count == occurrences.count else {
            throw NetworkReceiverAdmissionIssue.invalidQueue
        }
        guard let current = occurrences.first(where: { $0.id == currentOccurrenceID }) else {
            throw NetworkReceiverAdmissionIssue.missingOccurrence
        }
        for occurrence in occurrences {
            try occurrence.owner.check(occurrence.recording, entry: occurrence.entry)
        }
        self.lifetimeID = lifetimeID
        self.context = current.owner.context; self.principal = current.owner.principal
        self.queueRevision = queueRevision; self.currentOccurrenceID = currentOccurrenceID
        self.occurrences = occurrences
    }
    var customMirror: Mirror { Mirror(self, children: ["occurrenceCount": occurrences.count]) }
}

/// Supplied by the actual source owner after admission; construction itself grants no access.
/// The producer must recheck its real permission/retirement capability before the eventual effect.
struct NetworkReceiverMediaOffer: Equatable, Sendable, CustomReflectable {
    let occurrence: NetworkReceiverOccurrence
    let offerID: UUID
    init(occurrence: NetworkReceiverOccurrence, offerID: UUID) {
        self.occurrence = occurrence; self.offerID = offerID
    }
    var customMirror: Mirror { Mirror(self, children: ["kind": "owner-supplied structural media offer"]) }
}

struct NetworkReceiverCommandSnapshot: Equatable, Sendable, CustomReflectable {
    let lifetime: NetworkReceiverLifetime
    let isOwned: Bool
    let statusKnown: Bool
    let statusRevision: UInt64
    let capabilityRevision: UUID
    let capabilities: NetworkReceiverCapabilities
    let source: NetworkReceiverSourceSnapshot?
    let bindings: [NetworkReceiverItemBinding]
    let offers: [NetworkReceiverMediaOffer]

    init(lifetime: NetworkReceiverLifetime, isOwned: Bool, statusKnown: Bool, statusRevision: UInt64,
         capabilityRevision: UUID, capabilities: NetworkReceiverCapabilities,
         source: NetworkReceiverSourceSnapshot?, bindings: [NetworkReceiverItemBinding],
         offers: [NetworkReceiverMediaOffer] = []) throws {
        guard statusRevision > 0 else { throw NetworkReceiverAdmissionIssue.staleEvidence }
        guard bindings.count <= NetworkReceiverSourceSnapshot.maximumOccurrences else {
            throw NetworkReceiverAdmissionIssue.queueCapacity
        }
        if let source {
            guard offers.count <= 2, Set(offers.map(\.offerID)).count == offers.count,
                  Set(offers.map { $0.occurrence.id }).count == offers.count,
                  offers.isEmpty || offers[0].occurrence.id == source.currentOccurrenceID,
                  offers.allSatisfy({ offer in source.occurrences.contains(offer.occurrence) }) else {
                throw NetworkReceiverAdmissionIssue.invalidSource
            }
            let mappedIDs = bindings.map(\.occurrenceID)
            switch lifetime.provider {
            case .castApplication:
                guard bindings.isEmpty else { throw NetworkReceiverAdmissionIssue.invalidMapping }
            case .cast:
                let items = bindings.compactMap(\.itemID)
                guard items.count == bindings.count, Set(items).count == items.count else {
                    throw NetworkReceiverAdmissionIssue.invalidMapping
                }
            case .upnp:
                // InstanceID must never masquerade as a sender occurrence or queue action.
                guard bindings.allSatisfy({ $0.itemID == nil }) else {
                    throw NetworkReceiverAdmissionIssue.invalidMapping
                }
            }
            if lifetime.provider != .castApplication {
                let offeredIDs = offers.map { $0.occurrence.id }
                let expected = capabilities.queue == .supported
                    ? (mappedIDs == offeredIDs ? offeredIDs : source.occurrences.map(\.id).filter { mappedIDs.contains($0) })
                    : [source.currentOccurrenceID]
                guard mappedIDs == expected, Set(mappedIDs).count == mappedIDs.count,
                      mappedIDs.contains(source.currentOccurrenceID) else { throw NetworkReceiverAdmissionIssue.invalidMapping }
            }
        } else if !bindings.isEmpty || !offers.isEmpty { throw NetworkReceiverAdmissionIssue.invalidMapping }
        self.lifetime = lifetime; self.isOwned = isOwned; self.statusKnown = statusKnown
        self.statusRevision = statusRevision; self.capabilityRevision = capabilityRevision
        self.capabilities = capabilities; self.source = source; self.bindings = bindings; self.offers = offers
    }
    var customMirror: Mirror { Mirror(self, children: ["kind": "receiver command evidence"]) }
}

enum NetworkReceiverCommand: Equatable, Sendable {
    case load, resume, seek(Double), next(UUID), previous(UUID), pause, stop, volume(Double)
    var action: NetworkReceiverAction {
        switch self {
        case .load: .load; case .resume: .resume; case .seek: .seek; case .next: .next
        case .previous: .previous; case .pause: .pause; case .stop: .stop; case .volume: .volume
        }
    }
    var needsSource: Bool {
        switch self { case .pause, .stop, .volume: false; default: true }
    }
}

fileprivate struct NetworkReceiverSourceStamp: Equatable, Sendable {
    let snapshot: NetworkReceiverSourceSnapshot
    let offers: [NetworkReceiverMediaOffer]
}

struct NetworkReceiverCommandCapture: Equatable, Sendable, CustomReflectable, CustomStringConvertible {
    fileprivate let lifetime: NetworkReceiverLifetime
    fileprivate let statusRevision: UInt64
    fileprivate let capabilityRevision: UUID
    fileprivate let capabilities: NetworkReceiverCapabilities
    fileprivate let source: NetworkReceiverSourceStamp?
    fileprivate let selected: NetworkReceiverOccurrence?
    fileprivate let itemID: UInt64?
    fileprivate let command: NetworkReceiverCommand
    fileprivate let sequence: UInt64
    fileprivate let operationID: UUID?
    fileprivate init(lifetime: NetworkReceiverLifetime, statusRevision: UInt64,
                     capabilityRevision: UUID, capabilities: NetworkReceiverCapabilities,
                     source: NetworkReceiverSourceStamp?, selected: NetworkReceiverOccurrence?,
                     itemID: UInt64?, command: NetworkReceiverCommand, sequence: UInt64, operationID: UUID?) {
        self.lifetime = lifetime; self.statusRevision = statusRevision; self.capabilityRevision = capabilityRevision
        self.capabilities = capabilities; self.source = source; self.selected = selected; self.itemID = itemID
        self.command = command; self.sequence = sequence; self.operationID = operationID
    }
    var description: String { "NetworkReceiverCommandCapture(\(command.action.rawValue))" }
    var customMirror: Mirror { Mirror(self, children: ["command": command.action.rawValue]) }
}

enum NetworkReceiverAdmission {
    static func capture(_ command: NetworkReceiverCommand, in snapshot: NetworkReceiverCommandSnapshot,
                        sequence: UInt64, operationID: UUID? = nil) throws -> NetworkReceiverCommandCapture {
        guard snapshot.isOwned else { throw NetworkReceiverAdmissionIssue.receiverRetired }
        guard snapshot.statusKnown else { throw NetworkReceiverAdmissionIssue.staleEvidence }
        guard sequence > 0 else { throw NetworkReceiverAdmissionIssue.invalidSequence }
        guard sequence < UInt64.max else { throw NetworkReceiverAdmissionIssue.sequenceExhausted }
        guard let actions = snapshot.capabilities.actions else { throw NetworkReceiverAdmissionIssue.unknownCapability }
        guard actions.contains(command.action) else { throw NetworkReceiverAdmissionIssue.unsupportedCommand }
        switch snapshot.lifetime.provider {
        case .castApplication:
            guard command == .load || command.action == .volume else { throw NetworkReceiverAdmissionIssue.unsupportedCommand }
            if command == .load, operationID == nil { throw NetworkReceiverAdmissionIssue.invalidReceipt }
            if command == .load, snapshot.offers.count > 1, snapshot.capabilities.queue != .supported {
                throw snapshot.capabilities.queue == .unknown
                    ? NetworkReceiverAdmissionIssue.unknownCapability : NetworkReceiverAdmissionIssue.unsupportedCommand
            }
        case .upnp(let transport, let rendering):
            if command.action == .volume {
                guard rendering != nil else { throw NetworkReceiverAdmissionIssue.unknownCapability }
            } else if transport == nil { throw NetworkReceiverAdmissionIssue.unknownCapability }
        case .cast: break
        }
        var stamp: NetworkReceiverSourceStamp?
        var selected: NetworkReceiverOccurrence?
        var itemID: UInt64?
        if command.needsSource {
            guard let source = snapshot.source else { throw NetworkReceiverAdmissionIssue.staleSource }
            let target: UUID
            switch command {
            case .next(let id), .previous(let id):
                guard snapshot.capabilities.queue == .supported else {
                    throw snapshot.capabilities.queue == .unknown
                        ? NetworkReceiverAdmissionIssue.unknownCapability : NetworkReceiverAdmissionIssue.unsupportedCommand
                }
                target = id
            default: target = source.currentOccurrenceID
            }
            guard let occurrence = source.occurrences.first(where: { $0.id == target }),
                  snapshot.offers.contains(where: { $0.occurrence == occurrence }) else {
                throw NetworkReceiverAdmissionIssue.missingOccurrence
            }
            let binding = snapshot.bindings.first(where: { $0.occurrenceID == target })
            guard snapshot.lifetime.provider == .castApplication || binding != nil else {
                throw NetworkReceiverAdmissionIssue.missingOccurrence
            }
            if case .seek(let position) = command {
                guard let duration = occurrence.duration, position.isFinite, position >= 0, position <= duration else {
                    throw NetworkReceiverAdmissionIssue.invalidParameter
                }
            }
            stamp = .init(snapshot: source, offers: snapshot.offers)
            selected = occurrence; itemID = binding?.itemID
        }
        if case .volume(let value) = command {
            guard let range = snapshot.capabilities.volume else { throw NetworkReceiverAdmissionIssue.unknownCapability }
            guard range.contains(value) else { throw NetworkReceiverAdmissionIssue.invalidParameter }
        }
        return .init(lifetime: snapshot.lifetime, statusRevision: snapshot.statusRevision,
                     capabilityRevision: snapshot.capabilityRevision, capabilities: snapshot.capabilities,
                     source: stamp, selected: selected, itemID: itemID, command: command,
                     sequence: sequence, operationID: operationID)
    }

    static func check(_ capture: NetworkReceiverCommandCapture, against current: NetworkReceiverCommandSnapshot) throws {
        try check(capture, against: current, observation: false)
    }

    fileprivate static func check(_ capture: NetworkReceiverCommandCapture,
                                  against current: NetworkReceiverCommandSnapshot, observation: Bool) throws {
        guard capture.lifetime == current.lifetime else { throw NetworkReceiverAdmissionIssue.staleLifetime }
        let actual = try self.capture(capture.command, in: current, sequence: capture.sequence, operationID: capture.operationID)
        guard capture.capabilityRevision == actual.capabilityRevision, capture.capabilities == actual.capabilities,
              observation || capture.statusRevision == actual.statusRevision else { throw NetworkReceiverAdmissionIssue.staleEvidence }
        guard capture.source == actual.source else { throw NetworkReceiverAdmissionIssue.staleSource }
        guard capture.selected == actual.selected, capture.itemID == actual.itemID else {
            throw NetworkReceiverAdmissionIssue.staleOccurrence
        }
    }
}

/// An immutable, bounded provenance seal, not a producer/session/operation identity or permission.
/// A foreign ledger with identical supplied values cannot manufacture this ledger's receipt.
fileprivate final class NetworkReceiverReceiptSeal: Sendable {}

/// Receipts cannot be constructed outside this file. They still prove structural admission only.
struct NetworkReceiverCommandReceipt: Equatable, Sendable, CustomReflectable, CustomStringConvertible {
    fileprivate let capture: NetworkReceiverCommandCapture
    private let seal: NetworkReceiverReceiptSeal
    fileprivate init(_ capture: NetworkReceiverCommandCapture) {
        self.capture = capture; seal = NetworkReceiverReceiptSeal()
    }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.seal === rhs.seal && lhs.capture == rhs.capture }
    var description: String { "NetworkReceiverCommandReceipt(structural admission only)" }
    var customMirror: Mirror { Mirror(self, children: ["kind": "structural command receipt"]) }
}

enum NetworkReceiverReportedState: Equatable, Sendable {
    case loaded, playing, paused, stopped, position(Double), volume(Double), unknown
    fileprivate var isValid: Bool {
        switch self { case .position(let value), .volume(let value): value.isFinite; default: true }
    }
}

struct NetworkReceiverCommandObservation: Sendable, CustomReflectable {
    fileprivate let lifetime: NetworkReceiverLifetime
    fileprivate let sequence: UInt64
    fileprivate let operationID: UUID?
    fileprivate let statusRevision: UInt64
    fileprivate let occurrenceID: UUID?
    fileprivate let recording: ListeningRecordingReference?
    fileprivate let itemID: UInt64?
    fileprivate let state: NetworkReceiverReportedState
    init(lifetime: NetworkReceiverLifetime, sequence: UInt64, operationID: UUID? = nil, statusRevision: UInt64,
         occurrenceID: UUID? = nil, recording: ListeningRecordingReference? = nil, itemID: UInt64? = nil,
         state: NetworkReceiverReportedState) throws {
        guard sequence > 0, statusRevision > 0, state.isValid else { throw NetworkReceiverAdmissionIssue.invalidParameter }
        self.lifetime = lifetime; self.sequence = sequence; self.operationID = operationID
        self.statusRevision = statusRevision; self.occurrenceID = occurrenceID
        self.recording = recording; self.itemID = itemID; self.state = state
    }
    var customMirror: Mirror { Mirror(self, children: ["kind": "reported receiver state"]) }
}

struct NetworkReceiverPromotedItem: Equatable, Sendable, CustomReflectable {
    let offerID: UUID
    let occurrenceID: UUID
    let itemID: UInt64
    init(offerID: UUID, occurrenceID: UUID, itemID: UInt64) throws {
        guard itemID > 0 else { throw NetworkReceiverAdmissionIssue.invalidMapping }
        self.offerID = offerID; self.occurrenceID = occurrenceID; self.itemID = itemID
    }
    var customMirror: Mirror { Mirror(self, children: ["kind": "correlated initial-load item evidence"]) }
}

/// Only the real driver can supply request/application correlation and actual media-status tags.
/// Status alone, an ACK, a known title or a coincidentally matching song cannot produce these facts.
struct NetworkReceiverInitialLoadPromotion: Sendable, CustomReflectable {
    let originalLifetime: NetworkReceiverLifetime
    let mediaLifetime: NetworkReceiverLifetime
    let sequence: UInt64
    let operationID: UUID
    let statusRevision: UInt64
    let items: [NetworkReceiverPromotedItem]
    init(originalLifetime: NetworkReceiverLifetime, mediaLifetime: NetworkReceiverLifetime,
         sequence: UInt64, operationID: UUID, statusRevision: UInt64,
         items: [NetworkReceiverPromotedItem]) throws {
        guard sequence > 0, statusRevision > 0, !items.isEmpty, items.count <= 2,
              Set(items.map(\.itemID)).count == items.count,
              Set(items.map(\.offerID)).count == items.count,
              Set(items.map(\.occurrenceID)).count == items.count else { throw NetworkReceiverAdmissionIssue.invalidMapping }
        self.originalLifetime = originalLifetime; self.mediaLifetime = mediaLifetime
        self.sequence = sequence; self.operationID = operationID; self.statusRevision = statusRevision; self.items = items
    }
    var customMirror: Mirror { Mirror(self, children: ["kind": "initial-load promotion facts"]) }
}

enum NetworkReceiverCommandOutcome: Equatable, Sendable {
    case notInvoked, requestAcknowledged, matchingReportedState(NetworkReceiverReportedState)
    case uncertain, uncertainWithReportedState(NetworkReceiverReportedState)
    fileprivate var blocksNewCommands: Bool {
        switch self { case .uncertain, .uncertainWithReportedState: true; default: false }
    }
}

/// A bounded correlation ledger owned by the future existing controller, never another player.
/// It does not contain a queue, source resolver, permission token, effect closure or clock generator.
struct NetworkReceiverCommandLedger: Sendable, CustomReflectable {
    private enum Phase: Equatable, Sendable { case prepared, dispatchAdmissionConsumed, acknowledged }
    private struct Pending: Sendable { let receipt: NetworkReceiverCommandReceipt; var phase: Phase }
    private struct Consumed: Sendable {
        let receipt: NetworkReceiverCommandReceipt
        var outcome: NetworkReceiverCommandOutcome
        var observedLateState: Bool
    }
    private var lifetime: NetworkReceiverLifetime
    private var active = true
    private var highwater: UInt64 = 0
    private var pending: Pending?
    private var consumed: Consumed?
    var lastOutcome: NetworkReceiverCommandOutcome? { consumed?.outcome }
    var hasPendingCommand: Bool { pending != nil }
    var customMirror: Mirror { Mirror(self, children: ["pending": pending != nil, "active": active]) }
    init(lifetime: NetworkReceiverLifetime) { self.lifetime = lifetime }

    /// Identical active updates preserve correlation. Retired lifetimes never reactivate by equality.
    mutating func activate(_ newLifetime: NetworkReceiverLifetime) throws {
        guard newLifetime.authorityID == lifetime.authorityID else { throw NetworkReceiverAdmissionIssue.staleLifetime }
        if newLifetime == lifetime {
            guard active else { throw NetworkReceiverAdmissionIssue.receiverRetired }
            return
        }
        guard newLifetime.epoch > lifetime.epoch else { throw NetworkReceiverAdmissionIssue.staleLifetime }
        lifetime = newLifetime; active = true; highwater = 0; pending = nil; consumed = nil
    }

    mutating func retire() {
        if let pending {
            consumed = .init(receipt: pending.receipt,
                             outcome: pending.phase == .prepared ? .notInvoked : .uncertain, observedLateState: false)
        }
        pending = nil; active = false
    }

    mutating func admit(_ capture: NetworkReceiverCommandCapture,
                        current: NetworkReceiverCommandSnapshot) throws -> NetworkReceiverCommandReceipt {
        try checkLifetime(capture.lifetime)
        try NetworkReceiverAdmission.check(capture, against: current)
        guard pending == nil else { throw NetworkReceiverAdmissionIssue.pendingCommand }
        guard consumed?.outcome.blocksNewCommands != true else { throw NetworkReceiverAdmissionIssue.uncertainCommand }
        guard capture.sequence > highwater else { throw NetworkReceiverAdmissionIssue.receiptAlreadyConsumed }
        highwater = capture.sequence
        let receipt = NetworkReceiverCommandReceipt(capture)
        pending = .init(receipt: receipt, phase: .prepared)
        return receipt
    }

    /// One-shot synchronous admission immediately before the producer's real enqueue.
    /// Returning does not send anything. The producer must not await/reenter before its effect.
    mutating func consumeDispatchAdmission(_ receipt: NetworkReceiverCommandReceipt,
                                          current: NetworkReceiverCommandSnapshot) throws {
        try checkLifetime(receipt.capture.lifetime)
        guard var value = pending, value.receipt == receipt else { throw NetworkReceiverAdmissionIssue.invalidReceipt }
        guard value.phase == .prepared else { throw NetworkReceiverAdmissionIssue.dispatchAlreadyConsumed }
        try NetworkReceiverAdmission.check(receipt.capture, against: current)
        value.phase = .dispatchAdmissionConsumed; pending = value
    }

    /// Request success is not loaded/playing/stopped evidence and never consumes the pending effect.
    mutating func acknowledge(_ receipt: NetworkReceiverCommandReceipt) throws -> NetworkReceiverCommandOutcome {
        try checkLifetime(receipt.capture.lifetime)
        guard var value = pending, value.receipt == receipt else { throw NetworkReceiverAdmissionIssue.invalidReceipt }
        guard value.phase == .dispatchAdmissionConsumed else { throw NetworkReceiverAdmissionIssue.receiptAlreadyConsumed }
        value.phase = .acknowledged; pending = value
        return .requestAcknowledged
    }

    /// Cancellation/timeout after admitted dispatch cannot undo a receiver effect or make retry safe.
    @discardableResult
    mutating func abandon(_ receipt: NetworkReceiverCommandReceipt) throws -> NetworkReceiverCommandOutcome {
        try checkLifetime(receipt.capture.lifetime)
        guard let value = pending, value.receipt == receipt else { throw NetworkReceiverAdmissionIssue.invalidReceipt }
        let outcome: NetworkReceiverCommandOutcome = value.phase == .prepared ? .notInvoked : .uncertain
        consumed = .init(receipt: receipt, outcome: outcome, observedLateState: false); pending = nil
        return outcome
    }

    /// One genuine initial LOAD becomes an actual media session without resetting admission history.
    /// A correlated late status retains uncertainty; it never authorises automatic local resume.
    @discardableResult
    mutating func promoteInitialLoad(_ promotion: NetworkReceiverInitialLoadPromotion,
                                     for receipt: NetworkReceiverCommandReceipt,
                                     current: NetworkReceiverCommandSnapshot) throws -> NetworkReceiverCommandOutcome {
        let capture = receipt.capture
        try checkLifetime(capture.lifetime)
        let late = pending == nil
        if late {
            guard let consumed, consumed.receipt == receipt, consumed.outcome.blocksNewCommands,
                  !consumed.observedLateState else { throw NetworkReceiverAdmissionIssue.receiptAlreadyConsumed }
        } else {
            guard let value = pending, value.receipt == receipt, value.phase != .prepared else {
                throw NetworkReceiverAdmissionIssue.invalidReceipt
            }
        }
        guard capture.lifetime.provider == .castApplication, capture.command == .load,
              promotion.originalLifetime == capture.lifetime,
              capture.operationID == promotion.operationID, capture.sequence == promotion.sequence else {
            throw NetworkReceiverAdmissionIssue.unmatchedObservation
        }
        let media = promotion.mediaLifetime
        guard case .cast = media.provider,
              media.authorityID == capture.lifetime.authorityID, media.receiverID == capture.lifetime.receiverID,
              media.routeID == capture.lifetime.routeID, media.sessionID == capture.lifetime.sessionID,
              media.epoch == capture.lifetime.epoch, current.lifetime == media,
              promotion.statusRevision > capture.statusRevision, promotion.statusRevision == current.statusRevision else {
            throw NetworkReceiverAdmissionIssue.unmatchedObservation
        }
        let actual = try NetworkReceiverAdmission.capture(.load, in: current, sequence: capture.sequence,
                                                         operationID: capture.operationID)
        guard capture.capabilityRevision == actual.capabilityRevision, capture.capabilities == actual.capabilities,
              capture.source == actual.source, capture.selected == actual.selected,
              let offers = capture.source?.offers,
              promotion.items.map(\.offerID) == offers.map(\.offerID),
              promotion.items.map(\.occurrenceID) == offers.map({ $0.occurrence.id }),
              current.bindings.map(\.occurrenceID) == promotion.items.map(\.occurrenceID),
              current.bindings.map(\.itemID) == promotion.items.map({ Optional($0.itemID) }) else {
            throw NetworkReceiverAdmissionIssue.unmatchedObservation
        }
        let outcome: NetworkReceiverCommandOutcome = late
            ? .uncertainWithReportedState(.loaded) : .matchingReportedState(.loaded)
        lifetime = media
        consumed = .init(receipt: receipt, outcome: outcome, observedLateState: late); pending = nil
        return outcome
    }

    @discardableResult
    mutating func observe(_ observation: NetworkReceiverCommandObservation,
                         for receipt: NetworkReceiverCommandReceipt,
                         current: NetworkReceiverCommandSnapshot) throws -> NetworkReceiverCommandOutcome {
        try checkLifetime(receipt.capture.lifetime)
        let late = pending == nil
        if late {
            guard let consumed, consumed.receipt == receipt, consumed.outcome.blocksNewCommands,
                  !consumed.observedLateState else { throw NetworkReceiverAdmissionIssue.receiptAlreadyConsumed }
        } else {
            guard let value = pending, value.receipt == receipt else { throw NetworkReceiverAdmissionIssue.invalidReceipt }
            guard value.phase != .prepared else { throw NetworkReceiverAdmissionIssue.invalidReceipt }
        }
        let capture = receipt.capture
        guard capture.lifetime.provider != .castApplication || capture.command != .load else {
            // A media-free application status can never replace the correlated promotion path.
            throw NetworkReceiverAdmissionIssue.unmatchedObservation
        }
        guard observation.lifetime == capture.lifetime, observation.sequence == capture.sequence,
              observation.operationID == capture.operationID,
              observation.statusRevision > capture.statusRevision,
              observation.statusRevision == current.statusRevision else {
            throw NetworkReceiverAdmissionIssue.unmatchedObservation
        }
        try NetworkReceiverAdmission.check(capture, against: current, observation: true)
        if let selected = capture.selected {
            guard observation.occurrenceID == selected.id, observation.recording == selected.recording,
                  observation.itemID == capture.itemID else { throw NetworkReceiverAdmissionIssue.unmatchedObservation }
        } else if observation.occurrenceID != nil || observation.recording != nil || observation.itemID != nil {
            throw NetworkReceiverAdmissionIssue.unmatchedObservation
        }
        guard matches(observation.state, command: capture.command) else {
            throw NetworkReceiverAdmissionIssue.unmatchedObservation
        }
        // A late fact remains uncertain: it does not erase an ambiguous original dispatch.
        let outcome: NetworkReceiverCommandOutcome = late
            ? .uncertainWithReportedState(observation.state) : .matchingReportedState(observation.state)
        consumed = .init(receipt: receipt, outcome: outcome, observedLateState: late); pending = nil
        return outcome
    }

    private func checkLifetime(_ supplied: NetworkReceiverLifetime) throws {
        guard active else { throw NetworkReceiverAdmissionIssue.receiverRetired }
        guard supplied == lifetime else { throw NetworkReceiverAdmissionIssue.staleLifetime }
    }
    private func matches(_ state: NetworkReceiverReportedState, command: NetworkReceiverCommand) -> Bool {
        switch (command, state) {
        case (.load, .loaded), (.next, .loaded), (.previous, .loaded), (.resume, .playing),
             (.pause, .paused), (.stop, .stopped): true
        case (.seek(let expected), .position(let reported)), (.volume(let expected), .volume(let reported)):
            expected == reported
        default: false
        }
    }
}
