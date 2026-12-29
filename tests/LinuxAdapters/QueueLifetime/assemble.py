"""Assemble the Linux command fixture with the actual Apple method bodies.

Host.swift supplies the unavailable UI and output dependencies. The queue,
source reader, store and file leases use their original modules.
"""
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
CONTROLLER = (ROOT / "packages/PlaybackKit/Sources/PlaybackKit/PlaybackController.swift").read_text()
APP = (ROOT / "apps/ios/Composition/AppModel.swift").read_text()
VIEW = (ROOT / "apps/ios/Features/PlayerViews.swift").read_text()
SAVED = (ROOT / "apps/ios/Features/DownloadedPlaylistViews.swift").read_text()
SONG = (ROOT / "apps/ios/Features/MusicComponents.swift").read_text()
DETAIL = (ROOT / "apps/ios/Features/PlaylistViews.swift").read_text()
SILENCE = (HERE.parent / "PersonalPlaylistJourney.swift").read_text()


def span(source, first, until=None):
    start = source.index(first)
    end = (source.index(until, start + len(first)) if until
           else source.index("\n    }", start) + len("\n    }"))
    return source[start:end]


def app(first, until=None):
    return span(APP, first, until)


def playback(first, until=None):
    return span(CONTROLLER, first, until)


def playlist_action(source, signature, marker, method):
    """Use the actual button or row expression, retaining the displayed snapshot."""
    if source.count(marker) != 1:
        raise ValueError("Expected one playlist control " + marker)
    body = source.split(marker)[1].split("{", 1)[1].strip().splitlines()
    if not body[0].startswith("model." + method + "(") or body[1].strip() != "}":
        raise ValueError("Review the playlist closure " + marker)
    return "  func " + signature + " -> Task<Bool, Never>? {\n    " + body[0] + "\n  }"


def saved_action(signature, marker):
    return playlist_action(SAVED, signature, marker, "requestSavedPlaylist")


def hold_saved_reads(methods):
    """Only the two phone validation boundaries may be suspended by a test.

    Run the original Store expression on the same task, including its real
    cancellation checks. The CarPlay and playback resolver paths stay intact.
    """
    calls = {
        "song": "try await store.verifyOriginal(tracks[index], expectedArtifactID: expected)",
        "playlist": "try await store.verifiedDownloadedPlaylist(expected, account: context.accountID, startingAt: start)",
    }
    for route, expression in calls.items():
        if methods.count(expression) != 1:
            raise ValueError("Review the saved " + route + " verification boundary")
        methods = methods.replace(expression, "try await SavedReadHold.run(." + route + ") { " + expression + " }")
    return methods


def detail_task():
    """Run the actual SwiftUI task before and after its asynchronous read."""
    detail = span(DETAIL, "struct PlaylistDetailView:", "private struct PlaylistDownloadControls:")
    start = "        .task(id: request) {"
    end = "        .task(id: model.downloadsContext)"
    if detail.count(start) != 1 or detail.count(end) != 1:
        raise ValueError("Review the playlist read lifetime")
    task = span(detail, start, end)[len(start):].strip()
    if task.count("await model.loadPlaylist(playlist)") != 1 or not task.endswith("}"):
        raise ValueError("Expected one detail read")
    return (span(detail, "    private struct Request: Equatable {") +
            "\n    func receive(_ requestID: UUID, context: UUID) async {\n" +
            "        let request = Request(context: context, playlist: playlist, retry: requestID)\n        " + task)


def keep_playlist():
    """Use the native button task and bind the page and context visible at tap time."""
    controls = span(DETAIL, "private struct PlaylistDownloadControls:", "\n}\n")
    button = 'Button(snapshots.isEmpty ? "Download playlist" : "Save a new snapshot",'
    if controls.count(button) != 1 or "if model.canRequestOfflineOriginals, let page {" not in controls:
        raise ValueError("Review the saved playlist capture control")
    action = controls.split(button)[1].split("{", 1)[1].strip().splitlines()
    if action[0] != "Task { await model.captureDownloadedPlaylist(page: page, context: context) }" or action[1].strip() != "}":
        raise ValueError("Review the saved playlist capture task")
    return "  func keep(context: AppModel.DownloadsContext) -> Task<Void, Never> {\n    " + action[0] + "\n  }"


def saved_retry():
    """Use the native retry task. The model must also reject a stale, previously displayed button."""
    issue = span(SAVED, "private struct SavedPlaylistReadIssue:", "private struct SavedPlaylistLibraryHeading:")
    button = 'Button("Try again", systemImage: "arrow.clockwise") {'
    if issue.count(button) != 1 or "if !model.musicNeedsReopen, !read.isRefreshing {" not in issue:
        raise ValueError("Review the saved playlist retry control")
    action = issue.split(button)[1].strip().splitlines()
    if action[0] != "Task { await model.retrySavedPlaylistRead(read) }" or action[1].strip() != "}":
        raise ValueError("Review the saved playlist retry task")
    return "  func tap() -> Task<Void, Never> {\n    " + action[0] + "\n  }"


def assemble():
    if "isPersonalQueue = model.isPersonalQueue" not in CONTROLLER:
        raise ValueError("Review the publication of personal queue state")
    groups = {
        "controller": [
            playback("    public var queueRevisionID:", "    public var isPlaying:"),
            playback("    public var playbackRequested:", "    public var processingDescription:"),
            playback("    public func play(entries: [QueueEntry], startingAt: UUID? = nil,\n"
                     "                     selectedOriginals:", "    /// Restoring metadata"),
            playback("    public func restore(entries snapshot: QueueSnapshot, acquisitionResolver:",
                     "    private func finishRestoring("),
            playback("    public func next() async {", "    public func seek(to time: Double)"),
            playback("    public func append(entries: [QueueEntry], playNext: Bool = false, selectedOriginals:",
                     "    public func updateOutput("),
        ],
        "restoration": [
            app("        let request = UUID()\n        libraryRestoration = (restoringEpoch, request)",
                "        if !playback.equalizerProfiles.isLoaded"),
        ],
        "resume": [
            app("            if let store, !needsLibraryChoice {\n                await persistenceTask?.value\n"
                "                guard restoringEpoch", "            await collection.activate(account: accountID"),
        ],
        "model": [
            app("    private var libraryRestoration:", "    private(set) var connectionError:"),
            app("    private var transientError:", "    private(set) var pinCode:"),
            app("    private enum CatalogueFailure:", "    func play(_ tracks:"),
            app("    private func clearSelectedPlayback()"),
            app("    private func retireFavourites("),
            app("    private func activatePlexFavouriteSource()"),
            app("    private func installFavouritesContext("),
            app("    private var epoch: UUID {"),
            app("    struct FavouritesContext: Equatable, Sendable {"),
            app("    var favouritesContext: FavouritesContext? {"),
            app("    private func isCurrentFavouritesContext("),
            app("    private struct PlexProfileContext {"),
            app("    private func plexProfileContext()"),
            app("    private func safeMessage("),
            app("    var currentTrack: Track?", "\n"),
            app("    var queue: [QueueEntry]", "\n"),
            app("    var elapsed: Double", "\n"),
            app("    var isUsingDeviceLibrary:", "\n"),
            app("    var canUseSelectedLibrary: Bool {"),
            app("    func canPlay("),
            app("    func hasSavedOriginal("),
            app("    func canStart("),
            hold_saved_reads(app("    func admitPlay(", "    private func clearSelectedPlayback()")),
            app("    private var musicCommandContext:", "    func togglePlayback()"),
            app("    func selectQueueEntry(_ id: UUID) async", "    /// Admit a button press"),
            app("    func seek(to seconds: Double)"),
            app("    func appendToQueue(", "    private struct MusicIntentInput:"),
            app("    struct DownloadsContext: Equatable, Sendable {"),
            app("    struct DownloadsSnapshot: Sendable {"),
            app("    struct DownloadOperationSnapshot: Sendable {"),
            app("    private struct DownloadedPlaylistDraft:", "    private var storedDownloadedPlaylists:"),
            app("    typealias OriginalAcquisition =", "    @ObservationIgnored private let originalAcquisition:"),
            app("    var canRequestOfflineOriginals: Bool {"),
            app("    private func retireDownloadLifetime(", "    /// Producer jobs"),
            app("    private func acquireOriginal(", "    func retrySavedPlaylistRead("),
            app("    private func mayContinueDownload(", "    func removeDownload("),
            app("    struct DownloadedPlaylistsPresentation: Sendable {"),
            app("    struct DownloadedPlaylistOperation: Sendable {"),
            app("    var downloadedPlaylistOperation: DownloadedPlaylistOperation? {"),
            app("    var downloadedPlaylists: DownloadedPlaylistsPresentation? {"),
            app("    var downloadsContext: DownloadsContext? {"),
            app("    var downloadsSnapshot: DownloadsSnapshot? {"),
            app("    func retrySavedPlaylistRead("),
            app("    func refreshDownloadedPlaylists(context:", "    func removeDownloadedPlaylist("),
            app("    func refreshDownloads(context:", "    func configureSystemIntegrations()"),
            app("    private static func stableID("),
        ],
        "phoneTransport": [
            app("    func requestAdvance(", "    func seek(to seconds: Double)"),
            app("    private func intentPause()"),
        ],
        "queueObservation": [
            app("            self.personalPlaylists.cancelVerificationIfQueueChanged(",
                "            if self.playback.phase == .idle"),
        ],
        # Compile the actual library, downloaded song and saved playlist
        # callbacks. Device intents and vehicle templates are outside this host.
        "dashboard": [
            app("    private func requireCurrentPlayback(", "    func setIntentEqualizerEnabled("),
            app("    struct PlaylistPage: Sendable {", "    /// Captures old handles before clearing presentation."),
            app("    private func carPlayPlaylistRow(", "    var currentLyricsRecording:"),
            app("    func configureSystemIntegrations() {", "            pause: {"),
            """            pause: { throw IntegrationError.notReady },
            resume: { throw IntegrationError.notReady },
            next: { throw IntegrationError.notReady },
            openDownloads: {},""",
            app("            playDownloadedTrack: {", "            listeningSource: {"),
            app("            playSavedPlaylist: {", "        libraryObservationID = UUID()"),
            "    }",
        ],
        "homeLock": [
            app("    private func recoverLockedHomeProfile("),
            app("    private func startHomeProfileSelection()"),
        ],
        "privateTypes": [app("private enum QueueSaveDestination:", "// END ACTUAL DOWNLOADS ADMISSION HELPER")],
        "personal": [app("    struct PersonalPlaybackRequest:", "    /// Guard all presentation inputs")],
        "departure": [
            app("        let departingSave = enqueueQueueSave()", "        musicCatalogGeneration = UUID()"),
        ],
        "controls": [
            span(VIEW, "    private struct ScrubContext: Hashable {"),
            span(VIEW, "    private var playbackContext: ScrubContext?", "    var body: some View {"),
            span(VIEW, "    private func hasSurface(context: ActionContext, mount:", "    private var usesDeviceQueueSave:"),
            span(VIEW, "    private struct ActionContext: Equatable {"),
        ],
        "detailTask": [detail_task()],
        "detailControls": [
            keep_playlist(),
            playlist_action(DETAIL, "play()", 'Button("Play playlist",', "requestPlaylistPlayback"),
            playlist_action(DETAIL, "select(_ entry: PlaylistEntry)",
                            "TrackRow(model: model, track: entry.track,", "requestPlaylistPlayback"),
        ],
        "savedRetry": [saved_retry()],
        "songControl": [
            playlist_action(SONG, "play()", 'Button("Play now", systemImage: "play.fill")', "requestPlayback"),
        ],
        "savedControls": [
            saved_action("play()", 'Button("Play downloads",'),
            saved_action("select(_ row: DownloadedPlaylistOccurrence)", "SavedPlaylistOccurrenceRow(model: model, row: row)"),
            saved_action("next()", 'Button("Play next",'),
            saved_action("append()", 'Button("Add to queue",'),
        ],
        "silence": [span(SILENCE, "    static func fixture(")],
    }
    body = (HERE / "Host.swift").read_text()
    for key, methods in groups.items():
        marker = "// INSERT " + key
        if body.count(marker) != 1:
            raise ValueError("Expected one host marker for " + key)
        body = body.replace(marker, "\n" + "\n".join(methods))
    if "// INSERT " in body:
        raise ValueError("Unresolved host insertion marker")
    return body


if __name__ == "__main__":
    Path(sys.argv[1]).write_text(assemble())
