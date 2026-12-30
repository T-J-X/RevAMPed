import AppKit
import SwiftUI

/// Colors supplied by the existing selected-artwork palette authority; no extraction occurs here.
public struct EQReactiveColors {
    public let primary: Color
    public let secondary: Color

    public init(primary: Color, secondary: Color) {
        self.primary = primary
        self.secondary = secondary
    }
}

/// Native EQ chrome around the host's actual controls, with no duplicated settings/DSP model.
@MainActor
public struct ReactiveEqualizerSurface<Controls: View>: View {
    private let subtitle: String?
    private let colors: EQReactiveColors
    private let reactionEnabled: Bool
    private let showsMeasuredLevels: Bool
    private let readSignal: @MainActor () -> EQReactiveSignal
    private let setLevelDemand: @MainActor (Bool) -> Void
    private let openMiniPlayer: @MainActor () -> Void
    private let chooseOutput: (@MainActor () -> Void)?
    private let controls: Controls
    @State private var windowController = EQOwnWindowController()

    /// Demand must call the existing requester API with one stable UUID belonging to this surface.
    /// readSignal must read the authority's Observable evaluation/expiry state inside the leaf.
    /// The existing sampler must invalidate that state when a held frame expires, even if numeric
    /// levels/sequence stop changing; this surface neither runs a clock nor refreshes frame stamps.
    public init(subtitle: String? = nil, colors: EQReactiveColors, reactionEnabled: Bool = true,
                showsMeasuredLevels: Bool = true,
                readSignal: @escaping @MainActor () -> EQReactiveSignal,
                setLevelDemand: @escaping @MainActor (Bool) -> Void,
                openMiniPlayer: @escaping @MainActor () -> Void,
                chooseOutput: (@MainActor () -> Void)? = nil,
                @ViewBuilder controls: () -> Controls) {
        self.subtitle = subtitle
        self.colors = colors
        self.reactionEnabled = reactionEnabled
        self.showsMeasuredLevels = showsMeasuredLevels
        self.readSignal = readSignal
        self.setLevelDemand = setLevelDemand
        self.openMiniPlayer = openMiniPlayer
        self.chooseOutput = chooseOutput
        self.controls = controls()
    }

    public var body: some View {
        VStack(spacing: 16) {
            EQFunctionalHeader(subtitle: subtitle, windowController: windowController,
                               openMiniPlayer: openMiniPlayer, chooseOutput: chooseOutput)
                .padding(.horizontal, 20)
                .padding(.top, 20)

            if showsMeasuredLevels {
                EQNativeSignalLeaf(readSignal: readSignal, windowController: windowController,
                                   wantsDecoration: false, wantsMeasuredFeedback: true) { presentation in
                    EQMeasuredLevelLabel(presentation: presentation)
                }
                .padding(.horizontal, 20)
            }

            ScrollView {
                controls
                    .frame(maxWidth: 1_080)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
            }
        }
        .background {
            EQNativeSignalLeaf(readSignal: readSignal, windowController: windowController,
                               wantsDecoration: reactionEnabled, wantsMeasuredFeedback: false) { presentation in
                EQReactionField(colors: colors, presentation: presentation, compact: false)
            }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        }
        .background {
            EQNativeSignalLeaf(readSignal: readSignal, windowController: windowController,
                               wantsDecoration: reactionEnabled, wantsMeasuredFeedback: showsMeasuredLevels) { presentation in
                EQDemandBridge(requestsLevels: presentation.requestsLevels, setDemand: setLevelDemand)
            }
            .frame(width: 0, height: 0)
        }
        .background { EQOwnWindowAccessor(controller: windowController).frame(width: 0, height: 0) }
        .accessibilityIdentifier("reactive-equalizer-surface")
    }
}

/// Reusable visual leaf for the existing mini-player; it creates no scene or transport.
@MainActor
public struct ReactiveMiniPlayerBackdrop: View {
    private let colors: EQReactiveColors
    private let windowController: EQOwnWindowController
    private let readSignal: @MainActor () -> EQReactiveSignal
    private let setLevelDemand: @MainActor (Bool) -> Void
    private let reactionEnabled: Bool
    private let hasVisibleMeasuredFeedback: Bool

    /// Its host owns one window accessor and one stable shared-playback requester UUID.
    /// readSignal has the same observed evaluation/expiry requirement as the EQ surface.
    public init(colors: EQReactiveColors, windowController: EQOwnWindowController,
                reactionEnabled: Bool = true, hasVisibleMeasuredFeedback: Bool = false,
                readSignal: @escaping @MainActor () -> EQReactiveSignal,
                setLevelDemand: @escaping @MainActor (Bool) -> Void) {
        self.colors = colors
        self.windowController = windowController
        self.reactionEnabled = reactionEnabled
        self.hasVisibleMeasuredFeedback = hasVisibleMeasuredFeedback
        self.readSignal = readSignal
        self.setLevelDemand = setLevelDemand
    }

    public var body: some View {
        EQNativeSignalLeaf(readSignal: readSignal, windowController: windowController,
                           wantsDecoration: reactionEnabled, wantsMeasuredFeedback: hasVisibleMeasuredFeedback) { presentation in
            EQReactionField(colors: colors, presentation: presentation, compact: true)
                .background { EQDemandBridge(requestsLevels: presentation.requestsLevels, setDemand: setLevelDemand) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Discoverable native options for the existing singleton mini-player, using real host commands.
@MainActor
public struct ReactiveMiniPlayerActions: View {
    private let openEqualizer: @MainActor () -> Void
    private let openLibrary: @MainActor () -> Void
    private let openNowPlaying: (@MainActor () -> Void)?
    private let chooseOutput: (@MainActor () -> Void)?

    /// Missing optional host commands are absent, rather than unfinished disabled buttons.
    public init(openEqualizer: @escaping @MainActor () -> Void, openLibrary: @escaping @MainActor () -> Void,
                openNowPlaying: (@MainActor () -> Void)? = nil, chooseOutput: (@MainActor () -> Void)? = nil) {
        self.openEqualizer = openEqualizer
        self.openLibrary = openLibrary
        self.openNowPlaying = openNowPlaying
        self.chooseOutput = chooseOutput
    }

    public var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button("Equalizer", systemImage: "slider.vertical.3", action: openEqualizer)
                    .help(Text("Open the equalizer for this listening session."))
                if let openNowPlaying {
                    Button("Now Playing", systemImage: "play.rectangle", action: openNowPlaying)
                }
                Menu {
                    Button("Open Library", systemImage: "music.note.house", action: openLibrary)
                    if let chooseOutput {
                        Button("Choose Output…", systemImage: "speaker.wave.2", action: chooseOutput)
                    }
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .accessibilityLabel(Text("Mini-player options"))
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
        .accessibilityIdentifier("mini-player-window-options")
    }
}

@MainActor
private struct EQFunctionalHeader: View {
    let subtitle: String?
    let windowController: EQOwnWindowController
    let openMiniPlayer: @MainActor () -> Void
    let chooseOutput: (@MainActor () -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Equalizer", comment: "Heading for the ten-band audio equalizer window.")
                    .font(.title.weight(.bold))
                    .fontDesign(.rounded)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .help(subtitle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            EQWindowActions(windowController: windowController, openMiniPlayer: openMiniPlayer, chooseOutput: chooseOutput)
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }
}

@MainActor
private struct EQWindowActions: View {
    let windowController: EQOwnWindowController
    let openMiniPlayer: @MainActor () -> Void
    let chooseOutput: (@MainActor () -> Void)?

    var body: some View {
        HStack(spacing: 14) {
            if windowController.state.isAttached && windowController.state.supportsFullScreen {
                Button {
                    windowController.toggleFullScreen()
                } label: {
                    Label(windowController.state.isFullScreen ? "Exit Full Screen" : "Full Screen",
                          systemImage: windowController.state.isFullScreen
                            ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }
                .accessibilityIdentifier("equalizer-toggle-full-screen")
                .help(Text("Use the whole screen for this equalizer window."))
            }
            Menu {
                Button("Mini Player", systemImage: "rectangle.compress.vertical", action: openMiniPlayer)
                if let chooseOutput {
                    Button("Choose Output…", systemImage: "speaker.wave.2", action: chooseOutput)
                }
            } label: {
                Label("Window Options", systemImage: "ellipsis")
                    .labelStyle(.iconOnly)
                    .contentShape(.rect)
            }
            .accessibilityLabel(Text("Equalizer window options"))
        }
        .buttonStyle(.plain)
        .controlSize(.regular)
    }
}

@MainActor
private struct EQNativeSignalLeaf<Content: View>: View {
    let readSignal: @MainActor () -> EQReactiveSignal
    let windowController: EQOwnWindowController
    let wantsDecoration: Bool
    let wantsMeasuredFeedback: Bool
    @ViewBuilder let content: (EQReactivePresentation) -> Content
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isVisible = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var thermalState = ProcessInfo.processInfo.thermalState

    var body: some View {
        let window = windowController.state
        let conditions = EQReactiveConditions(
            wantsDecoration: wantsDecoration, wantsMeasuredFeedback: wantsMeasuredFeedback,
            isVisible: isVisible && window.isVisible, isWindowActive: window.isActive,
            isAppActive: scenePhase == .active, lowPower: lowPower,
            thermalLimited: thermalState == .serious || thermalState == .critical,
            reduceMotion: reduceMotion, reduceTransparency: reduceTransparency, increasedContrast: contrast == .increased)
        let presentation = EQReactivePolicy.presentation(conditions: conditions) { readSignal() }
        content(presentation)
            .onAppear {
                isVisible = true
                refreshEnergyState()
            }
            .onDisappear { isVisible = false }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in refreshEnergyState() }
            .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in refreshEnergyState() }
    }

    private func refreshEnergyState() {
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        thermalState = ProcessInfo.processInfo.thermalState
    }
}

private struct EQReactionField: View {
    let colors: EQReactiveColors
    let presentation: EQReactivePresentation
    let compact: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if reduceTransparency || contrast == .increased {
                    Color(nsColor: .windowBackgroundColor)
                } else {
                    Ellipse()
                        .fill(LinearGradient(colors: [colors.primary.opacity(scheme == .dark ? 0.22 : 0.12),
                                                     colors.secondary.opacity(scheme == .dark ? 0.14 : 0.07)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: geometry.size.width * 1.15, height: geometry.size.height * (compact ? 1.8 : 0.85))
                        .scaleEffect(1 + presentation.decorationEnergy * 0.045)
                        .offset(x: -geometry.size.width * 0.28, y: -geometry.size.height * 0.14)
                    Ellipse()
                        .fill(colors.secondary.opacity((scheme == .dark ? 0.08 : 0.045) + presentation.peakAccent * 0.07))
                        .frame(width: geometry.size.width * 0.9, height: geometry.size.height * 0.65)
                        .scaleEffect(1 + presentation.decorationEnergy * 0.025)
                        .offset(x: geometry.size.width * 0.34, y: geometry.size.height * 0.48)
                }
            }
        }
        .clipped()
    }
}

private struct EQMeasuredLevelLabel: View {
    let presentation: EQReactivePresentation

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: presentation.rms == nil ? "waveform.slash" : "waveform")
            if let rms = presentation.rms, let peak = presentation.peak {
                Text("Playback level · RMS \(rms, format: .number.precision(.fractionLength(3))) · peak \(peak, format: .number.precision(.fractionLength(3)))")
                    .monospacedDigit()
            } else {
                EQQuietLabel(status: presentation.status)
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .help(Text("Measured overall post-EQ PCM sample amplitude, before device volume and physical output. It does not measure individual frequency bands or output fidelity."))
        .accessibilityIdentifier("equalizer-measured-level-status")
    }
}

private struct EQQuietLabel: View {
    let status: EQReactiveStatus

    var body: some View {
        switch status {
        case .quiet(.paused): Text("Paused · your equalizer controls remain ready")
        case .quiet(.waiting): Text("Waiting for audio · your equalizer controls remain ready")
        case .quiet(.idle): Text("Choose music to hear your settings")
        case .quiet(.lowPower), .quiet(.thermal): Text("Audio reaction paused to save energy")
        case .quiet(.hidden), .quiet(.inactive): Text("Audio reaction paused while this window is inactive")
        case .quiet(.disabled): Text("Audio reaction off")
        default: Text("Audio levels unavailable · your equalizer controls remain ready")
        }
    }
}

private struct EQDemandBridge: View {
    let requestsLevels: Bool
    let setDemand: @MainActor (Bool) -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: requestsLevels, initial: true) { _, requested in setDemand(requested) }
            .onDisappear { setDemand(false) }
            .accessibilityHidden(true)
    }
}
