import CarPlay
import UIKit

/// A native audio-template scene backed by the phone's playback authority.
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate, CPTabBarTemplateDelegate {
    private let bridge = IntegrationBridge.shared
    private weak var interfaceController: CPInterfaceController?
    private var libraryTemplate: CPListTemplate?
    private var downloadsTemplate: CPListTemplate?
    private var playlistsTemplate: CPListTemplate?
    private var nowPlayingTemplate: CPListTemplate?
    private var observerID: UUID?
    private var preparationTask: Task<Void, Never>?
    private var selectionTask: Task<Void, Never>?

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        clearScene()
        self.interfaceController = interfaceController
        let library = makeList(title: String(localized: "Library"), symbol: "music.note.list")
        let playlists = makeList(title: String(localized: "Playlists"), symbol: "music.note.list")
        let downloads = makeList(title: String(localized: "Downloads"), symbol: "arrow.down.circle")
        let nowPlaying = makeList(title: String(localized: "Now Playing"), symbol: "play.circle")
        libraryTemplate = library
        playlistsTemplate = playlists
        downloadsTemplate = downloads
        nowPlayingTemplate = nowPlaying
        refreshLists()
        let templates = [library, playlists, downloads, nowPlaying]
        let tabs = CPTabBarTemplate(templates: Array(templates.prefix(CPTabBarTemplate.maximumTabCount)))
        tabs.delegate = self
        interfaceController.setRootTemplate(tabs, animated: false) { [weak self] success, _ in
            if !success, self?.interfaceController === interfaceController { self?.clearScene() }
        }
        observerID = bridge.observeLibrary { [weak self] in self?.refreshLists() }
        preparationTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await bridge.prepare()
                try Task.checkCancellation()
                refreshLists()
            } catch is CancellationError {
                return
            } catch {
                libraryTemplate?.emptyViewTitleVariants = [String(localized: "Library unavailable")]
            }
        }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        clearScene()
    }

    func tabBarTemplate(_ tabBarTemplate: CPTabBarTemplate, didSelect selectedTemplate: CPTemplate) {
        refreshLists()
    }

    private func makeList(title: String, symbol: String) -> CPListTemplate {
        let template = CPListTemplate(title: title, sections: [])
        template.tabTitle = title
        template.tabImage = UIImage(systemName: symbol)
        template.emptyViewTitleVariants = [String(localized: "No music available")]
        template.emptyViewSubtitleVariants = [String(localized: "Open RevAMPed on your iPhone when safely parked.")]
        return template
    }

    private func refreshLists() {
        libraryTemplate?.updateSections(trackSections(bridge.tracks, offlineOnly: false))
        downloadsTemplate?.updateSections(trackSections(bridge.offlineTracks, offlineOnly: true))
        downloadsTemplate?.emptyViewTitleVariants = [String(localized: "No downloaded tracks")]
        let playlists = bridge.playlists.prefix(CPListTemplate.maximumItemCount).map { playlist in
            let item = CPListItem(text: playlist.title, detailText: String(localized: "\(playlist.trackCount) tracks"))
            item.isEnabled = playlist.trackCount > 0
            item.handler = { [weak self] _, completion in
                guard let self else { completion(); return }
                self.runSelection(completion: completion) { [bridge = self.bridge] in
                    try await bridge.playPlaylist(id: playlist.id)
                }
            }
            return item
        }
        playlistsTemplate?.updateSections(playlists.isEmpty ? [] : [CPListSection(items: playlists)])
        let nowPlaying = CPListItem(
            text: String(localized: "Now Playing"),
            detailText: bridge.hasQueue ? String(localized: "Open playback controls") : String(localized: "Choose music to start listening")
        )
        nowPlaying.isEnabled = bridge.hasQueue
        nowPlaying.handler = { [weak self] _, completion in
            self?.showNowPlaying()
            completion()
        }
        nowPlayingTemplate?.updateSections([CPListSection(items: [nowPlaying])])
    }

    private func trackSections(_ tracks: [IntegrationTrack], offlineOnly: Bool) -> [CPListSection] {
        let items = tracks.prefix(CPListTemplate.maximumItemCount).map { track in
            let item = CPListItem(text: track.title, detailText: track.artist)
            item.handler = { [weak self] _, completion in
                guard let self else { completion(); return }
                self.runSelection(completion: completion) { [bridge = self.bridge] in
                    try await bridge.playTrack(id: track.id, offlineOnly: offlineOnly)
                }
            }
            return item
        }
        return items.isEmpty ? [] : [CPListSection(items: items)]
    }

    private func runSelection(
        completion: @escaping () -> Void,
        operation: @escaping @MainActor () async throws -> Void
    ) {
        selectionTask?.cancel()
        selectionTask = Task { [weak self] in
            defer { completion() }
            do {
                try await operation()
                try Task.checkCancellation()
                self?.showNowPlaying()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                let message = (error as? IntegrationError)?.localizedStringResource
                    ?? IntegrationError.playbackUnavailable.localizedStringResource
                self?.showFailure(message)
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
        let dismiss = CPAlertAction(title: String(localized: "OK"), style: .default) { [weak self] _ in
            self?.interfaceController?.dismissTemplate(animated: true) { _, _ in }
        }
        let alert = CPAlertTemplate(titleVariants: [String(localized: message)], actions: [dismiss])
        interfaceController.presentTemplate(alert, animated: true) { _, _ in }
    }

    private func clearScene() {
        preparationTask?.cancel()
        preparationTask = nil
        selectionTask?.cancel()
        selectionTask = nil
        if let observerID { bridge.removeObserver(observerID) }
        observerID = nil
        interfaceController = nil
        libraryTemplate = nil
        playlistsTemplate = nil
        downloadsTemplate = nil
        nowPlayingTemplate = nil
    }
}
