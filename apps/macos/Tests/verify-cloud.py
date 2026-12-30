#!/usr/bin/env python3
"""Linux-only Mac source and adapter checks. No app launch, provider access or media input."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

MAC = Path(__file__).resolve().parents[1]
ROOT = MAC.parents[1]
SOURCES = MAC / "Sources"
TESTS = MAC / "Tests"
ADAPTERS = ["MacDailyListening", "MacPrivateListening", "MacServicePolicy", "MacPlaybackPresentation", "MacMusicSearch", "MacMusicStorage", "MacDeviceCollectionModel"]


def digest(paths):
    checksum = hashlib.sha256()
    for path in sorted(paths):
        checksum.update(path.relative_to(ROOT).as_posix().encode() + b"\0")
        checksum.update(hashlib.sha256(path.read_bytes()).digest())
    return checksum.hexdigest()


def source_checks(text):
    app = text["App/RevAMPedMacApp.swift"]
    commands = text["App/MacCommandCatalog.swift"]
    model = text["App/MacAppModel.swift"]
    services = text["Views/MacSettingsView.swift"]
    library = text["Views/MacLibraryView.swift"]
    daily = text["Views/MacDailyShelf.swift"]
    discovery = text["App/MacDailyListening.swift"]
    mix = text["Views/MacSongMixView.swift"]
    labels = text["Views/MacSongLabels.swift"]
    collections = text["Views/MacCollectionViews.swift"]
    player = text["Views/MacPlayerViews.swift"]
    transport = text["App/MacTransportModel.swift"]
    queue = text["App/MacPlaybackPresentation.swift"]
    storage = text["App/MacMusicStorage.swift"]
    storage_view = text["Views/MacMusicStorageView.swift"]
    stage = text["Views/MacNowPlayingView.swift"]
    albums = text["Views/MacBrowseDestinations.swift"]
    playlists = text["Views/MacDownloadedPlaylistViews.swift"]
    remote = text["Views/MacRemotePlaylistViews.swift"]
    search = text["Views/MacCommandSearchView.swift"]
    lookup = text["App/MacMusicSearch.swift"]
    intents = text["Integrations/MacMusicIntentCatalog.swift"]
    device = text["Views/MacDevicePlaylistViews.swift"]
    editor = text["Views/MacPlaylistEditorView.swift"]
    device_model = text["App/MacDeviceCollectionModel.swift"]
    manual_remove = model.partition("func downloadRemoval(for selection:")[2].partition("private func reportUnavailableAudio(")[0]
    lyrics = text["Views/MacPlayerLyricsStage.swift"]
    reactive = text["Views/MacReactivePlayerSurface.swift"]
    transfer = model.partition("private func startDownloadOperation(")[2].partition("let task = Task")[0]
    capture = model.partition("func captureDownloadedPlaylist(_ playlist:")[2].partition("let entries = try await")[0]
    read = model.partition("func refreshDownloadedPlaylists(")[2].partition("func downloadedPlaylistArtworkData(")[0]
    admission = model.partition("func downloadedPlaylistQueueEntries(")[2].partition("func playDownloadedPlaylist(")[0]
    reservation = admission.partition("func reserveSavedPlaylistCheck(")[2].partition("func prepareDownloadedPlaylist(")[0]
    song = model.partition("func play(_ selection: MacQueueSelection)")[2].partition("func playNext(_ tracks:")[0]
    dispatch_play = model.partition("private func dispatchPlayback(")[2].partition("private static func nextReplacesSource(")[0]
    status = player.partition("struct MacSavedPlayProgress: View")[2].partition("struct MacPlayerBar:")[0]
    cancel = model.partition("func cancelSavedPlayCheck(")[2].partition("func play(_ selection:")[0]
    authorization = re.compile(r"\bmodel\.(?:connect|disconnectPlex|selectServer|selectLibrary|"
                               r"presentProfilePicker|selectHomeProfile|reloadHomeProfiles)\(")
    allowed = {"Views/MacSettingsView.swift", "Views/MacPlexProfileFlow.swift"}
    no_popup = all("MacPlexProfilePresenter" not in value and 'id: "plex-profile"' not in value
                   for value in text.values())
    no_auto_picker = len(re.findall(r"\bpresentProfilePicker\(", model)) == 1
    switch_policy = model.partition("func presentProfilePicker(")[2].partition("func reloadHomeProfiles(")[0]
    browser = model.partition("func connect(reconnect:")[2].partition("func cancelConnection(")[0]
    playback = model.partition("private func resolveSource(for entry:")[2].partition("private func releaseLease(")[0]
    client_checks = model.partition("func serviceChecks(")[2].partition("func inspectSavedService(")[0]
    check_view = services.partition("private struct MacConnectionChecksDisclosure:")[2].partition("private struct MacHistorySettings:")[0]
    controls = [line for line in player.splitlines() if "model.setSleepTimer(" in line]
    names = [name for value in text.values() for name in re.findall(
        r"^(?:(?:private|internal|final|@MainActor|@Observable) )*(?:class|struct|enum|protocol|actor|typealias) (\w+)",
        value, re.MULTILINE)]
    return {
        "distinctTypeNames": len(names) == len(set(names)),
        "onePlayer": sum(len(re.findall(r"\bPlaybackController\s*\(", value)) for value in text.values()) == 1
            and "PlaybackController(spatialPreferences: visualizerDefaults)" in model,
        "settingsRoute": all(key in commands for key in ["model.settingsCategory = .connectedServices", "openSettings()"])
            and "MacCommandMenuButton(command: .connectedServices" in app
            and "MacConnectedServicesLink(model: model)" in library
            and "TabView(selection: $model.settingsCategory)" in services,
        "settingsOnly": {name for name, value in text.items() if authorization.search(value)} == allowed
            and "MacPlexProfileFlow(" in services and no_popup and no_auto_picker,
        "profileLifetime": "MacServicePolicy.canRestore(" in model and "session.profileID == id" in model
            and "if !preservesDeviceSession { clearActiveAccountScope() }" in model
            and "clearActiveAccountScope()" not in switch_policy
            and "removeObject(forKey: Self.deviceSelectionKey)" not in browser
            and "if preservesDeviceSession || isDemo { cancelConnection() }" in model
            and "expected == serviceRemoval" in model,
        "privateHistory": all(key in model for key in [
            "playback.listeningObserver", "privateListening.activate(.device", "privateListening.activate(.plex",
            "privateListening.activate(nil, store: nil)"]) and "model.listeningHistory.history" in daily
            and "session == history.sessionID" in services and "history.clear(in: session)" in services,
        "dailyActions": "input.prepare(" in daily and "playlists.presentAdd(" in daily
            and "model.append(selection, playNext: true)" in daily and "model.play(selection)" in daily
            and "captured == request" in daily,
        "downloadOnly": "destination == .downloads ? .downloadedOnly : request.policy" in library
            and ".environment(\\.macPlaybackPolicy, policy)" in library
            and "policy: showsReadiness ?" not in collections
            and "MacTrackActions(model: model, selection: playback.selection)" in collections
            and "policy: offlineOnly ? .downloadedOnly : .automatic" in library
            and "track.matchesRetainedOriginal(retained)" in model
            and 0 <= playback.find("let expectedArtifactID = playback.selectedOriginalID(for: entry)") < playback.find("await ")
            and "store.acquireOriginalPlaybackLease(matching: track, expectedArtifactID: expectedArtifactID)" in playback
            and "store.acquireLocalOriginalPlaybackLease(for: current.id, in: library)" in model
            and "expectedOriginal: lease.content" in model and playback.count("let lease: OriginalPlaybackLease?") == 2
            and "return playback.append(entries: dispatch.entries, playNext: playNext, selectedOriginals: originals)" in model
            and 0 <= playback.find("guard entry.playbackPolicy == .automatic else") < playback.find("plex.mediaRequest(")
            and "cacheOnly: offlineOnly" in library and "!cacheOnly, !requiresCachedArtwork(track)" in model,
        "queuedArtwork": player.count(".environment(\\.macPlaybackPolicy,") >= 5
            and "if !restoringQueue { scheduleCurrentAtmosphere() }" in model
            and "await self.selectAtmosphere(for: track, cacheOnly: policy == .downloadedOnly)" in model,
        "foregroundHistory": app.count("listeningHistory?.refreshOnForeground()") == 1
            and "func applicationDidBecomeActive(" in app and "appDelegate.listeningHistory = appModel.listeningHistory" in app,
        "providerGate": "providerAllows: client.canRequestOfflineOriginals" in model
            and "canRequestOfflineOriginals && !downloadsRequireReopen && !isBusy" in model
            and 0 <= transfer.find("kind.permitsAcquisitionOrRemoval") < transfer.find("transferOwner = owner")
            and 0 <= capture.find("guard canRequestOfflineOriginals") < capture.find("startDownloadOperation(.capture,")
            and all(model.count("startDownloadOperation(." + k + ",") == 1 for k in ["capture", "retry", "originals"])
            and model.count("startDownloadOperation(.removal,") == 2,
        "providerControls": "if model.canRequestOfflineOriginals, model.captureDownloadedPlaylistContext() != nil" in albums
            and "if model.canRequestOfflineOriginals, case .playlist" in remote
            and playlists.count("if needsRetry && model.canRequestOfflineOriginals") == 2
            and "if model.canDownload, selection.policy != .downloadedOnly" in collections
            and 'connected-services-add-local-music' in services and 'openWindow(id: "music-import")' in services,
        "reviewedPlaylistSave": "MacDownloadedPlaylistCaptureButton(" not in albums
            and 'Button("Review for Download"' in albums and "review: .loaded(read)" in library
            and "review: .editor(context, revision: displayedRevision, publication: publication)" in remote
            and "review: .readOnly(read, context: context, publication: publication)" in remote
            and model.count("visible.savePublication == publication") == 2
            and "model.captureDownloadedPlaylist(playlist, review: review, expectedContext: context)" in playlists
            and "playlist.matchesDisplayedEntries(playlist.entries, fetched: entries)" in model
            and "playlist.matchesDisplayedEntries(rows, fetched: entries)" in model
            and "summary.hasSameListing(as: fresh)" in model
            and "playlist.acceptsEntries(entries)" in model
            and "previous.matchesDisplayedTrack(entry.track)" in model
            and model.count("self.reviewedPlaylistDocument(playlist, review: review)") == 3
            and 0 <= model.find("try await Self.reviewedOccurrences(") < model.find("store.saveDownloadedPlaylistSnapshot("),
        "savedScopeIndependent": "try checkDownloadedPlaylistContext(context)" in read
            and "try checkDownloadedPlaylistContext(context)" in admission
            and "playbackPolicy: .downloadedOnly" in admission
            and "displayed.hasSamePlaybackSelection(as: listed)" in admission
            and "store.verifiedDownloadedPlaylist(displayed," in admission
            and "displayed.playbackOriginals(for: entries)" in admission
            and model.count("selectedOriginals: plan.originals") == 2
            and playlists.count("model.playDownloadedPlaylist(snapshot,") == 2
            and playlists.count("model.enqueueDownloadedPlaylist(snapshot,") == 2
            and all(guard not in read + admission for guard in ["canRequestOfflineOriginals", "canDownload", "plex."]),
        "albumAvailability": "MacAlbumAvailability(playback: playback)" in albums
            and "MacAlbumPlayButton(" in collections and "MacAlbumPlayButton(" in albums
            and "home-open-album" in albums and "if albums.count > 1" in albums
            and "playAvailableDeviceAlbum(" in search and "expected == current" in model
            and "availableOnly: nil" in model and "model.isSelectionCurrent(playback.selection)" in collections,
        "searchEntryPoints": all(token in library for token in [
            "MacMusicSearchRequest(", ".task(id: request)", "search.current(request)", "await search.update(",
            "search.retire()", "music-search-options", "music-search-on-disk", "music-search-limit"])
            and all(token in search for token in ["music.current(musicRequest)", "await music.update(",
                "music.retire()", "MacMusicSearchOptions(", "MacMusicSearchLimit", "catalog.commandMatches("]),
        "searchActor": all(token in lookup for token in ["actor MacMusicSearchWorker", "MusicSearchIndex()",
            "try await index.search(library, query: request.query", "request.scope == scope",
            "inventory.scope == scope", "ticket == id, request == next",
            "if request?.scope != next.scope { worker = nil }", "groupCollections && catalog.groups == nil"])
            and "model.tracks.lazy.filter" not in search and "localizedStandardContains" not in library,
        "searchPolicy": all(token in lookup for token in ["downloadedOnly: request.policy == .downloadedOnly",
            "guard matches.playbackPolicy == request.policy", "$0.track.matchesDisplayedTrack(row.track)",
            "policy == .automatic || downloadedIDs.containsSource(row.track.id)",
            "inventory.ready.containsSource(original.id)", "$0.id.hasSameScope(as: selected)",
            "availableOnly: request.onlyOnDisk"])
            and "model.append(selection, playNext: true)" in search and "model.play(selection)" in search
            and "music.current(musicRequest)?.selection(" in search and "model.tracks.first(" not in search
            and "selection.search?.accepts(musicSearchScope, policy: selection.policy)" in model
            and ".macSearchAdmission" in library and collections.count("search: search") >= 5,
        "orderedPlaylistSearch": "final class MacOrderedSearch<Row: Sendable>" in lookup
            and "selected.append(row)" in lookup and "self.ticket == owner" in lookup
            and all("MacOrderedSearch<" in unit and "localizedStandardContains" not in unit
                    for unit in [device, lookup, playlists, remote])
            and all("matches(playlistTitle:" in unit for unit in [albums, device, editor, playlists, intents]),
        "hiddenPlaylistSelections": "saved-playlist-reveal-hidden" in playlists
            and "remote-playlist-reveal-hidden" in remote
            and all("MacDevicePlaylistSelection.preservingHidden(" in unit for unit in [device, playlists, remote])
            and "displayedSelection.isSubset(of:" in remote
            and "filtered.isSearching || hidden > 0" in remote,
        "searchMetadata": "MacMusicSearchScope" in model
            and "record.availability != .removed" in lookup and "byID[$0.id] == $0" in lookup
            and device.count("excludingDisplayTitle:") == 2 and "quality: row.record.sourceFormat" in device
            and intents.count("excludingDisplayTitle:") == 2 and "quality: inspected" in intents
            and "displayFilename" not in lookup and "URLSession" not in lookup,
        "connectionReviewScope": "settingsCategory == .connectedServices" in model
            and client_checks.count("request.scope == connectionCheckScope") == 2
            and "await plex.clearConnectionChecks(reviewed)" in client_checks
            and "await plex.connectionChecks()" in client_checks and client_checks.count("plex.") == 2
            and "review.retire()" in check_view and "current: model.connectionCheckScope" in check_view,
        "connectionReviewPrivacy": {name for name, value in text.items() if "model.serviceChecks(" in value}
            == {"Views/MacSettingsView.swift"}
            and all(key in check_view for key in ["step.checkName", "step.outcome", "step.status", "step.ordinal",
                "operation.guidance", "operation.startsMidway", "review.needsReview"])
            and not any(key in check_view for key in ["ShareLink", "fileExporter", "NSSavePanel", "URLSession",
                "operationID", ".uuidString", "accountID", "authorizationAccountID", "currentProfileID", "print("]),
        "songLabelDefaults": all(key in labels for key in [
            "@AppStorage(MusicLabelPreferences.explicitKey) var explicit = true",
            "@AppStorage(MusicLabelPreferences.qualityKey) var quality = false",
            "@AppStorage(MusicLabelPreferences.codecKey) var codec = false"])
            and all("labels.$" + key in services for key in ["explicit", "quality", "codec"])
            and all("MacSongLabelLine(" in item for item in [collections, daily, player, stage, search, editor, mix])
            and 'TableColumn("Source")' not in collections,
        "labelSource": "preferences.labels(advisory: track.advisory, source: quality, locale: locale)" in queue
            and "track.matchesRetainedOriginal(saved.track, bytes: saved.bytes)" in queue
            and "saved.storedAudioQuality" in queue and "device.sourceFormat" in queue
            and "model.savedQuality(for: track) ?? model.sourceQuality(for: track)" in player,
        "savedInventory": "static func read(in store: isolated LibraryStore" in storage
            and "store.downloadedPlaylistSnapshots(account: account)" in storage
            and "store.downloadsSnapshot(account: account)" in storage
            and "MacSavedMusicInventory.read(in: store, account: context.accountID)" in read
            and "publishRetainedFiles(saved.retained)" in read and "guard retainedMusic != ready" in model,
        "measuredOriginal": all(key in storage for key in ["let edition = file.retainedEdition",
            "tracks.append(file.track)", "editions[file.id] = edition", "track.matchesRetainedOriginal(edition)"])
            and "retainedOriginals: [MediaID: Track] { retainedMusic.editions }" in model
            and "downloadedTracks: [Track] { retainedMusic.tracks }" in model
            and "let retained = retainedOriginals[track.id]" in model
            and "retainedMusic.file(for: track)" in model,
        "savedSearchMeasurement": "editions: retainedOriginals" in model
            and "request.policy == .downloadedOnly ? catalog.retained : catalog.editions" in lookup
            and "guard saved.containsSource(original.id), inventory.ready.containsSource(original.id)" in lookup
            and "guard let index = measured.index(forKey: original.id)" in lookup
            and "measured[index].key.hasSameSource(as: original.id)" in lookup
            and "original.matchesRetainedOriginal(measured[index].value)" in lookup
            and all("editions: model.retainedOriginals" in view for view in [daily, mix])
            and "track.matchesRetainedOriginal(editions?[track.id] ?? copy)" in discovery,
        "manualReason": all(key in storage for key in ["!collections.contains(reason)",
            "snapshot.retains(file.artifactID, for: reason)", "retained.individual.contains(file.artifactID)",
            "seen.insert(file.artifactID).inserted", "retained.files[$0.id] == $0", "matching: original)"])
            and "try await request.remove(in: store, current: self.musicSearchScope, confirmation: confirmation)" in manual_remove
            and "store.removeRetention(" not in manual_remove and "plex." not in manual_remove,
        "manualConfirmation": "model.downloadRemoval(for: selection)" in collections
            and "presentation.downloadRemoval = request" in collections and "model.removeDownloads(" not in collections
            and all(key in library for key in ["presenting: playlistPresentation.downloadRemoval",
                "model.removeDownloads(removal, confirmation: removal.id)", "downloads.remove.confirm",
                ".onChange(of: model.musicSearchScope)", "playlistPresentation.downloadRemoval = nil"])
            and "isSelectionCurrent(request.selection)" in manual_remove,
        "registeredDevice": all(key in model for key in ["DeviceMusicProjection.prepare(library: library, records: records)",
            "generation == localCatalogGeneration", "deviceProjectionTask?.cancel()", "tracks = projection?.tracks ?? []",
            "deviceMusicProjection?.canPlay(track, in: deviceLibraryID) == true", "source = .projected(projection)"])
            and model.count("await self.prepareDeviceProjection(") == 2
            and model.count("await prepareDeviceProjection(") == 2
            and "macUniqueMediaIndex(localMusicRecords" not in model and "records.filter {" not in model,
        "deviceAdmission": "playableTrack(for: track.id) == track" in queue
            and "generation == projection?.generation" in queue and "guard policy == .automatic, playlist == nil, let projection" in queue
            and "selected.allSatisfy({ projection.canPlay($0, in: library) })" in model
            and model.count("self.deviceMusicProjection == projection") == 2
            and "inventory.projection?.generation == catalog.projectionID" in lookup,
        "devicePlaylistDispatch": all(key in device for key in [
            "play: { submit(snapshot, ids: nil, enqueue: false) }",
            "play: { submit(snapshot, ids: $0, enqueue: false) }",
            "enqueue: { submit(snapshot, ids: $0, enqueue: true) }",
            "MacDevicePlaylistAdmission(snapshot, session: context.session, selecting: ids)",
            "guard playlistIsCurrent, let selected =", "target.selection(presentation: context.presentation)",
            "if enqueue { model.append(request) }", "else { model.play(request) }"])
            and "model.play(selected.map" not in device and "model.enqueue(selected.map" not in device
            and all(key in queue for key in ["devicePlaylist: selection.devicePlaylist", "devicePlaylist.session == session",
                "collection.playlist(playlist.id) == playlist", "collection.editingPlaylistID == playlist.id",
                "devicePlaylist.state(in: deviceCollection) == .ready"])
            and model.count("projection: deviceMusicProjection, deviceCollection: deviceCollection)") == 3
            and model.count("musicIntentCommands.isCurrent(command), canDispatchQueueAction(dispatch)") == 2
            and device_model.count("expectedSessionID: expectedSessionID, editing: id)") == 2,
        "sharedDeviceProjection": "await projection.discoveryCatalog()" in discovery
            and "await projection.favouriteIDs(favourites)" in discovery
            and "PersonalDiscovery.songMix(around: mixAnchor, in: catalog" in discovery
            and "in: catalog, favourites: liked, seeds: seeds" in discovery
            and "prepared.tracks = projection.tracks" in lookup and "prepared.records = projection.records" in lookup
            and "catalog?.playlistIDs(for: tracks, in: libraryID)" in device_model
            and "recordingIDs(model.localMusicRecords" not in device
            and device.count("refresh(projection: model.deviceMusicProjection)") == 2,

        "searchDispatch": all(key in queue for key in ["struct MacQueueDispatch:",
            "guard selection.accepts(scope: scope", "self.scope == scope && playlist == currentPlaylist",
            "choice.accepts(scope: scope, ready: ready, originals: originals, projection: projection,",
            "deviceCollection: deviceCollection)"])
            and model.count("let (dispatch, originals) = admitQueueAction(selection)") == 2
            and song.count("canDispatchQueueAction(dispatch)") == 3
            and "await playback.play(entries: dispatch.entries, selectedOriginals: originals" in song,
        "currentDiscoveryAction": "var catalogRevision: UUID? = nil" in discovery
            and "var queueRevision: UUID? = nil" in discovery
            and "catalogRevision: model.musicSearchScope.revision" in daily
            and "queueRevision: model.personalQueueStamp.revision" in daily
            and "queueRevision: model.personalQueueStamp.revision" in mix
            and "model.songMixSource(for: launch.owner, occurrence: launch.occurrence) == launch" in mix,
        "downloadedSongChoice": "retainedMusic.playbackOriginals(for: dispatch.entries)" in model
            and "ids.updateValue(original.artifactID, forKey: entry.id)" in storage
            and "catalogRevision: model.musicSearchScope.revision" in daily
            and "let expected = playback.selectedOriginalID(for: current), expected != file.artifactID" in model
            and 0 <= song.find("try await store.verifyOriginal(first.track, expectedArtifactID: expected)") <
                song.find("self.canDispatchQueueAction(dispatch)") < song.find("self.musicIntentCommands.admit()") <
                song.find("self.startQueuePlay(dispatch") <
                song.find("pendingPlaybackTask = Task") < song.find("retireDeviceReceiverSourceOwner()") <
                song.rfind("canDispatchQueueAction(dispatch)") < song.find("dispatchPlayback(command)") <
                song.find("await playback.play(entries: dispatch.entries")
            and "playbackTask?.cancel()" not in song
            and song.count("self.downloadedPlaylistPlaybackRequest == request") == 3
            and song.count("self.queueCommand == capture") == 3,
        "admittedPlaybackOnly": "if oldValue.current != musicIntentCommands.current" in model
            and "pendingPlaybackTask?.cancel()" in model
            and 0 <= dispatch_play.find("musicIntentCommands.recordDispatch(command)") <
                dispatch_play.find("let proposed = pendingPlaybackTask") <
                dispatch_play.find("pendingPlaybackTask = nil") < dispatch_play.find("guard replacingSource") <
                dispatch_play.find("let previous = playbackTask") < dispatch_play.find("playbackTask = proposed") <
                dispatch_play.find("previous?.cancel()"),
        "retiredDownloads": "guard await store.manifestRequiresReopen, self.store === store" in model
            and "guard retainedMusic != ready, !downloadsRequireReopen" in model
            and "guard !downloadsRequireReopen, matchesDownloadedPlaylistContext(context)" in model
            and "if await hideRetiredDownloads(in: store) { throw error }" in read
            and 'accessibilityIdentifier("downloads-reopen-library")' in library
            and 0 <= library.find("if model.downloadsRequireReopen") < library.find("No matching downloads"),
        "savedPlayProgress": player.count("MacSavedPlayProgress(model: model, request: request)") == 2
            and stage.count("MacSavedPlayProgress(model: model, request: request)") == 1
            and all(key in status for key in ['Button("Cancel") { model.cancelSavedPlayCheck(request) }',
                '.accessibilityLabel("Cancel saved music check")', '.help("Cancel saved music check (⌥⌘.)")',
                '.accessibilityIdentifier("saved-play-status")', 'if reduceMotion', 'ProgressView()',
                '.task(id: request)', 'model.pendingSavedPlayID == request', 'visibleRequest == request'])
            and all(key in app for key in ['if let request = model.pendingSavedPlayID',
                'Button("Cancel Saved Music Check") { model.cancelSavedPlayCheck(request) }',
                '.keyboardShortcut(".", modifiers: [.command, .option])'])
            and '.keyboardShortcut(' not in status
            and "pendingSavedPlayID = request" in song and "defer { self.finishSavedPlayCheck(request) }" in song,
        "savedPlayTransport": "guard pendingSavedPlayID == request" in cancel
            and "savedPlayAdmission = capture" in song and "savedPlayAdmission = nil" in cancel
            and "if let savedPlayAdmission, savedPlayAdmission != queueCommand { retireSavedPlayCheck() }" in model
            and "savedPlayCheck?.cancel()" in cancel and "pendingSavedPlayID = nil" in cancel
            and "savedPlaylistCheck?.cancel()" in cancel and "savedPlaylistCheck = nil" in cancel
            and "savedPlaylistCheck = check" in admission and "defer { finishSavedPlayCheck(request) }" in admission
            and "pendingSavedPlayID == request" in admission and "onCancel: { check.cancel() }" in admission
            and playlists.count("actions.runQueue(model: model, context: context, snapshot: snapshot,") == 4
            and playlists.count("stamp: stamp, reservation: request") == 4
            and 0 <= playlists.find("model.reserveSavedPlaylistCheck(snapshot, in: context") < playlists.find("reportCancellation: false")
            and "revision: requested.revision, allIDs: display?.allIDs ?? []" in playlists
            and "revision: display.request.revision, allIDs: display.allIDs" in playlists
            and 0 <= reservation.find("guard !removedDownloadedPlaylists.contains(key)") <
                reservation.find("guard revision == downloadedPlaylistRevision") <
                reservation.find("selected.isSubset(of:") < reservation.find("retireSavedPlayCheck()")
            and "request == downloadedPlaylistPlaybackRequest, pendingSavedPlayID == nil" in admission
            and 0 <= admission.find("let matches = await Self.sameDownloadedPlaylist(") <
                admission.find("if let queueRequest, pendingSavedPlayID != queueRequest") <
                admission.find("guard matches, refreshed == downloadedPlaylistRevision")
            and player.count("model.pendingSavedPlayTitle") == 2 and "model.pendingSavedPlayTitle" in stage
            and all(key not in cancel for key in ["playbackTask", "playback.", "transport.", "musicIntentCommands.admit"])
            and "private var showsPause: Bool { model.transport.playbackRequested }" in player
            and "var isPreparing: Bool { controller.phase == .preparing }" in transport,
        "discoveryFallback": 0 <= discovery.find("PersonalDiscovery.acceptsHistorySignal(") <
                discovery.find("let preferences = rank([], basis: basis)") <
                discovery.find("let fromCurrent = rank([current.id], basis: .current)") <
                discovery.find("return rank(seeds, basis: .playlists)")
            and "playlistOnly: !seeds.isEmpty" in discovery
            and "track.matchesRetainedOriginal(track)" in discovery
            and "basis: picks.isEmpty ? [] : basis" in discovery,
        "mixPresentation": all("MacSongMixButton(" in unit for unit in [collections, daily, stage, search])
            and all("MacSongMixView(" in unit for unit in [library, stage, search])
            and "selection.policy == .downloadedOnly" in model and "let file = retainedFile(for: anchor)" in model
            and "file.track.matchesDiscoverySeed(anchor, retained: file.retainedEdition)" in model
            and "PersonalDiscovery.songMix(around: mixAnchor" in discovery
            and "guard !downloadsOnly || ready.contains(mixAnchor.id)" in discovery
            and "retainedAnchor: retainedSeed" in discovery
            and "$0.anchor.matchesDiscoverySeed(anchor, retained: nil)" in discovery
            and "tracks.elementsEqual(result.picks" in discovery,
        "mixAdmission": all(key in mix for key in ["model.songMixSource(for: launch.owner, occurrence: launch.occurrence) == launch",
            "tracks: saved || model.deviceMusicProjection != nil ? [] : model.tracks", "readyIDs: model.downloadedIDs", "request == snapshot",
            "request == action.request", "launch.queueChoice(", "model.canQueue(action.selection)",
            "model.append(action.selection", "model.play(action.selection)", "MacAddToPlaylistSheet(",
            ".confirmationDialog(", "pick.explanation", ".accessibilityActions"])
            and mix.count(".environment(\\.macPlaybackPolicy, .downloadedOnly)") == 2
            and not any(key in mix for key in ["URLSession", "PlexClient", "UserDefaults", "print("]),
        "artistInventory": "MacArtist.grouped(catalog.retained)" in lookup
            and "request.policy == .downloadedOnly ? groups.retainedArtists : groups.artists" in lookup
            and "visibleArtists = output.artists.filter" in lookup
            and "MacMusicIdentity.mediaID($0.id) < MacMusicIdentity.mediaID($1.id)" in lookup
            and 'Text("Artists").tag("artists")' in playlists and 'viewMode == "artists"' in albums
            and "MacPlaylistArtwork(model: model, tracks: artist.tracks" in albums,
        "savedAlbumActions": all("model.albumPlayback(album.tracks, policy: policy, search: search)" in part
            for part in [albums, collections]) and "MacAlbumMenu(model: model, playback: playback)" in collections
            and "if policy == .automatic { return !scope.requiresSavedOriginals }" in queue
            and "guard ready.contains(track.id)" in queue and "track.matchesRetainedOriginal(retained)" in queue
            and "selection.accepts(scope: musicSearchScope" in model and "guard let dispatch = MacQueueDispatch(selection, scope: musicSearchScope" in model,
        "playlistPolicy": all(key in editor for key in ["MacLocalPlaylistAdmission.whole(playlist)?.selection(",
            "target.selection(policy: policy, presentation: presentation, search: search)",
            "model.play(queue(target, presentation: context))", "selection: queue($0, presentation: context)",
            "MacTrackActions(model: model, selection: queue(target", "MacLibraryPlaybackCommands(model: model, selection: queue(target",
            "Playlist position", "Saved original missing"]) and "model.canQueue(selection)" in collections,
        "playlistEdits": all(key in lookup for key in ["final class MacLocalPlaylistFilter", "lifetime?.retire()",
            "ids.allSatisfy({ visible[$0] != nil })", "isCurrent(playlist, query: query)", "in store: isolated LibraryStore",
            "acceptsEdit(store.localPlaylists(account: account)", "guard allowsReordering"])
            and all(key in editor for key in ["query: playlistQuery", "filtered.update(playlist, query: next)",
                "canRemove: canEdit && chosen != nil", "action(target.ids) == target", "filtered.retire()"])
            and "try await target.apply(edit, in: store, account: account)" in model,
        "openingInspection": "DisclosureGroup(\"Next track’s opening\"" in player
            and ".task(id: inspection.request?.id)" in player
            and "guard let request = inspection.request, inspection.isLoading" in player
            and "inspection.finish(result.map" in player and "MacOpeningInspection" in queue
            and transport.count("await controller.inspectUpcomingAudio(id: id)") == 1
            and "occurrence == currentEntryID, upcomingInspectionID == id" in transport
            and "result.id == id" in transport and "URLSession" not in transport,
        "storageReview": "MacSettingsCategory.musicStorage" in services and "MacMusicStorageView(model: model)" in services
            and "model.reviewMusicStorage(session: session, includeImports: includeImports)" in storage_view
            and "if includeImports {" in storage and "store.reviewOriginalStorage(for: source, includingDevice: device)" in storage
            and "store.reviewOriginalStorage(for: source)" in storage and "store.deviceLibrary()" not in storage
            and "profile: context.id" in model and "profile: deviceCollection.librarySessionID" in model
            and "storageWork?.cancel()" in model,
        "storageConfirmation": "session == current && confirmation == id && includeImports == includesImports" in storage
            and "session.matches(store)" in storage and storage.count("store.optimizeOriginalStorage(ticket)") == 1
            and all(key in storage_view for key in [".confirmationDialog(", "presenting: confirmation", "review?.id == receipt.id",
                "counts.possibleDuplicateBytes", "result.removedFileBytes", "Older versions of RevAMPed", ".privacySensitive()"])
            and not any(key in storage + storage_view for key in ["URLSession", "PlexClient", "print(", "UserDefaults",
                "accountID", "authorizationAccountID", "ShareLink", "fileExporter"]),
        "sharedAlbumOrder": "members.sorted(by: MacAlbum.precedes)" in text["Integrations/MacMusicIntentCatalog.swift"]
            and "members.sorted(by: precedes)" in text["App/MacPlaybackPresentation.swift"],
        "stableOutput": stage.count("MacAudioOutputMenu(") == 1 and "MacMeasuredPlayerLayout(kind: .actions)" in stage
            and "pickerStyle(.menu)" in stage and "pickerStyle(.segmented)" in stage
            and "minWidth: 640, minHeight: 560" in stage,
        "timeAndQueue": "MacMeasuredPlayerLayout(kind: .timeline)" in player and ".accessibilityValue(spokenTime)" in player
            and "scrub.cancelDrag()" in player and "MacQueueRemovalFocus(" in player
            and player.count(".macQueuePosition(") >= 5 and "positions[entry.id]" in player,
        "lyricsNavigation": 'keyboardShortcut("j", modifiers: [.command, .option])' in lyrics
            and ".accessibilityFocused($accessibilityLine" in lyrics and "request.occurrence == transport.currentEntryID" in lyrics
            and "followsPlayback, !voiceOverEnabled" in lyrics and "withAnimation(reduceMotion ? nil" in lyrics,
        "artworkAndActivity": all('@AppStorage("' + key + '")' in services for key in
            ["useArtworkColors", "animateArtworkBackgrounds"]) and "presentation.isActive && model.transport.isActivelyPlaying" in stage
            and reactive.count("useArtworkColors ? model.selectedPalette : nil") == 2
            and reactive.count("&& model.transport.isActivelyPlaying") == 2
            and "if reduceTransparency" in text["Views/MacEqualizerView.swift"],
        "sleepTimer": "expected == sleepTimerAdmission" in model and "expectedRevision: expected.revision" in model
            and "sleepTimer.remainingSeconds()" in text["App/MacTransportModel.swift"]
            and len(controls) >= 7 and all("expected:" in line for line in controls)
    }


def portable_coverage(sources, output):
    """Require one named pass per Swift Testing declaration, including actor-isolated tests."""
    # A parameterized test reports a pass for its declaration, plus a case count.
    # Reject unknown annotation shapes instead of silently reducing the inventory.
    source = "\n".join(sources)
    expected = re.findall(r"(?m)^[ \t]*(?:@MainActor\s+)?@Test\b(?:\([^\n]*\))?\s+"
                          r"(?:@MainActor\s+)?func\s+(\w+)\s*\(", source)
    passed = re.findall(r"(?m)^.*?\bTest (\w+)\([^)\n]*\)(?: with [1-9]\d* test cases?)? passed after ", output)
    totals = re.findall(r"Test run with (\d+) tests in (\d+) suites passed", output)
    numbers = [int(value) for value in totals[0]] if len(totals) == 1 else [0, 0]
    exact = (len(expected) == len(set(expected)) == len(re.findall(r"@Test\b", source))
             and sorted(expected) == sorted(passed) and numbers == [len(expected), 2])
    return len(expected), numbers, exact


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--wave", type=int, required=True, choices=range(1, 10000), metavar="NUMBER")
    parser.add_argument("--bin-path", type=Path, help="Directory of the already built SwiftPM Linux test runner")
    parser.add_argument("--receipt", type=Path, help="New JSON file. Existing evidence is never overwritten.")
    args = parser.parse_args()
    if not sys.platform.startswith("linux"):
        parser.error("Use this check only in the Linux cloud workspace.")
    sources = sorted(SOURCES.rglob("*.swift"))
    tests = sorted((TESTS / "Portable").glob("*.swift"))
    fixtures = {
        "homeFixture": TESTS / "MacHomeProfileLockChecks.swift.fixture",
        "downloadFixture": TESTS / "MacDownloadedPlaylistFlowChecks.swift.fixture",
        "intentFixture": TESTS / "MacMusicIntentChecks.swift.fixture",
        "deviceFixture": TESTS / "MacDeviceCollectionChecks.swift.fixture",
        "visualizerFixture": TESTS / "MacVisualizerDevicePaletteChecks.swift.fixture",
    }
    adapters = [SOURCES / "App" / (name + ".swift") for name in ADAPTERS]
    adapters.append(SOURCES / "Views/EQReactivePolicy.swift")
    inputs = sources + tests + list(fixtures.values()) + [Path(__file__).resolve(), MAC / "RevAMPed.xcodeproj" / "project.pbxproj"]
    # Include the shared source contracts used by this wave. Do not inspect
    # any live provider, listening ledger, user home or generated build path.
    contracts = [
        ROOT / "Package.swift",
        ROOT / "packages/RevAMPedDomain/Sources/RevAMPedDomain/Models.swift",
        ROOT / "packages/PlexKit/Sources/PlexKit/PlexClient.swift",
        ROOT / "packages/PlexKit/Sources/PlexKit/PlexDiagnostics.swift",
        ROOT / "packages/LibraryStore/Sources/LibraryStore/LibraryStore.swift",
        ROOT / "packages/LibraryStore/Sources/LibraryStore/PrivateListeningHistory.swift",
        ROOT / "packages/RevAMPedDomain/Sources/RevAMPedDomain/MusicSearch.swift",
        ROOT / "packages/RevAMPedDomain/Sources/RevAMPedDomain/MusicSearchLibrary.swift",
        ROOT / "contracts/search-v1.json",
    ]
    supporting_contracts = [
        ROOT / "packages/RevAMPedDomain/Sources/RevAMPedDomain/DeviceMusicProjection.swift",
        ROOT / "packages/LibraryStore/Sources/LibraryStore/StorageModels.swift",
        ROOT / "packages/LibraryStore/Sources/LibraryStore/LocalMusicImport.swift",
        ROOT / "packages/LibraryStore/Sources/LibraryStore/DeviceMusicCuration.swift",
        ROOT / "packages/RevAMPedDomain/Sources/PrismCore/PrismCore.c",
        ROOT / "packages/RevAMPedDomain/Sources/RevAMPedDomain/LocalMusicModels.swift",
        ROOT / "packages/RevAMPedDomain/Sources/RevAMPedDomain/PersonalDiscovery.swift",
        ROOT / "packages/RevAMPedDomain/Sources/RevAMPedDomain/MusicLabels.swift",
        ROOT / "packages/LibraryStore/Sources/LibraryStore/DownloadsSnapshot.swift",
        ROOT / "packages/LibraryStore/Sources/LibraryStore/LocalCuration.swift",
        ROOT / "packages/LibraryStore/Sources/LibraryStore/RetainedAssetPool.swift",
        ROOT / "packages/PlaybackKit/Sources/PlaybackKit/PreparedBoundaryMeasurement.swift",
        ROOT / "packages/PlaybackKit/Sources/PlaybackKit/PlaybackController.swift",
    ]
    inputs += supporting_contracts
    inputs += contracts
    before = digest(inputs)
    text = {p.relative_to(SOURCES).as_posix(): p.read_text() for p in sources}
    checks = source_checks(text)
    project = (MAC / "RevAMPed.xcodeproj" / "project.pbxproj").read_text()
    group = re.search(r"^([A-F0-9]{24}) = \{isa = PBXFileSystemSynchronizedRootGroup; path = Sources; sourceTree = [^;]+;\};$",
                      project, re.MULTILINE)
    checks["synchronizedSources"] = bool(group and
        f"fileSystemSynchronizedGroups = ({group[1]}); name = RevAMPedMac;" in project
        and "EXCLUDED_SOURCE_FILE_NAMES" not in project and all(path in sources for path in adapters))
    package, domain, provider, diagnostics, store, history, parser_source, search_source, vectors = [
        path.read_text() for path in contracts
    ]
    ranking = (ROOT / "packages/RevAMPedDomain/Sources/RevAMPedDomain/PersonalDiscovery.swift").read_text()
    checks["matchingSongMixSource"] = all(term in ranking for term in (
        "guard matchesRetainedOriginal(selected)",
        "let row = retainedEdition(bytes: bytes)",
        "let seed = selected.retainedEdition(bytes: bytes)",
        "actual.matchesDiscoverySeed(anchor, retained: witness)",
        "let witness = containsSource(anchor.id, in: offlineReady) ? retainedAnchor : nil",
        "artistID.hasSameSource(as: current)",
        "albumID.hasSameSource(as: current)",
    ))
    checks["sharedContracts"] = (
        all(name in package for name in ADAPTERS)
        and 'selection("MacEQPolicy", "apps/macos/Sources/Views", files("EQReactivePolicy")' in package
        and "func matchesRetainedOriginal(" in domain
        and "func retainedEdition(bytes: Int64)" in domain
        and "func removeRetention(_ retentionID: String, account: String, matching original: OfflineTrack)" in store
        and "canRequestOfflineOriginals = false" in provider
        and "struct PlexConnectionChecks" in diagnostics
        and "func clearConnectionChecks(_ reviewed: PlexConnectionChecks)" in provider
        and "func acquirePlaybackLease(matching track: Track)" in store
        and "func refreshOnForeground()" in history
        and "excludingDisplayTitle: Bool" in parser_source
        and "record.metadata.title == nil" in search_source
        and "func search(_ library: MusicSearchLibrary" in search_source
        and len(json.loads(vectors)["vectors"]) >= 24
    )
    compiler = subprocess.run(["swiftc", "--version"], capture_output=True, text=True, check=True)
    version = re.search(r"Swift version ([0-9.]+)", compiler.stdout)
    record = {
        "schema": 2, "platform": "macOS", "host": "linux", "wave": args.wave,
        "recordedAtUTC": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "swiftVersion": version[1] if version else "unresolved",
        "searchVectorCount": len(json.loads(vectors)["vectors"]),
        "entryPoint": "RevAMPedMacApp", "sources": len(sources), "inputDigestSHA256": before,
        "sharedContractDigestSHA256": digest(contracts + supporting_contracts), "nativeFixturesExecuted": False,
        "adapterDigestSHA256": digest(adapters + tests), "staticChecks": checks,
        "syntax": {}, "portableTests": {"status": "not-run"},
        "native": {"status": "open", "requires": [
            "Xcode SDK build", "Settings and window lifecycle", "controlled Home fixture",
            "saved-playlist fixture", "accessibility and motion", "offline relaunch", "audio and system controls",
            "640x560 reflow and Output attachment", "keyboard and VoiceOver cue focus",
            "Connected Services disclosure lifecycle and stale-clear handling",
            "Mac library, playlist, Command Search and App Intent interactions",
            "saved search actions through queue and post-refresh lease admission",
            "Playback menu and Option-Command-period after Command Search closes the last window, sheet cancellation and automatic advancement during a check",
            "slow saved Play in Library, Mini Player and Now Playing with empty and active queues, pointer, VoiceOver, Reduce Motion and stale Cancel",
            "C18 actions with saved music, VoiceOver, keyboard and pending playlist filtering",
            "Settings storage confirmation, active playback, cancellation and migration",
            "Audio Details on-demand head levels, navigation and queue changes",
            "Music label preferences, file authority and long text on native rows",
            "Song mix preview, cache-only covers, replacement and queue admissions after search dismissal",
            "Measured-size conflicts at playlist focus, badge, search result and saved queue actions",
            "Individual download removal after a replacement, mixed ownership and profile changes",
            "Device playlist refresh while a command, sheet or App Intent is pending",
            "Large device library projection, search and mix performance during import and cancellation",
            "active and inactive EQ titlebar in both transparency modes"
        ]}
    }
    for mode, definitions in [("debug", ["-D", "DEBUG"]), ("release", [])]:
        command = ["swiftc", "-frontend", "-parse", "-swift-version", "6", *definitions]
        result = subprocess.run(command + list(map(str, sources)), capture_output=True)
        record["syntax"][mode] = result.returncode == 0
    for name, fixture in fixtures.items():
        result = subprocess.run(["swiftc", "-frontend", "-parse", "-swift-version", "6", "-D", "DEBUG", "-"],
                                input=fixture.read_bytes(), capture_output=True)
        record["syntax"][name] = result.returncode == 0
    if args.bin_path:
        directory = args.bin_path.resolve()
        runner = directory / "MacListeningTests-test-runner"
        library = directory / "MacListeningTests.so"
        if runner.is_file() and library.is_file():
            newest = max(p.stat().st_mtime_ns for p in adapters + tests)
            fresh = library.stat().st_mtime_ns >= newest
            result = subprocess.run([str(runner), "--testing-library", "swift-testing"],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            expected, numbers, exact = portable_coverage(
                [path.read_text() for path in tests], result.stdout.decode("utf-8", errors="replace"))
            ok = fresh and result.returncode == 0 and exact and expected >= 78
            record["portableTests"] = {
                "status": "passed" if ok else "failed", "tests": numbers[0], "suites": numbers[1],
                "expected": expected, "namedPassesMatch": exact, "freshByModificationTime": fresh,
                "testLibrarySHA256": hashlib.sha256(library.read_bytes()).hexdigest()
            }
    record["stableInputs"] = digest(inputs) == before
    ok = all(checks.values()) and all(record["syntax"].values()) and record["stableInputs"]
    if args.bin_path:
        ok = ok and record["portableTests"]["status"] == "passed"
    encoded = json.dumps(record, sort_keys=True, indent=2)
    if args.receipt:
        with args.receipt.open("x", encoding="utf-8") as output:
            output.write(encoded + "\n")
    print(encoded)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
