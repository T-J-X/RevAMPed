#if os(macOS) || os(Linux)
#if canImport(AVKit)
import AVKit
#endif
import Foundation
import RevAMPedDomain

/// An owner-issued attachment to one exact picker, authorized source scope, route and mount.
/// No public initializer, Codable conformance, player or media address is exposed.
public struct SystemAirPlayPickerReceipt: Hashable, Sendable {
    let authorityID: UUID
    let attachmentID: UUID
    let pickerIdentity: ObjectIdentifier
    /// Existing item/source preparation generation is audit only; same-scope Next/EOF is allowed.
    let sourceGenerationID: UUID
    let routeGenerationID: UUID
    let occurrenceID: UUID?
    let recordingID: MediaID?
    public let context: OutputRoutingContext
    public let mountID: UUID
    fileprivate let binding: SystemAirPlayAttachment

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.authorityID == rhs.authorityID && lhs.attachmentID == rhs.attachmentID
    }
    public func hash(into hasher: inout Hasher) { hasher.combine(authorityID); hasher.combine(attachmentID) }
}

/// An owner-issued presentation within an exact attachment; closing is not route confirmation.
public struct SystemAirPlayPickerPresentationReceipt: Hashable, Sendable {
    let authorityID: UUID
    let attachmentID: UUID
    let pickerIdentity: ObjectIdentifier
    let presentationID: UUID
    public let context: OutputRoutingContext
    public let mountID: UUID
    public let admission: SystemAirPlayPickerPresentationAdmission
    fileprivate let observation: SystemAirPlayObservation

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.authorityID == rhs.authorityID && lhs.presentationID == rhs.presentationID
    }
    public func hash(into hasher: inout Hasher) { hasher.combine(authorityID); hasher.combine(presentationID) }
}

/// A reason for refusing attachment, without raw device identifiers or native error strings.
public enum SystemAirPlayPickerBindingIssue: Hashable, Sendable {
    case staleContext
    case outputUnavailable
    case pinnedOutputRequiresExplicitChange
    case anotherPresentationOpen
    case retiredPresentationAwaitingEnd
    case bindingCapacityReached
}

/// Only an attached receipt permits a delegate to submit lifecycle events to the authority.
public enum SystemAirPlayPickerAttachmentResult: Sendable {
    case attached(SystemAirPlayPickerReceipt)
    case rejected(SystemAirPlayPickerBindingIssue)
}

/// Native presentation can be observed even when source/player admission is refused.
public enum SystemAirPlayPickerPresentationAdmission: Hashable, Sendable {
    case admitted
    case rejected(SystemAirPlayPickerBindingIssue)
}

/// Presentation lifetime, not selected-destination, external-audio or audible-success evidence.
public enum SystemAirPlayPickerPresentationState: Equatable, Sendable {
    case idle
    case presenting
    case retiredAwaitingEnd
}

#if canImport(AVKit)
/// Capability implemented only by the existing PlaybackController.
/// Synchronous MainActor operations cannot cross an await between admission and binding.
/// No mutable player, media address or route setter escapes this capability.
@MainActor
public protocol SystemAirPlayPickerBinding: AnyObject {
    /// Allows the existing route owner to serialize explicit Core Audio changes with popovers.
    var systemAirPlayPickerPresentationState: SystemAirPlayPickerPresentationState { get }
    /// A picker may have changed system audio; closing it and HAL metadata do not identify audio.
    /// Only a deliberate accepted output configuration clears this separate uncertainty.
    var systemAirPlayAudioDestinationUnverified: Bool { get }

    /// Must assign only the authority's private player after exact current-context admission.
    /// Requires accepted System Default and authorized library/source context; never changes UID.
    /// Item/occurrence may be absent: selecting output must not require starting music.
    /// Empty-player destination availability is a native qualification gate, not proved by this shape.
    /// Bind the player/session, not its item. Same-scope item/Next/EOF changes never retire admission.
    func attachSystemAirPlayPicker(
        _ picker: AVRoutePickerView,
        expectedContext: OutputRoutingContext,
        mountID: UUID
    ) -> SystemAirPlayPickerAttachmentResult

    /// Pair exact picker identity and attachment receipt; an old detach cannot erase a newer bind.
    /// A retired open presentation retains only a bounded tombstone, never the player or source.
    func detachSystemAirPlayPicker(
        _ picker: AVRoutePickerView,
        receipt: SystemAirPlayPickerReceipt
    )

    /// Called for every willBegin, including retired attachments. Always pairs native lifetime.
    /// A live facade mismatch first retires the attachment; it must still forward observation.
    /// Rejected admission still returns a token for didEnd; this cannot veto/dismiss the popover.
    /// Presentation does not pause, veto same-scope queue progression, or resolve/restart media.
    func beginSystemAirPlayPickerPresentation(
        _ picker: AVRoutePickerView,
        receipt: SystemAirPlayPickerReceipt
    ) -> SystemAirPlayPickerPresentationReceipt

    /// Consumes exactly one matching end; true admits lifecycle completion only.
    /// No seek, source resolution, playback restart or audio-route confirmation may follow from true.
    /// Matching rejected/retired ends consume their observations even when returning false.
    /// They cannot mutate a newer binding's facts or manufacture current-source admission.
    func endSystemAirPlayPickerPresentation(
        _ picker: AVRoutePickerView,
        receipt: SystemAirPlayPickerReceipt,
        presentation: SystemAirPlayPickerPresentationReceipt
    ) -> Bool
}

#endif

/// Receipt-held identity proof; the native picker and its player are never retained here.
@MainActor
fileprivate final class SystemAirPlayAttachment {
    let authorityID: UUID
    let id = UUID()
    weak var picker: AnyObject?
    let pickerIdentity: ObjectIdentifier
    let context: OutputRoutingContext
    let routeGeneration: UUID
    let mountID: UUID
    var retired = false
    weak var currentObservation: SystemAirPlayObservation?

    init(authorityID: UUID, picker: AnyObject, context: OutputRoutingContext,
         routeGeneration: UUID, mountID: UUID) {
        self.authorityID = authorityID; self.picker = picker
        pickerIdentity = ObjectIdentifier(picker); self.context = context
        self.routeGeneration = routeGeneration; self.mountID = mountID
    }
}

/// An overflow token owns its one-shot end proof; the authority stores only a finite counter.
@MainActor
fileprivate final class SystemAirPlayObservation {
    let authorityID: UUID
    let id = UUID()
    let attachment: SystemAirPlayAttachment
    let admission: SystemAirPlayPickerPresentationAdmission
    let tracked: Bool
    let countsOverflow: Bool
    var ended = false

    init(authorityID: UUID, attachment: SystemAirPlayAttachment,
         admission: SystemAirPlayPickerPresentationAdmission, tracked: Bool, countsOverflow: Bool = false) {
        self.authorityID = authorityID; self.attachment = attachment
        self.admission = admission; self.tracked = tracked
        self.countsOverflow = countsOverflow
    }
    var receipt: SystemAirPlayPickerPresentationReceipt {
        .init(authorityID: authorityID, attachmentID: attachment.id,
              pickerIdentity: attachment.pickerIdentity, presentationID: id,
              context: attachment.context, mountID: attachment.mountID,
              admission: admission, observation: self)
    }
}

/// Actual production state machine, with only the existing picker.player assignment injected.
/// The native bridge supplies weak-self property access; CPU tests supply inert picker objects.
@MainActor
final class SystemAirPlayPickerLedger {
    private let authorityID = UUID()
    private let bindingLimit: Int
    private let observationLimit: Int
    private let assign: @MainActor (AnyObject, Bool) -> Void
    private var bindings: [UUID: SystemAirPlayAttachment] = [:]
    private var observations: [UUID: SystemAirPlayObservation] = [:]
    private var overflowCount = 0
    private var overflowSaturated = false
    private var context: OutputRoutingContext?
    private var routeGeneration = UUID()
    private var available = false
    private var preference: OutputDevicePreference?
    private var chooserObservationGeneration = UUID()
    private(set) var audioDestinationUnverified = false

    init(bindingLimit: Int = 8, observationLimit: Int = 16,
         assign: @escaping @MainActor (AnyObject, Bool) -> Void) {
        self.bindingLimit = max(1, min(bindingLimit, 32))
        self.observationLimit = max(1, min(observationLimit, 64))
        self.assign = assign
    }

    var presentationState: SystemAirPlayPickerPresentationState {
        if overflowCount > 0 || overflowSaturated || observations.values.contains(where: {
            $0.attachment.retired || $0.attachment.picker == nil || $0.admission != .admitted
        }) { return .retiredAwaitingEnd }
        return observations.isEmpty ? .idle : .presenting
    }
    var permitsExplicitOutputChange: Bool { presentationState == .idle }
    var trackedBindingCount: Int { bindings.count }
    var trackedObservationCount: Int { observations.count }
    var untrackedObservationCount: Int { overflowCount }

    /// The native transaction itself is injected here, so tests execute the actual preflight.
    func configureIfIdle(reason: OutputRouteCommandReason,
                         configure: @MainActor () -> OutputRouteApplyResult) -> OutputRouteApplyResult {
        guard permitsExplicitOutputChange else { return .failed }
        let observationGeneration = chooserObservationGeneration
        let result = configure()
        if reason == .userSelection, chooserObservationGeneration == observationGeneration {
            switch result {
            case .configured, .deviceConfirmed: audioDestinationUnverified = false
            case .failed: break
            }
        }
        return result
    }

    /// Source/route epochs only. Item generation, current occurrence and playing intent are absent.
    func updateLifetime(context: OutputRoutingContext?, routeGeneration: UUID,
                        available: Bool, preference: OutputDevicePreference?) {
        if self.context != context || self.routeGeneration != routeGeneration
            || (self.available && !available) || (self.preference != preference && !bindings.isEmpty) {
            retireBindings()
        }
        self.context = context; self.routeGeneration = routeGeneration
        self.available = available; self.preference = preference
    }

    /// Genuine authorization/source retirement. It does not erase observed native popovers.
    func retireSource() {
        retireBindings()
        context = nil; available = false
    }
    func retireRoute() { retireBindings(); available = false }

    func attach(_ picker: AnyObject, expectedContext: OutputRoutingContext, mountID: UUID,
                sourceGeneration: UUID, occurrenceID: UUID?, recordingID: MediaID?) -> SystemAirPlayPickerAttachmentResult {
        guard context == expectedContext else { return .rejected(.staleContext) }
        guard available else { return .rejected(.outputUnavailable) }
        guard preference == .systemDefault else { return .rejected(.pinnedOutputRequiresExplicitChange) }
        guard presentationState != .retiredAwaitingEnd else { return .rejected(.retiredPresentationAwaitingEnd) }
        if let existing = bindings.values.first(where: { $0.picker === picker }) {
            if existing.mountID == mountID {
                return .attached(receipt(existing, sourceGeneration: sourceGeneration,
                                         occurrenceID: occurrenceID, recordingID: recordingID))
            }
            guard existing.currentObservation == nil else { return .rejected(.anotherPresentationOpen) }
            retire(existing)
        }
        discardDeadIdleBindings()
        guard bindings.count < bindingLimit else { return .rejected(.bindingCapacityReached) }
        let value = SystemAirPlayAttachment(authorityID: authorityID, picker: picker,
            context: expectedContext, routeGeneration: routeGeneration, mountID: mountID)
        bindings[value.id] = value
        assign(picker, true)
        return .attached(receipt(value, sourceGeneration: sourceGeneration,
                                 occurrenceID: occurrenceID, recordingID: recordingID))
    }

    func detach(_ picker: AnyObject, receipt: SystemAirPlayPickerReceipt) {
        guard matches(picker, receipt: receipt), bindings[receipt.attachmentID] === receipt.binding else { return }
        retire(receipt.binding)
    }

    func begin(_ picker: AnyObject, receipt: SystemAirPlayPickerReceipt) -> SystemAirPlayPickerPresentationReceipt {
        let binding = receipt.binding
        // An unrelated picker/authority has no binding to this player's native presentation.
        // It still receives a rejected token, but cannot create debt in another owner's ledger.
        guard matches(picker, receipt: receipt) else {
            return SystemAirPlayObservation(authorityID: authorityID, attachment: binding,
                admission: .rejected(.staleContext), tracked: false).receipt
        }
        // Every matching observed begin, including rejected/retired/duplicate callbacks, fences
        // an older configuration return. Ordinary route retirement is deliberately separate.
        chooserObservationGeneration = UUID()
        audioDestinationUnverified = true
        // Duplicate callbacks for one still-open attachment share the exact end proof.
        if matches(picker, receipt: receipt), let existing = binding.currentObservation,
           existing.authorityID == authorityID, !existing.ended { return existing.receipt }
        let admission: SystemAirPlayPickerPresentationAdmission
        if !matches(picker, receipt: receipt) || binding.retired || context != receipt.context
            || routeGeneration != receipt.routeGenerationID || bindings[binding.id] !== binding {
            admission = .rejected(.staleContext)
        } else if !available {
            admission = .rejected(.outputUnavailable)
        } else if preference != .systemDefault {
            admission = .rejected(.pinnedOutputRequiresExplicitChange)
        } else if presentationState == .retiredAwaitingEnd {
            admission = .rejected(.retiredPresentationAwaitingEnd)
        } else if presentationState == .presenting {
            admission = .rejected(.anotherPresentationOpen)
        } else {
            admission = .admitted
        }
        let tracked = observations.count < observationLimit
        let effectiveAdmission = tracked ? admission : .rejected(.bindingCapacityReached)
        let observation = SystemAirPlayObservation(authorityID: authorityID, attachment: binding,
            admission: effectiveAdmission, tracked: tracked, countsOverflow: !tracked)
        if tracked {
            observations[observation.id] = observation
        } else if overflowCount < Int.max {
            overflowCount += 1
        } else {
            // Fail closed; integer exhaustion cannot manufacture a genuine end.
            overflowSaturated = true
        }
        if matches(picker, receipt: receipt) { binding.currentObservation = observation }
        return observation.receipt
    }

    /// Consumes original-owner observations even when current source admission is rejected.
    func end(_ picker: AnyObject, receipt: SystemAirPlayPickerReceipt,
             presentation: SystemAirPlayPickerPresentationReceipt) -> Bool {
        let observation = presentation.observation
        guard observation.authorityID == authorityID, presentation.authorityID == authorityID,
              !observation.ended, observation.attachment === receipt.binding,
              presentation.attachmentID == receipt.attachmentID,
              presentation.pickerIdentity == ObjectIdentifier(picker),
              receipt.binding.picker === picker, presentation.mountID == receipt.mountID,
              presentation.context == receipt.context else { return false }
        if observation.tracked {
            guard observations[observation.id] === observation else { return false }
            observations.removeValue(forKey: observation.id)
        } else {
            guard observation.countsOverflow, overflowCount > 0 || overflowSaturated else { return false }
            if overflowCount > 0 { overflowCount -= 1 }
        }
        observation.ended = true
        if receipt.binding.currentObservation === observation { receipt.binding.currentObservation = nil }
        return observation.admission == .admitted && !receipt.binding.retired
            && context == receipt.context && routeGeneration == receipt.routeGenerationID
            && bindings[receipt.attachmentID] === receipt.binding
    }

    private func receipt(_ value: SystemAirPlayAttachment, sourceGeneration: UUID,
                         occurrenceID: UUID?, recordingID: MediaID?) -> SystemAirPlayPickerReceipt {
        .init(authorityID: authorityID, attachmentID: value.id, pickerIdentity: value.pickerIdentity,
              sourceGenerationID: sourceGeneration, routeGenerationID: value.routeGeneration,
              occurrenceID: occurrenceID, recordingID: recordingID,
              context: value.context, mountID: value.mountID, binding: value)
    }
    private func matches(_ picker: AnyObject, receipt: SystemAirPlayPickerReceipt) -> Bool {
        receipt.authorityID == authorityID && receipt.binding.authorityID == authorityID
            && receipt.attachmentID == receipt.binding.id && receipt.pickerIdentity == ObjectIdentifier(picker)
            && receipt.binding.picker === picker && receipt.mountID == receipt.binding.mountID
            && receipt.context == receipt.binding.context
    }
    private func retire(_ value: SystemAirPlayAttachment) {
        guard bindings[value.id] === value else { return }
        bindings.removeValue(forKey: value.id)
        value.retired = true
        if let picker = value.picker { assign(picker, false) }
    }
    private func retireBindings() {
        for value in Array(bindings.values) { retire(value) }
    }
    private func discardDeadIdleBindings() {
        for value in Array(bindings.values) where value.picker == nil { retire(value) }
    }
}
#endif
