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


def saved_action(signature, marker):
    """Use the actual button or row expression, retaining the displayed snapshot."""
    if SAVED.count(marker) != 1:
        raise ValueError("Expected one saved playlist control " + marker)
    body = SAVED.split(marker)[1].split("{", 1)[1].strip().splitlines()
    if not body[0].startswith("model.requestSavedPlaylist(") or body[1].strip() != "}":
        raise ValueError("Review the saved playlist closure " + marker)
    return "  func " + signature + " -> Task<Bool, Never>? {\n    " + body[0] + "\n  }"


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
            app("    func admitPlay(", "    private func clearSelectedPlayback()"),
            app("    private var musicCommandContext:", "    func togglePlayback()"),
            app("    func selectQueueEntry(_ id: UUID) async", "    /// Admit a button press"),
            app("    func seek(to seconds: Double)"),
            app("    func appendToQueue(", "    private struct MusicIntentInput:"),
            app("    struct DownloadsContext: Equatable, Sendable {"),
            app("    struct DownloadsSnapshot: Sendable {"),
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
        "savedRetry": [saved_retry()],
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
