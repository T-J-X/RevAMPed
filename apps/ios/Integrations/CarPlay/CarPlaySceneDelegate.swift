import CarPlay
import UIKit

/// A native audio-template scene backed by the phone's playback authority.
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate, CPTabBarTemplateDelegate {
    private let bridge = IntegrationBridge.shared
    private weak var interfaceController: CPInterfaceController?
    private var templates = [CarPlayNavigation.Tab: CPListTemplate]()
    private var navigation: CarPlayNavigation?
    private var sceneID = UUID()
    private var cachedPage: IntegrationBridge.BrowsePage?
    private var displayedSections = [CarPlayNavigation.Tab: [CarPlayNavigation.Section]]()
    private var activeTabs: CPTabBarTemplate?
    private var observerID: UUID?
    private var preparationTask: Task<Void, Never>?
    private var selectionTask: Task<Void, Never>?

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        clearScene()
        let connection = sceneID
        self.interfaceController = interfaceController
        templates = [
            .listen: makeList(title: String(localized: "Listen"), symbol: "music.note"),
            .downloads: makeList(title: String(localized: "Downloads"), symbol: "arrow.down.circle"),
            .playlists: makeList(title: String(localized: "Playlists"), symbol: "music.note.list"),
            .nowPlaying: makeList(title: String(localized: "Now Playing"), symbol: "play.circle")
        ]
        refreshLists()
        guard let navigation, let first = templates[.listen] else { clearScene(); return }
        let root: CPTemplate
        if CPTabBarTemplate.maximumTabCount > 0 {
            let tabs = CPTabBarTemplate(templates: navigation.tabs.compactMap { templates[$0] })
            activeTabs = tabs
            tabs.delegate = self
            root = tabs
        } else {
            root = first
        }
        interfaceController.setRootTemplate(root, animated: false) { [weak self] success, _ in
            if !success, self?.sceneID == connection, self?.interfaceController === interfaceController { self?.clearScene() }
        }
        observerID = bridge.observeLibrary { [weak self] in
            guard let self, self.sceneID == connection else { return }
            self.refreshLists()
        }
        preparationTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await bridge.prepare()
                try Task.checkCancellation()
                guard sceneID == connection else { return }
                refreshLists()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, sceneID == connection else { return }
                refreshLists()
            }
        }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        guard self.interfaceController === interfaceController else { return }
        clearScene()
    }

    func tabBarTemplate(_ tabBarTemplate: CPTabBarTemplate, didSelect selectedTemplate: CPTemplate) {
        guard activeTabs === tabBarTemplate else { return }
        refreshLists()
    }

    private func makeList(title: String, symbol: String) -> CPListTemplate {
        let template = CPListTemplate(title: title, sections: [])
        template.tabTitle = title
        template.tabImage = UIImage(systemName: symbol)
        return template
    }

    private func refreshLists() {
        // A scene installed with a single list root cannot grow a tab bar
        // without replacing the root. Keep its fallback choices together.
        let singleListRoot = navigation != nil && activeTabs == nil
        let next = CarPlayNavigation(maximumTabs: singleListRoot ? 1 : CPTabBarTemplate.maximumTabCount,
                                     maximumItems: CPListTemplate.maximumItemCount,
                                     maximumSections: CPListTemplate.maximumSectionCount)
        let page = bridge.browse(limit: next.maximumItems)
        guard cachedPage != page || navigation != next else { return }
        let scopeChanged = cachedPage?.scope != page?.scope
        cachedPage = page
        navigation = next
        if let tabs = activeTabs {
            let nextTemplates = next.tabs.compactMap { templates[$0] }
            if tabs.templates.count != nextTemplates.count { tabs.updateTemplates(nextTemplates) }
        }
        for (tab, list) in templates {
            let sections = next.sections(for: tab, page: page)
            let empty = emptyMessage(for: tab, page: page)
            list.emptyViewTitleVariants = [empty.title]
            list.emptyViewSubtitleVariants = [empty.hint]
            // Preserve focus when only a different list changed. Even equal
            // titles need new handlers when the user or session changes.
            guard scopeChanged || displayedSections[tab] != sections else { continue }
            displayedSections[tab] = sections
            guard let scope = page?.scope else {
                list.updateSections([])
                continue
            }
            list.updateSections(sections.map { section in
                let items: [any CPListTemplateItem] = section.choices.map {
                    makeItem($0, scope: scope, merged: section.shelf == nil)
                }
                let label = sections.count > 1 || section.shelf == .recent ||
                    section.shelf == .favourites || section.shelf == .saved ? header(for: section.shelf) : nil
                return CPListSection(items: items, header: label, sectionIndexTitle: nil)
            })
        }
    }

    private func emptyMessage(for tab: CarPlayNavigation.Tab,
                              page: IntegrationBridge.BrowsePage?) -> (title: String, hint: String) {
        let parked = String(localized: "Check your library when safely parked.")
        guard page != nil else { return (String(localized: "Library unavailable"), parked) }
        switch tab {
        case .listen:
            if navigation?.tabs.contains(.downloads) == true, hasDownloads {
                return (String(localized: "No songs available"), String(localized: "Choose music in Downloads."))
            }
            return (String(localized: "No songs available"), parked)
        case .downloads:
            if bridge.selectedDeviceContextID != nil {
                return (String(localized: "Your music is on this device"), String(localized: "Choose a song in Listen."))
            }
            return (String(localized: "No downloads available"), parked)
        case .playlists:
            return (String(localized: "No playlists available"), String(localized: "Choose a song in Listen."))
        case .nowPlaying:
            return (String(localized: "Nothing playing"), String(localized: "Choose a song to start listening."))
        }
    }

    private var hasDownloads: Bool {
        guard let rows = cachedPage?.rows else { return false }
        return !rows.offline.isEmpty || rows.saved.contains { $0.availableCount > 0 }
    }

    private func header(for shelf: CarPlayNavigation.Shelf?) -> String? {
        switch shelf {
        case .recent: String(localized: "Recently played")
        case .favourites: String(localized: "Favourites")
        case .songs: String(localized: "Songs")
        case .saved: String(localized: "Downloaded playlists")
        case .offline: String(localized: "Downloaded songs")
        case .playlists: String(localized: "Playlists")
        case .nowPlaying, nil: nil
        }
    }

    private func makeItem(_ choice: CarPlayNavigation.Choice, scope: IntegrationBridge.BrowseScope,
                          merged: Bool) -> CPListItem {
        let connection = sceneID
        let item: CPListItem
        switch choice {
        case .song(let track, let source):
            let detail: String
            switch source {
            case .recent where merged: detail = String(localized: "Recently played · \(track.artist)")
            case .favourites where merged: detail = String(localized: "Favourite · \(track.artist)")
            case .offline where merged: detail = String(localized: "Downloaded · \(track.artist)")
            default: detail = track.artist
            }
            item = CPListItem(text: track.title, detailText: detail)
        case .playlist(let playlist):
            let count = playlist.trackCount
            let detail = count == 1 ? String(localized: "1 song") : String(localized: "\(count) songs")
            item = CPListItem(text: playlist.title, detailText: detail)
            item.isEnabled = count > 0
        case .saved(let saved):
            let detail = saved.availableCount > 0
                ? String(localized: "\(saved.availableCount) of \(saved.totalCount) available offline")
                : String(localized: "No songs available offline")
            item = CPListItem(text: saved.title, detailText: detail)
            item.isEnabled = saved.availableCount > 0
        case .nowPlaying:
            item = CPListItem(text: String(localized: "Now Playing"), detailText: String(localized: "Playback controls"))
        }
        item.handler = { [weak self] _, completion in
            guard let self, self.sceneID == connection else {
                completion()
                return
            }
            guard scope == self.bridge.browseScope else {
                self.refreshLists()
                completion()
                return
            }
            if case .nowPlaying = choice {
                self.showNowPlaying()
                completion()
                return
            }
            self.runSelection(choice, in: scope, completion: completion)
        }
        return item
    }

    private func runSelection(_ choice: CarPlayNavigation.Choice, in scope: IntegrationBridge.BrowseScope,
                              completion: @escaping () -> Void) {
        let connection = sceneID
        selectionTask?.cancel()
        selectionTask = Task { [weak self, bridge] in
            defer { completion() }
            do {
                try Task.checkCancellation()
                switch choice {
                case .song(let track, let source): try await bridge.playTrack(id: track.id, from: source, in: scope)
                case .playlist(let playlist): try await bridge.playPlaylist(id: playlist.id, in: scope)
                case .saved(let saved): try await bridge.playSavedPlaylist(saved, in: scope)
                case .nowPlaying: return
                }
                try Task.checkCancellation()
                guard let self, self.sceneID == connection, bridge.browseScope == scope else { return }
                self.showNowPlaying()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self, self.sceneID == connection else { return }
                self.refreshLists()
                guard bridge.browseScope == scope else { return }
                switch choice {
                case .saved, .song(_, .offline):
                    self.showFailure("Download unavailable. Choose other music.")
                default:
                    if self.navigation?.tabs.contains(.downloads) == true, self.hasDownloads {
                        self.showFailure("Music unavailable. Try Downloads.")
                    } else {
                        self.showFailure("Music unavailable. Choose another song.")
                    }
                }
            }
        }
    }

    private func showNowPlaying() {
        guard bridge.hasQueue, let interfaceController,
              interfaceController.topTemplate !== CPNowPlayingTemplate.shared else { return }
        interfaceController.pushTemplate(CPNowPlayingTemplate.shared, animated: true) { _, _ in }
    }

    private func showFailure(_ message: LocalizedStringResource) {
        guard let interfaceController, interfaceController.presentedTemplate == nil else { return }
        let connection = sceneID
        let dismiss = CPAlertAction(title: String(localized: "OK"), style: .default) { [weak self] _ in
            guard self?.sceneID == connection else { return }
            self?.interfaceController?.dismissTemplate(animated: true) { _, _ in }
        }
        let alert = CPAlertTemplate(titleVariants: [String(localized: message)], actions: [dismiss])
        interfaceController.presentTemplate(alert, animated: true) { _, _ in }
    }

    private func clearScene() {
        sceneID = UUID()
        cachedPage = nil
        displayedSections.removeAll()
        activeTabs?.delegate = nil
        activeTabs = nil
        preparationTask?.cancel()
        preparationTask = nil
        selectionTask?.cancel()
        selectionTask = nil
        if let observerID { bridge.removeObserver(observerID) }
        observerID = nil
        interfaceController = nil
        navigation = nil
        for list in templates.values { list.updateSections([]) }
        templates.removeAll()
    }
}
