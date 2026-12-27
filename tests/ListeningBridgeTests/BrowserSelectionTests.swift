import Foundation
import Testing
import RevAMPedDomain
import PlaybackKit
@testable import ListeningBridge
@testable import WindowRouting

/// Exercises the same IntegrationBridge selected by CarPlay. No Apple framework,
/// media session, account, original, audio output or system UI is synthesized.
@MainActor private final class BrowserFixture {
    var presentation = UUID()
    var device = false
    var playlistSession = UUID()
    var authorized = true
    var online = [IntegrationTrack(id: "local-key", title: "Study", artist: "Studio")]
    var offline = [IntegrationTrack(id: "local-key", title: "Study", artist: "Studio")]
    var collections = [IntegrationPlaylist(id: "playlist", title: "Playlist", trackCount: 2)]
    var calls: [String] = []
    var reads: [Int] = []
    var duringBrowse: (() -> Void)?
    var duringRestore: (() -> Void)?
    var duringPlay: (() -> Void)?
    let bridge = IntegrationBridge()
    let navigation = MusicNavigation()

    func install(offlineCallback: Bool = true, playlistCallback: Bool = true, bounded: Bool = false) {
        var configuration = IntegrationBridge.Configuration(
            isAuthorized: { [unowned self] in authorized },
            hasQueue: { true },
            tracks: { [unowned self] in online },
            offlineTracks: { [unowned self] in offline },
            playlists: { [unowned self] in collections },
            playTrack: { [unowned self] id in calls.append("automatic:" + id); duringPlay?() },
            playPlaylist: { [unowned self] id in calls.append("list:" + id) },
            pause: {}, resume: {}, next: {}, openDownloads: { [unowned self] in navigation.openDownloads() },
            routeRevision: { [unowned self] in navigation.routeRevision },
            ensureReady: { [unowned self] in duringRestore?() },
            deviceLibraryContextID: { [unowned self] in device ? presentation : nil },
            playScopedTrack: { [unowned self] id, scope in
                #expect(scope == self.presentation)
                calls.append("device:" + id)
            },
            presentationID: { [unowned self] in presentation },
            devicePlaylistSessionID: { [unowned self] in playlistSession }
        )
        if offlineCallback {
            configuration.playDownloadedTrack = { [unowned self] id in calls.append("downloaded:" + id) }
        }
        if playlistCallback {
            configuration.playDevicePlaylist = { [unowned self] id, scope, session in
                #expect(scope == self.presentation && session == self.playlistSession)
                calls.append("device-list:" + id)
            }
        }
        if bounded {
            configuration.browseRows = { [unowned self] count in
                reads.append(count)
                duringBrowse?()
                return .init(tracks: online, offline: offline, playlists: collections)
            }
            configuration.tracks = { Issue.record("Projected the whole voice library for a car list"); return [] }
            configuration.offlineTracks = { Issue.record("Projected the whole offline library for a car list"); return [] }
            configuration.playlists = { Issue.record("Projected the whole playlist library for a car list"); return [] }
        }
        bridge.configure(configuration)
    }
}

@MainActor @Suite struct BrowserSelectionTests {
    @Test func downloadsShortcutOpensOneWindowAfterColdLaunchAndSupportsRepeat() async throws {
        let fixture = BrowserFixture()
        fixture.install()
        let first = MusicWindow(), second = MusicWindow(destination: .search)
        let routes = fixture.navigation
        try await fixture.bridge.openDownloads()
        routes.update(first, active: false, covered: false)
        routes.update(second, active: true, covered: true)
        #expect(first.destination == .listen && second.destination == .search)
        routes.update(first, active: true, covered: false)
        #expect(first.destination == .downloads)
        first.show(.library)
        routes.update(second, active: true, covered: false)
        #expect(second.destination == .search)
        try await fixture.bridge.openDownloads()
        #expect(second.destination == .downloads && first.destination == .library)
        routes.update(second, active: true, covered: true)
        try await fixture.bridge.openDownloads()
        #expect(first.destination == .downloads)
        #expect(fixture.calls.isEmpty)
    }

    @Test(arguments: [false, true], [false, true])
    func aLinkDuringRestoreWinsOverAnOlderShortcut(active: Bool, covered: Bool) async throws {
        let fixture = BrowserFixture()
        let window = MusicWindow(destination: .library)
        let link = try #require(URL(string: "revamped://playlists"))
        fixture.navigation.update(window, active: active, covered: covered)
        fixture.install()
        fixture.duringRestore = { [unowned fixture] in fixture.navigation.receive(link, in: window) }
        try await fixture.bridge.openDownloads()
        fixture.navigation.update(window, active: true, covered: false)
        #expect(window.destination == .playlists && fixture.calls.isEmpty)

        let invalid = try #require(URL(string: "revamped://settings"))
        fixture.duringRestore = { [unowned fixture] in fixture.navigation.receive(invalid, in: window) }
        try await fixture.bridge.openDownloads()
        #expect(window.destination == .downloads && fixture.calls.isEmpty)
    }

    @Test func shortcutAndSourceChoiceHonorTheMostRecentGesture() async throws {
        let fixture = BrowserFixture()
        fixture.install()
        let routes = fixture.navigation
        let window = MusicWindow(destination: .library)
        routes.update(window, active: true, covered: false)
        fixture.duringRestore = { window.show(.listen) }
        try await fixture.bridge.openDownloads()
        #expect(window.destination == .listen)

        fixture.duringRestore = nil
        routes.update(window, active: true, covered: true)
        try await fixture.bridge.openDownloads()
        let device = window.afterDeviceSelection()
        routes.update(window, active: true, covered: false)
        device()
        #expect(window.destination == .library)

        routes.update(window, active: true, covered: true)
        let earlier = window.afterDeviceSelection()
        try await fixture.bridge.openDownloads()
        earlier()
        routes.update(window, active: true, covered: false)
        #expect(window.destination == .downloads && fixture.calls.isEmpty)

        routes.update(window, active: true, covered: true)
        routes.receive(try #require(URL(string: "revamped://search")), in: window)
        let newer = window.afterDeviceSelection()
        routes.update(window, active: true, covered: false)
        newer()
        #expect(window.destination == .library)
    }

    @Test func retiredOrCancelledColdPreparationCannotStealATab() async throws {
        let fixture = BrowserFixture()
        let window = MusicWindow(destination: .playlists)
        fixture.navigation.update(window, active: true, covered: false)
        fixture.install()
        fixture.duringRestore = { [unowned fixture] in fixture.install() }
        await #expect(throws: IntegrationError.notReady) { try await fixture.bridge.openDownloads() }
        fixture.duringRestore = { withUnsafeCurrentTask { $0?.cancel() } }
        let action = Task { @MainActor in try await fixture.bridge.openDownloads() }
        await #expect(throws: CancellationError.self) { try await action.value }
        #expect(window.destination == .playlists && fixture.calls.isEmpty)
    }

    @Test func downloadsNeverFallBackToAutomaticAfterLossOrUnavailableAdapter() async throws {
        let fixture = BrowserFixture()
        fixture.install()
        let scope = try #require(fixture.bridge.browseScope)
        try await fixture.bridge.playTrack(id: "local-key", offlineOnly: true, in: scope)
        #expect(fixture.calls == ["downloaded:local-key"])
        fixture.offline = []
        await #expect(throws: IntegrationError.self) {
            try await fixture.bridge.playTrack(id: "local-key", offlineOnly: true, in: scope)
        }
        fixture.offline = fixture.online
        fixture.install(offlineCallback: false)
        let fresh = try #require(fixture.bridge.browseScope)
        await #expect(throws: IntegrationError.self) {
            try await fixture.bridge.playTrack(id: "local-key", offlineOnly: true, in: fresh)
        }
        #expect(fixture.calls == ["downloaded:local-key"])
    }

    @Test func trackAndPlaylistUseCurrentDeviceAuthorityAndNeverDispatchLegacyRequests() async throws {
        let fixture = BrowserFixture()
        fixture.device = true
        fixture.install()
        let scope = try #require(fixture.bridge.browseScope)
        try await fixture.bridge.playTrack(id: "local-key", in: scope)
        try await fixture.bridge.playPlaylist(id: "playlist", in: scope)
        await #expect(throws: MusicIntentError.self) { try await fixture.bridge.playTrack(id: "local-key") }
        await #expect(throws: MusicIntentError.self) { try await fixture.bridge.playPlaylist(id: "playlist") }
        fixture.playlistSession = UUID()
        await #expect(throws: IntegrationError.self) { try await fixture.bridge.playPlaylist(id: "playlist", in: scope) }
        #expect(fixture.calls == ["device:local-key", "device-list:playlist"])
    }

    @Test func pastSelectionCannotReachTheSameIDAfterRestoreOrReconfiguration() async throws {
        let fixture = BrowserFixture()
        fixture.install()
        let scope = try #require(fixture.bridge.browseScope)
        fixture.duringRestore = { [unowned fixture] in fixture.presentation = UUID() }
        await #expect(throws: IntegrationError.self) { try await fixture.bridge.playTrack(id: "local-key", in: scope) }
        fixture.duringRestore = nil
        let captured = try #require(fixture.bridge.browseScope)
        fixture.install()
        await #expect(throws: IntegrationError.self) { try await fixture.bridge.playPlaylist(id: "playlist", in: captured) }
        fixture.authorized = false
        #expect(fixture.bridge.browseScope == nil)
        #expect(fixture.bridge.tracks.isEmpty && fixture.bridge.offlineTracks.isEmpty && fixture.bridge.playlists.isEmpty)
        #expect(fixture.calls.isEmpty)
    }

    @Test func staleCompletionDoesNotPresentNowPlayingForAnotherPerson() async throws {
        let fixture = BrowserFixture()
        fixture.install()
        let scope = try #require(fixture.bridge.browseScope)
        fixture.duringPlay = { [unowned fixture] in fixture.presentation = UUID() }
        await #expect(throws: IntegrationError.self) { try await fixture.bridge.playTrack(id: "local-key", in: scope) }
        #expect(fixture.calls == ["automatic:local-key"])
    }

    @Test func removingPlaylistAndMissingDeviceAdapterAreSafe() async throws {
        let fixture = BrowserFixture()
        fixture.device = true
        fixture.install(playlistCallback: false)
        let scope = try #require(fixture.bridge.browseScope)
        await #expect(throws: IntegrationError.self) { try await fixture.bridge.playPlaylist(id: "playlist", in: scope) }
        fixture.collections = []
        await #expect(throws: IntegrationError.self) { try await fixture.bridge.playPlaylist(id: "playlist", in: scope) }
        #expect(fixture.calls.isEmpty)
    }

    @Test func constrainedPagesSkipVoiceProjectionAndFenceSelection() async throws {
        let fixture = BrowserFixture()
        fixture.online = (0..<200).map { .init(id: "row-\($0)", title: "Study", artist: "Unit") }
        fixture.install(bounded: true)
        #expect(fixture.bridge.browse(limit: 0) == nil)
        #expect(fixture.reads.isEmpty)
        let page = try #require(fixture.bridge.browse(limit: 8))
        #expect(page.rows.tracks.count == 8 && page.rows.offline.count == 1 && page.hasQueue)
        let large = try #require(fixture.bridge.browse(limit: .max))
        #expect(large.rows.tracks.count == 100 && fixture.reads == [8, 100])
        try await fixture.bridge.playTrack(id: "row-7", in: page.scope)
        try await fixture.bridge.playPlaylist(id: "playlist", in: page.scope)
        await #expect(throws: IntegrationError.self) {
            try await fixture.bridge.playTrack(id: "row-101", in: page.scope)
        }
        #expect(fixture.calls == ["automatic:row-7", "list:playlist"])
    }

    @Test func changedOrLockedScopeReturnsNoCachedPrivateRows() throws {
        let fixture = BrowserFixture()
        fixture.device = true
        fixture.install(bounded: true)
        let page = try #require(fixture.bridge.browse(limit: 8))
        #expect(page.rows.offline.isEmpty)
        fixture.duringBrowse = { [unowned fixture] in fixture.presentation = UUID() }
        #expect(fixture.bridge.browse(limit: 8) == nil)
        fixture.authorized = false
        #expect(fixture.bridge.browse(limit: 8) == nil)
        #expect(fixture.reads == [8, 8])
    }
}
