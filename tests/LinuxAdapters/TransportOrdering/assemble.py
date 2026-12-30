"""Replay the native transport decisions inside QueueLifetime's synthetic world.

Only fixtures are spliced. Methods taken from the app, adapter and controller
are copied verbatim except for enabling the Mac output branches in a
second build of the controller. Fail on missing seams rather than running stale samples.
"""
from pathlib import Path
import runpy
import sys

HERE = Path(__file__).resolve().parent
QUEUE = HERE.parent / "QueueLifetime"
base = runpy.run_path(str(QUEUE / "assemble.py"))
app, playback, span = (base[key] for key in ("app", "playback", "span"))
SYSTEM = (base["ROOT"] / "apps/ios/Audio/SystemPlaybackAdapter.swift").read_text()


def template(name, **parts):
    text = (HERE / f"{name}.swift.fixture").read_text()
    for key, value in parts.items():
        marker = "// INSERT " + key
        if text.count(marker) != 1:
            raise ValueError(f"Expected one {marker} in {name}")
        text = text.replace(marker, value)
    if "// INSERT " in text:
        raise ValueError("Unresolved insertion in " + name)
    return text


def system(first, until=None):
    return span(SYSTEM, first, until)


def platform():
    # Exclude MediaPlayer bindings, artwork and the dictionary written to Now
    # Playing. Keep actual route publication, retirement and command decisions.
    adapter = [
        system("    private let playback:", "    private var commandTargets:"),
        system("    private var sessionActive", "    private func removeMediaBindings()"),
        system("    func activateForPlayback()"),
        system("    private func perform(", "        let center = MPRemoteCommandCenter.shared()"),
        "    }",
        system("    private func suspendPlayback("),
        system("    private func updateRoute()", "    private func outputIdentity("),
        system("    private func outputIdentity("),
    ]
    route = system("            MainActor.assumeIsolated {\n                guard let self,",
                   "        })")
    # Retain the actual dismissal handlers and deferred command paths.
    # The Search host replaces only SwiftUI's state storage and rendering.
    queue = base["VIEW"].split("struct QueueView: View {", 1)[1]
    listening = (base["ROOT"] / "apps/ios/Features/ListeningViews.swift").read_text()
    search = listening.split("struct MusicSearchView: View {", 1)[1]
    state = span(search, "    let model: AppModel", "    var body: some View {")
    types = [
        span(search, "private struct SearchInput:", "private struct SearchWork:"),
        span(search, "private struct SearchContext:", "\n}") + "\n}",
    ]
    methods = [
        span(search, "    private var searchInput:", "    private func retireAction("),
        span(search, "    private func retireAction()"),
    ]
    return template(
        "Platform", adapter="\n".join(adapter), route=route,
        queueDisappear=span(queue, ".onDisappear {", "\n").replace(".onDisappear", "func disappear()"),
        searchTypes="\n".join(types), searchState=state.replace("@State private var", "private var"),
        searchMethods="\n".join(methods),
        searchDisappear=span(search, ".onDisappear {", "\n        .onChange(of: input.context)")
        .replace(".onDisappear", "func disappear()"),
    )


def controller():
    # Source verification is exercised by QueueLifetime. Insert a deterministic
    # handoff at that boundary and use the real pre/post-attachment decisions.
    transport = [
        playback("    public func addStateObserver(", "    public func play(tracks:"),
        playback("    private func finishRestoring(", "    public func next()"),
        playback("    public func seek(to time:", "    /// Account transitions clear"),
    ]
    return template(
        "Controller", transport="\n".join(transport),
        routeState=playback("        var macOutputPlaybackState: MacOutputPlaybackState {",
                            "\n        var macOutputConfiguredPreference:"),
        routeSuspension=playback("            controller.macOutputRouteGeneration = UUID()",
                                 "\n        }"),
        routeRestore=playback("        func macOutputRestoreExistingPlayback() {",
                              "\n        func macOutputBlockPlayback("),
        routeStart=playback("        guard macOutputRouteAvailable else {\n",
                            "        #endif"),
        interruptedLoad=playback(
            "            guard sourceTicket.isCurrent(generation: generation, entry: model.current) else { return }\n"
            "            #if os(macOS)\n            guard macOutputRouteGeneration == expectedOutputGeneration",
            "\n        }\n    }"),
        resetSeek=playback("        completionCycle = UUID(); consumedCompletionCycle = nil",
                           "\n    }"),
        statusFailure=playback("                self.wantsPlayback = false; self.phase = .failed",
                               "\n            }"),
        endDecisions="\n".join([
            playback("    func captureEndCompletion()", "    private func completionTicket(item:"),
            playback("    static func provesNativeEnd(", "    private struct ReceiverContinuationStamp"),
            "    @discardableResult",
            playback("    public func setSleepTimer(", "    private func loadCurrent(autoplay:"),
        ]),
        seekDecisions="\n".join([
            playback("    private struct CompletionTicket: Sendable {"),
            playback("    private func completionTicket(item:"),
            playback("    func beginSeekCompletion()", "    static func provesNativeEnd("),
            playback("    private func finishAttachment(positioned:"),
        ]),
        preparation=playback("        let track = entry.track\n        wantsPlayback = autoplay",
                             "        var installedClaim:"),
        observation=playback("    private var canObserveRendering:", "    public var spatialTrackingSummary:"),
        publishSpatial=playback("    public func updateSpatialObservation("),
        sourceTicket=playback("            try Task.checkCancellation()\n            guard sourceTicket.isCurrent(",
                              "            sourceDescription = prepared.description"),
        attachment=playback("            player.replaceCurrentItem(with: item)", "        } catch {"),
    ).replace("#if os(macOS)", "#if os(macOS) || REPLAY_MAC_OUTPUT")


def assemble():
    result = base["assemble"]()

    def replace(first, until, value=""):
        nonlocal result
        if result.count(first) != 1:
            raise ValueError("Check QueueLifetime seam " + first)
        i = result.index(first)
        j = result.index(until, i + len(first))
        result = result[:i] + value + "\n" + result[j:]

    # Replace only QueueLifetime's simplified transport and audio admission.
    replace("  var isPlaying = false", "  var wantsPlayback", "\n".join([
        playback("    public var isPlaying:", "\n"),
        playback("    public func updateOutput("),
    ]))
    replace("  func finishRestoring(", "  func replaceSourceResolver(")
    replace("  func clear() {", "  func reconcileSleepTimer(")
    replace("  func reconcileSleepTimer(", "  func publishQueue()")
    replace("  func loadCurrent(autoplay:", "  var isPersonalQueue:", controller())
    replace("  var systemPlayback: PositionOnly?", "\n", "  var systemPlayback: SystemPlaybackAdapter?")
    replace("  var musicIntentCommands = MusicIntentCommandFence()", "\n",
            app("    @ObservationIgnored private var musicIntentCommands =").replace("@ObservationIgnored private ", ""))
    # Retain the real playlist reader and CarPlay model callbacks after audio admission.
    replace("  func observePendingPlayback()", "  private func requireCurrentPlayback(", "\n".join([
        app("    private func observePendingPlayback()"),
        app("    private func prepareAudioSession()"),
        app("    var isPlaying: Bool", "\n"),
        app("    func togglePlayback()"),
        app("    func requestAdvance(", "    func seek(to seconds: Double)"),
        app("    private func intentPause()", "    private func intentAdvance("),
    ]))

    # Share setup, isolation, cleanup, counters and the synthetic A/B/A world.
    scenarios = (QUEUE / "Scenarios.swift").read_text()
    world = span(scenarios, "extension QueueLifetime {", "  static func read(")
    return result + "\n" + platform() + "\n" + world + "}\n"


if __name__ == "__main__":
    Path(sys.argv[1]).write_text(assemble())
