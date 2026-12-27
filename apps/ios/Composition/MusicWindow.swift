import Foundation
import Observation

enum MusicDestination: String, Hashable, Sendable {
    case listen, library, playlists, downloads, search

    /// Widgets and system links navigate only. No parameters or operations.
    init?(link: URL) {
        guard link.baseURL == nil, let host = link.host, let value = Self(rawValue: host),
              link.absoluteString == "revamped://\(value.rawValue)" else { return nil }
        self = value
    }
}

/// Every WindowGroup root owns its own tab, even while the shared library
/// or player changes. Discard late completions when the user goes elsewhere.
@MainActor @Observable
final class MusicWindow {
    let id = UUID()
    private(set) var destination: MusicDestination
    @ObservationIgnored fileprivate weak var routes: MusicNavigation?
    @ObservationIgnored private var visit = UUID()
    @ObservationIgnored fileprivate var canReceive = false
    @ObservationIgnored fileprivate var pendingLink: MusicDestination?

    init(destination: MusicDestination = .listen) {
        self.destination = destination
    }

    // Only fresh gestures retire deferred shortcut work. Applying a
    // previously requested navigation cannot supersede a newer request.
    func show(_ value: MusicDestination) {
        routes?.supersede()
        apply(value)
    }

    fileprivate func apply(_ value: MusicDestination) {
        visit = UUID()
        pendingLink = nil
        destination = value
    }

    fileprivate func receive(_ value: MusicDestination) {
        if canReceive { apply(value) }
        else {
            visit = UUID()
            pendingLink = value
        }
    }

    func afterDeviceSelection() -> @MainActor () -> Void {
        routes?.supersede()
        pendingLink = nil
        // Two taps can share a coalesced device load. Let its first accepted
        // completion navigate once unless a different choice intervenes.
        let original = visit
        return { [weak self] in
            guard let self, self.visit == original, !Task.isCancelled else { return }
            self.apply(.library)
        }
    }

    fileprivate func close() {
        visit = UUID()
        routes = nil
        canReceive = false
        pendingLink = nil
    }
}

/// Navigation from an App Intent has no initiating scene. Deliver once to
/// the most recently available window, or defer until one is uncovered.
/// Keep no strong references to a scene or to any account data.
@MainActor
final class MusicNavigation {
    private struct Entry {
        weak var window: MusicWindow?
    }
    private var active: [Entry] = []
    private var pendingDownloads = false
    private(set) var routeRevision = UUID()

    func update(_ window: MusicWindow, active foreground: Bool, covered: Bool) {
        window.routes = self
        window.canReceive = foreground && !covered
        active.removeAll { $0.window == nil || (!window.canReceive && $0.window === window) }
        if window.canReceive && !active.contains(where: { $0.window === window }) {
            active.append(Entry(window: window))
        }
        if window.canReceive, let link = window.pendingLink { window.apply(link) }
        deliver()
    }

    func close(_ window: MusicWindow) {
        active.removeAll { $0.window == nil || $0.window === window }
        window.close()
    }

    func receive(_ link: URL, in window: MusicWindow) {
        guard let value = MusicDestination(link: link) else { return }
        // An explicit newer link supersedes an undelivered cold-launch shortcut.
        supersede()
        window.receive(value)
    }

    fileprivate func supersede() {
        pendingDownloads = false
        routeRevision = UUID()
    }

    func openDownloads() {
        guard !Task.isCancelled else { return }
        pendingDownloads = true
        deliver()
    }

    private func deliver() {
        guard pendingDownloads, let target = active.reversed().compactMap(\.window).first(where: \.canReceive)
        else { return }
        pendingDownloads = false
        target.apply(.downloads)
    }
}

/// A PIN stays in AppModel memory. An unrelated window receives no code or
/// URL, and a callback from a prior attempt cannot cancel a later one.
struct PlexSignInTicket: Equatable, Sendable {
    let window: UUID
    let attempt: UUID

    func belongs(to window: UUID, current: Self?) -> Bool {
        self.window == window && current == self
    }
}
