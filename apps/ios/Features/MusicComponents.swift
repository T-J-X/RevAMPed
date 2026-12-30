import SwiftUI
import DesignSystem
import RevAMPedDomain

struct CoverArt: View {
    let model: AppModel
    let track: Track
    var pixels = 360
    @State private var artwork: LoadedArtwork?

    private var request: ArtworkRequest {
        let record = model.localRecord(for: track)
        return ArtworkRequest(id: track.id, path: track.artworkPath, pixels: pixels,
                              presentationID: model.libraryPresentationID, artifactID: record?.artifactID,
                              embeddedSHA256: record?.artwork?.sha256, availability: record?.availability,
                              canUseLibrary: model.canUseSelectedLibrary)
    }

    var body: some View {
        let openingRequest = request
        ZStack {
            #if DEBUG
            if model.isDesignStudy {
                StudyArtwork(seed: studySeed)
            } else {
                ArtworkPlaceholder()
                if let artwork, artwork.request == openingRequest {
                    Image(uiImage: artwork.image).resizable().scaledToFit()
                }
            }
            #else
            ArtworkPlaceholder()
            if let artwork, artwork.request == openingRequest {
                Image(uiImage: artwork.image).resizable().scaledToFit()
            }
            #endif
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 12))
        .accessibilityHidden(true)
        .task(id: openingRequest) {
            guard !Task.isCancelled, openingRequest == request else { return }
            artwork = nil
            #if DEBUG
            if model.isDesignStudy { return }
            #endif
            let bytes = await model.artworkData(for: track, pixels: pixels)
            guard !Task.isCancelled, openingRequest == request else { return }
            artwork = bytes.flatMap(UIImage.init(data:)).map { LoadedArtwork(request: openingRequest, image: $0) }
        }
    }

    #if DEBUG
    private var studySeed: Int {
        Int(track.albumID?.key.split(separator: "-").last ?? "0") ?? 0
    }
    #endif
}

private struct ArtworkRequest: Hashable {
    let id: MediaID
    let path: String?
    let pixels: Int
    let presentationID: UUID
    let artifactID: UUID?
    let embeddedSHA256: String?
    let availability: LocalMusicAvailability?
    let canUseLibrary: Bool
}

private struct LoadedArtwork {
    let request: ArtworkRequest
    let image: UIImage
}

/// Compact annotations are shared by native rows, playlists and the player.
/// Selecting Audio Details always opens the full inspection view.
struct SongLabelSettings: DynamicProperty {
    @AppStorage(MusicLabelPreferences.explicitKey) var showExplicit = true
    @AppStorage(MusicLabelPreferences.qualityKey) var showQuality = false
    @AppStorage(MusicLabelPreferences.codecKey) var showCodec = false
    @Environment(\.locale) private var locale

    @MainActor
    func line(for track: Track, model: AppModel? = nil, inspected: AudioQuality? = nil,
              onPlayer: Bool = false) -> SongLabelLine {
        let preferences = MusicLabelPreferences(showExplicit: showExplicit, showQuality: showQuality, showCodec: showCodec)
        let saved = showCodec || showQuality ? model?.savedQuality(for: track) : nil
        let quality = inspected ?? saved ?? (model == nil ? track.parts.first?.quality : model?.sourceQuality(for: track))
        let labels = preferences.labels(advisory: track.advisory, source: quality, locale: locale)
        let origin: String
        if inspected != nil || model?.isUsingDeviceLibrary == true { origin = String(localized: "File") }
        else if saved != nil { origin = String(localized: "Saved file") }
        else { origin = String(localized: "Source") }
        return SongLabelLine(labels: labels, origin: origin, onPlayer: onPlayer)
    }
}

struct SongLabelLine: View {
    let labels: MusicLabels
    let origin: String
    var onPlayer = false
    var spoken: String {
        [labels.explicit ? String(localized: "Explicit") : nil,
         labels.sourceText.map { "\(origin) · \($0)" }].compactMap { $0 }.joined(separator: ", ")
    }
    func spoken(after prefix: String) -> String { spoken.isEmpty ? prefix : "\(prefix), \(spoken)" }

    var body: some View {
        if labels.explicit || labels.sourceText != nil {
            Text(verbatim: spoken)
                .font(.caption.weight(.medium))
                .foregroundStyle(onPlayer ? Color.primary : Prism.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("music.inlineLabels")
        }
    }
}

struct TrackRow: View {
    let model: AppModel
    let track: Track
    let isDownloaded: Bool
    var playbackPolicy: QueueEntryPlaybackPolicy = .automatic
    var playlistPosition: (number: Int, count: Int)? = nil
    let play: () -> Void
    @State private var recovery: TrackRecoveryRequest?
    var labels = SongLabelSettings()

    private func songLabel(playable: Bool) -> Text {
        if let position = playlistPosition {
            return playable
                ? Text("Play \(track.title), \(track.artist), song \(position.number) of \(position.count)")
                : Text("\(track.title), \(track.artist), unavailable, song \(position.number) of \(position.count)")
        }
        return playable ? Text("Play \(track.title), \(track.artist)") : Text("\(track.title), \(track.artist), unavailable")
    }

    var body: some View {
        let context = model.libraryPresentationID
        let canPlay = model.canStart(track, policy: playbackPolicy)
        let facts = labels.line(for: track, model: model)
        HStack(spacing: 12) {
            Button {
                guard context == model.libraryPresentationID else { return }
                if model.canStart(track, policy: playbackPolicy) { play() }
                else { recovery = TrackRecoveryRequest(model: model, track: track) }
            } label: {
                HStack(spacing: 12) {
                    CoverArt(model: model, track: track, pixels: 160).frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title).font(.body.weight(.medium)).foregroundStyle(.primary)
                        Text(track.artist).font(.subheadline).foregroundStyle(Prism.secondaryText)
                        if !canPlay {
                            Text("Unavailable · Open Library to recover")
                                .font(.caption).foregroundStyle(Prism.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            facts
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if model.isUsingDeviceLibrary && canPlay {
                        Image(systemName: "internaldrive")
                            .foregroundStyle(Prism.secondaryText)
                            .accessibilityLabel("Original on this device")
                    } else if !model.isUsingDeviceLibrary && isDownloaded && canPlay && model.hasSavedOriginal(track) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Prism.secondaryText)
                            .accessibilityLabel("Downloaded")
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(songLabel(playable: canPlay))
            .accessibilityValue(Text(verbatim: canPlay ? facts.spoken : ""))
            .accessibilityHint(canPlay ? Text("Play this track") : Text("Show recovery options in Library"))
            TrackFavouriteControl(model: model, track: track, context: model.favouritesContext)
            TrackActions(model: model, track: track, isDownloaded: isDownloaded, playbackPolicy: playbackPolicy)
        }
        .accessibilityElement(children: .contain)
        .padding(.vertical, 5)
        .modifier(TrackRecoveryAlert(model: model, request: $recovery))
        .onChange(of: model.libraryPresentationID) { _, _ in recovery = nil }
        .onChange(of: track.id) { _, _ in recovery = nil }
    }
}

/// Confirmed membership belongs to the model; the Bool command admits a request only.
@MainActor
struct TrackFavouriteControl: View {
    @Environment(MusicWindow.self) private var musicWindow
    let model: AppModel
    let track: Track
    let context: AppModel.FavouritesContext?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var isVisible = false
    @State private var mountID: UUID?
    @State private var feedback: FavouriteControlFeedback?

    var body: some View {
        let openingMount = mountID
        let openingContext = context
        let state = openingContext.map { model.favouriteState(for: track, context: $0) }
        let presentation = model.favouritesPresentation
        let isLoading = openingContext != nil && presentation.context == openingContext
            && state?.confirmedValue == nil && (presentation.state == .loading || presentation.isRefreshing)
        let hasReadError = openingContext != nil && presentation.context == openingContext
            && state?.confirmedValue == nil && presentation.error != nil
        Button {
            guard feedback == nil, isCurrentMount(openingMount, context: openingContext) else { return }
            guard let openingContext else {
                showFeedback(.unavailable, context: nil)
                return
            }
            let current = model.favouriteState(for: track, context: openingContext)
            guard let state, current == state else {
                showFeedback(.notAdmitted, context: openingContext)
                return
            }
            guard current.canChange else {
                showFeedback(unavailableReason(for: current, context: openingContext), context: openingContext)
                return
            }
            if model.toggleTrackFavourite(track, expectedContext: openingContext) {
                renewMount()
            } else {
                showFeedback(.notAdmitted, context: openingContext)
            }
        } label: {
            ZStack(alignment: .bottomTrailing) {
                if state?.isPending == true || isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: state?.confirmedValue == true ? "heart.fill" : "heart")
                        .font(.body.weight(.semibold))
                    if state?.error != nil || hasReadError {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.caption2).foregroundStyle(.orange)
                    } else if state?.confirmedValue == nil {
                        Image(systemName: "questionmark.circle.fill")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(8)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.glass)
        .disabled(state?.isPending == true || openingMount == nil || feedback != nil || scenePhase != .active)
        .accessibilityLabel(actionLabel(for: state))
        .accessibilityValue(statusLabel(for: state, presentation: presentation))
        .accessibilityHint(actionHint(for: state))
        .accessibilityIdentifier("track.favourite.control")
        .alert("Favourites", item: $feedback) { request in
            Button("Open Library") {
                guard request.trackID == track.id, request.presentationID == model.libraryPresentationID,
                      isCurrentMount(request.mountID, context: request.context) else { return }
                musicWindow.show(.library)
                dismiss()
            }
            Button("OK", role: .cancel) {}
        } message: { request in
            feedbackMessage(request.reason)
        }
        .onAppear {
            isVisible = true
            renewMount()
        }
        .onDisappear {
            isVisible = false
            mountID = nil
            feedback = nil
        }
        .onChange(of: scenePhase) { _, _ in resetMount() }
        .onChange(of: context) { _, _ in resetMount() }
        .onChange(of: model.favouritesContext) { _, _ in resetMount() }
        .onChange(of: model.libraryPresentationID) { _, _ in resetMount() }
        .onChange(of: track.id) { _, _ in resetMount() }
        .onChange(of: state) { _, _ in resetMount() }
        .onChange(of: presentation.state) { _, _ in resetMount() }
        .onChange(of: presentation.error) { _, _ in resetMount() }
        .onChange(of: feedback == nil) { _, dismissed in
            if dismissed { renewMount() }
        }
    }

    private func isCurrentMount(_ expected: UUID?, context expectedContext: AppModel.FavouritesContext?) -> Bool {
        expected != nil && expected == mountID && isVisible && scenePhase == .active
            && expectedContext == context && expectedContext == model.favouritesContext
    }

    private func renewMount() {
        mountID = isVisible && scenePhase == .active && feedback == nil ? UUID() : nil
    }

    private func resetMount() {
        feedback = nil
        renewMount()
    }

    private func showFeedback(_ reason: FavouriteControlFeedback.Reason, context: AppModel.FavouritesContext?) {
        let ticket = UUID()
        mountID = ticket
        feedback = FavouriteControlFeedback(mountID: ticket, context: context, trackID: track.id,
                                             presentationID: model.libraryPresentationID, reason: reason)
    }

    private func unavailableReason(for state: AppModel.FavouriteState, context: AppModel.FavouritesContext) -> FavouriteControlFeedback.Reason {
        let presentation = model.favouritesPresentation
        guard presentation.context == context else { return .unavailable }
        if let error = state.error ?? presentation.error { return .failed(error) }
        if state.confirmedValue == nil {
            return presentation.state == .loading || presentation.isRefreshing ? .loading : .unknown
        }
        return .blocked
    }

    private func actionLabel(for state: AppModel.FavouriteState?) -> Text {
        if state?.isPending == true { return Text("Saving favourites for \(track.title)") }
        guard state?.canChange == true, let confirmed = state?.confirmedValue else {
            return Text("Favourites status for \(track.title)")
        }
        if state?.error != nil {
            return confirmed ? Text("Retry removing \(track.title) from favourites") : Text("Retry adding \(track.title) to favourites")
        }
        return confirmed ? Text("Remove \(track.title) from favourites") : Text("Add \(track.title) to favourites")
    }

    private func actionHint(for state: AppModel.FavouriteState?) -> Text {
        guard state?.canChange == true else { return Text("Show favourites status and Library recovery options") }
        return state?.error != nil ? Text("Retry the change that was not saved") : Text("Change this track’s favourites membership")
    }

    private func statusLabel(for state: AppModel.FavouriteState?, presentation: AppModel.FavouritesPresentation) -> Text {
        if state?.isPending == true {
            return state?.confirmedValue == true ? Text("Saving. Confirmed favourite") : Text("Saving. Confirmed not a favourite")
        }
        if let error = state?.error { return Text("Change not saved. \(error)") }
        guard let confirmed = state?.confirmedValue else {
            guard context != nil, presentation.context == context else { return Text("Favourites are unavailable in this context") }
            if let error = presentation.error { return Text("Favourites could not be loaded. \(error)") }
            if presentation.state == .loading || presentation.isRefreshing { return Text("Favourites are loading") }
            return Text("Favourite state is not known")
        }
        if state?.canChange != true {
            return confirmed ? Text("Favourite. Changes are unavailable in the current library")
                             : Text("Not a favourite. Changes are unavailable in the current library")
        }
        return confirmed ? Text("Favourite") : Text("Not a favourite")
    }

    private func feedbackMessage(_ reason: FavouriteControlFeedback.Reason) -> Text {
        switch reason {
        case .unavailable: Text("Favourites are unavailable in this context. Open Library to select or recover your music library.")
        case .loading: Text("Favourites are loading. No membership change has been made. Try again when loading finishes.")
        case .unknown: Text("This track’s favourite state is not known. Open Library to refresh favourites before making a change.")
        case .blocked: Text("This track’s favourites membership cannot be changed in the current library. Open Library for recovery options.")
        case .notAdmitted: Text("The track or favourites state changed. No request was admitted. Try again using the current track and library.")
        case .failed(let error): Text("Favourites could not be loaded or changed. \(error) Open Library to retry.")
        }
    }
}

private struct FavouriteControlFeedback {
    enum Reason {
        case unavailable, loading, unknown, blocked, notAdmitted
        case failed(String)
    }
    let mountID: UUID
    let context: AppModel.FavouritesContext?
    let trackID: MediaID
    let presentationID: UUID
    let reason: Reason
}

struct TrackActions: View {
    @Environment(MusicWindow.self) private var musicWindow
    let model: AppModel
    let track: Track
    let isDownloaded: Bool
    var playbackPolicy: QueueEntryPlaybackPolicy = .automatic
    var onOpenLibrary: (() -> Void)? = nil
    @State private var downloadOperationID: UUID?
    @State private var mix: SongMixRequest?
    @State private var removal: TrackActionRequest?
    @State private var playlistAddition: LocalPlaylistAdditionRequest?
    @State private var devicePlaylistAddition: DevicePlaylistAdditionRequest?
    @State private var recovery: TrackRecoveryRequest?
    @Environment(\.scenePhase) private var scenePhase
    @State private var queueMenuMountID: UUID?
    @State private var queueMenuVisible = false
    @State private var queueActionRejected = false

    var body: some View {
        let context = model.libraryPresentationID
        let catalogRevision = model.listeningCatalogRevision
        let queueRequest = DeviceQueueActionRequest(model: model, tracks: [track])
        let openingMountID = queueMenuMountID
        Menu {
            if model.isUsingDeviceLibrary {
                if model.canPlay(track) {
                    playAction(context: context)
                    songMixAction(context: context, catalogRevision: catalogRevision, mount: openingMountID)
                    if let queueRequest, let openingMountID {
                        DeviceQueueActions(model: model, request: queueRequest, playbackPolicy: playbackPolicy, isCurrentMount: {
                            queueMenuVisible && queueMenuMountID == openingMountID && !hasActionPresentation
                        }, onRejection: {
                            guard context == model.libraryPresentationID else { return }
                            queueActionRejected = true
                        })
                    }
                    Text("Original on this device")
                } else {
                    recoveryAction(context: context)
                }
                if let record = model.localRecord(for: track), record.availability != .removed {
                    Button("Add to playlist", systemImage: "text.badge.plus") {
                        guard context == model.libraryPresentationID, model.isUsingDeviceLibrary else { return }
                        guard let request = DevicePlaylistAdditionRequest(model: model, tracks: [track]) else {
                            recovery = TrackRecoveryRequest(model: model, track: track)
                            return
                        }
                        devicePlaylistAddition = request
                    }
                    .disabled(!model.canUseSelectedLibrary || model.deviceCollection.libraryID != model.deviceLibraryID)
                    .accessibilityIdentifier("device.track.addtoplaylist")
                }
                if let quality = model.sourceQuality(for: track) {
                    TrackSourceFacts(quality: quality, available: model.canPlay(track))
                }
                Button("Open Library", systemImage: "music.note.house") {
                    guard context == model.libraryPresentationID else { return }
                    musicWindow.show(.library)
                    onOpenLibrary?()
                }
            } else if model.canStart(track, policy: playbackPolicy) {
                playAction(context: context)
                songMixAction(context: context, catalogRevision: catalogRevision, mount: openingMountID)
                if !model.isPersonalQueue {
                    Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                        append(playNext: true, context: context, mountID: openingMountID)
                    }
                    .accessibilityIdentifier("track.queue.playnext")
                    Button("Add to queue", systemImage: "text.badge.plus") {
                        append(playNext: false, context: context, mountID: openingMountID)
                    }
                    .accessibilityIdentifier("track.queue.append")
                }
                Button("Add to playlist", systemImage: "text.badge.plus") {
                    guard context == model.libraryPresentationID, !model.isUsingDeviceLibrary,
                          model.canPlay(track), let account = model.collection.account,
                          track.id.account == account, !model.requiresProfileSelection else { return }
                    playlistAddition = .init(account: account, accountSessionID: model.collection.accountSessionID, tracks: [track])
                }
                .disabled(model.collection.account == nil || track.id.account != model.collection.account
                          || model.requiresProfileSelection)
                if isDownloaded, let artifact = model.removableArtifact(for: track) {
                    Button("Remove download", systemImage: "trash", role: .destructive) {
                        guard context == model.libraryPresentationID, !model.isUsingDeviceLibrary,
                              model.canPlay(track), model.removableArtifact(for: track) == artifact else { return }
                        removal = TrackActionRequest(track: track, presentationID: context, artifactID: artifact)
                    }
                } else if !model.hasSavedOriginal(track), model.canRequestOfflineOriginals {
                    Button("Download original", systemImage: "arrow.down.circle") {
                        guard context == model.libraryPresentationID, !model.isUsingDeviceLibrary,
                              model.canPlay(track), downloadOperationID == nil, model.transferSummary == nil else { return }
                        let operationID = UUID()
                        downloadOperationID = operationID
                        Task {
                            defer {
                                if context == model.libraryPresentationID, downloadOperationID == operationID {
                                    downloadOperationID = nil
                                }
                            }
                            guard !Task.isCancelled, context == model.libraryPresentationID,
                                  !model.isUsingDeviceLibrary, model.canPlay(track) else { return }
                            await model.download(track)
                        }
                    }
                    .disabled(downloadOperationID != nil || model.transferSummary != nil)
                    if model.transferSummary != nil { Text("A download is already in progress") }
                }
            } else {
                recoveryAction(context: context)
            }
        } label: {
            Image(systemName: downloadOperationID != nil ? "arrow.down.circle" : "ellipsis")
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel("Actions for \(track.title)")
        .onAppear {
            queueMenuVisible = true
            renewQueueMenuMount()
        }
        .onDisappear {
            queueMenuVisible = false
            queueMenuMountID = nil
        }
        .onChange(of: scenePhase) { _, _ in renewQueueMenuMount() }
        .onChange(of: hasActionPresentation) { _, _ in renewQueueMenuMount() }
        .alert("Music changed", isPresented: $queueActionRejected) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("No tracks were added. Reopen Actions to use the current available music.")
        }
        .sheet(item: $mix) { request in
            SongMixView(model: model, request: request).id(request.id)
        }
        .sheet(item: $playlistAddition) { request in
            AddTracksToLocalPlaylistView(model: model.collection, request: request)
                .id(request.id)
        }
        .sheet(item: $devicePlaylistAddition) { request in
            AddTracksToDevicePlaylistView(model: model, request: request)
                .id(request.id)
        }
        .confirmationDialog("Remove this download?", item: $removal, titleVisibility: .visible) { request in
            Button("Remove download", role: .destructive) {
                guard request.presentationID == model.libraryPresentationID, !model.isUsingDeviceLibrary,
                      model.canPlay(request.track) else { return }
                Task {
                    guard !Task.isCancelled, request.presentationID == model.libraryPresentationID,
                          !model.isUsingDeviceLibrary, model.canPlay(request.track) else { return }
                    await model.removeDownload(request.track, artifactID: request.artifactID)
                }
            }
        } message: { request in
            Text("Remove the download of \(request.track.title)? A saved playlist may still keep a copy. The original stays on Plex.")
        }
        .modifier(TrackRecoveryAlert(model: model, request: $recovery, onOpenLibrary: onOpenLibrary))
        .onChange(of: model.deviceCollection.librarySessionID) { _, _ in devicePlaylistAddition = nil }
        .onChange(of: model.libraryPresentationID) { _, _ in resetActions() }
        .onChange(of: track.id) { _, _ in resetActions() }
    }

    private func songMixAction(context: UUID, catalogRevision: UUID, mount: UUID?) -> some View {
        Button("Make a Song Mix", systemImage: "music.note.list") {
            guard scenePhase == .active, queueMenuVisible, let mount, mount == queueMenuMountID,
                  !hasActionPresentation else { return }
            let request = SongMixRequest(track: track, contextID: context, catalogRevision: catalogRevision,
                retainedOnly: !model.isUsingDeviceLibrary && playbackPolicy == .downloadedOnly)
            guard request.isCurrent(in: model) else { return }
            mix = request
        }
        .accessibilityIdentifier("track.songMix")
    }

    private func playAction(context: UUID) -> some View {
        Button("Play now", systemImage: "play.fill") {
            model.requestPlayback([track], expectedContextID: context, playbackPolicy: playbackPolicy)
        }
    }

    private func append(playNext: Bool, context: UUID, mountID: UUID?) {
        guard scenePhase == .active, queueMenuVisible, let mountID, queueMenuMountID == mountID,
              !hasActionPresentation, context == model.libraryPresentationID, model.canPlay(track) else { return }
        if !model.appendToQueue([track], playNext: playNext, expectedContextID: context,
                                playbackPolicy: playbackPolicy) {
            queueActionRejected = true
        }
    }

    private func recoveryAction(context: UUID) -> some View {
        Button("Track unavailable", systemImage: "exclamationmark.circle") {
            guard context == model.libraryPresentationID else { return }
            recovery = TrackRecoveryRequest(model: model, track: track)
        }
    }

    private func resetActions() {
        mix = nil
        downloadOperationID = nil
        removal = nil
        playlistAddition = nil
        devicePlaylistAddition = nil
        recovery = nil
        queueActionRejected = false
        renewQueueMenuMount()
    }

    private var hasActionPresentation: Bool {
        mix != nil || removal != nil || playlistAddition != nil || devicePlaylistAddition != nil || recovery != nil || queueActionRejected
    }

    private func renewQueueMenuMount() {
        queueMenuMountID = queueMenuVisible && scenePhase == .active && !hasActionPresentation ? UUID() : nil
    }
}

/// Capture in the visible host's body before constructing a deferred native Menu.
/// The whole ordered selection must belong to the genuine selected device catalog.
struct DeviceQueueActionRequest: Sendable {
    let libraryID: DeviceLibraryID
    let accountID: String?
    let presentationID: UUID
    let librarySessionID: UUID
    let playableTrackCount: Int
    let unavailableTrackCount: Int
    private let members: [Member]

    private struct Member: Sendable {
        let id: LocalMusicID
        let track: Track
        let artifactID: UUID
        let originalSHA256: String
        let isPlayable: Bool
    }

    @MainActor init?(model: AppModel, tracks: [Track]) {
        guard let library = model.deviceLibraryID, model.canUseSelectedLibrary,
              model.deviceCollection.libraryID == library, !tracks.isEmpty else { return nil }
        var captured: [Member] = []
        for track in tracks {
            guard let record = model.localRecord(for: track), record.id.libraryID == library else { return nil }
            captured.append(Member(id: record.id, track: record.track, artifactID: record.artifactID,
                                   originalSHA256: record.originalSHA256, isPlayable: model.canPlay(record.track)))
        }
        libraryID = library
        accountID = model.accountID
        presentationID = model.libraryPresentationID
        librarySessionID = model.deviceCollection.librarySessionID
        members = captured
        playableTrackCount = captured.count { $0.isPlayable }
        unavailableTrackCount = captured.count - playableTrackCount
    }

    /// Revalidate synchronously at tap, preserving repeats and caller order. A changed
    /// source or playable subset rejects the whole action; reopening shows fresh counts.
    @MainActor func admittedTracks(in model: AppModel) -> [Track]? {
        guard model.deviceLibraryID == libraryID, model.accountID == accountID,
              model.libraryPresentationID == presentationID, model.canUseSelectedLibrary,
              model.deviceCollection.libraryID == libraryID,
              model.deviceCollection.librarySessionID == librarySessionID else { return nil }
        var admitted: [Track] = []
        for member in members {
            guard let record = model.localRecord(for: member.track),
                  record.id == member.id, record.artifactID == member.artifactID,
                  record.originalSHA256 == member.originalSHA256,
                  model.canPlay(record.track) == member.isPlayable else { return nil }
            if member.isPlayable { admitted.append(record.track) }
        }
        return admitted
    }
}

/// Buttons only: the caller owns the native Menu and a renewed/retired host UUID.
/// Rejection feedback belongs to that stable host, never a transient menu child.
struct DeviceQueueActions: View {
    let model: AppModel
    let request: DeviceQueueActionRequest
    var playbackPolicy: QueueEntryPlaybackPolicy = .automatic
    let isCurrentMount: @MainActor () -> Bool
    let onRejection: @MainActor () -> Void
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            Button(request.unavailableTrackCount == 0 ? "Play next" : "Play available tracks next",
                   systemImage: "text.line.first.and.arrowtriangle.forward") {
                append(playNext: true)
            }
            .disabled(request.playableTrackCount == 0)
            .accessibilityIdentifier("device.queue.playnext")
            Button(request.unavailableTrackCount == 0 ? "Add to queue" : "Add available tracks to queue",
                   systemImage: "text.badge.plus") {
                append(playNext: false)
            }
            .disabled(request.playableTrackCount == 0)
            .accessibilityIdentifier("device.queue.append")
            if request.unavailableTrackCount > 0 {
                Text("Available: \(request.playableTrackCount). Unavailable originals skipped: \(request.unavailableTrackCount).",
                     comment: "Queue menu disclosure; first count is available entries, second is skipped unavailable entries. Repeated tracks count separately.")
            }
        }
    }

    private func append(playNext: Bool) {
        guard scenePhase == .active, isCurrentMount() else { return }
        guard let tracks = request.admittedTracks(in: model), !tracks.isEmpty else {
            onRejection()
            return
        }
        guard model.appendToQueue(tracks, playNext: playNext, expectedContextID: request.presentationID,
                                  playbackPolicy: playbackPolicy) else {
            onRejection()
            return
        }
    }
}

private struct TrackActionRequest {
    let track: Track
    let presentationID: UUID
    let artifactID: UUID
}

private struct TrackSourceFacts: View {
    let quality: AudioQuality
    let available: Bool

    var body: some View {
        Section {
            if let codec = quality.codec { Text("Codec: \(codec)") }
            if let container = quality.container { Text("Container: \(container)") }
            if let rate = quality.sampleRate { Text("Sample rate: \(rate, format: .number) Hz") }
            if let depth = quality.bitDepth { Text("Bit depth: \(depth)") }
            Text("Source facts do not describe the current audio output.")
        } header: {
            if available { Text("Inspected source") }
            else { Text("Last inspected source") }
        }
    }
}

private struct TrackRecoveryRequest {
    let presentationID: UUID
    let isDevice: Bool
    let isLoading: Bool
    let canUseLibrary: Bool
    let availability: LocalMusicAvailability?

    @MainActor init(model: AppModel, track: Track) {
        presentationID = model.libraryPresentationID
        isDevice = model.isUsingDeviceLibrary
        isLoading = model.isLoadingDeviceLibrary
        canUseLibrary = model.canUseSelectedLibrary
        availability = model.localRecord(for: track)?.availability
    }
}

private struct TrackRecoveryAlert: ViewModifier {
    @Environment(MusicWindow.self) private var musicWindow
    let model: AppModel
    @Binding var request: TrackRecoveryRequest?
    var onOpenLibrary: (() -> Void)? = nil

    func body(content: Content) -> some View {
        content.alert("Music unavailable", item: $request) { recovery in
            Button("Open Library") {
                guard recovery.presentationID == model.libraryPresentationID else { return }
                musicWindow.show(.library)
                onOpenLibrary?()
            }
            Button("Cancel", role: .cancel) {}
        } message: { recovery in
            if recovery.isDevice && recovery.isLoading {
                Text("Your device library is loading. Open Library and try again when it finishes.")
            } else if recovery.isDevice && !recovery.canUseLibrary {
                Text("Your device library is unavailable. Open Library to see recovery options.")
            } else if recovery.isDevice && recovery.availability == .removed {
                Text("This original was removed from the device library. Open Library and use Add Music to import its source again from Files.")
            } else if recovery.isDevice && recovery.availability != nil {
                Text("This original is unavailable. Open Library and use Add Music to import its source again from Files. Your source files are unchanged.")
            } else if recovery.isDevice {
                Text("This track isn’t in the selected device library. Open Library to choose an available track or add its original from Files.")
            } else {
                Text("This track isn’t available in the selected library. Open Library to choose an available track.")
            }
        }
    }
}

struct TrackCollection: Identifiable, Hashable, Sendable {
    let id: MediaID
    let title: String
    let subtitle: String
    let tracks: [Track]
}

enum CollectionCategory: String, CaseIterable, Identifiable {
    case albums = "Albums", artists = "Artists", tracks = "Tracks"
    var id: Self { self }
}

/// Prepared away from view evaluation; missing collection identity never merges unrelated music.
enum MusicCollectionIndex {
    @concurrent static func collections(_ tracks: [Track], category: CollectionCategory) async -> [TrackCollection] {
        let groups = Dictionary(grouping: tracks) { track in
            category == .artists ? (track.artistID ?? track.id) : (track.albumID ?? track.id)
        }
        return groups.map { identity, members in
            let sorted = members.sorted {
                if $0.discNumber != $1.discNumber { return ($0.discNumber ?? 1) < ($1.discNumber ?? 1) }
                if $0.trackNumber != $1.trackNumber { return ($0.trackNumber ?? 0) < ($1.trackNumber ?? 0) }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            let first = sorted[0]
            return TrackCollection(
                id: identity,
                title: category == .artists ? first.artist : first.album,
                subtitle: category == .artists ? "\(sorted.count) tracks" : first.artist,
                tracks: sorted
            )
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

}

struct CollectionTile: View {
    let model: AppModel
    let collection: TrackCollection

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let track = collection.tracks.first { CoverArt(model: model, track: track) }
            Text(collection.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
            Text(collection.subtitle).font(.footnote).foregroundStyle(Prism.secondaryText).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
