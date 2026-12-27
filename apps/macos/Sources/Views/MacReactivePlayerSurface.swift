import PlaybackKit
import RevAMPedDomain
import SwiftUI

/// Remount this presentation at the library boundary; the app's player remains shared.
struct MacReactiveEqualizerHost<Controls: View>: View {
    let model: MacAppModel
    @ViewBuilder let controls: () -> Controls
    @Environment(\.openWindow) private var openWindow
    @AppStorage("animateArtworkBackgrounds") private var animateArtworkBackgrounds = true
    @AppStorage("useArtworkColors") private var useArtworkColors = true
    @State private var requesterID = UUID()
    @State private var showsOutput = false

    private var chooseOutputAction: (@MainActor () -> Void)? {
        guard model.outputRouting != nil else { return nil }
        return { showsOutput = true }
    }

    var body: some View {
        ReactiveEqualizerSurface(
            subtitle: model.transport.currentTrack?.title,
            colors: MacReactivePlayerPresentation.colors(useArtworkColors ? model.selectedPalette : nil),
            reactionEnabled: animateArtworkBackgrounds && !showsOutput && model.transport.isActivelyPlaying,
            showsMeasuredLevels: !showsOutput,
            readSignal: { MacReactivePlayerPresentation.signal(model) },
            setLevelDemand: { model.setVisualizationEnabled($0, requester: requesterID) },
            openMiniPlayer: { openWindow(id: "mini-player") },
            chooseOutput: chooseOutputAction,
            controls: controls
        )
        .sheet(isPresented: $showsOutput) { MacAudioOutputPickerView(model: model) }
        .onDisappear { model.setVisualizationEnabled(false, requester: requesterID) }
    }
}

/// Decorative leaf for the existing mini-player; owns only a window observation and demand ID.
struct MacReactiveMiniBackdrop: View {
    let model: MacAppModel
    @AppStorage("animateArtworkBackgrounds") private var animateArtworkBackgrounds = true
    @AppStorage("useArtworkColors") private var useArtworkColors = true
    @State private var requesterID = UUID()
    @State private var window = EQOwnWindowController()

    var body: some View {
        ReactiveMiniPlayerBackdrop(
            colors: MacReactivePlayerPresentation.colors(useArtworkColors ? model.selectedPalette : nil),
            windowController: window,
            reactionEnabled: animateArtworkBackgrounds && model.transport.isActivelyPlaying,
            readSignal: { MacReactivePlayerPresentation.signal(model) },
            setLevelDemand: { model.setVisualizationEnabled($0, requester: requesterID) }
        )
        .background { EQOwnWindowAccessor(controller: window).frame(width: 0, height: 0) }
        .onDisappear { model.setVisualizationEnabled(false, requester: requesterID) }
    }
}

private enum MacReactivePlayerPresentation {
    @MainActor
    static func signal(_ model: MacAppModel) -> EQReactiveSignal {
        let transport = model.transport
        let playback: EQReactiveSignal.PlaybackState = transport.isActivelyPlaying ? .playing
            : transport.isPreparing || transport.isPlaying ? .waiting
            : transport.currentTrack == nil ? .idle : .paused
        return MacReactiveAudioSignal.make(state: transport.visualization.state,
                                           libraryContextID: model.libraryPresentationID,
                                           currentOccurrenceID: transport.currentEntryID,
                                           playback: playback,
                                           canUseLibrary: model.canUseSelectedLibrary)
    }

    static func colors(_ palette: ArtworkPalette?) -> EQReactiveColors {
        guard let palette else { return .init(primary: MacPalette.azure, secondary: MacPalette.orchid) }
        return .init(primary: Color(red: palette.primary.red, green: palette.primary.green, blue: palette.primary.blue),
                     secondary: Color(red: palette.accent.red, green: palette.accent.green, blue: palette.accent.blue))
    }
}
