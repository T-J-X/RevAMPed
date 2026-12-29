import AppKit
import AppIntents
import DesignSystem
import LibraryStore
import SwiftUI

/// All windows observe this app-owned model; a window never constructs a player.
@main
struct RevAMPedMacApp: App {
    @NSApplicationDelegateAdaptor(MacApplicationDelegate.self) private var appDelegate
    @State private var model: MacAppModel
    @State private var appIconController: MacAppIconController
    @AppStorage("appearance") private var appearance = "system"
    @Environment(\.openWindow) private var openWindow

    init() {
        let appModel = MacAppModel()
        model = appModel
        let iconController = MacAppIconController(defaults: .standard, native: .live())
        appIconController = iconController
        appDelegate.appIconController = iconController
        appDelegate.listeningHistory = appModel.listeningHistory
        AppDependencyManager.shared.add(dependency: appModel)
        appDelegate.shortcutCatalogObserver = MacShortcutCatalogObserver(model: appModel) {
            MacPlaybackShortcuts.updateAppShortcutParameters()
        }
    }

    private var colorScheme: ColorScheme? {
        switch appearance {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    var body: some Scene {
        WindowGroup("RevAMPed", id: "library") {
            MacLibraryView(model: model, showMusicImport: { openWindow(id: "music-import") })
                .id(model.libraryPresentationID)
                .task { await model.start() }
                .environment(\.prismPalette, model.selectedPalette)
                .preferredColorScheme(colorScheme)
        }
        .defaultSize(width: 1240, height: 820)
        .commands { MacPlaybackCommands(model: model) }

        Window("Now Playing", id: "now-playing") {
            MacNowPlayingView(model: model)
                .id(model.libraryPresentationID)
                .task { await model.start() }
                .environment(\.prismPalette, model.selectedPalette)
                .preferredColorScheme(colorScheme)
        }
        .defaultSize(width: 1100, height: 780)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Window("Add Your Music", id: "music-import") {
            MacLocalMusicImportView(model: model)
                .environment(\.prismPalette, model.selectedPalette)
                .preferredColorScheme(colorScheme)
        }
        .defaultSize(width: 640, height: 500)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Window("Mini Player", id: "mini-player") {
            MacMiniPlayer(model: model)
                .id(model.libraryPresentationID)
                .task { await model.start() }
                .environment(\.prismPalette, model.selectedPalette)
                .preferredColorScheme(colorScheme)
        }
        .defaultSize(width: 420, height: 220)
        .windowResizability(.contentSize)

        Window("Equalizer", id: "equalizer") {
            MacEqualizerView(model: model)
                .id(model.libraryPresentationID)
                .task { await model.start() }
                .environment(\.prismPalette, model.selectedPalette)
                .preferredColorScheme(colorScheme)
        }
        .defaultSize(width: 860, height: 760)

        Window("Command Search", id: "command-search") {
            MacCommandSearchView(model: model)
                .id(model.libraryPresentationID)
                .task { await model.start() }
                .environment(\.prismPalette, model.selectedPalette)
                .preferredColorScheme(colorScheme)
        }
        .defaultSize(width: 650, height: 560)

        Window("Visualizer", id: "visualizer") {
            MacVisualizerView(model: model)
                .id(model.libraryPresentationID)
                .task { await model.start() }
                .environment(\.prismPalette, model.selectedPalette)
                .preferredColorScheme(colorScheme)
        }
        .defaultSize(width: 960, height: 680)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Settings {
            MacSettingsView(model: model)
                .environment(appIconController)
                .task { await model.start() }
                .environment(\.prismPalette, model.selectedPalette)
                .preferredColorScheme(colorScheme)
        }
    }
}

/// Closing a window keeps the listening session alive; Quit ends playback.
@MainActor
final class MacApplicationDelegate: NSObject, NSApplicationDelegate {
    weak var listeningHistory: PrivateListeningHistory?
    var appIconController: MacAppIconController?
    var shortcutCatalogObserver: MacShortcutCatalogObserver?

    func applicationDidFinishLaunching(_ notification: Notification) {
        appIconController?.applySavedChoiceAtLaunch()
        shortcutCatalogObserver?.start()
    }

    // One app-wide refresh. Opening another player or Settings window is not a new session.
    func applicationDidBecomeActive(_ notification: Notification) {
        listeningHistory?.refreshOnForeground()
    }

    func applicationWillTerminate(_ notification: Notification) {
        listeningHistory = nil
        shortcutCatalogObserver?.stop()
        shortcutCatalogObserver = nil
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct MacPlaybackCommands: Commands {
    let model: MacAppModel
    @FocusedValue(\.macSelection) private var selection

    var body: some Commands {
        CommandMenu("Playback") {
            Button("Play Selection Now") { selection?.play() }
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(model.isDemo || (selection?.count ?? 0) == 0)
            Button("Play Selection Next") { selection?.playNext() }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(model.isDemo || selection?.canAppend != true)
            Button("Add Selection to Queue") { selection?.enqueue() }
                .keyboardShortcut(.return, modifiers: [.command, .option])
                .disabled(model.isDemo || selection?.canAppend != true)
            Divider()
            MacCommandMenuButton(command: .nowPlaying, model: model)
                .keyboardShortcut("l", modifiers: [.command, .option])
            MacCommandMenuButton(command: .equalizer, model: model)
                .keyboardShortcut("e", modifiers: [.command, .option])
            MacCommandMenuButton(command: .visualizer, model: model)
                .keyboardShortcut("v", modifiers: [.command, .option])
            Divider()
            MacCommandMenuButton(command: .playPause, model: model)
                .keyboardShortcut("p", modifiers: [.command, .option])
            MacCommandMenuButton(command: .next, model: model)
                .keyboardShortcut("n", modifiers: [.command, .option])
            MacCommandMenuButton(command: .previous, model: model)
                .keyboardShortcut("b", modifiers: [.command, .option])
            // Command Search can close the last window while its Play is pending.
            // Leave Escape and Command-period to dialogs and sheets.
            if let request = model.pendingSavedPlayID {
                Button("Cancel Saved Music Check") { model.cancelSavedPlayCheck(request) }
                    .keyboardShortcut(".", modifiers: [.command, .option])
            }
        }
        CommandGroup(after: .windowArrangement) {
            MacCommandMenuButton(command: .miniPlayer, model: model)
                .keyboardShortcut("m", modifiers: [.command, .shift])
        }
        CommandGroup(after: .newItem) {
            MacCommandMenuButton(command: .addMusic, model: model)
                .keyboardShortcut("o", modifiers: [.command])
            MacCommandMenuButton(command: .commandSearch, model: model)
                .keyboardShortcut("k", modifiers: [.command])
            MacCommandMenuButton(command: .refresh, model: model)
                .keyboardShortcut("r", modifiers: [.command])
        }
        CommandGroup(after: .appSettings) {
            MacCommandMenuButton(command: .connectedServices, model: model)
        }
    }
}
