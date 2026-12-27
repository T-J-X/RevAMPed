import Foundation
import RevAMPedDomain

enum MacSettingsCategory: Hashable {
    case appearance, playback, musicStorage, connectedServices
}

enum MacConnectionStage: String, Sendable {
    case idle, restoringSession, openingBrowser, waitingForAuthorization
    case findingServers, loadingLibraries, loadingMusic, connected, failed, cancelled
}

/// A browser grant is only a way to choose a person. It is never a library session.
struct MacServicePolicy: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case disconnected, connecting, locked, connected, reconnect, serverError
        case disconnecting, disconnectFailed
    }

    let state: State

    init(stage: MacConnectionStage, linked: Bool, verified: Bool,
         disconnecting: Bool, disconnectFailed: Bool) {
        if disconnecting { state = .disconnecting }
        else if disconnectFailed { state = .disconnectFailed }
        else if [.restoringSession, .openingBrowser, .waitingForAuthorization].contains(stage) {
            state = .connecting
        } else if !linked {
            state = stage == .failed || stage == .cancelled ? .reconnect : .disconnected
        } else if !verified { state = .locked }
        else if stage == .failed || stage == .cancelled { state = .serverError }
        else { state = .connected }
    }

    /// A device session and its pending reads keep their own lifetime while Plex is dormant.
    static func preservesDeviceSession(_ library: DeviceLibraryID?, loading: Bool) -> Bool {
        library != nil || loading
    }

    static func canRestore(bootstrap: String?, verifiedBootstrap: String?, person: String?,
                           account: String?, requiresSelection: Bool) -> Bool {
        guard !requiresSelection, let bootstrap, let person, bootstrap == verifiedBootstrap,
              account == person else { return false }
        return (try? PlexListeningPrincipal(bootstrapAccountID: bootstrap, personID: person)) != nil
    }
}

/// Local reads and removal use an authenticated retained scope, independent of
/// permission to acquire new files. Injected clients must supply their own transfer
/// operation so a synthetic transport cannot fall through to a live URL session.
enum MacOfflineOperation: CaseIterable, Sendable {
    case originals, capture, retry, removal

    static func canAcquire(providerAllows: Bool, injectedClient: Bool, injectedTransfer: Bool) -> Bool {
        providerAllows && (!injectedClient || injectedTransfer)
    }

    func permitsAcquisitionOrRemoval(canAcquire: Bool) -> Bool {
        self == .removal || canAcquire
    }
}

/// Local lifetimes only. These UUIDs are never provider or listener identifiers.
struct MacConnectionCheckScope: Hashable, Sendable {
    let presentation: UUID
    let operation: UUID
    let profile: UUID
    let picker: UUID
}

/// Inspect one memory-only snapshot at a time. Closing the disclosure or
/// replacing the profile retires pending reads and clear confirmations.
struct MacConnectionReview<Value: Identifiable & Sendable>: Sendable where Value.ID == UUID {
    struct Request: Identifiable, Sendable {
        let id = UUID()
        let scope: MacConnectionCheckScope
        let clearing: Value?
    }

    private(set) var scope: MacConnectionCheckScope?
    private(set) var request: Request?
    private(set) var snapshot: Value?
    private(set) var needsReview = false

    mutating func open(in scope: MacConnectionCheckScope) {
        self = .init()
        self.scope = scope
        refresh(in: scope)
    }

    mutating func refresh(in current: MacConnectionCheckScope) {
        guard scope == current, request == nil else { return }
        needsReview = false
        request = Request(scope: current, clearing: nil)
    }

    mutating func clear(_ reviewed: Value, in current: MacConnectionCheckScope) {
        guard scope == current, request == nil, snapshot?.id == reviewed.id else { return }
        needsReview = false
        request = Request(scope: current, clearing: reviewed)
    }

    @discardableResult
    mutating func publish(_ value: Value, empty: Bool, for pending: Request,
                          current: MacConnectionCheckScope?) -> Bool {
        guard request?.id == pending.id, scope == pending.scope else { return false }
        guard current == pending.scope else {
            retire()
            return false
        }
        snapshot = value
        // PlexKit only clears an exact reviewed snapshot. A newer one must be
        // displayed for review before accepting another explicit Clear action.
        needsReview = pending.clearing != nil && !empty
        request = nil
        return true
    }

    mutating func retire() { self = .init() }
}

/// A first visit may use the sole available choice. Losing an existing
/// choice, including a library on the same server, always requires review.
enum MacCatalogueChoice: Equatable, Sendable {
    case selected(String)
    case choose
    case missing
    case empty

    static func resolve(selected: String?, candidates: [String], review: Bool) -> Self {
        let values = candidates.filter { !$0.isEmpty }
        guard !values.isEmpty else { return selected == nil ? .empty : .missing }
        guard let selected else {
            if !review, values.count == 1 { return .selected(values[0]) }
            return .choose
        }
        let exact = values.filter { $0.utf8.elementsEqual(selected.utf8) }
        return exact.count == 1 ? .selected(exact[0]) : .missing
    }

    /// An account queue can outlive an unavailable server. Keep it parked
    /// until the original source is chosen. Saved-only playback still goes
    /// through the existing selected-person and retained-edition resolver.
    static func canRestore(_ snapshot: QueueSnapshot, account: String, server: String?, library: String?) -> Bool {
        snapshot.entries.allSatisfy { row in
            let id = row.track.id
            guard row.listeningReference == nil, id.account.utf8.elementsEqual(account.utf8) else { return false }
            if row.playbackPolicy == .downloadedOnly { return true }
            guard let server, let library else { return false }
            return id.server.utf8.elementsEqual(server.utf8) && id.library.utf8.elementsEqual(library.utf8)
        }
    }
}

/// Picker callbacks may arrive after opening a new profile or reloading
/// server B with the same library ID as the previous server A.
struct MacCatalogueVisit: Equatable, Sendable {
    let presentation: UUID
    let operation: UUID
    let profile: UUID
    let server: String?
}
