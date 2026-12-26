import DesignSystem
import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// Process-owned cosmetic state. UIKit's actual name, never a saved draft, is authoritative.
@MainActor @Observable
final class AppIconController {
    enum Issue: Equatable {
        case unsupported, inactive, unavailableResource, changeFailed, unconfirmedChange
    }

    /// The explicit dependency boundary allows real controller tests without an application singleton.
    @MainActor
    struct Native {
        let supportsAlternateIcons: () -> Bool
        let currentAlternateIconName: () -> String?
        let isActive: () -> Bool
        let isRegistered: (PrismAppIconChoice) -> Bool
        let hasPreview: (PrismAppIconChoice) -> Bool
        let apply: (String?, @escaping @Sendable (Bool) -> Void) -> Void

        #if canImport(UIKit)
        /// Closures are lazy: constructing this boundary does not access UIApplication.shared.
        static func live(bundle: Bundle = .main) -> Self {
            .init(supportsAlternateIcons: { UIApplication.shared.supportsAlternateIcons },
                  currentAlternateIconName: { UIApplication.shared.alternateIconName },
                  isActive: { UIApplication.shared.applicationState == .active },
                  isRegistered: { choice in
                      let key = UIDevice.current.userInterfaceIdiom == .pad && bundle.object(forInfoDictionaryKey: "CFBundleIcons~ipad") != nil
                          ? "CFBundleIcons~ipad" : "CFBundleIcons"
                      guard let icons = bundle.object(forInfoDictionaryKey: key) as? [String: Any] else { return false }
                      if let name = choice.alternateIconName {
                          return (icons["CFBundleAlternateIcons"] as? [String: Any])?[name] is [String: Any]
                      }
                      return icons["CFBundlePrimaryIcon"] is [String: Any]
                  },
                  hasPreview: { bundle.url(forResource: $0.previewResourceName, withExtension: "png") != nil },
                  apply: { name, completion in
                      UIApplication.shared.setAlternateIconName(name) { error in completion(error == nil) }
                  })
        }
        #endif
    }

    static let preferenceKey = "revamped.appIconChoice.v1"
    private(set) var currentChoice: PrismAppIconChoice?
    private(set) var draftChoice: PrismAppIconChoice?
    private(set) var pendingChoice: PrismAppIconChoice?
    private(set) var supportsAlternateIcons = false
    private(set) var isActive = false
    private(set) var previewChoices: Set<PrismAppIconChoice> = []
    private(set) var availableChoices: Set<PrismAppIconChoice> = []
    private(set) var hasReconciled = false
    private(set) var issue: Issue?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let native: Native
    @ObservationIgnored private var requestID: UUID?
    @ObservationIgnored private var currentIconName: String?

    init(defaults: UserDefaults, native: Native) {
        self.defaults = defaults
        self.native = native
    }

    var isPending: Bool { pendingChoice != nil }
    var canApply: Bool {
        guard !isPending, let draftChoice else { return false }
        if draftChoice == currentChoice { return true }
        return supportsAlternateIcons && isActive && availableChoices.contains(draftChoice)
    }

    /// Read-only reconciliation, including after interrupted callback lifetimes. No startup setter.
    func reconcile() {
        currentIconName = native.currentAlternateIconName()
        currentChoice = PrismAppIconChoice.choice(forAlternateIconName: currentIconName)
        supportsAlternateIcons = native.supportsAlternateIcons()
        isActive = native.isActive()
        previewChoices = Set(PrismAppIconChoice.allCases.filter(native.hasPreview))
        availableChoices = Set(previewChoices.filter(native.isRegistered))
        hasReconciled = true
        if let draftChoice, !isPending {
            if draftChoice == currentChoice { issue = nil }
            else if !availableChoices.contains(draftChoice) { issue = .unavailableResource }
            else if !supportsAlternateIcons { issue = .unsupported }
            else if !isActive { issue = .inactive }
            else if issue == .unavailableResource || issue == .unsupported || issue == .inactive { issue = nil }
        }
    }

    @discardableResult
    func choose(_ choice: PrismAppIconChoice) -> Bool {
        guard !isPending else { return false }
        draftChoice = choice
        issue = nil
        reconcile()
        return true
    }

    /// Cancellation applies only to an unsubmitted draft, never to UIKit's pending operation.
    @discardableResult
    func cancelDraft() -> Bool {
        guard !isPending else { return false }
        draftChoice = nil
        issue = nil
        return true
    }

    @discardableResult
    func applyDraft() -> Bool {
        guard !isPending, let choice = draftChoice else { return false }
        reconcile()
        if choice == currentChoice {
            draftChoice = nil
            issue = nil
            return true
        }
        guard previewChoices.contains(choice) else { issue = .unavailableResource; return false }
        guard supportsAlternateIcons else { issue = .unsupported; return false }
        guard isActive else { issue = .inactive; return false }
        guard availableChoices.contains(choice) else { issue = .unavailableResource; return false }
        let ticket = UUID()
        requestID = ticket
        pendingChoice = choice
        issue = nil
        native.apply(choice.alternateIconName) { [weak self] succeeded in
            Task { @MainActor in self?.complete(ticket: ticket, choice: choice, succeeded: succeeded) }
        }
        return true
    }

    private func complete(ticket: UUID, choice: PrismAppIconChoice, succeeded: Bool) {
        guard requestID == ticket else { return }
        requestID = nil
        pendingChoice = nil
        reconcile()
        guard succeeded else { issue = .changeFailed; return }
        guard currentIconName == choice.alternateIconName else { issue = .unconfirmedChange; return }
        defaults.set(choice.rawValue, forKey: Self.preferenceKey)
        draftChoice = nil
        issue = nil
    }
}
