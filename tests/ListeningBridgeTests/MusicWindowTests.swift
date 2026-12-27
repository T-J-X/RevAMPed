import Foundation
import Testing
@testable import WindowRouting

@MainActor @Suite struct MusicWindowTests {
    @Test func localSelectionAndLinksBelongOnlyToTheReceivingWindow() throws {
        let a = MusicWindow(), b = MusicWindow(destination: .search)
        let routes = MusicNavigation()
        routes.update(a, active: true, covered: false)
        routes.update(b, active: true, covered: true)
        a.show(.playlists)
        #expect(a.destination == .playlists && b.destination == .search)
        routes.receive(try #require(URL(string: "revamped://library")), in: b)
        #expect(b.destination == .search)
        routes.update(b, active: true, covered: false)
        #expect(a.destination == .playlists && b.destination == .library)
        b.show(.listen)
        routes.receive(try #require(URL(string: "revamped://library")), in: b)
        #expect(a.destination == .playlists && b.destination == .library)
        #expect(MusicWindow().destination == .listen)
    }

    @Test(arguments: [false, true], [false, true])
    func aNewWidgetLinkRetiresAnOlderSourceCompletion(active: Bool, covered: Bool) throws {
        let window = MusicWindow(destination: .playlists)
        let routes = MusicNavigation()
        routes.update(window, active: active, covered: covered)
        let ready = window.afterDeviceSelection()
        routes.receive(try #require(URL(string: "revamped://search")), in: window)
        ready()
        #expect(window.destination == (active && !covered ? .search : .playlists))
        routes.update(window, active: true, covered: false)
        #expect(window.destination == .search)
    }

    @Test func widgetsCanOnlyOpenBareMusicRoutes() throws {
        for target in [MusicDestination.listen, .downloads, .library, .playlists, .search] {
            let exact = try #require(URL(string: "revamped://\(target.rawValue)"))
            #expect(MusicDestination(link: exact) == target)
        }
        for invalid in [
            "https://listen", "revamped://connections", "revamped://settings", "revamped://play",
            "revamped://downloads/", "revamped://library/path", "revamped://search?q=test",
            "revamped://listen#other", "revamped://listen:10", "revamped://guest@downloads",
            "revamped://%6Cisten", "revamped:listen", "revamped:///library"
        ] {
            #expect(MusicDestination(link: try #require(URL(string: invalid))) == nil)
        }
    }

    @Test func sourceCompletionDoesNotOverrideANewerSelectionOrAClosedWindow() {
        let a = MusicWindow(), b = MusicWindow()
        let routes = MusicNavigation()
        routes.update(a, active: true, covered: true)
        let ready = a.afterDeviceSelection()
        // A second selection may be rejected by a load already in progress.
        _ = a.afterDeviceSelection()
        ready()
        #expect(a.destination == .library && b.destination == .listen)
        let stale = a.afterDeviceSelection()
        a.show(.search)
        stale()
        #expect(a.destination == .search)
        let retired = b.afterDeviceSelection()
        routes.close(b)
        retired()
        #expect(b.destination == .listen)
        let latest = b.afterDeviceSelection()
        b.show(.listen)
        latest()
        #expect(b.destination == .listen)
    }

    @Test func aNewerExplicitLinkWinsAndOldWindowsLeaveNoReceivers() throws {
        let routes = MusicNavigation()
        var old: MusicWindow? = MusicWindow()
        let released = { [weak old] in old == nil }
        routes.update(try #require(old), active: true, covered: false)
        old = nil
        #expect(released())
        let window = MusicWindow()
        routes.openDownloads()
        routes.receive(try #require(URL(string: "revamped://search")), in: window)
        routes.update(window, active: true, covered: false)
        #expect(window.destination == .search)
        routes.update(window, active: true, covered: true)
        routes.receive(try #require(URL(string: "revamped://library")), in: window)
        routes.close(window)
        routes.update(window, active: true, covered: false)
        #expect(window.destination == .search)
    }

    @Test func onlyTheInitiatingWindowAndAttemptCanPresentOrCancel() {
        let a = MusicWindow(), b = MusicWindow()
        let original = PlexSignInTicket(window: a.id, attempt: UUID())
        let replacement = PlexSignInTicket(window: a.id, attempt: UUID())
        #expect(original.belongs(to: a.id, current: original))
        #expect(!original.belongs(to: b.id, current: original))
        #expect(!original.belongs(to: a.id, current: nil))
        #expect(!original.belongs(to: a.id, current: replacement))
        #expect(!replacement.belongs(to: b.id, current: replacement))
        #expect(replacement.belongs(to: a.id, current: replacement))
    }
}
