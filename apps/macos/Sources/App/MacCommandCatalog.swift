import Foundation
import SwiftUI

/// Native entry points shared by menus and Command Search; playback stays in MacAppModel.
enum MacCommandCatalog: CaseIterable, Hashable {
    case addMusic, nowPlaying, equalizer, visualizer, miniPlayer
    case playPause, next, previous, refresh, profile, settings, commandSearch

    var title: LocalizedStringResource {
        switch self {
        case .addMusic: "Add Music Files"
        case .nowPlaying: "Now Playing"
        case .equalizer: "Equalizer"
        case .visualizer: "Visualizer"
        case .miniPlayer: "Mini Player"
        case .playPause: "Play / Pause"
        case .next: "Next Track"
        case .previous: "Previous Track"
        case .refresh: "Refresh Library"
        case .profile: "Choose Plex Profile"
        case .settings: "Settings"
        case .commandSearch: "Command Search"
        }
    }

    @MainActor
    func menuTitle(in model: MacAppModel) -> LocalizedStringResource {
        switch self {
        case .addMusic: "Add Music Files…"
        case .nowPlaying: "Now Playing…"
        case .equalizer: "Equalizer…"
        case .visualizer: "Visualizer…"
        case .profile: "Choose Plex Profile…"
        case .commandSearch: "Command Search…"
        case .playPause: model.transport.isPlaying ? "Pause" : "Play"
        default: title
        }
    }

    var symbol: String {
        switch self {
        case .addMusic: "plus"
        case .nowPlaying: "music.note"
        case .equalizer: "slider.vertical.3"
        case .visualizer: "sparkles"
        case .miniPlayer: "pip"
        case .playPause: "playpause"
        case .next: "forward.end"
        case .previous: "backward.end"
        case .refresh: "arrow.clockwise"
        case .profile: "person.crop.circle"
        case .settings: "gearshape"
        case .commandSearch: "command"
        }
    }

    @MainActor
    func isAvailable(in model: MacAppModel) -> Bool {
        switch self {
        case .addMusic: model.canImportMusic
        case .playPause:
            if let track = model.transport.currentTrack, model.canUseSelectedLibrary {
                model.transport.isPlaying || model.canPlay(track)
            } else { false }
        case .next, .previous: model.canUseSelectedLibrary && model.transport.currentTrack != nil
        case .refresh: model.canUseSelectedLibrary && !model.isBusy && !model.isDemo
        case .profile: model.hasLinkedPlexAccount && !model.isSelectingHomeProfile
        default: true
        }
    }

    @MainActor
    func detail(in model: MacAppModel) -> LocalizedStringResource {
        switch self {
        case .addMusic:
            if !model.isUsingDeviceLibrary { return "Choose On this Mac to add your original music files." }
            if !model.canImportMusic { return "Wait for the library or current import to finish." }
            return "Add original music files to On this Mac"
        case .nowPlaying: return "Open the current song, artwork and listening controls"
        case .equalizer: return "Shape your sound with ten bands and saved presets"
        case .visualizer: return "Open optional artwork motion · Off, Full HD or 4K"
        case .miniPlayer: return "Keep playback controls close while you work"
        case .playPause:
            if model.transport.currentTrack == nil { return "Choose a recording to start a listening session." }
            if !isAvailable(in: model) { return "Audio is unavailable. Check the selected library and original file." }
            return "Control the current listening session"
        case .next, .previous:
            if !isAvailable(in: model) { return "Choose an available music library and start a listening session." }
            return self == .next ? "Move to the next song in your queue" : "Restart the song or return to the previous track"
        case .refresh:
            if model.isDemo { return "Sample music · browsing only" }
            if !model.canUseSelectedLibrary { return "Choose an available music library to refresh." }
            if model.isBusy { return "Wait for the library to finish loading." }
            return model.isUsingDeviceLibrary ? "Check originals in On this Mac" : "Check Plex for your music"
        case .profile:
            if !model.hasLinkedPlexAccount { return "Connect your Plex account to choose a profile." }
            if model.isSelectingHomeProfile { return "A Plex profile is still being selected." }
            return "Select or unlock your own Plex Home profile"
        case .settings: return "Appearance and your music library"
        case .commandSearch: return "Find loaded songs, device albums, playlists and app commands"
        }
    }

    /// True means the existing authority accepted the command, not that audio has started.
    @MainActor
    @discardableResult
    func perform(in model: MacAppModel, expectedContextID: UUID,
                 openWindow: OpenWindowAction, openSettings: OpenSettingsAction) -> Bool {
        guard model.libraryPresentationID == expectedContextID, isAvailable(in: model) else { return false }
        switch self {
        case .addMusic: openWindow(id: "music-import")
        case .nowPlaying: openWindow(id: "now-playing")
        case .equalizer: openWindow(id: "equalizer")
        case .visualizer: openWindow(id: "visualizer")
        case .miniPlayer: openWindow(id: "mini-player")
        case .playPause: model.togglePlayback()
        case .next: model.next()
        case .previous: model.previous()
        case .refresh: model.refresh()
        case .settings: openSettings()
        case .commandSearch: openWindow(id: "command-search")
        case .profile:
            // This explicitly requested flow can itself change the library context.
            // Its native presenter owns progress and sanitized errors after navigation.
            Task {
                guard model.libraryPresentationID == expectedContextID, isAvailable(in: model),
                      !Task.isCancelled else { return }
                await model.presentProfilePicker()
                if model.showProfilePicker { openWindow(id: "plex-profile") }
            }
        }
        return true
    }
}

@MainActor
struct MacCommandMenuButton: View {
    let command: MacCommandCatalog
    let model: MacAppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button {
            command.perform(in: model, expectedContextID: model.libraryPresentationID,
                            openWindow: openWindow, openSettings: openSettings)
        } label: {
            Label {
                Text(command.menuTitle(in: model))
            } icon: {
                Image(systemName: command.symbol)
            }
        }
        .disabled(!command.isAvailable(in: model))
        .help(command.detail(in: model))
    }
}
