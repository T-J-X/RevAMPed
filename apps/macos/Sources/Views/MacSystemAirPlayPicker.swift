import AppKit
import AVKit
import Observation
import PlaybackKit
import RevAMPedDomain
import SwiftUI

/// Hardware-choice intent, never media authorization. Optional genuine fields
/// preserve output preselection with no library, during loading or Plex lock.
/// The epoch/presentation fingerprint fences person/library ABA without media access.
struct MacAudioOutputIntentCapture: Hashable {
    let context: OutputRoutingContext
    let presentationID: UUID
    let accountID: String?
    let authorizationAccountID: String?
    let personID: String?
    let serverID: String?
    let libraryID: String?
    let deviceLibraryID: DeviceLibraryID?
    let storeIdentity: ObjectIdentifier?
}

/// Authorization values only; no credentials, URLs, raw output UID or media handle.
struct MacAirPlaySourceCapture: Hashable {
    let context: OutputRoutingContext
    let presentationID: UUID
    let library: MacAirPlayAuthorizedLibrary
}

enum MacAirPlayAuthorizedLibrary: Hashable {
    case device(DeviceLibraryID, storeIdentity: ObjectIdentifier)
    case plex(account: String, authorizationAccount: String, person: String, server: String, library: String)
}

/// App-private reasons mapped synchronously to the sole routing authority.
enum MacAirPlayReadRetirementReason {
    case nativePresentationBegan
    case routeOrSourceAdmissionRetired
    // Actual current observer evidence, never a deferred catalog or receiver claim.
    case confirmedLocalDeviceLoss(expectedUID: OutputDeviceUID, expectedHardwareID: UInt32,
        observedInventory: OutputInventorySnapshot, issue: OutputRouteIssue, context: OutputRoutingContext)
}

@MainActor protocol MacAirPlayPresentationReadOwner: AnyObject {
    func observedNativePresentationWillBegin()
}

@MainActor protocol MacAirPlayNativeCarrier: AnyObject {
    var id: UUID { get }
    var authorityIdentity: ObjectIdentifier { get }
    var hasObservedPresentation: Bool { get }
    func retireAttachment()
}

/// One bounded process-lifetime callback registry, not a playback/source authority.
/// Open carriers survive source/model/SwiftUI retirement and retain their ORIGINAL
/// restricted authority, exact picker/delegate and opaque receipt pair until real end.
@MainActor final class MacAirPlayNativeLifetimes {
    static let process = MacAirPlayNativeLifetimes()
    static let maximumCarriers = 24 // Default core: 8 bindings + 16 observations.
    private var carriers: [UUID: any MacAirPlayNativeCarrier] = [:]
    private var readOwners: [ObjectIdentifier: WeakReadOwner] = [:]

    private final class WeakReadOwner {
        weak var value: (any MacAirPlayPresentationReadOwner)?
        init(_ value: any MacAirPlayPresentationReadOwner) { self.value = value }
    }

    func hold(_ carrier: any MacAirPlayNativeCarrier) -> Bool {
        guard carriers[carrier.id] != nil || carriers.count < Self.maximumCarriers else { return false }
        carriers[carrier.id] = carrier
        return true
    }

    func release(_ carrier: any MacAirPlayNativeCarrier) {
        guard let existing = carriers[carrier.id], existing === carrier,
              !carrier.hasObservedPresentation else { return }
        carriers.removeValue(forKey: carrier.id)
    }

    func retireMounts(for authority: any SystemAirPlayPickerBinding) {
        let identity = ObjectIdentifier(authority)
        for carrier in Array(carriers.values) where carrier.authorityIdentity == identity {
            carrier.retireAttachment()
            release(carrier)
        }
    }

    func registerReadOwner(_ owner: any MacAirPlayPresentationReadOwner,
                           for authority: any SystemAirPlayPickerBinding) -> Bool {
        readOwners = readOwners.filter { $0.value.value != nil }
        let identity = ObjectIdentifier(authority)
        guard readOwners[identity] != nil || readOwners.count < 8 else { return false }
        readOwners[identity] = WeakReadOwner(owner)
        return true
    }

    func removeReadOwner(_ owner: any MacAirPlayPresentationReadOwner,
                         for authority: any SystemAirPlayPickerBinding) {
        let identity = ObjectIdentifier(authority)
        guard readOwners[identity]?.value === owner else { return }
        readOwners.removeValue(forKey: identity)
    }

    func presentationWillBegin(for authority: any SystemAirPlayPickerBinding) {
        // A late ORIGINAL picker can block pending reads on this same authority's
        // CURRENT session. No old model/source is looked up or retained here.
        readOwners[ObjectIdentifier(authority)]?.value?.observedNativePresentationWillBegin()
    }
}

@MainActor @Observable final class MacAirPlayPickerFeedback {
    enum State: Equatable {
        case waitingForHost, attached, retired
        case unavailable(SystemAirPlayPickerBindingIssue)
    }
    var state = State.waitingForHost
    var renewalID = UUID()
    private var activeCarrierID: UUID?

    func activate(_ carrierID: UUID) {
        activeCarrierID = carrierID
        state = .waitingForHost
    }
    func publish(_ state: State, from carrierID: UUID) {
        guard activeCarrierID == carrierID else { return }
        self.state = state
    }
    func requestFreshMount(from carrierID: UUID) {
        guard activeCarrierID == carrierID else { return }
        renewalID = UUID()
    }
}

/// Native picker over the SINGLE existing private AVPlayer through a restricted capability.
@MainActor struct MacSystemAirPlayPicker: NSViewRepresentable {
    let model: MacAppModel
    let capture: MacAirPlaySourceCapture
    let mountID: UUID
    let isPresented: Bool
    let feedback: MacAirPlayPickerFeedback

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model, capture: capture, mountID: mountID, feedback: feedback)
    }

    func makeNSView(context: Context) -> MacAirPlayPickerHost {
        let host = MacAirPlayPickerHost()
        context.coordinator.install(host)
        context.coordinator.update(isPresented: isPresented)
        return host
    }

    func updateNSView(_ host: MacAirPlayPickerHost, context: Context) {
        context.coordinator.update(isPresented: isPresented)
    }

    static func dismantleNSView(_ host: MacAirPlayPickerHost, coordinator: Coordinator) {
        host.stopObservingWindow()
        coordinator.dismantle()
    }

    @MainActor final class Coordinator: NSObject, @MainActor AVRoutePickerViewDelegate, MacAirPlayNativeCarrier {
        let id = UUID()
        private weak var model: MacAppModel?
        private weak var host: MacAirPlayPickerHost?
        private let capture: MacAirPlaySourceCapture
        private let mountID: UUID
        private let feedback: MacAirPlayPickerFeedback
        private let lifetimes = MacAirPlayNativeLifetimes.process
        private var isPresented = false
        private var isRetired = false
        private var picker: AVRoutePickerView?
        private var originalAuthority: (any SystemAirPlayPickerBinding)?
        private var attachment: SystemAirPlayPickerReceipt?
        private var presentation: SystemAirPlayPickerPresentationReceipt?
        private var originalWindowIdentity: ObjectIdentifier?
        private var requestedFreshMount = false

        var authorityIdentity: ObjectIdentifier {
            // Only registered after originalAuthority is captured successfully.
            if let originalAuthority { return ObjectIdentifier(originalAuthority) }
            return ObjectIdentifier(self)
        }
        var hasObservedPresentation: Bool { presentation != nil }

        init(model: MacAppModel, capture: MacAirPlaySourceCapture, mountID: UUID,
             feedback: MacAirPlayPickerFeedback) {
            self.model = model
            self.capture = capture
            self.mountID = mountID
            self.feedback = feedback
            super.init()
            feedback.activate(id)
        }

        func install(_ host: MacAirPlayPickerHost) {
            self.host = host
            picker = host.picker
            host.picker.delegate = self
            host.stateChanged = { [weak self] in self?.admitOrRetire() }
        }

        func update(isPresented: Bool) {
            self.isPresented = isPresented
            admitOrRetire()
        }

        private var liveMountMatches: Bool {
            isPresented && !isRetired && host?.allowsAttachment == true
                && model?.matchesSystemAirPlayCapture(capture) == true
                && host?.window.map(ObjectIdentifier.init) == originalWindowIdentity
        }

        private func admitOrRetire() {
            if isRetired {
                // A recovered visible host gets a NEW picker; never revive an old receipt.
                if !requestedFreshMount, isPresented, presentation == nil,
                   host?.allowsAttachment == true, model?.matchesSystemAirPlayCapture(capture) == true,
                   model?.systemAirPlayBinding(for: capture) != nil {
                    requestedFreshMount = true
                    feedback.requestFreshMount(from: id)
                }
                return
            }
            guard isPresented, model?.matchesSystemAirPlayCapture(capture) == true else {
                retireAttachment()
                lifetimes.release(self)
                return
            }
            if attachment != nil {
                if !liveMountMatches {
                    retireAttachment()
                    lifetimes.release(self)
                }
                return // Never restamp/rebind the original picker.
            }
            guard let host, host.allowsAttachment, let picker else { return }
            guard let authority = model?.systemAirPlayBinding(for: capture) else {
                host.picker.isHidden = true
                return
            }
            originalAuthority = authority
            guard lifetimes.hold(self) else {
                feedback.publish(.unavailable(.bindingCapacityReached), from: id)
                host.picker.isHidden = true
                originalAuthority = nil
                return
            }
            switch authority.attachSystemAirPlayPicker(picker, expectedContext: capture.context, mountID: mountID) {
            case .attached(let receipt):
                attachment = receipt
                originalWindowIdentity = host.window.map(ObjectIdentifier.init)
                feedback.publish(.attached, from: id)
                host.picker.isHidden = false
            case .rejected(let issue):
                feedback.publish(.unavailable(issue), from: id)
                host.picker.isHidden = true
                lifetimes.release(self)
                originalAuthority = nil
            }
        }

        func retireAttachment() {
            isRetired = true
            feedback.publish(.retired, from: id)
            if let picker, let attachment, let originalAuthority {
                originalAuthority.detachSystemAirPlayPicker(picker, receipt: attachment)
            }
            host?.picker.isHidden = true
            // No fabricated didEnd and no delegate removal while observed open.
        }

        func dismantle() {
            isPresented = false
            retireAttachment()
            lifetimes.release(self) // Refuses removal while an observation is open.
            host = nil
        }

        func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            guard routePickerView === picker, let attachment, let originalAuthority else { return }
            // Cleanup admission never depends on the current/weak model.
            if !liveMountMatches { retireAttachment() }
            lifetimes.presentationWillBegin(for: originalAuthority)
            let observed = originalAuthority.beginSystemAirPlayPickerPresentation(routePickerView, receipt: attachment)
            presentation = observed // Keep rejected observations too.
            if !lifetimes.hold(self) {
                // Never silently call this retained. Core has observed the lifetime;
                // detach preserves fail-closed debt if native/delegate ownership is lost.
                retireAttachment()
                feedback.publish(.unavailable(.bindingCapacityReached), from: id)
            }
        }

        func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            guard routePickerView === picker, let attachment, let presentation,
                  let originalAuthority else { return }
            _ = originalAuthority.endSystemAirPlayPickerPresentation(routePickerView,
                receipt: attachment, presentation: presentation)
            self.presentation = nil // A matching retired/rejected end may return false.
            if isRetired {
                lifetimes.release(self)
                routePickerView.delegate = nil // Only after genuine matching end.
                self.picker = nil
                self.attachment = nil
                self.originalAuthority = nil
                // Only requests a new visible control under fresh facade admission.
                // It does not reuse receipts, resolve media or configure an output.
                admitOrRetire()
            }
            // No refresh, flush, setter, source resolve, seek or playback restart.
        }
    }
}

/// Tracks its OWN attached window and geometry. Key focus is deliberately irrelevant:
/// native chooser focus is not source or host retirement.
@MainActor final class MacAirPlayPickerHost: NSView {
    let picker = AVRoutePickerView(frame: .zero)
    var stateChanged: (@MainActor () -> Void)?
    private var windowObservers: [NSObjectProtocol] = []
    private weak var observedWindow: NSWindow?
    private var windowIsClosing = false

    var allowsAttachment: Bool {
        guard !windowIsClosing, let window, window.isVisible, !window.isMiniaturized,
              window.occlusionState.contains(.visible), !isHiddenOrHasHiddenAncestor else { return false }
        return bounds.width.isFinite && bounds.height.isFinite && bounds.width > 0 && bounds.height > 0
            && visibleRect.width.isFinite && visibleRect.height.isFinite && visibleRect.width > 0 && visibleRect.height > 0
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        picker.isHidden = true
        picker.translatesAutoresizingMaskIntoConstraints = false
        addSubview(picker)
        NSLayoutConstraint.activate([
            picker.leadingAnchor.constraint(equalTo: leadingAnchor),
            picker.trailingAnchor.constraint(equalTo: trailingAnchor),
            picker.topAnchor.constraint(equalTo: topAnchor),
            picker.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { nil }
    isolated deinit { stopObservingWindow() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopObservingWindow()
        observedWindow = window
        windowIsClosing = false
        if let window {
            let center = NotificationCenter.default
            for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                         NSWindow.didChangeOcclusionStateNotification] {
                windowObservers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.stateChanged?() }
                })
            }
            windowObservers.append(center.addObserver(forName: NSWindow.willCloseNotification,
                object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.windowIsClosing = true
                    self?.stateChanged?()
                }
            })
        }
        stateChanged?()
    }

    override func layout() { super.layout(); stateChanged?() }

    func stopObservingWindow() {
        for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
        windowObservers = []
        observedWindow = nil
    }
}

/// Content/controls for the actual chooser sheet; source and output facts remain distinct.
@MainActor struct MacSystemAirPlayOutputSection: View {
    let model: MacAppModel
    @State private var mountID = UUID()
    @State private var feedback = MacAirPlayPickerFeedback()

    private struct MountIdentity: Hashable {
        let source: MacAirPlaySourceCapture
        let routePresentation: UUID
        let mount: UUID
        let renewal: UUID
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("AirPlay", systemImage: "airplay.audio")
                .font(.headline)
            if let capture = model.captureSystemAirPlaySource(),
               let routingIntent = model.captureAudioOutputIntent(), let routing = model.outputRouting {
                if !routing.snapshot.followsSystemDefault || routing.snapshot.configuredDevice == nil {
                    Text("Use System Default for this app before choosing an AirPlay destination.")
                        .font(.callout)
                    Button("Use System Default for AirPlay") {
                        Task { _ = await model.selectAudioOutput(.systemDefault, in: routingIntent.context, from: routingIntent) }
                    }
                    .buttonStyle(.glass)
                    .disabled(routing.isSelectingOutput || routing.nativePresentationIsOpen)
                    .accessibilityIdentifier("mac-airplay-use-system-default")
                } else if routing.hasNativePresentationFence {
                    HStack(spacing: 12) {
                        MacSystemAirPlayPicker(model: model, capture: capture, mountID: mountID,
                            isPresented: true, feedback: feedback)
                            .id(MountIdentity(source: capture, routePresentation: routing.pickerMountGeneration,
                                mount: mountID, renewal: feedback.renewalID))
                            .frame(width: 44, height: 32)
                            .accessibilityIdentifier("mac-system-airplay-picker")
                        Text("Choose an AirPlay destination using the system picker.")
                            .font(.callout)
                    }
                } else {
                    Text("The system picker is unavailable for this window. You can choose an app audio output above.")
                        .font(.callout)
                }
                if routing.isSelectingOutput { ProgressView("Preparing audio output…") }
                if routing.nativePresentationIsOpen {
                    Text("Close the AirPlay chooser before changing this app’s audio output.")
                        .font(.callout)
                }
                if model.systemAirPlayAudioDestinationUnverified {
                    Text("The system picker may have changed the audio destination. Its receiver and output format are unverified.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                feedbackText
            } else {
                Text("Choose an available music library to use AirPlay. You can choose an output before starting playback.")
                    .font(.callout)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    @ViewBuilder private var feedbackText: some View {
        if case .unavailable(let issue) = feedback.state {
            switch issue {
            case .pinnedOutputRequiresExplicitChange:
                Text("Use System Default for this app to enable AirPlay.")
            case .anotherPresentationOpen, .retiredPresentationAwaitingEnd:
                Text("Close the existing AirPlay chooser before opening another.")
            case .outputUnavailable:
                Text("The app output is unavailable. Choose an available output above.")
            case .staleContext:
                Text("Choose your current music library again before opening AirPlay.")
            case .bindingCapacityReached:
                Text("AirPlay is unavailable while an earlier chooser is still awaiting closure.")
            }
        }
    }
}
